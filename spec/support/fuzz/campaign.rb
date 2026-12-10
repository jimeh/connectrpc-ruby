# frozen_string_literal: true

# Loaded through spec/support/fuzz/campaign.rspec, which replaces .rspec, so
# spec_helper and SimpleCov never load: the campaign is not coverage
# evidence. scripts/fuzz_campaign.rb runs it and sets CONNECTRPC_FUZZ_REPORT;
# this helper appends the worker's records to campaign.jsonl there: the
# environment, one record per property and a final record once the suite
# ends. Both the first and the final record check that the coverage helper
# stayed unloaded, and the run fails if it did not. The environment record,
# written before any case runs, names the declared properties, their spec
# files and the run's filters, so the supervisor can tell a run that skipped
# properties and print replay commands after a kill.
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

    # Called once every spec file has loaded, so every property is declared.
    def environment
      record("environment", ruby: RUBY_DESCRIPTION, zlib: Zlib.zlib_version, seed: Fuzz.run_seed,
                            cases: Fuzz.scale, only: Fuzz.only, case: Fuzz.case_index, replay: Fuzz.replay_path,
                            properties: declared, files: files, pid: Process.pid)
    end

    def declared = Fuzz.registry.values.flatten

    # Each property's spec file, from the loaded examples' metadata.
    def files
      RSpec.world.all_examples.filter_map do |example|
        example.metadata.values_at(:fuzz_property, :fuzz_file) if example.metadata[:fuzz_property]
      end.to_h
    end

    # A misspelled CONNECTRPC_FUZZ_ONLY would otherwise skip every property
    # and pass.
    def check_only!
      unknown = Array(Fuzz.only) - declared
      return if unknown.empty?

      message = "CONNECTRPC_FUZZ_ONLY names no declared property: #{unknown.join(', ')}"
      record("problem", message: message)
      raise message
    end

    # A property whose example ended by an exception RSpec does not rescue,
    # such as the SystemExit from Runner#stop, is aborted.
    def property(example, elapsed, aborted: false)
      name = example.metadata.fetch(:fuzz_property)
      counts = Summary.counts.fetch(name, {})
      status = if aborted then "aborted"
               elsif example.exception then "failed"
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
    Fuzz::Campaign.check_only!
  end

  config.around(:each, :fuzz_property) do |example|
    started = Fuzz.now
    aborted = false
    example.run
  rescue Exception # rubocop:disable Lint/RescueException -- recorded, then re-raised
    aborted = true
    raise
  ensure
    Fuzz::Campaign.property(example, Fuzz.now - started, aborted: aborted)
  end

  config.after(:suite) do
    Fuzz::Campaign.check_coverage!("end")
    Fuzz::Campaign.record("finished")
  end
end
