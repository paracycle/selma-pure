# frozen_string_literal: true

module Benchmarks
  ROOT = File.expand_path("../..", __dir__)

  # Name => HTML: upstream's benchmark documents, and inputs of other shapes that are made here.
  module Inputs
    class << self
      def all
        documents = Dir["#{ROOT}/test/benchmark/html/*.html"].sort_by { |path| File.size(path) }.to_h do |path|
          html = File.read(path).encode(Encoding::UTF_8, invalid: :replace, undef: :replace).scrub
          [File.basename(path, ".html"), html]
        end
        documents.merge("own-comment" => comment, "own-readme" => readme, "own-table" => table, "own-icons" => icons,
          "own-entities" => entities, "own-hostile" => hostile)
      end

      private

      # A short comment, as rendered from Markdown.
      def comment
        "<p>Thanks for the <em>quick</em> fix, <a href=\"https://example.com/users/ada\" class=\"mention\">@ada</a>! " \
          "I'd still rename <code>frobnicate</code>.</p>\n"
      end

      def readme
        Array.new(60) do |index|
          <<~HTML
            <h2 id="section-#{index}">Section #{index}</h2>
            <p>Some text with <strong>bold</strong> and <a href="/docs/#{index}#part">a relative link</a>, long enough to
            look like a paragraph that somebody wrote, with a <a href="https://example.com/#{index}">link</a> at the end.</p>
            <ul>
            <li>one <code>thing</code></li>
            <li>another thing</li>
            </ul>
            <pre lang="ruby"><code><span class="k">def</span> <span class="nf">call</span>(<span class="n">x</span>)</code></pre>
          HTML
        end.join
      end

      def table
        rows = Array.new(300) do |index|
          "<tr><td align=\"right\">#{index}</td><td>name #{index}</td><td class=\"num\">#{index * 37}</td><td></td></tr>\n"
        end
        "<table>\n<thead><tr><th>id</th><th>name</th><th>count</th><th></th></tr></thead>\n<tbody>\n#{rows.join}</tbody></table>\n"
      end

      # An application page with inline SVG, scripts and attributes that no config allows.
      def icons
        Array.new(80) do |index|
          <<~HTML
            <div class="row" data-controller="menu" data-index="#{index}" role="listitem"><!-- row #{index} -->
              <button type="button" onclick="toggle(#{index})" aria-label="Toggle"><svg viewBox="0 0 16 16" width="16"><path d="M8 0L16 16H0z"/><g><circle cx="8" cy="8" r="2"/></g></svg></button>
              <img src='/avatars/#{index}.png' alt=avatar width=32 height=32><script>if (a < b && c > d) { run("</div>") }</script>
            </div>
          HTML
        end.join
      end

      def entities
        Array.new(150) do |index|
          "<p title=\"Q&amp;A &quot;#{index}&quot;\">x &lt; y &amp;&amp; y &gt; z, #{index} < #{index + 1}. Größe: 日本語 " \
            "<a href=\"https://example.com/?a=#{index}&amp;b=2\">query</a></p>\n"
        end.join
      end

      def hostile
        [
          "<img src=x onerror=alert(1)>", "<a href=\"jav&#x09;ascript:alert(1)\">x</a>", "<<b>script>alert(1)<</b>/script>",
          "<svg><style><img src=x onerror=alert(1)></style></svg>", "<a href=' javascript:alert(1)' title='<b>'>y</a>",
          "<textarea><img></textarea>", "<iframe src=\"//evil\"></iframe>", "<p class=a class=b id=\"x\" style=color:red>z",
          "<!--><script>alert(1)</script>-->", "</p x=y><details open ontoggle=alert(1)>", "<math><mi><b>t</b></mi></math>",
        ].join("\n") * 20
      end
    end
  end
end
