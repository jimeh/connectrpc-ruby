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
