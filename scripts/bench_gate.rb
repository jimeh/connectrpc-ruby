# frozen_string_literal: true

# The HTTP/2 engine gate's measurements (docs/plans/http2-engine.md, D8;
# docs/development.md, "HTTP/2 engine gate"). Examples:
#
#   mise run bench:gate -- run --list
#   mise run bench:gate -- run vendor/bench/gate-baseline --cpus "client=0-1,server=2-3,driver=4-5"
#   mise run bench:gate -- run vendor/bench/gate --engines upstream,owned,owned,upstream --items server
#   mise run bench:gate -- run vendor/bench/gate-baseline --cpus "client=0-1,server=2-3,driver=4-5" --extend
#   mise run bench:gate -- report vendor/bench/gate-baseline
#
# Running a `run` command again continues it. `run` exits 0 when every unit is
# complete, 1 when one failed and 130 when it was interrupted.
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
  opts.banner = "Usage: mise run bench:gate -- run DIR [options]\n       mise run bench:gate -- report DIR"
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
  opts.on("--groups LIST", Array, "Only these bench groups of the items, by id or shell pattern") do |list|
    settings["groups"] = list
  end
  opts.on("--machine NAME", "Machine label recorded with the results") { |name| settings["machine"] = name }
  opts.on("--extend", "Also add #{Bench::Gate::Plan::ADDED_ROUNDS} rounds to the groups that the report says need " \
                      "them") { options[:extend] = true }
  opts.on("--repeat LIST", Array, "Measure only these complete units again, in every pass: RUBY/GROUP, RUBY/soak " \
                                  "or RUBY/hardening; needs --cause") { |list| options[:repeat] = list }
  opts.on("--cause TEXT", "Why --repeat is needed, recorded with the results it replaces") do |cause|
    options[:cause] = cause
  end
  opts.on("--list", "Print every unit with its estimated time and exit") { options[:list] = true }
end
command, directory, *rest = parser.parse!(ARGV)
abort parser.help unless %w[run report].include?(command) && rest.empty? && (directory || options[:list])
abort "--repeat and --cause go together" unless options.key?(:repeat) == options.key?(:cause)
abort "--cause needs a reason" if options[:cause]&.strip&.empty?

begin
  if command == "report"
    abort "report takes no options" unless settings.empty? && options.empty?
    path = File.join(directory, "gate.md")
    File.write(path, Bench::Gate::Report.new(directory).render)
    puts "Report: #{path}"
    exit
  end

  plan = Bench::Gate::Plan.new(settings)
  if options[:list]
    puts Bench::Gate::Estimate.list(plan)
    exit
  end

  problems = plan.problems(options[:repeat] ? plan.passes_of(options[:repeat]) : plan.units)
  abort "Cannot start:\n  #{problems.join("\n  ")}" unless problems.empty?

  store = Bench::Gate::Store.start(directory, plan.settings)
  store.extend_cells(Bench::Gate::Report.new(directory).extendable) if options[:extend]
  plan = store.plan
  units = options[:repeat] ? plan.passes_of(options[:repeat]) : plan.units
  store.repeat(units, options[:cause]) if options[:repeat]
  Bench::Runner.trap_term
  complete = Bench::Gate::Runner.new(store, units, command: plan.method(:command)).run
  warn "Report: #{Bench::Gate::COMMAND} report #{directory}"
  exit(complete ? 0 : 1)
rescue ArgumentError => e
  abort e.message
rescue Interrupt
  warn "Interrupted. Continue with: #{plan.run_command(directory)}"
  exit 130
end
