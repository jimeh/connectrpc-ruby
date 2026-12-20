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

      # margin: how close to its limit a ratio needs the added rounds. It is
      # the 95th-percentile error of a ratio over three rounds, resampled from
      # the rounds in bench/results: 2.6% for calls/s, 2.9% for CPU per call
      # and 3.2% for RSS growth, rounded up at the limit. For the soak's two
      # figures it is at most 0.6%, resampled from 17 soaks
      # (docs/plans/http2-engine.md, D8). A metric without a limit is only shown.
      Metric = Data.define(:id, :label, :digits, :margin, :least, :most) do
        def initialize(margin: nil, least: nil, most: nil, **) = super
        def meets?(ratio) = least ? ratio >= least : ratio <= most
        def near?(ratio) = Verdict.rounded((ratio - (least || most)).abs) <= margin
        def limit = least ? "at least #{percent(least)}" : "at most #{percent(most)}"
        def percent(share) = "#{(share * 100).round}%"
      end
      CALLS = Metric.new(id: :calls, label: "calls/s", digits: 0, margin: 0.03, least: CALLS_LEAST)
      CPU = Metric.new(id: :cpu, label: "CPU s per 1,000 calls", digits: 4, margin: 0.03, most: CPU_MOST)
      RSS_GROWTH = Metric.new(id: :rss_growth, label: "RSS growth, kB", digits: 0, margin: 0.04, most: MEMORY_MOST)
      ALLOCATED = Metric.new(id: :allocated, label: "glibc memory after GC, kB", digits: 0, margin: 0.01,
                             most: MEMORY_MOST)
      SLOT_BYTES = Metric.new(id: :slot_bytes, label: "live slots after GC, kB", digits: 0, margin: 0.01,
                              most: MEMORY_MOST)
      RSS_PEAK = Metric.new(id: :peak, label: "peak RSS, kB", digits: 0)
      RSS_POST_GC = Metric.new(id: :post_gc, label: "RSS after GC, kB", digits: 0)
      SLOTS = Metric.new(id: :slots, label: "live slots after GC, count", digits: 0)
      METRICS = { "server" => [CALLS, CPU], "client" => [CALLS, CPU], "memory" => [RSS_GROWTH],
                  "soak" => [ALLOCATED, SLOT_BYTES] }.freeze
      # What the report shows beside an item's metrics without judging it.
      SHOWN = Hash.new([].freeze).merge("soak" => [RSS_PEAK, RSS_POST_GC, SLOTS]).freeze

      NOT_MEASURED = "not measured"
      # The measurement rules add rounds to the cell's group first, whatever
      # its ratios say so far.
      MORE_ROUNDS = "needs more rounds"
      INCONCLUSIVE = "inconclusive"
      NOT_JUDGED = "not judged"
      FAIL = "fail"
      PASS = "pass"
      BASELINE = "baseline"
      # What a cell of several metrics reports: the first of these any has. A
      # metric that fails without drift fails the cell, whatever else drifted.
      ORDER = [NOT_MEASURED, FAIL, INCONCLUSIVE, PASS, BASELINE].freeze
      FINAL = [FAIL, PASS, BASELINE].freeze

      Result = Data.define(:metric, :values, :drift, :ratio, :verdict) do
        # Whether the added rounds could change what this result says.
        def close? = verdict == INCONCLUSIVE || (!ratio.nil? && metric.near?(ratio))
      end

      module_function

      # values: the metric's figure in each pass, or nil where it is missing.
      def judge(metric, values, engines)
        return Result.new(metric, values, nil, nil, NOT_MEASURED) if values.any?(&:nil?)

        passes = by_engine(values, engines)
        drift = passes.values.map { |figures| drift(figures) }.max
        ratio = ratio(values, engines)
        # An owned pass without a ratio, over an upstream figure of zero, has not
        # been compared.
        outcome = passes.key?("owned") && !ratio ? NOT_MEASURED : verdict(metric, drift, ratio)
        Result.new(metric, values, drift, ratio, outcome)
      end

      # The owned passes over the upstream ones, of those that were measured, or
      # nil.
      def ratio(values, engines)
        upstream, owned = by_engine(values, engines).values_at("upstream", "owned")
        return unless upstream && owned && upstream.sum.positive?

        rounded(owned.sum.fdiv(owned.size) / upstream.sum.fdiv(upstream.size))
      end

      def by_engine(values, engines)
        measured = engines.zip(values).reject { |_, value| value.nil? } # rubocop:disable Style/CollectionCompact
        measured.group_by(&:first).transform_values { |rows| rows.map(&:last) }
      end

      # The difference of one engine's two passes, relative to the smaller.
      def drift(passes)
        low, high = passes.minmax
        return 0.0 if low == high

        low.positive? ? rounded((high - low).fdiv(low)) : Float::INFINITY
      end

      # Keeps binary fractions from deciding a comparison: 0.98 - 0.95 is
      # slightly more than 0.03 as Floats.
      def rounded(share) = share.round(9)

      def verdict(metric, drift, ratio)
        return NOT_JUDGED unless metric.least || metric.most
        return INCONCLUSIVE if drift > DRIFT_MOST
        return BASELINE unless ratio

        metric.meets?(ratio) ? PASS : FAIL
      end

      # The median of every round of one pass.
      def median(values)
        sorted = values.sort
        middle = sorted.size / 2
        sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
      end

      def cell(results) = ORDER.find { |verdict| results.any? { |result| result.verdict == verdict } }
    end
  end
end
