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

  # Attributes are filtered in the input on one path and as a list of strings on the other.
  def test_attributes
    names = %w[href HREF class title id style alt data-id @click accept-charset aria-describedby <b <!-- =x é "q -]
    values = ["", " ", "a", "a&b", "&amp;", "&lt;&gt;&quot;", "&#39;", "&#x3a;//", "&colon;//x", "&copy;", "&nope;", "&amp", "&#0;", "&#99999999;",
              "http://x/?a=1&amp;b=2", "http&#58;//x", "java&#x09;script:x", " javascript:x", "/a'b", "#é", "a\u3000", "\u3000a", "\u{FEFF}a", "a\"b", "<b>", "://"]
    spaces = [" ", " ", " ", "  ", "\n", "/", " / "]
    config = { elements: ["a"], attributes: { "a" => %w[href class title accept-charset é "q] },
               protocols: { "a" => { "href" => ["http", :relative], "title" => ["javascript"] } } }
    random = Random.new(1)
    20_000.times do
      attributes = Array.new(random.rand(1..5)) do
        value = values.sample(random: random)
        written = case random.rand(6)
        when 0 then ""
        when 1 then "='#{value}'"
        when 2 then "=#{value.delete(" ")}"
        when 3 then " = \"#{value.delete("\"")}\""
        else "=\"#{value.delete("\"")}\""
        end
        spaces.sample(random: random) + names.sample(random: random) + written
      end
      html = "<a title=1><a#{attributes.join}#{["", " ", "/", " /"].sample(random: random)}>x</a>"
      shortcut, general = both_ways({ html: html, sanitizer: random.rand(2) == 0 ? config : :RELAXED, handlers: [] })

      assert_equal(general, shortcut, html)
    end
  end

  # A search that starts over with every tag takes half a minute here, and otherwise it is less than a tenth of a second.
  def test_time_grows_with_the_input
    rewriter = Selma::Rewriter.new(sanitizer: Selma::Sanitizer.new(Selma::Sanitizer::Config::RELAXED))
    ["<a title=1 title=2>", "<a title='1' title='2' =>", "<a =x title=y>", "<a title=\"&amp;\">", "<a href=x title=y>", "<x-y></x-z>",
     "<p\ntitle>", "<p title=\" a\">", "<p title=\"é\">"].each do |tag|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      rewriter.rewrite(tag * 80_000)

      assert_operator(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5, tag)
    end
  end

  def test_time_grows_with_the_input_when_memory_is_limited
    config = { elements: ["svg", "desc", "custom"] }
    rewriter = Selma::Rewriter.new(sanitizer: Selma::Sanitizer.new(config), options: { memory: { max_allowed_memory_usage: 2**40 } })
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    rewriter.rewrite("<svg><desc>#{"<x-y>" * 40_000}")

    assert_operator(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5)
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
