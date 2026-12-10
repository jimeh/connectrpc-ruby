# frozen_string_literal: true

# Loaded through spec/support/fuzz/campaign.rspec, which replaces .rspec, so
# spec_helper and SimpleCov never load: the campaign is not coverage
# evidence. scripts/fuzz_campaign.rb runs it and sets CONNECTRPC_FUZZ_REPORT;
# this helper appends the worker's records to campaign.jsonl there: the
# environment, one record per property and a final record once the suite
# ends. Both the first and the final record check that the coverage helper
# stayed unloaded, and the run fails if it did not.
require "json"
require "time"
require_relative "../fuzz"

module Fuzz
  module Campaign
    module_function

    def report = ENV.fetch("CONNECTRPC_FUZZ_REPORT")

    def record(type, **fields)
      line = JSON.generate({ type: type, **fields, at: Time.now.utc.iso8601(3) })
      File.open(File.join(report, "campaign.jsonl"), "a") { |file| file.puts(line) }
    end

    # spec_helper starts SimpleCov; either one loaded means coverage ran.
    def coverage_loaded?
      defined?(::SimpleCov) ||
        $LOADED_FEATURES.any? { |feature| feature.end_with?("/spec_helper.rb") || feature.include?("/simplecov") }
    end

    def check_coverage!(stage)
      loaded = !!coverage_loaded? # rubocop:disable Style/DoubleNegation -- a JSON boolean, not defined?'s string
      record("coverage", stage: stage, loaded: loaded)
      raise "The fuzz campaign loaded spec_helper or SimpleCov (#{stage}); it must run without coverage" if loaded
    end

    def environment
      record("environment", ruby: RUBY_DESCRIPTION, zlib: Zlib.zlib_version, seed: Fuzz.run_seed,
                            cases: Fuzz.scale, only: Fuzz.only, pid: Process.pid)
    end

    def property(example, elapsed)
      name = example.metadata.fetch(:fuzz_property)
      counts = Summary.counts.fetch(name, {})
      status = if example.exception then "failed"
               elsif Summary.skipped.include?(name) then "skipped"
               else "passed"
               end
      totals = %i[corpus pending generated discarded targeted].to_h { |key| [key, counts[key] || 0] }
      record("property", property: name, file: example.metadata[:fuzz_file], status: status, elapsed: elapsed.round(3),
                         floor: example.metadata[:fuzz_floor], **totals, outcomes: Summary.outcomes[name].sort.to_h)
    end
  end
end

RSpec.configure do |config|
  config.before(:suite) do
    Fuzz::Campaign.environment
    Fuzz::Campaign.check_coverage!("start")
  end

  config.around(:each, :fuzz_property) do |example|
    started = Fuzz.now
    example.run
  ensure
    Fuzz::Campaign.property(example, Fuzz.now - started)
  end

  config.after(:suite) do
    Fuzz::Campaign.check_coverage!("end")
    Fuzz::Campaign.record("finished")
  end
end
