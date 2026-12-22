# frozen_string_literal: true

module Selma
  class Selector
    # A port of the parts of the `cssparser` 0.38 tokenizer and the `selectors` 0.41 parser that lol-html accepts.
    # It turns a selector into a list of alternatives. Each alternative is a list of compounds, left to right:
    #
    #   [combinator, tag_tests, attribute_tests]
    #
    # with a combinator of nil (the first compound), :child or :descendant, and tests of the form
    # [negated, kind, *operands]. A compound matches when all its tests hold.
    class CSS # :nodoc:
      # A selector lol-html does not accept.
      class Invalid < StandardError; end

      NESTED_BLOCK_LIMIT = 75
      REPLACEMENT = "\u{FFFD}".b.freeze
      INT_MAX = 2**31 - 1
      INT_MIN = -2**31

      CLOSERS = { function: 41, "(": 41, "[": 93, "{": 125 }.freeze
      OPERATORS = { "=": :equal, "~=": :includes, "|=": :dash, "^=": :prefix, "*=": :substring, "$=": :suffix }.freeze

      # Attributes whose values HTML compares without regard to ASCII case.
      CASELESS_ATTRIBUTES = %w[
        accept accept-charset align alink axis bgcolor charset checked clear codetype color compact declare defer dir
        direction disabled enctype face frame hreflang http-equiv lang language link media method multiple nohref
        noresize noshade nowrap readonly rel rev rules scope scrolling selected shape target text type valign valuetype
        vlink
      ].to_h { |name| [name, true] }.freeze

      class << self
        def parse(source)
          new(source).parse
        end
      end

      def initialize(source)
        @src = source.b
        @len = @src.bytesize
        @pos = 0
        @stops = []  # bytes that end the block being parsed
        @block = nil # closing byte of a block whose opening token was just read
        @depth = 0
      end

      def parse
        selector_list(false)
      end

      private

      def invalid!
        raise Invalid
      end

      # ---- selectors -------------------------------------------------------------------------------------------------

      def selector_list(inside_negation)
        list = []
        loop do
          list << until_before_comma { selector(inside_negation) }
          break if next_token.nil?
        end
        list
      end

      def selector(inside_negation)
        skip_whitespace
        compounds = []
        combinator = nil
        loop do
          tag_tests = []
          attribute_tests = []
          invalid! unless compound(tag_tests, attribute_tests)
          compounds << [combinator, tag_tests, attribute_tests]
          combinator = parse_combinator
          break unless combinator
          # sibling combinators parse but are not supported, and nothing but a compound fits into :not()
          invalid! if combinator == :sibling || inside_negation
        end
        compounds
      end

      def parse_combinator
        any_whitespace = false
        loop do
          state = save
          token = next_with_whitespace
          return if token.nil?

          case token[0]
          when :whitespace then any_whitespace = true
          when :">" then return :child
          when :+, :~ then return :sibling
          else
            restore(state)
            return any_whitespace ? :descendant : nil
          end
        end
      end

      # Returns false when there is no compound selector here.
      def compound(tag_tests, attribute_tests)
        skip_whitespace
        found = type_selector(tag_tests)
        found = true while simple_selector(tag_tests, attribute_tests)
        found
      end

      def type_selector(tag_tests)
        start = save
        token = next_with_whitespace
        return false if token.nil?

        case token[0]
        when :ident
          after = save
          invalid! if next_with_whitespace&.first == :| # no namespace prefix is ever declared
          restore(after)
          tag_tests << [false, :name, token[1]]
        when :*
          after = save
          if next_with_whitespace&.first == :|
            return false unless (name = name_after_bar(true))

            tag_tests << name
          else
            restore(after)
            tag_tests << [false, :any]
          end
        when :|
          return false unless (name = name_after_bar(true))

          tag_tests << [false, :never] << name
        else
          restore(start)
          return false
        end
        true
      end

      def name_after_bar(allow_any)
        token = next_with_whitespace
        return if token.nil?
        return [false, :any] if allow_any && token[0] == :*

        invalid! unless token[0] == :ident
        [false, :name, token[1]]
      end

      def simple_selector(tag_tests, attribute_tests)
        start = save
        token = next_with_whitespace
        case token&.first
        when :id
          attribute_tests << [false, :id, token[1]]
        when :"."
          name = next_with_whitespace
          invalid! unless name&.first == :ident
          attribute_tests << [false, :class, name[1]]
        when :"["
          attribute_tests << nested_block { attribute_selector }
        when :":"
          pseudo_class(tag_tests, attribute_tests)
        else
          restore(start)
          return false
        end
        true
      end

      def pseudo_class(tag_tests, attribute_tests)
        token = next_with_whitespace
        case token&.first
        when :ident
          case token[1].downcase
          when "first-child" then tag_tests << [false, :nth_child, 0, 1]
          when "first-of-type" then tag_tests << [false, :nth_of_type, 0, 1]
          else invalid!
          end
        when :function
          case token[1].downcase
          when "nth-child" then tag_tests << [false, :nth_child, *nested_block { nth }]
          when "nth-of-type" then tag_tests << [false, :nth_of_type, *nested_block { nth }]
          when "not"
            nested_block { selector_list(true) }.each do |((_, tags, attributes))|
              # like lol-html, `:not(a.b)` negates each part, so it means "neither `a` nor `.b`"
              tags.each { |test| tag_tests << negate(test) }
              attributes.each { |test| attribute_tests << negate(test) }
            end
          else invalid!
          end
        else invalid!
        end
      end

      def negate(test)
        [!test[0], *test.drop(1)]
      end

      def attribute_selector
        skip_whitespace
        token = next_with_whitespace
        case token&.first
        when :ident
          name = token[1]
          after = save
          invalid! if next_with_whitespace&.first == :|
          restore(after)
        when :|
          name = name_after_bar(false)&.last || invalid!
        else
          invalid! # `*|name` is a namespaced selector, which lol-html rejects as well
        end
        name = name.downcase
        token = next_token
        return [false, :exists, name] if token.nil?

        operator = OPERATORS[token[0]] || invalid!
        value = next_token
        invalid! unless value && (value[0] == :ident || value[0] == :string)
        [false, operator, name, value[1], case_mode(name)]
      end

      # :sensitive, :insensitive, or :html for "insensitive on HTML elements".
      def case_mode(name)
        token = next_token
        return CASELESS_ATTRIBUTES.key?(name) ? :html : :sensitive if token.nil?

        invalid! unless token[0] == :ident
        case token[1].downcase
        when "i" then :insensitive
        when "s" then :sensitive
        else invalid!
        end
      end

      # ---- An+B ------------------------------------------------------------------------------------------------------

      def nth
        token = next_token || invalid!
        case token[0]
        when :number
          [0, token[1] || invalid!]
        when :dimension
          step = token[1] || invalid!
          case (unit = token[3].downcase)
          when "n" then nth_offset(step)
          when "n-" then nth_unsigned_offset(step, -1)
          else [step, n_dash_digits(unit)]
          end
        when :ident
          case (name = token[1].downcase)
          when "even" then [2, 0]
          when "odd" then [2, 1]
          when "n" then nth_offset(1)
          when "-n" then nth_offset(-1)
          when "n-" then nth_unsigned_offset(1, -1)
          when "-n-" then nth_unsigned_offset(-1, -1)
          else name.start_with?("-") ? [-1, n_dash_digits(name.byteslice(1..))] : [1, n_dash_digits(name)]
          end
        when :+
          token = next_with_whitespace
          invalid! unless token&.first == :ident
          case (name = token[1].downcase)
          when "n" then nth_offset(1)
          when "n-" then nth_unsigned_offset(1, -1)
          else [1, n_dash_digits(name)]
          end
        else invalid!
        end
      end

      def nth_offset(step)
        start = save
        token = next_token
        case token&.first
        when :+ then return nth_unsigned_offset(step, 1)
        when :- then return nth_unsigned_offset(step, -1)
        when :number then return [step, token[1]] if token[1] && token[2]
        end
        restore(start)
        [step, 0]
      end

      def nth_unsigned_offset(step, sign)
        token = next_token
        invalid! unless token&.first == :number && token[1] && !token[2]
        [step, sign * token[1]]
      end

      def n_dash_digits(name)
        invalid! unless name.match?(/\An-[0-9]+\z/n)
        clamp(name.byteslice(1..).to_i)
      end

      def clamp(value)
        value.clamp(INT_MIN, INT_MAX)
      end

      # ---- token stream ----------------------------------------------------------------------------------------------

      def save
        [@pos, @block]
      end

      def restore(state)
        @pos, @block = state
      end

      def skip_whitespace
        finish_block
        while @pos < @len
          case @src.getbyte(@pos)
          when 32, 9, 10, 12, 13 then @pos += 1
          when 47
            break unless comment_here?

            skip_comment
          else break
          end
        end
      end

      def next_token
        skip_whitespace
        next_raw
      end

      def next_with_whitespace
        token = next_raw
        token = next_raw while token && token[0] == :comment
        token
      end

      def next_raw
        finish_block
        return if @pos >= @len || @stops.include?(@src.getbyte(@pos))

        token = read_token
        @block = CLOSERS[token[0]]
        token
      end

      # Skips what is left of a block whose opening token was read but whose content was not.
      def finish_block
        return unless @block

        closer = @block
        @block = nil
        skip_block(closer)
      end

      def skip_block(closer)
        stack = [closer]
        while @pos < @len
          token = read_token
          if token[0] == :close && token[1] == stack.last
            stack.pop
            return if stack.empty?
          end
          opened = CLOSERS[token[0]]
          stack << opened if opened
        end
      end

      def until_before_comma
        outer = @stops
        @stops = outer + [44]
        result = yield
        invalid! unless next_token.nil?
        result
      ensure
        @stops = outer
      end

      def nested_block
        closer = @block
        @block = nil
        invalid! if @depth >= NESTED_BLOCK_LIMIT
        @depth += 1
        outer = @stops
        @stops = [closer]
        result = yield
        invalid! unless next_token.nil?
        skip_block(closer)
        @stops = outer
        @depth -= 1
        result
      end

      # ---- tokenizer -------------------------------------------------------------------------------------------------

      def byte(offset)
        @src.getbyte(@pos + offset)
      end

      def digit?(value)
        !value.nil? && value >= 48 && value <= 57
      end

      def newline?(value)
        value == 10 || value == 13 || value == 12
      end

      def comment_here?
        byte(0) == 47 && byte(1) == 42
      end

      def skip_comment
        finish = @src.byteindex("*/", @pos + 2)
        @pos = finish ? finish + 2 : @len
      end

      def name_byte?(value)
        (value >= 97 && value <= 122) || (value >= 65 && value <= 90) || digit?(value) || value == 95 || value == 45 ||
          value >= 128
      end

      def name_start?(value)
        !value.nil? && ((value >= 97 && value <= 122) || (value >= 65 && value <= 90) || value == 95 || value == 0 ||
          value >= 128)
      end

      def ident_start?
        first = byte(0)
        return false if first.nil?

        case first
        when 45
          second = byte(1)
          # the newline check looks one byte past the dash, at the backslash itself, so it always passes
          name_start?(second) || second == 45 || second == 92
        when 92 then !newline?(byte(1))
        else name_start?(first)
        end
      end

      def advance(count, *token)
        @pos += count
        token
      end

      def symbol_or_match(first, matched)
        byte(1) == 61 ? advance(2, matched) : advance(1, first)
      end

      def read_token
        first = byte(0)
        case first
        when 32, 9, 10, 12, 13
          @pos += 1 while @pos < @len && [32, 9, 10, 12, 13].include?(byte(0))
          [:whitespace]
        when 34, 39 then read_string(first)
        when 35
          @pos += 1
          if ident_start? then [:id, read_name]
          elsif digit?(byte(0)) || byte(0) == 45 then [:hash, read_name]
          else [:"#"]
          end
        when 36 then symbol_or_match(:"$", :"$=")
        when 40 then advance(1, :"(")
        when 41, 93, 125 then advance(1, :close, first)
        when 42 then symbol_or_match(:*, :"*=")
        when 43 then number_here?(1) ? read_number : advance(1, :+)
        when 44 then advance(1, :",")
        when 45
          if number_here?(1) then read_number
          elsif byte(1) == 45 && byte(2) == 62 then advance(3, :cdc)
          elsif ident_start? then read_ident_like
          else advance(1, :-)
          end
        when 46 then digit?(byte(1)) ? read_number : advance(1, :".")
        when 47
          if comment_here?
            skip_comment
            [:comment]
          else
            advance(1, :/)
          end
        when 48..57 then read_number
        when 58 then advance(1, :":")
        when 60 then @src.byteslice(@pos, 4) == "<!--" ? advance(4, :cdo) : advance(1, :<)
        when 64
          @pos += 1
          ident_start? ? [:at, read_name] : [:"@"]
        when 91 then advance(1, :"[")
        when 92 then newline?(byte(1)) ? advance(1, :"\\") : read_ident_like
        when 94 then symbol_or_match(:"^", :"^=")
        when 123 then advance(1, :"{")
        when 124 then symbol_or_match(:|, :"|=")
        when 126 then symbol_or_match(:~, :"~=")
        else name_start?(first) ? read_ident_like : advance(1, first == 62 ? :">" : first == 61 ? :"=" : :delimiter)
        end
      end

      def number_here?(offset)
        digit?(byte(offset)) || (byte(offset) == 46 && digit?(byte(offset + 1)))
      end

      # [:number, integer or nil, signed] or [:dimension, integer or nil, signed, unit]
      def read_number
        start = @pos
        signed = byte(0) == 45 || byte(0) == 43
        @pos += 1 if signed
        @pos += 1 while digit?(byte(0))
        integer = clamp(@src.byteslice(start, @pos - start).to_i)
        if byte(0) == 46 && digit?(byte(1))
          integer = nil
          @pos += 1
          @pos += 1 while digit?(byte(0))
        end
        if (byte(0) == 101 || byte(0) == 69) && (digit?(byte(1)) || ((byte(1) == 43 || byte(1) == 45) && digit?(byte(2))))
          integer = nil
          @pos += 2
          @pos += 1 while digit?(byte(0))
        end
        return advance(1, :percentage) if byte(0) == 37

        ident_start? ? [:dimension, integer, signed, read_name] : [:number, integer, signed]
      end

      def read_ident_like
        name = read_name
        return [:ident, name] unless byte(0) == 40

        @pos += 1
        name.downcase == "url" && skip_unquoted_url ? [:url] : [:function, name]
      end

      # `url(` followed by anything but a quoted string is a single token; no selector can contain one.
      def skip_unquoted_url
        ahead = @pos
        ahead += 1 while ahead < @len && [32, 9, 10, 12, 13].include?(@src.getbyte(ahead))
        return false if [34, 39].include?(@src.getbyte(ahead))

        @pos = ahead
        while @pos < @len
          case byte(0)
          when 41
            @pos += 1
            break
          when 92 then @pos += 2
          else @pos += 1
          end
        end
        @pos = @len if @pos > @len
        true
      end

      def read_name
        name = String.new(encoding: Encoding::BINARY)
        while @pos < @len
          current = byte(0)
          if name_byte?(current)
            name << current
            @pos += 1
          elsif current == 0
            name << REPLACEMENT
            @pos += 1
          elsif current == 92 && !newline?(byte(1))
            @pos += 1
            read_escape(name)
          else
            break
          end
        end
        name
      end

      def read_string(quote)
        value = String.new(encoding: Encoding::BINARY)
        @pos += 1
        while @pos < @len
          current = byte(0)
          return [:bad_string] if newline?(current)

          @pos += 1
          case current
          when quote then return [:string, value]
          when 0 then value << REPLACEMENT
          when 92
            if newline?(byte(0))
              @pos += byte(0) == 13 && byte(1) == 10 ? 2 : 1
            elsif @pos < @len
              read_escape(value)
            end
          else value << current
          end
        end
        [:string, value]
      end

      def read_escape(target)
        first = byte(0)
        if first.nil?
          target << REPLACEMENT
        elsif hex?(first)
          start = @pos
          @pos += 1 while @pos - start < 6 && hex?(byte(0))
          target << code_point(@src.byteslice(start, @pos - start).hex)
          if byte(0) == 13 && byte(1) == 10 then @pos += 2
          elsif [32, 9, 10, 12, 13].include?(byte(0)) then @pos += 1
          end
        elsif first == 0
          target << REPLACEMENT
          @pos += 1
        else
          # the rest of a multi-byte character follows as ordinary name or string bytes
          target << first
          @pos += 1
        end
      end

      def hex?(value)
        !value.nil? && (digit?(value) || (value >= 97 && value <= 102) || (value >= 65 && value <= 70))
      end

      def code_point(value)
        return REPLACEMENT if value == 0 || value > 0x10FFFF || (value >= 0xD800 && value <= 0xDFFF)

        [value].pack("U").b
      end
    end
  end
end
