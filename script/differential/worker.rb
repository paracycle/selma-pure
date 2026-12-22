# frozen_string_literal: true

# Answers test cases on standard input with results on standard output, both marshalled in batches.
# usage: ruby -I<lib> worker.rb [general]

require_relative "runner"

Selma::Rewriter.general_path_only = true if ARGV.first == "general"
input = $stdin.binmode
output = $stdout.dup.binmode
$stdout.reopen($stderr)
until input.eof?
  results = Marshal.load(input).map { |test_case| Differential::Runner.call(test_case) }
  Marshal.dump(results, output)
  output.flush
end
