# frozen_string_literal: true

# The benchmark supervisor (docs/plans/benchmarks.md; docs/development.md,
# "Benchmarks"). Examples:
#
#   mise run bench -- --list
#   mise run bench -- warm-connect-1k-c8 --rounds 1 --label smoke
#   mise run bench -- primary --cpus client=1-2,server=3-4 --machine desk
#   mise run bench -- phase1 --ruby 3.4.12,4.0.9 --label baseline
#   mise run bench -- phase2 --cpus driver=1-2,server=3-4 --ruby 3.4.12,4.0.9
#   mise run bench -- fleet-call-n100 --rounds 1 --variant hyper-warm-t32
#   mise run bench -- host-connect-1k-c8 --rounds 1 --plant driver=gzip_request
#   mise run bench -- --render vendor/bench/20261214T120000-smoke
#
# Every run writes vendor/bench/<timestamp>-<label>/results.jsonl (or --out's
# directory) and renders summary.md from it, also after a failed, hung or
# interrupted (SIGINT or SIGTERM) run. Per-call records, ledgers and raw stderr go to
# vendor/bench/.work/<timestamp>-<label>/, outside the results directory, and
# are removed as each run is reconciled. With several Rubies, every selected
# group runs on the first, then on the next, into the same directory. The
# exit status is non-zero unless every run passed.
require "optparse"
require "tmpdir"
require_relative "../bench/lib/certificates"
require_relative "../bench/lib/environment"
require_relative "../bench/lib/matrix"
require_relative "../bench/lib/output"
require_relative "../bench/lib/runner"
require_relative "../bench/lib/sides"
require_relative "../bench/lib/summary"

options = { rounds: nil, primary_rounds: nil, cpus: {}, yjit: false, rubies: [RUBY_VERSION], label: "adhoc",
            machine: nil, seed: 1, variants: nil, timing: {}, baseline: nil, plants: {},
            engine: Bench::Engine::DEFAULT, references: true }
parser = OptionParser.new do |opts|
  opts.banner = "Usage: mise run bench -- [options] SCENARIO..."
  opts.separator "SCENARIO is a group id or shell pattern, `primary`, `phase1`, `phase2`, `fleet` or `all`; " \
                 "see --list."
  opts.on("--list", "Print the phase 1, phase 2 and fleet matrices and exit") { options[:list] = true }
  opts.on("--variant LIST", Array,
          "Only these Ruby variants, hosts or entry ids (and the references they need)") do |list|
    options[:variants] = list
  end
  opts.on("--no-references", "Leave out the Go reference runs") { options[:references] = false }
  opts.on("--rounds N", Integer, "Rounds for every group (default 3, primary groups 5)") do |n|
    options[:rounds] = n
  end
  opts.on("--primary-rounds N", Integer, "Rounds for primary groups (default 5)") { |n| options[:primary_rounds] = n }
  opts.on("--cpus LIST", Array, "taskset CPU lists per role: client=1-2,server=3,driver=4") do |list|
    list.each do |pair|
      role, cpus = pair.split("=", 2)
      raise OptionParser::InvalidArgument, pair unless %w[client server driver].include?(role) && cpus

      options[:cpus][role.to_sym] = cpus.tr(";", ",")
    end
  end
  opts.on("--yjit", "Run every Ruby side with YJIT on") { options[:yjit] = true }
  opts.on("--ruby LIST", Array, "Rubies for the Ruby sides, run in turn: 3.4.12,4.0.9 (default: this Ruby)") do |list|
    options[:rubies] = list.uniq
  end
  opts.on("--engine NAME", Bench::Engine::NAMES,
          "HTTP/2 engine of the connectrpc-async sides: #{Bench::Engine::NAMES.join(', ')} " \
          "(default #{Bench::Engine::DEFAULT})") { |name| options[:engine] = name }
  opts.on("--label LABEL", /\A[\w.-]+\z/, "Results directory label") { |v| options[:label] = v }
  opts.on("--out DIR", "Results directory, new or empty (default vendor/bench/<timestamp>-<label>)") do |dir|
    options[:out] = dir
  end
  opts.on("--machine NAME", "Machine label recorded with the results") { |v| options[:machine] = v }
  opts.on("--seed N", Integer, "Order seed (default 1)") { |n| options[:seed] = n }
  opts.on("--warmup SECONDS", Float, "Warm-up per run (default 5, fleet groups 3)") do |v|
    options[:timing][:warmup] = v
  end
  opts.on("--window SECONDS", Float, "Measurement window per run (default 10, some fleet groups 20)") do |v|
    options[:timing][:window] = v
  end
  opts.on("--drain SECONDS", Float, "Drain budget after the window (default 35)") { |v| options[:timing][:drain] = v }
  opts.on("--baseline DIR", "List version drift against a committed baseline directory") do |dir|
    options[:baseline] = File.join(dir, "results.jsonl")
  end
  opts.on("--render DIR", "Render DIR/summary.md from its results.jsonl and exit") { |dir| options[:render] = dir }
  plants = Bench::Sides::PLANTS.map { |role, kinds| "#{role}=#{kinds.join('|')}" }.join(", ")
  opts.on("--plant ROLE=KIND", "Self-test fault in every run (#{plants}), rejected when a selected run has no " \
                               "side that takes it; never for a baseline") do |pair|
    role, kind = pair.split("=", 2)
    raise OptionParser::InvalidArgument, pair unless Bench::Sides::PLANTS.fetch(role.to_sym, []).include?(kind)

    options[:plants][role] = kind
  end
