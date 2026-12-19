package main

import (
	"context"
	"errors"
	"fmt"
	"math"
	"slices"
	"sync/atomic"
	"time"
)

const (
	siblingPause      = 10 * time.Millisecond
	siblingFirstDials = 200
	siblingRedials    = 64
	siblingFailures   = 10
)

// interval is a half-open time window.
type interval struct{ start, end uint64 }

func (i interval) holds(at uint64) bool { return at >= i.start && at < i.end }

// sibling is the well-behaved client of one server process: one connection,
// one unary call at a time. A failed call is recorded and never retried.
type sibling struct {
	run        *hardeningRun
	process    *hardeningProcess
	until      *atomic.Uint64
	conn       *rawH2
	redials    *dialBudget
	calls      []callResult
	reconnects []map[string]any
}

// openSiblings connects one sibling to every process, keeping each
// connection whose first response names a process that still needs one.
func (r *hardeningRun) openSiblings(ctx context.Context) error {
	budget := newDialBudget(siblingFirstDials, 5*time.Millisecond)
	for _, process := range r.processes {
		conn, _, err := r.connectTo(ctx, process, budget)
		if err != nil {
			return fmt.Errorf("no sibling connection to process %d: %w", process.pid, err)
		}
		process.sibling = &sibling{
			run: r, process: process, until: &r.until, conn: conn, reconnects: []map[string]any{},
			redials: newDialBudget(siblingRedials, attackSpacing),
		}
	}
	return nil
}

func (s *sibling) loop(ctx context.Context) {
	for monotonic() < s.until.Load() && ctx.Err() == nil {
		if s.conn.retired() && !s.reconnect(ctx) {
			return
		}
		s.calls = append(s.calls, s.conn.call(ctx, s.process.address))
		pause(ctx, siblingPause)
	}
}

// reconnect replaces an ended connection with one to the same process, within
// the dial budget; false when there is none. Until then no call can start, so
// each failed dial and each failed identifying call counts as a failed call. A
// dial that another process answered does not.
func (s *sibling) reconnect(ctx context.Context) bool {
	record := s.conn.describe(s.run)
	s.reconnects = append(s.reconnects, record)
	for dials := 1; ; dials++ {
		if monotonic() >= s.until.Load() {
			return false
		}
		conn, misdirected, err := s.run.connectTo(ctx, s.process, s.redials)
		dials += misdirected
		record["dials"] = dials
		if err == nil {
			s.conn, record["reconnected_ms"] = conn, s.run.sinceAttack(monotonic())
			return true
		}
		record["error"] = err.Error()
		var failure *connectFailure
		if ctx.Err() != nil || !errors.As(err, &failure) {
			return false
		}
		s.calls = append(s.calls, failure.call)
	}
}

// tally counts the calls that started inside a window by how they ended.
func tally(calls []callResult, window interval) map[string]any {
	total, plain := 0, map[string]int{endOK: 0, endGoAway: 0, endClosed: 0, endTimeout: 0, endInvalid: 0}
	coded := map[string]map[string]int{endRefused: {}, endReset: {}, endStatus: {}}
	var latencies []uint64
	for _, call := range calls {
		if !window.holds(call.start) {
			continue
		}
		total++
		switch call.outcome {
		case endRefused, endReset:
			coded[call.outcome][call.code]++
		case endStatus:
			coded[endStatus][fmt.Sprint(call.status)]++
		default:
			plain[call.outcome]++
		}
		if call.outcome == endOK {
			latencies = append(latencies, call.end-call.start)
		}
	}
	facts := map[string]any{"calls": total}
	for outcome, count := range plain {
		facts[outcome] = count
	}
	for outcome, counts := range coded {
		facts[outcome] = counts
	}
	slices.Sort(latencies)
	if len(latencies) > 0 {
		facts["latency_ms"] = map[string]any{
			"p50": milliseconds(percentile(latencies, 0.50), 0), "p99": milliseconds(percentile(latencies, 0.99), 0),
			"max": milliseconds(latencies[len(latencies)-1], 0),
		}
	}
	return facts
}

// percentile is the nearest-rank percentile of sorted values.
func percentile(sorted []uint64, rank float64) uint64 {
	return sorted[max(int(math.Ceil(rank*float64(len(sorted))))-1, 0)]
}

// failures keeps the first few failed calls from the attack on as examples.
func (s *sibling) failures(r *hardeningRun) []map[string]any {
	failures := []map[string]any{}
	for _, call := range s.calls {
		if call.outcome == endOK || call.start < r.attackStart || len(failures) == siblingFailures {
			continue
		}
		failures = append(failures, map[string]any{
			"started_ms": r.sinceAttack(call.start), "took_ms": milliseconds(call.end, call.start),
			"outcome": call.outcome, "code": call.code, "status": call.status,
		})
	}
	return failures
}

// recovered is when the first successful call that started after the attack
// ended, in milliseconds after the attack's end, or nil.
func (s *sibling) recovered(attackEnd uint64) any {
	for _, call := range s.calls {
		if call.start >= attackEnd && call.outcome == endOK {
			return milliseconds(call.end, attackEnd)
		}
	}
	return nil
}
