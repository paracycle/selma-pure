# frozen_string_literal: true

require "selma/coercion"

module Selma
  class HTML
    # Shared by the objects handlers receive. They only work while the handler they were made for runs.
    class Unit # :nodoc:
      FREED = "called `Result::unwrap()` on an `Err` value: \"The object has been freed and can't be used anymore.\""

      def initialize(engine, serial)
        @engine = engine
        @serial = serial
      end

      def inspect
        Kernel.instance_method(:to_s).bind_call(self)
      end

      private

      def live?
        @engine.live == @serial
      end

      def require_live(name)
        raise "`#{name}` is not available" unless live?
      end

      # The native extension ends the process here.
      def require_live!
        raise FREED unless live?
      end

      # What *text* looks like in the output.
      def encoded(text, as)
        text = Coercion.utf8(text)
        raise TypeError, "no implicit conversion of #{as.class} into Symbol" unless as.is_a?(Symbol)
        raise "unknown symbol `#{as.name.inspect}`" unless as == :text || as == :html

        @engine.encode_content(text, as == :text)
      end

      def utf8(string)
        string.frozen? ? String.new(string, encoding: Encoding::UTF_8) : string.force_encoding(Encoding::UTF_8)
      end
    end
    private_constant :Unit
  end
end

require "selma/html/element"
require "selma/html/end_tag"
require "selma/html/text_chunk"
