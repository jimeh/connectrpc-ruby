package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	pb "github.com/jimeh/connectrpc-ruby/interop/grpc/gen"
	"golang.org/x/net/http2"
	"golang.org/x/net/http2/hpack"
	"google.golang.org/protobuf/proto"
)

// The tests probe servers in this process, so every response names its pid.
func pidMessage(t *testing.T) []byte { return messageFrom(t, os.Getpid()) }

func messageFrom(t *testing.T, pid int) []byte {
	t.Helper()
	body, err := proto.Marshal(&pb.Message{Value: strconv.Itoa(pid)})
	if err != nil {
		t.Fatal(err)
	}
	return body
}

// hardeningListener is a loopback TLS listener with a config that probes it
// in short windows.
func hardeningListener(t *testing.T, probe string) (net.Listener, hardeningConfig) {
	t.Helper()
	ca, cert, key := certificates(t)
	identity, err := tls.LoadX509KeyPair(cert, key)
	if err != nil {
		t.Fatal(err)
	}
	listener, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{
		Certificates: []tls.Certificate{identity}, NextProtos: []string{http2.NextProtoTLS, "http/1.1"},
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	return listener, hardeningConfig{
		Probe: probe, CAFile: ca, BaselineS: 0.3, AttackS: 0.5, TailS: 0.3, DeadlineS: 10,
		Targets: []hardeningTarget{{Address: listener.Addr().String(), PIDs: []int{os.Getpid()}}},
	}
}

func runHardening(t *testing.T, config hardeningConfig) (map[string]any, error) {
	t.Helper()
	run, err := newHardeningRun(config)
	if err != nil {
		t.Fatal(err)
	}
	return run.run(t.Context())
}

func siblingWindow(report map[string]any, window string) map[string]any {
	process := report["processes"].([]map[string]any)[0]
	return process["sibling"].(map[string]any)["windows"].(map[string]any)[window].(map[string]any)
}

// frameRequest is one complete request to serveFrames. Connections count from
// 1, and so do the requests on each: the first identifies the process.
type frameRequest struct {
	framer             *http2.Framer
	connection, number int
	stream             uint32
}

func (r frameRequest) ok(body []byte) bool {
	writeOK(r.framer, r.stream)
	return r.framer.WriteData(r.stream, true, body) == nil
}

func (r frameRequest) refuse() bool {
	return r.framer.WriteRSTStream(r.stream, http2.ErrCodeRefusedStream) == nil
}

// serveFrames is a raw HTTP/2 server: it answers each request through
// respond, which returns false to close the connection. A header block of more
// than one frame ends its connection.
func serveFrames(listener net.Listener, respond func(frameRequest) bool) {
	go func() {
		for connection := 1; ; connection++ {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				defer conn.Close()
				preface := make([]byte, len(http2.ClientPreface))
				framer := http2.NewFramer(conn, conn)
				if _, err := conn.Read(preface); err != nil || framer.WriteSettings() != nil {
					return
				}
				for number := 1; ; {
					frame, err := framer.ReadFrame()
					if err != nil {
						return
					}
					if headers, ok := frame.(*http2.HeadersFrame); ok && !headers.HeadersEnded() {
						_ = framer.WriteGoAway(headers.StreamID, http2.ErrCodeProtocol, nil)
						// Closing with input unread would reset the connection
						// and could discard the GOAWAY.
						for !continuationEnded(framer) {
						}
						return
					}
					if frame, ok := frame.(*http2.DataFrame); ok && frame.StreamEnded() {
						if !respond(frameRequest{framer, connection, number, frame.StreamID}) {
							return
						}
						number++
					}
				}
			}()
		}
	}()
}

func awaitPing(framer *http2.Framer) {
	for {
		frame, err := framer.ReadFrame()
		if _, ok := frame.(*http2.PingFrame); ok || err != nil {
			return
		}
	}
}

func continuationEnded(framer *http2.Framer) bool {
	frame, err := framer.ReadFrame()
	continuation, ok := frame.(*http2.ContinuationFrame)
	return err != nil || (ok && continuation.HeadersEnded())
}

