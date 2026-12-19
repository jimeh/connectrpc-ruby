package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"math"
	"net"
	"net/netip"
	"os"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

// The hardening mode (docs/plans/hardening-probes.md) runs one probe against
// this repository's own hosts on loopback and reports what it sent and what
// happened. It never judges: bench/lib/hardening/verdict.rb does. The bounds
// below hold whatever the supervisor asks for.
const (
	hardeningMaxRun         = 120 * time.Second
	hardeningMaxConnections = 256
	attackMaxConnections    = 100
	attackSpacing           = 100 * time.Millisecond
	// A flood neither opens nor accepts a further connection this close to
	// the window's end, so the last one has time to show how the server ends it.
	attackReopenMargin = 500 * time.Millisecond
	// Pending verdicts of requests sent inside the attack window may arrive
	// this long after it.
	attackSettle   = 5 * time.Second
	rssLimitKB     = 1 << 20
	sampleInterval = 100 * time.Millisecond
	callDeadline   = 5 * time.Second
)

var (
	errRSSLimit  = errors.New("rss_limit")
	errDialLimit = errors.New("connection_limit")
)

type hardeningTarget struct {
	Address string `json:"address"`
	PIDs    []int  `json:"pids"`
}

type hardeningConfig struct {
	Probe       string            `json:"probe"`
	Targets     []hardeningTarget `json:"targets"`
	CAFile      string            `json:"ca_file"`
	CertFile    string            `json:"cert_file"`
	KeyFile     string            `json:"key_file"`
	BaselineS   float64           `json:"baseline_s"`
	AttackS     float64           `json:"attack_s"`
	TailS       float64           `json:"tail_s"`
	DeadlineS   float64           `json:"deadline_s"`
	MaxRequests int               `json:"max_requests"`
	MaxStreams  int               `json:"max_concurrent_streams"`
}

// hardeningProcess is one server process: where to dial it and its pid, which
// its responses name. Two Falcon workers share one address.
type hardeningProcess struct {
	address string
	pid     int
	sibling *sibling

	samples     []rssSample
	idleKB      uint64
	hwm         [2]uint64 // at the sampling window's start and end
	cpu         [3]float64
	cpuOK       [3]bool
	disappeared bool
	alive       bool // at the tail's end
}

type rssSample struct{ at, kb uint64 }

type hardeningRun struct {
	config    hardeningConfig
	tls       *tls.Config
	processes []*hardeningProcess // the attacked process first

	mu      sync.Mutex
	conns   map[*boundedConn]struct{}
	dialing int

	attackStart, attackEnd, tailEnd uint64
	// until is when siblings start no further call; it is set once the
	// attack's real end is known.
	until atomic.Uint64
}

// checkLoopback refuses every address whose host is not a loopback IP
// literal, so a name that resolves elsewhere never gets this far.
func checkLoopback(address string) error {
	endpoint, err := netip.ParseAddrPort(address)
	if err != nil {
		return fmt.Errorf("target %q is not an IP literal and port", address)
	}
	if !endpoint.Addr().IsLoopback() {
		return fmt.Errorf("target %q is not a loopback address", address)
	}
	return nil
}

func newHardeningRun(config hardeningConfig) (*hardeningRun, error) {
	run := &hardeningRun{config: config, conns: map[*boundedConn]struct{}{}}
	run.until.Store(math.MaxUint64)
	if _, ok := hardeningProbes[config.Probe]; !ok {
		return nil, fmt.Errorf("unknown probe %q", config.Probe)
	}
	for _, target := range config.Targets {
		if err := checkLoopback(target.Address); err != nil {
			return nil, err
		}
		for _, pid := range target.PIDs {
			run.processes = append(run.processes, &hardeningProcess{address: target.Address, pid: pid})
		}
	}
	if len(run.processes) == 0 {
		return nil, errors.New("no server process to probe")
	}
	if config.BaselineS <= 0 || config.AttackS <= 0 || config.TailS <= 0 ||
		config.DeadlineS <= 0 || seconds(config.DeadlineS) > hardeningMaxRun {
		return nil, fmt.Errorf("windows must be positive and the deadline at most %s", hardeningMaxRun)
	}
	authority, err := os.ReadFile(config.CAFile)
	if err != nil {
		return nil, err
	}
	run.tls = &tls.Config{RootCAs: x509.NewCertPool(), ServerName: "127.0.0.1"}
	if !run.tls.RootCAs.AppendCertsFromPEM(authority) {
		return nil, errors.New("no certificate in the CA file")
	}
	if config.CertFile != "" {
		identity, err := tls.LoadX509KeyPair(config.CertFile, config.KeyFile)
		if err != nil {
			return nil, err
		}
		run.tls.Certificates = []tls.Certificate{identity}
	}
	return run, nil
}

