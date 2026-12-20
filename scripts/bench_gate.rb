# frozen_string_literal: true

# The HTTP/2 engine gate's measurements (docs/plans/http2-engine.md, D8;
# docs/development.md, "HTTP/2 engine gate"). Examples:
#
#   mise run bench:gate -- run --list
#   mise run bench:gate -- run vendor/bench/gate-baseline --cpus "client=0-1,server=2-3,driver=4-5"
#   mise run bench:gate -- run vendor/bench/gate --engines upstream,owned,owned,upstream --items server
#   mise run bench:gate -- run vendor/bench/gate-baseline --cpus "client=0-1,server=2-3,driver=4-5" --settle
#   mise run bench:gate:report -- vendor/bench/gate-baseline
#
# Running a `run` command again continues it. `run` exits 0 when everything is
# measured, 1 when something failed and 130 when it was interrupted.
require "optparse"
require_relative "../bench/lib/gate/estimate"
require_relative "../bench/lib/gate/plan"
require_relative "../bench/lib/gate/report"
require_relative "../bench/lib/gate/runner"
require_relative "../bench/lib/gate/store"
require_relative "../bench/lib/runner"

settings = {}
options = {}
parser = OptionParser.new do |opts|
  opts.banner = "Usage: mise run bench:gate -- run DIR [options]\n       mise run bench:gate:report -- DIR"
  orders = Bench::Gate::Plan::ENGINE_ORDERS.map { |order| order.join(",") }
  opts.on("--engines LIST", Array, "The HTTP/2 engine of each pass: #{orders.join(' or ')}") do |list|
    settings["engines"] = list
  end
  opts.on("--ruby LIST", Array, "Rubies (default #{Bench::Matrix::RUBIES.join(',')})") do |list|
    settings["rubies"] = list.uniq
  end
  opts.on("--cpus LIST", Array, "taskset CPU lists per role: client=0-1,server=2-3,driver=4;5") do |list|
    settings["cpus"] = list.to_h do |pair|
      role, cpus = pair.split("=", 2)
      raise OptionParser::InvalidArgument, pair unless %w[client server driver].include?(role) && cpus

      [role, cpus.tr(";", ",")]
    end
  end
  opts.on("--rounds N", Integer, "Rounds of every bench group (default #{Bench::Gate::Plan::ROUNDS})") { |n| settings["rounds"] = n }
  opts.on("--items LIST", Array, "Only these: #{Bench::Gate::Plan::ITEMS.join(', ')}") do |list|
    unknown = list - Bench::Gate::Plan::ITEMS
    raise OptionParser::InvalidArgument, unknown.join(",") unless unknown.empty?

    settings["items"] = list
  end
  opts.on("--full", "Every server and client group, not only those that the gate compares") { settings["full"] = true }
  opts.on("--groups LIST", Array, "Only these bench groups of the items, by id or shell pattern") do |list|
    settings["groups"] = list
  end
  opts.on("--machine NAME", "Machine label recorded with the results") { |name| settings["machine"] = name }
  opts.on("--settle", "First apply the measurement rules: add #{Bench::Gate::Plan::ADDED_ROUNDS} rounds to the " \
                      "groups that need them, and repeat those that stay inconclusive") { options[:settle] = true }
  opts.on("--rerun-probes LIST", Array, "First set these probe runs aside, named as in gate.md, for a cause outside " \
                                        "the server; needs --cause") { |list| options[:rerun] = list }
  opts.on("--cause TEXT", "The cause for --rerun-probes, kept with the earlier results") do |cause|
    options[:cause] = cause
  end
  opts.on("--list", "Print every unit with its estimated time and exit") { options[:list] = true }
end
command, directory, *rest = parser.parse!(ARGV)
abort parser.help unless %w[run report].include?(command) && rest.empty? && (directory || options[:list])
abort "--rerun-probes and --cause go together" unless options.key?(:rerun) == options.key?(:cause)
abort "--cause needs a reason" if options[:cause]&.strip&.empty?

begin
  if command == "report"
    abort "report takes no options" unless settings.empty? && options.empty?
    path = File.join(directory, "gate.md")
    File.write(path, Bench::Gate::Report.new(Bench::Gate::Store.load(directory)).render)
    puts "Report: #{path}"
    exit
  end

  plan = Bench::Gate::Plan.new(settings)
  if options[:list]
    puts Bench::Gate::Estimate.list(plan)
    exit
  end

  problems = plan.problems
  abort "Cannot start:\n  #{problems.join("\n  ")}" unless problems.empty?

  Bench::Runner.trap_term
  complete = Bench::Gate::Store.open(directory, plan.settings) do |store|
    if options[:settle]
      report = Bench::Gate::Report.new(store)
      store.settle(extend: report.extendable, repeat: report.repeatable)
    end
    store.rerun_probes(options[:rerun], options[:cause]) if options[:rerun]
    Bench::Gate::Runner.new(store).run
  end
  warn "Report: mise run bench:gate:report -- #{directory}"
  exit(complete ? 0 : 1)
rescue ArgumentError => e
  abort e.message
rescue Interrupt
  warn "Interrupted. Continue with: #{plan.run_command(directory)}"
  exit 130
end