func writeOK(framer *http2.Framer, stream uint32) {
	var block strings.Builder
	_ = hpack.NewEncoder(&block).WriteField(hpack.HeaderField{Name: ":status", Value: "200"})
	_ = framer.WriteHeaders(http2.HeadersFrameParam{StreamID: stream, BlockFragment: []byte(block.String()), EndHeaders: true})
}

func TestHardeningRefusesTargetsOffLoopback(t *testing.T) {
	_, config := hardeningListener(t, "ping-flood")
	for _, address := range []string{"192.0.2.1:443", "[2001:db8::1]:443", "localhost:443", "127.0.0.1.example:443", "0.0.0.0:443"} {
		config.Targets[0].Address = address
		if _, err := newHardeningRun(config); err == nil {
			t.Errorf("accepted target %s", address)
		}
		if err := loopbackOnly("tcp4", address, nil); err == nil {
			t.Errorf("the dialer hook accepted %s", address)
		}
	}
	for _, address := range []string{"127.0.0.1:443", "127.8.8.8:443", "[::1]:443"} {
		if err := loopbackOnly("tcp", address, nil); err != nil {
			t.Errorf("refused %s: %v", address, err)
		}
	}
}

func TestHardeningBoundsDeadlineConnectionsAndDials(t *testing.T) {
	listener, config := hardeningListener(t, "ping-flood")
	config.DeadlineS = 121
	if _, err := newHardeningRun(config); err == nil {
		t.Error("accepted a deadline over 120 s")
	}

	// A server that accepts and never speaks cannot outlast the deadline.
	config.DeadlineS = 0.3
	go func() {
		for {
			if _, err := listener.Accept(); err != nil {
				return
			}
		}
	}()
	started := time.Now()
	if _, err := runHardening(t, config); err == nil {
		t.Error("a probe that measured nothing reported success")
	}
	if elapsed := time.Since(started); elapsed > 3*time.Second {
		t.Errorf("a 0.3 s deadline held for %s", elapsed)
	}

	config.DeadlineS = 10
	run, err := newHardeningRun(config)
	if err != nil {
		t.Fatal(err)
	}
	defer run.closeAll()
	for range hardeningMaxConnections {
		if _, err := run.dialTCP(t.Context(), config.Targets[0].Address); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := run.dialTCP(t.Context(), config.Targets[0].Address); err == nil {
		t.Errorf("opened more than %d connections", hardeningMaxConnections)
	}

	budget := newDialBudget(3, 20*time.Millisecond)
	started = time.Now()
	for range 3 {
		if err := budget.take(t.Context()); err != nil {
			t.Fatal(err)
		}
	}
	if elapsed := time.Since(started); elapsed < 40*time.Millisecond {
		t.Errorf("three dials took only %s", elapsed)
	}
	if err := budget.take(t.Context()); !errors.Is(err, errDialLimit) {
		t.Errorf("a fourth dial gave %v", err)
	}
	if attack := newAttack(run, t.Context()); attack.budget.left != 100 || attack.budget.spacing != 100*time.Millisecond {
		t.Errorf("an attack may open %d connections %s apart", attack.budget.left, attack.budget.spacing)
	}
}

func TestHardeningEndsWithItsSupervisor(t *testing.T) {
	listener, config := hardeningListener(t, "ping-flood")
	config.BaselineS, config.DeadlineS = 60, 100
	body, measuring := pidMessage(t), make(chan struct{})
	serveFrames(listener, func(request frameRequest) bool {
		if request.number == 2 { // past the identifying call, so in the baseline
			close(measuring)
		}
		return request.ok(body)
	})
	run, err := newHardeningRun(config)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan error, 1)
	go func() { _, err := run.run(ctx); done <- err }()
	<-measuring
	cancel()
	select {
	case err := <-done:
		if err == nil {
			t.Error("a cancelled probe reported success")
		}
	case <-time.After(5 * time.Second):
		t.Error("a cancelled probe kept running")
	}
}

