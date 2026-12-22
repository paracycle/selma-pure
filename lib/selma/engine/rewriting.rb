# frozen_string_literal: true

require "selma/engine/ancestry"
require "selma/engine/matching"

module Selma
  class Engine
    # The general pass: matches elements, calls handlers, and applies what they ask for.
    #
    # The element and the text chunk a handler sees are thin objects around the state here, which is that of the tag or
    # text being scanned. They carry the value @live had when they were made and stop working when it changes.

    # What an open element does to its end tag, on top of the END_ constants in Sanitizing.
    END_ANCESTOR = 4 # the handlers' ancestor stacks shrink
    END_EDITED = 8   # there is an Ending

    FOLLOWING_CHUNK_SIZE = 1024

    # What handlers asked for at the end tag of an open element.
    Ending = Struct.new(:name, :changed, :before, :removed, :after, :handlers, :ancestors)

    TEXT_TYPES = [:data, :rc_data, :raw_text, :script, :plain_text, :cdata_section].freeze

    private

    def setup_rewriting(plan)
      setup_matching(plan.matcher)
      @handlers = plan.handlers
      @all_handlers = (1 << @handlers.size) - 1
      @callable = plan.callable
      @text_callable = plan.text_callable
      @ignored_by_tag = plan.ignored_by_tag
      @ignored_by_name = plan.ignored_by_name
      @general = plan.general
      @live = 0
      @serial = 0
      @calling = nil

      @open_ending = []
      @active_text = [0] # per number of open elements, the handlers that get their text
      @text_mask = 0
      @text_open = false

      @ancestry = Ancestry.new
      @ancestries = nil # one per handler, once a renamed element made them differ

      # the current element
      @tag = Tags::UNKNOWN
      @tag_from = 0
      @holds_content = false
      @new_name = nil
      @added_name = []
      @set_value = []
      @tag_edited = false
      @before = nil
      @after = nil
      @removed = false
      @content_removed = false
      @end_before = nil
      @end_after = nil
      @end_removed = false
      @end_changed = false
      @end_handlers = 0
      @tracked_by = 0

      # the current end tag
      @end_name = nil

      # the current text chunk
      @chunk_from = 0
      @chunk_to = 0
      @chunk_text = nil
      @chunk_before = nil
      @chunk_after = nil
      @chunk_removed = false
    end

    def reset_rewriting
      @text_mask = 0
      @text_open = false
      return unless @pass == REWRITE

      reset_matching
      @ancestry.pinned? ? @ancestry = Ancestry.new : @ancestry.clear
      @ancestries = nil
    end

    # Lets go of what belongs to the string just rewritten.
    def forget_rewriting
      return unless @pass == REWRITE

      @open_ending.clear
      @open_name.clear
      @before = @after = @end_before = @end_after = @new_name = @end_name = nil
      @chunk_text = @chunk_before = @chunk_after = nil
    end

    # ---- start tags ------------------------------------------------------------------------------------------------

    def start_tag(lt)
      if @state != Tags::DATA
        @state = Tags::DATA
        @text_type = Tags::DATA
      end
      @text_open = false
      tag = scan_tag_name(lt + 1)
      name_end = @name_end
      return finish(lt) if name_end < 0

      if @src.getbyte(name_end) == 62
        @attribute_count = 0
        @self_closing = false
        @ends_in_equals = false
        pos = name_end + 1
      else
        pos = scan_attributes(name_end, @tree_active || @general || @policy || @certain[tag] > 0 || @possible[tag] > 0)
        if pos < 0
          guard_start(tag) unless @lexing
          charge_unfinished_tag(tag, lt + 1, !@lexing && !wants_attributes?(tag, lt + 1), true) if @memory_limit
          return finish(lt)
        end
      end

      # the attribute list exists until the tag is done, and the tag scanner gets to it after the name
      charged = @memory_limit && @lexing ? charge_attributes : 0
      known = Tags::FLAGS[tag]
      namespace = @tree_active || known & Tags::WATCHED != 0 ? tree_start(tag, lt + 1) : NS_HTML
      charged = charge_attributes if @memory_limit && !@lexing
      holds_content = namespace == NS_HTML ? known & Tags::VOID == 0 : !@self_closing
      match(tag, namespace, lt + 1)
      grow_stack if holds_content && @depth == @stack_capacity
      # once handlers have run, the source names are still those of the stack of open elements
      open_matching(@depth) if holds_content && @matches_in_context
      matched_text = @matched_text

      @tag = tag
      @tag_from = lt
      @holds_content = holds_content
      @tracked_by = 0
      if @matched_elements == 0 && !@general
        ending = @policy && @emitting ? sanitize_element(tag, lt, pos, holds_content) : END_UNCHANGED
        track_ancestor(tag, nil, 0, @handlers.size)
        ending |= tracked_ending if holds_content
      else
        begin_editing(tag, lt)
        sanitize_in_general(tag) if @policy
        run_element_handlers(@matched_elements)
        ending = tracked_ending
        emit_start_tag(lt, pos) if @emitting
        if holds_content
          ending |= keep_ending
          stop_emitting if @content_removed && @emitting
        end
      end

      if holds_content
        open_element(tag, lt, ending)
        @text_mask = @active_text[@depth] = @active_text[@depth - 1] | matched_text
      end
      @memory_used -= charged
      @lexing = @text_mask != 0 if @policy.nil?
      enter_text(tag) if @text_switch != Tags::DATA && known & Tags::TEXT_BITS != 0
      pos
    end

    # Handlers run in the order they were given. After each comes its tracker, which adds the element to the ancestors
    # that handler will see. Trackers only differ once a handler renames an element: those before it know the old name.
    def run_element_handlers(matched)
      index = 0
      tracked = 0
      while matched != 0
        if matched & 1 != 0
          name = element_name
          call_element_handler(index)
          if @new_name && element_name != name
            @ancestries ||= Array.new(@handlers.size) { @ancestry.dup }
            track_ancestor(Tags.index(name), name, tracked, index)
            tracked = index
          end
        end
        matched >>= 1
        index += 1
      end
      return track_ancestor(@tag, nil, tracked, @handlers.size) if @new_name.nil?

      name = element_name
      track_ancestor(Tags.index(name), name, tracked, @handlers.size)
    end

    # Adds the current element to the ancestors of the handlers from *first* up to *last*. Selma leaves out elements it
    # takes for empty, whatever lol-html thinks of them. *name* is only needed for an UNKNOWN tag, and nil if it is still
    # the one in the source.
    def track_ancestor(tag, name, first, last)
      return if Tags::FLAGS[tag] & Tags::SELF_CLOSING > 0

      if tag < Tags::UNKNOWN
        name = tag
        ignored = @ignored_by_tag[tag]
      else
        ignored = @ignored_by_name.empty? ? 0 : @ignored_by_name.fetch(name || name_string(@tag_from + 1, @name_end), 0)
        name ||= @name_key > 0 ? -@name_key : name_string(@tag_from + 1, @name_end)
      end
      if @ancestries.nil?
        @ancestry.push(name, ignored)
        @tracked_by = @all_handlers
        return
      end
      while first < last
        @ancestries[first].push(name, ignored)
        @tracked_by |= 1 << first
        first += 1
      end
    end

    def tracked_ending
      @tracked_by == @all_handlers ? END_ANCESTOR : END_UNCHANGED
    end

    def pop_ancestor
      @ancestries ? @ancestries.each(&:pop) : @ancestry.pop
    end

    def call_element_handler(index)
      handler = @handlers[index]
      @calling = :element
      if handler.respond_to?(:on_end_tag, true)
        unless @holds_content
          @calling = :empty_element
          raise RuntimeError, "#{element_name} can't have content"
        end

        @end_handlers |= 1 << index
      end
      ancestry = @ancestries ? @ancestries[index] : @ancestry
      @live = @serial += 1
      element = HTML::Element.new(self, @live, ancestry, ancestry.pin)
      if @callable[index]
        handler.handle_element(element)
      else
        handler.__send__(:handle_element, element)
      end
      @live = 0
      @calling = nil
    end

    # ---- editing the current element -------------------------------------------------------------------------------

    def begin_editing(tag, lt)
      @tag = tag
      @tag_from = lt
      index = 0
      while index < @attribute_count
        @added_name[index] = nil
        @set_value[index] = nil
        index += 1
      end
      @new_name = nil
      @tag_edited = false
      @before = nil
      @after = nil
      # inside an element that is removed with its content, everything already counts as removed
      @removed = !@emitting
      @content_removed = false
      @end_before = nil
      @end_after = nil
      @end_removed = false
      @end_changed = false
      @end_handlers = 0
    end

    # What Selma's own element handler does, step by step. The short way is `sanitize_element`.
    def sanitize_in_general(tag)
      action = @actions[tag]
      if action != Policy::KEEP && !@removed
        if action & Policy::REMOVE_WITH_TEXT != 0
          remove_element
        else
          insert_before(SPACE) if action & Policy::SPACE_BEFORE != 0
          insert_after(SPACE) if action & Policy::SPACE_AFTER != 0
          remove_tags
        end
      elsif tag == Tags::IFRAME
        replace_content(@policy.flags[tag] == 0 ? EMPTY : SPACE)
      end
      remove_element unless @removed || filter_attributes(tag)
    end

    # Filters attributes one by one, with the results of lol-html for repeated and malformed names. Returns false for
    # a tag that hides a comment.
    def filter_attributes(tag)
      count = @attribute_count
      names = Array.new(count) { |index| attribute_name(index) }
      element = tag == Tags::UNKNOWN ? name_string(@tag_from + 1, @name_end) : Tags::NAMES[tag]
      allowed = @policy.allowed[element]
      protocols = @policy.protocols[element]
      # by name as written, since that is what lol-html looks for; a byte order mark is only missing from `names`
      positions = {}
      count.times { |index| (positions[name_string(@name_from[index], @name_to[index])] ||= []) << index }
      hides_comment = false
      names.each_with_index do |name, index|
        break hides_comment = true if name.start_with?("<!--")

        value = clean_value(attribute_value_in_source(index))
        if (@policy.everywhere.key?(name) || allowed&.key?(name)) &&
            (value.empty? || value_allowed?(protocols && protocols[name], value))
          if tag == Tags::META
            value = name == "charset" && value != "utf-8" ? "utf-8" : nil
          elsif value.empty?
            value = nil
          else
            value = name == "href" ? escape_href(value) : escape_value(value)
          end
          set_filtered_attribute(positions, name, value) if value
        elsif !invalid_attribute_name?(name) && (removed = positions.delete(name))
          removed.each { |position| @name_from[position] = REMOVED_NAME }
          @tag_edited = true
        end
      end
      close_attribute_gaps
      !hides_comment
    end

    # Marks an attribute that `close_attribute_gaps` takes out.
    REMOVED_NAME = -2

    def set_filtered_attribute(positions, name, value)
      if (forbidden = invalid_attribute_name?(name))
        message = "`#{forbidden}` character is forbidden in the attribute name"
        raise RuntimeError, "ContentHandlerError(#{Coercion.rust_debug(message)})"
      end

      position = positions[name]&.first
      if position.nil?
        position = add_attribute(name)
        positions[name] = [position]
      end
      @set_value[position] = value
      @tag_edited = true
    end

    def close_attribute_gaps
      kept = 0
      index = 0
      while index < @attribute_count
        if @name_from[index] != REMOVED_NAME
          if kept != index
            attribute_arrays.each { |values| values[kept] = values[index] }
          end
          kept += 1
        end
        index += 1
      end
      @attribute_count = kept
    end

    def attribute_arrays
      [@added_name, @set_value, @name_from, @name_to, @value_from, @value_to, @raw_to]
    end

    def value_allowed?(list, value)
      list ? protocol_allowed?(list, value) : !value.include?(SCHEME)
    end

    def protocol_allowed?(list, value)
      return true if list.any

      index = value.index(%r{[:/#]}n) || return
      case value.getbyte(index)
      when 47 then list.slash
      when 35 then list.hash
      else list.names.include?(value.byteslice(0, index).downcase)
      end
    end

    def emit_start_tag(lt, pos)
      return unless @before || @after || @removed || @tag_edited

      copy_until(lt)
      write(@before) if @before
      if @removed
        @mark = pos
      elsif @tag_edited
        write_start_tag
        @mark = pos
      else
        copy_until(pos)
      end
      write(@after) if @after
    end

    def write_start_tag
      write(LT)
      write(@new_name || @src.byteslice(@tag_from + 1, @name_end - @tag_from - 1))
      index = 0
      while index < @attribute_count
        write(SPACE)
        if (value = @set_value[index])
          write(@added_name[index] || @src.byteslice(@name_from[index], @name_to[index] - @name_from[index]))
          write(EQUALS_QUOTE)
          write(value.include?(QUOTE) ? value.gsub(QUOTE, "&quot;") : value)
          write(QUOTE)
        else
          write(@src.byteslice(@name_from[index], @raw_to[index] - @name_from[index]))
        end
        index += 1
      end
      write(@self_closing ? (index == 0 ? SELF_CLOSE : SPACED_SELF_CLOSE) : GT)
    end

    # Records what the element does to its end tag.
    def keep_ending
      ancestors = @tracked_by == @all_handlers ? 0 : @tracked_by
      return END_UNCHANGED unless @end_changed || @new_name || @end_handlers != 0 || ancestors != 0

      @open_ending[@depth] =
        Ending.new(@new_name, @end_changed, @end_before, @end_removed, @end_after, @end_handlers, ancestors)
      END_EDITED
    end

    # ---- end tags --------------------------------------------------------------------------------------------------

    def end_tag(lt)
      if @state != Tags::DATA
        @state = Tags::DATA
        @text_type = Tags::DATA
      end
      @text_open = false
      tag = scan_tag_name(lt + 2)
      name_end = @name_end
      return finish(lt) if name_end < 0

      if @src.getbyte(name_end) == 62
        pos = name_end + 1
      else
        pos = scan_attributes(name_end, false)
        return finish(unfinished_end_tag(tag, lt)) if pos < 0
      end
      tree_end(tag, lt + 2) if @tree_active
      depth = @depth - 1
      ending = depth < 0 ? -1 : @open[depth] - (tag * 16)
      if (ending == END_ANCESTOR || ending == END_UNCHANGED) && tag < Tags::UNKNOWN
        @open_count[tag] -= 1
        pop_ancestor if ending == END_ANCESTOR
        @depth = depth
        edited = false
      else
        depth = find_open_element(tag, lt + 2)
        return pos if depth < 0

        @tag_from = lt + 1
        close_edited_elements(depth)
        edited = true
      end
      @text_mask = @active_text[depth]
      @lexing = @text_mask != 0 if @policy.nil?
      if depth <= @removed_at
        @removed_at = -1
        @emitting = true
        @mark = lt
      end
      emit_end_tag(lt, pos) if edited && @emitting
      pos
    end

    # Runs what the closed elements left for the end tag, innermost first. Each replaces what the one before it did.
    def close_edited_elements(depth)
      @end_name = nil
      @end_before = nil
      @end_after = nil
      @end_removed = false
      index = @depth - 1
      while index >= depth
        forget_element(index)
        ending = @open[index] & 15
        if ending & END_REMOVED_WITH_SPACE != 0
          @end_before = nil
          @end_removed = true
          @end_after = ending & END_REMOVED_WITH_SPACE == END_REMOVED_WITH_SPACE ? SPACE : nil
        elsif ending & END_EDITED != 0
          apply_ending(@open_ending[index])
          @open_ending[index] = nil
        end
        pop_ancestor if ending & END_ANCESTOR != 0
        index -= 1
      end
      @depth = depth
    end

    def apply_ending(ending)
      @end_name = ending.name if ending.name
      if ending.changed
        @end_before = ending.before
        @end_removed = ending.removed
        @end_after = ending.after
      end
      handlers = ending.handlers
      index = 0
      while handlers != 0
        call_end_tag_handler(index) if handlers & 1 != 0
        handlers >>= 1
        index += 1
      end
      @ancestries.each_with_index { |ancestry, handler| ancestry.pop if ending.ancestors & (1 << handler) != 0 } if ending.ancestors != 0
    end

    def call_end_tag_handler(index)
      @calling = :end_tag
      @live = @serial += 1
      @handlers[index].__send__(:on_end_tag, HTML::EndTag.new(self, @live))
      @live = 0
      @calling = nil
    end

    def emit_end_tag(lt, pos)
      return unless @end_before || @end_after || @end_removed || @end_name

      copy_until(lt)
      write(@end_before) if @end_before
      if @end_removed
        @mark = pos
      elsif @end_name
        write("</")
        write(@end_name)
        write(GT)
        @mark = pos
      else
        copy_until(pos)
      end
      write(@end_after) if @end_after
    end

    # ---- text ------------------------------------------------------------------------------------------------------

    # A piece of text the tokenizer found, while a handler is interested. lol-html passes the first piece of a text
    # node on as it is and sends the ones after it through a buffer of 1024 bytes.
    def text(from, to)
      if @text_open
        while to - from > FOLLOWING_CHUNK_SIZE
          cut = from + FOLLOWING_CHUNK_SIZE
          cut -= 1 while @src.getbyte(cut) & 0xC0 == 0x80
          text_chunk(from, cut)
          from = cut
        end
      end
      @text_open = true
      text_chunk(from, to)
    end

    def text_chunk(from, to)
      @chunk_from = from
      @chunk_to = to
      @chunk_text = nil
      @chunk_before = nil
      @chunk_after = nil
      @chunk_removed = false
      handlers = @text_mask
      index = 0
      while handlers != 0
        call_text_handler(index) if handlers & 1 != 0 && !text_ignored?(index) && @chunk_text != ""
        handlers >>= 1
        index += 1
      end
      return unless @emitting

      # Selma's own escaping comes last
      escapes = !@chunk_removed && @policy && @text_type <= Tags::RCDATA && @src.getbyte(from) == 60
      return unless @chunk_before || @chunk_after || @chunk_removed || escapes

      copy_until(from)
      write(@chunk_before) if @chunk_before
      if @chunk_removed
        write(@chunk_removed)
        @mark = to
      elsif escapes
        write(ESCAPED_LT)
        @mark = from + 1
      end
      copy_until(to)
      write(@chunk_after) if @chunk_after
    end

    def text_ignored?(index)
      (@ancestries ? @ancestries[index] : @ancestry).ignored & (1 << index) != 0
    end

    def call_text_handler(index)
      @calling = :text
      @live = @serial += 1
      chunk = HTML::TextChunk.new(self, @live)
      if @text_callable[index]
        @handlers[index].handle_text_chunk(chunk)
      else
        @handlers[index].__send__(:handle_text_chunk, chunk)
      end
      @live = 0
      @calling = nil
    end

    public

    # ---- for HTML::Element, HTML::EndTag and HTML::TextChunk -------------------------------------------------------

    # What a handler was called for when an exception got out of it: :element, :text, :end_tag,
    # :empty_element for one that wants an end tag where there is none, or nil.
    attr_reader :calling

    # Objects that a handler kept stop working, also when the handler failed.
    def expire
      @live = 0
    end

    attr_reader :live, :removed, :self_closing, :chunk_removed, :attribute_count

    def element_name
      name = @new_name
      return name.downcase if name

      @tag == Tags::UNKNOWN ? name_string(@tag_from + 1, @name_end) : Tags::NAMES[@tag]
    end

    # Returns the Rust name of the error, or nil.
    def rename_element(name)
      first = name.getbyte(0)
      return "Empty" if first.nil?
      return "InvalidFirstCharacter" unless letter?(first)

      forbidden = name[%r{[ \n\r\t\f/>]}n]
      return "ForbiddenCharacter(#{rust_character(forbidden)})" if forbidden

      @new_name = name.b
      @tag_edited = true
      nil
    end

    def attribute_name(index)
      without_bom(@added_name[index] || @src.byteslice(@name_from[index], @name_to[index] - @name_from[index])).downcase
    end

    def attribute_value(index)
      value = @set_value[index]
      return without_bom(value).dup if value

      attribute_value_in_source(index)
    end

    def attribute_value_in_source(index)
      from = @value_from[index]
      from < 0 ? "".b : without_bom(@src.byteslice(from, @value_to[index] - from))
    end

    # The index of the first attribute with this name, or -1.
    def find_attribute(name)
      name = name.downcase(:ascii)
      return -1 if name.empty? || invalid_attribute_name?(name)

      index = 0
      while index < @attribute_count
        added = @added_name[index]
        return index if added ? added == name : same_name?(@name_from[index], @name_to[index], name)

        index += 1
      end
      -1
    end

    # Returns the Rust name of the error, or nil.
    def set_attribute(name, value)
      name = name.downcase(:ascii)
      return "Empty" if name.empty?
      if (forbidden = invalid_attribute_name?(name))
        return "ForbiddenCharacter(#{rust_character(forbidden)})"
      end

      index = find_attribute(name)
      index = add_attribute(name) if index < 0
      @set_value[index] = value
      @tag_edited = true
      nil
    end

    def add_attribute(name)
      index = @attribute_count
      @attribute_count += 1
      @added_name[index] = name
      @name_from[index] = @name_to[index] = @value_from[index] = @value_to[index] = @raw_to[index] = -1
      index
    end

    def remove_attribute(name)
      while (index = find_attribute(name)) >= 0
        attribute_arrays.each { |values| values.delete_at(index) }
        @attribute_count -= 1
        @tag_edited = true
      end
    end

    # Offsets of an attribute that is still as it was in the source: name from, name to, value from, value to.
    def attribute_source(index)
      return if @set_value[index]

      [@name_from[index], @name_to[index], @value_from[index], @value_to[index]]
    end

    def insert_before(content)
      @before = joined(@before, content)
    end

    def insert_after(content)
      if @holds_content
        @end_changed = true
        @end_after = joined(content, @end_after)
      else
        @after = joined(content, @after)
      end
    end

    def prepend(content)
      return unless @holds_content

      @self_closing = false
      @after = joined(content, @after)
    end

    def append(content)
      return unless @holds_content

      @self_closing = false
      @end_changed = true
      @end_before = joined(@end_before, content)
    end

    def replace_content(content)
      return unless @holds_content

      @self_closing = false
      remove_content
      @after = joined(content, nil)
    end

    def remove_element
      @removed = true
      return unless @holds_content

      remove_content
      @end_changed = true
      @end_removed = true
    end

    def remove_tags
      @removed = true
      return unless @holds_content

      @end_changed = true
      @end_removed = true
    end

    def end_tag_name
      return @end_name.downcase if @end_name

      name_string(@tag_from + 1, @name_end)
    end

    # As a new String, like `attribute_value`.
    def chunk_text
      @chunk_text&.dup || @src.byteslice(@chunk_from, @chunk_to - @chunk_from)
    end

    def text_type_name
      TEXT_TYPES[@text_type]
    end

    def insert_before_chunk(content)
      @chunk_before = joined(@chunk_before, content)
    end

    def insert_after_chunk(content)
      @chunk_after = joined(content, @chunk_after)
    end

    # *content* is what is written, *text* what later handlers see.
    def replace_chunk(content, text)
      @chunk_removed = content
      @chunk_text = text
    end

    # Content as it is inserted.
    def encode_content(string, as_text)
      string = string.b
      as_text ? escape_text(string) : string
    end

    private

    def remove_content
      @after = nil
      @end_before = nil
      @content_removed = true
    end

    def joined(first, second)
      return second if first.nil?
      return first if second.nil?

      first + second
    end

    def invalid_attribute_name?(name)
      name.b[%r{[ \n\r\t\f/>=]}n]
    end

    def rust_character(character)
      character == "\f" ? "'\\u{c}'" : "'#{character.inspect[1..-2]}'"
    end
  end
end
