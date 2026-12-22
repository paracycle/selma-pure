# frozen_string_literal: true

require "selma/coercion"
require "selma/selector/css"

module Selma
  class Selector
    # The parsed alternatives of `match_element` and `match_text_within`, see CSS.
    attr_reader :element_alternatives, :text_alternatives, :ignored_names # :nodoc:

    def initialize(**options)
      unknown = options.keys - [:match_element, :match_text_within, :ignore_text_within]
      unless unknown.empty?
        raise ArgumentError, "unknown keyword#{"s" if unknown.size > 1}: #{unknown.map(&:inspect).join(", ")}"
      end

      element = Coercion.utf8(options[:match_element]) if options.key?(:match_element)
      text = Coercion.utf8(options[:match_text_within]) if options.key?(:match_text_within)
      ignored = Coercion.array(options[:ignore_text_within]).map { |name| Coercion.utf8(name).b } if options.key?(:ignore_text_within)
      if element.nil? && text.nil?
        raise ArgumentError, "Neither `match_element` nor `match_text_within` option given"
      end

      @element_alternatives = parse(element, "match_element")
      @text_alternatives = parse(text, "match_text_within")
      @ignored_names = ignored
    end

    def inspect
      Kernel.instance_method(:to_s).bind_call(self)
    end

    private

    def parse(css, option)
      css && CSS.parse(css)
    rescue CSS::Invalid
      raise ArgumentError, "Could not parse `#{option}` (`#{Coercion.rust_debug(css)}`) as valid CSS"
    end
  end
end