func TestHardeningRecordsHowGoEndsARapidReset(t *testing.T) {
	listener, config := hardeningListener(t, "rapid-reset")
	config.AttackS = 1 // leaves time to reopen before the margin
	body, release := pidMessage(t), make(chan struct{})
	var limited, unlimited atomic.Int64
	var ports sync.Map // of the clients, as the server sees them
	server := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ports.Store(r.RemoteAddr, true)
		// Only the attack's requests have no body. Their handlers never
		// finish, so the resets pile up until the server's limit.
		if request, _ := io.ReadAll(r.Body); len(request) == 0 {
			if r.Header.Get("Connect-Timeout-Ms") != "" {
				limited.Add(1)
			}
			<-release
		} else if r.Header.Get("Connect-Timeout-Ms") == "" {
			unlimited.Add(1)
		}
		_, _ = w.Write(body)
	})}
	if err := http2.ConfigureServer(server, &http2.Server{MaxConcurrentStreams: 4}); err != nil {
		t.Fatal(err)
	}
	go func() { _ = server.Serve(listener) }()
	defer server.Close()
	defer close(release)
	report, err := runHardening(t, config)
	if err != nil {
		t.Fatal(err)
	}
	connections := report["attack"].(map[string]any)["connections"].([]map[string]any)
	if len(connections) < 2 {
		t.Errorf("the attack opened %d connections, so it did not go on after the first", len(connections))
	}
	first := connections[0]
	if first["end"] != "goaway" || first["goaway"].(*goAway).Code != "ENHANCE_YOUR_CALM" ||
		first["ended_ms"] == nil {
		t.Errorf("the first connection ended as %v %v", first["end"], first["goaway"])
	}
	for _, connection := range connections {
		if _, seen := ports.Load(fmt.Sprintf("127.0.0.1:%d", connection["port"])); !seen {
			t.Errorf("the server saw no client on port %v", connection["port"])
		}
	}
	if limited.Load() > 0 || unlimited.Load() > 0 {
		t.Errorf("%d attack requests had a deadline and %d sibling calls had none", limited.Load(), unlimited.Load())
	}
	if calls := siblingWindow(report, "attack"); calls["ok"] != calls["calls"] || calls["ok"] == 0 {
		t.Errorf("sibling calls in the attack window: %v", calls)
	}
}

func TestHardeningCountsARefusedSiblingCallOnce(t *testing.T) {
	listener, config := hardeningListener(t, "priority-flood")
	body := pidMessage(t)
	var seen atomic.Int64 // what follows each connection's identifying call
	serveFrames(listener, func(request frameRequest) bool {
		if request.number > 1 {
			seen.Add(1)
			if request.number%3 == 0 {
				return request.refuse()
			}
		}
		return request.ok(body)
	})
	report, err := runHardening(t, config)
	if err != nil {
		t.Fatal(err)
	}
	calls, refused := 0, 0
	for _, window := range []string{"baseline", "attack", "tail"} {
		counts := siblingWindow(report, window)
		calls += counts["calls"].(int)
		refused += counts[endRefused].(map[string]int)["REFUSED_STREAM"]
		if counts[endTimeout] != 0 {
			t.Errorf("%s: a refusal was counted as a timeout: %v", window, counts)
		}
	}
	if refused == 0 {
		t.Error("no refusal was reported")
	}
	if seen.Load() != int64(calls) { // a retry would add more
		t.Errorf("the server saw %d requests for %d calls", seen.Load(), calls)
	}
}

// Giving up on a request is not the server closing the connection.
func TestHardeningReportsAnUnansweredRequestAsTimedOut(t *testing.T) {
	listener, config := hardeningListener(t, "hpack-bomb")
	body := pidMessage(t)
	serveFrames(listener, func(request frameRequest) bool { return request.number > 1 || request.ok(body) })
	run, err := newHardeningRun(config)
	if err != nil {
		t.Fatal(err)
	}
	conn, _, err := run.connectTo(t.Context(), run.attacked(), newDialBudget(1, 0))
	if err != nil {
		t.Fatal(err)
	}
	stream, err := conn.open(requestBlock(config.Targets[0].Address, kindUnary, 0), nil, true)
	if err != nil {
		t.Fatal(err)
	}
	conn.abandon()
	<-stream.done
	if result := stream.result(kindUnary); result.outcome != endTimeout {
		t.Errorf("an unanswered request ended as %s", result.outcome)
	}
}

