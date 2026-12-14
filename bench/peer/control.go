package main

import (
	"bufio"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"runtime"
	"runtime/debug"
	"sync"
	"time"
)

// The control protocol shared with bench/lib/control.rb: the supervisor
// writes one JSON command per line on stdin (prepare, schedule, finish) and
// the side answers each with one JSON event per line on stdout. Window
// boundaries are absolute CLOCK_MONOTONIC nanoseconds sent ahead of time, and
// every side classifies by timestamp on half-open intervals [start, end).
type Command struct {
	Cmd         string          `json:"cmd"`
	Config      json.RawMessage `json:"config"`
	WarmupStart uint64          `json:"warmup_start"`
	WindowStart uint64          `json:"window_start"`
	WindowEnd   uint64          `json:"window_end"`
}

type Schedule struct{ WarmupStart, WindowStart, WindowEnd uint64 }

// Phase numbers match bench/lib/control.rb.
const (
	phaseBefore = 0
	phaseWarmup = 1
	phaseWindow = 2
	phaseAfter  = 3
)

func (s Schedule) Phase(at uint64) int {
	switch {
	case at < s.WarmupStart:
		return phaseBefore
	case at < s.WindowStart:
		return phaseWarmup
	case at < s.WindowEnd:
		return phaseWindow
	default:
		return phaseAfter
	}
}

func (s Schedule) InWindow(at uint64) bool { return s.Phase(at) == phaseWindow }

type Control struct {
	mu  sync.Mutex
	out io.Writer
}

