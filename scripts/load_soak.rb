# frozen_string_literal: true

require "optparse"
require_relative "../bench/lib/runner"
require_relative "../bench/lib/load_soak/runner"
require_relative "../bench/lib/output"

out = nil
settings = { seed: 342, duration: 20, roll_every: 6, engine: Bench::Engine::DEFAULT }
OptionParser.new do |parser|
  parser.on("--duration SECONDS", Integer) { |n| settings[:duration] = n }
  parser.on("--roll-every SECONDS", Integer) { |n| settings[:roll_every] = n }
  parser.on("--seed N", Integer) { |n| settings[:seed] = n }
  parser.on("--engine NAME", Bench::Engine::NAMES) { |name| settings[:engine] = name }
  parser.on("--out DIR", "Results directory, new or empty") { |dir| out = dir }
end.parse!
abort "unexpected arguments" unless ARGV.empty?
abort "choose a positive roll interval shorter than the duration" unless
  settings[:roll_every].positive? && settings[:duration] > settings[:roll_every]
abort "seed must fit a uint32" unless settings[:seed].between?(0, (2**32) - 1)

packages = { async: Bench::Engine::ROLES, falcon: %w[server] }
# A refused Falcon lane needs no Falcon bundle.
packages.delete(:falcon) if Bench::LoadSoak::Report.unsupported(settings[:engine]).key?("falcon")
problems = Bench::Sides.new(ruby: RUBY_VERSION, engine: settings[:engine]).unready(packages)
abort "Cannot start:\n  #{problems.join("\n  ")}" unless problems.empty?

begin
  directory = Bench::Output.directory(out, "load-soak-#{Time.now.utc.strftime('%Y%m%d-%H%M%S')}-#{Process.pid}")
rescue ArgumentError => e
  abort e.message
end
Bench::Runner.trap_term
Bench::LoadSoak::Runner.new(settings, directory).run
