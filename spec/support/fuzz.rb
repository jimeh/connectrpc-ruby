# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "shellwords"
require "stringio"
require "zlib"
require "connectrpc"

# Seeded property tests for the parsers that read peer bytes; see
# docs/plans/fuzzing.md (D4, D5 and D7) and docs/development.md. Each property
# compares the code under test with an independent model over generated and
# corpus cases. A case is a configuration, input bytes and a chunking; the
# runner executes it in a worker thread under a per-case deadline, shrinks a
# failing case with ddmin, and writes corpus-format failure files.
module Fuzz
  ROOT = File.expand_path("../..", __dir__)
  DEFAULT_SEED = 20_261_210
  # The largest read any reader under test may request.
  MAX_READ = 16_384
  CASE_DEADLINE = 5.0
  KILL_BOUND = 2.0
  SHRINK_SECONDS = 30.0

  # Raised by scripted inputs when a reader exceeds its progress budget. It is
  # not a StandardError, so the code under test cannot convert it into a
  # protocol error on the way out.
  class Hang < Exception; end # rubocop:disable Lint/InheritException -- must pass through library rescue clauses

  # A property violation: a model mismatch, a broken invariant or a crash.
  class Failure < StandardError
    attr_reader :kind, :observed

    def initialize(kind, message, observed: nil)
      super(message)
      @kind = kind
      @observed = observed
    end
  end

  Case = Struct.new(:config, :input, :chunks, keyword_init: true) do
    def entry
      { "config" => config, "input" => input.unpack1("H*"), "chunks" => chunks }
    end

    def digest = Digest::SHA256.hexdigest(JSON.generate(entry))[0, 16]
  end

  # generate(rng) returns a Case or nil (discarded); model(case) returns the
  # expected outcome or :undecidable (discarded); run(case) returns the observed
  # outcome; invariant(case, observed) raises Failure; predicates name the
  # input classes pending markers may cover; coverage is [fraction, test] and
  # requires that fraction of generated cases to reach the outcome class the
  # property targets.
  Property = Struct.new(:name, :target, :cases, :generate, :model, :run, :invariant, :predicates, :coverage, :file,
                        keyword_init: true)

  module_function

  def run_seed = Integer(ENV.fetch("CONNECTRPC_FUZZ_SEED", DEFAULT_SEED.to_s), 10)
  def scale = Float(ENV.fetch("CONNECTRPC_FUZZ_CASES", "1"))
  def only = ENV["CONNECTRPC_FUZZ_ONLY"]&.then { |value| value.split(",").map(&:strip).reject(&:empty?) }
  def case_index = ENV["CONNECTRPC_FUZZ_CASE"]&.then { |value| Integer(value, 10) }
  def replay_path = ENV.fetch("CONNECTRPC_FUZZ_REPLAY", nil)
  def log_path = ENV.fetch("CONNECTRPC_FUZZ_LOG", nil)
  def progress_path = ENV.fetch("CONNECTRPC_FUZZ_PROGRESS", nil)
  def selected?(name) = only.nil? || only.include?(name)
  # A property's failure directory: CONNECTRPC_FUZZ_FAILURES, or its package's (D7).
  def failures_root(file = nil) = ENV.fetch("CONNECTRPC_FUZZ_FAILURES") { File.join(ROOT, Package.failures(file)) }

  # Derived from the run seed and the property name alone, so adding a
  # property leaves every other property's cases unchanged.
  def property_seed(name) = Digest::SHA256.digest("#{run_seed}/#{name}").unpack1("Q>")

  def case_random(name, index)
    Random.new(Digest::SHA256.digest("#{property_seed(name)}/#{index}").unpack1("Q>"))
  end

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def hex(bytes, limit = nil)
    text = bytes.unpack1("H*")
    limit && text.bytesize > limit ? "#{text[0, limit]}... (#{bytes.bytesize} bytes)" : text
  end

  # Compares an expected outcome with an observed one. An expected
  # {"any" => [...]} accepts any listed alternative.
  def match?(expected, observed) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
    case expected
    when Hash
      return expected["any"].any? { |option| match?(option, observed) } if expected.keys == ["any"]

      observed.is_a?(Hash) && expected.keys.sort == observed.keys.sort &&
        expected.all? { |key, value| match?(value, observed[key]) }
    when Array
      observed.is_a?(Array) && expected.size == observed.size &&
        expected.each_index.all? { |index| match?(expected[index], observed[index]) }
    else
      expected == observed
    end
  end

  # Names the first outcome field that differs, nested fields joined by dots.
  # An end or result field carries its expected value, so shrinking keeps the
  # failure the model expected rather than drifting to another one. Against
  # alternatives, it diffs the one whose end or result the observation
  # reached, or else the first.
  def difference(expected, observed)
    return "any:#{difference(alternative(expected['any'], observed), observed)}" if any?(expected)

    key = differing_key(expected, observed)
    return "value" unless key
    return "#{key}.#{difference(expected[key], observed[key])}" if expected[key].is_a?(Hash)

    %w[end result].include?(key) ? "#{key}=#{JSON.generate(expected[key])}" : key
  end

  def differing_key(expected, observed)
    return unless expected.is_a?(Hash) && observed.is_a?(Hash)

    (expected.keys | observed.keys).find { |name| !match?(expected[name], observed[name]) }
  end

  def any?(expected) = expected.is_a?(Hash) && expected.keys == ["any"]

  def alternative(options, observed)
    reached = options.find do |option|
      option.is_a?(Hash) && observed.is_a?(Hash) &&
        %w[end result].any? { |key| option.key?(key) && match?(option[key], observed[key]) }
    end
    reached || options.first
  end

  # The first backtrace line inside core's or a package's lib/, relative to
  # the checkout.
  def library_frame(error)
    line = (error.backtrace || []).find { |frame| frame.match?(%r{\A#{Regexp.escape(ROOT)}/(gems/[^/]+/)?lib/}) }
    line&.delete_prefix("#{ROOT}/")
  end

  def crash(error)
    { "crash" => { "class" => error.class.name, "message" => text(error.message), "frame" => library_frame(error) } }
  end

  # A diagnostic that JSON can carry: valid UTF-8 as a string, anything else
  # as {"hex" => bytes}, which no string equals, so failure files and pending
  # outcomes stay exact.
  def text(value)
    utf8 = value.dup.force_encoding(Encoding::UTF_8)
    utf8.valid_encoding? ? utf8 : { "hex" => value.b.unpack1("H*") }
  end

  # Property names declared per target, so corpus and replay rows that name
  # no declared property fail instead of being skipped silently.
  def registry = @registry ||= Hash.new { |hash, target| hash[target] = [] }

  def corpus(target)
    path = File.join(ROOT, "spec/fixtures/fuzz/#{target}.jsonl")
    File.exist?(path) ? load_cases(path) : []
  end

  def load_cases(path)
    File.readlines(path, chomp: true).each_with_index.filter_map do |line, index|
      next if line.strip.empty?

      JSON.parse(line).merge("line" => "#{File.basename(path)}:#{index + 1}")
    end
  end

  def log(property, label, kase)
    path = log_path
    return unless path

    File.open(path, "a") { |file| file.puts([property, label, kase&.digest || "discarded"].join("\t")) }
  end

  # Start and finish records around every case and shrink attempt, for the
  # campaign supervisor (scripts/fuzz_campaign.rb), which ends a case that
  # started without finishing within its stall deadline. A finish record's
  # outcome is the case's final disposition: pass, fail, pending, discarded,
  # hang or error. Written only when CONNECTRPC_FUZZ_PROGRESS names a file;
  # each record is one unbuffered append, so a killed or aborted worker leaves
  # every earlier record.
  module Progress
    module_function

    def start(property, label, attempt) = write("start", property, label, attempt)
    def finish(property, label, attempt, outcome) = write("finish", property, label, attempt, outcome)

    def write(event, property, label, attempt, outcome = nil)
      path = Fuzz.progress_path
      return unless path

      record = { "event" => event, "property" => property, "seed" => Fuzz.run_seed, "case" => label }
      record["attempt"] = attempt if attempt
      record["outcome"] = outcome if outcome
      File.write(path, "#{JSON.generate(record)}\n", mode: "a")
    end
  end

  # Per-run counts per property, printed once the RSpec run ends.
  module Summary
    module_function

    def counts = @counts ||= {}
    def outcomes = @outcomes ||= Hash.new { |hash, name| hash[name] = Hash.new(0) }
    def skipped = @skipped ||= []
    def ran = @ran ||= []

    # The outcome class a histogram counts: how a passing case ended (its end
    # or result, by error code), "crash" or "other". A skip-path case ends
    # twice, as "full/skip".
    def outcome_class(observed)
      return "other" unless observed.is_a?(Hash)
      return "crash" if observed.key?("crash")
      return observed.values_at("full", "skip").map { |path| outcome_class(path) }.join("/") if observed.key?("skip")

      ending(observed.fetch("end") { observed["result"] })
    end

    def ending(value)
      case value
      when String then value
      when Array then value.first.to_s
      else "other"
      end
    end

    def record(name, **values)
      entry = counts[name] ||= Hash.new(0)
      values.each { |key, value| entry[key] += value }
    end

    def skip(name) = skipped << name

    # A replay fails when it runs no row, when a row names no property the
    # loaded specs declare, or when a property that ran skipped one of its
    # rows. Rows of properties that RSpec or CONNECTRPC_FUZZ_ONLY left out
    # need not run.
    def check_replay!
      path = Fuzz.replay_path
      return unless path

      rows = Fuzz.load_cases(path)
      unknown = unknown_rows(rows)
      expected = rows.count { |entry| ran.include?(entry["property"]) }
      replayed = counts.values.sum { |entry| entry[:corpus] }
      return if unknown.empty? && replayed.positive? && replayed == expected

      raise "CONNECTRPC_FUZZ_REPLAY ran #{replayed} of #{expected} rows for the properties that ran in #{path}; " \
            "rows naming no loaded property: [#{unknown}]"
    end

    # Lines of rows whose property no loaded spec declares, joined; empty when
    # every row names a declared property.
    def unknown_rows(rows)
      declared = Fuzz.registry.values.flatten
      rows.reject { |entry| declared.include?(entry["property"]) }.map { |entry| entry["line"] }.join(", ")
    end

    def report
      return if counts.empty? && skipped.empty?

      lines = ["", "Property tests (CONNECTRPC_FUZZ_SEED=#{Fuzz.run_seed}, CONNECTRPC_FUZZ_CASES=#{Fuzz.scale}):"]
      counts.sort.each do |name, entry|
        lines << format("  %<name>s: corpus %<corpus>d, pending %<pending>d, generated %<generated>d, " \
                        "discarded %<discarded>d", name: name, corpus: entry[:corpus], pending: entry[:pending],
                                                   generated: entry[:generated], discarded: entry[:discarded])
      end
      lines << "  skipped by CONNECTRPC_FUZZ_ONLY: #{skipped.sort.join(', ')}" unless skipped.empty?
      $stdout.puts(lines)
    end
  end

  # Declares one RSpec example per property.
  module DSL
    def property(name, target:, cases:, generate:, model:, run:, invariant: nil, predicates: {}, coverage: nil)
      file = caller_locations(1, 1).first.path.delete_prefix("#{Fuzz::ROOT}/")
      Fuzz.registry[target] << name
      definition = Property.new(name: name, target: target, cases: cases, generate: generate, model: model, run: run,
                                invariant: invariant, predicates: predicates, coverage: coverage, file: file)
      # The caller metadata gives the example its declaration line, so a
      # file:line selection picks one property.
      it "property #{name}", caller: caller, fuzz_property: name, fuzz_file: file, fuzz_floor: coverage&.first do
        unless Fuzz.selected?(name)
          Fuzz::Summary.skip(name)
          skip "not selected by CONNECTRPC_FUZZ_ONLY"
        end
        Fuzz::Runner.new(definition).run
      end
    end
  end

  # Runs one property: corpus cases first, then generated ones. The first
  # failure is minimized, written to a failure file and fails the example.
  class Runner # rubocop:disable Metrics/ClassLength -- one place owns case execution, pending and reporting
    def initialize(property)
      @property = property
      @name = property.name
      @markers = Fuzz.corpus(property.target).select do |entry|
        entry["property"] == @name && entry.dig("pending", "predicate")
      end
      @hits = @generated = @attempts = 0
    end

    def run
      Summary.ran << @name
      check_names unless Fuzz.replay_path
      corpus_entries.each { |entry| run_corpus(entry) }
      return if Fuzz.replay_path

      indices.each { |index| run_generated(index) }
      check_coverage
    end

    private

    def corpus_entries
      entries = if Fuzz.replay_path
                  Fuzz.load_cases(Fuzz.replay_path)
                elsif Fuzz.case_index
                  []
                else
                  Fuzz.corpus(@property.target)
                end
      entries.select { |entry| entry["property"] == @name }
    end

    def check_names
      unknown = Fuzz.corpus(@property.target).filter_map { |entry| entry["line"] unless known?(entry["property"]) }
      return if unknown.empty?

      fail_property("corpus rows name no declared #{@property.target} property: #{unknown.join(', ')}", nil)
    end

    def known?(name)
      Fuzz.registry[@property.target].include?(name) || Fuzz.elsewhere[@property.target].include?(name)
    end

    def indices
      index = Fuzz.case_index
      index ? [index] : (0...(@property.cases * Fuzz.scale).ceil)
    end

    def build(entry)
      Case.new(config: entry.fetch("config"), input: [entry.fetch("input")].pack("H*").b, chunks: entry["chunks"] || [])
    end

    def run_corpus(entry)
      label = entry.fetch("line")
      tracked(label) do |record|
        kase = build(entry)
        Fuzz.log(@name, "corpus #{label}", kase)
        expected = @property.model.call(kase)
        fail_property("corpus case #{label} is undecidable for the model", kase) if expected == :undecidable
        status, detail = execute(kase, expected)
        hang!(kase, detail, label, record) if status == :hang
        Summary.record(@name, corpus: 1)
        next record.finish(check_pending(entry, kase, expected, status, detail)) if entry["pending"]
        next fail_case(kase, expected, detail, label) if status == :fail
        next record.finish("pass") if Fuzz.match?(entry.fetch("outcome"), detail)

        fail_case(kase, entry["outcome"],
                  Failure.new("corpus", "observed outcome differs from the corpus outcome", observed: detail), label)
      end
    end

    # A pending case passes only while it reproduces its pinned outcome.
    # Pinned outcomes compare by plain equality: a marker pins one exact
    # outcome, never a set of alternatives. Returns the case's disposition.
    def check_pending(entry, kase, expected, status, detail)
      pending = entry["pending"]
      marker = "pending case #{entry['line']} (issue #{pending['issue']})"
      fail_property("#{marker} now matches the model; remove its marker", kase) if status == :pass
      if pending.fetch("outcome") == detail.observed
        Summary.record(@name, pending: 1)
        return "pending"
      end

      text = "#{marker} failed differently from its pinned outcome: #{detail.message}"
      fail_case(kase, expected, Failure.new("pending", text, observed: detail.observed), entry["line"])
    end

    # A failing case finishes its record before it is shrunk, so no shrink
    # attempt's records nest inside it.
    def run_generated(index)
      kase, expected, failure = tracked(index) { |record| run_generated_case(index, record) }
      # D4: a hang, including a progress-budget violation, is not shrunk.
      fail_case(kase, expected, failure, index, shrink: failure.kind != "progress") if failure
    end

    # Runs generated case index and finishes its record with the case's
    # disposition. Returns [kase, expected, failure] for a failure.
    def run_generated_case(index, record)
      kase, expected, status, detail = generated(index)
      hang!(kase, detail, index, record) if status == :hang
      outcome = disposition(kase, status, detail)
      record.finish(outcome)
      [kase, expected, detail] if outcome == "fail"
    end

    def disposition(kase, status, detail)
      case status
      when :discarded
        Summary.record(@name, discarded: 1)
        "discarded"
      when :pass
        count_outcome(Summary.outcome_class(detail))
        "pass"
      else
        return "fail" unless pending_variant?(kase, detail)

        count_pending
        "pending"
      end
    end

    # Generates, models and executes one case; returns [kase, expected,
    # status, detail], with status :discarded when the generator or the model
    # gives up.
    def generated(index)
      kase = @property.generate.call(Fuzz.case_random(@name, index))
      expected = kase ? @property.model.call(kase) : :undecidable
      kase = nil if expected == :undecidable
      Fuzz.log(@name, index, kase)
      return [nil, nil, :discarded] unless kase

      count_generated(expected)
      [kase, expected, *execute(kase, expected)]
    end

    def count_outcome(name) = Summary.outcomes[@name][name] += 1

    def count_pending
      count_outcome("pending")
      Summary.record(@name, pending: 1)
    end

    def count_generated(expected)
      @generated += 1
      hit = @property.coverage&.last&.call(expected) ? 1 : 0
      @hits += hit
      Summary.record(@name, generated: 1, targeted: hit)
    end

    # A generated case inside a pending marker's predicate counts as pending
    # only when it reproduces the marker's pinned outcome exactly.
    def pending_variant?(kase, failure)
      marker = @markers.find { |entry| @property.predicates.fetch(entry.dig("pending", "predicate")).call(kase) }
      marker && marker.dig("pending", "outcome") == failure.observed
    end

    # A run must execute at least half of its planned generated cases, and
    # once it executes 20 or more, reach the targeted outcome class often
    # enough; a generator that drifts into discards or the wrong class fails.
    def check_coverage
      return if Fuzz.case_index

      planned = indices.size
      if @generated * 2 < planned
        fail_property("executed #{@generated} of #{planned} planned generated cases; the rest were discarded", nil)
      end
      fraction, = @property.coverage
      return unless fraction && @generated >= 20
      return if @hits >= fraction * @generated

      fail_property("generator reached the targeted outcome class in #{@hits} of #{@generated} cases, " \
                    "below #{(fraction * 100).round}%", nil)
    end

    # One case's or shrink attempt's progress records: the start record on
    # creation, then exactly one finish record with the case's disposition.
    class Tracked
      def initialize(property, label, attempt)
        @fields = [property, label, attempt]
        Progress.start(*@fields)
      end

      def finish(outcome)
        return if @finished

        @finished = true
        Progress.finish(*@fields, outcome)
      end

      # Leaves a hung shrink attempt open after its block returns; the caller
      # finishes it once the failure file is written.
      def defer = tap { @deferred = true }
      def deferred? = @deferred
      def finished? = @finished
    end

    # Runs the block between a case's start and finish records and returns
    # its value. The block finishes the record with the case's disposition; a
    # hang finishes it after the failure file and before the stuck thread is
    # joined (D4). A property failure the block raises finishes it as fail,
    # after any failure file, and any other exception as error.
    def tracked(label, attempt: nil)
      record = Tracked.new(@name, label, attempt)
      yield record
    rescue RSpec::Expectations::ExpectationNotMetError
      record&.finish("fail")
      raise
    ensure
      record&.finish("error") unless record&.deferred?
    end

    # Runs one case in a worker thread joined under the per-case deadline.
    # Returns [:pass, observed], [:fail, Failure] or [:hang, thread].
    def execute(kase, expected)
      result = nil
      worker = Thread.new do
        Thread.current.report_on_exception = false
        Thread.current[:fuzz_inputs] = []
        result = evaluate(kase, expected)
      end
      worker.join(CASE_DEADLINE) ? result : [:hang, worker]
    end

    def evaluate(kase, expected)
      observed = @property.run.call(kase)
      unless Fuzz.match?(expected, observed)
        return [:fail, Failure.new(mismatch_kind(expected, observed), "observed outcome differs from the model",
                                   observed: observed)]
      end
      @property.invariant&.call(kase, observed)
      [:pass, observed]
    rescue Failure => e
      [:fail, e]
    rescue Hang => e
      [:fail, Failure.new("progress", e.message)]
    rescue Exception => e # rubocop:disable Lint/RescueException -- report any harness escape as a failure
      backtrace = Array(e.backtrace).first(6).join("\n  ")
      [:fail, Failure.new("harness:#{e.class}", "#{e.class}: #{Fuzz.text(e.message)}\n  #{backtrace}")]
    end

    # The shrink key: a crash keeps its class and raising library frame, so
    # minimization cannot trade one exception for another.
    def mismatch_kind(expected, observed)
      crash = observed["crash"] if observed.is_a?(Hash)
      return "crash:#{crash['class']}@#{crash['frame']}" if crash

      "outcome:#{Fuzz.difference(expected, observed)}"
    end

    # One reported case: its input, the model's outcome and how it failed.
    Result = Struct.new(:kase, :expected, :failure)

    def fail_case(kase, expected, failure, label, shrink: false)
      original = Result.new(kase, expected, failure)
      return report(original, original, label) unless shrink

      shrinker = Shrinker.new(kase, failure.kind) { |candidate| attempt(candidate, label) }
      best, best_failure = shrinker.run(failure)
      minimized = Result.new(best, @property.model.call(best), best_failure)
      return report(original, minimized, label) unless shrinker.hung

      report_hung_attempt(original, minimized, shrinker, label)
    ensure
      abandon_hung_attempt(shrinker&.worker) if @hung_attempt && !@hung_attempt.finished?
    end

    # Writes the failure file with the hung shrink attempt as a separate
    # case, then finishes the attempt as a hang and stops its thread.
    def report_hung_attempt(original, minimized, shrinker, label)
      path = closing_hang(shrinker.worker, @hung_attempt) do
        hung = hang_result(shrinker.hung, "no completion within #{CASE_DEADLINE}s; not minimized")
        write_failure(label, [entry(minimized, "minimized", label), entry(original, "original", label),
                              entry(hung, "shrink attempt", label)])
      end
      raise_failure(message(original, minimized, label, path,
                            "a shrink attempt hung and ended shrinking; the failure file holds it as a separate case"))
    end

    # An exception before the failure file was written leaves no hang to
    # report: the attempt finishes as an error, its thread is still stopped,
    # and the exception propagates.
    def abandon_hung_attempt(worker)
      finish_error(@hung_attempt)
      stop(worker, nil)
    end

    # Writes a hang's failure file (the block), then its finish record, then
    # stops the stuck thread (D4). The thread is stopped even when a write
    # raises: the record then finishes as an error if it can, and the first
    # error propagates, unless the thread survives its kill and the run
    # aborts. Returns the failure file's path.
    def closing_hang(worker, record)
      path = yield
      record.finish("hang")
      path
    ensure
      finish_error(record)
      stop(worker, path)
    end

    # Finishes a record that is still open as an error; a progress write that
    # fails here must not replace the error already propagating.
    def finish_error(record)
      record.finish("error")
    rescue IOError, SystemCallError
      nil
    end

    # Returns [Failure, nil] for a candidate that fails the same way, nil for
    # one that does not, and [nil, thread] for one that hangs, whose record
    # stays open until fail_case writes the failure file.
    def attempt(candidate, label)
      @attempts += 1
      tracked(label, attempt: @attempts) do |record|
        expected = @property.model.call(candidate)
        status, detail = expected == :undecidable ? [:discarded] : execute(candidate, expected)
        if status == :hang
          @hung_attempt = record.defer
          next [nil, detail]
        end
        record.finish(status.to_s)
        [detail, nil] if status == :fail
      end
    end

    def report(original, minimized, label)
      entries = [entry(original, "original", label)]
      entries.unshift(entry(minimized, "minimized", label)) unless minimized.equal?(original)
      path = write_failure(label, entries)
      raise_failure(message(original, minimized, label, path))
    end

    def hang_result(kase, text)
      Result.new(kase, @property.model.call(kase), Failure.new("hang", text, observed: { "hang" => CASE_DEADLINE }))
    end

    def hang!(kase, worker, label, record)
      progress = (worker[:fuzz_inputs] || []).map(&:progress)
      backtrace = Array(worker.backtrace).first(12)
      hung = nil
      path = closing_hang(worker, record) do
        hung = hang_result(kase, "no completion within #{CASE_DEADLINE}s; not minimized")
        write_failure(label, [entry(hung, "original", label)])
      end
      raise_failure(message(hung, nil, label, path,
                            "last reads: #{progress.join('; ')}\n  thread backtrace:\n    #{backtrace.join("\n    ")}"))
    end

    # Kills a stuck case thread; a thread that survives the kill would keep
    # running beside later cases, so the run aborts instead.
    def stop(worker, path)
      worker.kill
      return if worker.join(KILL_BOUND)

      abort("Fuzz: #{@name} case thread did not stop after kill; failure file #{path || 'not written'}")
    end

    def entry(result, role, label)
      { "property" => @name, **result.kase.entry, "outcome" => result.expected, "observed" => result.failure.observed,
        "note" => "#{role} (#{result.failure.kind}): #{result.failure.message}",
        "found" => { "seed" => Fuzz.run_seed, "property" => @name, "case" => label } }
    end

    def write_failure(label, entries)
      directory = File.join(Fuzz.failures_root(@property.file), @property.target)
      FileUtils.mkdir_p(directory)
      path = File.join(directory, "#{@name}-#{Fuzz.run_seed}-#{label}.jsonl".gsub(/[^A-Za-z0-9._-]/, "_"))
      File.write(path, entries.map { |line| "#{JSON.generate(line)}\n" }.join)
      path.delete_prefix("#{ROOT}/")
    end

    def message(original, minimized, label, path, extra = nil)
      failure = original.failure
      kase = original.kase
      lines = ["Property #{@name} failed (#{failure.kind}) at case #{label}, CONNECTRPC_FUZZ_SEED=#{Fuzz.run_seed}",
               "  #{failure.message}",
               "  config: #{JSON.generate(kase.config)}",
               "  original input: #{Fuzz.hex(kase.input, 160)}, chunks #{kase.chunks.first(24).inspect}"]
      lines.push(*minimized_lines(original, minimized)) if minimized
      lines << "  #{extra}" if extra
      lines << "  failure file: #{path}"
      lines.push(*replay(label, path))
      lines.join("\n")
    end

    def minimized_lines(original, minimized)
      best = minimized.kase
      shrunk = minimized.equal?(original) ? "not shrunk" : minimized.failure.kind
      ["  minimized input: #{Fuzz.hex(best.input, 160)}, chunks #{best.chunks.first(24).inspect} (#{shrunk})",
       "  expected: #{JSON.generate(minimized.expected)}",
       "  observed: #{JSON.generate(minimized.failure.observed)}"]
    end

    def replay(label, path)
      only = "CONNECTRPC_FUZZ_ONLY=#{@name.shellescape}"
      task, file = Package.replay(@property.file)
      command = "mise run #{task} -- #{file.shellescape}"
      rerun = only
      rerun = "CONNECTRPC_FUZZ_SEED=#{Fuzz.run_seed} #{only} CONNECTRPC_FUZZ_CASE=#{label}" if label.is_a?(Integer)
      # A package task runs in the gem's directory, so its replay file is absolute.
      path = File.expand_path(path, ROOT) unless task == "fuzz"
      ["  replay: #{rerun} #{command}",
       "  replay file: CONNECTRPC_FUZZ_REPLAY=#{path.shellescape} #{only} #{command}"]
    end

    def fail_property(text, kase)
      text = "#{text}\n  config: #{JSON.generate(kase.config)}\n  input: #{Fuzz.hex(kase.input, 160)}" if kase
      raise_failure("Property #{@name}: #{text}")
    end

    def raise_failure(text) = raise(RSpec::Expectations::ExpectationNotMetError, text)
  end

  # Delta debugging (ddmin) over the input bytes, then the chunk list, under a
  # total time cap. A candidate counts only when it fails with the same kind.
  class Shrinker
    attr_reader :hung, :worker

    def initialize(kase, kind, &attempt)
      @best = kase
      @kind = kind
      @attempt = attempt
      @deadline = Fuzz.now + SHRINK_SECONDS
    end

    def run(failure)
      @failure = failure
      catch(:stop) do
        2.times do
          before = @best
          reduce(@best.input.bytes) { |items| @best.dup.tap { |kase| kase.input = items.pack("C*") } }
          reduce(@best.chunks) { |items| @best.dup.tap { |kase| kase.chunks = items } }
          break if before.equal?(@best)
        end
      end
      [@best, @failure]
    end

    private

    def reduce(items, &)
      granularity = 2
      while items.size >= 2
        removed = remove_chunk(items, granularity, &)
        if removed
          items = removed
          granularity = [granularity - 1, 2].max
        else
          break if granularity >= items.size

          granularity = [granularity * 2, items.size].min
        end
      end
      fails?(yield([])) if items.size == 1
    end

    def remove_chunk(items, granularity)
      size = (items.size / granularity.to_f).ceil
      (0...items.size).step(size) do |start|
        candidate = items.take(start) + items.drop(start + size)
        return candidate if fails?(yield(candidate))
      end
      nil
    end

    def fails?(candidate)
      throw :stop if Fuzz.now > @deadline
      failure, hung = @attempt.call(candidate)
      if hung
        @hung = candidate
        @worker = hung
        throw :stop
      end
      return false unless failure&.kind == @kind

      @best = candidate
      @failure = failure
      true
    end
  end

  # Generators shared by the targets. Every value comes from the case's Random.
  module Gen
    module_function

    def pick(rng, items) = items[rng.rand(items.size)]
    def chance?(rng, probability) = rng.rand < probability

    def weighted(rng, table)
      point = rng.rand * table.values.sum
      table.each do |value, weight|
        return value if point < weight

        point -= weight
      end
      table.keys.last
    end

    # Random or highly compressible bytes.
    def bytes(rng, size)
      return rng.bytes(size) if chance?(rng, 0.5)

      (pick(rng, ["a", "ab", "\0", "xyz0"]) * (size + 4)).byteslice(0, size)
    end

    # A length biased toward 0, 1, the bound and the 16 KiB read size.
    def length(rng, bound, max: bound + 64)
      edges = [0, 1, 2, bound - 1, bound, bound + 1, MAX_READ - 1, MAX_READ, MAX_READ + 1].grep(0..max)
      chance?(rng, 0.6) ? pick(rng, edges) : rng.rand(max + 1)
    end

    # Read caps: interior reads return 1 to 16,384 bytes and never more than
    # requested, biased toward 1-byte, prefix-sized and boundary-crossing
    # splits. One-byte reads are kept for small inputs.
    def chunks(rng, size)
      style = weighted(rng, { whole: 2, ones: size <= 4096 ? 3 : 0, prefix: 2, small: 3, mixed: 3 })
      case style
      when :whole then []
      when :ones then [1]
      when :prefix then pick(rng, [[5], [4, 1], [3, 2], [2, 3], [1, 4], [6], [5, 1], [2, 2, 1]])
      when :small then Array.new(rng.rand(1..32)) { rng.rand(1..7) }
      else Array.new(rng.rand(1..16)) { pick(rng, [1, rng.rand(1..8), rng.rand(1..300), rng.rand(1..MAX_READ)]) }
      end
    end

    def envelope(flags, payload, length: payload.bytesize) = [flags, length].pack("CN") + payload.b

    # A gzip member with a fixed header: GzipWriter stamps the current time
    # when mtime is 0, and the OS byte depends on the build, so both are fixed
    # to keep a seed's cases identical across runs. The deflate stream still
    # depends on the linked zlib, so another platform may generate other bytes.
    def gzip(bytes)
      io = StringIO.new(+"".b)
      writer = Zlib::GzipWriter.new(io)
      writer.mtime = 1
      writer.write(bytes)
      writer.finish
      io.string.tap { |member| member.setbyte(9, 3) }
    end

    # A member damaged in one of the ways gzip readers must reject.
    def corrupt_gzip(rng, member)
      case pick(rng, %i[truncate crc isize junk trailing header])
      when :truncate then member.byteslice(0, rng.rand(member.bytesize))
      when :crc then flip(member, member.bytesize - 8)
      when :isize then flip(member, member.bytesize - 4)
      when :junk then rng.bytes(rng.rand(1..24))
      when :trailing then member + rng.bytes(rng.rand(1..4))
      else member.byteslice(0, rng.rand(3..12))
      end
    end

    def flip(bytes, offset, mask = 0xff)
      copy = bytes.b.dup
      copy.setbyte(offset, copy.getbyte(offset) ^ mask)
      copy
    end

    # One random structural mutation: flip, truncate, insert, duplicate or splice.
    def mutate(rng, bytes)
      return rng.bytes(rng.rand(1..6)) if bytes.empty?

      at = rng.rand(bytes.bytesize)
      case pick(rng, %i[flip truncate insert duplicate splice])
      when :flip then flip(bytes, at, 1 << rng.rand(8))
      when :truncate then bytes.byteslice(0, at)
      when :insert then bytes.byteslice(0, at) + rng.bytes(rng.rand(1..4)) + bytes.byteslice(at..)
      when :duplicate then bytes.byteslice(0, at) + bytes.byteslice(at, rng.rand(1..8)) + bytes.byteslice(at..)
      else bytes.byteslice(0, at) + bytes.byteslice(rng.rand(bytes.bytesize)..)
      end
    end
  end
end

require_relative "fuzz/package"
require_relative "fuzz/scripted_input"
require_relative "fuzz/messages"
require_relative "fuzz/envelope_model"
require_relative "fuzz/terminal_model"
require_relative "fuzz/exchanges"
require_relative "fuzz/connect_head"
require_relative "fuzz/get_query_model"
require_relative "fuzz/header_model"
require_relative "fuzz/json_model"

RSpec.configure do |config|
  config.after(:suite) do
    Fuzz::Summary.report
    Fuzz::Summary.check_replay!
  end
end