func (c *Control) Emit(event map[string]any) {
	line, err := json.Marshal(event)
	if err != nil {
		panic(err)
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if _, err := c.out.Write(append(line, '\n')); err != nil {
		os.Exit(3)
	}
}

func readCommands(input io.Reader) <-chan Command {
	commands := make(chan Command)
	go func() {
		defer close(commands)
		scanner := bufio.NewScanner(input)
		scanner.Buffer(make([]byte, 1<<20), 1<<24)
		for scanner.Scan() {
			var command Command
			if err := json.Unmarshal(scanner.Bytes(), &command); err != nil {
				fmt.Fprintf(os.Stderr, "malformed command: %v\n", err)
				os.Exit(2)
			}
			commands <- command
		}
	}()
	return commands
}

// Meter samples this process through the window: resource reads at each
// boundary, VmHWM reset at the window's start, and a sample each second of
// RSS and the side's gauges, as bench/lib/meter.rb does. Each read is timed by
// its own bracket, the clock before and after it, and placed at the bracket's
// midpoint; a read can run later than its boundary when the scheduler is
// late. The process CPU clock is read first in a bracket of its own, and
// utilization and CPU per call cover the resource interval between the two
// brackets, divided by the calls completed inside it. User and system time
// from /proc/self/stat follow in their own bracket.
type Meter struct {
	schedule  Schedule
	gauges    func() map[string]any
	mu        sync.Mutex
	samples   []map[string]any
	marks     [2]meterMark
	quiescent uint64
	peakReset bool
	peak      uint64
	done      chan struct{}
}

type meterMark struct {
	boundary, before, after uint64
	process                 float64
	processOK               bool
	user, system            float64
	cpuOK                   bool
	cpuBefore, cpuAfter     uint64
}

func (m meterMark) at() uint64 { return m.before + (m.after-m.before)/2 }

func (m meterMark) placed() map[string]any {
	return map[string]any{"at": m.at(), "skew_ns": int64(m.at() - m.boundary), "read_ns": m.after - m.before}
}

func NewMeter(schedule Schedule, gauges func() map[string]any) *Meter {
	quiescent, _ := statusKB("VmRSS")
	return &Meter{schedule: schedule, gauges: gauges, quiescent: quiescent, done: make(chan struct{})}
}

func (m *Meter) mark(boundary uint64) meterMark {
	mark := meterMark{boundary: boundary, before: monotonic()}
	mark.process, mark.processOK = processCPU()
	mark.after = monotonic()
	mark.cpuBefore = monotonic()
	mark.user, mark.system, mark.cpuOK = cpuTimes()
	mark.cpuAfter = monotonic()
	return mark
}

func (m *Meter) Run() {
	defer close(m.done)
	sleepUntil(m.schedule.WindowStart)
	m.marks[0] = m.mark(m.schedule.WindowStart)
	m.peakReset = resetPeak()
	for second := uint64(0); ; second++ {
		target := m.schedule.WindowStart + second*uint64(time.Second)
		if target >= m.schedule.WindowEnd {
			break
		}
		sleepUntil(target)
		at := monotonic()
		sample := map[string]any{"at": at, "skew_ns": int64(at - target)}
		for key, value := range m.gauges() {
			sample[key] = value
		}
		if rss, ok := statusKB("VmRSS"); ok {
			sample["rss_kb"] = rss
		}
		m.mu.Lock()
		m.samples = append(m.samples, sample)
		m.mu.Unlock()
	}
	sleepUntil(m.schedule.WindowEnd)
	m.marks[1] = m.mark(m.schedule.WindowEnd)
	m.peak, _ = statusKB("VmHWM")
}

func (m *Meter) Wait() { <-m.done }

// Interval is the resource interval [start, end): the midpoints of the two
// boundary brackets.
func (m *Meter) Interval() (uint64, uint64) {
	m.Wait()
	return m.marks[0].at(), m.marks[1].at()
}

// Record describes the window; completed is the number of calls the side
// completed inside Interval.
func (m *Meter) Record(completed uint64) map[string]any {
	start, end := m.Interval()
	seconds := float64(end-start) / 1e9
	record := map[string]any{
		"quiescent_rss_kb": m.quiescent, "samples": m.samples,
		"window_marks": []map[string]any{m.marks[0].placed(), m.marks[1].placed()}, "hwm_kb": m.peak,
		"hwm_scope": map[bool]string{true: "window", false: "lifetime"}[m.peakReset],
		"resource_interval": map[string]any{
			"start": start, "end": end, "seconds": seconds, "completed": completed,
			"start_skew_ns": int64(start - m.schedule.WindowStart), "end_skew_ns": int64(end - m.schedule.WindowEnd),
			"read_ns": []uint64{m.marks[0].after - m.marks[0].before, m.marks[1].after - m.marks[1].before},
		},
	}
	cpu := map[string]any{}
	if m.marks[0].processOK && m.marks[1].processOK {
		process := m.marks[1].process - m.marks[0].process
		cpu["process_s"], cpu["utilization"] = process, process/seconds
		cpu["source"] = "CLOCK_PROCESS_CPUTIME_ID over the resource interval"
		if completed > 0 {
			cpu["per_1000_calls_s"] = process * 1000 / float64(completed)
		}
	}
	if m.marks[0].cpuOK && m.marks[1].cpuOK {
		cpu["user_s"], cpu["system_s"] = m.marks[1].user-m.marks[0].user, m.marks[1].system-m.marks[0].system
		proc := make([]map[string]any, 2)
		for index, mark := range m.marks {
			at := mark.cpuBefore + (mark.cpuAfter-mark.cpuBefore)/2
			proc[index] = map[string]any{"skew_ns": int64(at - mark.boundary), "read_ns": mark.cpuAfter - mark.cpuBefore}
		}
		cpu["proc_interval"] = proc
	}
	if len(cpu) > 0 {
		record["cpu"] = cpu
	}
	return record
}

func goEnvironment() map[string]any {
	modules := map[string]string{}
	if info, ok := debug.ReadBuildInfo(); ok {
		for _, dependency := range info.Deps {
			modules[dependency.Path] = dependency.Version
		}
	}
	return map[string]any{
		"go": runtime.Version(), "gomaxprocs": runtime.GOMAXPROCS(0),
		"affinity": statusField("Cpus_allowed_list"), "modules": modules,
		"gomaxprocs_env": os.Getenv("GOMAXPROCS"),
	}
}

// Binary records shared with bench/lib/ledger.rb, little-endian.
//
// A call record (40 bytes): call id, intended start, start, end (uint64
// nanoseconds), local port (uint32, 0 when unknown) and outcome (uint32).
// A ledger entry (48 bytes): call id, connection id, receive time, done time
// (uint64), HTTP major version, outcome, request encoding and response
// encoding (uint32).
const (
	callCompleted    = 1
	callRejected     = 2
	callTimedOut     = 3
	callExpiredQueue = 4
	callUnavailable  = 5
	callFailed       = 6

	ledgerOK       = 1
	ledgerError    = 2
	ledgerCanceled = 3
	ledgerBadInput = 4
	ledgerNoCallID = 5
	// A request still running when the server took its snapshot.
	ledgerUnfinished = 6
	encodingNone     = 0
	encodingGzip     = 1
	encodingUnknown  = 2
)

type CallRecord struct {
	CallID, Intended, Start, End uint64
	Port, Outcome                uint32
}

type LedgerEntry struct {
	CallID, ConnID, Received, Done       uint64
	HTTP, Outcome, ReqEncoding, Encoding uint32
	// Checked is when a fleet's server had decoded and checked the request's
	// message. Only a fleet's ledger writes it (fleet_server.go).
	Checked uint64
}

func encodingCode(name string) uint32 {
	switch name {
	case "", "identity":
		return encodingNone
	case "gzip":
		return encodingGzip
	default:
		return encodingUnknown
	}
}

func (r *CallRecord) encode(buffer []byte) []byte {
	buffer = binary.LittleEndian.AppendUint64(buffer, r.CallID)
	buffer = binary.LittleEndian.AppendUint64(buffer, r.Intended)
	buffer = binary.LittleEndian.AppendUint64(buffer, r.Start)
	buffer = binary.LittleEndian.AppendUint64(buffer, r.End)
	buffer = binary.LittleEndian.AppendUint32(buffer, r.Port)
	return binary.LittleEndian.AppendUint32(buffer, r.Outcome)
}

func (e *LedgerEntry) encode(buffer []byte) []byte {
	for _, value := range []uint64{e.CallID, e.ConnID, e.Received, e.Done} {
		buffer = binary.LittleEndian.AppendUint64(buffer, value)
	}
	for _, value := range []uint32{e.HTTP, e.Outcome, e.ReqEncoding, e.Encoding} {
		buffer = binary.LittleEndian.AppendUint32(buffer, value)
	}
	return buffer
}

type encoder interface{ encode([]byte) []byte }

func writeRecords[T any, P interface {
	*T
	encoder
}](path string, records []T) error {
	file, err := os.Create(path)
	if err != nil {
		return err
	}
	writer := bufio.NewWriterSize(file, 1<<20)
	buffer := make([]byte, 0, 64)
	for index := range records {
		if _, err := writer.Write(P(&records[index]).encode(buffer[:0])); err != nil {
			_ = file.Close()
			return err
		}
	}
	if err := writer.Flush(); err != nil {
		_ = file.Close()
		return err
	}
	return file.Close()
}
