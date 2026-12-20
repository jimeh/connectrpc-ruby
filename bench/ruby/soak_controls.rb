# frozen_string_literal: true

# Run the existing wire holds with the very same probes as measurement,
# in disposable processes. Keep RSpec output off the control channel.
require_relative "../lib/control"
control = Bench::Control.attach
require "rspec/core"
require "simplecov"
# The package helpers start coverage. A control subset must never publish a package report.
SimpleCov.external_at_exit = true
require_relative "../../gems/connectrpc-async/spec/spec_helper" if ARGV.first == "async"
require_relative "../../gems/connectrpc-falcon/spec/spec_helper" if ARGV.first == "falcon"
require_relative "../lib/load_soak/probes"

probes = Bench::LoadSoak::Probes
probes.current = Hash.new(0)
probes.control = true
probes.install
files = if ARGV.first == "async"
          %w[spec/connect_reset_spec.rb:743:823:1145:1316:1814 spec/fallback_delivery_window_spec.rb:113:144:425
             spec/cancellation_spec.rb:315 spec/host_fallback_spec.rb:212 spec/host_close_interruption_spec.rb:84
             ../../bench/ruby/soak_expiry.rb]
        else
          %w[spec/fallback_delivery_window_spec.rb]
        end
status = RSpec::Core::Runner.run(["--order", "defined", *files], $stderr, $stderr)
control.emit("event" => "controls", "counts" => probes.current, "status" => status)
exit status
