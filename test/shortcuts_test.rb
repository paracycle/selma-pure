# frozen_string_literal: true

require "test_helper"
require_relative "oracle/cases"
require_relative "../script/differential/generator"
require_relative "../script/differential/runner"

# Sanitizing takes shortcuts that rewriting in general does not: they must not change the result.
class ShortcutsTest < Minitest::Test
  def both_ways(test_case)
    shortcut = Differential::Runner.call(test_case)
    Selma::Rewriter.general_path_only = true
    [shortcut, Differential::Runner.call(test_case)]
  ensure
    Selma::Rewriter.general_path_only = false
  end

  def test_recorded_cases
    OracleCases.all.each do |name, test_case|
      shortcut, general = both_ways(test_case)

      assert_equal(general, shortcut, name)
    end
  end

  def test_generated_cases
    2000.times do |seed|
      test_case = Differential::Generator.new(seed).call
      shortcut, general = both_ways(test_case)

      assert_equal(general, shortcut, "seed #{seed}: #{test_case.inspect}")
    end
  end

  def test_benchmark_documents
    Differential::Generator::DOCUMENTS.each do |path|
      html = File.read(path)[0, 400_000].scrub
      [:RELAXED, :BASIC, :DEFAULT].each do |config|
        shortcut, general = both_ways({ html: html, sanitizer: config, handlers: [] })

        assert_equal(general, shortcut, "#{path} with #{config}")
      end
    end
  end
end
