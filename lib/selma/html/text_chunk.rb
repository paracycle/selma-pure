# frozen_string_literal: true

module Selma
  class HTML
    # The piece of text a handler's `handle_text_chunk` is called with. A run of text may come in several pieces.
    class TextChunk < Unit
      def to_s
        require_live("to_s")
        utf8(@engine.chunk_text)
      end
      alias_method :content, :to_s

      # :data, :rc_data, :raw_text, :script, :plain_text or :cdata_section
      def text_type
        require_live("text_type")
        @engine.text_type_name
      end

      def removed?
        require_live("is_removed")
        @engine.chunk_removed ? true : false
      end

      def before(text, as:)
        require_live!
        @engine.insert_before_chunk(encoded(text, as))
        to_s
      end

      def after(text, as:)
        require_live!
        @engine.insert_after_chunk(encoded(text, as))
        to_s
      end

      def replace(text, as:)
        require_live!
        inserted = encoded(text, as)
        text = Coercion.utf8(text)
        @engine.replace_chunk(inserted, text.b)
        text.dup
      end
    end
  end
end
