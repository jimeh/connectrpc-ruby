# frozen_string_literal: true

# Runs the Rust property tests (the `fuzz_*` tests in ext/connectrpc_hyper/src;
# see docs/development.md#hyper-property-tests) with the CONNECTRPC_FUZZ_*
# variables as set. A relative CONNECTRPC_FUZZ_REPLAY is taken from the
# current directory, since the test binary runs in the crate's.
#
#   ruby scripts/fuzz.rb [TEST ARGS...]
#     cargo test --locked --lib on hyper:check's target directory, printing
#     each property's counts; arguments go to the test binary. The run
#     reports to a temporary CONNECTRPC_FUZZ_REPORT directory, and a test
#     binary that exits 0 still fails when those records show that no
#     property ran or one did not run in full, checked as the campaign lane
#     checks them (scripts/fuzz_campaign_hyper.rb): libtest arguments can
#     skip the test that would report an unknown CONNECTRPC_FUZZ_ONLY name or
#     a replay that ran no row.
#   ruby scripts/fuzz.rb --binary PATH [TEST ARGS...]
#     The campaign launcher (scripts/fuzz_campaign.rb --lane hyper): runs that
#     prebuilt test binary serially and, once it exits 0, appends the
#     `finished` record to $CONNECTRPC_FUZZ_REPORT/campaign.jsonl. It exits
#     with the binary's status, or by the signal that ended it.
require "tmpdir"
require_relative "bindgen"
require_relative "../../../scripts/fuzz_campaign"

# Exits as the test process did: by the signal that ended it, or with its
# status.
def exit_as(status)
  if status.signaled?
    begin
      Signal.trap(status.termsig, "SYSTEM_DEFAULT")
    rescue ArgumentError
      nil # KILL and STOP keep their default action
    end
    Process.kill(status.termsig, Process.pid)
  end
  exit(status.exitstatus || 1)
end

root = File.expand_path("../../..", __dir__)
package = File.expand_path("..", __dir__)
environment = { "CARGO_TARGET_DIR" => File.join(root, "vendor/hyper/target/lint") }.merge(HyperBindgen.environment)
replay = ENV.fetch("CONNECTRPC_FUZZ_REPLAY", "")
environment["CONNECTRPC_FUZZ_REPLAY"] = File.expand_path(replay) unless replay.empty?

if ARGV.first == "--binary"
  ARGV.shift
  binary = ARGV.shift || abort("Usage: fuzz.rb --binary PATH [TEST ARGS...]")
  pid = Process.spawn(environment, binary, "fuzz_", "--test-threads=1", "--nocapture", *ARGV,
                      chdir: File.join(package, "ext/connectrpc_hyper"))
  _, status = Process.wait2(pid)
  report = ENV.fetch("CONNECTRPC_FUZZ_REPORT", "")
  FuzzCampaign::Records.append(report, type: "finished") if status.success? && !report.empty?
  exit_as(status)
end

# Ctrl-C reaches cargo directly, through the terminal's process group. TERM,
# HUP and QUIT sent to this process alone, as mise forwards TERM to its task,
# are passed on to cargo. Either way this process waits for cargo to end, so
# the report directory outlives it, and then exits by the same signal.
FORWARDED = %w[TERM HUP QUIT].freeze
Signal.trap("INT") { nil }
status, problems = Dir.mktmpdir("connectrpc-hyper-fuzz-") do |report|
  pid = Process.spawn(environment.merge("CONNECTRPC_FUZZ_REPORT" => report),
                      "cargo", "test", "--locked", "--lib", "fuzz_", "--", "--nocapture", *ARGV, chdir: package)
  FORWARDED.each do |signal|
    Signal.trap(signal) do
      Process.kill(signal, pid)
    rescue Errno::ESRCH
      nil
    end
  end
  _, status = Process.wait2(pid)
  next [status, []] unless status.success?

  FuzzCampaign::Records.append(report, type: "finished")
  [status, FuzzCampaign::Hyper.focused_problems(report, ENV.to_h.merge(environment), filtered: !ARGV.empty?)]
end
exit_as(status) unless status.success?
problems.each { |problem| warn("hyper:fuzz: #{problem}") }
exit(problems.empty? ? 0 : 1)
