# frozen_string_literal: true

require "selma/tags"
require "selma/matcher"
require "selma/ruby_3_2" if RUBY_VERSION < "3.3"

using Selma::SourceRange if RUBY_VERSION < "3.3"

module Selma
  # One pass over an HTML string: a port of the part of lol-html that Selma uses, as a single forward scan.
  #
  # Nothing is tokenized into objects. The scan works on byte offsets into @src, and input that stays as it is remains
  # one pending range, starting at @mark, that is copied to @out only when something around it changes.
  #
  # lol-html parses in one of two modes, and Selma never signals the end of the input. The mode therefore decides what
  # happens to an unfinished token at the end: the lexer (@lexing) drops everything from the start of the token, while
  # the tag scanner only holds back an open tag or a partly matched keyword and lets the rest through.
  #
  # An engine keeps its state in instance variables that are all set up here, runs one string at a time, and is reused.
  class Engine # :nodoc:

    # What a pass does.
    SANITIZE = 0 # sanitize, without handlers
    REWRITE = 1  # run handlers, after sanitizing if there is a policy
    RECHECK = 2  # look for disallowed elements a handler or a removal brought together

    LT = "<".b.freeze
    GT = ">".b.freeze
    BRACKET = "]".b.freeze
    DASHES = "--".b.freeze
    DOCTYPE = "DOCTYPE".b.freeze
    CDATA_START = "[CDATA[".b.freeze
    PUBLIC_KEYWORD = "PUBLIC".b.freeze
    SYSTEM_KEYWORD = "SYSTEM".b.freeze
    SCRIPT_KEYWORD = "SCRIPT".b.freeze
    ESCAPED_LT = "&lt;".b.freeze
    SPACE = " ".b.freeze
    EMPTY = "".b.freeze

    # Tokens handled per call of `data`, so that a single large document reaches compiled code early.
    BATCH = 64

    # The states of `script`.
    SCRIPT_DATA = 0
    ESCAPE_START = 1
    ESCAPED = 2
    ESCAPED_DASH_DASH = 3
    DOUBLE_ESCAPED_START = 4
    DOUBLE_ESCAPED = 5
    DOUBLE_ESCAPED_DASH_DASH = 6
    DOUBLE_ESCAPED_LESS_THAN = 7
    DOUBLE_ESCAPED_END_NAME = 8
    DOUBLE_ESCAPED_END = 9

    def initialize(plan)
      @policy = plan.policy
      @src = EMPTY
      @len = 0
      @out = EMPTY
      @capacity = 0
      @mark = 0
      @consumed = 0
      @pass = SANITIZE
      @emitting = true
      @lexing = true
      @state = Tags::DATA
      @text_type = Tags::DATA
      @next_lt = -1
      @slash_comment = 0
      @slash_comment_end = -1
      setup_attributes
      setup_tree
      setup_sanitizing
      setup_rewriting(plan)
      setup_memory(plan)
    end

    # Returns the rewritten *html*, a String of valid UTF-8, as a new String.
    def run(html)
      sanitizing = @handlers.empty? && !@general
      out = pass(html, sanitizing ? SANITIZE : REWRITE)
      if @policy && @policy.escape_tagfilter && (@suspicious || !sanitizing) && escapeworthy_start_tag?(out)
        out = pass(out, RECHECK)
      end
      out.force_encoding(Encoding::UTF_8)
    end

    private

    def pass(html, kind)
      start_pass(html, kind)
      pos = 0
      while pos >= 0
        state = @state
        pos = if state == Tags::DATA || state == Tags::DATA_AS_OTHER
          kind == REWRITE ? data(pos) : plain_data(pos)
        elsif state == Tags::SCRIPT
          script(pos)
        elsif state == Tags::CDATA
          cdata(pos)
        elsif state == Tags::PLAINTEXT
          text(pos, @len) if @text_mask != 0 && pos < @len
          finish(@len)
        else
          raw_text(pos)
        end
      end
      finish_pass
    end

    def start_pass(html, kind)
      @src = html.dup.force_encoding(Encoding::BINARY)
      @len = @src.bytesize
      @out = EMPTY
      @capacity = 0
      @mark = 0
      @pass = kind
      @emitting = true
      @state = Tags::DATA
      @text_type = Tags::DATA
      @next_lt = -1
      @slash_comment_end = -1
      reset_attributes
      reset_tree
      reset_sanitizing
      reset_rewriting
      reset_memory
      @lexing = kind == SANITIZE || (kind == REWRITE && !@policy.nil?)
    end

    def finish_pass
      if @capacity == 0
        out = @emitting && @consumed > @mark ? @src.byteslice(@mark, @consumed - @mark) : String.new
      else
        copy_until(@consumed) if @emitting
        out = @out
      end
      charge_leftover(@len - @consumed)
      forget_rewriting
      @src = EMPTY
      @out = EMPTY
      out
    end

    # Ends the scan. Input from *consumed* on is an unfinished token and is dropped.
    def finish(consumed)
      @consumed = consumed
      -1
    end

    # ---- output ------------------------------------------------------------------------------------------------------

    # Copies the pending input up to *pos*, where the next pending range starts.
    def copy_until(pos)
      mark = @mark
      size = pos - mark
      return if size <= 0

      @mark = pos
      used = @out.bytesize
      grow_output(used + size) if used + size > @capacity
      @out.bytesplice(used, 0, @src, mark, size)
    end

    def write(string)
      grow_output(string.bytesize) if @capacity == 0
      @out << string
    end

    # The same for an ASCII character, which costs a third of that.
    def write_byte(byte)
      grow_output(1) if @capacity == 0
      @out << byte
    end

    # bytesplice reallocates to the exact size when it runs out of room, so room is made here, in larger steps.
    def grow_output(size)
      @capacity = @capacity == 0 ? @len + 64 : @capacity * 2
      @capacity = size * 2 if @capacity < size
      out = String.new(capacity: @capacity)
      out << @out
      @out = out
    end

    # Leaves out the token from *from* to *to*.
    def drop(from, to)
      return unless @emitting

      copy_until(from)
      @mark = to
    end

    # ---- tokenizer: data ---------------------------------------------------------------------------------------------

    def data(pos)
      src = @src
      len = @len
      count = 0
      while count < BATCH
        count += 1
        lt = @next_lt
        if lt < pos
          lt = pos < len && src.getbyte(pos) == 60 ? pos : src.byteindex(LT, pos) || len
          @next_lt = lt
        end
        text(pos, lt) if lt > pos && @text_mask > 0
        if lt >= len - 1
          # see `slash_comment`
          return finish(lt == len && pos == @slash_comment_end && !@lexing ? @slash_comment : lt)
        end

        byte = src.getbyte(lt + 1)
        letter = byte | 32
        if letter >= 97 && letter <= 122
          pos = start_tag(lt)
        elsif byte == 47
          pos = slash(lt)
        elsif byte == 33
          pos = comment?(lt) ? comment(lt, lt + 4) : markup_declaration(lt)
        elsif byte == 63
          pos = bogus_comment(lt, lt + 2)
        else
          less_than(lt, lt + 1)
          pos = lt + 1
        end
        return pos unless pos >= 0 && @state == Tags::DATA
      end
      pos
    end

    # `data` without handlers, when text is of no interest.
    def plain_data(pos)
      src = @src
      len = src.bytesize
      count = 0
      while count < BATCH
        count += 1
        lt = @next_lt
        if lt < pos
          # a tag often follows right after another, and then a search costs more than a look
          lt = pos < len && src.getbyte(pos) == 60 ? pos : src.byteindex(LT, pos) || len
          @next_lt = lt
        end
        if lt >= len - 1
          # see `slash_comment`
          return finish(lt == len && pos == @slash_comment_end && !@lexing ? @slash_comment : lt)
        end

        byte = src.getbyte(lt + 1)
        letter = byte | 32
        if letter >= 97 && letter <= 122
          pos = plain_start_tag(lt)
        elsif byte == 47
          letter = lt + 2 < len ? src.getbyte(lt + 2) | 32 : 0
          pos = letter >= 97 && letter <= 122 ? plain_end_tag(lt) : slash(lt)
        elsif byte == 33
          pos = comment?(lt) ? comment(lt, lt + 4) : markup_declaration(lt)
        elsif byte == 63
          pos = bogus_comment(lt, lt + 2)
        else
          less_than(lt, lt + 1)
          pos = lt + 1
        end
        return pos unless pos >= 0 && @state == Tags::DATA
      end
      pos
    end

    # After `</`.
    def slash(lt)
      pos = lt + 2
      return finish(lt) if pos >= @len

      byte = @src.getbyte(pos)
      if letter?(byte)
        @pass == REWRITE ? end_tag(lt) : plain_end_tag(lt)
      elsif byte == 62
        @text_open = false
        pos + 1
      else
        slash_comment(lt, pos)
      end
    end

    # `</ x>`. The tag scanner goes on taking this for an open tag until the next `<`, and drops everything after it when
    # the input ends first.
    def slash_comment(lt, pos)
      pos = bogus_comment(lt, pos)
      return finish(lt) if pos < 0

      @suspicious = true if @emitting
      @slash_comment = lt
      @slash_comment_end = pos
    end

    # A piece of text that starts with `<`.
    def less_than(from, to)
      if @text_mask != 0
        text(from, to)
      elsif @policy && @pass != RECHECK && @text_type <= Tags::RCDATA && @emitting
        # Selma escapes a `<` that is text wherever entities are decoded: when the node next to it is removed, it could
        # become part of a tag.
        copy_until(from)
        write(ESCAPED_LT)
        @mark = from + 1
      end
    end

    # ---- tokenizer: comments, doctypes and CDATA sections --------------------------------------------------------------

    def comment?(lt)
      lt + 3 < @len && @src.getbyte(lt + 2) == 45 && @src.getbyte(lt + 3) == 45
    end

    # After `<!`.
    def markup_declaration(lt)
      pos = lt + 2
      held = @lexing ? lt : pos
      match = keyword(pos, DASHES)
      return finish(held) if match < 0
      return comment(lt, pos + 2) if match > 0

      match = keyword(pos, DOCTYPE)
      return finish(held) if match < 0
      return doctype(lt, pos + 7) if match > 0

      match = exact_keyword(pos, CDATA_START)
      return finish(held) if match < 0
      return bogus_comment(lt, pos) if match == 0 || @namespace == NS_HTML

      @suspicious = true if @emitting
      @text_open = false
      @state = Tags::CDATA
      @text_type = Tags::CDATA
      pos + 7
    end

    # Compares the input at *pos* with an uppercase *keyword*, ignoring case. 1: found, 0: not there, -1: the input ends
    # before that is certain.
    def keyword(pos, keyword)
      size = keyword.bytesize
      index = 0
      while index < size
        return -1 if pos + index >= @len

        expected = keyword.getbyte(index)
        byte = @src.getbyte(pos + index)
        return 0 unless byte == expected || (expected >= 65 && byte == expected + 32)

        index += 1
      end
      1
    end

    def exact_keyword(pos, keyword)
      size = keyword.bytesize
      return 1 if @src.byteslice(pos, size) == keyword

      pos + size > @len && keyword.start_with?(@src.byteslice(pos, size)) ? -1 : 0
    end

    # After `<!--`.
    def comment(lt, pos)
      finish_comment(lt, comment_end(pos))
    end

    # The offset after the end of the comment whose text starts at *pos*, or -1.
    def comment_end(pos)
      src = @src
      len = @len
      return pos + 1 if pos < len && src.getbyte(pos) == 62
      return pos + 2 if pos + 1 < len && src.getbyte(pos) == 45 && src.getbyte(pos + 1) == 62

      while (dashes = src.byteindex(DASHES, pos))
        pos = dashes + 2
        pos += 1 while pos < len && src.getbyte(pos) == 45
        return -1 if pos >= len

        byte = src.getbyte(pos)
        return pos + 1 if byte == 62
        return pos + 2 if byte == 33 && pos + 1 < len && src.getbyte(pos + 1) == 62
      end
      -1
    end

    # `<!x>`, `<?x>` and `</ x>`; *pos* is where the closing `>` may be first.
    def bogus_comment(lt, pos)
      gt = @src.byteindex(GT, pos)
      finish_comment(lt, gt ? gt + 1 : -1)
    end

    def finish_comment(lt, pos)
      return finish(@lexing ? lt : @len) if pos < 0

      @text_open = false
      drop(lt, pos) if @policy && @pass != RECHECK && !@policy.allow_comments
      pos
    end

    # After `<!DOCTYPE`. Every doctype state ends at the first `>`, quoted or not.
    def doctype(lt, pos)
      gt = @src.byteindex(GT, pos)
      return finish(@lexing ? lt : doctype_held_from(pos)) unless gt

      @text_open = false
      drop(lt, gt + 1) if @policy && @pass != RECHECK && !@policy.allow_doctype
      gt + 1
    end

    # In an unfinished doctype the tag scanner only holds back a partial PUBLIC or SYSTEM after the name.
    def doctype_held_from(pos)
      pos = skip_whitespace(pos)
      pos += 1
      pos += 1 while pos < @len && !whitespace?(@src.getbyte(pos))
      pos = skip_whitespace(pos)
      return @len if pos >= @len

      keyword(pos, PUBLIC_KEYWORD) < 0 || keyword(pos, SYSTEM_KEYWORD) < 0 ? pos : @len
    end

    def skip_whitespace(pos)
      pos += 1 while pos < @len && whitespace?(@src.getbyte(pos))
      pos
    end

    def whitespace?(byte)
      byte <= 32 && (byte == 32 || (byte <= 13 && byte >= 9 && byte != 11))
    end

    def letter?(byte)
      letter = byte | 32
      letter >= 97 && letter <= 122
    end

    def cdata(pos)
      src = @src
      len = @len
      while (bracket = src.byteindex(BRACKET, pos))
        text(pos, bracket) if @text_mask != 0 && bracket > pos
        return finish(@lexing ? bracket : len) if bracket + 1 >= len

        if src.getbyte(bracket + 1) == 93
          return finish(@lexing ? bracket : bracket + 1) if bracket + 2 >= len

          if src.getbyte(bracket + 2) == 62
            @text_open = false
            @state = Tags::DATA
            @text_type = Tags::DATA
            return bracket + 3
          end
        end
        text(bracket, bracket + 1) if @text_mask != 0
        pos = bracket + 1
      end
      text(pos, len) if @text_mask != 0 && pos < len
      finish(len)
    end

    # ---- tokenizer: the content of text elements -----------------------------------------------------------------------

    # Everything up to the end tag of a <title>, <style> and the like is text.
    def raw_text(pos)
      src = @src
      len = @len
      while true
        lt = @next_lt
        if lt < pos
          lt = src.byteindex(LT, pos) || len
          @next_lt = lt
        end
        text(pos, lt) if @text_mask != 0 && lt > pos
        return finish_raw_text(lt) if lt >= len - 1

        pos = lt + 1
        if src.getbyte(pos) == 47
          pos = text_end_tag(lt)
          return finish_raw_text(lt) if pos < 0
          return leave_text(lt) if pos == lt
        end
        less_than(lt, pos)
      end
    end

    def finish_raw_text(consumed)
      # the output may now end in a `<` that was text only because of what came after it
      @suspicious = true if @state == Tags::RAWTEXT
      finish(consumed)
    end

    # Looks for the end tag of the text element at the `</` at *lt*. Returns *lt* when it is there, -1 when the input
    # ends too early to tell, and otherwise the offset up to which the characters were taken for a tag name.
    def text_end_tag(lt)
      src = @src
      len = src.bytesize
      from = lt + 2
      pos = from
      while pos < len
        byte = src.getbyte(pos)
        letter = byte | 32
        break unless letter >= 97 && letter <= 122

        pos += 1
      end
      return -1 if pos >= len
      return pos unless byte == 62 || byte == 47 || whitespace?(byte)

      same_name?(from, pos, Tags::NAMES[@text_tag]) ? lt : pos
    end

    def leave_text(lt)
      @pass == REWRITE ? end_tag(lt) : plain_end_tag(lt)
    end

    # Whether the input between two offsets is *name*, which is lowercase, in any case.
    def same_name?(from, to, name)
      size = name.bytesize
      return false unless to - from == size

      src = @src
      src.bytesize
      index = 0
      while index < size
        byte = src.getbyte(from + index)
        expected = name.getbyte(index)
        return false unless byte == expected || (byte | 32 == expected && expected >= 97 && expected <= 122)

        index += 1
      end
      true
    end

    # Script content, where `<!--` starts a mode in which a nested <script> hides one </script>.
    #
    # *from* is where the text not yet reported starts. *tag* is where the tag scanner believes a tag to have started,
    # or -1; like lol-html, it is not always reset when that turns out to be wrong.
    def script(pos)
      src = @src
      len = @len
      state = SCRIPT_DATA
      from = pos
      tag = -1
      while true
        if state == SCRIPT_DATA
          lt = src.byteindex(LT, pos)
          if lt.nil?
            text(from, len) if @text_mask != 0 && from < len
            return finish(@lexing || tag < 0 ? len : tag)
          end
          text(from, lt) if @text_mask != 0 && from < lt
          from = tag = lt
          pos = lt + 1
          return finish(lt) if pos >= len

          byte = src.getbyte(pos)
          if byte == 33
            tag = -1
            pos += 1
            state = ESCAPE_START
            next
          elsif byte == 47
            pos = text_end_tag(lt)
            return finish(lt) if pos < 0
            return leave_text(lt) if pos == lt
          end
          tag = -1
          text(lt, pos) if @text_mask != 0
          from = pos
        elsif state == ESCAPE_START
          match = keyword(pos, DASHES)
          return finish_script(from, tag, pos) if match < 0

          if match > 0
            pos += 2
            state = ESCAPED_DASH_DASH
          else
            text(from, pos) if @text_mask != 0
            from = pos
            state = SCRIPT_DATA
          end
        elsif state == ESCAPED || state == ESCAPED_DASH_DASH
          if state == ESCAPED
            pos = script_text_end(pos)
            match = keyword(pos, DASHES)
            return finish_script(from, tag, pos) if match < 0

            if match > 0
              pos += 2
              state = ESCAPED_DASH_DASH
              next
            end
          elsif pos >= len
            return finish_script(from, tag, len)
          end
          byte = src.getbyte(pos)
          if byte == 60
            text(from, pos) if @text_mask != 0 && from < pos
            from = tag = lt = pos
            state = ESCAPED
            pos += 1
            match = keyword(pos, SCRIPT_KEYWORD)
            return finish(lt) if match < 0

            if match > 0
              tag = -1
              pos += 6
              state = DOUBLE_ESCAPED_START
              next
            end
            if src.getbyte(pos) == 47
              pos = text_end_tag(lt)
              return finish(lt) if pos < 0
              return leave_text(lt) if pos == lt

              byte = src.getbyte(pos)
              tag = -1 if pos == lt + 2 || byte == 62 || byte == 47 || whitespace?(byte)
            else
              tag = -1
            end
            text(lt, pos) if @text_mask != 0
            from = pos
          elsif state == ESCAPED
            pos += 1
          elsif byte == 45
            pos += 1
          elsif byte == 62
            text(from, pos) if @text_mask != 0 && from < pos
            from = pos
            state = SCRIPT_DATA
          else
            pos += 1
            state = ESCAPED
          end
        elsif state == DOUBLE_ESCAPED || state == DOUBLE_ESCAPED_END_NAME
          pos = script_text_end(pos) if state == DOUBLE_ESCAPED
          match = keyword(pos, state == DOUBLE_ESCAPED ? DASHES : SCRIPT_KEYWORD)
          return finish_script(from, tag, pos) if match < 0

          if state == DOUBLE_ESCAPED_END_NAME
            pos += 6 if match > 0
            state = match > 0 ? DOUBLE_ESCAPED_END : DOUBLE_ESCAPED
          elsif match > 0
            pos += 2
            state = DOUBLE_ESCAPED_DASH_DASH
          else
            if src.getbyte(pos) == 60
              text(from, pos) if @text_mask != 0 && from < pos
              from = pos
              state = DOUBLE_ESCAPED_LESS_THAN
            end
            pos += 1
          end
        else
          return finish_script(from, tag, len) if pos >= len

          byte = src.getbyte(pos)
          if state == DOUBLE_ESCAPED_DASH_DASH
            if byte == 62
              text(from, pos) if @text_mask != 0 && from < pos
              from = pos
              state = SCRIPT_DATA
              next
            end
            pos += 1
            if byte == 60
              state = DOUBLE_ESCAPED_LESS_THAN
            elsif byte != 45
              state = DOUBLE_ESCAPED
            end
          elsif state == DOUBLE_ESCAPED_LESS_THAN
            if byte == 47
              pos += 1
              state = DOUBLE_ESCAPED_END_NAME
            else
              state = DOUBLE_ESCAPED
            end
          else
            ends = byte == 62 || byte == 47 || whitespace?(byte)
            pos += 1 if ends
            # both states end the same way and lead to opposite sides
            state = (state == DOUBLE_ESCAPED_START) == ends ? DOUBLE_ESCAPED : ESCAPED
          end
        end
      end
    end

    # Where the text of an escaped script may change state next: at a dash, a `<`, or the end of the input.
    def script_text_end(pos)
      src = @src
      len = src.bytesize
      while pos < len
        byte = src.getbyte(pos)
        break if byte == 60 || byte == 45

        pos += 1
      end
      pos
    end

    # The input ended inside an escaped script; *held* is where a partly matched keyword starts.
    def finish_script(from, tag, held)
      return finish(from) if @lexing

      finish(tag >= 0 && tag < held ? tag : held)
    end

    # ---- the final pass ------------------------------------------------------------------------------------------------

    # Whether the output may hold a start tag of an element the final pass looks for. A prefix is enough.
    def escapeworthy_start_tag?(html)
      @src = html
      @len = html.bytesize
      pos = 0
      while (lt = html.byteindex(LT, pos))
        pos = lt + 1
        return true if escapeworthy_name?(pos)
      end
      false
    end

    def escapeworthy_name?(pos)
      return false if pos >= @len

      first = @src.getbyte(pos) | 32
      # the first letters of the names below
      return false unless first == 115 || first == 116 || first == 105 || first == 110 || first == 112 || first == 120

      names = ESCAPEWORTHY_NAMES
      index = 0
      while index < names.size
        name = names[index]
        return true if pos + name.bytesize <= @len && same_name?(pos, pos + name.bytesize, name)

        index += 1
      end
      false
    end

    ESCAPEWORTHY_NAMES = Tags::NAMES.select { |name| Tags::FLAGS[Tags.index(name)] & Tags::ESCAPEWORTHY != 0 }.freeze
    private_constant :ESCAPEWORTHY_NAMES

    # ---- memory limit ------------------------------------------------------------------------------------------------

    # The sizes lol-html charges for on a 64-bit machine.
    OPEN_ELEMENT_SIZE = 104
    ATTRIBUTE_SIZE = 56
    FIRST_CAPACITY = 8

    def setup_memory(plan)
      @memory_limit = plan.memory_limit
      @preallocated = plan.preallocated
      @memory_used = 0
      @stack_capacity = 0
    end

    def reset_memory
      @memory_used = @preallocated
      @stack_capacity = 0
    end

    def charge(bytes)
      return unless @memory_limit

      @memory_used += bytes
      raise RuntimeError, "MemoryLimitExceeded(MemoryLimitExceededError)" if @memory_used > @memory_limit
    end

    def grow_stack
      added = @stack_capacity == 0 ? FIRST_CAPACITY : @stack_capacity
      charge(added * OPEN_ELEMENT_SIZE)
      @stack_capacity += added
    end

    # Charges for the attribute list of the tag just scanned and returns its size.
    def charge_attributes
      return 0 if @attribute_count == 0

      capacity = FIRST_CAPACITY
      capacity *= 2 while capacity < @attribute_count
      charge(capacity * ATTRIBUTE_SIZE)
      capacity * ATTRIBUTE_SIZE
    end

    # The input ended in a start tag. The tag scanner tracks and opens an element as soon as its name tells what matches,
    # and the lexer keeps attributes. *opened* says whether the name was enough, *lexed* whether the lexer got the tag.
    def charge_unfinished_tag(tag, name_from, opened, lexed)
      foreign_root = tag == Tags::SVG || tag == Tags::MATH
      unless @lexing || foreign_root
        leave_foreign_content if Tags::FLAGS[tag] & Tags::LEAVES_FOREIGN != 0
        track_point(tag, name_from) if @namespace == NS_HTML && inside_point? && Tags::FLAGS[tag] & Tags::NOT_ANCESTOR == 0
      end
      foreign = @namespace != NS_HTML || foreign_root
      grow_stack if opened && @depth == @stack_capacity && !foreign && Tags::FLAGS[tag] & Tags::VOID == 0
      charge_attributes if lexed
    end

    def charge_leftover(size)
      charge(size - @preallocated) if size > @preallocated
    end
  end

  private_constant :Engine
end

require "selma/engine/ancestry"
require "selma/engine/attributes"
require "selma/engine/escaping"
require "selma/engine/tree"
require "selma/engine/sanitizing"
require "selma/engine/matching"
require "selma/engine/rewriting"
