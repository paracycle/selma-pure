# selma-pure

A pure Ruby, drop-in port of `gjtorikian/selma` 0.5.4 plus the parts of `cloudflare/lol-html` it uses. Goals, in order:
same behaviour as the native gem, throughput competitive with it under ZJIT on Ruby 4.1 (ruby-head), minimal allocations.

## References (read-only, outside the repository)

- `~/src/selma-ref/selma`: Selma 0.5.4 source. `~/src/selma-ref/lol-html`: lol-html `688644c`.
- `~/src/selma-ref/native/selma`: the native gem built for ruby-head, our **oracle** (`-I ~/src/selma-ref/native/selma/lib`).
  It is linked against that lol-html commit, which has two GHSA namespace fixes no release has yet.
  Rebuild: `. ~/src/selma-ref/native/env.sh && cd ~/src/selma-ref/native/selma/build && make`.
- `~/src/selma-ref/html5lib-tests`: html5lib's tests at the commit lol-html names; its submodule is not checked out.
- `~/src/selma-ref/rubies`: Ruby 3.2, 3.3 and 3.4 (`mise/installs/ruby`) and a gem home for every version (`gems`).
- `~/nokogiri-pure/docs/ZJIT_PLAYBOOK.md`: ZJIT lessons from the sibling port. Check a claim before relying on it.
- `~/src/ruby/zjit/src`: ZJIT itself, the same commit as both Ruby builds.

## Known differences

The README lists where this port differs from the native gem. Besides those, the oracle differs from Selma's contract:

`attribute_source_location` on an attribute written without `=` returns `nil` in Selma 0.5.4 (documented and tested);
the oracle returns `{name:, value: nil}` because of the newer lol-html. Selma's contract wins.

## Rubies

- `~/.rubies/ruby-head/bin/ruby --zjit`: tests and throughput.
- `~/.rubies/ruby-head-disasm/bin/ruby --zjit`: side exits, HIR and disassembly (`--zjit-stats`, `--zjit-trace-exits`,
  `--zjit-dump-hir`, `--zjit-dump-disasm`). Never quote throughput from it.

The two builds have separate gem homes. Measure pure and native in separate processes: both define `Selma`.

## Layout

- `lib/selma/rewriter.rb`: the public class. It resolves handlers and options into a `Plan` and keeps engines for reuse.
- `lib/selma/engine.rb`: the scan over the input, shared by everything. `engine/attributes.rb` scans tags,
  `engine/tree.rb` is lol-html's tree builder simulation and ambiguity guard, `engine/sanitizing.rb` the short path for
  sanitizing without handlers and for the final pass, `engine/rewriting.rb` the general path with handlers,
  `engine/escaping.rb` decodes and escapes values, as strings for the general path and in the input for the short one,
  `engine/matching.rb` runs the selectors that `matcher.rb` compiled.
- `lib/selma/sanitizer/policy.rb`: a config as tables by tag index. `lib/selma/tags.rb`: what is known about tag names.
- `lib/selma/selector/css.rb`: the selector parser.

The short path skips the final pass unless something set `@suspicious`. Anything that could make the output parse
differently from the input has to set it; `test/shortcuts_test.rb` and `script/compare` check that.

## Commands

With `ruby` standing for `~/.rubies/ruby-head/bin/ruby`:

- All tests: `for f in test/*_test.rb; do ruby --zjit -W0 -Ilib -Itest $f; done`. `selma_*_test.rb` are upstream's,
  `oracle_test.rb` replays recorded results of the native gem, `final_pass_test.rb` covers where this port differs on
  purpose, `shortcuts_test.rb` compares the short with the general path and looks at how time grows, and
  `rewriter_reuse_test.rb` covers reuse, threads, frozen configs and expired objects.
- Compare with the native gem: `ruby script/compare --seed 1 --count 1000000` (about half a minute). A seed is one case;
  `--seed N --count 1` repeats it. Differences are printed reduced. `--kind documents`, `encodings`, `selectors`, `objects`
  or `memory` looks elsewhere than the default; a million cases take 10 to 25 seconds, of `encodings` ten times that.
- lol-html's own test data: `ruby --zjit -W0 script/conformance` (half a minute).
- Another Ruby version: `GEM_HOME=... GEM_PATH=... RUBY -Ilib -Itest FILE` with minitest 5, minitest-focus,
  minitest-spec-context, amazing_print and gemojione in that gem home. Never install them into the system Ruby.
- Add a recorded case: edit `test/oracle/cases.rb`, then `ruby -W0 script/record`, which needs the native gem.
- Benchmark: `ruby script/benchmark/run [--seconds N] [INPUT...]`. Fails when the outputs differ.
- ZJIT counters: `ruby script/benchmark/run --stats [INPUT...]`, which uses the disasm build. `docs/PERFORMANCE.md` has the
  tools for machine code, allocations and construction.
- Look for more than linear time: `ruby --zjit script/growth --seed 1 --count 40000` (about a minute).
- Gem: `gem build selma-pure.gemspec`.

## Rules

- `lib/` is pure Ruby with no runtime dependencies. The files in `test/` named `selma_*_test.rb`, `test/fixtures` and
  `test/benchmark` come from upstream unchanged: never edit them to make them pass.
- Exceptions inside an engine leave its state undefined; `Rewriter#rewrite` drops the engine then.
- This is a sanitizer. When speed and matching the oracle conflict, matching wins, and every fast path needs a test
  that compares it with the general path.
- Read `docs/PERFORMANCE.md` before changing a hot method. An engine has at most 126 instance variables, `!=` on integers
  is slow, and loops over bytes are methods of their own.
- No caches keyed by the input document, and no code that recognises the benchmark documents.
- Report numbers with the command that produced them.
