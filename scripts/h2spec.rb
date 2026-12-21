# frozen_string_literal: true

require "fileutils"
require "json"
require "rbconfig"
require "tmpdir"
require_relative "h2spec/report"
require_relative "h2_engine"

module H2Spec
  ROOT = File.expand_path("..", __dir__)
  PACKAGES = %w[async falcon http2].freeze
  # Files in h2spec/. The HTTP/2 engine is served without any other ConnectRPC code.
  LISTENERS = Hash.new("listener.rb").merge!("http2" => "http2_listener.rb").freeze

  module_function

  def main(packages)
    @engines = engine_checks(packages)
    directory = prepare
    dry = dry_run(directory)
    data = JSON.parse(File.read(File.join(__dir__, "h2spec/baseline.json")))
    passed = parallel(packages.product(%w[h2c tls])) { |package, mode| run(directory, package, mode, dry, data) }
    @engines.each_value(&:confirm!)
    passed
  end

  # Checks the packages, then the engine selection of each but the engine
  # package's, which serves h2spec without connectrpc-async.
  def engine_checks(packages)
    unless packages.any? && packages == (PACKAGES & packages)
      abort "Expected one or more of #{PACKAGES.join(', ')}, in that order"
    end

    (packages - %w[http2]).to_h do |package|
      [package, H2Engine.check!("h2spec #{package}", roles: %w[server], host: package)]
    end
  end

  # Each selection other than the default has complete baselines of its own,
  # such as async-h2c-owned.
  def target_name(package, mode)
    engine = H2Engine.selection.fetch("server") unless package == "http2"
    [package, mode, (engine if engine && engine != H2Engine::DEFAULT)].compact.join("-")
  end

  def parallel(targets)
    workers = []
    targets.each do |target| # rubocop:disable Style/MapIntoArray -- retain started workers on interruption
      workers << Thread.new { yield(*target) }
    end
    workers.map(&:value).all?
  ensure
    workers.each(&:kill).each(&:join)
  end

  def prepare
    parent = File.join(ROOT, "vendor/h2spec", RUBY_VERSION)
    FileUtils.mkdir_p(parent)
    directory = Dir.mktmpdir("run-", parent)
    puts "Ruby #{RUBY_VERSION} h2spec reports: #{directory}"
    directory
  end

  # The listener and h2spec share a fresh process group. A stuck reactor,
  # child or close cannot outlive the target deadline.
  def supervise(command, output, errors, seconds, env: {})
    pid = Process.spawn(env, *command, pgroup: true, in: File::NULL, out: output, err: errors)
    waiter = Process.detach(pid)
    raise "deadline after #{seconds}s" unless waiter.join(seconds)
    raise "#{command.first}: #{waiter.value}" unless waiter.value.success?
  ensure
    terminate(pid, waiter) if pid
  end

  def terminate(pid, waiter)
    Process.kill("KILL", -pid)
    waiter&.join(5)
  rescue Errno::ESRCH
    nil
  end

  def dry_run(directory)
    log = File.join(directory, "dryrun.log")
    supervise(%w[h2spec --strict --dryrun], log, File.join(directory, "dryrun.err"), 10)
    inventory(File.read(log, encoding: "UTF-8"))
  end

  def observe(directory, package, mode, dry)
    command = [RbConfig.ruby, File.join(ROOT, "gems/connectrpc-#{package}/scripts/run.rb"),
               "exec", "ruby", File.join(__dir__, "h2spec", LISTENERS[package]), package, mode, directory]
    supervise(command, File.join(directory, "exit"), File.join(directory, "listener.log"), 180,
              env: @engines&.[](package)&.env(mode) || {})
    read_results(directory, dry)
  end

  def read_results(directory, dry)
    code = Integer(File.read(File.join(directory, "exit")))
    cases = results(File.read(File.join(directory, "h2spec.log"), encoding: "UTF-8"), dry, code)
    # v2.6.0 writes one XML buffer after the summary. A short write
    # and a completed run with failures both exit 1.
    xml = File.join(directory, "junit.xml")
    raise "missing or incomplete JUnit report" unless File.file?(xml) && File.binread(xml).end_with?("</testsuites>")

    cases
  end

  def print_result(target, actual, differences)
    puts "#{target}: #{actual.values.tally}, #{differences.size} differences"
    differences.each { |change| warn "#{target}: #{change}" }
  end

  def run(root, package, mode, dry, data) # rubocop:disable Metrics/MethodLength, Metrics/AbcSize
    target = target_name(package, mode)
    directory = File.join(root, target)
    report = { target: target, ruby: RUBY_VERSION }
    Dir.mkdir(directory)
    actual = observe(directory, package, mode, dry)
    differences = drift(target_baseline(data, target), actual)
    report.merge!(cases: actual, drift: differences)
    print_result(target, actual, differences)
    differences.empty?
  rescue StandardError => e
    report[:error] = e.message
    warn "#{target}: #{e.message} (see #{directory})"
    false
  ensure
    File.write(File.join(directory, "observed.json"), JSON.pretty_generate(report))
  end
end

exit(H2Spec.main(ARGV)) if $PROGRAM_NAME == __FILE__
