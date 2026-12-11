# frozen_string_literal: true

require "json"
require "pathname"
require "shellwords"
require "tmpdir"
require_relative "support/fuzz"

# The progress records Fuzz::Runner writes for the campaign supervisor
# (docs/plans/fuzzing.md D4), driven with a probe property whose run block the
# examples control. The name keeps the campaign's fuzz_*_spec.rb pattern from
# loading it.
RSpec.describe Fuzz::Runner do
  let(:property_name) { "probe.records" }
  let(:ok) { { "end" => "ok" } }

  around do |example|
    Dir.mktmpdir("connectrpc-fuzz-progress-") do |directory|
      @directory = directory
      example.run
    ensure
      @release&.close
    end
  end

  before do
    stub_const("Fuzz::CASE_DEADLINE", 0.3)
    allow(Fuzz).to receive_messages(progress_path: File.join(@directory, "progress.jsonl"),
                                    failures_root: File.join(@directory, "failures"), run_seed: 7, scale: 1.0,
                                    only: nil, case_index: nil, replay_path: nil, log_path: nil,
                                    registry: { "probe" => ["probe.records"] })
    allow(Fuzz::Summary).to receive_messages(counts: {}, outcomes: Hash.new { |hash, key| hash[key] = Hash.new(0) },
                                             skipped: [], ran: [])
    allow(Fuzz).to receive(:corpus).with("probe").and_return(corpus)
    @release = Queue.new
    @hung = []
    @events = []
    allow(Fuzz::Progress).to receive(:finish).and_wrap_original do |original, *arguments|
      @events << [:finish, arguments, failure_entries]
      original.call(*arguments)
    end
  end

  let(:corpus) { [] }
  let(:marker) { { "issue" => 1, "predicate" => "bad", "outcome" => { "end" => "bad" } } }

  # A probe whose run block returns ok for "ok" and {"end" => input} for any
  # other input, and, for an input in hang, records its thread and blocks
  # until the example ends.
  def probe(inputs:, hang: [], predicates: {}, file: "spec/probe_spec.rb")
    release = @release
    hung = @hung
    ok = self.ok
    generate = ->(rng) { Fuzz::Case.new(config: {}, input: inputs[rng.rand(inputs.size)].b, chunks: []) }
    run = lambda do |kase|
      if hang.include?(kase.input)
        hung << Thread.current
        release.pop
      end
      kase.input == "ok" ? { "end" => "ok" } : { "end" => kase.input }
    end
    Fuzz::Property.new(name: "probe.records", target: "probe", cases: 3, generate: generate, model: ->(_) { ok },
                       run: run, invariant: nil, predicates: predicates, coverage: nil, file: file)
  end

  def corpus_entry(input, line, outcome: ok, pending: nil)
    { "property" => property_name, "config" => {}, "input" => input.unpack1("H*"), "chunks" => [], "outcome" => outcome,
      "line" => "probe.jsonl:#{line}", "pending" => pending }.compact
  end

  def records = File.readlines(File.join(@directory, "progress.jsonl")).map { |line| JSON.parse(line) }

  # The notes of the failure file's entries, or nil before it exists.
  def failure_entries
    file = Dir.glob(File.join(@directory, "failures/probe/*.jsonl")).first
    file && File.readlines(file).map { |line| JSON.parse(line).fetch("note")[/\A[a-z ]+/].strip }
  end

  # Runs the property, recording each stop of a stuck case thread in events.
  def run(property)
    runner = described_class.new(property)
    allow(runner).to receive(:stop).and_wrap_original do |original, *arguments|
      @events << [:stop]
      original.call(*arguments)
    end
    yield runner if block_given?
    runner.run
  end

  # The hang finish record with the failure file's notes at that moment, and
  # the events after it.
  def hang_and_after
    index = @events.index { |(event, arguments)| event == :finish && arguments.last == "hang" }
    index ? [@events[index], @events.drop(index + 1)] : [nil, []]
  end

  def failing(property) = expect { run(property) }.to raise_error(RSpec::Expectations::ExpectationNotMetError)

  def outcomes = records.select { |record| record["event"] == "finish" }.map { |record| record["outcome"] }

  it "writes a start and a finish record per case, with the property, seed and case" do
    run(probe(inputs: ["ok"]))
    expect(records).to eq([0, 1, 2].flat_map do |index|
      [{ "event" => "start", "property" => property_name, "seed" => 7, "case" => index },
       { "event" => "finish", "property" => property_name, "seed" => 7, "case" => index, "outcome" => "pass" }]
    end)
  end

  it "replays an Async package property with async:fuzz, a gem-relative spec and an absolute replay file" do
    file = "gems/connectrpc-async/spec/probe_fuzz_spec.rb"
    # A failure directory relative to the repository root, as the default
    # vendor/async/fuzz/failures is, so the replay file must be made absolute
    # for the package task, which runs in the gem's directory.
    relative = Pathname(File.join(@directory, "failures")).relative_path_from(Fuzz::ROOT).to_s
    allow(Fuzz).to receive(:failures_root).and_return(relative)
    message = nil
    Dir.chdir(Fuzz::ROOT) do
      expect { run(probe(inputs: ["abcd"], file: file)) }
        .to raise_error(RSpec::Expectations::ExpectationNotMetError) { |error| message = error.message }
    end
    replay, replay_file = ["replay", "replay file"].map { |label| Shellwords.split(message[/^  #{label}: (.+)$/, 1]) }
    expect(replay).to eq(%w[CONNECTRPC_FUZZ_SEED=7 CONNECTRPC_FUZZ_ONLY=probe.records CONNECTRPC_FUZZ_CASE=0
                            mise run async:fuzz -- spec/probe_fuzz_spec.rb])
    expect(replay_file).to eq(["CONNECTRPC_FUZZ_REPLAY=#{@directory}/failures/probe/probe.records-7-0.jsonl",
                               "CONNECTRPC_FUZZ_ONLY=probe.records", "mise", "run", "async:fuzz", "--",
                               "spec/probe_fuzz_spec.rb"])
    expect(File).to exist("#{@directory}/failures/probe/probe.records-7-0.jsonl")
    expect(Fuzz::Package.failures(file)).to eq("vendor/async/fuzz/failures")
    expect(Fuzz::Package.failures("spec/fuzz_envelope_spec.rb")).to eq("vendor/fuzz/failures")
  end

  it "finishes a failing case before shrinking, and numbers each shrink attempt from 1 in its own pair" do
    failing(probe(inputs: ["abcd"]))
    case_records = records.reject { |record| record.key?("attempt") }
    expect(case_records.map { |record| record.values_at("event", "case", "outcome") })
      .to eq([["start", 0, nil], ["finish", 0, "fail"]])
    expect(records.index(case_records.last)).to eq(1)
    attempts = records.drop(2)
    expect(attempts.map { |record| record["attempt"] }.each_slice(2).to_a)
      .to eq((1..(attempts.size / 2)).map { |number| [number, number] })
    expect(attempts.map { |record| record["event"] }.uniq.size).to eq(2)
  end

  it "keeps a hung case open until its failure file exists, then finishes it as a hang before stopping it" do
    failing(probe(inputs: %w[stuck], hang: %w[stuck]))
    hang, after = hang_and_after
    expect(hang).not_to be_nil
    expect(hang.last).to eq(["original"])
    expect(after).to eq([[:stop]])
    expect(@hung.map(&:alive?)).to eq([false])
    expect(records.last).to include("event" => "finish", "outcome" => "hang")
    expect(records.count { |record| record["event"] == "start" }).to eq(records.count { |r| r["event"] == "finish" })
  end

  it "writes the failure file with the hung shrink attempt before that attempt's hang finish, then stops it" do
    failing(probe(inputs: ["abcd"], hang: %w[ab cd]))
    hang, after = hang_and_after
    expect(hang).not_to be_nil
    expect(hang[1][2]).to eq(1)
    expect(hang.last).to eq(["minimized", "original", "shrink attempt"])
    expect(after).to eq([[:stop]])
    expect(@hung.map(&:alive?)).to eq([false])
    expect(records.last).to include("event" => "finish", "attempt" => 1, "outcome" => "hang")
  end

  it "finishes a hung shrink attempt as an error, stops its thread and raises when the failure file fails" do
    expect do
      run(probe(inputs: ["abcd"], hang: %w[ab cd])) do |runner|
        allow(runner).to receive(:write_failure).and_raise(Errno::ENOSPC)
      end
    end.to raise_error(Errno::ENOSPC)
    expect(outcomes).not_to include("hang")
    expect(records.last).to include("event" => "finish", "attempt" => 1, "outcome" => "error")
    expect(@events.last).to eq([:stop])
    expect(@hung.map(&:alive?)).to eq([false])
  end

  it "finishes a hung case as an error, stops its thread and raises when the failure file fails" do
    expect do
      run(probe(inputs: %w[stuck], hang: %w[stuck])) do |runner|
        allow(runner).to receive(:write_failure).and_raise(Errno::ENOSPC)
      end
    end.to raise_error(Errno::ENOSPC)
    expect(outcomes).to eq(["error"])
    expect(@events.last).to eq([:stop])
    expect(@hung.map(&:alive?)).to eq([false])
  end

  # A full disk can fail the hang's finish record after its failure file.
  it "stops a hung case's or shrink attempt's thread and raises when its hang finish record fails" do
    allow(Fuzz::Progress).to receive(:finish).and_wrap_original do |original, *arguments|
      raise Errno::ENOSPC if arguments.last == "hang"

      original.call(*arguments)
    end
    [probe(inputs: %w[stuck], hang: %w[stuck]), probe(inputs: ["abcd"], hang: %w[ab cd])].each do |property|
      @hung.clear
      expect { run(property) }.to raise_error(Errno::ENOSPC)
      expect(@hung.size).to eq(1)
      expect(@hung.map(&:alive?)).to eq([false])
    end
  end

  context "with a corpus case that matches the model but not its pinned outcome" do
    let(:corpus) { [corpus_entry("ok", 1, outcome: { "end" => "pinned" })] }

    it "finishes it as a failure" do
      failing(probe(inputs: ["ok"]))
      expect(outcomes).to eq(["fail"])
    end
  end

  context "with a pending corpus case and generated variants that reproduce its outcome" do
    let(:corpus) { [corpus_entry("bad", 1, pending: marker)] }

    it "finishes each as pending" do
      run(probe(inputs: ["bad"], predicates: { "bad" => ->(kase) { kase.input == "bad" } }))
      expect(outcomes).to eq(%w[pending] * 4)
    end
  end

  context "with a pending corpus case that fails differently" do
    let(:corpus) { [corpus_entry("other", 1, pending: marker)] }

    it "finishes it as a failure" do
      failing(probe(inputs: ["ok"], predicates: { "bad" => ->(_) { false } }))
      expect(outcomes).to eq(["fail"])
    end
  end
end