// Each bomb that must end its connection reports that end, and the call after
// it runs on another connection.
func TestHardeningFollowsAFatalBombOnANewConnection(t *testing.T) {
	listener, config := hardeningListener(t, "hpack-bomb")
	body := pidMessage(t)
	serveFrames(listener, func(request frameRequest) bool { return request.ok(body) })
	report, err := runHardening(t, config)
	if err != nil {
		t.Fatal(err)
	}
	attack := report["attack"].(map[string]any)
	sent := attack["bombs"].([]map[string]any)
	if len(sent) != 1 {
		t.Fatalf("sent %d bombs in half a second", len(sent))
	}
	end := sent[0]["connection"].(map[string]any)
	if end["end"] != endGoAway || end["goaway"].(*goAway).Code != "PROTOCOL_ERROR" {
		t.Errorf("the bomb's connection ended as %v", end)
	}
	if sent[0]["verdict"] != endGoAway || sent[0]["code"] != "PROTOCOL_ERROR" {
		t.Errorf("the bomb's stream ended as %v %v", sent[0]["verdict"], sent[0]["code"])
	}
	if follow, _ := sent[0]["follow_up"].(map[string]any); follow["outcome"] != endOK {
		t.Errorf("the call after the bomb: %v", sent[0]["follow_up"])
	}
	if count := len(attack["connections"].([]map[string]any)); count != 2 {
		t.Errorf("used %d connections instead of 2", count)
	}
}

func TestHardeningLatencyWaitsForTheBody(t *testing.T) {
	listener, config := hardeningListener(t, "priority-flood")
	body, delay := pidMessage(t), 50*time.Millisecond
	serveFrames(listener, func(request frameRequest) bool {
		writeOK(request.framer, request.stream)
		time.Sleep(delay) // the late body under test
		return request.framer.WriteData(request.stream, true, body) == nil
	})
	report, err := runHardening(t, config)
	if err != nil {
		t.Fatal(err)
	}
	latency := siblingWindow(report, "baseline")["latency_ms"].(map[string]any)
	if latency["p50"].(float64) < float64(delay.Milliseconds()) {
		t.Errorf("a body %s late gave a median latency of %v ms", delay, latency["p50"])
	}
}

// A server that goes away between two sibling calls costs the sibling failed
// calls, for as long as it redials; one that another process answers for does
// not.
func TestHardeningCountsWhatASiblingMeetsWhileItReconnects(t *testing.T) {
	ok, other := pidMessage(t), messageFrom(t, os.Getpid()+1)
	for _, test := range []struct {
		name     string
		close    bool // the listener, with the sibling's connection
		identify func(frameRequest) bool
		failed   callResult
		failures int
	}{
		{name: "nothing listens", close: true, failed: callResult{outcome: endClosed}, failures: 3},
		{
			name: "the identifying call is refused", identify: frameRequest.refuse,
			failed: callResult{outcome: endRefused, code: "REFUSED_STREAM"}, failures: 3,
		},
		{
			name: "another process answers", identify: func(request frameRequest) bool { return request.ok(other) },
		},
	} {
		t.Run(test.name, func(t *testing.T) {
			listener, config := hardeningListener(t, "ping-flood")
			serveFrames(listener, func(request frameRequest) bool {
				if request.connection > 1 {
					return test.identify(request)
				}
				if request.number == 2 && test.close {
					listener.Close()
				}
				return request.ok(ok) && request.number < 2
			})
			run, err := newHardeningRun(config)
			if err != nil {
				t.Fatal(err)
			}
			defer run.closeAll()
			if err := run.openSiblings(t.Context()); err != nil {
				t.Fatal(err)
			}
			sibling := run.processes[0].sibling
			sibling.redials = newDialBudget(3, 0)
			if call := sibling.conn.call(t.Context(), config.Targets[0].Address); call.outcome != endOK {
				t.Fatalf("the call before the server went away: %+v", call)
			}
			<-sibling.conn.ended
			began := monotonic()
			sibling.loop(t.Context()) // ends with its dial budget
			var failures []callResult
			for _, call := range sibling.calls {
				if call.start < began || call.end < call.start {
					t.Errorf("a failed call has the times %d to %d", call.start, call.end)
				}
				failures = append(failures, callResult{outcome: call.outcome, code: call.code})
			}
			if len(failures) != test.failures {
				t.Errorf("three dials gave %d failed calls: %+v", len(failures), failures)
			}
			for _, failure := range failures {
				if failure != test.failed {
					t.Errorf("a failed dial counts as %+v", failure)
				}
			}
		})
	}
}

