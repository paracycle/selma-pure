# frozen_string_literal: true

module Differential
  # Shrinks a failing test case while a block says it still fails.
  class Reducer
    def initialize(test_case, &fails)
      @case = test_case
      @fails = fails
    end

    def call
      loop do
        before = Marshal.dump(@case)
        reduce_handlers
        reduce_config
        reduce_html
        break if Marshal.dump(@case) == before
      end
      @case
    end

    private

    def try(candidate)
      return false unless @fails.call(candidate)

      @case = candidate
      true
    end

    def reduce_html
      size = @case[:html].size / 2
      while size >= 1
        at = 0
        while at < @case[:html].size
          html = @case[:html].dup
          html.slice!(at, size)
          at += size unless try(@case.merge(html: html))
        end
        size /= 2
      end
    end

    def reduce_handlers
      (@case[:handlers].size - 1).downto(0) do |index|
        handlers = @case[:handlers].dup
        handlers.delete_at(index)
        next if try(@case.merge(handlers: handlers))

        [:element, :text, :ignore, :end_tag].each { |key| try_handler(index) { |handler| handler.except(key) } }
        try_handler(index) { |handler| handler.merge(every: 1) }
        [:element_steps, :text_steps].each do |key|
          (@case[:handlers][index][key].size - 1).downto(0) do |step|
            try_handler(index) { |handler| handler.merge(key => handler[key].dup.tap { |steps| steps.delete_at(step) }) }
          end
        end
      end
      try(@case.merge(memory: nil)) if @case[:memory]
      try(@case.merge(sanitizer: nil)) if @case[:sanitizer] && !@case[:handlers].empty?
    end

    def try_handler(index)
      handlers = @case[:handlers].dup
      changed = yield handlers[index]
      return if changed == handlers[index]

      handlers[index] = changed
      try(@case.merge(handlers: handlers))
    end

    def reduce_config
      return unless @case[:sanitizer].is_a?(Hash)

      @case[:sanitizer].each_key do |key|
        next if try(@case.merge(sanitizer: @case[:sanitizer].except(key)))

        reduce_value(@case[:sanitizer][key]) { |value| try(@case.merge(sanitizer: @case[:sanitizer].merge(key => value))) }
      end
    end

    def reduce_value(value, &try)
      case value
      when Array
        value.dup.each do |item|
          smaller = value - [item]
          value = smaller if try.call(smaller)
        end
      when Hash
        value.dup.each_key do |key|
          smaller = value.except(key)
          if try.call(smaller)
            value = smaller
          else
            reduce_value(value[key]) do |inner|
              changed = value.merge(key => inner)
              try.call(changed) && value = changed
            end
          end
        end
      end
    end
  end
end
