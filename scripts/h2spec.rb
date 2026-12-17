# frozen_string_literal: true

require "fileutils"
require "json"
require "rbconfig"
require "tmpdir"
require_relative "h2spec/report"

module H2Spec
  ROOT = File.expand_path("..", __dir__)
  PACKAGES = %w[async falcon].freeze

  module_function

  def main(packages)
    abort "Expected async, falcon or both" unless packages.any? && packages == (PACKAGES & packages)

    directory = prepare
    dry = dry_run(directory)
    data = JSON.parse(File.read(File.join(__dir__, "h2spec/baseline.json")))
    parallel(packages.product(%w[h2c tls])) { |package, mode| run(directory, package, mode, dry, data) }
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
  def supervise(command, output, errors, seconds)
    pid = Process.spawn(*command, pgroup: true, in: File::NULL, out: output, err: errors)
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
    inventory(File.read(log))
  end

  def observe(directory, package, mode, dry)
    command = [RbConfig.ruby, File.join(ROOT, "gems/connectrpc-#{package}/scripts/run.rb"),
               "exec", "ruby", File.join(__dir__, "h2spec/listener.rb"), package, mode, directory]
    status = File.join(directory, "exit")
    supervise(command, status, File.join(directory, "listener.log"), 180)
    results(File.read(File.join(directory, "h2spec.log")), dry, Integer(File.read(status)))
  end

  def print_result(target, actual, differences)
    puts "#{target}: #{actual.values.tally}, #{differences.size} differences"
    differences.each { |change| warn "#{target}: #{change}" }
  end

  def run(root, package, mode, dry, data) # rubocop:disable Metrics/MethodLength
    target = "#{package}-#{mode}"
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
