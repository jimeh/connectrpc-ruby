# frozen_string_literal: true

module Bench
  module Gate
    # Compares one cell's passes, upstream engine against owned. A cell is one
    # Ruby, group and entry, so one protocol, payload, TLS mode and variant.
    module Verdict
      # docs/plans/http2-engine.md (D8, "Go/no-go gate for flipping the
      # default") fixes these limits. Changing one needs the approval that
      # the plan names, also when a run is inconclusive.
      CALLS_LEAST = 0.95
      CPU_MOST = 1.05
      MEMORY_MOST = 1.10
      DRIFT_MOST = 0.05

      Metric = Data.define(:id, :label, :digits, :least, :most) do
        def initialize(least: nil, most: nil, **) = super
        def meets?(ratio) = least ? ratio >= least : ratio <= most
        def limit = least ? "at least #{percent(least)}" : "at most #{percent(most)}"
        def percent(share) = "#{(share * 100).round}%"
      end
      CALLS = Metric.new(id: :calls, label: "calls/s", digits: 0, least: CALLS_LEAST)
      CPU = Metric.new(id: :cpu, label: "CPU s per 1,000 calls", digits: 4, most: CPU_MOST)
      RSS_GROWTH = Metric.new(id: :rss_growth, label: "RSS growth, kB", digits: 0, most: MEMORY_MOST)
      RSS_PEAK = Metric.new(id: :peak, label: "peak RSS, kB", digits: 0, most: MEMORY_MOST)
      RSS_POST_GC = Metric.new(id: :post_gc, label: "RSS after GC, kB", digits: 0, most: MEMORY_MOST)
      METRICS = { "server" => [CALLS, CPU], "client" => [CALLS, CPU], "memory" => [RSS_GROWTH],
                  "soak" => [RSS_PEAK, RSS_POST_GC] }.freeze

      NOT_MEASURED = "not measured"
      INCONCLUSIVE = "inconclusive"
      FAIL = "fail"
      PASS = "pass"
      BASELINE = "baseline"
      # What a cell of several metrics reports: the first of these any has.
      ORDER = [NOT_MEASURED, INCONCLUSIVE, FAIL, PASS, BASELINE].freeze

      Result = Data.define(:metric, :values, :drift, :ratio, :verdict)

      module_function

      # values: the metric's figure in each pass, or nil where it is missing.
      def judge(metric, values, engines)
        upstream, owned = %w[upstream owned].map do |engine|
          values.zip(engines).filter_map { |value, name| value if name == engine }
        end
        return Result.new(metric, values, nil, nil, NOT_MEASURED) if values.any?(&:nil?)

        drift = drift(upstream)
        ratio = owned.sum.fdiv(owned.size) / upstream.sum.fdiv(upstream.size) if owned.any? && upstream.sum.positive?
        Result.new(metric, values, drift, ratio, verdict(metric, drift, ratio))
      end

      # The difference of the two upstream passes, relative to the smaller.
      def drift(upstream)
        low, high = upstream.minmax
        return 0.0 if low == high

        low.positive? ? (high - low).fdiv(low) : Float::INFINITY
      end

      def verdict(metric, drift, ratio)
        return INCONCLUSIVE if drift > DRIFT_MOST
        return BASELINE unless ratio

        metric.meets?(ratio) ? PASS : FAIL
      end

      def cell(results) = ORDER.find { |verdict| results.any? { |result| result.verdict == verdict } }
    end
  end
end
