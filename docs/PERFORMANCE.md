# Performance

What makes this port fast under ZJIT, how that was measured, and what was tried and dropped. All numbers are from
ruby-head `bd398a023e` (4.1.0dev, x86-64), the commit in `~/src/ruby`, on one machine. ZJIT changes quickly: measure again
before you rely on one of them.

## Where it stands

`ruby script/benchmark/run`, a rewriter that is built once and reused, port against native gem, first of three runs that
agree within 0.1 (document-lg within 0.16):

| input | sanitize | objects | rewrite | objects (native) |
| --- | --- | --- | --- | --- |
| fragment-small | 2.17x | 2 | 3.62x | 2 (1) |
| document-sm | 2.40x | 4 | 2.07x | 64 (63) |
| fragment-large | 1.56x | 4 | 2.13x | 3698 (4214) |
| document-md | 2.14x | 4 | 1.98x | 4322 (4904) |
| document-lg | 2.01x | 19 | 1.89x | 37142 (42419) |
| own-comment | 1.85x | 2 | 3.26x | 2 (1) |
| own-readme | 1.72x | 2 | 2.19x | 1267 (1441) |
| own-table | 2.19x | 2 | 2.39x | 2 (1) |
| own-icons | 1.20x | 4 | 2.06x | 88 (81) |
| own-entities | 2.49x | 7 | 1.71x | 2 (1) |
| own-hostile | 1.25x | 45 | 1.76x | 89 (41) |

A sanitize makes the copy of the input, the output and nothing per tag or attribute. The exceptions are elements inside
an HTML integration point (`<math><mi>`), one `Point` each, and the rarer character references (`&copy;`, `&#233;`).
Most of what a rewrite allocates are the strings and objects the handlers ask for.

`script/benchmark/construction`, in µs:

| | port | native |
| --- | --- | --- |
| sanitizer and rewriter, frozen config | 0.9 | 23 to 28 |
| sanitizer, unfrozen config | 55 | 19 |
| rewriter with three handlers | 3.9 | 1.1 |

A config is remembered only when `Ractor.shareable?` says that it is frozen through and through, by identity and per
Ractor. Any other could change, and is compiled every time.

## Measuring

| question | command |
| --- | --- |
| speed against the native gem, objects per call | `script/benchmark/run [INPUT...]` |
| side exits, share of instructions in ZJIT, slow sends | `script/benchmark/run --stats [INPUT...]` |
| time per method and line, with the machine code | `PERF=... script/benchmark/annotate JOB INPUT [FILE]` |
| allocations by line | `script/benchmark/allocations [INPUT...]` |
| construction | `script/benchmark/construction`, see there |
| more than linear time | `ruby --zjit script/growth --count N` |
| line of every side exit | the disasm build with `--zjit-trace-exits`, or `--zjit-trace-fallbacks` for generic sends |
| HIR and machine code | the disasm build with `--zjit-dump-hir=DIR --zjit-dump-disasm=DIR` |

- Compare two versions in processes of their own, alternating, at least three runs each, and take the best. Runs differ
  by 1 to 2 %. A single input can move by 5 % when unrelated code moves.
- Run all inputs in one process, like the benchmark does. A method that is fast when it only ever sees one document
  can be several times slower after others: see below.
- When you tune for an input, check another of its kind. An application page with `aria-describedby` and `@click`
  attributes, which own-icons does not have, showed a path that was half as fast as native.
- `RubyVM::ZJIT.reset_stats!` does not reset `vm_insn_count`. `ratio_in_zjit` after a reset therefore counts the warmup
  as interpreted. The 95 to 99.8 % this port showed at first were 100 %.

## Side exits

Once every input has been seen, no input has any side exit in either job, and 0.1 instructions per call run in the
interpreter (2 per call of document-lg). `--stats` shows the two exits and the 0.4 % of its own measuring loop on
fragment-small. What is left are generic sends without an exit:

- one per output buffer, for `String.new(capacity:)`. ZJIT has no fast way for keyword arguments to a C method.
- about ten per tag with repeated attributes, which own-hostile meets only after ZJIT has stopped compiling
  `filter_start_tag` again, and one per end tag with attributes when rewriting it.

## What the code relies on

**Four versions per method.** ZJIT turns code that has not run yet into a side exit. After 30 exits it compiles the
method again, with what it has learned, and four times at most (`--zjit-max-versions`). What the last version has not seen
stays a generic send for good, about 30 ns for each `+` and `<`. A long method with many rare branches uses its versions up
on the first documents. The attribute filter was one method at first: document-lg took 94 ms alone and 178 ms after the
other inputs, with 7.1 million generic sends. So:

- Every loop over bytes is a method of its own. A late branch then costs one slow call and not a slow loop. A call costs
  about 2 ns.
- `byte | 32` and one range check instead of a second one for uppercase: a branch that does not exist needs no profile.

**`==` and not `!=`.** ZJIT inlines `Integer#!=` as a Ruby method with a frame. This is `@text_mask != 0`:

