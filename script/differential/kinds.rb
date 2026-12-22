# frozen_string_literal: true

require_relative "generator"

module Differential
  # Other kinds of test cases than Generator's own, which joins small pieces of HTML.

  # Real pages and long documents, changed byte by byte. Those outside this repository are only used where they exist.
  class DocumentGenerator < Generator
    ELSEWHERE = %w[
      ~/src/loofah/test/assets/**/*.html ~/src/ecosystem/**/*.{html,htm,erb,svg,xml} ~/src/selma-ref/lol-html/tests/data/*/*.{html,dat}
      ~/src/selma-ref/lol-html/benches/data/*.html ~/src/html5lib-tests/**/*.{test,dat}
    ].freeze
    MARKUP = ["<", ">", "\"", "'", "=", "/", "&", ";", " ", "\n", "-", "--", "!", "<!--", "-->", "</", "/>", "<!", "?", "#", ":", "\0", "\t", "]]>", "<script", "</script>",
              "<style>", "</style>", "<svg>", "<title>", "</title>", "<math>", "é", "\u{1F600}", "\u00A0", "\u{FEFF}"].map(&:b).freeze

    class << self
      def documents
        @documents ||= begin
          paths = ELSEWHERE.flat_map { |pattern| Dir[File.expand_path(pattern)].sort }.select { |path| File.file?(path) && File.size(path).between?(1, 2_000_000) }
          (Generator::DOCUMENTS + paths).map { |path| File.binread(path) }.uniq
        end
      end
    end

    private

    def html
      document = pick(self.class.documents)
      size = chance(0.02) ? document.bytesize : @random.rand(50..(chance(0.1) ? 60_000 : 4000))
      source = document.byteslice(@random.rand([document.bytesize - size, 0].max + 1), size)
      @random.rand(chance(0.2) ? 0..60 : 0..8).times { mutate(source) }
      source.force_encoding(Encoding::UTF_8)
      chance(0.99) ? source.scrub("") : source
    end

    def mutate(source)
      at = @random.rand(source.bytesize + 1)
      case @random.rand(9)
      when 0, 1 then source.insert(at, pick(MARKUP))
      when 2 then source.slice!(at, @random.rand(1..3))
      when 3 then source.slice!(at, @random.rand(1..200))
      when 4 then source.insert(at, source.byteslice(@random.rand(source.bytesize + 1), @random.rand(1..80)))
      when 5
        other = pick(self.class.documents)
        source.insert(at, other.byteslice(@random.rand(other.bytesize), @random.rand(1..200)))
      when 6 then source.setbyte(at, @random.rand(128)) if at < source.bytesize
      when 7 then source.setbyte(at, source.getbyte(at) ^ 32) if at < source.bytesize && source.getbyte(at) < 128
      else source[at, 1] = pick(MARKUP) if at < source.bytesize
      end
    end
  end

  # Characters of several bytes next to everything that ends or starts something, and every encoding Ruby has.
  class EncodingGenerator < Generator
    # among them whitespace, characters that change their size in lowercase, and the first and last of each size
    CHARACTERS = ["\u0080", "é", "\u00A0", "\u0130", "\u017F", "\u07FF", "\u0800", "\u1680", "\u180E", "\u2000", "\u200B", "\u2028", "\u202F", "\u205F", "\u212A", "\u3000", "\u{FEFF}", "\u{FFFD}",
                  "\u{FFFF}", "\u{10000}", "\u{1F600}", "\u{10FFFF}", "Ü", "Σ", "ß", "e\u0301", "日本", "\u0085", "\v", "\0", "\u0001", "\u007F"].freeze
    ENCODINGS = Encoding.list.map(&:name).freeze

    private

    def html
      source = snippet.gsub(%r{[<>/='" &;:!\-]|\b}) { |boundary| chance(0.12) ? pick([boundary + pick(CHARACTERS), pick(CHARACTERS) + boundary]) : boundary }
      return source if chance(0.7)

      encoded(source)
    end

    def encoded(source)
      encoding = Encoding.find(pick(ENCODINGS))
      return source.dup.force_encoding(encoding) if chance(0.3)

      source = source.gsub(/[^\0-\u{FF}]/, "x") if chance(0.5)
      source.encode(encoding, invalid: :replace, undef: :replace, replace: "?")
    rescue EncodingError, ArgumentError
      source.b
    end

    def config
      config = super
      return config if config.is_a?(Symbol)

      config[:attributes]&.each_value { |names| names.map! { |name| name.is_a?(String) ? strange(name) : name } if names.is_a?(Array) }
      config[:elements]&.map! { |name| name.is_a?(String) ? strange(name) : name }
      config
    end

    def strange(string)
      return string if chance(0.8)

      chance(0.5) ? string + pick(CHARACTERS) : encoded(string)
    end

    def element_step
      super.map { |argument| argument.is_a?(String) ? strange(argument) : argument }
    end

    def text_step
      super.map { |argument| argument.is_a?(String) ? strange(argument) : argument }
    end
  end

  # Selectors, from the grammar and from anything that looks like a piece of one.
  class SelectorGenerator < Generator
    HTML = "<div id=x class='foo bar' data-x=en-US lang=EN><a href=http://a/b title=''>1</a><A HREF>2</A><p class=\"FOO\" id=X>3<br><b class=foo>4</b></p>" \
      "<svg type=Text><a type=text /><g lang=en><b LANG=EN>5</b></g></svg><my-tag n=1><é é=é>6</é></my-tag><p>p<p>p<b/>b</div><a>7</a><b id=1>8</b><1a>9</1a><span type=TEXT>10</span>" \
      "<h1 class='a:b'>x</h1><h1 id='a b'>y</h1><ul><li>1<li>2</li><li class=x>3</li><LI>4</ul><math><mi a=b>x</mi></math>"
    PIECES = ["a", "b", "p", "div", "LI", "h1", "é", "my-tag", "foo", "x", "n", "N", "i", "s", "I", "of", "not", "even", "odd", "url", "-", "--", "-a", "_", "1", "2", "10", "+1", "-1", "1.5", "1e3", "2n", "2n+1", "-n", "n-1",
              "+n", "n-", "-n-", "-n-2", "+", ">", "~", "|", "||", "*", "*|", "|*", "#", ".", ":", "::", "[", "]", "(", ")", "{", "}", ",", ";", "@", "@a", "!", "%", "50%", "$", "&", "=", "~=", "|=", "^=", "$=", "*=", "\"", "'",
              "\"foo\"", "'x'", "\"a\\\"b\"", "'\\\n'", "\"\n\"", "\\", "\\61", "\\61 ", "\\000061x", "\\1F600", "\\0", "\\110000", "\\D800 ", "\\g", "\\é", "\\\n", "/*", "*/", "/**/", "/* a */", "<!--", "-->", " ", "  ", "\n", "\t", "\f", "\r\n",
              "\0", "\v", ":not(", ":nth-child(", ":nth-of-type(", ":first-child", ":first-of-type", ":is(", ":last-child", "url(", "url(a)", "U+26", "\u00A0", "\u{FEFF}", "\u{1F600}", "\\31 a", "\\-", "[href]", "[id=x]", "[class~=foo i]"].freeze
    NTH = ["n", "N", "-n", "+n", "2n", "-2n", "+2n", "0n", "02n", "2n+1", "2n-1", "2n + 1", "2n +1", "2n - 1", "n+1", "n-1", "n - 1", "n -1", "n- 1", "-n+3", "-n-1", "1", "+1", "-1", "0", "00", "007", "even", "ODD", "Even",
           "2147483647", "2147483648", "-2147483648", "-2147483649n", "99999999999n+99999999999", "n+2147483647", "n-2147483648", "2n/**/+/**/1", "/**/n/**/", "\\6e", "\\6e -1", "n\\2d 1", "3n\\-1", "-2n+5", "3n+2"].freeze
    WRONG_NTH = ["2n+ 1", "- n", "+ n", "2 n", "n n", "1.0", "1e0", "+odd", "n+", "n-", "n--1", "n+-1", "n++1", "", "1 of a", "2n+1 of b", "a", "n+a", "2x", "2n1", "2n+1x", "n-1x", "n-x", "%", "2%", "#1", "\"1\""].freeze

    def call
      @names = ATTRIBUTES
      { html: chance(0.8) ? HTML : snippet, sanitizer: nil, handlers: Array.new(@random.rand(1..2)) { handler }, memory: nil }
    end

    private

    def handler
      # most of what is wrong anywhere makes the whole selector wrong, so half of them try to be right
      @careful = chance(0.5)
      css = @careful || chance(0.55) ? list : Array.new(@random.rand(1..7)) { pick(PIECES) }.join
      if !@careful && chance(0.2)
        at = @random.rand(css.size + 1)
        chance(0.6) ? css.insert(at, pick(PIECES)) : css = css[0, at]
      end
      key = chance(0.8) ? :element : :text
      { key => css, element_steps: [], text_steps: [], every: 1 }
    end

    def pick_from(right, wrong)
      pick(@careful ? right : right + wrong)
    end

    def space
      pick(["", "", "", " ", " ", "  ", "\n", "\t", "\f", "\r", "/**/", " /* , */ "])
    end

    # The end of the input closes what is open.
    def closing(character)
      chance(0.97) ? character : ""
    end

    def list
      Array.new(pick([1, 1, 1, 2, 3])) { space + complex + space }.join(",")
    end

    def complex
      Array.new(pick([1, 1, 2, 2, 3, 4])) { compound }.join(pick_from([" ", " ", ">", " > ", "\n>", "/**/ ", " /**/"], ["+", "~"]))
    end

    def compound
      parts = []
      parts << pick_from(["", "", "", "", "*|"], ["|", "a|", "é|"]) + name if chance(0.7)
      @random.rand(parts.empty? ? 1..3 : 0..3).times { parts << simple }
      parts.join(chance(0.03) ? space : "")
    end

    def name
      pick(["*", "a", "A", "b", "p", "div", "h1", "li", "svg", "g", "math", "mi", "my-tag", "MY-TAG", "é", "É", "\\61", "\\000061", "\\61 ", "\\31 a", "\\31", "\\31\\31 b", "\\1F600", "-a", "--x", "_a", "span", "br", "h\\31", "annotation-xml", "foreignObject"])
    end

    def word
      pick_from(["foo", "FOO", "bar", "x", "X", "a\\:b", "\\66oo", "f\\6fo", "é", "\\e9", "-x", "\\31", "a\\ b", "en", "\\0", "\\g"], ["1", "\\", "foo\\"])
    end

    def simple
      case @random.rand(@careful ? 13 : 14)
      when 0, 1 then ".#{word}"
      when 2, 3 then "##{word}"
      when 4..7 then attribute_test
      when 8, 9 then ":#{pick(["not", "not", "NOT", "n\\6ft"])}(#{space}#{negated}#{space}#{closing(")")}"
      when 10, 11 then ":#{pick_from(["nth-child", "nth-of-type", "Nth-Child"], ["nth-last-child"])}(#{space}#{pick_from(NTH, WRONG_NTH)}#{space}#{closing(")")}"
      when 12 then pick_from([":first-child", ":first-of-type", ":First-Of-Type", ":first\\-child"], [": first-child", ":first-child()"])
      else pick([":hover", "::before", ":is(a)", ":where(a)", ":has(a)", ":root", ":empty", ":host", ":nth-col(1)", ":last-of-type", ":only-child", ":lang(en)"])
      end
    end

    def negated
      return "" if !@careful && chance(0.03)

      Array.new(pick([1, 1, 1, 2])) { @careful || chance(0.95) ? compound : complex }.join(space + "," + space)
    end

    def attribute_test
      name = pick_from(["", "", "", "", "", "", "|"], ["*|", "x|", "| "]) + pick(["href", "HREF", "title", "id", "class", "lang", "type", "data-x", "é", "n", "a", "\\68ref"])
      return "[#{space}#{name}#{space}#{closing("]")}" if chance(0.25)

      operator = pick_from(["=", "=", "~=", "|=", "^=", "$=", "*="], ["!=", "==", "= =", "~ ="])
      value = pick_from(["foo", "FOO", "\"\"", "''", "\"foo bar\"", "'x'", "en", "EN", "en-US", "\"http://a/b\"", "http", "text", "\"text\"", "é", "\"\\e9\"", "\"1\"", "\"a\\\nb\"", "\\66oo", "foo/**/", "\"en\"", "\"b\"", "B"], ["1", "-1", "\"a\nb\"", "\"foo", "url(x)", "a b", "#x"])
      flag = pick_from(["", "", "", " i", " s", " I", " S", "/**/i", " \\69"], ["i", " i i", " x", " is", " \"i\""])
      "[#{space}#{name}#{space}#{operator}#{space}#{value}#{flag}#{space}#{closing("]")}"
    end
  end

  # Handlers that keep objects, use them at the wrong time, change what they were given, call the rewriter from inside,
  # and fail; and rewriters used again after that.
  class ObjectGenerator < Generator
    # When one of the others is called on an expired object, the native gem raises something that cannot be rescued. And so
    # does `tag_name` of an EndTag.
    WHEN_EXPIRED = [[:to_s], [:content], [:text_type], [:removed?], [:available?], [:attributes], [:ancestors], [:self_closing?], [:remove], [:tag_name=, "x"], [:[]=, "a", "b"], [:remove_attribute, "a"], [:has_attribute?, "a"],
                    [:attribute_source_location, "a"]].freeze
    RESULTS = [[:tag_name], [:to_s], [:content], [:attributes], [:ancestors], [:[], "a"], [:[], "class"], [:[]=, "new", +"value"]].freeze
    CHANGED = [[:[]=, "a", "b"], [:[]=, "class", "x"], [:tag_name=, "em"], [:before, "x", :html], [:after, "x", :text], [:append, "<b>", :html], [:prepend, "&", :html], [:set_inner_content, "x", :text], [:replace, "y", :html],
               [:remove_attribute, "a"]].freeze
    WRONG = [[:[], nil], [:[], :a], [:[], 1], [:[]=, "a", nil], [:[]=, :a, "b"], [:tag_name=, nil], [:before, "x", "html"], [:before, "x", :xml], [:before, nil, :html], [:before, "x", nil], [:after, 1, :html], [:has_attribute?, nil],
             [:remove_attribute, 1], [:attribute_source_location, nil], [:replace, nil, :html], [:replace, "x", :foo], [:before, "\xFF", :html], [:[]=, "a", "\xFF".b], [:[], "\xFF"], [:before], [:tag_name, 1], [:nope]].freeze

    def call
      test_case = super
      test_case[:handlers] = [handler] if test_case[:handlers].empty?
      test_case.merge(again: Array.new(@random.rand(1..3)) { chance(0.3) ? test_case[:html] : html })
    end

    private

    def html
      # the documents of the other kinds are long, and there is a log entry for everything
      snippet
    end

    def handler
      handler = super
      handler[:end_tag] = pick([:observe, :keep, :keep, :raise]) if handler[:element] && chance(0.3)
      handler
    end

    def element_step
      chance(0.45) ? super : object_step
    end

    def text_step
      chance(0.45) ? super : object_step
    end

    def object_step
      case @random.rand(12)
      when 0..2 then [:keep]
      when 3..5 then [:with_kept, @random.rand(100), pick(WHEN_EXPIRED)]
      when 6 then [:rewrite_again, snippet]
      when 7, 8 then [:change_result, *pick(RESULTS)]
      when 9, 10 then [:change_argument, *pick(CHANGED)]
      else pick(WRONG)
      end
    end
  end

  # Memory limits close to what the input needs.
  class MemoryGenerator < Generator
    def call
      test_case = super
      preallocated = pick([nil, nil, 0, 1, 100, 1024, 2000])
      base = preallocated || 1024
      limit = base + pick([@random.rand(0..5000), @random.rand(0..20_000), @random.rand(0..60_000)])
      test_case.merge(memory: { max_allowed_memory_usage: limit, preallocated_parsing_buffer_size: preallocated }.compact)
    end

    private

    # Inside an integration point, lol-html keeps the elements by name.
    def html
      return super if chance(0.6)

      names = Array.new(@random.rand(1..60)) { |index| pick(["x#{(97 + (index % 26)).chr}#{(97 + (index / 26)).chr}", "a-#{"b" * @random.rand(1..40)}#{index}", pick(TAGS)]) }
      tags = Array.new(@random.rand(1..200)) { chance(0.75) ? "<#{pick(names)}>" : "</#{pick(names)}>" }
      pick(["<svg><desc>", "<math><mi>", "<svg><title><svg><desc>"]) + tags.join + (chance(0.3) ? "<#{pick(names)} a b=\"" : "")
    end
  end

  KINDS = {
    "mixed" => Generator, "documents" => DocumentGenerator, "encodings" => EncodingGenerator, "selectors" => SelectorGenerator, "objects" => ObjectGenerator, "memory" => MemoryGenerator,
  }.freeze
end
