# frozen_string_literal: true

require "open3"
require_relative "../scripts/h2spec"

RSpec.describe H2Spec do
  let(:dry) do
    <<~TEXT
      Generic tests for HTTP/2 server
        1. Starting HTTP/2
          1: Sends a client connection preface

      Hypertext Transfer Protocol Version 2 (HTTP/2)
        5. Streams and Multiplexing
          5.1. Stream States
            1: idle: Sends a DATA frame
    TEXT
  end
  let(:inventory) { described_class.inventory(dry) }
  let(:failure) do
    <<~TEXT
      using source address 127.0.0.1:53108
      × 1: idle: Sends a DATA frame
        -> The endpoint MUST respond with a connection error of type PROTOCOL_ERROR.
           Expected: GOAWAY Frame (Error Code: PROTOCOL_ERROR)
                     Connection closed
             Actual: Timeout
    TEXT
  end
  let(:passed) { "generic/1/1" }
  let(:failed) { "http2/5.1/1" }
  let(:report) do
    output = dry.sub("1: Sends", "  1: Sends a client connection preface\r    ✔ 1: Sends")
                .sub("1: idle: Sends a DATA frame\n", "  1: idle: Sends a DATA frame\r#{failure}")
    recap = dry.split("\n\n").last.sub("1: idle: Sends a DATA frame\n", failure)
    "#{output}\nFailures: \n\n#{recap}\nFinished in 2.0100 seconds\n2 tests, 1 passed, 0 skipped, 1 failed\n"
  end

  it "matches strict section/ordinal IDs and counts the first pass only, retaining assertion failures on exit 1" do
    expect(inventory.keys).to eq([passed, failed])
    expect(described_class.results(report, inventory, 1)).to eq(passed => "pass", failed => "fail")
  end

  it "accepts an all-pass run with exit 0 and no recap" do
    output = report.partition("Failures:").first.sub(failure, "✔ 1: idle: Sends a DATA frame\n")
    output << "Finished in 0.0100 seconds\n2 tests, 2 passed, 0 skipped, 0 failed\n"
    expect(described_class.results(output, inventory, 0)).to eq(passed => "pass", failed => "pass")
    expect { described_class.results(output, inventory, 1) }.to raise_error(/exit/)
  end

  it "counts h2spec's per-case Error form in both the body and recap" do
    error = "#{failure.lines.first(2).join}Error: EOF\n"
    expect(described_class.results(report.gsub(failure, error), inventory, 1))
      .to eq(passed => "pass", failed => "fail")
  end

  it "rejects a missing failure recap and a recap that marks a failed case as passed" do
    body, _, recap = report.partition("Failures: \n")
    missing = "#{body}Finished in 2.0100 seconds\n2 tests, 1 passed, 0 skipped, 1 failed\n"
    wrong = "#{body}Failures: \n#{recap.sub(failure, "✔ 1: idle: Sends a DATA frame\n")}"
    [missing, wrong].each do |invalid|
      expect { described_class.results(invalid, inventory, 1) }.to raise_error(/recap/)
    end
  end

  it "rejects a missing or truncated JUnit write despite a complete console summary" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "exit"), "1\n")
      File.write(File.join(dir, "h2spec.log"), report)
      [nil, "<testsuites><testsuite"].each do |xml|
        File.write(File.join(dir, "junit.xml"), xml) if xml
        expect { described_class.read_results(dir, inventory) }.to raise_error(/JUnit/)
      end
    end
  end

  it "reads the UTF-8 verdicts in the C locale" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "exit"), "1\n")
      File.write(File.join(dir, "h2spec.log"), report)
      File.write(File.join(dir, "junit.xml"), "<testsuites></testsuites>")
      script = "puts JSON.generate(H2Spec.read_results(ARGV.first, JSON.parse(STDIN.read)))"
      runner = File.expand_path("../scripts/h2spec", __dir__)
      output, error, status = Open3.capture3({ "LC_ALL" => "C" }, RbConfig.ruby, "-r", runner, "-e", script, dir,
                                             stdin_data: JSON.generate(inventory))
      expect(status.success?).to be(true), error
      expect(JSON.parse(output)).to eq(passed => "pass", failed => "fail")
    end
  end

  it "rejects skipped, truncated, duplicated, malformed and inconsistent reports" do
    [
      "", report.partition("Finished").first, report.sub("0 skipped", "1 skipped"),
      report.sub("✔ ", ""), report.sub("✔", "?"), report.sub("2 tests", "3 tests"),
      report.sub(failure, failure * 2), report.sub("Actual: Timeout", "Error: EOF"),
      report.sub(failure, "× 1: idle: Sends a DATA frame\n"),
      report.sub("1: idle:", "2: idle:").sub("× 1:", "× 2:"),
      report.sub("✔ 1: Sends", "✔ 1: Wrong"), report.sub(failure, "")
    ].each do |invalid|
      expect { described_class.results(invalid, inventory, 1) }.to raise_error(RuntimeError)
    end
  end

  it "rejects execution errors even if the output looks complete" do
    [nil, 0, 2, 137].each do |code|
      expect { described_class.results(report, inventory, code) }.to raise_error(/exit/)
    end
  end

  it "rejects bad inventories and a complete-looking report that omits an inventoried case" do
    ["", dry * 2, dry.sub("1: idle:", "?: idle:")].each do |invalid|
      expect { described_class.inventory(invalid) }.to raise_error(RuntimeError)
    end
    extra = inventory.merge("hpack/5.2/2" => "Absent")
    expect { described_class.results(report, extra, 1) }.to raise_error(%r{hpack/5.2/2})
  end

  it "reports additions, removals and both directions of outcome drift by ID" do
    before = { passed => "pass", failed => "fail", "generic/2/1" => "pass" }
    after = { passed => "fail", failed => "pass", "hpack/5.2/1" => "pass" }
    expect(described_class.drift(before, after)).to contain_exactly(
      "generic/1/1: pass -> fail", "http2/5.1/1: fail -> pass",
      "generic/2/1: removed (pass)", "hpack/5.2/1: added (pass)"
    )
    expect(described_class.drift(before, before)).to be_empty
  end

  it "combines common and target-specific IDs without overriding either" do
    data = { "common" => { "pass" => [passed], "fail" => [] }, "falcon-h2c" => { "fail" => [failed] } }
    expect(described_class.target_baseline(data, "falcon-h2c")).to eq(passed => "pass", failed => "fail")
    data["falcon-h2c"]["fail"] << passed
    expect { described_class.target_baseline(data, "falcon-h2c") }.to raise_error(/duplicate/)
  end

  it "takes a package's own entry instead of the common one" do
    data = { "common" => { "pass" => [passed], "fail" => [failed] },
             "http2" => { "pass" => [passed, failed], "fail" => [] } }
    %w[http2-h2c http2-tls].each do |target|
      expect(described_class.target_baseline(data, target)).to eq(passed => "pass", failed => "pass")
    end
  end

  # An engine's target never inherits the common outcomes it would otherwise
  # repeat or contradict.
  it "takes an engine target's complete entry instead of the common one" do
    data = { "common" => { "pass" => [passed], "fail" => [failed] }, "async-h2c" => { "pass" => [] },
             "async-h2c-owned" => { "pass" => [passed, failed], "fail" => [] } }
    expect(described_class.target_baseline(data, "async-h2c-owned")).to eq(passed => "pass", failed => "pass")
    expect(described_class.target_baseline(data, "async-h2c")).to eq(passed => "pass", failed => "fail")
    expect { described_class.target_baseline(data, "async-tls-owned") }.to raise_error(KeyError)
  end

  it "keeps the owned engine's Async baselines complete and equal to the engine's own" do
    data = JSON.parse(File.read(File.expand_path("../scripts/h2spec/baseline.json", __dir__)))
    engine = described_class.target_baseline(data, "http2-h2c")
    %w[async-h2c-owned async-tls-owned].each do |target|
      expect(described_class.target_baseline(data, target)).to eq(engine)
    end
    expect(engine.select { |_, outcome| outcome == "fail" }.keys).to eq(%w[http2/5.3.1/1 http2/5.3.1/2])
  end

  it "rejects duplicate or malformed IDs in the shared baseline" do
    expect { described_class.baseline("pass" => [passed], "fail" => [passed]) }.to raise_error(/duplicate/)
    expect { described_class.baseline("pass" => ["generic/1"], "fail" => []) }.to raise_error(/invalid/)
  end
end
