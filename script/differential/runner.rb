# frozen_string_literal: true

require "selma"

module Differential
  # Runs a test case against whichever Selma is loaded. The result is the output, or the class of the exception, along
  # with everything the handlers saw.
  class Runner
    class Handler
      def initialize(spec, log, name)
        options = { match_element: spec[:element], match_text_within: spec[:text], ignore_text_within: spec[:ignore] }
        @selector = Selma::Selector.new(**options.compact)
        @spec = spec
        @log = log
        @name = name
        @calls = 0
      end

      attr_reader :selector

      def handle_element(element)
        observe(element)
        return unless (@calls += 1) % @spec[:every] == 0

        @spec[:element_steps].each { |step| perform(element, step) }
        observe(element) unless @spec[:element_steps].empty?
      end

      def handle_text_chunk(text)
        @log << [@name, text.to_s, text.text_type, text.removed?]
        return unless (@calls += 1) % @spec[:every] == 0

        @spec[:text_steps].each { |step| perform(text, step) }
        @log << [@name, text.content, text.removed?]
      end

      private

      def observe(element)
        @log << [@name, element.tag_name, element.attributes.to_a, element.ancestors, element.removed?, element.self_closing?]
      end

      def perform(target, step)
        name, *arguments = step
        raise "handler" if name == :raise

        result = if arguments.size == 2 && name != :[]=
          target.public_send(name, arguments[0], as: arguments[1])
        else
          target.public_send(name, *arguments)
        end
        # an attribute without a value has no location, which is what Selma documents but not what the newest lol-html says
        result = nil if name == :attribute_source_location && result && result[:value].nil?
        @log << [@name, name, result]
      rescue RuntimeError => error
        raise if error.message == "handler"

        @log << [@name, name, error.message]
      end
    end

    class EndTagHandler < Handler
      def on_end_tag(end_tag)
        @log << [@name, :end_tag, end_tag.tag_name]
        raise "handler" if @spec[:end_tag] == :raise
      end
    end

    class << self
      def call(test_case)
        log = []
        begin
          output = rewriter(test_case, log).rewrite(test_case[:html])
          [:output, output.b, output.encoding.name, log]
        rescue StandardError => error
          [:error, error.class.name, message(error), log]
        end
      end

      private

      # Selma's own messages are part of the comparison where they do not carry a Rust or Ruby object description.
      def message(error)
        error.message[/\A(?:ParsingAmbiguity|MemoryLimitExceeded|Could not parse|expected utf-8|invalid byte).*/m]
      end

      def rewriter(test_case, log)
        config = test_case[:sanitizer]
        config = Selma::Sanitizer::Config.const_get(config) if config.is_a?(Symbol)
        options = { sanitizer: config && Selma::Sanitizer.new(config) }
        options[:handlers] = test_case[:handlers].each_with_index.map do |spec, index|
          (spec[:end_tag] ? EndTagHandler : Handler).new(spec, log, index)
        end
        options[:options] = { memory: test_case[:memory] } if test_case[:memory]
        Selma::Rewriter.new(**options)
      end
    end
  end
end
