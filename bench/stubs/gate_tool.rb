# frozen_string_literal: true

# A stand-in for the gate's measuring tools in spec/bench_gate_spec.rb:
# `ruby bench/stubs/gate_tool.rb OUT BEHAVIOR_DIR UNIT`. It appends UNIT to
# BEHAVIOR_DIR/started and leaves OUT/results.jsonl like a real tool. With
# BEHAVIOR_DIR/fail-UNIT it exits 1. With BEHAVIOR_DIR/hold-UNIT it leaves a
# partial record, reports its pid in BEHAVIOR_DIR/holding and waits for
# SIGTERM. With BEHAVIOR_DIR/wait-UNIT it reports its pid before it writes
# anything, and goes on once BEHAVIOR_DIR/release exists.
require "fileutils"

out, behavior, unit = ARGV
FileUtils.mkdir_p(out)
File.write(File.join(behavior, "started"), "#{unit}\n", mode: "a")
results = File.join(out, "results.jsonl")
report_pid = lambda do
  holding = File.join(behavior, "holding")
  File.write("#{holding}.tmp", Process.pid.to_s)
  File.rename("#{holding}.tmp", holding)
end
if File.exist?(File.join(behavior, "hold-#{unit}"))
  File.write(File.join(out, "partial"), "")
  File.write(results, "{\n")
  trap("TERM") { exit 1 }
  report_pid.call
  sleep
end
if File.exist?(File.join(behavior, "wait-#{unit}"))
  report_pid.call
  sleep(0.01) until File.exist?(File.join(behavior, "release"))
end
File.write(results, "{}\n")
exit(File.exist?(File.join(behavior, "fail-#{unit}")) ? 1 : 0)
