# frozen_string_literal: true

require_relative "samples"

# Cases whose results are recorded from the native gem by script/record, so the suite does not need it.
# They are in the form script/differential/runner.rb takes.
module OracleCases
  EVERYTHING = {
    elements: %w[a b p div span title textarea style script svg math iframe select noscript xmp plaintext foo desc mi],
    attributes: { all: %w[href src title class id data-x], "a" => ["name"] },
    protocols: { "a" => { "href" => ["http", :relative] } },
    escape_tagfilter: false,
  }.freeze
  FILTERED = EVERYTHING.merge(escape_tagfilter: true).freeze

  class << self
    # Name => case
    def all
      cases = {}
      sanitizing.each { |name, (config, html)| cases["sanitize: #{name}"] = { html: html, sanitizer: config, handlers: [] } }
      configs.each { |name, config| cases["config: #{name}"] = { html: "<b x=1>b</b> <B>B</B> <foo>f</foo><p>p</p><!-- c --><!DOCTYPE x>", sanitizer: config, handlers: [] } }
      unfinished.each_with_index do |html, index|
        text = "x#{html}"
        cases["end of input #{index}, scanning: #{html}"] = { html: text, sanitizer: nil, handlers: [handler(element: "nothing")] }
        cases["end of input #{index}, lexing: #{html}"] = { html: text, sanitizer: nil, handlers: [handler(text: "*")] }
        cases["end of input #{index}, inside: #{html}"] = { html: "<b>#{html}", sanitizer: nil, handlers: [handler(text: "b")] }
        cases["end of input #{index}, sanitizing: #{html}"] = { html: text, sanitizer: EVERYTHING, handlers: [] }
      end
      selectors.each_with_index do |css, index|
        cases["selector #{index}: #{css}"] = { html: SELECTOR_HTML, sanitizer: nil, handlers: [handler(element: css, steps: [[:[]=, "hit", "1"]])] }
      end
      handling.each { |name, test_case| cases["handlers: #{name}"] = { sanitizer: nil }.merge(test_case) }
      encodings.each { |name, html| cases["encoding: #{name}"] = { html: html, sanitizer: :RELAXED, handlers: [] } }
      SAMPLES.each_with_index { |test_case, index| cases["sample #{index}: #{test_case[:html][0, 40]}"] = test_case }
      cases
    end

    private

    def handler(element: nil, text: nil, steps: [], text_steps: [], ignore: nil, end_tag: nil)
      { element: element, text: text, element_steps: steps, text_steps: text_steps, ignore: ignore, end_tag: end_tag, every: 1 }.compact
    end

    def sanitizing
      {
        "removed elements close others" => [:DEFAULT, "<p><foo></p> <div>a<b>b</div>c</b>"],
        "whitespace around void elements" => [:DEFAULT, "a<br>b<hr/>c<li>d</li>e"],
        "text that looks like a tag once its neighbour is gone" => [:RESTRICTED, "<<foo>script>alert(1)<</foo>/script> a < b <3"],
        "comments, doctype and bogus comments" => [:RESTRICTED, "<!DOCTYPE html>a<!-- b -->c<!x>d<?e?>f</ g>h</>i<!-->j<!--->k<!-- l --!>m"],
        "comment hidden in a tag" => [:RELAXED, "<p>a</p><p <!-- x --> title=y>b</p>c"],
        "repeated attributes" => [:RELAXED, "<a href=javascript:x href=/y>1</a><a href=/y href=javascript:x>2</a><a title=1 TITLE=2>3</a>"],
        "attributes that start with an equals sign" => [:RELAXED, "<p =title=x =\" onclick=y title=z>a</p>"],
        "attribute spacing" => [:RELAXED, "<p  title=\"a\"   class='b' id=c hidden/>x</p><img src=\"/a\"/><br /><p\ntitle=\"\"\tclass>y</p>"],
        "values that need escaping" => [:RELAXED, "<p title='a\"b' class=\"a&b\" id=\"<x>\" lang=\"&lt;&#60;&copy;&nope;&amp\">x</p>"],
        "leading whitespace in values" => [:RELAXED, "<p title=\" a\" class=\"\u00A0b\" id=\"\u3000\" lang=\"\u{FEFF}c\">x</p>"],
        "href escaping" => [:RELAXED, "<a href=\"http://x/é?a=1&b=2'(){}[]|\\ ^`\">x</a>"],
        "protocols" => [:RELAXED, %w[http://a HTTP://a mailto:a javascript:a //a /a #a a a:b ://a :a http&#58;//a jav&#x61;script:a].map { |url| "<a href=\"#{url}\">x</a><img src=\"#{url}\" alt=\"#{url}\">" }.join],
        "numeric references" => [:RELAXED, "<p title=\"&#0;&#xD7FF;&#xD800;&#xE000;&#x110000;&#99999999;&#999999999;&#1\">x</p>"],
        "meta charset" => [{ elements: ["meta"], attributes: { "meta" => ["charset", "content"] } }, "<meta charset=latin1><meta charset='utf-8'><meta charset=\"UTF-8\" content='a&b'>"],
        "iframes lose their content" => [EVERYTHING, "<iframe src=x>a<b>c</b></iframe>d<iframe />e</iframe>"],
        "text elements" => [EVERYTHING, "<title>a<b>&lt;</title><style>a<b></style><script>a<!--<script></script>--></script>b<xmp></xm></xmp >c<textarea></TEXTAREA/>d"],
        "text elements that end in an equals sign" => [EVERYTHING, "<title x=>a<b>c</title><style x=>a<b><c>d</style>"],
        "plaintext" => [EVERYTHING, "<p>a<plaintext>b</plaintext><b>c"],
        "svg and math" => [EVERYTHING, "<svg><style><b>x</b></style><![CDATA[a<b>]]c]]]><desc><style><b></style></desc><p>out</p></svg><math><mi><b>y</b></mi><style><b></style></math>"],
        "svg that is removed" => [:RELAXED, "a<svg><p>b</svg>c<style><b></style><svg/>d<svg><g/><title>e</title></svg>f"],
        "integration points" => [EVERYTHING, "<svg><desc><div><desc></desc><p></div></desc><style><b>x</style></svg><style><b>y</style>"],
        "font in svg" => [EVERYTHING, "<svg><font><style><b>x</b></style></font><font color=x><style><b>y</b></style>"],
        "annotation-xml" => [EVERYTHING, "<math><annotation-xml encoding=text/html><style><b></style></annotation-xml><annotation-xml><style><b></style>"],
        "select guards against text elements" => [EVERYTHING, "<select><xmp><script>x</script></select>"],
        "select allows script" => [EVERYTHING, "<select><script>x</script></select><style>y</style>"],
        "frameset guards for good" => [EVERYTHING, "<frameset></frameset><noframes></noframes><style></style>"],
        "templates in select" => [EVERYTHING, "<select><template><template></template></template></select><title>x</title><select><template><title>"],
        "the final pass" => [{ elements: %w[svg b desc], attributes: { all: ["title"] } }, "<svg><title>x</title><desc><title>y</title></desc></svg><b title='<script>'>z</b>"],
        "kept text element that ends early" => [FILTERED, "<b><style><<"],
        "unknown elements" => [{ elements: ["custom"], attributes: { "my-tag" => ["title"], all: ["id"] } }, "<my-tag title=a id=b>x</My-Tag><other title=a id=b>y</other><b>z</b></nope>"],
        "names of 12 and 13 letters" => [{ elements: ["custom"] }, "<abcdefghijkl>a<abcdefghijklm>b</ABCDEFGHIJKLM>c</abcdefghijkl>d<foreignObject>e</foreignobject>"],
        "NUL and control characters" => [:RELAXED, "a\0<p\0>b</p\0><p title=\"\0\u0001\">c\v\f</p>"],
        "empty" => [:RELAXED, ""],
        "a long value and a long text" => [:RELAXED, "<p title=\"#{"é&" * 300}\">#{"x" * 3000}</p>"],
        "kept text element with an unfinished end tag" => [FILTERED, "<b><style>a<</style x"],
        "attributes that start with a dash" => [{ elements: ["a"], attributes: { "a" => ["-", "-a", "--b", "a-", "-twelve-long", "-thirteen-lon"] } }, "<a -=1 -A=2 --b=3 a-=4 -twelve-long=5 -thirteen-lon=6 -c=7 --=8>x</a>"],
        "references to a character and a combining one" => [:RELAXED, "<p title=\"&nvlt;&nvgt;&bne;\"><a href=\"&nvlt;\">x</a></p>"],
      }
    end

    def configs
      {
        "none of it given" => {},
        "all contents removed" => { elements: ["p"], remove_contents: true },
        "no contents removed" => { elements: ["p"], remove_contents: false },
        "some contents removed" => { elements: ["p"], remove_contents: ["b"], whitespace_elements: ["b", "foo", "p"] },
        "an unknown name allows all unknown elements" => { elements: ["B"] },
        "comments and doctype kept" => { elements: ["b"], allow_comments: true, allow_doctype: true },
        "symbols are ignored" => { elements: [:b, "p"], attributes: { "b" => [:data, "x"] } },
        "remove_contents is nil" => { remove_contents: nil },
        "elements is nil" => { elements: nil, attributes: nil, protocols: nil, whitespace_elements: nil },
        "attributes are not a list" => { attributes: { "b" => "x" } },
        "all in a list of protocols" => { protocols: { "a" => { "href" => [:all] } } },
        "a protocol that is no list" => { protocols: { "a" => { "href" => "http" } } },
        "a symbol for an element with protocols" => { protocols: { a: { "href" => ["http"] } } },
        "protocols in another encoding" => { elements: ["b"], attributes: { "b" => ["x"] }, protocols: { "b" => { "x" => ["x"] }, "b".encode(Encoding::UTF_16LE) => { "x" => [:relative, "1".encode(Encoding::UTF_16LE)] } } },
        "names in another encoding" => { elements: ["b".encode(Encoding::UTF_16LE)], attributes: { "b".encode(Encoding::UTF_16BE) => ["x".encode(Encoding::UTF_16LE)] } },
        "a default value" => Hash.new(["b", "script"]).merge(attributes: { "b" => ["x"] }),
      }
    end

    def unfinished
      [
        "<", "</", "<a", "<a ", "<a b", "<a b=", "<a b='c", "</b", "</b ", "</b x='", "</ x", "</ x>y", "</>", "<!", "<!-", "<!--", "<!-- x", "<!-- x --", "<!x",
        "<!D", "<!DOCTYPE", "<!DOCTYPE html PUB", "<!DOCTYPE html x", "<!DOCTYPE html SYSTEM 'x", "<![CDA", "<![CDATA[x", "<?x", "a<3", "a < b",
        "<title>a", "<title>a<", "<title>a</", "<title>a</tit", "<title>a</b", "<title>a</title", "<title>a</title x",
        "<style>a<b", "<script>a", "<script>a<!", "<script>a<!-", "<script>a<!--b", "<script><!-- <scr", "<script><!-- <script>b</scr", "<script><!-- <script>b",
        "<script><!--</a-b", "<script><!--</a b", "<script><!-- a --", "<script><!-- <script --", "<script><!-- a -->b", "<script><!-- <script></script>c", "<script><!--</x-->b",
        "<svg", "<svg ", "<svg><![CDATA[a", "<svg><![CDATA[a]", "<svg><![CDATA[a]]", "<svg><![CDATA[a]]]", "<svg><g", "<select><xmp ", "<select><xmp",
        "<plaintext>a<b", "<title x=>a<b>c", "<style x=>a<b>c",
      ]
    end

    SELECTOR_HTML = "<div id=x class='foo bar' data-x=en-US lang=EN><a href=http://a/b title=''>1</a><A HREF>2</A><p class=\"FOO\">3<br><b>4</b></p>" \
      "<svg type=Text><a type=text /><g><b>5</b></g></svg><my-tag><é>6</é></my-tag></div><a>7</a><b id=1>8</b><1a>9</1a><span type=TEXT>10</span>"

    def selectors
      [
        "*", "a", "A", "div a", "div > a", "div > b", "div p b", "a, b", "#x", ".foo", ".FOO", ".foo.bar", "div#x.bar", "[href]", "[HREF]", "[href='http://a/b']",
        "[href^=http]", "[href$=b]", "[href*='/a']", "[class~=bar]", "[data-x|=en]", "[data-x|=EN i]", "[lang=en]", "[lang=en s]", "[type=text]", "[data-x=EN-us]", "[data-x=EN-us i]",
        "[title='']", "[title^='']", "[title*='']", "[href='']", ":not([title^=''])", ":not(a)", ":not(a, b)", "a:not([href])", "p:not(.foo.bar)", ":not(:not(a))", ":not(*)", ":first-child",
        ":nth-child(2)", ":nth-child(2n+1)", ":nth-child(-n+2)", ":nth-child(odd)", "a:nth-of-type(2)", "b:first-of-type", ":nth-child(0)", ":nth-child(n)", ":nth-child(-2n - 1)",
        ":nth-child( 2N + 1 )", ":nth-child(+3)", ":nth-child(+n)", ":nth-child(n-1)", ":nth-child(9999999999)", "\\61", "\\31 a", "\\31", ".f\\6fo", ".foo/**/.bar", "div/**/ a", "my-tag", "é",
        "*|a", "|a", "[|href]", " a ", "a ,b", "div  >  a", "[ href = 'http://a/b' i ]", "[href='http://a/b", "a:not(b", "\\0061 ",
        "", " ", ",", "a,", ",a", "a >", "> a", "a + b", "a ~ b", "a > > b", "a[", "a]", "[href=]", "[=a]", "[a b]", "[a=b c]", "[a=b i s]", "[*|a]", "[x|a]", "x|a", "#1", "#", ".", ".1", "a.", "a b:not(c d)",
        ":not()", ":not(a b)", ":hover", "::before", ":before", ":last-child", ":is(a)", ":root", ":empty", ":nth-child()", ":nth-child(a)", ":nth-child(2 of a)", ":nth-child(1.5)", ":nth-child(n + -1)", ":nth-last-child(1)",
        "a{}", "a;", "a!", "@a", "$", "a(b)", "[a='b\nc']", "[a=\"b\\\nc\"]", "1a", "-a", "--a", "-", "<!--", "url(x)", "a\\\nb", "a\0b", "é\\é", "\u00A0\u{FEFF}\u0301\u200Dé\u{1F600}!",
      ]
    end

    def handling
      everything = [[:before, "<1>", :text], [:before, "<2>", :html], [:after, "3&", :text], [:after, "4", :html], [:prepend, "5", :html], [:prepend, "6", :html], [:append, "7", :html], [:append, "8", :html]]
      html = "<div A=1 b='2'  c>x<br/>y</div>z"
      {
        "content around an element" => { html: html, handlers: [handler(element: "div", steps: everything)] },
        "content around an empty element" => { html: html, handlers: [handler(element: "br", steps: everything)] },
        "content after setting the inner content" => { html: html, handlers: [handler(element: "div", steps: everything + [[:set_inner_content, "<9>", :text], [:append, "10", :html]])] },
        "content after removal" => { html: html, handlers: [handler(element: "div", steps: everything + [[:remove], [:append, "9", :html], [:prepend, "10", :html]])] },
        "removing the tags" => { html: html, handlers: [handler(element: "div", steps: everything + [[:remove_and_keep_content]])] },
        "attributes" => { html: html, handlers: [handler(element: "div", steps: [[:[]=, "A", "x\"&<"], [:[]=, "NEW", "é"], [:[], "a"], [:[], "c"], [:[], "d"], [:has_attribute?, "C"], [:remove_attribute, "B"], [:attribute_source_location, "a"], [:attribute_source_location, "c"], [:[]=, "", "x"], [:[]=, "a b", "x"], [:[], "a b"]])] },
        "all attributes removed" => { html: "<br A b=1 /><p a>x</p>", handlers: [handler(element: "*", steps: [[:remove_attribute, "a"], [:remove_attribute, "b"]])] },
        "source locations" => { html: "é<a href=\"/x\" title = 'y' id=z hidden data-x=''>", handlers: [handler(element: "a", steps: %w[href title id hidden data-x none].map { |name| [:attribute_source_location, name] })] },
        "renaming" => { html: "<DIV a>x<b>y</b></DIV><br>", handlers: [handler(element: "*", steps: [[:tag_name=, "My-Tag"]], end_tag: nil), handler(element: "b", text: "div", steps: [[:tag_name=, "1"], [:tag_name=, ""], [:tag_name=, "a b"]])] },
        "renaming and ancestors" => { html: "<div><p><b>x</b></p></div>", handlers: [handler(element: "b"), handler(element: "p", steps: [[:tag_name=, "br"]]), handler(element: "b", text: "b", ignore: ["br"]), handler(element: "div", steps: [[:tag_name=, "li"]]), handler(element: "b")] },
        "end tags innermost first" => { html: "<div>a<p>b<i>c</div>d", handlers: [handler(element: "*", end_tag: :observe, steps: [[:append, "+", :html], [:after, "-", :html]])] },
        "an unclosed removed element takes the end tag" => { html: "<div>a<p>b</div>c", handlers: [handler(element: "p", steps: [[:remove]])] },
        "an outer element restores the end tag" => { html: "<div>a<p>b</div>c", handlers: [handler(element: "p", steps: [[:remove]]), handler(element: "div", steps: [[:append, "!", :html]])] },
        "handlers inside removed content" => { html: "<div><p>a</p><img></div>b", handlers: [handler(element: "div", steps: [[:remove]]), handler(element: "*", text: "*", steps: [[:before, "x", :html]])] },
        "an end tag handler on an empty element" => { html: "<br>", handlers: [handler(element: "br", end_tag: :observe)] },
        "self-closing elements in svg stay ancestors" => { html: "<svg><path/><g><a/></g><b>x</b></svg><p>y</p>", handlers: [handler(element: "*", end_tag: nil)] },
        "exceptions" => { html: "a<b>c", handlers: [handler(element: "b", steps: [[:raise]])] },
        "exceptions in text" => { html: "a<b>c", handlers: [handler(text: "b", text_steps: [[:raise]])] },
        "exceptions at end tags" => { html: "a<b>c</b>", handlers: [handler(element: "b", end_tag: :raise)] },
        "text comes in pieces" => { html: "<p>a < b<c </p><p><3</p><title>a<b></title><script>a</b></script><style></sty x</style>", handlers: [handler(text: "*")] },
        "later pieces are cut" => { html: "<p>#{"a" * 1500}<#{" é" * 700}#{"日" * 700}😀</p>", handlers: [handler(text: "p", text_steps: [[:after, "|", :html]])] },
        "text around text" => { html: "<p>a</p>", handlers: [handler(text: "p", text_steps: [[:before, "<1>", :text], [:before, "2", :html], [:after, "3", :html], [:after, "4", :html]]), handler(text: "p", text_steps: [[:replace, "<x>", :text], [:before, "5", :html]]), handler(text: "p", text_steps: [[:replace, "", :html]]), handler(text: "p")] },
        "types of text" => { html: "a<title>b</title><style>c</style><script>d</script><svg>e<![CDATA[f]]></svg><p><plaintext>g", handlers: [handler(text: "*")] },
        "ignored text" => { html: "<p>a<pre>b<i>c</i></pre><my-tag>d</my-tag>e</p>", handlers: [handler(text: "*", ignore: ["pre", "my-tag", "P"])] },
        "nested text selectors" => { html: "<div>a<div>b</div>c</div>d", handlers: [handler(text: "div"), handler(text: "div div")] },
        "sanitizing comes first" => { html: "<p onclick=x title=y>a < b</p><script>c</script><foo>d</foo>", sanitizer: :RELAXED, handlers: [handler(element: "*", text: "*", steps: [[:[]=, "onclick", "z"]])] },
        "text replacements win over escaping" => { html: "<p>a < b</p>", sanitizer: :RELAXED, handlers: [handler(text: "p", text_steps: [[:before, "<", :html]]), handler(text: "p", text_steps: [[:replace, "<i>", :html]])] },
        "the final pass catches what handlers insert" => { html: "<p>a</p>", sanitizer: :RESTRICTED, handlers: [handler(text: "*", text_steps: [[:replace, "<script>x</script><b onclick=y>z</b><title>t", :html]])] },
        "the final pass lets unfinished tags through" => { html: "<b>a</b>", sanitizer: :RESTRICTED, handlers: [handler(element: "b", steps: [[:after, "<script>x</script><a href=\"x", :html]])] },
        "more handlers than fit a machine word" => { html: "<p a=1>x<b>y</b></p>", handlers: Array.new(70) { |index| handler(element: index.even? ? "p" : "b", text: "p", steps: [[:before, index.to_s, :html]], text_steps: [[:after, ",", :html]]) } },
        "more selectors than fit a machine word" => { html: "<p><i><b>x</b></i></p>", handlers: [handler(element: Array.new(70) { |index| "p i#{" " * (index + 1)}b, x#{index}" }.join(","), steps: [[:[]=, "hit", "1"]])] },
        "too little memory for the open elements" => { html: "<b>" * 9, handlers: [handler(element: "b")], memory: { max_allowed_memory_usage: 2687 } },
        "enough memory for the open elements" => { html: "<b>" * 9, handlers: [handler(element: "b")], memory: { max_allowed_memory_usage: 2688 } },
        "too little memory for the attributes" => { html: "<b #{"a " * 9}>", handlers: [handler(element: "b")], memory: { max_allowed_memory_usage: 2751 } },
        "too little memory for what is left over" => { html: "<b #{"a" * 2000}", handlers: [handler(element: "b")], memory: { max_allowed_memory_usage: 2000 } },
        "too little memory for an unfinished tag in an integration point" => { html: "<svg><title><n@ y r", handlers: [handler(text: "a")], memory: { max_allowed_memory_usage: 3139 } },
        "enough memory for an unfinished tag in an integration point" => { html: "<svg><title><n@ y r", handlers: [handler(text: "a")], memory: { max_allowed_memory_usage: 3140 } },
        "too little memory for the elements in an integration point" => { html: "<svg><desc><abcdefghijklm><klmnopqrstuvw><c></c><x-y></x-y><x-yz><a><b><d><e><f>", sanitizer: {}, handlers: [], memory: { max_allowed_memory_usage: 4271 } },
        "enough memory for the elements in an integration point" => { html: "<svg><desc><abcdefghijklm><klmnopqrstuvw><c></c><x-y></x-y><x-yz><a><b><d><e><f>", sanitizer: {}, handlers: [], memory: { max_allowed_memory_usage: 4272 } },
        "an object kept by a handler that failed" => { html: "<b a=1>", again: ["<p>x</p>"], handlers: [handler(element: "b", steps: [[:keep], [:raise]]), handler(element: "p", steps: [[:with_kept, 0, [:has_attribute?, "a"]], [:with_kept, 0, [:attributes]]])] },
        "strings that change after they were given" => { html: "<p a=1>x</p>", handlers: [handler(element: "p", text: "p", steps: [[:change_result, :[], "a"], [:change_result, :tag_name], [:change_argument, :[]=, "a", "2"], [:change_result, :[]=, "b", "3"], [:change_argument, :after, "y", :html]], text_steps: [[:change_result, :to_s], [:change_argument, :replace, "z", :text]])] },
        "a handler that calls its rewriter" => { html: "<p a=1>x</p>", handlers: [handler(element: "p", steps: [[:rewrite_again, "<p b=2>y</p><select "], [:[]=, "c", "3"]])] },
        "an unfinished tag leaves nothing for the next input" => { html: "<select ", again: ["<style>a</style>", "<select><template ", "<title>b</title>"], handlers: [handler(element: "b")] },
        "too little memory for the attributes of two tags in the final pass" => { html: "<svg/><script>", sanitizer: { elements: ["svg", "script"] }, handlers: [handler(element: "*", steps: [[:[]=, "a", "1"]])], memory: { max_allowed_memory_usage: 2303 } },
        "enough memory for the attributes of two tags in the final pass" => { html: "<svg/><script>", sanitizer: { elements: ["svg", "script"] }, handlers: [handler(element: "*", steps: [[:[]=, "a", "1"]])], memory: { max_allowed_memory_usage: 2304 } },
      }
    end

    def encodings
      {
        "binary ASCII" => "<b>a</b>".b,
        "binary UTF-8" => "<b>é</b>".b,
        "broken UTF-8" => "<b>\xFF</b>",
        "ISO-8859-1" => "<b title=\"é\">é</b>".encode(Encoding::ISO_8859_1),
        "UTF-16" => "<b>é</b>".encode(Encoding::UTF_16LE),
        "broken Shift_JIS" => "<b>\x82</b>".dup.force_encoding(Encoding::Shift_JIS),
        "US-ASCII" => "<b>a</b>".encode(Encoding::US_ASCII),
        "US-ASCII with other bytes" => "<b>é</b>".dup.force_encoding(Encoding::US_ASCII),
      }
    end
  end

  # A result as it is stored: strings as UTF-8, everything else as JSON has it.
  def self.normalize(result)
    case result
    when Array then result.map { |value| normalize(value) }
    when Hash then result.to_h { |key, value| [key.to_s, normalize(value)] }
    when String then result.dup.force_encoding(Encoding::UTF_8)
    when Symbol, Range then result.to_s
    else result
    end
  end
end