func seconds(value float64) time.Duration { return time.Duration(value * float64(time.Second)) }

func hardening(control *Control, commands <-chan Command) error {
	var run *hardeningRun
	for command := range commands {
		switch command.Cmd {
		case "prepare":
			var config hardeningConfig
			if err := jsonUnmarshal(command.Config, &config); err != nil {
				return err
			}
			var err error
			if run, err = newHardeningRun(config); err != nil {
				return err
			}
			control.Emit(map[string]any{"event": "prepared", "environment": goEnvironment()})
		case "run":
			if run == nil {
				return errors.New("run before prepare")
			}
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			go func() {
				// Nothing is due until the report, so the next event is the
				// end of input: the supervisor is gone.
				<-commands
				cancel()
			}()
			report, err := run.run(ctx)
			if err != nil {
				report = map[string]any{"failure": map[string]any{"check": "probe", "message": err.Error()}}
			}
			report["event"] = "report"
			control.Emit(report)
			return nil
		default:
			return fmt.Errorf("unknown command %q", command.Cmd)
		}
	}
	return io.ErrUnexpectedEOF
}

func (r *hardeningRun) attacked() *hardeningProcess { return r.processes[0] }

// run measures the baseline, the attack and the tail, in that order, and
// returns the facts. Every connection closes when ctx ends.
func (r *hardeningRun) run(parent context.Context) (map[string]any, error) {
	ctx, cancel := context.WithTimeout(parent, seconds(r.config.DeadlineS))
	defer cancel()
	defer r.closeAll()
	defer context.AfterFunc(ctx, r.closeAll)()

	for _, process := range r.processes {
		idle, ok := processStatusKB(process.pid, "VmRSS")
		if !ok {
			return nil, fmt.Errorf("server process %d is not running", process.pid)
		}
		process.idleKB = idle
	}
	if err := r.openSiblings(ctx); err != nil {
		return nil, err
	}

	limited, limit := context.WithCancelCause(ctx)
	defer limit(nil)
	var sampler, siblings sync.WaitGroup
	sampler.Go(func() { r.sample(ctx, limit) })

	baselineStart := monotonic()
	r.attackStart = baselineStart + uint64(seconds(r.config.BaselineS))
	for _, process := range r.processes {
		siblings.Go(func() { process.sibling.loop(ctx) })
	}
	waitUntil(ctx, r.attackStart)
	r.mark(0)
	attack := newAttack(r, limited)
	defer attack.release()
	done := make(chan error, 1)
	var facts map[string]any
	go func() {
		var err error
		facts, err = hardeningProbes[r.config.Probe](attack)
		// An attack ends before its window only at a limit or on an error.
		attack.stop(err)
		done <- err
	}()
	<-attack.window.Done()
	r.attackEnd = monotonic()
	r.tailEnd = r.attackEnd + uint64(seconds(r.config.TailS))
	r.until.Store(r.tailEnd)
	r.mark(1)
	waitUntil(ctx, r.tailEnd)
	r.mark(2)
	siblings.Wait()
	attackErr := <-done
	sampler.Wait()
	if err := ctx.Err(); err != nil {
		return nil, fmt.Errorf("the probe did not finish within its deadline: %w", err)
	}
	if attackErr != nil {
		return nil, attackErr
	}
	for key, value := range attack.facts() {
		facts[key] = value
	}
	return map[string]any{
		"probe": r.config.Probe, "stopped": attack.stopped(),
		"windows": map[string]any{
			"baseline": []uint64{baselineStart, r.attackStart}, "attack": []uint64{r.attackStart, r.attackEnd},
			"tail": []uint64{r.attackEnd, r.tailEnd},
		},
		"processes": r.processFacts(baselineStart, attack), "attack": facts,
	}, nil
}

func waitUntil(ctx context.Context, at uint64) {
	if now := monotonic(); at > now {
		pause(ctx, time.Duration(at-now))
	}
}

