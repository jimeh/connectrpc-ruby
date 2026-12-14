# frozen_string_literal: true

module Bench
  # The log-linear latency histogram shared with bench/peer/histogram.go.
  # Values are integer nanoseconds. Below 2**PRECISION every value has its own
  # bucket; above, each power-of-two range splits into 2**PRECISION linear
  # buckets, so a bucket's width is at most 1/128 of its lower bound (under 1%
  # relative error). bench/fixtures/histogram.json holds samples with their
  # expected buckets for both implementations.
  class Histogram
    PRECISION = 7
    SUB = 1 << PRECISION

    def self.index(value)
      return value if value < SUB

      shift = value.bit_length - 1 - PRECISION
      ((shift + 1) * SUB) + (value >> shift) - SUB
    end

    # The largest value that maps to index; percentiles report it.
    def self.upper(index)
      return index if index < SUB

      k = index / SUB
      lower = (SUB + (index % SUB)) << (k - 1)
      lower + (1 << (k - 1)) - 1
    end

    def self.from_h(hash)
      raise ArgumentError, "histogram precision #{hash['precision']} differs" unless hash["precision"] == PRECISION

      histogram = new
      hash.fetch("counts").each { |index, count| histogram.add_bucket(Integer(index), count) }
      histogram.bound(hash["min"], hash["max"])
      histogram
    end

    attr_reader :counts, :count, :max, :min

    def initialize
      @counts = Hash.new(0)
      @count = 0
      @max = nil
      @min = nil
    end

    def record(value)
      @counts[Histogram.index(value)] += 1
      @count += 1
      @max = value if @max.nil? || value > @max
      @min = value if @min.nil? || value < @min
    end

    def merge(other)
      other.counts.each { |index, count| @counts[index] += count }
      @count += other.count
      bound(other.min, other.max)
      self
    end

    # The bucket upper bound at nearest rank ceil(q * total), clamped to the
    # exact maximum, or nil when that rank lies past the recorded values:
    # `total` also counts calls that never succeeded (an open-loop cohort).
    def percentile(quantile, total = @count)
      rank = [(quantile * total).ceil, 1].max
      return nil if rank > @count

      seen = 0
      @counts.keys.sort.each do |index|
        seen += @counts[index]
        return [Histogram.upper(index), @max].min if seen >= rank
      end
      @max
    end

    def to_h
      { "precision" => PRECISION, "counts" => @counts.sort.to_h { |index, count| [index.to_s, count] },
        "count" => @count, "max" => @max, "min" => @min }
    end

    # For from_h: adds a stored bucket and its bounds.
    def add_bucket(index, count)
      @counts[index] += count
      @count += count
    end

    def bound(min, max)
      @min = min if min && (@min.nil? || min < @min)
      @max = max if max && (@max.nil? || max > @max)
    end
  end
end
