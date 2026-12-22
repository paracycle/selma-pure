# selma-pure

A pure Ruby, drop-in port of `gjtorikian/selma` 0.5.4 plus the parts of `cloudflare/lol-html` it uses. Goals, in order:
same behaviour as the native gem, throughput competitive with it under ZJIT on Ruby 4.1 (ruby-head), minimal allocations.

## References (read-only, outside the repository)

- `~/src/selma-ref/selma`: Selma 0.5.4 source. `~/src/selma-ref/lol-html`: lol-html `688644c`.
- `~/src/selma-ref/native/selma`: the native gem built for ruby-head, our **oracle** (`-I ~/src/selma-ref/native/selma/lib`).
  It is linked against that lol-html commit, which has two GHSA namespace fixes no release has yet.
  Rebuild: `. ~/src/selma-ref/native/env.sh && cd ~/src/selma-ref/native/selma/build && make`.
- `~/nokogiri-pure/docs/ZJIT_PLAYBOOK.md`: ZJIT lessons from the sibling port. Check a claim before relying on it.
- `~/src/ruby/zjit/src`: ZJIT itself, the same commit as both Ruby builds.

## Known difference between the oracle and Selma's contract

`attribute_source_location` on an attribute written without `=` returns `nil` in Selma 0.5.4 (documented and tested);
the oracle returns `{name:, value: nil}` because of the newer lol-html. Selma's contract wins.

## Rubies

- `~/.rubies/ruby-head/bin/ruby --zjit`: tests and throughput.
- `~/.rubies/ruby-head-disasm/bin/ruby --zjit`: side exits, HIR and disassembly (`--zjit-stats`, `--zjit-trace-exits`,
  `--zjit-dump-hir`, `--zjit-dump-disasm`). Never quote throughput from it.

The two builds have separate gem homes. Measure pure and native in separate processes: both define `Selma`.

## Commands

Run the upstream suite: `for f in test/*_test.rb; do ~/.rubies/ruby-head/bin/ruby -W0 -Ilib -Itest $f; done`

## Rules

- `lib/` is pure Ruby with no runtime dependencies. The files in `test/` named `selma_*_test.rb`, `test/fixtures` and
  `test/benchmark` come from upstream unchanged: never edit them to make them pass.
- This is a sanitizer. When speed and matching the oracle conflict, matching wins, and every fast path needs a test
  that compares it with the general path.
- No caches keyed by the input document, and no code that recognises the benchmark documents.
- Report numbers with the command that produced them.
