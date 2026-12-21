# frozen_string_literal: true

require_relative "../bench/lib/load_soak/report"

RSpec.describe Bench::LoadSoak::Report do
  let(:counts) do
    { "calls" => 5, "ok" => 3, "error.unavailable.IOError" => 1, "error.canceled.context" => 1,
      "small" => 3, "large" => 1, "fallback" => 1, "stream" => 0,
      "selected" => 2, "injected" => 1, "acquisitions" => 6, "reacquired" => 1 }
  end

  it "balances logical calls independently of selections and connection acquisitions" do
    expect { described_class.check_client(counts) }.not_to raise_error
    expect { described_class.check_client(counts.merge("calls" => 6)) }.to raise_error(/outcomes/)
    expect { described_class.check_client(counts.merge("small" => 2)) }.to raise_error(/mix/)
    expect { described_class.check_client(counts.merge("injected" => 3)) }.to raise_error(/injected/)
  end

  it "rejects corrupt payloads, invalid counts and no progress" do
    expect { described_class.check_client(counts.merge("corrupt" => 1)) }.to raise_error(/corrupt/)
    expect { described_class.check_client(counts.merge("ok" => -1)) }.to raise_error(/invalid/)
    expect { described_class.check_client(counts.transform_values { 0 }) }.to raise_error(/stalled/)
  end

  it "keeps the last counters, error rates and drain state when output is truncated" do
    lines = [{ type: "sample", lane: "async", role: "driver", generations: [counts], elapsed: 2 },
             { type: "failure", lane: "async", message: "hung draining generation 1" }]
    report = described_class.render(lines.map(&:to_json) << '{"type":')
    expect(report).to include("incomplete", "hung draining generation 1", "error.unavailable.IOError", "20.00%")
  end

  it "keeps an earlier sample when the next complete line has malformed counters" do
    lines = [{ type: "sample", lane: "async", role: "driver", generations: [counts], elapsed: 2 },
             { type: "sample", lane: "async", role: "driver", generations: [nil], elapsed: 3 }]
    expect(described_class.render(lines.map(&:to_json))).to include("incomplete", "error.unavailable.IOError")
  end

  it "reports drain durations only on the listeners that supplied the timestamps" do
    rows = {
      server: [{ drain_start: 1, drain_end: 250_000_001 }, { drain_start: 5, drain_end: 500_000_005 }],
      client: [{ calls: 1 }, { calls: 2 }], relay: [{ paired: 1 }, { paired: 2 }]
    }.map { |role, data| { type: "finish", lane: "transport", role: role, generations: data }.to_json }
    expect(described_class.render(rows).lines.grep(/^Drain/).map(&:strip)).to eq(
      ["Drain took 0.25 s.", "Drain took 0.5 s."]
    )
  end

  let(:lines) { File.readlines(File.expand_path("../bench/results/2026-12-17-load-soak/events.jsonl", __dir__)) }

  def finish(lane)
    lines.filter_map do |line|
      next unless line.include?('"type":"finish"')

      event = JSON.parse(line)
      [event["role"], event["generations"]] if event["lane"] == lane
    end.to_h
  end

  it "requires observed gauges even when all their values are zero" do
    results = finish("async")
    server = results.fetch("server")
    original = server.last
    expect { described_class.check_results("async", results, server.size) }.not_to raise_error
    %w[active pending closing retiring_active retiring_pending retiring_closing drains
       active_at_drain pending_at_drain closing_at_drain bodies closed].each do |key|
      server[-1] = original.except(key)
      expect { described_class.check_results("async", results, server.size) }.to raise_error(RuntimeError), key
    end
    expired = original.merge("expired" => 1, "active_at_expiry" => 0, "pending_at_expiry" => 0,
                             "closing_at_expiry" => 0)
    server[-1] = expired
    expect { described_class.check_results("async", results, server.size) }.not_to raise_error
    %w[active_at_expiry pending_at_expiry closing_at_expiry].each do |key|
      server[-1] = expired.except(key)
      expect { described_class.check_results("async", results, server.size) }.to raise_error(/expiry/), key
    end
  end

  it "allows a Go snapshot between publishing a forced drain and recording the expiry gauge" do
    counts = { "drain_start" => 1, "retiring_active" => 2, "forced" => 1 }
    expect { described_class.check_gauges("transport", counts) }.not_to raise_error
    counts["drain_end"] = 2
    expect { described_class.check_gauges("transport", counts) }.to raise_error(/active_at_expiry/)
    counts["active_at_expiry"] = 0
    expect { described_class.check_gauges("transport", counts) }.not_to raise_error
  end

  it "requires observations in each generation even if the other ones have traffic" do
    [%w[transport server retiring_active], %w[transport client output.1024],
     %w[falcon driver acquisitions], %w[falcon server active_at_drain]].each do |lane, role, key|
      results = finish(lane)
      results.fetch(role).first.delete(key)
      expect do
        described_class.check_results(lane, results, results.fetch(role).size)
      end.to raise_error(RuntimeError), key
    end
  end

  it "accepts the recorded run and reports the Async success plateau across the switch" do
    summary = described_class.render(lines)
    expect(summary).to include("**passed**")
    expect(summary.lines.grep(/no increase in successes/)).to contain_exactly(
      "The driver had no increase in successes from 37 s through 60 s (27935). Successes increased at 61 s.\n"
    )
  end

  # The owned server engine runs only the transport and async lanes; the
  # others are refused in place, and the run never reads as passed.
  it "reports the lanes the owned engine cannot run as not run, never as passed" do
    refused = Bench::LoadSoak::Report::OWNED_UNSUPPORTED.keys
    owned = lines.filter_map do |line|
      event = JSON.parse(line)
      event["settings"] = event["settings"].merge("engine" => "owned") if event["type"] == "environment"
      next event unless refused.include?(event["lane"])
      next if event["lane"] == "rack" && event["type"] == "passed"

      { "type" => "unsupported", "lane" => event["lane"], "at" => event["at"], "engine" => "owned",
        "message" => Bench::LoadSoak::Report::OWNED_UNSUPPORTED.fetch(event["lane"]) }
    end
    owned = owned.chunk_while do |a, b|
      a["type"] == "unsupported" && a.slice("type", "lane") == b.slice("type", "lane")
    end
                 .map(&:first)
    owned << owned.last.slice("lane", "at").merge("type" => "passed")
    summary = described_class.render(owned.map(&:to_json))
    expect(summary.lines[2].strip).to eq("**passed, except #{refused.join(', ')}, which were not run**")
    expect(summary).to include("falcon was not run on the owned engine: the owned engine does not serve Falcon.")
    expect(Bench::LoadSoak::Summary.new(owned.map(&:to_json))).not_to be_passed
    expect(described_class.unsupported("upstream")).to eq({})
  end

  # The owned server engine has no observer for peer resets or credit waits,
  # so its zeros would read as measured. Its client side keeps its counts.
  it "marks the server counters the owned engine cannot produce unavailable" do
    owned = lines.map do |line|
      event = JSON.parse(line)
      if event["type"] == "prepared" && event["lane"] == "async" && event["role"] == "server"
        event["environment"] = event["environment"].merge("h2_engine" => { "client" => "upstream",
                                                                           "server" => "owned" })
      end
      event.to_json
    end
    async = described_class.render(owned).split("\n## async").last.split("\n## ").first
    server, driver = async.split("### driver")
    rows = server.lines.grep(/^\| `(?:fallback_reset|after_eof|credit\.[^`]+)`/)
    expect(rows.size).to be >= 4
    expect(rows).to all(match(/\| unavailable on the owned engine \|/))
    expect(server.lines.grep(/^\| `eof`/)).to all(match(%r{\| \d+ / \d+ \|}))
    expect(driver).not_to include("unavailable")
  end

  it "omits unsupported Rack gauges even in legacy snapshots" do
    rack = described_class.render(lines).split("## rack").last
    expect(rack).to include("Drain took", "`requests`")
    expect(rack).not_to match(/`(?:retiring_)?(?:active|pending|closing)`/)
  end

  it "requires both controls, scheduled work, every side and final results before calling a run complete" do
    markers = lines.grep(/"type":"(?:complete|passed)"/)
    expect(described_class.render(markers)).to include("incomplete")
    expect(described_class.render(lines.grep_v(/"type":"sample"/))).to include("incomplete")
    %w[environment controls prepared warmup warm measure switch before_drain drain sample retiring finish complete
       passed]
      .each do |type|
        shortened = lines.dup
        shortened.delete_at(lines.rindex { |line| line.include?(%("type":"#{type}")) })
        expect(described_class.render(shortened)).to include("incomplete"), type
      end
  end

  it "replays live checks and detects changed timing even at the right record counts" do
    changes = {
      "environment" => ->(e) { e.fetch("settings").delete("seed") },
      "controls" => ->(e) { e["status"] = 1 },
      "prepared" => ->(e) { e["environment"] = {} },
      "measure" => ->(e) { e["end"] += 1_000_000_000 },
      "sample" => ->(e) { e["elapsed"] += 1 },
      "switch" => ->(e) { e["switched"] -= 1_000_000_000 },
      "drain" => ->(e) { e["final"] = true },
      "finish" => ->(e) { e["generations"].first["ok"] += 1 }
    }
    changes.each do |type, change|
      edited = lines.dup
      index = lines.index { |line| line.include?(%("type":"#{type}")) }
      edited[index] = JSON.parse(lines[index]).tap(&change).to_json
      expect(described_class.render(edited).lines[2].strip).to eq("**incomplete**"), type
    end
  end

  def samples(totals)
    totals.each_with_index.filter_map do |ok, second|
      next unless ok

      { type: "sample", lane: "falcon", role: "client", elapsed: second + 0.01,
        generations: [{ calls: second + 10, ok: ok }] }.to_json
    end
  end

  it "keeps the last valid sample if a later snapshot loses its counters" do
    rows = samples([1, 2])
    rows << { type: "finish", lane: "falcon", role: "client", elapsed: 3, generations: [{}] }.to_json
    expect(described_class.render(rows)).to include("incomplete", "Last sample at 1.01 s.", "`ok` 2")
  end

  it "rejects a balanced finish that erases deadlines from an earlier generation" do
    edited = lines.dup
    index = lines.index do |line|
      line.include?('"type":"finish"') && line.include?('"lane":"async"') && line.include?('"role":"driver"')
    end
    event = JSON.parse(lines.fetch(index))
    first = event["generations"].first
    first["ok"] += first.fetch("error.deadline_exceeded.context")
    first["error.deadline_exceeded.context"] = 0
    edited[index] = event.to_json
    report = described_class.render(edited)
    expect(report).to include("**failed or incomplete**", "`error.deadline_exceeded.context` | 384 / 28348")
  end

  it "allows current gauges and last stream IDs to fall while preserving each generation's counters" do
    initial = { "calls" => 5, "active" => 2, "pending" => 2, "closing" => 1,
                "last_refused_id" => 9, "last_cutoff" => 7 }
    later = initial.transform_values { 0 }.merge("calls" => 5)
    expect(described_class.retains?([initial], [later, { "calls" => 5 }])).to be(true)
    expect(described_class.retains?([initial], [later.merge("calls" => 4), { "calls" => 6 }])).to be(false)
  end

  it "rejects a stuck caller group independently of successes or another group's progress" do
    progress = {}
    6.times do |second|
      described_class.check_progress(progress, "driver", [{ "calls" => second + 1 }], second)
      described_class.check_progress(progress, "client", [{ "calls" => 64 }], second)
    end
    expect { described_class.check_progress(progress, "client", [{ "calls" => 64 }, {}], 6) }
      .to raise_error(/stalled caller group client/)
    expect { described_class.check_progress(progress, "client", [{ "calls" => 63 }], 6) }
      .to raise_error(/stalled caller group client/)
  end

  it "counts the first sample before any caller starts as zero successes" do
    rows = samples([0, 0, 0, 0, 0, 0, 0, 1])
    rows[0] = { type: "sample", lane: "falcon", role: "client", elapsed: 0, generations: [{}] }.to_json
    expect(described_class.render(rows)).to include(
      "client had no increase in successes from 0 s through 6 s (0). Successes increased at 7 s."
    )
  end

  it "reports a flat final interval even when calls keep starting and cleanup succeeds" do
    rows = samples([1, 2, 2, 2, 2, 2, 2, 2])
    rows << { type: "finish", lane: "falcon", role: "client", elapsed: 10, generations: [{ calls: 18, ok: 9 }] }.to_json
    summary = described_class.render(rows)
    expect(summary).to include("client had no increase in successes from 1 s through 7 s (2)")
    expect(summary).not_to include("Successes increased")
  end

  it "does not count five seconds, missing samples, warm-up or cleanup as a success plateau" do
    rows = samples([1, 1, 1, 1, 1, 1, 2, 2, nil, 2, 2, 2, 2, 2])
    rows.unshift({ type: "warm", lane: "falcon", role: "client", elapsed: -1,
                   generations: [{ calls: 10, ok: 1 }] }.to_json)
    rows << { type: "finish", lane: "falcon", role: "client", elapsed: 16, generations: [{ calls: 24, ok: 2 }] }.to_json
    expect(described_class.render(rows)).not_to include("no increase in successes")
  end

  it "never calls missing or malformed evidence a pass" do
    expect(described_class.render([])).to include("incomplete")
    expect(described_class.render(['{"type":"passed"}'])).to include("incomplete")
  end

  it "rejects unobserved controls even when RSpec exits successfully" do
    controls = (described_class::ASYNC + described_class::BOTH).to_h { |key| [key, 1] }
    reply = { "counts" => controls, "status" => 0 }
    expect { described_class.check_controls(:async, reply) }.not_to raise_error
    expect { described_class.check_controls(:falcon, reply.merge("status" => 1)) }.to raise_error(/control spec/)
    expect { described_class.check_controls(:async, reply.merge("counts" => controls.except("closing_at_expiry"))) }
      .to raise_error(/closing_at_expiry/)
    controls["held_reset"] = 0
    expect { described_class.check_controls(:async, reply) }.to raise_error(/held_reset/)
    controls.delete("after_eof")
    expect { described_class.check_controls(:falcon, reply) }.to raise_error(/after_eof/)
  end

  it "does not count unsent reroutes as attempts or allow retries without a decision" do
    first = { "calls" => 3, "heads" => 2, "unsent_reroutes" => 2, "refused" => 1, "retry_decisions" => 1 }
    second = { "calls" => 2, "heads" => 4, "retry_heads" => 1 }
    expect { described_class.check_attempts([first, second]) }.not_to raise_error
    misplaced = [first.except("retry_decisions"), second.merge("retry_decisions" => 1)]
    expect { described_class.check_attempts(misplaced) }.to raise_error(/decision without refusal/)
    expect { described_class.check_attempts([second]) }.to raise_error(/retry without refusal/)
    expect { described_class.check_attempts([first, second.merge("heads" => 5)]) }.to raise_error(/unaccounted/)
  end

  it "distinguishes a completed forced drain from a hung drain and missing traffic" do
    now = Bench.now
    finished = { "requests" => 5, "forced" => 1, "drain_start" => now - 3_000_000_000, "drain_end" => now }
    expect { described_class.check_server(finished) }.not_to raise_error
    expect { described_class.check_server(finished.merge("requests" => 0)) }.to raise_error(/traffic/)
    expect { described_class.check_server(finished.merge("pending" => 1)) }.to raise_error(/missing body close/)
    expect { described_class.check_server(finished.merge("closing" => 1)) }.to raise_error(/missing body close/)
    overdue = { "drain_start" => now - 8_000_000_000, "active" => 3 }
    expect { described_class.check_health([overdue]) }.to raise_error(Bench::SideFailure, /deadline exceeded/)
    summary = described_class.render([{ type: "retiring", lane: "async", role: "server",
                                        generations: [overdue] }.to_json])
    expect(summary).to include("Drain pending", "`active` 3", "incomplete")
  end

  it "distinguishes unsupported allocator readings from a missing heap observation" do
    sample = { "rss_kb" => nil, "heap_live_slots" => 10, "old_objects" => 2, "gc" => 1, "major_gc" => 0,
               "mallinfo2" => nil }
    expect { described_class.check_memory(sample) }.not_to raise_error
    expect { described_class.check_memory(sample.except("old_objects")) }.to raise_error(/missing heap/)
  end

  it "renders cumulative counters once and distinguishes zero hits from no opportunity" do
    rows = [1, 2].map do |attempts|
      { type: "sample", lane: "transport", role: "client", elapsed: attempts,
        generations: [{ heads: attempts, resets: attempts }] }.to_json
    end
    summary = described_class.render(rows)
    expect(summary).to include("`held_reset` | 0 / 2", "`writer_registered` | 0 / 0")
    expect(summary).not_to include("`held_reset` | 0 / 3")
  end
end
