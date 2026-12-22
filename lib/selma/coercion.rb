# frozen_string_literal: true

module Selma
  # Argument conversion with the results and exceptions of the native extension.
  module Coercion # :nodoc:
    class << self
      # Returns *value* as a String holding valid UTF-8, the way Selma turns a Ruby argument into a Rust string.
      def utf8(value)
        value = String.try_convert(value) || raise(TypeError, "no implicit conversion of #{describe(value)} into String")
        encoding = value.encoding
        if encoding == Encoding::UTF_8
          return value if value.valid_encoding?
        elsif value.ascii_only?
          return value.dup.force_encoding(Encoding::UTF_8)
        elsif encoding == Encoding::US_ASCII
          value = value.dup.force_encoding(Encoding::UTF_8)
          return value if value.valid_encoding?
        else
          return transcode(value)
        end
        raise EncodingError, "invalid byte sequence in UTF-8"
      end

      def array(value)
        Array.try_convert(value) || raise(TypeError, "no implicit conversion of #{value.class} into Array")
      end

      def hash(value)
        Hash.try_convert(value) || raise(TypeError, "no implicit conversion of #{value.class} into Hash")
      end

      private

      def transcode(value)
        raise EncodingError if value.encoding == Encoding::BINARY

        value.encode(Encoding::UTF_8)
      rescue EncodingError
        raise EncodingError, "expected utf-8, got #{value.encoding.name}"
      end

      def describe(value)
        case value
        when nil then "nil"
        when true then "true"
        when false then "false"
        else value.class.name
        end
      end
    end
  end

  private_constant :Coercion
end