```
lea r9, [rbx + 0x98]                   ; stack overflow check
cmp r13, r9
jbe ...
mov qword ptr [rbp - 8], 0x418fe050
lea r9, [rbx]
mov qword ptr [r13 + 8], r9
movabs r9, 0x7efdf81d1be8              ; method entry, block and frame type
mov qword ptr [rbx + 0x10], r9
mov qword ptr [rbx + 0x18], 0
mov qword ptr [rbx + 0x20], 0x11110003
mov qword ptr [r13 - 0x20], r8         ; self, ep
lea r9, [rbx + 0x20]
mov qword ptr [r13 - 0x18], r9
mov qword ptr [rbp - 0x10], 0x418fe068
lea r9, [rbp - 8]
mov qword ptr [r13 - 8], r9
add rbx, 0x28
sub r13, 0x38
mov qword ptr [r12 + 0x10], r13
cmp r8, 1                              ; the comparison
mov r8d, 0x14
mov r9d, 0
cmovne r8, r9
xor r8, 0x14
sub rbx, 0x28                          ; and back
add r13, 0x38
mov qword ptr [r12 + 0x10], r13
```

With `==` or `>` only the four instructions in the middle are left. Use `unless a == b`, `until`, or `> 0` for a mask.

**Few comparisons per byte.** ZJIT makes every comparison a Ruby object first and then tests it:

```
cmp rdx, 0x7d                          ; byte == 62
mov esi, 0x14
mov ecx, 0
cmovne rsi, rcx
test rsi, -5
jne ...
```

Put the common case first. In a loop that ends at `>`, `=` or a space, `byte > 62` lets every letter through after one of
these.

**Guard a string before the loop.** A guard inside a loop runs every time, because ZJIT does not move it out. `src.getbyte(pos)`
checks that `src` is a String for every byte unless something before the loop has. `len = src.bytesize` does, and its
result needs no guard either, unlike `@len`. A letter of a tag name went from 83 to 73 instructions. Where the size is not
needed, a line with `src.bytesize` alone is there for that reason.

**One layout, inside the object.** Ruby gives an object with more than 126 instance variables a hash table instead, and
the engine got four times slower at 127. It also makes the first object of a class too small and puts the variables
elsewhere, so a second one has another shape. `Rewriter` runs one engine when it is loaded, and a test checks both. The
engine has 124 now: to add one, take one away.

**Fewer calls into C.** `String#byteindex` costs 17 ns however near the result is, and `bytesplice` 60 to 80:

- `judge_value` remembers where the next `&`, `>`, `<` and `://` are, and searches again only behind them. When something
  has to look back, it must restore those *and* put back what was found, or the time gets quadratic. `script/growth`
  looks for that.
- An unchanged tag is written and taken back when only its spacing is odd. What was pending before it stays written then,
  or every such tag would copy all of the document before it.
- `out << 34` appends a byte in 9 ns, and `out << "\""` takes 25.
- Input that stays is copied in one piece, up to the next change.

**Tables without collisions.** Tag names find their index with one load and one comparison. document-lg needed 2.8
probes per name before.

**Less work.** The largest gain was not the JIT's: a second pass over the output, which looks for elements that only appear
once others are gone, ran on every page with a script and a title, and is not needed for those.

## Tried and dropped

- **`string_view`** 0.2.1, in copies of `lib/` outside the repository, on this engine and all inputs, compared with plain
  Ruby at 1.00: copying to the output through a reused view 0.88, checking a value with `count` on a view instead of the
  remembered positions 0.89, checking an `href` with `count` instead of the byte loop 0.89. The cost is the call and the
  check of the arguments in C, on values of 5 to 30 bytes. It pays off on long values, and those are found with
  `byteindex` here. It is a C extension as well, so `lib/` could not use it anyway.
- **Reading short quoted values byte by byte** instead of searching for the quote: 6 to 9 % faster on own-table, 8 to 9 %
  slower on a news page with long values, nothing over all.
- **Looking at two bytes before searching for `<`**: no difference. One byte is worth it, since a tag often follows
  another directly.
- **A table lookup per byte** (`String#getbyte` or `Array#[]` on a constant) instead of range checks: 18 ns against
  15 for a name of four letters.
- **`IO::Buffer#get_value`** reads four bytes at once, but through a call into C, and Ruby warns that it is experimental.
- **Inlining `open_element` by hand**: 1.4 %, and gone once an open element was one array entry instead of two.

## Notes on the playbook

`~/nokogiri-pure/docs/ZJIT_PLAYBOOK.md` was the starting point, and most of it holds. What does not, at this commit:

- "`ratio_in_zjit` at least 99.99 %" cannot be read after `reset_stats!`, see above. Subtract `vm_insn_count` yourself.
- No side exits is not enough. The last version of a method hides them as generic sends: look at
  `send_fallback_send_no_profiles` and `getivar_fallback_no_side_exits` too.
- `<<` by a constant is inlined, like `>>`. Only a shift by a variable calls C.
- `String.new(capacity: n)` does not exit, it is a generic send.
- "Leap with `byteindex`" is right from about ten bytes on.
- It does not mention the frame of `!=`, the limit of 126 variables, or what four versions mean for long methods.
