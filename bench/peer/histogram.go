package main

import (
	"math"
	"math/bits"
	"sort"
	"strconv"
)

// The log-linear latency histogram shared with bench/lib/histogram.rb. Values
// are integer nanoseconds. Below 2^histPrecision every value has its own
// bucket; above, each power-of-two range splits into 2^histPrecision linear
// buckets, so a bucket's width is at most 1/128 of its lower bound (under 1%
// relative error). The Ruby implementation uses identical index arithmetic,
// and bench/fixtures/histogram.json holds samples with their expected buckets.
const (
	histPrecision = 7
	histSub       = 1 << histPrecision
)

func histIndex(value uint64) int {
	if value < histSub {
		return int(value)
	}
	exponent := 63 - bits.LeadingZeros64(value)
	shift := exponent - histPrecision
	return (shift+1)*histSub + int(value>>uint(shift)) - histSub
}

// histUpper is the largest value that maps to index; percentiles report it.
func histUpper(index int) uint64 {
	if index < histSub {
		return uint64(index)
	}
	k := index / histSub
	lower := uint64(histSub+index%histSub) << uint(k-1)
	return lower + (uint64(1) << uint(k-1)) - 1
}

type Histogram struct {
	counts map[int]uint64
	count  uint64
	max    uint64
	min    uint64
}

func NewHistogram() *Histogram { return &Histogram{counts: map[int]uint64{}, min: math.MaxUint64} }

func (h *Histogram) Record(value uint64) {
	h.counts[histIndex(value)]++
	h.count++
	if value > h.max {
		h.max = value
	}
	if value < h.min {
		h.min = value
	}
}

func (h *Histogram) Merge(other *Histogram) {
	for index, count := range other.counts {
		h.counts[index] += count
	}
	h.count += other.count
	if other.count > 0 {
		h.max = max(h.max, other.max)
		h.min = min(h.min, other.min)
	}
}

// Percentile returns the bucket upper bound at nearest rank ceil(q*total), or
// false when that rank lies past the recorded values (total counts calls that
// never succeeded).
func (h *Histogram) Percentile(q float64, total uint64) (uint64, bool) {
	rank := uint64(math.Ceil(q * float64(total)))
	if rank < 1 {
		rank = 1
	}
	if rank > h.count {
		return 0, false
	}
	indexes := make([]int, 0, len(h.counts))
	for index := range h.counts {
		indexes = append(indexes, index)
	}
	sort.Ints(indexes)
	var seen uint64
	for _, index := range indexes {
		seen += h.counts[index]
		if seen >= rank {
			return min(histUpper(index), h.max), true
		}
	}
	return h.max, true
}

func (h *Histogram) JSON() map[string]any {
	counts := make(map[string]uint64, len(h.counts))
	for index, count := range h.counts {
		counts[strconv.Itoa(index)] = count
	}
	result := map[string]any{"precision": histPrecision, "counts": counts, "count": h.count}
	if h.count > 0 {
		result["max"] = h.max
		result["min"] = h.min
	}
	return result
}
