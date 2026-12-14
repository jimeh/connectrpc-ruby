package main

import (
	"encoding/json"
	"math/rand/v2"
	"os"
	"slices"
	"strconv"
	"testing"
)

type histogramFixture struct {
	Precision   int               `json:"precision"`
	Samples     []uint64          `json:"samples"`
	Buckets     map[string]uint64 `json:"buckets"`
	Percentiles map[string]uint64 `json:"percentiles"`
	Max         uint64            `json:"max"`
	Min         uint64            `json:"min"`
}

// The same fixture drives spec/bench_harness_spec.rb, so Ruby and Go records
// merge bucket for bucket.
func TestHistogramMatchesSharedFixture(t *testing.T) {
	data, err := os.ReadFile("../fixtures/histogram.json")
	if err != nil {
		t.Fatal(err)
	}
	var fixture histogramFixture
	if err := json.Unmarshal(data, &fixture); err != nil {
		t.Fatal(err)
	}
	if fixture.Precision != histPrecision {
		t.Fatalf("fixture precision %d, implementation %d", fixture.Precision, histPrecision)
	}
	histogram := NewHistogram()
	for _, sample := range fixture.Samples {
		histogram.Record(sample)
	}
	buckets := histogram.JSON()["counts"].(map[string]uint64)
	if len(buckets) != len(fixture.Buckets) {
		t.Fatalf("buckets %v, fixture %v", buckets, fixture.Buckets)
	}
	for index, count := range fixture.Buckets {
		if buckets[index] != count {
			t.Errorf("bucket %s holds %d, fixture %d", index, buckets[index], count)
		}
	}
	for quantile, expected := range fixture.Percentiles {
		q, _ := strconv.ParseFloat(quantile, 64)
		value, ok := histogram.Percentile(q, histogram.count)
		if !ok || value != expected {
			t.Errorf("p%s = %d (%v), fixture %d", quantile, value, ok, expected)
		}
	}
	if histogram.max != fixture.Max || histogram.min != fixture.Min {
		t.Errorf("max/min %d/%d, fixture %d/%d", histogram.max, histogram.min, fixture.Max, fixture.Min)
	}
}

func TestHistogramPercentilesStayWithinBucketError(t *testing.T) {
	random := rand.New(rand.NewPCG(1, 2))
	histogram := NewHistogram()
	samples := make([]uint64, 20_000)
	for index := range samples {
		samples[index] = uint64(random.ExpFloat64() * 2e6)
		histogram.Record(samples[index])
	}
	slices.Sort(samples)
	for _, q := range []float64{0.5, 0.9, 0.99, 0.999, 1} {
		rank := int(float64(len(samples))*q + 0.999999)
		exact := samples[rank-1]
		value, _ := histogram.Percentile(q, uint64(len(samples)))
		if value < exact || value-exact > exact/histSub {
			t.Errorf("p%v = %d, sorted sample %d: outside the bucket error", q, value, exact)
		}
	}
}

// Ranks past the recorded calls show no success, as open-loop cohorts need.
func TestHistogramRanksPastCompletedCallsReportNoValue(t *testing.T) {
	histogram := NewHistogram()
	for value := uint64(1); value <= 90; value++ {
		histogram.Record(value * 1000)
	}
	if _, ok := histogram.Percentile(0.9, 100); !ok {
		t.Error("p90 of a 100-call cohort with 90 completions should be exact")
	}
	if _, ok := histogram.Percentile(0.99, 100); ok {
		t.Error("p99 of a 100-call cohort with 90 completions should show no success")
	}
}

func TestScheduleClassifiesHalfOpenIntervals(t *testing.T) {
	schedule := Schedule{WarmupStart: 100, WindowStart: 200, WindowEnd: 300}
	cases := map[uint64]int{99: phaseBefore, 100: phaseWarmup, 199: phaseWarmup, 200: phaseWindow, 299: phaseWindow, 300: phaseAfter}
	for at, phase := range cases {
		if got := schedule.Phase(at); got != phase {
			t.Errorf("Phase(%d) = %d, want %d", at, got, phase)
		}
	}
}
