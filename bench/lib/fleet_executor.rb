# frozen_string_literal: true

require_relative "fleet_reconcile"
require_relative "supervisor"

module Bench
  # Runs one fleet run (docs/plans/benchmarks.md, D10) as RunExecutor runs
  # any other, then reconciles it with FleetReconcile, which also reads both
  # sides' samples.
  class FleetExecutor < RunExecutor
    def initialize(parameters:, **)
      @parameters = parameters
      super(**, reconcile: lambda { |schedule, work|
        FleetReconcile.for_run(parameters: @parameters, schedule: schedule, work: work, sides: @result["sides"])
      })
    end

    private

    def fail_reconcile(reconciled)
      return if reconciled["status"] == "passed"

      message = reconciled["failures"].first
      blamed = message.start_with?("server side") ? :server : :client
      raise SideFailure.new(@specs.fetch(blamed).name, "fleet", message)
    end
  end
end
