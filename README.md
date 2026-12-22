# selma-pure

A pure Ruby port of [Selma](https://github.com/gjtorikian/selma) 0.5.4 and of the part of
[lol-html](https://github.com/cloudflare/lol-html) it uses: an HTML sanitizer and rewriter driven by CSS selectors, with
no native extension and no dependencies. It keeps Selma's API and output, and is written for ZJIT on Ruby 4.1.

```ruby
require "selma"

sanitizer = Selma::Sanitizer.new(Selma::Sanitizer::Config::RELAXED)
Selma::Rewriter.new(sanitizer: sanitizer).rewrite(%(<p onclick="x()">Hi <script>alert(1)</script></p>))
# => "<p>Hi </p>"

class Links
  SELECTOR = Selma::Selector.new(match_element: "a[href]", match_text_within: "p", ignore_text_within: ["code"])

  def selector
    SELECTOR
  end

  def handle_element(element)
    element["rel"] = "nofollow"
  end

  def handle_text_chunk(text)
    text.replace(text.to_s.sub(":tada:", "🎉"), as: :html)
  end
end

Selma::Rewriter.new(sanitizer: nil, handlers: [Links.new]).rewrite(%(<p>:tada: <a href="/">x</a></p>))
# => "<p>🎉 <a href=\"/\" rel=\"nofollow\">x</a></p>"
```

[Selma's README](https://github.com/gjtorikian/selma#readme) describes configs, selectors and handlers. Build a rewriter
once and reuse it: building it does the work that does not depend on the input. It can be shared between threads.

It needs Ruby 3.2 or later, like Selma, and is tested with 3.2, 3.3, 3.4, 4.0 and ruby-head. It is tuned for ruby-head.

## Differences from the native gem

- Where the native gem ends the process, or raises something that cannot be rescued, this port raises an ordinary
  exception: a RuntimeError for using `Element#[]`, `remove_and_keep_content`, `EndTag#tag_name` or one of the methods that
  insert content after the handler has returned, and an EncodingError for a name in a config that is not valid text.
- In the final pass, which removes disallowed tags that handlers inserted, `<noscript x=>` (a `noscript` whose last
  attribute has an equals sign and no value) is treated like `<noscript x=1>`. lol-html loses track of where its text ends:
  when a handler inserts `<noscript x=><script></script></noscript><script>alert(1)</script>`, the native gem leaves a
  script that browsers run, whatever the config says.
- `max_allowed_memory_usage` counts what lol-html would count, not what Ruby uses. The numbers are those of a 64-bit
  build of lol-html, so a limit stops the same inputs. Close to the limit, the native gem may accept an input with many
  elements inside `<svg><desc>` and the like once and refuse it the next time, since lol-html's hash tables are seeded at
  random. This port always gives the same answer.
- `Selma::Rewriter`, `Selma::Sanitizer` and `Selma::Selector` are ordinary classes: subclasses work, and their instances
  can be duplicated.

## Development

`AGENTS.md` has the commands for tests, comparison with the native gem, and benchmarks. The licenses of both projects are
in `LICENSE.txt`.
