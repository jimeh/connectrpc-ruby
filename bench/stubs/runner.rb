# frozen_string_literal: true

# A stub supervisor for spec/bench_harness_spec.rb's signal specs:
# `ruby bench/stubs/runner.rb OUT MARKER`. It runs one stub group with a
# long window through the real Runner and the CLI's SIGTERM trap. Each side
# process carries BENCH_STUB_MARKER=MARKER in its environment, so the spec
# can find any that survive.
require "rbconfig"
require_relative "../lib/runner"

out = ARGV.fetch(0)
marker = ARGV.fetch(1)
env = { "RUBYOPT" => nil, "BUNDLE_GEMFILE" => nil, "BUNDLER_SETUP" => nil, "RUBYLIB" => nil,
        "BENCH_STUB_MARKER" => marker }
sides = Object.new
sides.define_singleton_method(:with_yjit) { self }
sides.define_singleton_method(:run) do |_group, _entry, work:, loop_config:|
  server = { "ledger_path" => File.join(work, Bench::Reconcile::LEDGER_FILE),
             "connections_path" => File.join(work, Bench::Reconcile::CONNECTIONS_FILE), "http" => 2 }
  client = { "payload" => 64, "loop" => "closed", "concurrency" => 1, "protocol" => "connect",
             "connections" => "pooled", "call_timeout_s" => 5, "records_path" => File.join(work, "client.calls"),
             **loop_config }
  [Bench::SideSpec.new(name: "stub server", role: :server, command: [RbConfig.ruby, "bench/stubs/server.rb"],
                       env: env, chdir: Bench::ROOT, config: server),
   Bench::SideSpec.new(name: "stub client", role: :client, command: [RbConfig.ruby, "bench/stubs/client.rb", "client"],
                       env: env, chdir: Bench::ROOT, config: client)]
end
group = Bench::Matrix.group(id: "stub-signal", kind: :warm, protocol: "connect", payload: "16b", concurrency: 1,
                            entries: [Bench::Matrix.ruby_entry("threaded", false)])
timing = Bench::Timing.new(warmup: 0.2, window: 120.0, drain: 3.0, lead: 0.5, prepare: 20.0, cleanup: 2.0)
runner = Bench::Runner.new(groups: [group], sides: sides, out: out, settings: { "label" => "signal" }, timing: timing,
                           rounds: 1, primary_rounds: 1, log: nil)
Bench::Runner.trap_term
begin
  runner.run
rescue Interrupt
  exit 1
end
