# frozen_string_literal: true

require_relative "check"
require_relative "control"
require_relative "environment"
require_relative "ledger"
require_relative "pattern"
require_relative "procfs"

module Bench
  # One fresh process's first call (docs/plans/benchmarks.md, D1 "first call
  # in a new process"). The clock starts after the libraries are required and
  # the payload is generated, immediately before the transport and client are
  # constructed, and stops when the first call returns, before its check. So
  # it covers construction, the first dial and handshake, and the call; it
  # leaves out interpreter boot and requires, which the record reports apart.
  # A failure before or during the call fails the run, and so does a client
  # configured with encodings other than the scenario's (Check.encodings,
  # which the measured side applies too).
  module FirstCall
    module_function

    def run(adapter, control: Control.attach)
      command = control.enum_for(:each_command).first
      raise "control input ended before prepare" unless command&.fetch("cmd") == "prepare"

      control.emit(measure(adapter, command.fetch("config")))
    end

    def measure(adapter, config)
      id = Integer(config.fetch("call_id"))
      event = { "event" => "first_call", "call_id" => id }
      stage = "load"
      required = Bench.now
      extra = adapter.load(config) || {}
      event["require_ns"] = Bench.now - required
      event["environment"] = Environment.ruby_process(extra)
      pattern = Pattern.new(Integer(config.fetch("payload")))
      buffer = pattern.fill(pattern.buffer, id)
      stage = "build"
      started = Bench.now
      adapter.build(config)
      stage = "call"
      outcome, failure, port, payload = call(adapter, id, buffer)
      finished = Bench.now
      if outcome == :completed && (failure = Check.payload(pattern, id, 0, payload, buffer))
        outcome = :failed
      end
      event.merge!("elapsed_ns" => finished - started, "outcome" => outcome.to_s,
                   "rss_kb" => Procfs.status_kb("VmRSS"))
      event["encodings"] = adapter.encodings
      File.binwrite(config.fetch("records_path"),
                    Ledger.pack_call(+"".b, id, started, started, finished, port, outcome))
      event["failure"] = { "check" => "first call", "message" => "#{outcome}: #{failure}" } if failure
      if (mismatch = Check.encodings(event["encodings"]))
        event["failure"] ||= { "check" => "encoding", "message" => mismatch }
      end
      adapter.close
      event
    rescue StandardError => e
      event.merge("failure" => { "check" => "first call", "message" => "#{e.class} during #{stage}: #{e.message}" })
    end

    # Returns [outcome, failure or nil, local port, payload]; the caller
    # reads the clock before it checks the payload.
    def call(adapter, id, buffer)
      result = adapter.call(id, buffer, timeout_s: 30, expiry_ns: nil)
      payload, port = result.is_a?(Array) ? result : [result, 0]
      [:completed, nil, port, payload]
    rescue StandardError => e
      outcome, message = adapter.respond_to?(:classify) ? adapter.classify(e) : Check.classify(e)
      [outcome, message, 0, nil]
    end
  end
end
