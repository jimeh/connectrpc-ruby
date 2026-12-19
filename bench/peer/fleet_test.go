package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
	"weak"

	"connectrpc.com/connect"
	pb "github.com/jimeh/connectrpc-ruby/interop/grpc/gen"
)

func startFleet(t *testing.T, servers int, fault string, faulty ...int) (*Fleet, *x509.CertPool) {
	t.Helper()
	ca, cert, key := certificates(t)
	fleet, err := StartFleet(FleetConfig{Servers: servers, Faulty: faulty, Fault: fault, CertFile: cert, KeyFile: key})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(fleet.Close)
	data, err := os.ReadFile(ca)
	if err != nil {
		t.Fatal(err)
	}
	roots := x509.NewCertPool()
	roots.AppendCertsFromPEM(data)
	return fleet, roots
}

// callFleet makes one Peer call with the given id. An HTTP/2 transport with
// a ping interval sends a PING on a connection that has been idle that long.
func callFleet(t *testing.T, origin string, roots *x509.CertPool, id uint64, ping time.Duration) {
	t.Helper()
	protocols := new(http.Protocols)
	protocols.SetHTTP2(true)
	transport := &http.Transport{
		Protocols: protocols, TLSClientConfig: &tls.Config{RootCAs: roots},
		HTTP2: &http.HTTP2Config{SendPingTimeout: ping},
	}
	t.Cleanup(transport.CloseIdleConnections)
	client := connect.NewClient[pb.Message, pb.Message](&http.Client{Transport: transport}, origin+unaryPath,
		connect.WithAcceptCompression("gzip", nil, nil))
	pattern, err := NewPattern(64)
	if err != nil {
		t.Fatal(err)
	}
	request := connect.NewRequest(&pb.Message{Payload: pattern.Fill(nil, id, 0)})
	request.Header().Set(callHeader, strconv.FormatUint(id, 10))
	request.Header().Set(sizeHeader, "64")
	if _, err := client.CallUnary(t.Context(), request); err != nil {
		t.Fatal(err)
	}
}

func TestFleetRecordsTheServerThatHandledEachCall(t *testing.T) {
	fleet, roots := startFleet(t, 3, "")
	calls := map[uint64]uint32{11: 0, 12: 1, 13: 2, 14: 1}
	before := monotonic()
	for id, server := range calls {
		callFleet(t, fleet.origins[server], roots, id, 0)
	}
	entries, connections, drained := fleet.Finish(time.Second)
	if len(entries) != len(calls) || len(connections) != len(calls) || !drained {
		t.Fatalf("%d entries, %d connections, drained %v", len(entries), len(connections), drained)
	}
	servers := map[uint64]int{}
	for _, connection := range connections {
		servers[connection["id"].(uint64)] = connection["server"].(int)
	}
	if len(servers) != len(connections) {
		t.Errorf("connection ids repeat across servers: %v", connections)
	}
	for _, entry := range entries {
		if entry.Server != calls[entry.CallID] || servers[entry.ConnID] != int(entry.Server) {
			t.Errorf("call %d was recorded on server %d, connection %d", entry.CallID, entry.Server, entry.ConnID)
		}
		if entry.Checked < before || entry.Checked > entry.Done {
			t.Errorf("call %d was checked at %d, outside its handling", entry.CallID, entry.Checked)
		}
	}
}

// holdStream opens one server stream, checks its message and returns the
// function that cancels it.
func holdStream(t *testing.T, client *connect.Client[pb.Message, pb.Message], id uint64) context.CancelFunc {
	t.Helper()
	pattern, err := NewPattern(64)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	t.Cleanup(cancel)
	request := connect.NewRequest(&pb.Message{Payload: pattern.Fill(nil, id, 0)})
	request.Header().Set(callHeader, strconv.FormatUint(id, 10))
	request.Header().Set(sizeHeader, "64")
	stream, err := client.CallServerStream(ctx, request)
	if err != nil {
		t.Fatal(err)
	}
	if !stream.Receive() {
		t.Fatalf("stream %d had no message: %v", id, stream.Err())
	}
	if err := pattern.Check(id, 0, stream.Msg().Payload); err != nil {
		t.Errorf("stream %d: %v", id, err)
	}
	return cancel
}

