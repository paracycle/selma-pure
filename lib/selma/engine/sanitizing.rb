# frozen_string_literal: true

require "selma/sanitizer/policy"

using Selma::SourceRange if RUBY_VERSION < "3.3"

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
    UNTOUCHED = 0 # it has no value to set
    SET = 1       # set to the value it has
    REWRITTEN = 2 # set to the value from @value_start on, with something in it escaped
    REMOVED = 3

    # Returned by `filter_start_tag` for a tag that needs the general treatment.
    UNUSUAL = -2

    # What an open element does to its end tag.
    END_UNCHANGED = 0
    END_REMOVED = 1
    END_REMOVED_WITH_SPACE = 3

    private

    def setup_sanitizing
      @depth = 0
      @open = [] # tag * 16 + what the element does to its end tag
      @open_name = [] # of UNKNOWN elements, see `name_id`
      @open_count = Array.new(Tags::NAMES.size + 1, 0)
      @open_names = Hash.new(0) # how many are open of each
      @unpacked_names = {}
      @buffer = "".b
      @removed_at = -1
      @suspicious = false
      @next_gt = 0
      @next_amp = 0
      @next_scheme = 0
      @value_start = 0
      @reference = nil
      @reference_end = 0
      @filtered_tags = 0
      @seen_in_tag = Array.new(@policy ? @policy.row_size : 0, 0)
      @chosen = []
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
      @protocol_lists = @policy&.protocol_lists
    end

    def reset_sanitizing
      @depth = 0
      @open_count.fill(0)
      @open_names.clear unless @open_names.empty?
      @unpacked_names.clear unless @unpacked_names.empty?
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

      unless @state == Tags::DATA
        @state = Tags::DATA
        @text_type = Tags::DATA
      end

      @attribute_count = 0
      @self_closing = false
      @ends_in_equals = false
      action = @actions[tag]
      emitting = @emitting
      if @src.getbyte(name_end) == 62
        pos = name_end + 1
      else
        filtered = action == Policy::KEEP && emitting && @pass == SANITIZE
        pos = filtered ? filter_start_tag(tag, lt, false) : scan_attributes(name_end, @tree_active || @memory_limit)
        pos = scan_attributes(name_end, true) if pos == UNUSUAL
        return finish(unfinished_plain_start_tag(tag, lt)) if pos < 0
      end

      known = Tags::FLAGS[tag]
      if @tree_active || known & Tags::WATCHED > 0
        namespace = watched_start_tag(tag, lt)
        holds_content = namespace == NS_HTML ? known & Tags::VOID == 0 : !@self_closing
      else
        namespace = NS_HTML
        holds_content = known & Tags::VOID == 0
      end

      end_action = END_UNCHANGED
      if emitting && !(action == Policy::KEEP && @attribute_count == 0 && !(tag == Tags::IFRAME))
        end_action = sanitize_element(tag, lt, pos, holds_content)
      end
      open_element(tag, lt, end_action) if holds_content
      if @memory_limit && @pass == RECHECK && rechecks?(tag, namespace)
        charged = charge_attributes
        @memory_used -= charged
      end
      pos
    end

    # Sanitizes the current start tag and returns what to do with the end tag. Attributes that are still there have not
    # been filtered.
    def sanitize_element(tag, lt, pos, holds_content)
      action = @actions[tag]
      return remove_start_tag(action, lt, pos, holds_content) if action != Policy::KEEP
      return END_UNCHANGED if @pass == RECHECK

      emptied = tag == Tags::IFRAME && holds_content
      @self_closing = false if emptied
      @attribute_count = 0 if @pass == REWRITE && @attribute_count > 0 && filter_start_tag(tag, lt, false) != UNUSUAL
      if @attribute_count > 0 && !sanitize_unusual_attributes(tag, lt, pos)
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
      # although the type of the text is that of the element. It does so for `<noscript x=>` in the final pass as well,
      # and this does not: what follows is text for browsers.
      @suspicious = true
      @state = Tags::DATA_AS_OTHER if @lexing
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
      @open[depth] = (tag * 16) + end_action
      @open_count[tag] += 1
      if tag == Tags::UNKNOWN
        name = name_id(lt + 1)
        @open_name[depth] = name
        @open_names[name] += 1
      end
      @depth = depth + 1
    end

    # An integer for the scanned name of an UNKNOWN tag, which starts at *from*: its key, or a negative number that this
    # string's scan gives it.
    def name_id(from)
      return @name_key if @name_key > 0

      buffer = @buffer
      buffer.bytesplice(0, buffer.bytesize, @src, from, @name_end - from)
      buffer.downcase!
      @unpacked_names[buffer] ||= -1 - @unpacked_names.size
    end

    def plain_end_tag(lt)
      unless @state == Tags::DATA
        @state = Tags::DATA
        @text_type = Tags::DATA
      end
      tag = scan_tag_name(lt + 2)
      name_end = @name_end
      return finish(lt) if name_end < 0

      if @src.getbyte(name_end) == 62
        pos = name_end + 1
      else
        pos = scan_attributes(name_end, false)
        if pos < 0
          # like `finish_raw_text`
          @suspicious = true
          return finish(unfinished_end_tag(tag, lt))
        end
      end
      if @tree_active
        @suspicious = true if @emitting
        tree_end(tag, lt + 2)
      end

      depth = @depth - 1
      end_action = depth < 0 ? -1 : @open[depth] - (tag * 16)
      if end_action >= 0 && end_action < 16 && tag < Tags::UNKNOWN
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
      if end_action > END_UNCHANGED && @emitting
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

        name = name_id(name_from)
        return -1 if @open_names[name] == 0

        depth = @depth - 1
        depth -= 1 until @open[depth] >> 4 == Tags::UNKNOWN && @open_name[depth] == name
      else
        return -1 if @open_count[tag] == 0

        depth = @depth - 1
        depth -= 1 until @open[depth] >> 4 == tag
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
        own = @open[index] & 15
        end_action = own unless own == END_UNCHANGED
        index -= 1
      end
      end_action
    end

    def forget_element(index)
      tag = @open[index] >> 4
      @open_count[tag] -= 1
      @open_names[@open_name[index]] -= 1 if tag == Tags::UNKNOWN
    end

    # ---- unfinished tags at the end of the input -------------------------------------------------------------------

    # The tag scanner lets an unfinished tag through once its name is complete, unless it needs the whole tag.
    def unfinished_plain_start_tag(tag, lt)
      return lt if @lexing

      guard_start(tag)
      lexed = rechecks?(tag, Tags::FLAGS[tag] & Tags::LEAVES_FOREIGN != 0 ? NS_HTML : @namespace)
      charge_unfinished_tag(tag, lt + 1, true, lexed) if @memory_limit
      lexed ? lt : @len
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

      depth.upto(@depth - 1) { |index| return lt if @open[index] & 15 != END_UNCHANGED }
      @len
    end

    # ---- attributes ------------------------------------------------------------------------------------------------

    # Scans the attributes of a start tag that is allowed and filters them on the way, which spares recording them.
    # Returns the offset after the tag, -1 when the input ends inside it, or UNUSUAL, and then the output is as it was
    # before.
    #
    # lol-html writes a tag anew once an attribute was set or removed: with one space before each attribute that is
    # left, and with the values that were set in double quotes. This writes such a tag right away, and takes it back
    # when nothing has changed in the end. *edge* is where the text written so far would end in the input.
    #
    # The first of several attributes with one name gets the value of the last, and one forbidden value removes them all.
    # *repeated* says that `choose_values` has looked for those.
    def filter_start_tag(tag, lt, repeated)
      return UNUSUAL if tag == Tags::META || tag == Tags::IFRAME
      # whether these leave or enter foreign content depends on their attributes
      return UNUSUAL if @tree_active && (tag == Tags::FONT || tag == Tags::UNKNOWN)

      src = @src
      row = tag == Tags::UNKNOWN ? custom_row(lt) : @rows[tag]
      serial = @filtered_tags += 1
      mark = @mark
      used = @out.bytesize
      next_amp = @next_amp
      next_scheme = @next_scheme
      next_gt = @next_gt
      next_lt = @next_lt
      pos = edge = @name_end
      changed = false # an attribute was set or removed
      written = false # an attribute is left
      respaced = false

      while true
        from = next_attribute(pos)
        return rewind(mark, used, lt, -1) if from < 0

        byte = src.getbyte(from)
        break if byte == 62
        # `=` cannot be removed, `<!--` removes the element, and a byte order mark is not seen
        if byte == 61 || byte == 0xEF || (byte == 60 && src.getbyte(from + 1) == 33)
          return rewind(mark, used, lt, UNUSUAL)
        end

        pos = scan_after_name(scan_attribute_name(from))
        return rewind(mark, used, lt, -1) if pos < 0

        id = attribute_id(from)
        rule = id < 0 ? Policy::FORBIDDEN : @rules[row + id]
        if rule == Policy::FORBIDDEN
          fate = REMOVED
        elsif @seen_in_tag[id] == serial
          unless repeated
            rewind(mark, used, lt, 0)
            return filter_repeated(tag, lt, row, next_amp, next_scheme, next_gt, next_lt)
          end
          fate = @chosen[id * 4] == REMOVED ? REMOVED : UNTOUCHED
        else
          @seen_in_tag[id] = serial
          fate = repeated ? choose_value(id) : judge_value(@scanned_value_from, @scanned_value_to, id, rule)
        end

        if fate == REMOVED
          changed = true
          copy_until(edge)
          @mark = edge = @scanned_to
          next
        end

        written = true
        unless from == edge + 1 && src.getbyte(edge) == 32
          respaced = true
          copy_until(edge)
          write_byte(32)
          @mark = from
        end
        if fate > UNTOUCHED
          changed = true
          write_value(fate, id == Policy::HREF) if fate == REWRITTEN || !plainly_quoted?
        end
        edge = @scanned_to
      end

      if changed
        finish_filtered_tag(edge, from, written)
      elsif respaced
        rewind(mark, used, lt, 0)
      end
      from + 1
    end

    # Filters the current tag from the start, in two steps.
    #
    # `judge_value` remembers the next `&` and so on, and only ever looks further ahead. To judge a tag again, it needs
    # what it knew at the start of that tag: *next_amp* and so on. Afterwards it gets back what it has found since, or
    # every such tag would start a search over the rest of the input.
    def filter_repeated(tag, lt, row, next_amp, next_scheme, next_gt, next_lt)
      found_amp = @next_amp
      found_scheme = @next_scheme
      found_gt = @next_gt
      found_lt = @next_lt
      @next_amp = next_amp
      @next_scheme = next_scheme
      @next_gt = next_gt
      @next_lt = next_lt
      chosen = choose_values(row)
      @next_amp = found_amp if found_amp > @next_amp
      @next_scheme = found_scheme if found_scheme > @next_scheme
      @next_gt = found_gt if found_gt > @next_gt
      @next_lt = found_lt if found_lt > @next_lt
      chosen ? filter_start_tag(tag, lt, true) : UNUSUAL
    end

    # Finds the value every allowed attribute in the current tag gets. Returns false for a tag that needs the general
    # treatment, like one with a good value after a forbidden one, which makes lol-html add an attribute.
    def choose_values(row)
      src = @src
      serial = @filtered_tags += 1
      pos = @name_end
      while true
        from = next_attribute(pos)
        return false if from < 0

        byte = src.getbyte(from)
        return true if byte == 62
        return false if byte == 61 || byte == 0xEF || (byte == 60 && src.getbyte(from + 1) == 33)

        pos = scan_after_name(scan_attribute_name(from))
        return false if pos < 0

        id = attribute_id(from)
        rule = id < 0 ? Policy::FORBIDDEN : @rules[row + id]
        next if rule == Policy::FORBIDDEN

        fate = judge_value(@scanned_value_from, @scanned_value_to, id, rule)
        if @seen_in_tag[id] == serial
          next if fate == UNTOUCHED

          if @chosen[id * 4] == REMOVED
            return false unless fate == REMOVED
          end
        end
        @seen_in_tag[id] = serial
        @chosen[id * 4] = fate
        @chosen[(id * 4) + 1] = @scanned_value_from
        @chosen[(id * 4) + 2] = @scanned_value_to
        @chosen[(id * 4) + 3] = @value_start
      end
    end

    # Gives the scanned attribute the value found by `choose_values`.
    def choose_value(id)
      @scanned_value_from = @chosen[(id * 4) + 1]
      @scanned_value_to = @chosen[(id * 4) + 2]
      @value_start = @chosen[(id * 4) + 3]
      @chosen[id * 4]
    end

    # Writes the end of a tag that was changed; *gt* is its `>`.
    def finish_filtered_tag(edge, gt, written)
      if !@self_closing
        return if edge == gt

        copy_until(edge)
        @mark = gt
      elsif written
        return if edge == gt - 2 && @src.getbyte(edge) == 32

        copy_until(edge)
        write_byte(32)
        @mark = gt - 1
      else
        return if edge == gt - 1

        copy_until(edge)
        @mark = gt - 1
      end
    end

    # Whether the attribute is written as `name="value"`.
    def plainly_quoted?
      from = @scanned_value_from
      from == @scanned_name_to + 2 && @src.getbyte(from - 1) == 34
    end

    # Writes the value of an attribute that was set and cannot be copied along with its name.
    def write_value(fate, href)
      from = @scanned_value_from
      to = @scanned_value_to
      quoted = plainly_quoted?
      unless quoted
        name_to = @scanned_name_to
        if @src.getbyte(name_to) == 61
          copy_until(name_to + 1)
          write_byte(34)
        else
          copy_until(name_to)
          write(EQUALS_QUOTE)
        end
        @mark = from
      end
      write_escaped(from, to, href) if fate == REWRITTEN
      return if quoted

      copy_until(to)
      write_byte(34)
      @mark = @scanned_to
    end

    # Takes back what was written of the tag at *lt* since @mark was *mark* and @out had the size *used*. The input before
    # the tag stays written, or many such tags in a row would copy all of it again and again.
    def rewind(mark, used, lt, result)
      written = @out.bytesize - used
      if written > 0
        kept = lt - mark
        @out.bytesplice(used + kept, written - kept, EMPTY)
        mark = lt
      end
      @mark = mark
      result
    end

    # Where the rules for an element outside the tag table start.
    def custom_row(lt)
      rows = @policy.custom_rows
      return 0 if rows.empty?

      rows.fetch(@name_key > 0 ? @name_key : name_string(lt + 1, @name_end), 0)
    end

    # The column of the scanned name, which starts at *from*, in the rules; or -1.
    def attribute_id(from)
      key = @scanned_key
      return long_name_id(from, @scanned_name_to) if key == 0

      keys = @keys
      mask = @key_mask
      slot = (key ^ (key >> 7) ^ (key >> 17)) & mask
      until (found = keys[slot]) == key
        return -1 if found == 0

        slot = (slot + 1) & mask
      end
      @key_ids[slot]
    end

    def long_name_id(from, to)
      names = @policy.long_names
      index = 0
      while index < names.size
        return @policy.first_long_id + index if same_name?(from, to, names[index])

        index += 1
      end
      -1
    end

    # What becomes of an attribute whose name is allowed, by its value.
    def judge_value(from, to, id, rule)
      return UNTOUCHED if from >= to

      src = @src
      first = src.getbyte(from)
      return judge_unclean_value(from, to, id, rule) if first <= 32 || first >= 128

      unless @scanned_plain
        amp = @next_amp
        if amp < from
          amp = src.byteindex(AMPERSAND, from) || @len
          @next_amp = amp
        end
        return judge_unclean_value(from, to, id, rule) if amp < to
      end
      return REMOVED unless clean_value_allowed?(from, to, rule)

      @value_start = from
      needs_escaping?(from, to, id) ? REWRITTEN : SET
    end

    # Whether the config accepts a value that has no character references.
    def clean_value_allowed?(from, to, rule)
      if rule == Policy::ALLOWED
        scheme = @next_scheme
        if scheme < from
          scheme = @src.byteindex(SCHEME, from) || @len
          @next_scheme = scheme
        end
        scheme + 3 > to
      else
        protocol_accepted?(@protocol_lists[rule - Policy::PROTOCOLS], from, to)
      end
    end

    def decoded_value_allowed?(from, to, rule)
      value = decode_value(from, to)
      return !value.include?(SCHEME) if rule == Policy::ALLOWED

      list = @protocol_lists[rule - Policy::PROTOCOLS]
      return true if list.any

      index = 0
      while index < value.bytesize
        byte = value.getbyte(index)
        return list.slash if byte == 47
        return list.hash if byte == 35

        if byte == 58
          value.bytesplice(index, value.bytesize - index, EMPTY)
          value.downcase!
          return list.names.include?(value)
        end
        index += 1
      end
      false
    end

    def needs_escaping?(from, to, id)
      return !safe_in_href?(from, to) if id == Policy::HREF
      return false if @scanned_plain

      src = @src
      gt = @next_gt
      if gt < from
        gt = src.byteindex(GT, from) || @len
        @next_gt = gt
      end
      return true if gt < to

      lt = @next_lt
      if lt < from
        lt = src.byteindex(LT, from) || @len
        @next_lt = lt
      end
      return true if lt < to
      return false if src.getbyte(from - 1) == 34

      double_quote?(from, to)
    end

    def safe_in_href?(from, to)
      src = @src
      safe = HREF_SAFE
      src.bytesize
      while from < to
        return false if safe.getbyte(src.getbyte(from)) == 0

        from += 1
      end
      true
    end

    def double_quote?(from, to)
      src = @src
      src.bytesize
      while from < to
        return true if src.getbyte(from) == 34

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

    # The same decision for a value with leading whitespace or character references, or that may have some.
    def judge_unclean_value(from, to, id, rule)
      from = skip_leading_whitespace(from, to)
      return UNTOUCHED if from >= to

      amp = @next_amp
      if amp < from
        # without this, every such value in a document with no `&` would search the rest of it
        amp = @src.byteindex(AMPERSAND, from) || @len
        @next_amp = amp
      end
      allowed = amp >= to || judged_undecoded?(from, to, rule) ? clean_value_allowed?(from, to, rule) : decoded_value_allowed?(from, to, rule)
      return REMOVED unless allowed

      @value_start = from
      REWRITTEN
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