// pause sleeps for a duration or until ctx ends; false in the second case.
func pause(ctx context.Context, duration time.Duration) bool {
	timer := time.NewTimer(duration)
	defer timer.Stop()
	select {
	case <-timer.C:
		return true
	case <-ctx.Done():
		return false
	}
}

// sinceAttack places a time in milliseconds after the attack window's start.
func (r *hardeningRun) sinceAttack(at uint64) float64 { return milliseconds(at, r.attackStart) }

func milliseconds(at, from uint64) float64 {
	return math.Round((float64(at)-float64(from))/1e4) / 100
}

// sample reads every server process from /proc, so a busy reactor cannot
// hide its memory, and ends the attack when one passes the RSS limit.
func (r *hardeningRun) sample(ctx context.Context, limit context.CancelCauseFunc) {
	for monotonic() < r.until.Load() {
		for _, process := range r.processes {
			kb, ok := processStatusKB(process.pid, "VmRSS")
			if !ok {
				process.disappeared = true
				continue
			}
			process.samples = append(process.samples, rssSample{monotonic(), kb})
			if kb > rssLimitKB {
				limit(errRSSLimit)
			}
		}
		if !pause(ctx, sampleInterval) {
			return
		}
	}
}

// mark reads CPU at the attack window's start and end and the tail's end,
// VmHWM at both ends of the sampling window, and whether the process is still
// there at the tail's end.
func (r *hardeningRun) mark(index int) {
	for _, process := range r.processes {
		process.cpu[index], process.cpuOK[index] = processCPUSeconds(process.pid)
		if index != 1 {
			process.hwm[index/2], process.alive = processStatusKB(process.pid, "VmHWM")
		}
	}
}

func (r *hardeningRun) processFacts(baselineStart uint64, attack *attack) []map[string]any {
	facts := make([]map[string]any, len(r.processes))
	released := interval{}
	if attack.lastRelease > 0 {
		released = interval{attack.lastRelease, r.tailEnd}
	}
	for index, process := range r.processes {
		role, held := "other", interval{}
		if index == 0 {
			role, held = "attacked", attack.held
		}
		windows := map[string]interval{
			"baseline": {baselineStart, r.attackStart}, "attack": {r.attackStart, r.attackEnd},
			"tail": {r.attackEnd, r.tailEnd}, "held": held, "after_release": released,
		}
		tallies := map[string]any{}
		for name, window := range windows {
			if window.end > window.start {
				tallies[name] = tally(process.sibling.calls, window)
			}
		}
		facts[index] = map[string]any{
			"pid": process.pid, "role": role, "alive": process.alive && !process.disappeared, "rss_kb": process.rssFacts(r.attackStart, r.tailEnd),
			"cpu": map[string]any{
				"attack": process.cpuFacts(0, r.attackStart, r.attackEnd), "tail": process.cpuFacts(1, r.attackEnd, r.tailEnd),
			},
			"sibling": map[string]any{
				"windows": tallies, "failures": process.sibling.failures(r), "reconnects": process.sibling.reconnects,
				"recovered_after_ms": process.sibling.recovered(r.attackEnd),
			},
		}
	}
	return facts
}

// rssFacts gives absolute sizes: idle before any connection, the largest
// sample in the sampling window and the kernel's high-water mark at both of
// its ends. Nothing is subtracted.
func (p *hardeningProcess) rssFacts(from, to uint64) map[string]any {
	peak, count := uint64(0), 0
	for _, sample := range p.samples {
		if sample.at >= from && sample.at < to {
			peak, count = max(peak, sample.kb), count+1
		}
	}
	return map[string]any{
		"idle": p.idleKB, "peak_sampled": peak, "samples": count, "hwm_start": p.hwm[0], "hwm_end": p.hwm[1],
	}
}

func (p *hardeningProcess) cpuFacts(index int, from, to uint64) any {
	if !p.cpuOK[index] || !p.cpuOK[index+1] || to <= from {
		return nil
	}
	used := p.cpu[index+1] - p.cpu[index]
	return map[string]any{"seconds": round3(used), "share": round3(used / (float64(to-from) / 1e9))}
}

func round3(value float64) float64 { return math.Round(value*1000) / 1000 }