func TestHeldStreamsStayOpenUntilTheClientLeaves(t *testing.T) {
	ca, cert, key := certificates(t)
	fleet, err := StartFleet(FleetConfig{Servers: 1, MaxStreams: 2, CertFile: cert, KeyFile: key})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(fleet.Close)
	data, err := os.ReadFile(ca)
	if err != nil {
		t.Fatal(err)
	}
	roots := x509.NewCertPool()
	roots.AppendCertsFromPEM(data)
	transport := &http.Transport{ForceAttemptHTTP2: true, TLSClientConfig: &tls.Config{RootCAs: roots}}
	t.Cleanup(transport.CloseIdleConnections)
	client := connect.NewClient[pb.Message, pb.Message](&http.Client{Transport: transport},
		fleet.origins[0]+serverStreamPath, connect.WithAcceptCompression("gzip", nil, nil))

	cancels := []context.CancelFunc{}
	for id := range uint64(3) {
		cancels = append(cancels, holdStream(t, client, id+1))
		if open := fleet.Gauges()["open_streams"]; open != int64(id+1) {
			t.Errorf("%v open streams after stream %d", open, id+1)
		}
	}
	// net/http dials again once a connection is at the server's stream limit.
	held, connections, drained := fleet.Finish(0)
	if drained || len(held) != 3 || held[0].Outcome != ledgerUnfinished || len(connections) != 2 {
		t.Errorf("drained %v with %d entries on %d connections: %+v", drained, len(held), len(connections), held)
	}
	before := monotonic()
	for _, cancel := range cancels {
		cancel()
	}
	ended, _, drained := fleet.Finish(5 * time.Second)
	if open := fleet.Gauges()["open_streams"]; !drained || open != int64(0) {
		t.Errorf("drained %v with %v open streams after the client left", drained, open)
	}
	for _, entry := range ended {
		if entry.Outcome != ledgerCanceled || entry.Done < before || entry.Checked == 0 ||
			entry.ReqEncoding != encodingNone || entry.Encoding != encodingNone {
			t.Errorf("stream %d ended as %+v", entry.CallID, entry)
		}
	}
}

func TestFaultyPortsFailByTheirKind(t *testing.T) {
	refusing, _ := startFleet(t, 2, "refused", 1)
	_, err := net.DialTimeout("tcp", strings.TrimPrefix(refusing.origins[1], "https://"), time.Second)
	if !errors.Is(err, syscall.ECONNREFUSED) {
		t.Errorf("a refusing port gave %v", err)
	}
	silent, _ := startFleet(t, 2, "silent", 1)
	_, err = net.DialTimeout("tcp", strings.TrimPrefix(silent.origins[1], "https://"), 200*time.Millisecond)
	var timeout net.Error
	if !errors.As(err, &timeout) || !timeout.Timeout() {
		t.Errorf("a silent port gave %v", err)
	}
}

func TestProbeRejectsThePortOfAnotherKind(t *testing.T) {
	refusing, _ := startFleet(t, 1, "refused", 0)
	silent, _ := startFleet(t, 1, "silent", 0)
	healthy, _ := startFleet(t, 1, "")
	for _, check := range []struct{ fault, origin string }{
		{"silent", refusing.origins[0]}, {"refused", silent.origins[0]},
		{"refused", healthy.origins[0]}, {"silent", healthy.origins[0]},
	} {
		if err := probeOne(check.fault, strings.TrimPrefix(check.origin, "https://")); err == nil {
			t.Errorf("the probe took %s for a %s port", check.origin, check.fault)
		}
	}
}

func TestFleetSeesAPingOnlyWhereOneArrives(t *testing.T) {
	fleet, roots := startFleet(t, 2, "")
	callFleet(t, fleet.origins[0], roots, 1, 0)
	callFleet(t, fleet.origins[1], roots, 2, 20*time.Millisecond)
	now := monotonic()
	fleet.Schedule(Schedule{now, now, now + uint64(time.Minute)})
	deadline := time.Now().Add(5 * time.Second)
	pinged := fleet.servers[1].conns[0]
	for !pinged.ReadInWindow.Load() {
		if time.Now().After(deadline) {
			t.Fatal("the pinged connection received nothing in the window")
		}
		time.Sleep(time.Millisecond)
	}
	if fleet.servers[0].conns[0].ReadInWindow.Load() {
		t.Error("the connection without pings received bytes in the window")
	}
}

// testHost is a connect-go host of the subscriber's protocol: hello, then
// what confirm and end put on each stream.
type testHost struct {
	pattern *Pattern
	mu      sync.Mutex
	streams map[uint64]chan uint64
	seen    []uint64
	dropped sync.WaitGroup
}

func (h *testHost) stream(ctx context.Context, request *connect.Request[pb.Message], out *connect.ServerStream[pb.Message]) error {
	id, _ := strconv.ParseUint(request.Header().Get(callHeader), 10, 64)
	pushes := make(chan uint64, 4)
	h.mu.Lock()
	h.streams[id] = pushes
	h.seen = append(h.seen, id)
	h.mu.Unlock()
	if err := out.Send(&pb.Message{Payload: h.pattern.Fill(nil, 0, uint32(id)-1)}); err != nil {
		return err
	}
	for {
		select {
		case push, open := <-pushes:
			if !open {
				return nil
			}
			if err := out.Send(&pb.Message{Payload: h.pattern.Fill(nil, push, 0)}); err != nil {
				return err
			}
		case <-ctx.Done():
			h.mu.Lock()
			delete(h.streams, id)
			h.mu.Unlock()
			h.dropped.Done()
			return ctx.Err()
		}
	}
}

