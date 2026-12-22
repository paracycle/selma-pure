# frozen_string_literal: true

require "selma/entities"

using Selma::SourceRange if RUBY_VERSION < "3.3"

module Selma
  class Engine
    # Decoding and encoding of attribute values and inserted content, on binary strings that hold UTF-8.

    BOM = "\u{FEFF}".b.freeze
    REPLACEMENT_CHARACTER = "\u{FFFD}".b.freeze
    TEXT_ESCAPES = { "&" => "&amp;", "<" => "&lt;", ">" => "&gt;" }.freeze
    VALUE_ESCAPES = { "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;" }.freeze
    LEADING_WHITESPACE = /\A\p{White_Space}+/
    REFERENCE = /&(?:#(?:([0-9]{1,8})(?![0-9])|[xX]([0-9a-fA-F]{1,8})(?![0-9a-fA-F]))(?!\z);?|([A-Za-z0-9]{2,31});)/n

    # HREF_SAFE.getbyte(b) is 1 for the bytes that stay as they are in an `href`.
    HREF_SAFE = (0..255).map do |byte|
      byte < 128 && byte.chr.match?(%r{[A-Za-z0-9!#$%()*+,\-./:;=?@^_~]}) ? 1 : 0
    end.pack("C*").freeze

    # What a byte becomes in an `href`, and in any other value.
    HREF_BYTES = Array.new(256) do |byte|
      if HREF_SAFE.getbyte(byte) == 1 then byte.chr
      elsif byte == 38 then "&amp;"
      elsif byte == 39 then "&#x27;"
      else format("%%%02X", byte)
      end.b.freeze
    end.freeze
    VALUE_BYTES = Array.new(256) { |byte| VALUE_ESCAPES.fetch(byte.chr, byte.chr).b.freeze }.freeze

    # Returned by `decode_reference`.
    NO_REFERENCE = -1
    DECODED_STRING = -2

    private

    # Content given `as: :text`.
    def escape_text(string)
      string.match?(/[&<>]/n) ? string.gsub(/[&<>]/n, TEXT_ESCAPES) : string
    end

    # What Selma puts into an attribute.
    def escape_value(string)
      string.gsub(/[&<>"]/n, VALUE_ESCAPES)
    end

    def escape_href(string)
      out = String.new(capacity: string.bytesize + 16)
      string.each_byte do |byte|
        if HREF_SAFE.getbyte(byte) == 1
          out << byte
        elsif byte == 38
          out << "&amp;"
        elsif byte == 39
          out << "&#x27;"
        else
          out << format("%%%02X", byte)
        end
      end
      out
    end

    # A value as Selma judges it: without leading whitespace, and with character references decoded.
    def clean_value(string)
      first = string.getbyte(0)
      if first && (first <= 32 || first >= 128)
        string = string.dup.force_encoding(Encoding::UTF_8).sub(LEADING_WHITESPACE, "").b
      end
      string.include?("&") ? decode_references(string) : string
    end

    # Decodes like the `escapist` crate, which is stricter than HTML: a named reference needs its semicolon, and a
    # numeric one must have at most 8 digits and something after it.
    def decode_references(string)
      string.gsub(REFERENCE) do |match|
        if $1
          character($1.to_i)
        elsif $2
          character($2.hex)
        else
          ENTITIES.fetch($3, match)
        end
      end
    end

    def character(code)
      return REPLACEMENT_CHARACTER if code == 0 || (code >= 0xD800 && code <= 0xE000) || code >= 0x110000

      [code].pack("U").b
    end

    # ---- the same for a value in the input, in place -----------------------------------------------------------------

    # Decodes the character reference at the `&` at *pos* in a value that ends at *to*. Returns an ASCII character,
    # DECODED_STRING when the result is in @reference, or NO_REFERENCE; and leaves the end of the reference in
    # @reference_end.
    def decode_reference(pos, to)
      src = @src
      from = pos += 1
      return NO_REFERENCE if pos >= to

      byte = src.getbyte(pos)
      return decode_numeric_reference(pos + 1, to) if byte == 35

      while (byte >= 97 && byte <= 122) || (byte >= 65 && byte <= 90) || (byte >= 48 && byte <= 57)
        pos += 1
        return NO_REFERENCE if pos >= to

        byte = src.getbyte(pos)
      end
      return NO_REFERENCE if byte != 59 || pos - from < 2 || pos - from > 31

      @reference_end = pos + 1
      character = markup_character(from, pos - from)
      return character if character > 0

      @reference = ENTITIES[src.byteslice(from, pos - from)]
      return NO_REFERENCE if @reference.nil?

      @reference.bytesize == 1 ? @reference.getbyte(0) : DECODED_STRING
    end

    # The four references that markup needs, without a string to look them up. Returns 0 for others.
    def markup_character(from, size)
      src = @src
      first = src.getbyte(from)
      if size == 2
        return 0 unless src.getbyte(from + 1) == 116

        first == 108 ? 60 : (first == 103 ? 62 : 0)
      elsif first == 97
        size == 3 && src.getbyte(from + 1) == 109 && src.getbyte(from + 2) == 112 ? 38 : 0
      elsif first == 113 && size == 4
        src.getbyte(from + 1) == 117 && src.getbyte(from + 2) == 111 && src.getbyte(from + 3) == 116 ? 34 : 0
      else
        0
      end
    end

    # *pos* is after the `&#`.
    def decode_numeric_reference(pos, to)
      src = @src
      return NO_REFERENCE if pos >= to

      hexadecimal = src.getbyte(pos) | 32 == 120
      pos += 1 if hexadecimal
      from = pos
      code = 0
      while pos < to
        byte = src.getbyte(pos)
        if byte >= 48 && byte <= 57
          digit = byte - 48
        elsif hexadecimal && ((byte >= 97 && byte <= 102) || (byte >= 65 && byte <= 70))
          digit = (byte | 32) - 87
        else
          break
        end
        pos += 1
        return NO_REFERENCE if pos - from > 8

        code = (code * (hexadecimal ? 16 : 10)) + digit
      end
      return NO_REFERENCE if pos == from || pos >= to

      @reference_end = src.getbyte(pos) == 59 ? pos + 1 : pos
      return code if code > 0 && code < 128

      @reference = character(code)
      DECODED_STRING
    end

    # The decoded value, in a buffer that is used again.
    def decode_value(from, to)
      src = @src
      buffer = @buffer
      buffer.clear
      while (amp = src.byteindex(AMPERSAND, from)) && amp < to
        code = decode_reference(amp, to)
        after = code == NO_REFERENCE ? amp + 1 : @reference_end
        amp += 1 if code == NO_REFERENCE
        buffer.bytesplice(buffer.bytesize, 0, src, from, amp - from) if amp > from
        if code == DECODED_STRING
          buffer << @reference
        elsif code >= 0
          buffer << code
        end
        from = after
      end
      buffer.bytesplice(buffer.bytesize, 0, src, from, to - from)
      buffer
    end

    # Whether a value can be judged as it is in the input, because decoding it would not change the verdict.
    def judged_undecoded?(from, to, rule)
      src = @src
      if rule == Policy::ALLOWED
        # only `://` matters, which numbers, `&colon;` and `&sol;` can stand for
        while (from = src.byteindex(AMPERSAND, from)) && from < to
          from += 1
          byte = from < to ? src.getbyte(from) : 0
          next unless byte == 35 || byte == 99 || byte == 115

          code = decode_reference(from - 1, to)
          return false if code == 58 || code == 47
        end
      else
        # only what comes before the first of these matters
        while from < to
          byte = src.getbyte(from)
          return true if byte == 58 || byte == 47 || byte == 35
          return false if byte == 38

          from += 1
        end
      end
      true
    end

    # Goes over the pending value from *from* to *to* and replaces what is written differently after decoding and
    # encoding it. The value starts at @value_start.
    def write_escaped(from, to, href)
      src = @src
      pos = @value_start
      if pos != from
        copy_until(from)
        @mark = pos
      end
      escapes = href ? HREF_BYTES : VALUE_BYTES
      while pos < to
        byte = src.getbyte(pos)
        if href ? HREF_SAFE.getbyte(byte) == 1 : byte != 38 && byte != 60 && byte != 62 && byte != 34
          pos += 1
          next
        end

        after = pos + 1
        if byte == 38 && (code = decode_reference(pos, to)) != NO_REFERENCE
          after = @reference_end
          if code == DECODED_STRING
            copy_until(pos)
            if href
              @reference.each_byte { |decoded| write(HREF_BYTES[decoded]) }
            else
              # `&nvlt;` and `&nvgt;` stand for a `<` or `>` and a combining character
              first = @reference.getbyte(0)
              write(first == 60 || first == 62 ? escape_value(@reference) : @reference)
            end
            @mark = pos = after
            next
          end
          byte = code
        end
        escaped = escapes[byte]
        unless bytes_at?(pos, after, escaped, false)
          copy_until(pos)
          write(escaped)
          @mark = after
        end
        pos = after
      end
    end

    # Selma leaves out whitespace at the start of a value, and encoding_rs a byte order mark before that.
    def skip_leading_whitespace(from, to)
      src = @src
      from += 3 if src.getbyte(from) == 0xEF && src.getbyte(from + 1) == 0xBB && src.getbyte(from + 2) == 0xBF
      while from < to
        byte = src.getbyte(from)
        if byte <= 32
          return from if byte != 32 && (byte < 9 || byte > 13)

          from += 1
        elsif byte < 0xC2 || byte > 0xE3
          return from
        else
          size = unicode_whitespace_size(byte, from)
          return from if size == 0

          from += size
        end
      end
      from
    end

    # The size of the whitespace character at *pos* outside of ASCII, or 0.
    def unicode_whitespace_size(first, pos)
      src = @src
      second = src.getbyte(pos + 1)
      return second == 0x85 || second == 0xA0 ? 2 : 0 if first == 0xC2
      return 0 if first < 0xE1

      third = src.getbyte(pos + 2)
      space = if first == 0xE2
        if second == 0x80
          third <= 0x8A || third == 0xA8 || third == 0xA9 || third == 0xAF
        else
          second == 0x81 && third == 0x9F
        end
      elsif first == 0xE1
        second == 0x9A && third == 0x80
      else
        second == 0x80 && third == 0x80
      end
      space ? 3 : 0
    end

    # encoding_rs drops a byte order mark at the start of whatever it decodes.
    def without_bom(string)
      string.getbyte(0) == 0xEF && string.start_with?(BOM) ? string.byteslice(3, string.bytesize) : string
    end
  end
end