// processStatusKB reads one kB field of another process's status, or false
// once that process is gone or a zombie.
func processStatusKB(pid int, field string) (uint64, bool) {
	data, err := os.ReadFile(fmt.Sprintf("/proc/%d/status", pid))
	if err != nil {
		return 0, false
	}
	for line := range strings.Lines(string(data)) {
		if value, ok := strings.CutPrefix(line, field+":"); ok {
			number, err := strconv.ParseUint(strings.TrimSuffix(strings.TrimSpace(value), " kB"), 10, 64)
			return number, err == nil
		}
	}
	return 0, false
}

// processCPUSeconds is the user and system time of every thread of a process.
func processCPUSeconds(pid int) (float64, bool) {
	data, err := os.ReadFile(fmt.Sprintf("/proc/%d/stat", pid))
	if err != nil {
		return 0, false
	}
	fields := strings.Fields(string(data[strings.LastIndexByte(string(data), ')')+1:]))
	if len(fields) < 13 {
		return 0, false
	}
	user, err1 := strconv.ParseFloat(fields[11], 64)
	system, err2 := strconv.ParseFloat(fields[12], 64)
	return (user + system) / clockTicks, err1 == nil && err2 == nil
}

// boundedConn holds one of the run's connection slots until it closes.
type boundedConn struct {
	net.Conn
	run  *hardeningRun
	once sync.Once
}

func (c *boundedConn) Close() error {
	err := c.Conn.Close()
	c.once.Do(func() {
		c.run.mu.Lock()
		delete(c.run.conns, c)
		c.run.mu.Unlock()
	})
	return err
}

func (r *hardeningRun) closeAll() {
	r.mu.Lock()
	conns := make([]*boundedConn, 0, len(r.conns))
	for conn := range r.conns {
		conns = append(conns, conn)
	}
	r.mu.Unlock()
	for _, conn := range conns {
		conn.Close()
	}
}

// loopbackOnly is the dialer's Control hook: the kernel address of every
// connection is checked again right before it is made.
func loopbackOnly(_, address string, _ syscall.RawConn) error { return checkLoopback(address) }

func (r *hardeningRun) dialTCP(ctx context.Context, address string) (*boundedConn, error) {
	if err := checkLoopback(address); err != nil {
		return nil, err
	}
	r.mu.Lock()
	if len(r.conns)+r.dialing >= hardeningMaxConnections {
		r.mu.Unlock()
		return nil, fmt.Errorf("%d connections are already open", hardeningMaxConnections)
	}
	r.dialing++
	r.mu.Unlock()
	dialer := net.Dialer{Timeout: callDeadline, Control: loopbackOnly}
	raw, err := dialer.DialContext(ctx, "tcp", address)
	r.mu.Lock()
	r.dialing--
	if err != nil {
		r.mu.Unlock()
		return nil, err
	}
	conn := &boundedConn{Conn: raw, run: r}
	r.conns[conn] = struct{}{}
	r.mu.Unlock()
	return conn, nil
}

func (r *hardeningRun) dialTLS(ctx context.Context, address, protocol string) (*tls.Conn, error) {
	raw, err := r.dialTCP(ctx, address)
	if err != nil {
		return nil, err
	}
	config := r.tls.Clone()
	config.NextProtos = []string{protocol}
	conn := tls.Client(raw, config)
	handshake, cancel := context.WithTimeout(ctx, callDeadline)
	defer cancel()
	if err := conn.HandshakeContext(handshake); err != nil {
		raw.Close()
		return nil, err
	}
	if negotiated := conn.ConnectionState().NegotiatedProtocol; negotiated != protocol {
		raw.Close()
		return nil, fmt.Errorf("negotiated %q instead of %q", negotiated, protocol)
	}
	return conn, nil
}

// dialBudget bounds how many connections something opens and how fast.
type dialBudget struct {
	mu      sync.Mutex
	left    int
	spacing time.Duration
	next    time.Time
}

func newDialBudget(limit int, spacing time.Duration) *dialBudget {
	return &dialBudget{left: limit, spacing: spacing}
}

// take waits for the next permitted dial, or fails once none is left.
func (b *dialBudget) take(ctx context.Context) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.left == 0 {
		return errDialLimit
	}
	timer := time.NewTimer(time.Until(b.next))
	defer timer.Stop()
	select {
	case <-timer.C:
	case <-ctx.Done():
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	b.left--
	b.next = time.Now().Add(b.spacing)
	return nil
}
