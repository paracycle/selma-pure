# frozen_string_literal: true

require "json"
require_relative "runner"

module Differential
  # The test data of lol-html as test cases for Runner. Each comes with a check of the port's result against what the
  # data expects, where Selma's API can show that.
  module LolHtml
    # *check* takes a result and returns :matched, :cut (all that Selma lets out, because it never says that the input has
    # ended), :differed, or a String that says why there is nothing to compare.
    Case = Struct.new(:test_case, :check)

    class << self
      # Suite => cases
      def suites(lol_html, html5lib)
        data = File.join(lol_html, "tests/data")
        {
          "selector_matching" => -> { selectors(File.join(data, "selector_matching"), :matching) },
          "element_content_replacement" => -> { selectors(File.join(data, "element_content_replacement"), :replacement) },
          "tokenizer" => -> { tokenizer(html5lib) },
          "tree-construction" => -> { documents(data, "tree-construction") },
          "regression" => -> { documents(data, "regression") },
          "literals in the unit tests" => -> { literals(lol_html) },
        }
      end

      def files(pattern)
        files = Dir[pattern].sort
        abort("no files match #{pattern}: is the submodule checked out?") if files.empty?
        files
      end

      # What the other checks do not look at, with every case the data does not list in this form: the input under other
      # configs and handlers, and cut off after every character.
      def variations(html)
        inputs = html.size <= 400 ? (0..html.size).map { |size| html[0, size] } : [html]
        cases = inputs.product(SETTINGS).map { |input, settings| { html: input, memory: nil }.merge(settings) }
        # Selma decodes character references in the attributes it keeps
        cases << { html: "<a title=\"#{html.delete("\"")}\" href='#{html.delete("'")}' id=#{html.gsub(/[\s>]/, "")}>x</a>", sanitizer: :RELAXED, handlers: [], memory: nil } if html.include?("&")
        cases
      end

      private

      def handler(element: nil, text: nil, steps: [], text_steps: [], end_tag: nil)
        { element: element, text: text, element_steps: steps, text_steps: text_steps, end_tag: end_tag, every: 1 }.compact
      end

      # ---- selectors -------------------------------------------------------------------------------------------------

      def selectors(directory, suite)
        files("#{directory}/*-info.json").flat_map do |path|
          info = JSON.parse(File.read(path))
          html = File.read(File.join(directory, info["src"]))
          info["selectors"].flat_map do |css, expected|
            expected = File.read(File.join(directory, expected))
            suite == :matching ? matching(html, css, expected) : [replacement(html, css, expected)]
          end
        end
      end

      def replacement(html, css, expected)
        steps = [[:set_inner_content, "<!--Replaced (#{css}) -->", :html]]
        Case.new({ html: html, sanitizer: nil, handlers: [handler(element: css, steps: steps)] }, output_check(expected))
      end

      # Selma has no handler for comments, and does not say which chunk of a text is the last. So the marks the original
      # puts around comments and text are taken out, and the text is compared by itself.
      def matching(html, css, expected)
        element = [[:before, "<!--[ELEMENT('#{css}')]-->", :html], [:after, "<!--[/ELEMENT('#{css}')]-->", :html]]
        marks = %w[TEXT COMMENT].flat_map { |kind| ["<!--[#{kind}('#{css}')]-->", "<!--[/#{kind}('#{css}')]-->"] }
        text = expected.split(marks[0]).drop(1).map { |part| part.split(marks[1]).first.gsub(/<!--\[.*?\]-->/m, "") }.join
        [
          Case.new({ html: html, sanitizer: nil, handlers: [handler(element: css, steps: element)] }, output_check(marks.inject(expected) { |left, mark| left.gsub(mark, "") })),
          Case.new({ html: html, sanitizer: nil, handlers: [handler(text: css)] }, unless_unsupported { |result| result[3].map { |entry| entry[1] if entry.size == 4 }.compact.join == text ? :matched : :differed }),
        ]
      end

      def output_check(expected)
        unless_unsupported { |result| result[1] == expected.b ? :matched : :differed }
      end

      def unless_unsupported
        lambda do |result|
          next "a selector lol-html does not support, refused" if result[0] == :error && result[1] == "ArgumentError"

          result[0] == :output ? yield(result) : :differed
        end
      end

      # ---- html5lib's tokenizer tests --------------------------------------------------------------------------------

      STATES = {
        "Data state" => ["", nil], "RCDATA state" => ["<title>", "title"], "RAWTEXT state" => ["<xmp>", "xmp"], "Script data state" => ["<script>", "script"],
        "PLAINTEXT state" => ["<plaintext>", "plaintext"], "CDATA section state" => ["<svg><![CDATA[", nil],
      }.freeze
      # keeps text handlers going when the input closes other elements
      ROOT = "<x-root>"

      def tokenizer(directory)
        files("#{directory}/tokenizer/*.test").flat_map do |path|
          JSON.parse(File.read(path)).fetch("tests", []).flat_map do |test|
            test.fetch("initialStates", ["Data state"]).map { |state| token_case(test, state) }
          end
        end
      end

      def token_case(test, state)
        prefix, name = STATES.fetch(state)
        input = test["input"]
        expected = test["output"]
        input, expected = JSON.parse(JSON.generate([input, expected]).gsub(/\\\\u(\h{4})/, "\\u\\1")) if test["doubleEscaped"]
        input = rename(input, test["lastStartTag"], name)
        expected = expected.map { |token| token.map { |part| part.is_a?(String) ? rename(part, test["lastStartTag"], name) : part } }
        test_case = { html: ROOT + prefix + input, sanitizer: nil, handlers: [handler(element: "*", text: "*")] }
        reason = inexpressible(test, input)
        Case.new(test_case, lambda { |result| reason || compare_tokens(result, input, expected, prefix) })
      rescue JSON::ParserError
        Case.new({ html: ROOT, sanitizer: nil, handlers: [handler(element: "*")] }, ->(_result) { "a surrogate, which UTF-8 has no form for" })
      end

      # The tests leave the parser in a text state after a tag of their choice. Here it takes a tag that leads to that state.
      def rename(string, from, to)
        return string if from.nil? || to.nil? || from == to

        string.gsub(/#{from}/i) { |match| match == from.upcase ? to.upcase : (match == from ? to : to.capitalize) }
      end

      def inexpressible(test, input)
        return "a surrogate, which UTF-8 has no form for" unless input.valid_encoding?
        return "processing instructions, which lol-html does not have" if test["output"].any? { |token| token[0] == "ProcessingInstruction" } || test["errors"].to_a.any? { |error| error["code"].include?("processing-instruction") }

        "character references, which handlers see undecoded" if input.include?("&")
      end

      # Handlers see start tags and text. Pieces of text count as one, whatever was between them.
      def compare_tokens(result, input, expected, prefix)
        return :differed unless result[0] == :output

        seen = result[3].filter_map do |entry|
          case entry.size
          when 4 then [:text, normalize(entry[1], entry[2])]
          when 6 then [:tag, normalize(entry[1]), entry[2].to_h { |name, value| [normalize(name), normalize(value)] }, entry[5]]
          end
        end
        # without the elements put around the input
        actual = joined(seen.drop(1 + prefix.scan(/<\w/).size))
        expected = joined(expected.filter_map do |kind, name, attributes, self_closing|
          if kind == "Character" then [:text, name]
          elsif kind == "StartTag" then [:tag, name.downcase(:ascii), attributes.to_h { |key, value| [key.downcase(:ascii), value] }, self_closing ? true : false]
          end
        end)
        return :matched if actual == expected
        return "a repeated attribute, of which Element#attributes has the last value" if without_values(actual) == without_values(expected)

        unfinished = result[1].bytesize < (ROOT + prefix + input).bytesize
        unfinished && start_of?(actual, expected) ? :cut : :differed
      end

      def joined(tokens)
        tokens.each_with_object([]) do |token, all|
          token[0] == :text && all.last && all.last[0] == :text ? all.last[1] += token[1] : all << token.dup
        end
      end

      def without_values(tokens)
        tokens.map { |token| token[0] == :tag ? [*token[0, 2], token[2].keys.sort, token[3]] : token }
      end

      def start_of?(actual, expected)
        *whole, last = actual
        return true if last.nil?
        return false unless expected[0, whole.size] == whole

        other = expected[whole.size]
        last == other || (last[0] == :text && other && other[0] == :text && other[1].start_with?(last[1]))
      end

      # What the specification has done to the input before or in the tokenizer.
      def normalize(string, text_type = nil)
        string = string.gsub(/\r\n?/, "\n")
        [:data, :cdata_section].include?(text_type) ? string : string.gsub("\0", "\u{FFFD}")
      end

      # ---- tree construction tests, for their input -----------------------------------------------------------------

      def documents(data, suite)
        bailouts = JSON.parse(File.read(File.join(data, "expected_bailouts.json")))
        files("#{data}/#{suite}/*.dat").flat_map { |path| inputs(path) }.flat_map do |html|
          reason = bailouts.dig(html, "reason")
          %i[element text].map do |kind|
            Case.new({ html: html, sanitizer: nil, handlers: [handler(kind => "*")] }, ->(result) { check_document(result, html, reason) })
          end
        end
      end

      def inputs(path)
        inputs = []
        lines = nil
        File.foreach(path, chomp: true) do |line|
          if line == "#data" then inputs << (lines = [])
          elsif line.start_with?("#") then lines = nil
          else lines&.push(line)
          end
        end
        inputs.map { |input| input.join("\n") }
      end

      # The original has html5ever's tokens to compare with. What is left without those: the input comes out as it went in,
      # and lol-html refuses exactly what the list says.
      def check_document(result, html, reason)
        return "not valid UTF-8" unless html.valid_encoding?

        if result[0] == :error
          name = reason.to_s[/on_tag_name: "(\w+)"/, 1]
          return name && result[2].to_s.include?("on_tag_name: \"#{name}\"") ? :matched : :differed
        end
        return "a limit lol-html no longer has" if reason.to_s.include?("MaxTemplateNesting")
        return :differed if reason

        left = html.b.delete_prefix(result[1])
        return :matched if left.empty?

        # an escaped script holds back what may become `<script` or `</script`
        html.b.start_with?(result[1]) && left.match?(/\A(?:<|\]|-|\[|DOCTYPE|[as]\z)/i) ? :cut : :differed
      end

      # ---- string literals of the unit tests ---------------------------------------------------------------------------

      UNIT_TESTS = %w[
        src/selectors_vm/tests.rs src/selectors_vm/ast.rs src/rewritable_units/element.rs src/rewritable_units/tokens/*.rs src/rewriter/mod.rs src/parser/tree_builder_simulator/*.rs
        tests/parser_*.rs
      ].freeze

      # Every piece of HTML in a file with every selector in it. The comparison with the native gem is what checks these.
      def literals(lol_html)
        UNIT_TESTS.flat_map { |pattern| files(File.join(lol_html, pattern)) }.flat_map do |path|
          source = File.read(path)[/mod tests \{.*/m] || File.read(path)
          strings = source.scan(/r?#"(.*?)"#|"((?:[^"\\]|\\.)*)"/m).map { |raw, escaped| raw || unescape(escaped) }.uniq
          html, others = strings.partition { |string| string.match?(/<[a-z!\/]/i) }
          css = others.select { |string| string.size < 60 && !string.match?(/[A-Za-z]+ [a-z]+ [a-z]+|\{/) } + ["*"]
          html.product(css).map do |input, selector|
            steps = [[:[]=, "hit", "1"], [:before, "<b>", :html], [:append, "</b>", :text]]
            Case.new({ html: input, sanitizer: nil, handlers: [handler(element: selector, steps: steps), handler(text: selector)] }, ->(_result) { "compared with the native gem only" })
          end
        end
      end

      def unescape(string)
        string.gsub(/\\(?:u\{(\h+)\}|x(\h\h)|\n\s*|(.))/) { $1 || $2 ? [($1 || $2).hex].pack("U") : { "n" => "\n", "t" => "\t", "r" => "\r", "0" => "\0" }.fetch($3, $3.to_s) }
      end
    end

    everything = {
      elements: %w[a b p div span title textarea style script svg math iframe select option template noscript xmp plaintext noembed noframes foo desc mi foreignobject annotation font table td input meta frameset],
      attributes: { all: %w[href src title class id a b encoding color x charset] }, allow_comments: true, escape_tagfilter: false,
    }
    # The ways through the parser: scanning for tags, reading everything, and each of them with a sanitizer.
    SETTINGS = [
      { sanitizer: nil, handlers: [{ element: "nothing", element_steps: [], text_steps: [], every: 1 }] },
      { sanitizer: nil, handlers: [{ element: "*", element_steps: [[:[]=, "hit", "1"]], text_steps: [], end_tag: :observe, every: 2 }] },
      { sanitizer: nil, handlers: [{ text: "*", element_steps: [], text_steps: [[:before, "|", :html]], every: 1 }] },
      { sanitizer: :RELAXED, handlers: [] },
      { sanitizer: :DEFAULT, handlers: [] },
      { sanitizer: everything, handlers: [] },
      { sanitizer: everything.merge(elements: %w[b svg math title foo], escape_tagfilter: true, allow_comments: false), handlers: [] },
      { sanitizer: everything.merge(escape_tagfilter: true), handlers: [{ element: "*", text: "*", element_steps: [[:after, "<", :html]], text_steps: [[:after, "x", :text]], every: 3 }] },
    ].freeze
  end
end