// No sample was taken here, so only the check at the tail's end can tell.
func TestHardeningChecksEachProcessAtTheTailsEnd(t *testing.T) {
	server := exec.Command("sleep", "60")
	if err := server.Start(); err != nil {
		t.Fatal(err)
	}
	_, config := hardeningListener(t, "ping-flood")
	config.Targets[0].PIDs = append(config.Targets[0].PIDs, server.Process.Pid)
	run, err := newHardeningRun(config)
	if err != nil {
		t.Fatal(err)
	}
	run.mark(2)
	if !run.processes[0].alive || !run.processes[1].alive {
		t.Error("a running process is reported dead")
	}
	_ = server.Process.Kill()
	_ = server.Wait()
	run.mark(2)
	if !run.processes[0].alive || run.processes[1].alive {
		t.Error("the process that ended is not the one reported dead")
	}
}

// The server ends the first attack connection at its first PING. What it does with the
// identifying call of every further one keeps them from arriving in time.
func TestHardeningJudgesNoLateAttackConnection(t *testing.T) {
	ok, other := pidMessage(t), messageFrom(t, os.Getpid()+1)
	for _, test := range []struct {
		name     string
		identify func(frameRequest) bool
		late     func(late, misdirected int) bool
	}{
		{"unanswered", func(frameRequest) bool { return true }, func(late, misdirected int) bool {
			return late == 1 && misdirected == 0
		}},
		{"misdirected", func(request frameRequest) bool { return request.ok(other) }, func(late, misdirected int) bool {
			return late <= 1 && misdirected > 0
		}},
	} {
		t.Run(test.name, func(t *testing.T) {
			listener, config := hardeningListener(t, "ping-flood")
			config.AttackS = 1
			var last atomic.Uint64 // when a further connection last asked who serves it
			serveFrames(listener, func(request frameRequest) bool {
				if request.connection > 2 {
					last.Store(monotonic())
					return test.identify(request)
				}
				if request.ok(ok) && request.connection == 1 {
					return true
				}
				awaitPing(request.framer)
				return false
			})
			report, err := runHardening(t, config)
			if err != nil {
				t.Fatal(err)
			}
			attack := report["attack"].(map[string]any)
			if connections := attack["connections"].([]map[string]any); len(connections) != 1 || connections[0]["end"] == "open" {
				t.Errorf("judged the connections %v", connections)
			}
			if late, misdirected := attack["late_connections"].(int), attack["misdirected_dials"].(int); !test.late(late, misdirected) {
				t.Errorf("%d late connections, %d misdirected dials", late, misdirected)
			}
			window := report["windows"].(map[string]any)["attack"].([]uint64)
			// Half the margin allows for the way from the dial to the server.
			if last.Load() == 0 || last.Load() > window[1]-uint64(attackReopenMargin/2) {
				t.Errorf("a connection identified itself %v ms into the window", milliseconds(last.Load(), window[0]))
			}
			if elapsed := time.Duration(window[1] - window[0]); elapsed < time.Second {
				t.Errorf("the attack window ended after %s", elapsed)
			}
		})
	}

	// One that is accepted although its time just ended is closed as well.
	_, config := hardeningListener(t, "ping-flood")
	run, err := newHardeningRun(config)
	if err != nil {
		t.Fatal(err)
	}
	attack := newAttack(run, t.Context())
	defer attack.release()
	closed := false
	if attack.dial(attack.window, func(ctx context.Context) (int, error) { <-ctx.Done(); return 0, nil }, func() { closed = true }) {
		t.Error("accepted a connection after its time")
	}
	if !closed || attack.late != 1 {
		t.Errorf("closed: %v, late: %d", closed, attack.late)
	}
}