end
scenarios = parser.parse!(ARGV)

if options[:list]
  puts Bench::Matrix.list
  exit
end

if options[:render]
  File.write(File.join(options[:render], "summary.md"),
             Bench::Summary.render(File.join(options[:render], "results.jsonl"), baseline: options[:baseline]))
  puts "Rendered #{File.join(options[:render], 'summary.md')}"
  exit
end

abort parser.help if scenarios.empty?

begin
  groups = Bench::Matrix.filter(Bench::Matrix.select(scenarios), options[:variants])
rescue ArgumentError => e
  abort e.message
end
abort "No group keeps a Ruby variant after --variant" if groups.empty?
groups = groups.map { |group| group.with(yjit: true) } if options[:yjit]
groups = Bench::Matrix.without_references(groups) unless options[:references]

fleet_timing = options[:timing].slice(:warmup, :window)
refusals = Bench::Fleet.refusals(groups, Bench::Environment.limits, window: fleet_timing[:window])
abort "This machine or window cannot run a selected group:\n  #{refusals.join("\n  ")}" unless refusals.empty?

timing = Bench::Timing.default.with(**options[:timing])
rounds = options[:rounds] || 3
primary_rounds = options[:primary_rounds] || options[:rounds] || 5
stamp = Time.now.utc.strftime("%Y%m%dT%H%M%SZ")
begin
  out = Bench::Output.directory(options[:out], "#{stamp}-#{options[:label]}")
rescue ArgumentError => e
  abort e.message
end

Dir.mktmpdir("connectrpc-bench-") do |tmp|
  certificates = Bench::Certificates.write(tmp)
  begin
    sides = options[:rubies].to_h do |ruby|
      [ruby, Bench::Sides.new(ruby: ruby, cpus: options[:cpus], certificates: certificates, yjit: options[:yjit],
                              plants: options[:plants], engine: options[:engine])]
    end
    unplanted = sides.values.first.unplanted(groups)
    abort "Cannot plant a fault in every selected run:\n  #{unplanted.join("\n  ")}" unless unplanted.empty?

    missing = sides.values.flat_map { |ruby_sides| ruby_sides.missing(groups) }.uniq
  rescue ArgumentError => e
    abort e.message
  end
  abort "Cannot start:\n  #{missing.join("\n  ")}" unless missing.empty?

  settings = {
    "label" => options[:label], "machine" => options[:machine], "scenarios" => scenarios,
    "groups" => groups.map(&:id), "variants" => options[:variants], "rubies" => options[:rubies],
    "yjit" => options[:yjit], "engine" => options[:engine], "seed" => options[:seed], "rounds" => rounds,
    "primary_rounds" => primary_rounds,
    "warmup_s" => timing.warmup, "window_s" => timing.window, "drain_s" => timing.drain,
    "cleanup_s" => timing.cleanup, "pinning" => sides.values.first.pinning,
    "first_call_processes" => Bench::Runner::FIRST_CALL_PROCESSES
  }
  settings["references"] = false unless options[:references]
  settings["plants"] = options[:plants] unless options[:plants].empty?
  runner = Bench::Runner.new(groups: groups, sides: sides, out: out, settings: settings, timing: timing,
                             seed: options[:seed], rounds: rounds, primary_rounds: primary_rounds,
                             fleet_timing: fleet_timing)
  warn "Writing #{out}"
  Bench::Runner.trap_term
  begin
    runner.run
  rescue Interrupt
    warn "Interrupted; rendering what ran"
  ensure
    if File.exist?(runner.results_path)
      File.write(File.join(out, "summary.md"), Bench::Summary.render(runner.results_path, baseline: options[:baseline]))
      warn "Summary: #{File.join(out, 'summary.md')}"
    end
  end
  exit(runner.status == "passed" ? 0 : 1)
end
