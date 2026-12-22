# frozen_string_literal: true

require "etc"
require "pp"
require_relative "reducer"

module Differential
  # Answers test cases with the native gem, with this port, and with this port without its shortcuts, and finds the cases
  # on which they differ.
  #
  # Three differences are known and only counted:
  # - The native gem ends the process on a few arguments for which this port raises an exception.
  # - With a memory limit it sometimes accepts and sometimes refuses the same input, because the size of a hash table in
  #   lol-html depends on a random seed. Then it is enough that one of its answers is that of this port.
  # - In the final pass, lol-html loses track after `<noscript x=>`, and this port treats it like `<noscript x=1>`.
  class Comparison
    NATIVE = File.expand_path("~/src/selma-ref/native/selma/lib")
    PORT = File.expand_path("../../lib", __dir__)

    # *failing* holds the indices of the cases on which the sides differ, *known* the number of those left out.
    Result = Struct.new(:cases, :outputs, :failing, :known)

    # One Selma in a process of its own. A case that kills the process has the result :crash.
    class Side
      WORKER = File.expand_path("worker.rb", __dir__)

      def initialize(lib, *arguments)
        @command = [RbConfig.ruby, "--zjit", "-W0", "-I", lib, WORKER, *arguments]
        start
      end

      def send(cases)
        Marshal.dump(cases, @io)
        @io.flush
      rescue Errno::EPIPE
        nil
      end

      def receive(cases)
        Marshal.load(@io)
      rescue EOFError, TypeError
        start
        return [[:crash]] if cases.size == 1

        cases.flat_map { |test_case| run([test_case]) }
      end

      def run(cases)
        send(cases)
        receive(cases)
      end

      private

      def start
        @io&.close
        @io = IO.popen(@command, "r+b", err: File::NULL)
      end
    end

    def initialize(native: NATIVE, jobs: [Etc.nprocessors / 3, 1].max, failures: 3)
      @native = native
      @jobs = jobs
      @failures = failures
    end

    # Runs the case the block returns for every index in *indices*, in several processes. A block that returns nil skips
    # one.
    def run(indices, &make)
      readers = Array.new(@jobs) do |job|
        reader, writer = IO.pipe(binmode: true)
        fork do
          reader.close
          Marshal.dump(work(indices, job, &make), writer)
          writer.close
          exit!(0)
        end
        writer.close
        reader
      end
      answers = readers.map { |reader| Marshal.load(reader) }
      Process.waitall
      Result.new(answers.sum { |answer| answer[0] }, answers.sum { |answer| answer[1] },
        answers.flat_map { |answer| answer[2] }.sort, answers.sum { |answer| answer[3] })
    end

    # Prints *test_case* reduced, with its results.
    def explain(test_case)
      # stay with the kind of difference that was found
      agreement = ->(results) { results.values.map { |result| results.values.index(result) } }
      original = agreement.call(answer(test_case))
      reduced = Reducer.new(test_case) { |candidate| agreement.call(answer(candidate)) == original }.call
      pp(reduced)
      answer(reduced).each { |name, result| puts "  #{name}: #{result.inspect}" }
    end

    # The result of every side.
    def answer(test_case)
      sides.transform_values { |side| side.run([test_case]).first }
    end

    private

    def sides
      @sides ||= { native: Side.new(@native), port: Side.new(PORT), general: Side.new(PORT, "general") }
    end

    def work(indices, job)
      # those of the parent have one pipe each
      @sides = nil
      count = 0
      outputs = 0
      failing = []
      known = 0
      mine = (indices.min + job).step(by: @jobs, to: indices.max)
      mine.each_slice(100) do |batch|
        cases = batch.to_h { |index| [index, yield(index)] }.compact
        next if cases.empty?

        count += cases.size
        sides.each_value { |side| side.send(cases.values) }
        results = sides.values.map { |side| side.receive(cases.values) }
        cases.each_key.with_index do |index, position|
          answers = results.map { |result| result[position] }
          outputs += 1 if answers[0][0] == :output
          next if answers.uniq.size == 1

          known?(cases[index], *answers) ? known += 1 : failing << index
        end
        break if failing.size >= @failures * 20
      end
      [count, outputs, failing, known]
    end

    def known?(test_case, native, port, general)
      return false unless port == general
      return port[0] == :error if native == [:crash]
      return true if test_case[:memory] && Array.new(20) { test_case }.each_slice(4).cycle(20).any? { |same| sides[:native].run(same).include?(port) }

      # a case with several inputs has the results after the first one at the end of the list
      results = ->(answer) { [answer.take(4), *answer.drop(4)] }
      lost_track = results.call(native).zip(results.call(port)).all? { |theirs, ours| theirs == ours || [theirs, ours].any? { |answer| answer[0] == :output && answer[1].match?(LOSES_TRACK) } }
      lost_track || agree_once_mended?(test_case, port)
    end

    LOSES_TRACK = /(<noscript[^>]*=)\s*>/i

    # Whether the sides agree on the same input with `<noscript x=1>`, and this port's answer is the one it had before.
    def agree_once_mended?(test_case, port)
      mend = ->(html) { html.valid_encoding? ? html.gsub(LOSES_TRACK, "\\11>") : html }
      mended = test_case.merge(html: mend.call(test_case[:html]))
      mended[:again] = test_case[:again].map(&mend) if test_case[:again]
      return false if mended == test_case

      ours = sides[:port].run([mended]).first
      ours == sides[:native].run([mended]).first && mend.call(ours.inspect) == mend.call(port.inspect)
    end
  end
end
