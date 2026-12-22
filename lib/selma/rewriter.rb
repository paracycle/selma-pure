# frozen_string_literal: true

require "selma/coercion"
require "selma/html"
require "selma/sanitizer"
require "selma/selector"
require "selma/engine"

module Selma
  class Rewriter
    # What an Engine needs to know about a rewriter.
    Plan = Struct.new(
      :policy, :handlers, :callable, :text_callable, :matcher, :ignored_by_tag, :ignored_by_name, :memory_limit, :preallocated, :general
    )
    private_constant :Plan

    NOT_GIVEN = Object.new.freeze
    private_constant :NOT_GIVEN

    # The size of lol-html's parsing buffer, which counts towards the memory limit.
    PREALLOCATED = 1024
    # Without a limit there is nothing to count.
    UNLIMITED = 2**64 - 1
    private_constant :PREALLOCATED, :UNLIMITED

    class << self
      # Makes new rewriters take the general path for everything, so tests can compare the shortcuts with it.
      attr_accessor :general_path_only # :nodoc:
    end
    self.general_path_only = false

    # sanitizer - a Selma::Sanitizer that cleans the HTML first, or nil. Without the argument it is one with the default
    #             config.
    # handlers  - objects with a `selector` and `handle_element`, `handle_text_chunk` or `on_end_tag`, called in order.
    # options   - { memory: { max_allowed_memory_usage:, preallocated_parsing_buffer_size: } }
    def initialize(sanitizer: NOT_GIVEN, handlers: NOT_GIVEN, options: NOT_GIVEN)
      sanitizer = Sanitizer.new if NOT_GIVEN.equal?(sanitizer)
      unless sanitizer.nil? || sanitizer.is_a?(Sanitizer)
        raise TypeError, "no implicit conversion of #{sanitizer.class} into Selma::Sanitizer"
      end

      handlers = NOT_GIVEN.equal?(handlers) ? [] : Coercion.array(handlers).dup
      options = Coercion.hash(options) unless NOT_GIVEN.equal?(options)
      selectors = handlers.map { |handler| selector_of(handler) }
      raise ArgumentError, "Must provide a sanitizer or a handler" if sanitizer.nil? && handlers.empty?

      limit, preallocated = NOT_GIVEN.equal?(options) ? [UNLIMITED, PREALLOCATED] : memory_options(options)
      if preallocated > limit
        raise ArgumentError, "max_allowed_memory_usage must be greater than preallocated_parsing_buffer_size"
      end

      @plan = plan(sanitizer, handlers, selectors, limit, preallocated)
      @engines = []
    end

    # Returns *html* sanitized and rewritten, as a new String.
    def rewrite(html)
      html = Coercion.utf8(html)
      # handlers may call the rewriter again and other threads may use it, so an engine belongs to one call at a time
      engine = @engines.pop || Engine.new(@plan)
      finished = false
      begin
        output = engine.run(html)
        finished = true
      rescue Exception => error # rubocop:disable Lint/RescueException
        finished = true
        engine.expire
        raise unless engine.calling

        raise RuntimeError, handler_failure(engine.calling, error)
      ensure
        unless finished
          # a handler left with `throw`
          engine.expire
          raise RuntimeError, handler_failure(engine.calling, nil) if engine.calling
        end
      end
      @engines.push(engine)
      output
    end

    def inspect
      Kernel.instance_method(:to_s).bind_call(self)
    end

    private

    def selector_of(handler)
      unless handler.respond_to?(:selector, true)
        raise NoMethodError,
          "Could not call #selector on #{handler.class.name.inspect}; is this an object that defines it?"
      end

      begin
        selector = handler.__send__(:selector)
      rescue Exception => error # rubocop:disable Lint/RescueException
        raise TypeError, "Error instantiating selector: Error(Exception(#{error.inspect}))"
      end
      return selector if selector.is_a?(Selector)

      raise TypeError, "Error instantiating selector: Error(Error(TypeError, " \
        "\"no implicit conversion of #{selector.class} into Selma::Selector\"))"
    end

    def memory_options(options)
      limit = UNLIMITED
      preallocated = PREALLOCATED
      options.each do |key, value|
        raise TypeError, "no implicit conversion of #{key.class} into Symbol" unless key.is_a?(Symbol)

        value = Coercion.hash(value)
        raise ArgumentError, "Unknown option: #{key.name.inspect}" unless key == :memory

        limit = memory_option(value, :max_allowed_memory_usage, limit, UNLIMITED)
        preallocated = memory_option(value, :preallocated_parsing_buffer_size, preallocated, PREALLOCATED)
      end
      [limit, preallocated]
    end

    def memory_option(options, name, current, default)
      return current unless options.key?(name)

      value = options[name]
      return default unless value.is_a?(Integer)
      raise ArgumentError, "#{name} must be a positive integer" if value.negative? || value > UNLIMITED

      value
    end

    def plan(sanitizer, handlers, selectors, limit, preallocated)
      limit = nil if limit == UNLIMITED
      matcher = Matcher.new
      ignored_by_tag = Array.new(Tags::NAMES.size + 1, 0)
      ignored_by_name = {}
      selectors.each_with_index do |selector, index|
        bit = 1 << index
        matcher.add(selector.element_alternatives, bit, 0) if selector.element_alternatives
        matcher.add(selector.text_alternatives, 0, bit) if selector.text_alternatives
        selector.ignored_names&.each do |name|
          tag = Tags.index(name)
          if tag == Tags::UNKNOWN
            ignored_by_name[name] = ignored_by_name.fetch(name, 0) | bit
          else
            ignored_by_tag[tag] |= bit
          end
        end
      end
      callable = handlers.map { |handler| handler.respond_to?(:handle_element) }
      text_callable = handlers.map { |handler| handler.respond_to?(:handle_text_chunk) }
      Plan.new(
        sanitizer&.policy, handlers.freeze, callable.freeze, text_callable.freeze, matcher.finish, ignored_by_tag.freeze,
        ignored_by_name.freeze, limit, preallocated, self.class.general_path_only || !limit.nil?
      )
    end

    # The message lol-html's error has by the time Selma raises it.
    def handler_failure(calling, error)
      failure = error ? "Exception(#{error.inspect})" : "Jump(Throw)"
      message = case calling
      when :end_tag then error ? error.message : "Throw"
      when :empty_element then "RuntimeError: #{error.message}"
      else "RuntimeError: Error(#{failure})"
      end
      "ContentHandlerError(#{Coercion.rust_debug(message.dup.force_encoding(Encoding::UTF_8).scrub)})"
    end

    # Ruby makes room in an object for as many instance variables as earlier objects of its class had. After this one,
    # every engine has them inside the object and the same shape, which ZJIT's code depends on.
    new(sanitizer: Sanitizer.new({})).rewrite("")
  end
end
