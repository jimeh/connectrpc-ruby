# frozen_string_literal: true

# A gate run over stub tools (gate_tool.rb) for spec/bench_gate_spec.rb:
# `ruby bench/stubs/gate.rb DIR BEHAVIOR_DIR`, with the CLI's signal handling.
require "rbconfig"
require_relative "../lib/gate/runner"
require_relative "../lib/runner"

directory, behavior = ARGV
plan = Bench::Gate::Plan.new({ "rubies" => [RUBY_VERSION], "items" => %w[server], "groups" => ["host-connect-16b-c?"] })
source = { "revision" => "stub", "dirty" => false, "files" => {} }
command = lambda do |unit, out|
  [[RbConfig.ruby, File.expand_path("gate_tool.rb", __dir__), out, behavior, unit.id], {}]
end
Bench::Runner.trap_term
begin
  complete = Bench::Gate::Store.open(directory, plan.settings, source: source) do |store|
    Bench::Gate::Runner.new(store, command: command, problem: ->(*) {}, source: -> { source }, log: nil).run
  end
  exit(complete ? 0 : 1)
rescue Interrupt
  exit 130
end
