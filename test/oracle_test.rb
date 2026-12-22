# frozen_string_literal: true

require "test_helper"
require "json"
require_relative "oracle/cases"
require_relative "../script/differential/runner"

# The results of the native gem, recorded by script/record.
class OracleTest < Minitest::Test
  EXPECTED = JSON.parse(File.read(File.expand_path("oracle/expected.json", __dir__)))
  CASES = OracleCases.all

  def test_every_case_is_recorded
    assert_equal(CASES.keys, EXPECTED.keys)
  end

  CASES.each do |name, test_case|
    define_method("test_#{name}") do
      assert_equal(EXPECTED.fetch(name), OracleCases.normalize(Differential::Runner.call(test_case)))
    end
  end
end
