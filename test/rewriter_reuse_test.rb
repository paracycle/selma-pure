# frozen_string_literal: true

require "test_helper"

# A rewriter keeps engines for reuse. None of that may show.
class RewriterReuseTest < Minitest::Test
  class Handler
    SELECTOR = Selma::Selector.new(match_element: "*", match_text_within: "*")

    def initialize(&block)
      @block = block
    end

    def selector
      SELECTOR
    end

    def handle_element(element)
      @block.call(element)
    end

    def handle_text_chunk(text)
      @block.call(text)
    end
  end

  def sanitizer
    Selma::Sanitizer.new(Selma::Sanitizer::Config::RELAXED)
  end

  def test_state_does_not_carry_over
    rewriter = Selma::Rewriter.new(sanitizer: sanitizer)
    endings = ["<svg><desc>", "<select>", "<script><!--", "<my-tag><p", "<title>x", "<svg><![CDATA[", "<foo><b>"]
    endings.each do |html|
      rewriter.rewrite(html)

      assert_equal("<p>a</p></my-tag><style><b></style>&lt;", rewriter.rewrite("<p>a</p></my-tag><style><b></style><<foo>"))
    end
    assert_raises(RuntimeError) { rewriter.rewrite("<select><svg><xmp>") }
    assert_equal("<title>x</title>", rewriter.rewrite("<title>x</title>"))
  end

  def test_a_handler_may_use_its_own_rewriter
    rewriter = nil
    handler = Handler.new do |unit|
      next if unit.is_a?(Selma::HTML::TextChunk) || unit.tag_name != "div"

      unit.before(rewriter.rewrite("<i>inner</i>"), as: :html)
      unit["seen"] = unit.tag_name
    end
    rewriter = Selma::Rewriter.new(sanitizer: sanitizer, handlers: [handler])

    assert_equal("<i>inner</i><div seen=\"div\">x</div>", rewriter.rewrite("<div>x</div>"))
  end

  def test_threads_share_a_rewriter
    handler = Handler.new do |unit|
      Thread.pass
      unit.replace(unit.to_s.upcase, as: :text) if unit.is_a?(Selma::HTML::TextChunk)
    end
    rewriter = Selma::Rewriter.new(sanitizer: sanitizer, handlers: [handler])
    results = Array.new(8) do |index|
      Thread.new { Array.new(20) { rewriter.rewrite("<p><b>text#{index}</b> x</p>") }.uniq }
    end.map(&:value)

    assert_equal(Array.new(8) { |index| ["<p><b>TEXT#{index}</b> X</p>"] }, results)
  end

  def test_objects_stop_working_when_their_handler_returns
    kept = []
    rewriter = Selma::Rewriter.new(sanitizer: nil, handlers: [Handler.new { |unit| kept << unit }])
    rewriter.rewrite("<div><p a=1>x</p></div>")
    rewriter.rewrite("<ul><li b=2>y</li></ul>")
    paragraph = kept[1]

    assert_equal(["div"], paragraph.ancestors)
    assert_empty(paragraph.attributes)
    assert_nil(paragraph.remove)
    [:tag_name, :removed?, :self_closing?, :remove_and_keep_content].each do |name|
      assert_raises(RuntimeError) { paragraph.public_send(name) }
    end
    assert_raises(RuntimeError) { kept[2].to_s }
  end

  def test_leaving_a_handler_with_throw_is_an_error
    rewriter = Selma::Rewriter.new(sanitizer: nil, handlers: [Handler.new { throw(:out) }])

    catch(:out) { assert_raises(RuntimeError) { rewriter.rewrite("<p>x</p>") } }
  end

  def test_the_input_is_left_alone
    html = "<p>a</p><script>b</script>".dup
    result = Selma::Rewriter.new(sanitizer: sanitizer).rewrite(html)
    result << "!"

    assert_equal("<p>a</p><script>b</script>", html)
    unchanged = "<p>a</p>"
    result = Selma::Rewriter.new(sanitizer: sanitizer).rewrite(unchanged)

    refute_predicate(result, :frozen?)
    refute_same(unchanged, result)
    assert_equal(Encoding::UTF_8, result.encoding)
  end
end