func TestHardeningReportsWhetherStalledBodiesHeldEverySlot(t *testing.T) {
	for _, admits := range []bool{true, false} {
		t.Run(fmt.Sprintf("admits %v", admits), func(t *testing.T) {
			listener, config := hardeningListener(t, "stalled-bodies")
			config.AttackS, config.MaxRequests, config.MaxStreams = 1, 6, 4
			body := pidMessage(t)
			server := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Header.Get("Connect-Timeout-Ms") == "" { // only the stalled requests
					if !admits {
						panic(http.ErrAbortHandler)
					}
					_, _ = io.Copy(io.Discard, r.Body)
				}
				_, _ = w.Write(body)
			})}
			if err := http2.ConfigureServer(server, &http2.Server{}); err != nil {
				t.Fatal(err)
			}
			go func() { _ = server.Serve(listener) }()
			defer server.Close()
			report, err := runHardening(t, config)
			if err != nil {
				t.Fatal(err)
			}
			attack := report["attack"].(map[string]any)
			held := 0
			for _, stream := range attack["streams"].([]map[string]any) {
				if stream["kind"] == "held" {
					held++
				}
			}
			if admits && (attack["full_ms"] == nil || held != config.MaxRequests) {
				t.Errorf("full at %v ms with %d streams held at the end", attack["full_ms"], held)
			}
			refused := attack["refused_while_filling"].(map[string]int)["reset INTERNAL_ERROR"]
			if !admits && (attack["full_ms"] != nil || refused == 0) {
				t.Errorf("full at %v ms after %d refusals", attack["full_ms"], refused)
			}
			windows := report["processes"].([]map[string]any)[0]["sibling"].(map[string]any)["windows"].(map[string]any)
			if _, measured := windows["held"]; measured != admits {
				t.Errorf("calls while every slot was held: %v", windows["held"])
			}
		})
	}
}

// Here a server's body deadline is a timer that starts once every slot is held.
func TestHardeningJudgesEveryProcessAfterTheLastRelease(t *testing.T) {
	second := exec.Command("sleep", "60")
	if err := second.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = second.Process.Kill(); _ = second.Wait() }()
	listener, config := hardeningListener(t, "stalled-bodies")
	other, otherConfig := hardeningListener(t, "stalled-bodies")
	config.AttackS, config.MaxRequests, config.MaxStreams = 2, 6, 4
	config.CAFile = bothCAs(t, config.CAFile, otherConfig.CAFile)
	config.Targets = append(config.Targets, hardeningTarget{Address: otherConfig.Targets[0].Address, PIDs: []int{second.Process.Pid}})
	var stalled sync.WaitGroup
	stalled.Add(config.MaxRequests)
	for served, pid := range map[net.Listener]int{listener: os.Getpid(), other: second.Process.Pid} {
		body := messageFrom(t, pid)
		server := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Header.Get("Connect-Timeout-Ms") == "" { // only the stalled requests
				stalled.Done()
				stalled.Wait()
				time.Sleep(400 * time.Millisecond)
				w.WriteHeader(http.StatusRequestTimeout)
				return
			}
			_, _ = w.Write(body)
		})}
		if err := http2.ConfigureServer(server, &http2.Server{}); err != nil {
			t.Fatal(err)
		}
		go func() { _ = server.Serve(served) }()
		defer server.Close()
	}
	report, err := runHardening(t, config)
	if err != nil {
		t.Fatal(err)
	}
	attack := report["attack"].(map[string]any)
	if attack["full_ms"] == nil || attack["held_at_end"] != 0 {
		t.Fatalf("full at %v ms with %v streams held at the end", attack["full_ms"], attack["held_at_end"])
	}
	for _, process := range report["processes"].([]map[string]any) {
		windows := process["sibling"].(map[string]any)["windows"].(map[string]any)
		released, measured := windows["after_release"].(map[string]any)
		if !measured || released["calls"].(int) <= windows["tail"].(map[string]any)["calls"].(int) || released["ok"] != released["calls"] {
			t.Errorf("the %s process after the last release: %v", process["role"], windows)
		}
	}
}

