# frozen_string_literal: true

require "selma"

module Differential
  # Runs a test case against whichever Selma is loaded. The result is the output, or the class of the exception, along
  # with everything the handlers saw. A case may have more input in :again, for the same rewriter.
  class Runner
    # What the handlers of a case share: the log, objects they keep, and the rewriter, to call it from a handler.
    Shared = Struct.new(:log, :kept, :rewriter, :nested)

    class Handler
      def initialize(spec, shared, name)
        options = { match_element: spec[:element], match_text_within: spec[:text], ignore_text_within: spec[:ignore] }
        @selector = Selma::Selector.new(**options.compact)
        @spec = spec
        @shared = shared
        @log = shared.log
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
        return public_send(name, target, *arguments) if [:keep, :with_kept, :rewrite_again, :change_result, :change_argument].include?(name)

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
      rescue TypeError, ArgumentError, EncodingError, NoMethodError => error
        @log << [@name, name, error.class.name]
      end

      public

      # ---- steps that are not calls of the object ------------------------------------------------------------------

      def keep(target)
        @shared.kept << target
      end

      # Performs a step on an object kept earlier, by whichever handler. Not every kind has every method.
      def with_kept(_target, index, step)
        kept = @shared.kept[index % @shared.kept.size] unless @shared.kept.empty?
        perform(kept, step) if kept && kept.respond_to?(step.first) && kept.method(step.first).owner != Kernel
      end

      def rewrite_again(_target, html)
        return if @shared.nested

        @shared.nested = true
        begin
          @log << [@name, :nested, @shared.rewriter.rewrite(html)]
        rescue RuntimeError => error
          @log << [@name, :nested, error.class.name]
        ensure
          @shared.nested = false
        end
      end

      # What a caller does to a String it was given must not matter.
      def change_result(target, name, *arguments)
        result = target.public_send(name, *arguments)
        result = result.to_a.flatten.first if result.is_a?(Hash)
        result = result.first if result.is_a?(Array)
        result << "<changed>" if result.is_a?(String) && !result.frozen?
      end

      def change_argument(target, name, *arguments)
        as = arguments.pop if name != :[]= && arguments.size > 1
        arguments = arguments.map(&:dup)
        as ? target.public_send(name, *arguments, as: as) : target.public_send(name, *arguments)
        arguments.each { |argument| argument << "<changed>" }
      end
    end

    class EndTagHandler < Handler
      def on_end_tag(end_tag)
        @log << [@name, :end_tag, end_tag.tag_name]
        raise "handler" if @spec[:end_tag] == :raise

        keep(end_tag) if @spec[:end_tag] == :keep
      end
    end

    class << self
      def call(test_case)
        shared = Shared.new([], [])
        begin
          shared.rewriter = rewriter(test_case, shared)
        rescue StandardError => error
          return [:error, error.class.name, message(error), []]
        end
        result = rewrite(shared, test_case[:html])
        again = test_case[:again]&.map { |html| rewrite(shared, html) }
        again ? result + again : result
      end

      private

      def rewrite(shared, html)
        output = shared.rewriter.rewrite(html)
        [:output, output.b, output.encoding.name, shared.log.dup]
      rescue StandardError => error
        [:error, error.class.name, message(error), shared.log.dup]
      ensure
        shared.log.clear
      end

      # Selma's own messages are part of the comparison where they do not carry a Rust or Ruby object description.
      def message(error)
        error.message[/\A(?:ParsingAmbiguity|MemoryLimitExceeded|Could not parse|expected utf-8|invalid byte).*/m]
      end

      def rewriter(test_case, shared)
        config = test_case[:sanitizer]
        config = Selma::Sanitizer::Config.const_get(config) if config.is_a?(Symbol)
        options = { sanitizer: config && Selma::Sanitizer.new(config) }
        options[:handlers] = test_case[:handlers].each_with_index.map do |spec, index|
          (spec[:end_tag] ? EndTagHandler : Handler).new(spec, shared, index)
        end
        options[:options] = { memory: test_case[:memory] } if test_case[:memory]
        Selma::Rewriter.new(**options)
      end
    end
  end
end
