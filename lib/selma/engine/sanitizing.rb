# frozen_string_literal: true

require "selma/sanitizer/policy"

module Selma
  class Engine
    # Sanitizing without handlers, and the final pass: the short way through a tag. Rewriting has the general one.

    Policy = Sanitizer.const_get(:Policy)

    AMPERSAND = "&".b.freeze
    SCHEME = "://".b.freeze
    EQUALS_QUOTE = "=\"".b.freeze
    QUOTE = "\"".b.freeze
    SELF_CLOSE = "/>".b.freeze
    SPACED_SELF_CLOSE = " />".b.freeze

    # What becomes of an attribute.
    AS_IS = 0     # set to the value it has, in the form it has
    REMOVED = 1
    REQUOTED = 2  # its value is fine, but not written as `name="value"`
    REPLACED = 3  # the new value is in @new_value
    UNTOUCHED = 4 # it has no value to set

    # What an open element does to its end tag.
    END_UNCHANGED = 0
    END_REMOVED = 1
    END_REMOVED_WITH_SPACE = 3

    private

    def setup_sanitizing
      @depth = 0
      @open_tag = []
      @open_end = []
      @open_name = []
      @open_count = Array.new(Tags::NAMES.size + 1, 0)
      @open_names = {}
      @removed_at = -1
      @suspicious = false
      @next_gt = 0
      @next_amp = 0
      @next_scheme = 0
      @fate = []
      @new_value = []
      # nothing to do but look for the elements that Selma removes in its final pass
      @recheck_actions = Array.new(Tags::NAMES.size + 1, Policy::KEEP)
      if @policy
        Tags::NAMES.each_index do |tag|
          next if Tags::FLAGS[tag] & Tags::ESCAPEWORTHY == 0 || !@policy.disallowed?(tag)

          @recheck_actions[tag] = Policy::REMOVE | Policy::REMOVE_WITH_TEXT
        end
      end
      @actions = @recheck_actions
      @rules = @policy&.rules
      @rows = @policy&.rows
      @keys = @policy&.keys
      @key_ids = @policy&.key_ids
      @key_mask = @policy ? @policy.key_mask : 0
      @packs_everything = @policy ? @policy.packs_everything : false
      @protocol_lists = @policy&.protocol_lists
    end

    def reset_sanitizing
      @depth = 0
      @open_count.fill(0)
      @open_names.clear unless @open_names.empty?
      @removed_at = -1
      @suspicious = false
      @next_gt = 0
      @next_amp = 0
      @next_scheme = 0
      @actions = @pass == RECHECK || @policy.nil? ? @recheck_actions : @policy.actions
    end

    # ---- tags ------------------------------------------------------------------------------------------------------

    def plain_start_tag(lt)
      tag = scan_tag_name(lt + 1)
      name_end = @name_end
      return finish(lt) if name_end < 0

      if @state != Tags::DATA
        @state = Tags::DATA
        @text_type = Tags::DATA
      end

      if @src.getbyte(name_end) == 62
        @attribute_count = 0
        @self_closing = false
        @ends_in_equals = false
        pos = name_end + 1
      else
        pos = scan_attributes(name_end)
        return finish(unfinished_plain_start_tag(tag, lt)) if pos < 0
      end

      known = Tags::FLAGS[tag]
      namespace = NS_HTML
      if @tree_active || known & Tags::WATCHED != 0
        namespace = watched_start_tag(tag, lt)
        holds_content = namespace == NS_HTML ? known & Tags::VOID == 0 : !@self_closing
      else
        holds_content = known & Tags::VOID == 0
      end

      end_action = @emitting ? sanitize_element(tag, lt, pos, holds_content) : END_UNCHANGED
      open_element(tag, lt, end_action) if holds_content
      @memory_used -= charge_attributes if @memory_limit && @pass == RECHECK && rechecks?(tag, namespace)
      pos
    end

    # Sanitizes the current start tag and returns what to do with the end tag.
    def sanitize_element(tag, lt, pos, holds_content)
      action = @actions[tag]
      return remove_start_tag(action, lt, pos, holds_content) if action != Policy::KEEP
      return END_UNCHANGED if @pass == RECHECK

      emptied = tag == Tags::IFRAME && holds_content
      @self_closing = false if emptied
      if @attribute_count > 0 && !sanitize_attributes(tag, lt, pos)
        return remove_start_tag(Policy::REMOVE | Policy::REMOVE_WITH_TEXT, lt, pos, holds_content)
      end

      if emptied
        copy_until(pos)
        write(SPACE)
        stop_emitting
      end
      END_UNCHANGED
    end

    def watched_start_tag(tag, lt)
      # What follows may read differently once elements around it are gone. That is not so for an element that goes
      # with its content.
      @suspicious = true if @emitting && (@tree_active || tag == Tags::SELECT || tag == Tags::FRAMESET ||
        @actions[tag] == Policy::KEEP && (tag == Tags::SCRIPT_TAG || tag == Tags::SVG || tag == Tags::MATH))
      namespace = tree_start(tag, lt + 1)
      enter_text(tag) if @text_switch != Tags::DATA
      namespace
    end

    # Selects how the content of a text element is scanned.
    def enter_text(tag)
      @text_tag = tag
      @text_type = @text_switch
      @state = @text_switch
      return unless @ends_in_equals

      # After `<title x=>`, lol-html goes on as if in ordinary data unless it changes its parsing mode at that point,
      # although the type of the text is that of the element.
      @suspicious = true
      @state = Tags::DATA_AS_OTHER if @pass == RECHECK ? tag == Tags::NOSCRIPT : @lexing
    end

    # Returns what to do with the end tag.
    def remove_start_tag(action, lt, pos, holds_content)
      copy_until(lt)
      @mark = pos
      write(SPACE) if action & Policy::SPACE_BEFORE != 0
      if action & Policy::REMOVE_WITH_TEXT != 0
        stop_emitting if holds_content
        END_REMOVED
      elsif action & Policy::SPACE_AFTER == 0
        END_REMOVED
      elsif holds_content
        END_REMOVED_WITH_SPACE
      else
        write(SPACE)
        END_REMOVED
      end
    end

    # The element about to be opened loses its content.
    def stop_emitting
      @emitting = false
      @removed_at = @depth
    end

    def open_element(tag, lt, end_action)
      depth = @depth
      grow_stack if depth == @stack_capacity
      @open_tag[depth] = tag
      @open_end[depth] = end_action
      @open_count[tag] += 1
      remember_name(depth, lt + 1) if tag == Tags::UNKNOWN
      @depth = depth + 1
    end

    def remember_name(depth, from)
      name = name_string(from, @name_end)
      @open_name[depth] = name
      @open_names[name] = @open_names.fetch(name, 0) + 1
    end

    def plain_end_tag(lt)
      if @state != Tags::DATA
        @state = Tags::DATA
        @text_type = Tags::DATA
      end
      tag = scan_tag_name(lt + 2)
      name_end = @name_end
      return finish(lt) if name_end < 0

      if @src.getbyte(name_end) == 62
        pos = name_end + 1
      else
        pos = scan_attributes(name_end)
        return finish(unfinished_end_tag(tag, lt)) if pos < 0
      end
      if @tree_active
        @suspicious = true if @emitting
        tree_end(tag, lt + 2)
      end

      depth = @depth - 1
      if depth >= 0 && @open_tag[depth] == tag && tag != Tags::UNKNOWN
        end_action = @open_end[depth]
        @open_count[tag] -= 1
      else
        depth = find_open_element(tag, lt + 2)
        return pos if depth < 0

        end_action = close_elements(depth)
      end
      @depth = depth

      if depth <= @removed_at
        @removed_at = -1
        @emitting = true
        @mark = lt
      end
      if end_action != END_UNCHANGED && @emitting
        copy_until(lt)
        write(SPACE) if end_action == END_REMOVED_WITH_SPACE
        @mark = pos
      end
      pos
    end

    # The index of the innermost open element that the scanned end tag closes, or -1.
    def find_open_element(tag, name_from)
      if tag == Tags::UNKNOWN
        return -1 if @open_names.empty?

        name = name_string(name_from, @name_end)
        return -1 unless @open_names.key?(name)

        depth = @depth - 1
        depth -= 1 until @open_tag[depth] == Tags::UNKNOWN && @open_name[depth] == name
      else
        return -1 if @open_count[tag] == 0

        depth = @depth - 1
        depth -= 1 while @open_tag[depth] != tag
      end
      depth
    end

    # Forgets the open elements from *depth* on. When one end tag closes several elements, the outermost of those that
    # change it decides.
    def close_elements(depth)
      end_action = END_UNCHANGED
      index = @depth - 1
      while index >= depth
        forget_element(index)
        end_action = @open_end[index] if @open_end[index] != END_UNCHANGED
        index -= 1
      end
      end_action
    end

    def forget_element(index)
      tag = @open_tag[index]
      @open_count[tag] -= 1
      return unless tag == Tags::UNKNOWN

      name = @open_name[index]
      left = @open_names[name] - 1
      left == 0 ? @open_names.delete(name) : @open_names[name] = left
    end

    # ---- unfinished tags at the end of the input -------------------------------------------------------------------

    # The tag scanner lets an unfinished tag through once its name is complete, unless it needs the whole tag.
    def unfinished_plain_start_tag(tag, lt)
      return lt if @lexing

      guard_start(tag)
      return @len unless rechecks?(tag, Tags::FLAGS[tag] & Tags::LEAVES_FOREIGN != 0 ? NS_HTML : @namespace)

      charge_unfinished_tag(tag, true) if @memory_limit
      lt
    end

    # Whether the final pass needs the whole of a start tag, and not only its name.
    def rechecks?(tag, namespace)
      namespace != NS_HTML || tag == Tags::SVG || tag == Tags::MATH || Tags::FLAGS[tag] & Tags::ESCAPEWORTHY != 0
    end

    def unfinished_end_tag(tag, lt)
      return lt if @lexing

      tree_end(tag, lt + 2) if @tree_active
      depth = find_open_element(tag, lt + 2)
      return @len if depth < 0
      return lt if depth <= @removed_at

      depth.upto(@depth - 1) { |index| return lt if @open_end[index] != END_UNCHANGED }
      @len
    end

    # ---- attributes ------------------------------------------------------------------------------------------------

    # Filters the attributes of the current tag, which is allowed. Returns false when the whole element has to go.
    def sanitize_attributes(tag, lt, pos)
      return sanitize_unusual_attributes(tag, lt, pos) if tag == Tags::META

      src = @src
      keys = @keys
      mask = @key_mask
      row = @rows[tag]
      row = custom_row(lt) if tag == Tags::UNKNOWN
      count = @attribute_count
      seen = 0
      edge = @name_end # where the text written so far would end
      changed = false  # an attribute was removed or set, so lol-html writes the tag anew
      differs = false  # and that makes a difference
      index = 0
      while index < count
        key = @attribute_key[index]
        from = @name_from[index]
        fate = REMOVED
        if key != 0
          slot = (key ^ (key >> 7) ^ (key >> 17)) & mask
          while (found = keys[slot]) != 0
            if found == key
              id = @key_ids[slot]
              bit = 1 << id
              return sanitize_unusual_attributes(tag, lt, pos) if seen & bit != 0

              seen |= bit
              rule = @rules[row + id]
              fate = judge_attribute(index, id, rule) if rule != Policy::FORBIDDEN
              break
            end
            slot = (slot + 1) & mask
          end
        elsif !@packs_everything || !letter?(src.getbyte(from))
          return sanitize_unusual_attributes(tag, lt, pos)
        end
        @fate[index] = fate
        if fate == AS_IS
          changed = true
        elsif fate != UNTOUCHED
          changed = true
          differs = true
        end
        differs = true if from != edge + 1 || src.getbyte(edge) != 32
        edge = @raw_to[index]
        index += 1
      end
      return true unless changed

      unless differs
        differs = if @self_closing
          pos != edge + 3 || src.getbyte(edge) != 32
        else
          pos != edge + 1
        end
        return true unless differs
      end
      write_filtered_tag(pos)
      true
    end

    def letter?(byte)
      (byte >= 97 && byte <= 122) || (byte >= 65 && byte <= 90)
    end

    # Where the rules for an element outside the tag table start.
    def custom_row(lt)
      rows = @policy.custom_rows
      rows.empty? ? 0 : rows.fetch(name_string(lt + 1, @name_end), 0)
    end

    # What becomes of an attribute whose name is allowed.
    def judge_attribute(index, id, rule)
      from = @value_from[index]
      to = @value_to[index]
      return UNTOUCHED if from >= to

      src = @src
      first = src.getbyte(from)
      return judge_unclean_value(index, id, rule) if first <= 32 || first >= 128

      amp = @next_amp
      if amp < from
        amp = src.byteindex(AMPERSAND, from) || @len
        @next_amp = amp
      end
      return judge_unclean_value(index, id, rule) if amp < to

      if rule == Policy::ALLOWED
        scheme = @next_scheme
        if scheme < from
          scheme = src.byteindex(SCHEME, from) || @len
          @next_scheme = scheme
        end
        return REMOVED if scheme + 3 <= to
      else
        return REMOVED unless protocol_accepted?(@protocol_lists[rule - Policy::PROTOCOLS], from, to)
      end

      quoted = src.getbyte(from - 1) == 34
      if id == Policy::HREF
        pos = from
        while pos < to
          return judge_unclean_value(index, id, rule) if HREF_SAFE.getbyte(src.getbyte(pos)) == 0

          pos += 1
        end
      else
        gt = @next_gt
        if gt < from
          gt = src.byteindex(GT, from) || @len
          @next_gt = gt
        end
        lt = @next_lt
        if lt < from
          lt = src.byteindex(LT, from) || @len
          @next_lt = lt
        end
        return judge_unclean_value(index, id, rule) if gt < to || lt < to || (!quoted && double_quote?(from, to))
      end
      quoted && @name_to[index] == from - 2 ? AS_IS : REQUOTED
    end

    def double_quote?(from, to)
      while from < to
        return true if @src.getbyte(from) == 34

        from += 1
      end
      false
    end

    # The protocol is what comes before the first `:`, unless there is a `/` or `#` before that.
    def protocol_accepted?(list, from, to)
      return true if list.any

      src = @src
      pos = from
      while pos < to
        byte = src.getbyte(pos)
        return list.slash if byte == 47
        return list.hash if byte == 35

        if byte == 58
          names = list.names
          index = 0
          while index < names.size
            return true if same_name?(from, pos, names[index])

            index += 1
          end
          return false
        end
        pos += 1
      end
      false
    end

    # The same decision for a value that has to be decoded or escaped, or may have to.
    def judge_unclean_value(index, id, rule)
      value = without_bom(@src.byteslice(@value_from[index], @value_to[index] - @value_from[index]))
      value = clean_value(value)
      return UNTOUCHED if value.empty?

      if rule == Policy::ALLOWED
        return REMOVED if value.include?(SCHEME)
      else
        return REMOVED unless protocol_allowed?(@protocol_lists[rule - Policy::PROTOCOLS], value)
      end
      value = id == Policy::HREF ? escape_href(value) : escape_value(value)
      from = @value_from[index]
      if @src.getbyte(from - 1) == 34 && @name_to[index] == from - 2 && value.bytesize == @value_to[index] - from &&
          @src.byteslice(from, value.bytesize) == value
        return AS_IS
      end

      @new_value[index] = value
      REPLACED
    end

    # Writes the current tag from @fate, copying what can be copied in one piece.
    def write_filtered_tag(pos)
      src = @src
      edge = @name_end
      written = false
      index = 0
      while index < @attribute_count
        fate = @fate[index]
        if fate != REMOVED
          written = true
          from = @name_from[index]
          if from != edge + 1 || src.getbyte(edge) != 32
            copy_until(edge)
            if src.getbyte(from - 1) == 32
              @mark = from - 1
            else
              write(SPACE)
              @mark = from
            end
          end
          if fate == REQUOTED || fate == REPLACED
            copy_until(@name_to[index])
            write(EQUALS_QUOTE)
            if fate == REQUOTED
              @mark = @value_from[index]
              copy_until(@value_to[index])
            else
              write(@new_value[index])
            end
            write(QUOTE)
            @mark = @raw_to[index]
          end
          edge = @raw_to[index]
        end
        index += 1
      end
      copy_until(edge)
      write(@self_closing ? (written ? SPACED_SELF_CLOSE : SELF_CLOSE) : GT)
      @mark = pos
    end

    # Attributes that need the general treatment: repeated ones, and names other than letters and dashes.
    def sanitize_unusual_attributes(tag, lt, pos)
      index = 0
      while index < @attribute_count
        # after `x/=y`, the `=y` is an attribute of its own, but not after `x =y`
        @suspicious = true if @src.getbyte(@name_from[index]) == 61
        index += 1
      end
      begin_editing(tag, lt)
      return false unless filter_attributes(tag)

      if @tag_edited
        copy_until(lt)
        write_start_tag
        @mark = pos
      end
      true
    end
  end
end
