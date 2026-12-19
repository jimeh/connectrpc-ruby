package main

import (
	"context"
	"crypto/tls"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	pb "github.com/jimeh/connectrpc-ruby/interop/grpc/gen"
	"golang.org/x/net/http2"
	"golang.org/x/net/http2/hpack"
	"google.golang.org/protobuf/proto"
)

// The tests probe servers in this process, so every response names its pid.
func pidMessage(t *testing.T) []byte {
	t.Helper()
	body, err := proto.Marshal(&pb.Message{Value: strconv.Itoa(os.Getpid())})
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
		Certificates: []tls.Certificate{identity}, NextProtos: []string{http2.NextProtoTLS},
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

// serveFrames is a raw HTTP/2 server: it answers each request, numbered from
// 1 over all connections, through respond. A header block of more than one
// frame ends its connection.
func serveFrames(listener net.Listener, respond func(framer *http2.Framer, request int64, stream uint32)) *atomic.Int64 {
	var requests atomic.Int64
	go func() {
		for {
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
				for {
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
						respond(framer, requests.Add(1), frame.StreamID)
					}
				}
			}()
		}
	}()
	return &requests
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
	serveFrames(listener, func(framer *http2.Framer, request int64, stream uint32) {
		if request == 3 { // past the identifying call, so in the baseline
			close(measuring)
		}
		writeOK(framer, stream)
		_ = framer.WriteData(stream, true, body)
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
	server := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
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
	requests := serveFrames(listener, func(framer *http2.Framer, request int64, stream uint32) {
		// The first two calls identify the sibling's and the attack's process.
		if request > 2 && request%3 == 0 {
			_ = framer.WriteRSTStream(stream, http2.ErrCodeRefusedStream)
			return
		}
		writeOK(framer, stream)
		_ = framer.WriteData(stream, true, body)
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
	// Two identifying calls besides the sibling's: a retry would add more.
	if seen := requests.Load(); seen != int64(calls)+2 {
		t.Errorf("the server saw %d requests for %d calls", seen, calls)
	}
}

// Giving up on a request is not the server closing the connection.
func TestHardeningReportsAnUnansweredRequestAsTimedOut(t *testing.T) {
	listener, config := hardeningListener(t, "hpack-bomb")
	body := pidMessage(t)
	serveFrames(listener, func(framer *http2.Framer, request int64, stream uint32) {
		if request == 1 {
			writeOK(framer, stream)
			_ = framer.WriteData(stream, true, body)
		}
	})
	run, err := newHardeningRun(config)
	if err != nil {
		t.Fatal(err)
	}
	conn, _, err := run.connectTo(t.Context(), run.attacked(), newDialBudget(1, 0))
	if err != nil {
		t.Fatal(err)
	}
	stream, err := conn.open(requestBlock(config.Targets[0].Address, unaryPath, 0), nil, true)
	if err != nil {
		t.Fatal(err)
	}
	conn.abandon()
	<-stream.done
	if result := stream.result(unaryPath); result.outcome != endTimeout {
		t.Errorf("an unanswered request ended as %s", result.outcome)
	}
}

// Each bomb that must end its connection reports that end, and the call after
// it runs on another connection.
func TestHardeningFollowsAFatalBombOnANewConnection(t *testing.T) {
	listener, config := hardeningListener(t, "hpack-bomb")
	body := pidMessage(t)
	serveFrames(listener, func(framer *http2.Framer, _ int64, stream uint32) {
		writeOK(framer, stream)
		_ = framer.WriteData(stream, true, body)
	})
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
	serveFrames(listener, func(framer *http2.Framer, _ int64, stream uint32) {
		writeOK(framer, stream)
		time.Sleep(delay) // the late body under test
		_ = framer.WriteData(stream, true, body)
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
