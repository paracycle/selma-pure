# frozen_string_literal: true

require "test_helper"

# The final pass takes what follows `<noscript x=>` for text, like browsers and like lol-html after `<noscript x=1>`. After
# `<noscript x=>` itself lol-html loses track, so this is not in the recorded results.
class FinalPassTest < Minitest::Test
  class Handler
    SELECTOR = Selma::Selector.new(match_element: "p")

    def initialize(html)
      @html = html
    end

    def selector
      SELECTOR
    end

    def handle_element(element)
      element.set_inner_content(@html, as: :html)
    end
  end

  def final_pass(html)
    sanitizer = Selma::Sanitizer.new(Selma::Sanitizer::Config::RELAXED)
    Selma::Rewriter.new(sanitizer: sanitizer, handlers: [Handler.new(html)]).rewrite("<p></p>").delete_prefix("<p>").delete_suffix("</p>")
  end

  def test_noscript_that_ends_in_an_equals_sign
    [
      "<script></script></noscript><script>alert(1)</script>", # the native gem lets this script through
      "<svg></noscript><![CDATA[><script>alert(1)</script>]]>",
      "<!--</noscript>--><script>alert(1)</script>",
      "<b title='</noscript><script>alert(1)</script>'>",
      "<script>text</script>",
    ].each do |html|
      expected = final_pass("<noscript x=1>#{html}")

      assert_equal(expected, final_pass("<noscript x=>#{html}").sub("x=>", "x=1>"))
      refute_match(%r{</noscript>.*<script}, expected)
    end
  end
end
