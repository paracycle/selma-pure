# frozen_string_literal: true

module Differential
  # Makes one test case per seed: a Hash of plain data that Runner turns into a rewriter and an input.
  class Generator
    ROOT = File.expand_path("../..", __dir__)
    DOCUMENTS = (Dir["#{ROOT}/test/fixtures/*.html"] + Dir["#{ROOT}/test/benchmark/html/*.html"]).sort

    TAGS = %w[
      a b p div span li ul td tr table br img hr input h1 h6 em i u strong body html head form style script title
      textarea xmp iframe noembed noframes noscript plaintext svg math desc foreignObject mi mo mtext annotation-xml font
      select option template frameset frame menuitem base link meta param embed object custom my-tag g path search
      image keygen listing pre code details summary blockquote section address center h1x abcdefghijkl abcdefghijklm foo
    ].freeze
    COMMON_TAGS = %w[a b p div span li br img strong style script title svg].freeze
    ATTRIBUTES = %w[
      href src class id title style alt name data-x data-long-attribute-name onclick charset content type encoding color
      size face lang width =x =" <!-- <!--x a<b "q x:y é HREF Class data_y x1 rel cite value
    ].freeze
    VALUES = [
      "", " ", "x", "a b", "foo", "bar", "http://example.com/", "https://a.b/?q=1&amp;r=2", "/rel", "#frag", "javascript:alert(1)",
      "JaVaScript:alert(1)", " javascript:x", "java&#115;cript:x", "&#x6A;avascript&colon;x", "mailto:a@b", "HTTP://X/", "data:x",
      "&", "&amp;", "&lt;b&gt;", "&#0;", "&#60", "&#60;", "&copy;", "&notanentity;", "&a&amp;", "&#xD800;x", "&#99999999;", "&#999999999;",
      "<b>", "a>b", "it's", "é", "\u00A0http://x", "\u{FEFF}x", "日本 語", "utf-8", "UTF-8", "latin1", "text/html", "://", "a://b",
      "x\ty", "\nfoo", "^", "a|b", "[x]", "\\", "{}", "~", "%41", "ftp://x", ":", ":x", "x:", "1", "&AMP;", "&Aacute", "&NotEqualTilde;",
    ].freeze
    TEXTS = [
      "text", " ", "\n", "a < b", "<", "<<", "< b", "<3", "a & b", "&lt;", "&amp;", ">", "é", "日本語", "\u{1F600}", "@user", "</", "</ x>", "</>",
      "\"", "'", "--", "-->", "]]>", "]", "]]", "x", "word word", "<script", "script>", "\0", "a<b",
    ].freeze
    SPECIALS = [
      "<!-- c -->", "<!---->", "<!-->", "<!--->", "<!-- a -- b -->", "<!-- a --!>", "<!--<!-- x -->", "<!-- <b> -->", "<!x>", "<!>", "<?xml ?>",
      "<!DOCTYPE html>", "<!doctype html PUBLIC \"-//W3C\" 'x>y'>", "<!DOCTYPE>", "<![CDATA[ x ]]>", "<![CDATA[ <b> ]] ]]]>", "<![CDATA[",
      "<!--", "<!-", "<!", "<!-- x", "<!-- x --", "<!DOCTYPE html PUB", "<!DOCTYPE html SYSTEM", "<!DOC", "<![CD", "<?", "</ x", "<a", "<a ", "</a", "</a ",
      "<a href=", "<a href=\"x", "<a b", "<a b/", "<title x=>", "<style x=>", "<xmp y= >", "<noscript z=>", "</title x=>",
    ].freeze
    SCRIPTS = [
      "a", "<", "<!--", "-->", "--", "-", "<script>", "</script>", "</script", "</scrip>", "</scrip-", "<script ", "</SCRIPT >", "</script/", "!", "/", ">", " ",
      "if (a < b) c;", "</", "</b>", "<!-", "<scr", "</style>", "x\n",
    ].freeze
    TEXT_ELEMENTS = %w[script style title textarea xmp iframe noembed noframes noscript plaintext].freeze
    CONTENTS = ["x", "", "<b>new</b>", "a & b", "<", "&lt;", "é", "\"", "<script>alert(1)</script>", "<title>", "<img src=", "</p>", "<svg>",
                "<select>", "x" * 40, "日本語", "<style a=>", "<!--"].freeze
    IDENTIFIERS = %w[a b p div span foo x1 \\31 é my-tag *].freeze

    def initialize(seed)
      @random = Random.new(seed)
    end

    def call
      # few names make many repeated attributes
      @names = chance(0.2) ? some(ATTRIBUTES, 2..4) : ATTRIBUTES
      sanitizer = chance(0.75) ? config : nil
      handlers = sanitizer && chance(0.4) ? [] : Array.new(@random.rand(1..3)) { handler }
      { html: html, sanitizer: sanitizer, handlers: handlers, memory: chance(0.03) ? memory : nil }
    end

    # Just some HTML, for script/growth.
    def snippet_only
      # what most configs allow, so that something is left to do
      @names = some(chance(0.5) ? %w[href src class title id <b] : ATTRIBUTES, 1..3)
      snippet
    end

    private

    def chance(probability)
      @random.rand < probability
    end

    def pick(list)
      list[@random.rand(list.size)]
    end

    # ---- input -------------------------------------------------------------------------------------------------------

    def html
      source = chance(0.25) ? mutated_document : snippet
      source = source[0, @random.rand(source.size + 1)] if chance(0.3)
      if chance(0.02)
        source = source.b
        source.setbyte(@random.rand(source.bytesize), @random.rand(128..255)) unless source.empty?
        source.force_encoding(pick([Encoding::UTF_8, Encoding::BINARY, Encoding::ISO_8859_1, Encoding::US_ASCII]))
      end
      source
    end

    def snippet
      parts = []
      @random.rand(1..14).times { parts << piece }
      parts.join
    end

    def piece
      case @random.rand(100)
      when 0...30 then start_tag(chance(0.6) ? pick(COMMON_TAGS) : pick(TAGS))
      when 30...50 then end_tag
      when 50...72 then pick(TEXTS)
      when 72...80 then pick(SPECIALS)
      when 80...88
        tag = pick(TEXT_ELEMENTS)
        content = Array.new(@random.rand(0..6)) { chance(0.5) ? pick(SCRIPTS) : pick(TEXTS) }.join
        start_tag(tag) + content + (chance(0.8) ? "</#{cased(tag)}>" : "")
      when 88...95
        tag = pick(%w[svg math])
        inner = Array.new(@random.rand(1..5)) { piece }.join
        start_tag(tag) + inner + (chance(0.7) ? "</#{tag}>" : "")
      when 95...97 then pick(%w[é x]) * @random.rand(500..1500) + pick(["<", "日"]) + pick(%w[é x 日 😀]) * @random.rand(300..2600)
      else
        tag = pick(TAGS)
        start_tag(tag) + Array.new(@random.rand(0..3)) { piece }.join + "</#{tag}>"
      end
    end

    def cased(name)
      case @random.rand(10)
      when 0 then name.upcase
      when 1 then name.capitalize
      else name
      end
    end

    def space
      chance(0.85) ? " " : pick(["  ", "\n", "\t", "/", " / ", "\f", "\r\n", "\v"])
    end

    def start_tag(name)
      tag = "<#{cased(name)}"
      @random.rand(chance(0.3) ? 4..8 : 0..3).times { tag << space << attribute } if chance(0.7)
      tag << pick(["", "", "", "", " ", "/", " /", "\n"])
      tag << ">" unless chance(0.01)
      tag
    end

    def end_tag
      "</#{cased(chance(0.6) ? pick(COMMON_TAGS) : pick(TAGS))}#{pick(["", "", "", "", " ", "/", " x=\">\"", " y=>"])}>"
    end

    def attribute
      name = cased(pick(@names))
      return name if chance(0.12)

      equals = chance(0.93) ? "=" : pick([" =", "= ", " = "])
      value = chance(0.15) ? pick(VALUES) + pick(VALUES) : pick(VALUES)
      case @random.rand(10)
      when 0..6 then "#{name}#{equals}\"#{value.delete('"')}\""
      when 7 then "#{name}#{equals}'#{value.delete("'")}'"
      when 8 then "#{name}#{equals}#{value.gsub(/[\s>]/, "")}"
      else "#{name}#{equals}\"#{value}\""
      end
    end

    def mutated_document
      @documents ||= {}
      source = @@documents ||= DOCUMENTS.map { |path| File.binread(path).force_encoding(Encoding::UTF_8).scrub }
      document = pick(source)
      size = @random.rand(1..1500)
      source = document[@random.rand([document.size - size, 1].max), size]
      @random.rand(0..6).times do
        at = @random.rand(source.size + 1)
        case @random.rand(4)
        when 0 then source.insert(at, piece)
        when 1 then source.slice!(at, @random.rand(1..20))
        when 2 then source.insert(at, pick(["<", ">", "\"", "'", "=", "/", "&", " ", "-", "!"]))
        else source[at, 1] = pick(TEXTS) if at < source.size
        end
      end
      source
    end

    # ---- sanitizer configs -------------------------------------------------------------------------------------------

    def config
      return pick([:DEFAULT, :BASIC, :RELAXED, :RELAXED, :RELAXED, :RESTRICTED]) if chance(0.5)

      config = {}
      config[:elements] = some(TAGS, 0..40) + (chance(0.5) ? COMMON_TAGS : []) + (chance(0.05) ? ["B", :a] : []) if chance(0.95)
      config[:attributes] = attribute_rules if chance(0.9)
      config[:protocols] = protocol_rules if chance(0.7)
      config[:remove_contents] = chance(0.2) ? pick([true, false]) : some(TAGS, 0..10) if chance(0.5)
      config[:whitespace_elements] = some(TAGS, 0..15) if chance(0.4)
      config[:allow_comments] = chance(0.5) if chance(0.4)
      config[:allow_doctype] = chance(0.5) if chance(0.4)
      config[:escape_tagfilter] = chance(0.3) if chance(0.4)
      config
    end

    def some(list, range)
      Array.new(@random.rand(range)) { pick(list) }
    end

    def names
      some(ATTRIBUTES, 0..8) + (chance(0.5) ? %w[href src class title] : []) + (chance(0.05) ? [:data] : [])
    end

    def attribute_rules
      rules = {}
      rules[pick([:all, "all"])] = names if chance(0.7)
      @random.rand(0..4).times { rules[pick(TAGS).downcase] = names }
      COMMON_TAGS.each { |tag| rules[tag] = names if chance(0.3) }
      rules
    end

    def protocol_rules
      rules = {}
      (some(TAGS, 0..3) + some(COMMON_TAGS, 0..5) + ["a"]).each do |tag|
        rules[tag] = some(ATTRIBUTES, 0..2).push("href").to_h do |name|
          list = some(["http", "https", "mailto", :relative, "javascript", "#", "/", "HTTP", "data", "all", ""], 0..4)
          [name, chance(0.1) ? :all : list]
        end
      end
      rules
    end

    # ---- handlers ----------------------------------------------------------------------------------------------------

    def handler
      handler = {}
      handler[:element] = selector if chance(0.7)
      handler[:text] = selector if chance(0.5) || handler.empty?
      handler[:ignore] = some(TAGS, 0..3) if chance(0.2)
      handler[:end_tag] = chance(0.03) ? :raise : :observe if handler[:element] && chance(0.2)
      handler[:element_steps] = some_steps(0..4) { element_step }
      handler[:text_steps] = some_steps(0..2) { text_step }
      handler[:every] = pick([1, 1, 1, 2, 3])
      handler
    end

    def some_steps(range)
      Array.new(@random.rand(range)) { yield }
    end

    def as
      pick([:text, :html])
    end

    def element_step
      case @random.rand(100)
      when 0...10 then [:before, pick(CONTENTS), as]
      when 10...20 then [:after, pick(CONTENTS), as]
      when 20...28 then [:prepend, pick(CONTENTS), as]
      when 28...36 then [:append, pick(CONTENTS), as]
      when 36...42 then [:set_inner_content, pick(CONTENTS), as]
      when 42...46 then [:remove]
      when 46...52 then [:remove_and_keep_content]
      when 52...66 then [:[]=, pick(ATTRIBUTES), pick(VALUES)]
      when 66...74 then [:remove_attribute, pick(ATTRIBUTES)]
      when 74...80 then [:tag_name=, pick(TAGS + ["DIV", "", "1x", "a b", "é", "aé"])]
      when 80...81 then [:raise]
      else [pick([:[], :has_attribute?, :attribute_source_location]), pick(ATTRIBUTES)]
      end
    end

    def text_step
      case @random.rand(100)
      when 0...30 then [:before, pick(CONTENTS), as]
      when 30...60 then [:after, pick(CONTENTS), as]
      when 60...98 then [:replace, pick(CONTENTS), as]
      else [:raise]
      end
    end

    def selector
      return pick(["*", "a", "p", "div", "span", "a[href]", "img", "script", "title", "li", "svg *"]) if chance(0.5)

      list = Array.new(chance(0.2) ? 2 : 1) { complex_selector }.join(pick([",", ", ", " , "]))
      return list unless chance(0.05)

      at = @random.rand(list.size + 1)
      chance(0.5) ? list.dup.insert(at, pick(["[", "]", "(", ")", ":", ".", "#", ">", "+", "\\", "\"", "'", "|", ",", " ", "/*", "*/", "=", "-", "1"])) : list[0, at]
    end

    def complex_selector
      Array.new(pick([1, 1, 1, 2, 2, 3])) { compound }.join(pick([" ", " ", " > ", ">", pick(["+", " ~ "])]))
    end

    def compound
      parts = []
      parts << (chance(0.05) ? pick(["*|", "|", "x|"]) : "") + pick(chance(0.7) ? COMMON_TAGS : IDENTIFIERS + TAGS.map(&:upcase)) if chance(0.8)
      @random.rand(parts.empty? ? 1..2 : 0..2).times { parts << simple_selector }
      parts.join
    end

    def simple_selector
      case @random.rand(12)
      when 0 then ".#{pick(%w[foo bar x a é])}"
      when 1 then "##{pick(%w[foo x bar 1 -a])}"
      when 2..5
        name = pick(%w[href class id title type data-x HREF lang é])
        operator = pick(["=", "~=", "|=", "^=", "$=", "*="])
        value = pick(["foo", "\"a b\"", "'x'", "\"\"", "http", "\"http://example.com/\"", "\"/rel\"", "FOO", "\"text/html\"", "é"])
        pick(["[#{name}]", "[#{name}#{operator}#{value}]", "[#{name}#{operator}#{value} i]", "[ #{name} #{operator} #{value} s ]", "[|#{name}]"])
      when 6 then ":not(#{pick([compound, compound, complex_selector, "#{compound}, #{compound}"])})"
      when 7 then ":nth-child(#{nth})"
      when 8 then ":nth-of-type(#{nth})"
      when 9 then pick([":first-child", ":first-of-type", ":FIRST-CHILD"])
      when 10 then pick([":not(.foo)", ":not(:not(a))", ":not(*)", ":not([href])"])
      else pick([":last-child", ":hover", "::before", ":empty", ":root", ":is(a)", ":nth-last-child(1)", ":nth-child(1 of a)", ".a\\:b", ".\\66oo"])
      end
    end

    def nth
      pick(["1", "2", "2n", "2n+1", "odd", "even", "n", "-n+2", "+3", "n + 2", "3n - 1", "-1", "0", "N", "2N+1", "+n", "n-1", "-n-1", "1.5", "a", "", "n+", "n + -1", "99999999999", "-2n+5"])
    end

    def memory
      { max_allowed_memory_usage: @random.rand(1024..6000) }
    end
  end
end
