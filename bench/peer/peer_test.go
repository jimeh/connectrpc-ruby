package main

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/binary"
	"encoding/pem"
	"fmt"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"connectrpc.com/connect"
	pb "github.com/jimeh/connectrpc-ruby/interop/grpc/gen"
	"google.golang.org/protobuf/proto"
)

// certificates writes a CA and a 127.0.0.1 server certificate, as the
// supervisor generates for TLS runs.
func certificates(t *testing.T) (string, string, string) {
	t.Helper()
	directory := t.TempDir()
	caKey, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	ca := &x509.Certificate{
		SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "bench CA"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
		IsCA: true, BasicConstraintsValid: true, KeyUsage: x509.KeyUsageCertSign,
	}
	caDER, err := x509.CreateCertificate(rand.Reader, ca, ca, &caKey.PublicKey, caKey)
	if err != nil {
		t.Fatal(err)
	}
	serverKey, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	leaf := &x509.Certificate{
		SerialNumber: big.NewInt(2), Subject: pkix.Name{CommonName: "127.0.0.1"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
		IPAddresses: []net.IP{net.ParseIP("127.0.0.1")}, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		KeyUsage: x509.KeyUsageDigitalSignature,
	}
	caCertificate, _ := x509.ParseCertificate(caDER)
	leafDER, err := x509.CreateCertificate(rand.Reader, leaf, caCertificate, &serverKey.PublicKey, caKey)
	if err != nil {
		t.Fatal(err)
	}
	keyDER, _ := x509.MarshalECPrivateKey(serverKey)
	write := func(name, kind string, der []byte) string {
		path := filepath.Join(directory, name)
		if err := os.WriteFile(path, pem.EncodeToMemory(&pem.Block{Type: kind, Bytes: der}), 0o600); err != nil {
			t.Fatal(err)
		}
		return path
	}
	return write("ca.pem", "CERTIFICATE", caDER), write("server.pem", "CERTIFICATE", leafDER),
		write("server.key", "EC PRIVATE KEY", keyDER)
}

type topology struct {
	protocol, http string
	tls            bool
}

func (topology topology) String() string {
	security := "plaintext"
	if topology.tls {
		security = "tls"
	}
	return fmt.Sprintf("%s-http%s-%s", topology.protocol, topology.http, security)
}

type runResult struct {
	record  map[string]any
	calls   []CallRecord
	ledger  []LedgerEntry
	conns   []map[string]any
	dials   []dialRecord
	server  *Server
	windows Schedule
}

// runPair drives a real server with the real driver for a short schedule.
func runPair(t *testing.T, top topology, connections string, concurrency int, plant string, driverPlant ...string) runResult {
	t.Helper()
	ca, cert, key := certificates(t)
	directory := t.TempDir()
	server, err := StartServer(ServeConfig{
		Protocol: top.protocol, TLS: top.tls, CertFile: cert, KeyFile: key,
		LedgerPath: filepath.Join(directory, "ledger.bin"), Plant: plant,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()
	driver, err := NewDriver(LoadConfig{
		Origin: server.Origin(), Protocol: top.protocol, HTTP: top.http, TLS: top.tls, CAFile: ca,
		Connections: connections, Concurrency: concurrency, Payload: 64, CallTimeoutS: 5,
		RecordsPath: filepath.Join(directory, "calls.bin"), Plant: strings.Join(driverPlant, ""),
	})
	if err != nil {
		t.Fatal(err)
	}
	now := monotonic()
	schedule := Schedule{WarmupStart: now + 20e6, WindowStart: now + 120e6, WindowEnd: now + 320e6}
	meter := NewMeter(schedule, driver.Gauges)
	go meter.Run()
	record := driver.Run(schedule, meter)
	return runResult{
		record: record, calls: readCalls(t, filepath.Join(directory, "calls.bin")), ledger: server.Ledger(),
		conns: server.Connections(), dials: driver.Dials(), server: server, windows: schedule,
	}
}

func readCalls(t *testing.T, path string) []CallRecord {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if len(data)%40 != 0 {
		t.Fatalf("call file holds %d bytes, not whole 40-byte records", len(data))
	}
	calls := make([]CallRecord, 0, len(data)/40)
	for offset := 0; offset < len(data); offset += 40 {
		chunk := data[offset:]
		calls = append(calls, CallRecord{
			CallID: binary.LittleEndian.Uint64(chunk), Intended: binary.LittleEndian.Uint64(chunk[8:]),
			Start: binary.LittleEndian.Uint64(chunk[16:]), End: binary.LittleEndian.Uint64(chunk[24:]),
			Port: binary.LittleEndian.Uint32(chunk[32:]), Outcome: binary.LittleEndian.Uint32(chunk[36:]),
		})
	}
	return calls
}

// checkAssignment pairs every call with its connection three ways: the
// ledger's connection id for the call id, the server's accepted remote port,
// and the driver's dial record and GotConn local port.
func checkAssignment(t *testing.T, result runResult, expectedHTTP int) map[uint64]int {
	t.Helper()
	if failure, ok := result.record["failure"]; ok {
		t.Fatalf("run failed: %v", failure)
	}
	if len(result.conns) != len(result.dials) {
		t.Fatalf("server accepted %d connections, driver dialed %d", len(result.conns), len(result.dials))
	}
	byID := map[uint64]map[string]any{}
	accepted := map[int]bool{}
	for _, conn := range result.conns {
		byID[conn["id"].(uint64)] = conn
		accepted[conn["remote_port"].(int)] = true
	}
	for _, dial := range result.dials {
		if !accepted[dial.Port] {
			t.Errorf("dial from port %d has no accepted connection", dial.Port)
		}
	}
	ledger := map[uint64]LedgerEntry{}
	for _, entry := range result.ledger {
		ledger[entry.CallID] = entry
	}
	perConn := map[uint64]int{}
	for _, call := range result.calls {
		entry, ok := ledger[call.CallID]
		if !ok {
			t.Fatalf("call %d has no ledger entry", call.CallID)
		}
		conn := byID[entry.ConnID]
		if conn == nil {
			t.Fatalf("call %d reached the server without a connection record", call.CallID)
		}
		if conn["remote_port"].(int) != int(call.Port) {
			t.Errorf("call %d: server connection port %v, client port %d", call.CallID, conn["remote_port"], call.Port)
		}
		if int(entry.HTTP) != expectedHTTP || entry.ReqEncoding != encodingNone || entry.Encoding != encodingNone {
			t.Errorf("call %d: HTTP/%d encodings %d/%d", call.CallID, entry.HTTP, entry.ReqEncoding, entry.Encoding)
		}
		perConn[entry.ConnID]++
	}
	if len(ledger) != len(result.calls) {
		t.Errorf("ledger holds %d calls, driver made %d", len(ledger), len(result.calls))
	}
	for id, count := range perConn {
		if uint64(count) != byID[id]["calls"].(uint64) {
			t.Errorf("connection %d carried %d calls by ledger, %v by its counter", id, count, byID[id]["calls"])
		}
	}
	return map[uint64]int{0: len(result.conns)}
}

var topologies = []topology{
	{"connect", "1.1", false}, {"connect", "2", false}, {"connect", "1.1", true}, {"connect", "2", true},
	{"grpc", "2", false}, {"grpc", "2", true},
	{"grpc_web", "1.1", false}, {"grpc_web", "2", false}, {"grpc_web", "2", true},
}

func httpMajor(top topology) int {
	if top.http == "1.1" {
		return 1
	}
	return 2
}

func TestPooledConnectionsAreCountedAndAssigned(t *testing.T) {
	for _, top := range topologies {
		t.Run(top.String(), func(t *testing.T) {
			// One worker opens exactly one connection, and four workers share
			// one HTTP/2 connection. Four HTTP/1.1 workers open at least four:
			// net/http keeps a dial it started for a request that an idle
			// connection served first, so only the totals must agree.
			for _, concurrency := range []int{1, 4} {
				result := runPair(t, top, "pooled", concurrency, "")
				counts := checkAssignment(t, result, httpMajor(top))
				if top.http == "1.1" && concurrency > 1 {
					if counts[0] < concurrency {
						t.Errorf("concurrency %d opened %d connections", concurrency, counts[0])
					}
				} else if counts[0] != 1 {
					t.Errorf("concurrency %d opened %d connections, expected 1", concurrency, counts[0])
				}
				if len(result.calls) < concurrency {
					t.Errorf("only %d calls", len(result.calls))
				}
			}
		})
	}
}

func TestPerCallConnectionsCarryExactlyTheirCall(t *testing.T) {
	for _, top := range topologies {
		t.Run(top.String(), func(t *testing.T) {
			result := runPair(t, top, "per_call", 2, "")
			counts := checkAssignment(t, result, httpMajor(top))
			if counts[0] != len(result.calls) {
				t.Fatalf("%d calls opened %d connections", len(result.calls), counts[0])
			}
			for _, conn := range result.conns {
				if conn["calls"].(uint64) != 1 {
					t.Errorf("connection %v carried %v calls", conn["id"], conn["calls"])
				}
			}
			// Each dial names the call whose transport dialed it, and that
			// call's GotConn port is the dial's port.
			ports := map[uint64]uint32{}
			for _, call := range result.calls {
				ports[call.CallID] = call.Port
			}
			for _, dial := range result.dials {
				port, ok := ports[dial.Call]
				if !ok || int(port) != dial.Port {
					t.Errorf("dial %d names call %d (port %d), which used port %d", dial.ID, dial.Call, dial.Port, port)
				}
			}
		})
	}
}

func TestPooledDialsNameNoCallAndOpenConnectionsAreCounted(t *testing.T) {
	result := runPair(t, topology{"connect", "2", false}, "pooled", 2, "")
	checkAssignment(t, result, 2)
	for _, dial := range result.dials {
		if dial.Call != 0 {
			t.Errorf("pooled dial %d names call %d", dial.ID, dial.Call)
		}
	}
	// The pooled transport keeps its one connection open, so a sample taken
	// after the first call ended, and so after the dial, counts it.
	// TestOpenConnectionGaugeFollowsADialAndItsClose drives the gauge itself.
	samples := result.record["samples"].([]map[string]any)
	if len(samples) == 0 {
		t.Fatal("the meter took no samples")
	}
	dialed := result.calls[0].End
	for _, call := range result.calls {
		dialed = min(dialed, call.End)
	}
	for _, sample := range samples {
		if at := sample["at"].(uint64); at > dialed && sample["open_connections"].(int64) != 1 {
			t.Errorf("sample %v counts %v open connections, expected 1", at, sample["open_connections"])
		}
	}
}

// closeSignal reports a connection's Close, after the wrapped Close returns.
type closeSignal struct {
	net.Conn
	closed chan<- struct{}
}

func (c closeSignal) Close() error {
	err := c.Conn.Close()
	c.closed <- struct{}{}
	return err
}

// The open-connections gauge counts a connection from its dial to its first
// Close: a completed call proves the dial, and the transport's own Close of
// the idle connection is observed before the gauge must read zero.
func TestOpenConnectionGaugeFollowsADialAndItsClose(t *testing.T) {
	for _, version := range []string{"1.1", "2"} {
		t.Run("HTTP/"+version, func(t *testing.T) {
			server, err := StartServer(ServeConfig{Protocol: "connect"})
			if err != nil {
				t.Fatal(err)
			}
			defer server.Close()
			driver, err := NewDriver(LoadConfig{
				Origin: server.Origin(), Protocol: "connect", HTTP: version, Connections: "per_call", Concurrency: 1,
				Payload: 64, CallTimeoutS: 5,
			})
			if err != nil {
				t.Fatal(err)
			}
			open := func() int64 { return driver.Gauges()["open_connections"].(int64) }
			if got := open(); got != 0 {
				t.Fatalf("gauge is %d before any dial, expected 0", got)
			}
			const id = 1
			transport := driver.newTransport(id)
			dial := transport.DialContext
			// Buffered past any repeated Close, so a Close never blocks.
			closed := make(chan struct{}, 8)
			var conn net.Conn
			transport.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
				dialed, err := dial(ctx, network, address)
				if err != nil {
					return nil, err
				}
				conn = closeSignal{dialed, closed}
				return conn, nil
			}
			buffer := make([]byte, 64)
			if _, err := driver.call(id, driver.pattern.Fill(buffer, id, 0), driver.newClient(transport)); err != nil {
				t.Fatal(err)
			}
			if got := open(); got != 1 || len(driver.Dials()) != 1 {
				t.Fatalf("gauge is %d after %d dial(s), expected 1 after 1", got, len(driver.Dials()))
			}
			// An HTTP/1.1 connection returns to the pool just after its call
			// ends, so the close is asked for until it is seen.
			deadline := time.After(5 * time.Second)
			for waiting := true; waiting; {
				transport.CloseIdleConnections()
				select {
				case <-closed:
					waiting = false
				case <-deadline:
					t.Fatalf("the transport did not close its idle connection; gauge is %d", open())
				case <-time.After(time.Millisecond):
				}
			}
			if got := open(); got != 0 {
				t.Fatalf("gauge is %d after the connection closed, expected 0", got)
			}
			// A repeated Close must not count twice.
			_ = conn.Close()
			if got := open(); got != 0 {
				t.Fatalf("gauge is %d after a second Close, expected 0", got)
			}
		})
	}
}

// An HTTP/1.1 pool dials at most one connection per worker. net/http races
// a new dial against a connection being returned, so an uncapped pool can
// end its warm-up with a spare connection that first carries a call in the
// window and fails the full-reuse rule. The race is timing-dependent, so the
// test repeats the startup that provokes it.
func TestHTTP1PoolDialsAtMostOneConnectionPerWorker(t *testing.T) {
	for attempt := 1; attempt <= 12; attempt++ {
		result := runPair(t, topology{"connect", "1.1", false}, "pooled", 8, "")
		if failure, ok := result.record["failure"]; ok {
			t.Fatalf("attempt %d: run failed: %v", attempt, failure)
		}
		if len(result.dials) > 8 {
			t.Fatalf("attempt %d: 8 workers dialed %d connections", attempt, len(result.dials))
		}
	}
}

func TestWindowCountsOnlyCallsInsideTheBoundaries(t *testing.T) {
	result := runPair(t, topology{"connect", "2", false}, "pooled", 2, "")
	var inside uint64
	for _, call := range result.calls {
		if result.windows.InWindow(call.End) {
			inside++
		}
	}
	if completed := result.record["completed"].(uint64); completed != inside || inside == 0 {
		t.Errorf("driver counted %d window calls, records show %d", completed, inside)
	}
	before, after := 0, 0
	for _, call := range result.calls {
		switch result.windows.Phase(call.End) {
		case phaseWarmup:
			before++
		case phaseAfter:
			after++
		}
	}
	if before == 0 || after == 0 {
		t.Errorf("expected calls on both sides of the window, got %d before and %d after", before, after)
	}
	// The server counts by its own done times on the same boundaries.
	served := countDone(result.ledger, result.windows.WindowStart, result.windows.WindowEnd)
	if served == 0 || served > inside+2 || inside > served+2 {
		t.Errorf("server counted %d window requests, driver %d", served, inside)
	}
	if got := countDone(result.ledger, 0, 1); got != 0 {
		t.Errorf("an empty window counted %d requests", got)
	}
	// CPU per call divides by the calls completed inside the resource
	// interval the meter's reads span, not inside the nominal window.
	interval := result.record["resource_interval"].(map[string]any)
	from, to := interval["start"].(uint64), interval["end"].(uint64)
	var between uint64
	for _, call := range result.calls {
		if call.Outcome == callCompleted && call.End >= from && call.End < to {
			between++
		}
	}
	if got := interval["completed"].(uint64); got != between || between == 0 {
		t.Errorf("resource interval counted %d calls, records show %d in [%d, %d)", got, between, from, to)
	}
}

// ---------- planted failures ----------

func expectFailure(t *testing.T, record map[string]any, fragment string) {
	t.Helper()
	failure, ok := record["failure"].(map[string]any)
	if !ok {
		t.Fatalf("expected a failure containing %q, the run passed", fragment)
	}
	if message := failure["message"].(string); !strings.Contains(message, fragment) {
		t.Fatalf("failure %q does not mention %q", message, fragment)
	}
}

func TestPlantedServerFailuresFailTheRun(t *testing.T) {
	for _, protocol := range []string{"connect", "grpc"} {
		top := topology{protocol, "2", false}
		expectFailure(t, runPair(t, top, "pooled", 1, "corrupt").record, "payload byte")
		expectFailure(t, runPair(t, top, "pooled", 1, "status").record, "call failed")
		// The restored control passes.
		checkAssignment(t, runPair(t, top, "pooled", 1, ""), 2)
	}
}

func TestDriverPlantsFailTheRun(t *testing.T) {
	for _, protocol := range []string{"connect", "grpc", "grpc_web"} {
		top := topology{protocol, "2", false}
		// The server's request check rejects a same-length corruption.
		result := runPair(t, top, "pooled", 1, "", "corrupt_request")
		expectFailure(t, result.record, "call failed")
		if len(result.ledger) == 0 || result.ledger[0].Outcome != ledgerBadInput {
			t.Errorf("%s: the server did not record the corrupt request as bad input: %v", protocol, result.ledger)
		}
		// The driver's own outgoing-request check fails a gzip request, and
		// the server's ledger records the encoding it received.
		result = runPair(t, top, "pooled", 1, "", "gzip_request")
		expectFailure(t, result.record, `request encoding "gzip"`)
		if len(result.ledger) == 0 || result.ledger[0].ReqEncoding != encodingGzip {
			t.Errorf("%s: the server ledger does not record a gzip request: %v", protocol, result.ledger)
		}
	}
	if _, err := NewDriver(LoadConfig{Protocol: "connect", Connections: "pooled", Concurrency: 1, Payload: 64,
		Plant: "nonsense"}); err == nil {
		t.Error("an unknown driver plant was accepted")
	}
}

// rawDriver drives a hand-written handler that breaks the protocol.
func rawDriver(t *testing.T, protocol string, handler http.HandlerFunc) map[string]any {
	t.Helper()
	server := httptest.NewUnstartedServer(handler)
	server.EnableHTTP2 = true
	protocols := new(http.Protocols)
	protocols.SetHTTP1(true)
	protocols.SetUnencryptedHTTP2(true)
	server.Config.Protocols = protocols
	server.Start()
	defer server.Close()
	driver, err := NewDriver(LoadConfig{
		Origin: server.URL, Protocol: protocol, HTTP: "2", Connections: "pooled", Concurrency: 1, Payload: 64,
		CallTimeoutS: 5, RecordsPath: filepath.Join(t.TempDir(), "calls.bin"),
	})
	if err != nil {
		t.Fatal(err)
	}
	now := monotonic()
	schedule := Schedule{now + 10e6, now + 20e6, now + 60e6}
	meter := NewMeter(schedule, driver.Gauges)
	go meter.Run()
	return driver.Run(schedule, meter)
}

func echo(t *testing.T, request *http.Request, grpcFraming bool) []byte {
	t.Helper()
	body := new(bytes.Buffer)
	_, _ = body.ReadFrom(request.Body)
	data := body.Bytes()
	if grpcFraming {
		data = data[5:]
	}
	in := &pb.Message{}
	if err := proto.Unmarshal(data, in); err != nil {
		t.Error(err)
	}
	out, _ := proto.Marshal(in)
	return out
}

func TestUnexpectedGzipFailsTheRun(t *testing.T) {
	record := rawDriver(t, "connect", func(writer http.ResponseWriter, request *http.Request) {
		message := echo(t, request, false)
		compressed := new(bytes.Buffer)
		zipper := gzip.NewWriter(compressed)
		_, _ = zipper.Write(message)
		_ = zipper.Close()
		writer.Header().Set("Content-Type", "application/proto")
		writer.Header().Set("Content-Encoding", "gzip")
		_, _ = writer.Write(compressed.Bytes())
	})
	expectFailure(t, record, "gzip")
	// connect-go already rejects the encoding it was told not to accept; the
	// driver's own wire check also fails a decoded response that arrived
	// gzipped or on the wrong HTTP version.
	driver, err := NewDriver(LoadConfig{Protocol: "connect", HTTP: "2", Connections: "per_call", Concurrency: 1, Payload: 64})
	if err != nil {
		t.Fatal(err)
	}
	response := connect.NewResponse(&pb.Message{Payload: driver.pattern.Fill(nil, 9, 0)})
	if err := driver.check(9, &callInfo{proto: 2}, response, nil); err != nil {
		t.Fatalf("restored control: %v", err)
	}
	if err := driver.check(9, &callInfo{proto: 2, encoding: "gzip"}, response, nil); err == nil ||
		!strings.Contains(err.Error(), "response encoding") {
		t.Errorf("a gzip response passed the wire check: %v", err)
	}
	if err := driver.check(9, &callInfo{proto: 1}, response, nil); err == nil {
		t.Error("an HTTP/1.1 response passed an HTTP/2 scenario")
	}
}

func TestMissingGRPCStatusFailsTheRun(t *testing.T) {
	frame := func(message []byte) []byte {
		header := make([]byte, 5)
		binary.BigEndian.PutUint32(header[1:], uint32(len(message)))
		return append(header, message...)
	}
	record := rawDriver(t, "grpc", func(writer http.ResponseWriter, request *http.Request) {
		writer.Header().Set("Content-Type", "application/grpc")
		_, _ = writer.Write(frame(echo(t, request, true)))
	})
	expectFailure(t, record, "call failed")
	// The restored control: the same handler with grpc-status 0 passes.
	record = rawDriver(t, "grpc", func(writer http.ResponseWriter, request *http.Request) {
		writer.Header().Set("Content-Type", "application/grpc")
		writer.Header().Set("Trailer", "Grpc-Status")
		_, _ = writer.Write(frame(echo(t, request, true)))
		writer.Header().Set("Grpc-Status", "0")
	})
	if failure, ok := record["failure"]; ok {
		t.Fatalf("restored control failed: %v", failure)
	}
}

// webFrame is one gRPC-Web body frame: a flag byte, a big-endian length and
// the data; flag 0x80 marks the trailer frame.
func webFrame(flag byte, data []byte) []byte {
	header := make([]byte, 5)
	header[0] = flag
	binary.BigEndian.PutUint32(header[1:], uint32(len(data)))
	return append(header, data...)
}

func TestGRPCWebSuccessNeedsAZeroStatusTrailerFrame(t *testing.T) {
	handler := func(trailer string) http.HandlerFunc {
		return func(writer http.ResponseWriter, request *http.Request) {
			writer.Header().Set("Content-Type", grpcWebMedia)
			body := webFrame(0, echo(t, request, true))
			if trailer != "" {
				body = append(body, webFrame(0x80, []byte(trailer))...)
			}
			_, _ = writer.Write(body)
		}
	}
	if record := rawDriver(t, "grpc_web", handler("grpc-status: 0\r\n")); record["failure"] != nil {
		t.Fatalf("a valid trailer frame failed: %v", record["failure"])
	}
	expectFailure(t, rawDriver(t, "grpc_web", handler("")), "call failed")
	expectFailure(t, rawDriver(t, "grpc_web", handler("grpc-status: 13\r\ngrpc-message: boom\r\n")), "call failed")
	// The driver also requires the binary gRPC-Web media type.
	driver, err := NewDriver(LoadConfig{Protocol: "grpc_web", HTTP: "2", Connections: "per_call", Concurrency: 1,
		Payload: 64})
	if err != nil {
		t.Fatal(err)
	}
	response := connect.NewResponse(&pb.Message{Payload: driver.pattern.Fill(nil, 3, 0)})
	if err := driver.check(3, &callInfo{proto: 2, contentType: grpcWebMedia}, response, nil); err != nil {
		t.Fatalf("restored control: %v", err)
	}
	if err := driver.check(3, &callInfo{proto: 2, contentType: "application/grpc-web-text"}, response, nil); err == nil ||
		!strings.Contains(err.Error(), "content type") {
		t.Errorf("a gRPC-Web text response passed: %v", err)
	}
}

func TestPayloadChecksCompareContentAndStreamLength(t *testing.T) {
	pattern, _ := NewPattern(1024)
	good := pattern.Fill(nil, 7, 0)
	if err := pattern.Check(7, 0, good); err != nil {
		t.Fatalf("restored control: %v", err)
	}
	corrupt := append([]byte(nil), good...)
	corrupt[600] ^= 1
	if err := pattern.Check(7, 0, corrupt); err == nil || !strings.Contains(err.Error(), "byte 600") {
		t.Errorf("same-length corruption passed: %v", err)
	}
	if err := pattern.Check(8, 0, good); err == nil {
		t.Error("a payload for another call passed")
	}
	stream := [][]byte{pattern.Fill(nil, 7, 0), pattern.Fill(nil, 7, 1), pattern.Fill(nil, 7, 2)}
	if err := pattern.CheckStream(7, 3, stream); err != nil {
		t.Fatalf("restored stream control: %v", err)
	}
	if err := pattern.CheckStream(7, 3, stream[:2]); err == nil || !strings.Contains(err.Error(), "2 messages") {
		t.Errorf("short stream passed: %v", err)
	}
}

// ---------- the ledger keeps requests that never completed ----------

// rawClient calls a real server over h2c without the driver, so a test
// controls each call's lifetime.
func rawClient(protocol, origin string) *connect.Client[pb.Message, pb.Message] {
	protocols := new(http.Protocols)
	protocols.SetUnencryptedHTTP2(true)
	options := []connect.ClientOption{}
	if protocol == "grpc" {
		options = append(options, connect.WithGRPC())
	}
	httpClient := &http.Client{Transport: &http.Transport{Protocols: protocols, DisableCompression: true}}
	return connect.NewClient[pb.Message, pb.Message](httpClient, origin+unaryPath, options...)
}

// startCall sends call id from a goroutine and returns its result channel.
func startCall(ctx context.Context, client *connect.Client[pb.Message, pb.Message], id uint64) <-chan error {
	pattern, _ := NewPattern(64)
	request := connect.NewRequest(&pb.Message{Payload: pattern.Fill(nil, id, 0)})
	request.Header().Set(callHeader, strconv.FormatUint(id, 10))
	request.Header().Set(sizeHeader, "64")
	result := make(chan error, 1)
	go func() {
		_, err := client.CallUnary(ctx, request)
		result <- err
	}()
	return result
}

// awaitInflight polls the server's in-flight gauge until it reaches count,
// for at most 5 s.
func awaitInflight(t *testing.T, server *Server, count int64) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for server.inflight.Load() != count {
		if time.Now().After(deadline) {
			t.Fatalf("the server has %d calls in flight, expected %d", server.inflight.Load(), count)
		}
		time.Sleep(time.Millisecond)
	}
}

func entryFor(t *testing.T, ledger []LedgerEntry, id uint64) LedgerEntry {
	t.Helper()
	var found []LedgerEntry
	for _, entry := range ledger {
		if entry.CallID == id {
			found = append(found, entry)
		}
	}
	if len(found) != 1 {
		t.Fatalf("call %d has %d ledger entries in %v", id, len(found), ledger)
	}
	return found[0]
}

func TestLedgerKeepsRequestsThatNeverCompleted(t *testing.T) {
	for _, protocol := range []string{"connect", "grpc"} {
		t.Run(protocol, func(t *testing.T) {
			// Every response is held far longer than the test runs, so no call
			// completes: one the client abandons, one still waiting at finish.
			server, err := StartServer(ServeConfig{Protocol: protocol, ResponseDelayMS: 60_000})
			if err != nil {
				t.Fatal(err)
			}
			defer server.Close()
			client := rawClient(protocol, server.Origin())
			abandon, cancel := context.WithCancel(context.Background())
			abandoned := startCall(abandon, client, 1)
			waiting := startCall(context.Background(), client, 2)
			awaitInflight(t, server, 2)
			cancel()
			if err := <-abandoned; err == nil {
				t.Fatal("the abandoned call succeeded")
			}
			// The abandoned handler ends within the drain; the waiting one
			// cannot, so the drain runs out and its entry stays unfinished.
			ledger, connections, drained := server.Finish(500 * time.Millisecond)
			if drained {
				t.Error("the drain reported every handler ended while call 2 was held")
			}
			first, second := entryFor(t, ledger, 1), entryFor(t, ledger, 2)
			if first.Outcome != ledgerCanceled {
				t.Errorf("the abandoned call's outcome is %d, expected canceled (%d)", first.Outcome, ledgerCanceled)
			}
			if second.Outcome != ledgerUnfinished {
				t.Errorf("the waiting call's outcome is %d, expected unfinished (%d)", second.Outcome, ledgerUnfinished)
			}
			// The two calls may dial concurrently; each connection's count
			// still matches the entries that name it.
			perConn := map[uint64]uint64{first.ConnID: 0, second.ConnID: 0}
			for _, entry := range ledger {
				perConn[entry.ConnID]++
			}
			seen := 0
			for _, conn := range connections {
				id := conn["id"].(uint64)
				if count, ok := perConn[id]; ok {
					seen++
					if conn["calls"].(uint64) != count {
						t.Errorf("connection %d counts %v calls, the ledger names it %d times", id, conn["calls"], count)
					}
				}
			}
			if first.ConnID == 0 || second.ConnID == 0 || seen != len(perConn) {
				t.Errorf("entries on connections %d and %d; connection records %v", first.ConnID, second.ConnID, connections)
			}
			server.Close()
			<-waiting
		})
	}
}
