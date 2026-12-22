# frozen_string_literal: true

require "selma/entities"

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

    # encoding_rs drops a byte order mark at the start of whatever it decodes.
    def without_bom(string)
      string.getbyte(0) == 0xEF && string.start_with?(BOM) ? string.byteslice(3, string.bytesize) : string
    end
  end
end
