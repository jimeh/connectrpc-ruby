# frozen_string_literal: true

# Runs the Rust property tests (the `fuzz_*` tests in ext/connectrpc_hyper/src;
# see docs/development.md#hyper-property-tests) with the CONNECTRPC_FUZZ_*
# variables as set. A relative CONNECTRPC_FUZZ_REPLAY is taken from the
# current directory, since the test binary runs in the crate's.
#
#   ruby scripts/fuzz.rb [TEST ARGS...]
#     cargo test --locked --lib on hyper:check's target directory, printing
#     each property's counts; arguments go to the test binary.
#   ruby scripts/fuzz.rb --binary PATH [TEST ARGS...]
#     The campaign launcher (scripts/fuzz_campaign.rb --lane hyper): runs that
#     prebuilt test binary serially and, once it exits 0, appends the
#     `finished` record to $CONNECTRPC_FUZZ_REPORT/campaign.jsonl. It exits
#     with the binary's status, or by the signal that ended it.
require "json"
require "time"
require_relative "bindgen"

root = File.expand_path("../../..", __dir__)
package = File.expand_path("..", __dir__)
environment = { "CARGO_TARGET_DIR" => File.join(root, "vendor/hyper/target/lint") }.merge(HyperBindgen.environment)
replay = ENV.fetch("CONNECTRPC_FUZZ_REPLAY", "")
environment["CONNECTRPC_FUZZ_REPLAY"] = File.expand_path(replay) unless replay.empty?

unless ARGV.first == "--binary"
  exec(environment, "cargo", "test", "--locked", "--lib", "fuzz_", "--", "--nocapture", *ARGV, chdir: package)
end

ARGV.shift
binary = ARGV.shift || abort("Usage: fuzz.rb --binary PATH [TEST ARGS...]")
pid = Process.spawn(environment, binary, "fuzz_", "--test-threads=1", "--nocapture", *ARGV,
                    chdir: File.join(package, "ext/connectrpc_hyper"))
_, status = Process.wait2(pid)
report = ENV.fetch("CONNECTRPC_FUZZ_REPORT", "")
if status.success? && !report.empty?
  File.open(File.join(report, "campaign.jsonl"), "a") do |file|
    file.puts(JSON.generate({ type: "finished", at: Time.now.utc.iso8601(3) }))
  end
end
if status.signaled?
  begin
    Signal.trap(status.termsig, "SYSTEM_DEFAULT")
  rescue ArgumentError
    nil # KILL and STOP keep their default action
  end
  Process.kill(status.termsig, Process.pid)
end
exit(status.exitstatus || 1)