func bothCAs(t *testing.T, files ...string) string {
	t.Helper()
	var all []byte
	for _, file := range files {
		data, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		all = append(all, data...)
	}
	joined := filepath.Join(t.TempDir(), "ca.pem")
	if err := os.WriteFile(joined, all, 0o600); err != nil {
		t.Fatal(err)
	}
	return joined
}

// The server's limits sit between the two heads the probe sends.
func TestHardeningSendsHTTP1HeadsOnBothSidesOfTheLimit(t *testing.T) {
	listener, config := hardeningListener(t, "http1-head-flood")
	body := pidMessage(t)
	server := &http.Server{
		MaxHeaderBytes: http1HeadLimit,
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.ProtoMajor == 2 { // the sibling
				_, _ = w.Write(body)
				return
			}
			fmt.Fprint(w, os.Getpid())
		}),
	}
	if err := http2.ConfigureServer(server, nil); err != nil {
		t.Fatal(err)
	}
	go func() { _ = server.Serve(listener) }()
	defer server.Close()
	report, err := runHardening(t, config)
	if err != nil {
		t.Fatal(err)
	}
	attack := report["attack"].(map[string]any)
	near := attack["near_limit_head"].(map[string]any)
	if size := near["bytes"].(int); size > http1NearLimit || size < http1NearLimit-http1LineBytes {
		t.Errorf("the head near the limit has %d bytes", size)
	}
	if near["status"] != 200 || near["pid"] != os.Getpid() || near["error"] != nil {
		t.Errorf("the head near the limit: %v", near)
	}
	for _, connection := range attack["connections"].([]map[string]any) {
		if connection["status"] != int64(431) || connection["closed"] != true {
			t.Errorf("a head over the limit: %v", connection)
		}
		if connection["bytes"].(uint64) > http1FloodLimit {
			t.Errorf("wrote %v bytes", connection["bytes"])
		}
	}
}

// A server that ends every connection after its identifying call was not
// flooded, so there is nothing to judge.
func TestHardeningNeedsFloodTrafficBeyondTheIdentifyingCall(t *testing.T) {
	listener, config := hardeningListener(t, "unsent-flood")
	config.AttackS = 0.5
	opened := 0
	hardeningProbes["unsent-flood"] = flood(func(a *attack, _ map[string]any) floodStep {
		return func(c *rawH2) error {
			opened++
			c.abandon()
			return net.ErrClosed
		}
	})
	defer delete(hardeningProbes, "unsent-flood")
	body := pidMessage(t)
	server := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write(body) })}
	if err := http2.ConfigureServer(server, nil); err != nil {
		t.Fatal(err)
	}
	go func() { _ = server.Serve(listener) }()
	defer server.Close()
	if _, err := runHardening(t, config); !errors.Is(err, errNoAttack) || opened == 0 {
		t.Errorf("error %v after %d connections", err, opened)
	}
}

// The probe's own loop sends harmless requests here, so the server sees what
// each reported kind of bomb really is.
func TestHardeningBombsTakeTurnsAsEveryKindOfRequest(t *testing.T) {
	listener, config := hardeningListener(t, "bomb-kinds")
	config.AttackS = 5 // room for three bombs, one a second, on a slow machine
	hardeningProbes["bomb-kinds"] = bombs(func(address, kind string) []byte { return requestBlock(address, kind, 0) }, false)
	defer delete(hardeningProbes, "bomb-kinds")
	body := pidMessage(t)
	served := make(chan string, 16)
	server := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Connect-Timeout-Ms") == "" { // not one of the prober's own calls
			served <- strings.Join([]string{r.Method, r.URL.Path, r.Header.Get("Content-Type"), r.Header.Get("Te")}, " ")
		}
		_, _ = w.Write(body)
	})}
	if err := http2.ConfigureServer(server, nil); err != nil {
		t.Fatal(err)
	}
	go func() { _ = server.Serve(listener) }()
	defer server.Close()
	report, err := runHardening(t, config)
	if err != nil {
		t.Fatal(err)
	}
	requests := map[string]string{
		kindUnary:    "POST " + unaryPath + " application/proto ",
		kindFallback: "GET " + fallbackPath + "  ",
		kindGRPC:     "POST " + unaryPath + " application/grpc trailers",
	}
	sent := report["attack"].(map[string]any)["bombs"].([]map[string]any)
	turns := []string{kindUnary, kindFallback, kindGRPC}
	if len(sent) < len(turns) || len(served) != len(sent) {
		t.Fatalf("sent %d bombs, served %d", len(sent), len(served))
	}
	for index, bomb := range sent {
		kind := bomb["kind"].(string)
		if kind != turns[index%len(turns)] {
			t.Errorf("bomb %d was %s", index, kind)
		}
		if request := <-served; request != requests[kind] {
			t.Errorf("a %s bomb was %q", kind, request)
		}
	}
}

