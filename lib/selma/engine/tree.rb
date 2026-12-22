# frozen_string_literal: true

module Selma
  class Engine
    # Tracks as much of HTML tree construction as decides how text is tokenized: whether the scan is inside <svg> or
    # <math>, inside an HTML element within those (an integration point), and whether it is safe to say so at all.
    #
    # Plain HTML needs none of this. @tree_active is false there, and only tags with the WATCHED flag get here.

    NS_HTML = 0
    NS_SVG = 1
    NS_MATHML = 2

    # The guard against tags that a browser may or may not ignore, which would make text of markup or the reverse.
    UNGUARDED = 0
    IN_SELECT = 1
    IN_TEMPLATE_IN_SELECT = 2
    IN_FRAMESET = 3

    ANNOTATION_XML = "annotation-xml"
    HTML_ENCODINGS = ["text/html", "application/xhtml+xml"].freeze

    # An element open inside an integration point, or the element that is the integration point.
    Point = Struct.new(:name, :depth, :previous, :special, :boundary)

    private

    def setup_tree
      @tree_active = false
      @namespace = NS_HTML
      @namespaces = [NS_HTML]
      @guard = UNGUARDED
      @templates = 0
      @text_switch = Tags::DATA
      @text_tag = Tags::UNKNOWN
      @points = []
      @last_points = {}
      @point_memory = PointMemory.new(0, 0, 0, 0, 0)
    end

    def reset_tree
      # an unfinished tag at the end of the last input sets the guard and nothing else
      @guard = UNGUARDED
      return unless @tree_active || !@last_points.empty?

      @tree_active = false
      @namespace = NS_HTML
      @namespaces.clear << NS_HTML
      @templates = 0
      @points.clear
      @last_points.clear
      @point_memory.capacity = 0
      @point_memory.entries = 0
      @point_memory.literal_bytes = 0
    end

    # Applies the scanned start tag. Returns the namespace of its element and leaves the text mode it switches to in
    # @text_switch.
    def tree_start(tag, name_from)
      guard_start(tag)
      @text_switch = Tags::DATA
      namespace = if tag == Tags::SVG || tag == Tags::MATH
        foreign = tag == Tags::SVG ? NS_SVG : NS_MATHML
        enter_namespace(foreign) unless @self_closing
        foreign
      elsif @namespace == NS_HTML
        track_point(tag, name_from) if inside_point? && Tags::FLAGS[tag] & Tags::NOT_ANCESTOR == 0
        @text_switch = Tags::FLAGS[tag] & Tags::TEXT_BITS
        NS_HTML
      else
        foreign_start(tag, name_from)
      end
      update_tree
      namespace
    end

    def foreign_start(tag, name_from)
      if Tags::FLAGS[tag] & Tags::LEAVES_FOREIGN != 0 || (tag == Tags::FONT && html_font?)
        leave_foreign_content
        track_point(tag, name_from) if inside_point? && Tags::FLAGS[tag] & Tags::NOT_ANCESTOR == 0
        return NS_HTML
      end

      namespace = @namespace
      if !@self_closing && (integration_point?(tag) || html_annotation?(tag, name_from))
        # its content is HTML, while the element itself is still foreign
        open_point(point_name(tag, name_from), @namespaces.size + 1)
        enter_namespace(NS_HTML)
      end
      namespace
    end

    def tree_end(tag, name_from)
      guard_end(tag)
      if @namespace == NS_HTML
        close_point(tag, name_from)
      elsif tag == (@namespace == NS_SVG ? Tags::SVG : Tags::MATH)
        leave_namespace
      elsif tag == Tags::P || tag == Tags::BR
        leave_foreign_content
        close_point(tag, name_from)
      end
      update_tree
    end

    def update_tree
      @tree_active = @guard != UNGUARDED || @namespaces.size > 1 || !@points.empty?
    end

    # ---- namespaces ------------------------------------------------------------------------------------------------

    def enter_namespace(namespace)
      @namespaces << namespace
      @namespace = namespace
    end

    def leave_namespace
      @namespaces.pop
      @namespace = @namespaces.last
    end

    def leave_foreign_content
      leave_namespace while @namespace != NS_HTML
    end

    def integration_point?(tag)
      if @namespace == NS_SVG
        tag == Tags::DESC || tag == Tags::TITLE || tag == Tags::FOREIGNOBJECT
      else
        tag == Tags::MI || tag == Tags::MO || tag == Tags::MN || tag == Tags::MS || tag == Tags::MTEXT
      end
    end

    def html_font?
      index = 0
      while index < @attribute_count
        from = @name_from[index]
        to = @name_to[index]
        return true if same_name?(from, to, "color") || same_name?(from, to, "size") || same_name?(from, to, "face")

        index += 1
      end
      false
    end

    def html_annotation?(tag, name_from)
      return false unless tag == Tags::UNKNOWN && @namespace == NS_MATHML
      return false unless same_name?(name_from, @name_end, ANNOTATION_XML)

      index = 0
      while index < @attribute_count
        from = @value_from[index]
        if from >= 0 && same_name?(@name_from[index], @name_to[index], "encoding") &&
            HTML_ENCODINGS.any? { |encoding| same_name?(from, @value_to[index], encoding) }
          return true
        end

        index += 1
      end
      false
    end

    # ---- integration points ----------------------------------------------------------------------------------------

    def inside_point?
      !@points.empty? && @points.last.depth == @namespaces.size
    end

    def point_name(tag, name_from)
      tag == Tags::UNKNOWN ? name_string(name_from, @name_end) : Tags::NAMES[tag]
    end

    def track_point(tag, name_from)
      open_point(point_name(tag, name_from), @namespaces.size)
    end

    def open_point(name, depth)
      last = @points.last
      index = @points.size
      opener = last.nil? || last.depth != depth
      names = (@last_points[depth] ||= {})
      charge_point(name, names.key?(name)) if @memory_limit
      special = opener || Tags::SPECIAL.key?(name) ? index : last.special
      boundary = opener || Tags::SCOPE_BOUNDARY.key?(name) ? index : last.boundary
      @points << Point.new(name, depth, names[name], special, boundary)
      names[name] = index
    end

    # An end tag only closes what a browser would let it close.
    def close_point(tag, name_from)
      return unless inside_point?

      depth = @namespaces.size
      name = point_name(tag, name_from)
      index = @last_points[depth]&.fetch(name, nil)
      return if index.nil?

      opener = index == 0 || @points[index - 1].depth != depth
      return if opener && index + 1 != @points.size

      last = @points.last
      return if last.boundary > index || (last.special > index && !Tags::CLOSES_SPECIAL.key?(name))

      remove_points(index)
      leave_namespace if @points.empty? || @points.last.depth != depth
    end

    def remove_points(index)
      while @points.size > index
        point = @points.pop
        release_point(point) if @memory_limit
        names = @last_points[point.depth]
        point.previous ? names[point.name] = point.previous : names.delete(point.name)
      end
    end

    # ---- the ambiguity guard ---------------------------------------------------------------------------------------

    def guard_start(tag)
      case @guard
      when UNGUARDED
        if tag == Tags::SELECT then @guard = IN_SELECT
        elsif tag == Tags::FRAMESET then @guard = IN_FRAMESET
        end
      when IN_SELECT
        if tag == Tags::SELECT || tag == Tags::TEXTAREA || tag == Tags::INPUT || tag == Tags::KEYGEN
          @guard = UNGUARDED
        elsif tag == Tags::TEMPLATE
          @guard = IN_TEMPLATE_IN_SELECT
          @templates = 1
        elsif tag != Tags::SCRIPT_TAG
          refuse_ambiguous(tag)
        end
      when IN_TEMPLATE_IN_SELECT
        tag == Tags::TEMPLATE ? @templates += 1 : refuse_ambiguous(tag)
      else
        refuse_ambiguous(tag) if tag != Tags::NOFRAMES
      end
    end

    def guard_end(tag)
      if @guard == IN_SELECT
        @guard = UNGUARDED if tag == Tags::SELECT
      elsif @guard == IN_TEMPLATE_IN_SELECT && tag == Tags::TEMPLATE
        @templates -= 1
        @guard = IN_SELECT if @templates == 0
      end
    end

    def refuse_ambiguous(tag)
      return if Tags::FLAGS[tag] & Tags::GUARDED == 0

      raise RuntimeError,
        "ParsingAmbiguity(ParsingAmbiguityError { on_tag_name: \"#{Tags::NAMES[tag]}\" })"
    end

    # ---- memory ----------------------------------------------------------------------------------------------------

    POINTS_SIZE = 144
    POINT_SIZE = 56

    LITERAL_NAMES_SIZE = 128

    # What lol-html has allocated for the points, and how much of it they use: entries in the table and bytes of names.
    PointMemory = Struct.new(:capacity, :table, :literals, :entries, :literal_bytes)

    # Like lol-html, this counts the capacity of the list, of the hash table over the names and of the buffer for names
    # that do not fit its name hash. None of them ever shrinks.
    def charge_point(name, known)
      memory = @point_memory
      if memory.capacity == 0
        charge(POINTS_SIZE)
        memory.table = 0
        memory.literals = 0
      end
      if memory.entries >= table_limit(memory.table)
        before = table_size(memory.table)
        memory.table = memory.table == 0 ? 4 : memory.table * 2
        # the table also makes room when it updates an entry, and then lol-html does not notice
        charge(table_size(memory.table) - before) unless known
      end
      memory.entries += 1 unless known
      unless packs?(name)
        memory.literal_bytes += name.bytesize
        while memory.literal_bytes > memory.literals
          added = memory.literals == 0 ? LITERAL_NAMES_SIZE : memory.literals
          charge(added)
          memory.literals += added
        end
      end
      return if @points.size < memory.capacity

      added = memory.capacity == 0 ? FIRST_CAPACITY : memory.capacity
      charge(added * POINT_SIZE)
      memory.capacity += added
    end

    def release_point(point)
      memory = @point_memory
      memory.entries -= 1 if point.previous.nil?
      memory.literal_bytes -= point.name.bytesize unless packs?(point.name)
    end

    # Buckets of a hash table that is at most 7/8 full, and its size with 24 bytes per entry.
    def table_limit(buckets)
      buckets < 8 ? [buckets - 1, 0].max : buckets / 8 * 7
    end

    def table_size(buckets)
      buckets == 0 ? 0 : (buckets * 25) + 16
    end

    # Whether lol-html's name hash holds a name: 64 bits have room for a 13th letter when the first is one of the first ten.
    def packs?(name)
      Tags::INDEX.key?(name) || name.match?(/\A(?:[a-z][a-z1-6]{0,11}|[a-j][a-z1-6]{12})\z/n)
    end
  end
end
