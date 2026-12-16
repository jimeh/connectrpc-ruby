# frozen_string_literal: true

# Runs the Rust property tests (the `fuzz_*` tests in ext/connectrpc_hyper/src;
# see docs/development.md#hyper-property-tests) with the CONNECTRPC_FUZZ_*
# variables as set. A relative CONNECTRPC_FUZZ_REPLAY is taken from the
# current directory, since the test binary runs in the crate's.
#
#   ruby scripts/fuzz.rb [TEST ARGS...]
#     Builds the test binary with cargo test --locked --lib --no-run on
#     hyper:check's target directory, then runs it from the crate's directory
#     with the `fuzz_` filter and --nocapture, printing each property's
#     counts; arguments go to the test binary. A failed build exits with
#     cargo's status. The run reports to a temporary CONNECTRPC_FUZZ_REPORT
#     directory, and a test binary that exits 0 still fails when those
#     records show that no property ran or one did not run in full, checked
#     as the campaign lane checks them (scripts/fuzz_campaign_hyper.rb):
#     libtest arguments can skip the test that would report an unknown
#     CONNECTRPC_FUZZ_ONLY name or a replay that ran no row.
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

# Ctrl-C reaches cargo and the test binary directly, through the terminal's
# process group. TERM, HUP and QUIT sent to this process alone, as mise
# forwards TERM to its task, are passed on to whichever of them is running;
# cargo would not pass them on to the test binary. Either way this process
# waits for the child to end, so the report directory outlives it, and then
# exits by the same signal.
FORWARDED = %w[TERM HUP QUIT].freeze
Signal.trap("INT") { nil }
child = nil
received = nil
FORWARDED.each do |signal|
  Signal.trap(signal) do
    received ||= signal
    Process.kill(signal, child) if child
  rescue Errno::ESRCH
    nil
  end
end

# Waits for the child pid, passing on at once a forwarded signal that arrived
# before it was known.
supervise = lambda do |pid|
  child = pid
  Process.kill(received, pid) if received
  Process.wait2(pid).last
ensure
  child = nil
end

# Cargo's diagnostics and progress stay on stderr; its JSON messages on
# stdout name the test binary.
reader, writer = IO.pipe
pid = Process.spawn(environment, "cargo", "test", "--locked", "--lib", "--no-run",
                    "--message-format=json-render-diagnostics", chdir: package, out: writer)
writer.close
messages = Thread.new { reader.read }
status = supervise.call(pid)
output = messages.value
reader.close
exit_as(status) unless status.success?
binary = FuzzCampaign::Hyper::Build.executable(output) || abort("hyper:fuzz: cargo built no test binary")

status, problems = Dir.mktmpdir("connectrpc-hyper-fuzz-") do |report|
  pid = Process.spawn(environment.merge("CONNECTRPC_FUZZ_REPORT" => report), binary, "fuzz_", "--nocapture", *ARGV,
                      chdir: File.join(package, "ext/connectrpc_hyper"))
  status = supervise.call(pid)
  next [status, []] unless status.success?

  FuzzCampaign::Records.append(report, type: "finished")
  [status, FuzzCampaign::Hyper.focused_problems(report, ENV.to_h.merge(environment), filtered: !ARGV.empty?)]
end
exit_as(status) unless status.success?
problems.each { |problem| warn("hyper:fuzz: #{problem}") }
exit(problems.empty? ? 0 : 1)