// Reads back what one batch of each header flood puts on the wire.
func TestHardeningHeaderFloodsSendTheListsTheyClaim(t *testing.T) {
	_, config := hardeningListener(t, "malformed-flood")
	run, err := newHardeningRun(config)
	if err != nil {
		t.Fatal(err)
	}
	hostile := newAttack(run, t.Context())
	defer hostile.release()
	const limit = 65_536 // both hosts' default
	valid := func(wire, list int, te string) bool {
		return wire < 2_100 && list > limit*9/10 && list <= limit && te == ""
	}
	oversized := func(wire, list int, _ string) bool { return wire == maxFrameSize && list > limit }
	split := func(wire, list int, _ string) bool { return wire == 9*maxFrameSize && list > limit }
	malformed := func(wire, _ int, te string) bool { return wire < 100 && te == "gzip" }
	for _, test := range []struct {
		name  string
		start func(*attack, map[string]any) floodStep
		batch int
		turns []func(wire, list int, te string) bool
	}{
		{"malformed", malformedFlood, floodBatch, []func(int, int, string) bool{malformed}},
		{"large lists", largeListFlood, 3, []func(int, int, string) bool{valid, oversized, split}},
	} {
		t.Run(test.name, func(t *testing.T) {
			var wire bytes.Buffer
			facts := map[string]any{}
			conn := &rawH2{framer: http2.NewFramer(&wire, &wire), nextID: 1}
			if err := test.start(hostile, facts)(conn); err != nil {
				t.Fatal(err)
			}
			frames := uint64(0)
			decoder := hpack.NewDecoder(4_096, nil)
			decoder.SetMaxStringLength(limit) // as the servers, which end the connection
			for index := range test.batch {
				frame, err := conn.framer.ReadFrame()
				headers, ok := frame.(*http2.HeadersFrame)
				if !ok || !headers.StreamEnded() || headers.StreamID != uint32(2*index+1) {
					t.Fatalf("request %d starts with %v, %v", index, frame, err)
				}
				frames++
				wire, list, before, te := 0, 0, 0, ""
				decoder.SetEmitFunc(func(field hpack.HeaderField) {
					list += int(field.Size())
					if field.Name == "te" {
						te = field.Value
					}
				})
				decode := func(fragment []byte) {
					wire, before = wire+len(fragment), list
					if _, err := decoder.Write(fragment); err != nil {
						t.Fatal(err)
					}
				}
				decode(headers.HeaderBlockFragment())
				for ended := headers.HeadersEnded(); !ended; frames++ {
					frame, err := conn.framer.ReadFrame()
					more, ok := frame.(*http2.ContinuationFrame)
					if !ok {
						t.Fatalf("request %d goes on with %v, %v", index, frame, err)
					}
					decode(more.HeaderBlockFragment())
					ended = more.HeadersEnded()
				}
				if err := decoder.Close(); err != nil {
					t.Fatal(err)
				}
				// The servers end the connection for a fragment that follows one.
				if before > limit {
					t.Fatalf("request %d passes the limit before its last fragment", index)
				}
				if !test.turns[index%len(test.turns)](wire, list, te) {
					t.Fatalf("request %d has %d bytes for a list of %d, and te %q", index, wire, list, te)
				}
			}
			if streams := *facts["streams"].(*uint64); streams != uint64(test.batch) || conn.frames != frames {
				t.Errorf("counted %d streams and %d frames, not %d and %d", streams, conn.frames, test.batch, frames)
			}
		})
	}
}
