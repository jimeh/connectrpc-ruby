# frozen_string_literal: true

# A gate run over stub tools (gate_tool.rb) for spec/bench_gate_spec.rb:
# `ruby bench/stubs/gate.rb DIR BEHAVIOR_DIR`, with the CLI's signal handling.
require "rbconfig"
require_relative "../lib/gate/runner"
require_relative "../lib/runner"

directory, behavior = ARGV
plan = Bench::Gate::Plan.new({ "rubies" => [RUBY_VERSION], "items" => %w[server], "groups" => ["host-connect-16b-c?"] })
source = { "revision" => "stub", "dirty" => false, "diff_sha256" => nil }
command = lambda do |unit, out|
  [[RbConfig.ruby, File.expand_path("gate_tool.rb", __dir__), out, behavior, unit.id], {}]
end
Bench::Runner.trap_term
begin
  store = Bench::Gate::Store.start(directory, plan.settings, source: source)
  exit(Bench::Gate::Runner.new(store, plan.units, command: command, source: -> { source }, log: nil).run ? 0 : 1)
rescue Interrupt
  exit 130
end
