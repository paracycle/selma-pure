# frozen_string_literal: true

# Measures the Selma on the load path and prints one marshalled result per job.
# usage: ruby -I<lib> worker.rb SECONDS [NAME...]

require "digest"
require "selma"
require_relative "inputs"
require_relative "../../test/benchmark/selma_config"

seconds = Float(ARGV.shift)
names = ARGV
rewriters = {
  "sanitize" => Selma::Rewriter.new(sanitizer: Selma::Sanitizer.new(Selma::Sanitizer::Config::RELAXED)),
  "rewrite" => Selma::Rewriter.new(sanitizer: nil, handlers: [
    SelmaConfig::HrefHandler.new, SelmaConfig::SpanHandler.new, SelmaConfig::ImgHandler.new
  ]),
}
clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
stats = defined?(RubyVM::ZJIT) && RubyVM::ZJIT.enabled? && RubyVM::ZJIT.stats_enabled?

inputs = Benchmarks::Inputs.all.select { |name, _html| names.empty? || names.include?(name) }
if stats
  # ZJIT compiles a method again when input takes a turn it has not seen, so every input has to have been there before
  2.times do
    inputs.each_value do |html|
      rewriters.each_value { |rewriter| (html.bytesize > 1_000_000 ? 30 : 300).times { rewriter.rewrite(html) } }
    end
  end
end

results = inputs.flat_map do |name, html|
  rewriters.map do |job, rewriter|
    # past the compilation thresholds, and long enough to settle
    started = clock.call
    calls = 0
    while calls < 60 || clock.call - started < seconds / 2
      rewriter.rewrite(html)
      calls += 1
      break if clock.call - started > seconds * 5
    end

    GC.start
    GC.disable
    before = GC.stat(:total_allocated_objects)
    3.times { rewriter.rewrite(html) }
    allocated = (GC.stat(:total_allocated_objects) - before) / 3
    GC.enable

    if stats
      RubyVM::ZJIT.reset_stats!
      # the one counter that a reset leaves alone, which would add the warmup to every ratio
      interpreted = RubyVM::ZJIT.stats[:vm_insn_count]
    end
    # the best of several rounds, since noise only ever adds time
    best = Array.new(5) do
      started = clock.call
      calls = 0
      begin
        rewriter.rewrite(html)
        calls += 1
      end while clock.call - started < seconds / 5
      (clock.call - started) / calls
    end.min
    result = { job: job, input: name, bytes: html.bytesize, seconds: best, allocated: allocated,
               digest: Digest::SHA256.hexdigest(rewriter.rewrite(html)) }
    if stats
      counters = RubyVM::ZJIT.stats
      counters[:vm_insn_count] -= interpreted
      counters[:ratio_in_zjit] = 100.0 * counters[:zjit_insn_count] / (counters[:zjit_insn_count] + counters[:vm_insn_count])
      result[:stats] = counters
    end
    result
  end
end
$stdout.binmode.write(Marshal.dump(results))