func (h *testHost) unary(_ context.Context, request *connect.Request[pb.Message]) (*connect.Response[pb.Message], error) {
	id, _ := strconv.ParseUint(request.Header().Get(callHeader), 10, 64)
	if request.Header().Get(controlHeader) == "confirm" {
		h.dropped.Wait()
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	for stream, pushes := range h.streams {
		if request.Header().Get(controlHeader) == "confirm" {
			pushes <- id >> 32
		} else {
			close(pushes)
			delete(h.streams, stream)
		}
	}
	return connect.NewResponse(request.Msg), nil
}

// end finishes one stream as a handler that returns does.
func (h *testHost) end(id uint64) {
	h.mu.Lock()
	defer h.mu.Unlock()
	close(h.streams[id])
	delete(h.streams, id)
}

// connectFleet connects a subscriber's first generation to a testHost.
func connectFleet(t *testing.T, clients int) (*testHost, *Subscriber) {
	t.Helper()
	ca, cert, key := certificates(t)
	pattern, _ := NewPattern(64)
	host := &testHost{pattern: pattern, streams: map[uint64]chan uint64{}}
	host.dropped.Add(clients)
	mux := http.NewServeMux()
	mux.Handle(serverStreamPath, connect.NewServerStreamHandler(serverStreamPath, host.stream))
	mux.Handle(unaryPath, connect.NewUnaryHandler(unaryPath, host.unary))
	certificate, err := tls.LoadX509KeyPair(cert, key)
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewUnstartedServer(mux)
	server.EnableHTTP2 = true
	server.TLS = &tls.Config{Certificates: []tls.Certificate{certificate}}
	server.StartTLS()
	t.Cleanup(server.Close)
	subscriber, err := NewSubscriber(SubscribeConfig{
		Origin: server.URL, Servers: clients, Workload: "reconnect", Payload: 64, Work: t.TempDir(), CAFile: ca,
	})
	if err != nil {
		t.Fatal(err)
	}
	// The server's Close waits for open streams, also after a failed test.
	t.Cleanup(subscriber.End)
	if _, _, err := subscriber.Connect(); err != nil {
		t.Fatal(err)
	}
	return host, subscriber
}

func TestAStreamTheHostEndsUnaskedFailsTheRun(t *testing.T) {
	host, subscriber := connectFleet(t, 3)
	// A reconnect that drops the stream after its end must not excuse it.
	ended := subscriber.waves[0].streams[1]
	ended.mu.Lock()
	ended.dropped = true
	ended.mu.Unlock()
	host.end(1<<32 | 2)
	select {
	case <-subscriber.failed:
	case <-time.After(5 * time.Second):
		t.Fatal("the subscriber took the end for a success")
	}
	if !strings.HasPrefix(subscriber.failure, "client 1 (generation 1): the host ended the stream before") {
		t.Errorf("failure %q", subscriber.failure)
	}
}

func TestAReconnectReleasesTheOldTransports(t *testing.T) {
	_, subscriber := connectFleet(t, 2)
	old := []weak.Pointer[http.Transport]{}
	for _, stream := range subscriber.waves[0].streams {
		stream.mu.Lock()
		old = append(old, weak.Make(stream.transport))
		stream.mu.Unlock()
	}
	if !subscriber.Cycle() {
		t.Fatalf("the cycle was not confirmed: %s", subscriber.failure)
	}
	deadline := time.Now().Add(5 * time.Second)
	for client, transport := range old {
		// The connection's goroutines hold the transport until they have ended.
		for runtime.GC(); transport.Value() != nil; runtime.GC() {
			if time.Now().After(deadline) {
				t.Fatalf("client %d's old transport is still reachable", client)
			}
		}
	}
}

func TestReconnectClosesAndReopensEveryStream(t *testing.T) {
	const clients = 5
	host, subscriber := connectFleet(t, clients)
	if !subscriber.Cycle() {
		t.Fatalf("the cycle was not confirmed: %s", subscriber.failure)
	}
	gauges := subscriber.Gauges()
	for _, gauge := range []string{"clients", "streams"} {
		if gauges[gauge] != clients {
			t.Errorf("%v %s after the reconnect, expected %d", gauges[gauge], gauge, clients)
		}
	}
	if gauges["open_connections"] != int64(clients) {
		t.Errorf("%v open connections after the reconnect", gauges["open_connections"])
	}
	subscriber.End()
	receipts, err := subscriber.Write()
	if err != nil || subscriber.failure != "" {
		t.Fatal(err, subscriber.failure)
	}
	if len(host.seen) != 2*clients || len(receipts) != clients {
		t.Errorf("%d streams and %d receipts", len(host.seen), len(receipts))
	}
	for index, wave := range subscriber.waves {
		for _, stream := range wave.streams {
			if len(stream.dialed) != 1 || stream.hello == 0 || stream.ended != (index == 1) || stream.dropped != (index == 0) {
				t.Errorf("client %d generation %d: dialed %d, hello %d, ended %v, dropped %v", stream.client,
					stream.generation, len(stream.dialed), stream.hello, stream.ended, stream.dropped)
			}
		}
	}
	last := subscriber.cycles[0]
	if last.Generation != 2 || last.Start > last.Connected || last.Connected > last.End {
		t.Errorf("cycle %+v", last)
	}
	if info, err := os.Stat(filepath.Join(subscriber.config.Work, "client.receipts")); err != nil || info.Size() != 24*clients {
		t.Errorf("receipts file: %v, %v", info, err)
	}
}
