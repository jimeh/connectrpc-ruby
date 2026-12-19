# frozen_string_literal: true

# The hardening probes (docs/plans/hardening-probes.md; docs/development.md,
# "Hardening probes"). Examples:
#
#   mise run async:hardening -- --list
#   mise run async:hardening -- --probe rapid-reset --host async
#   mise run async:hardening -- --ruby 3.4.12,4.0.9 --label baseline
#
# It starts this repository's own servers on 127.0.0.1 and takes no target.
# The exit status is 0 when every selected probe was measured, whatever the
# verdicts; --strict also fails on a failed condition.
require "optparse"
require "tmpdir"
require_relative "../bench/lib/certificates"
require_relative "../bench/lib/hardening/runner"
require_relative "../bench/lib/hardening/summary"
require_relative "../bench/lib/output"
require_relative "../bench/lib/runner"

matrix = Bench::Hardening::Matrix
options = { engine: Bench::Engine::DEFAULT, rubies: [RUBY_VERSION], cpus: {}, label: "adhoc", select: {} }
OptionParser.new do |opts|
  opts.banner = "Usage: mise run async:hardening -- [options]"
  opts.on("--engine NAME", Bench::Engine::NAMES, "HTTP/2 engine (default #{Bench::Engine::DEFAULT})") do |name|
    options[:engine] = name
  end
  opts.on("--ruby LIST", Array, "Rubies to run in turn (default: this Ruby)") { |list| options[:rubies] = list.uniq }
  { hosts: ["--host", matrix::HOSTS], configurations: ["--configuration", matrix::CONFIGURATIONS.keys],
    probes: ["--probe", matrix::PROBES.keys] }.each do |key, (flag, allowed)|
    opts.on("#{flag} LIST", Array, "Only these: #{allowed.join(', ')}") do |list|
      unknown = list - allowed
      raise OptionParser::InvalidArgument, unknown.join(",") unless unknown.empty?

      options[:select][key] = list
    end
  end
  opts.on("--cpus LIST", Array, "taskset CPU lists per role: server=1-2,driver=3;4") do |list|
    list.each do |pair|
      role, cpus = pair.split("=", 2)
      raise OptionParser::InvalidArgument, pair unless %w[server driver].include?(role) && cpus

      options[:cpus][role.to_sym] = cpus.tr(";", ",")
    end
  end
  opts.on("--machine NAME", "Machine label recorded with the results") { |name| options[:machine] = name }
  opts.on("--label LABEL", /\A[\w.-]+\z/, "Label recorded with the results") { |label| options[:label] = label }
  opts.on("--out DIR", "Results directory, new or empty (default vendor/bench/hardening-<timestamp>-<engine>)") do |dir|
    options[:out] = dir
  end
  opts.on("--list", "Print the selected probes and exit") { options[:list] = true }
  opts.on("--render DIR", "Render DIR/summary.md from its results.jsonl and exit") { |dir| options[:render] = dir }
  opts.on("--strict", "Exit 1 on a failed condition too") { options[:strict] = true }
end.parse!
abort "unexpected arguments: #{ARGV.join(' ')}" unless ARGV.empty?

render = lambda do |directory|
  summary = File.join(directory, "summary.md")
  File.write(summary, Bench::Hardening::Summary.render(File.join(directory, "results.jsonl")))
  warn "Summary: #{summary}"
end
if options[:render]
  render.call(options[:render])
  exit
end

runs = matrix.runs(**options[:select])
abort "No probe matches the selection" if runs.empty?
if options[:list]
  runs.each { |run| puts format("%-42<id>s %3<seconds>d s", id: run.id, seconds: run.windows_s) }
  puts "#{runs.size} probes, #{runs.sum(&:windows_s)} s of windows per Ruby"
  exit
end

stamp = Time.now.utc.strftime("%Y%m%dT%H%M%SZ")
begin
  out = Bench::Output.directory(options[:out], "hardening-#{stamp}-#{options[:engine]}")
rescue ArgumentError => e
  abort e.message
end
Dir.mktmpdir("connectrpc-hardening-") do |tmp|
  certificates = Bench::Certificates.write(tmp)
  begin
    launchers = options[:rubies].to_h do |ruby|
      [ruby, Bench::Hardening::Launcher.new(ruby: ruby, engine: options[:engine], certificates: certificates,
                                            cpus: options[:cpus])]
    end
    missing = launchers.values.flat_map { |launcher| launcher.missing(runs.map(&:host).uniq) }.uniq
  rescue ArgumentError => e
    abort e.message
  end
  abort "Cannot start:\n  #{missing.join("\n  ")}" unless missing.empty?

  settings = { "label" => options[:label], "machine" => options[:machine], "engine" => options[:engine],
               "rubies" => options[:rubies], "probes" => runs.map(&:id),
               "probes_selected" => runs.size * options[:rubies].size, "baseline_s" => matrix::BASELINE_S,
               "tail_s" => matrix::TAIL_S, "pinning" => launchers.values.first.pinning }
  runner = Bench::Hardening::Runner.new(runs: runs, launchers: launchers, out: out, settings: settings)
  warn "Writing #{out}"
  Bench::Runner.trap_term
  begin
    runner.run
  rescue Interrupt
    warn "Interrupted; rendering what ran"
  ensure
    render.call(out) if File.exist?(runner.results_path)
  end
  exit(runner.measured? && (!options[:strict] || runner.verdicts.all?("pass")) ? 0 : 1)
end
