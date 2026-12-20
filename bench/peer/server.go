package main

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net"
	"net/http"
	"os"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	"connectrpc.com/connect"
	pb "github.com/jimeh/connectrpc-ruby/interop/grpc/gen"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/peer"
	"google.golang.org/grpc/stats"
	"google.golang.org/grpc/status"
)

const (
	unaryPath = "/connectrpc.grpcinterop.v1.Peer/Unary"
	// Request headers every bench call carries: its unique call id and the
	// payload size the scenario defines.
	callHeader = "Bench-Call"
	sizeHeader = "Bench-Size"
)

// ServeConfig selects one listener: connect-go for "connect" and "grpc_web"
// (HTTP/1.1 and HTTP/2, h2c in plaintext, ALPN over TLS; connect-go handlers
// serve gRPC-Web as well as Connect) or grpc-go for "grpc" (HTTP/2). Plant deliberately breaks
// responses for the Go tests: "corrupt" flips a payload byte and "status"
// fails every call. ResponseDelayMS holds each call before its response, so
// the "Concurrency is observed" demonstration keeps streams open at the
// server's limit; measured scenarios leave it zero. The ledger and the
// connection records go to files in the run's work directory, never into the
// record, since their size grows with the call count. DrainMS bounds how long
// finish waits for in-flight handlers (default 2 s).
type ServeConfig struct {
	Protocol        string `json:"protocol"`
	TLS             bool   `json:"tls"`
	CertFile        string `json:"cert_file"`
	KeyFile         string `json:"key_file"`
	MaxStreams      uint32 `json:"max_streams"`
	LedgerPath      string `json:"ledger_path"`
	ConnectionsPath string `json:"connections_path"`
	Plant           string `json:"plant"`
	ResponseDelayMS int    `json:"response_delay_ms"`
	DrainMS         int    `json:"drain_ms"`
	// Fleet makes the server note when it checked each request's message and
	// which connections received bytes in the window, and hold server streams
	// (fleet_server.go).
	Fleet bool `json:"-"`
}

// connRecord is one accepted socket, identified for its whole lifetime by its
// accept sequence; a later socket reusing the address gets a new record.
type connRecord struct {
	ID         uint64
	Accepted   uint64
	Closed     atomic.Uint64
	RemotePort int
	Calls      atomic.Uint64
	// ReadInWindow is kept only by a fleet's servers.
	ReadInWindow atomic.Bool
}

// trackingListener wraps the TCP listener below TLS, so connect-go (net/http)
// and grpc-go (which never reaches net/http's hooks) are counted the same way.
type trackingListener struct {
	net.Listener
	server *Server
}

type trackedConn struct {
	net.Conn
	record *connRecord
	server *Server
	once   sync.Once
}

func (l *trackingListener) Accept() (net.Conn, error) {
	conn, err := l.Listener.Accept()
	if err != nil {
		return nil, err
	}
	return l.server.track(conn), nil
}

func (c *trackedConn) Read(buffer []byte) (int, error) {
	count, err := c.Conn.Read(buffer)
	if window := c.server.window.Load(); window != nil && count > 0 && window.InWindow(monotonic()) {
		c.record.ReadInWindow.Store(true)
	}
	return count, err
}

func (c *trackedConn) Close() error {
	c.once.Do(func() { c.server.untrack(c) })
	return c.Conn.Close()
}

type Server struct {
	config   ServeConfig
	listener net.Listener
	pattern  map[int]*Pattern

	mu       sync.Mutex
	live     map[string]*connRecord
	conns    []*connRecord
	ledger   []LedgerEntry
	nextConn uint64

	inflight  atomic.Int64
	openConns atomic.Int64
	// streams counts the server streams a fleet's server holds.
	streams atomic.Int64
	// window is set only in a fleet, once its schedule is known.
	window atomic.Pointer[Schedule]

	http *http.Server
	grpc *grpc.Server
}

func (s *Server) track(conn net.Conn) net.Conn {
	port := 0
	if address, ok := conn.RemoteAddr().(*net.TCPAddr); ok {
		port = address.Port
	}
	s.mu.Lock()
	s.nextConn++
	record := &connRecord{ID: s.nextConn, Accepted: monotonic(), RemotePort: port}
	s.live[conn.RemoteAddr().String()] = record
	s.conns = append(s.conns, record)
	s.mu.Unlock()
	s.openConns.Add(1)
	return &trackedConn{Conn: conn, record: record, server: s}
}

func (s *Server) untrack(conn *trackedConn) {
	conn.record.Closed.Store(monotonic())
	s.mu.Lock()
	if s.live[conn.RemoteAddr().String()] == conn.record {
		delete(s.live, conn.RemoteAddr().String())
	}
	s.mu.Unlock()
	s.openConns.Add(-1)
}

func (s *Server) lookup(address string) *connRecord {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.live[address]
}

func (s *Server) patternFor(size int) (*Pattern, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if pattern, ok := s.pattern[size]; ok {
		return pattern, nil
	}
	pattern, err := NewPattern(size)
	if err == nil {
		s.pattern[size] = pattern
	}
	return pattern, err
}

// call holds one request's ledger entry while it runs. Its ledger slot is
// published when the request arrives and rewritten as the call progresses,
// so a request that never completes still has an entry.
type call struct {
	entry LedgerEntry
	conn  *connRecord
	slot  int
	done  bool
}

// begin records a request on receipt: its connection and HTTP version now,
// its call id when the header carries one. The caller publishes it once the
// request's wire encodings are known.
func (s *Server) begin(address string, httpMajor int, callID string) *call {
	s.inflight.Add(1)
	current := &call{entry: LedgerEntry{Received: monotonic(), HTTP: uint32(httpMajor)}, slot: -1}
	current.conn = s.lookup(address)
	if current.conn != nil {
		current.entry.ConnID = current.conn.ID
	}
	if id, err := strconv.ParseUint(callID, 10, 64); err == nil {
		current.entry.CallID = id
	}
	return current
}

// publish writes the call's current state into its ledger slot, appending
// the slot and counting the request on its connection the first time. A call
// that has not ended is published as unfinished.
func (s *Server) publish(current *call) {
	entry := current.entry
	if !current.done {
		entry.Outcome = ledgerUnfinished
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if current.slot >= 0 {
		s.ledger[current.slot] = entry
		return
	}
	current.slot = len(s.ledger)
	s.ledger = append(s.ledger, entry)
	if current.conn != nil {
		current.conn.Calls.Add(1)
	}
}

func (s *Server) end(current *call) {
	current.entry.Done = monotonic()
	if current.entry.Outcome == 0 {
		current.entry.Outcome = ledgerOK
	}
	current.done = true
	s.publish(current)
	s.inflight.Add(-1)
}

// respond checks the request payload against the pattern and echoes it. A
// response delay ends early when the client abandons the call.
func (s *Server) respond(ctx context.Context, current *call, sizeHeaderValue string, in *pb.Message) (*pb.Message, error) {
	size, err := strconv.Atoi(sizeHeaderValue)
	if err != nil {
		current.entry.Outcome = ledgerBadInput
		return nil, fmt.Errorf("request has no %s header", sizeHeader)
	}
	pattern, err := s.patternFor(size)
	if err == nil {
		err = pattern.Check(current.entry.CallID, 0, in.Payload)
	}
	if err != nil {
		current.entry.Outcome = ledgerBadInput
		return nil, fmt.Errorf("request payload check failed: %w", err)
	}
	if s.config.Fleet {
		current.entry.Checked = monotonic()
	}
	payload := in.Payload
	switch s.config.Plant {
	case "corrupt":
		payload = append([]byte(nil), payload...)
		payload[len(payload)-1] ^= 0xff
	case "status":
		current.entry.Outcome = ledgerError
		return nil, errors.New("planted failure")
	}
	if s.config.ResponseDelayMS > 0 {
		timer := time.NewTimer(time.Duration(s.config.ResponseDelayMS) * time.Millisecond)
		defer timer.Stop()
		select {
		case <-timer.C:
		case <-ctx.Done():
			current.entry.Outcome = ledgerCanceled
			return nil, ctx.Err()
		}
	}
	value := fmt.Sprintf("conn=%d;http=%d", current.entry.ConnID, current.entry.HTTP)
	return &pb.Message{Value: value, Payload: payload}, nil
}

// ---------- connect-go ----------

type callKey struct{}

// recordingWriter captures the response's status and encoding (Connect's
// Content-Encoding or gRPC-Web's Grpc-Encoding) as written to the wire.
type recordingWriter struct {
	http.ResponseWriter
	status  int
	written bool
	current *call
}

func (w *recordingWriter) WriteHeader(code int) {
	if !w.written {
		w.written = true
		w.status = code
		w.current.entry.Encoding = encodingCode(wireEncoding(w.Header()))
	}
	w.ResponseWriter.WriteHeader(code)
}

func (w *recordingWriter) Write(data []byte) (int, error) {
	if !w.written {
		w.WriteHeader(http.StatusOK)
	}
	return w.ResponseWriter.Write(data)
}

func (w *recordingWriter) Flush() {
	if flusher, ok := w.ResponseWriter.(http.Flusher); ok {
		flusher.Flush()
	}
}

// answer is one connect-go request's response message, or its error.
func (s *Server) answer(ctx context.Context, current *call, request *connect.Request[pb.Message]) (*pb.Message, error) {
	if current.entry.CallID == 0 {
		current.entry.Outcome = ledgerNoCallID
		return nil, connect.NewError(connect.CodeInvalidArgument, fmt.Errorf("missing %s", callHeader))
	}
	response, err := s.respond(ctx, current, request.Header().Get(sizeHeader), request.Msg)
	if err != nil {
		return nil, connect.NewError(connect.CodeInvalidArgument, err)
	}
	return response, nil
}

func (s *Server) connectHandler() http.Handler {
	options := []connect.HandlerOption{connect.WithCompression("gzip", nil, nil)}
	unary := connect.NewUnaryHandler(unaryPath,
		func(ctx context.Context, request *connect.Request[pb.Message]) (*connect.Response[pb.Message], error) {
			response, err := s.answer(ctx, ctx.Value(callKey{}).(*call), request)
			if err != nil {
				return nil, err
			}
			return connect.NewResponse(response), nil
		}, options...)
	handler := http.Handler(unary)
	if s.config.Fleet {
		mux := http.NewServeMux()
		mux.Handle("/", unary)
		mux.Handle(serverStreamPath, connect.NewServerStreamHandler(serverStreamPath, s.hold, options...))
		handler = mux
	}
	return http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		current := s.begin(request.RemoteAddr, request.ProtoMajor, request.Header.Get(callHeader))
		current.entry.ReqEncoding = encodingCode(wireEncoding(request.Header))
		s.publish(current)
		recorder := &recordingWriter{ResponseWriter: writer, current: current}
		handler.ServeHTTP(recorder, request.WithContext(context.WithValue(request.Context(), callKey{}, current)))
		if request.Context().Err() != nil && current.entry.Outcome == 0 {
			current.entry.Outcome = ledgerCanceled
		} else if recorder.status != http.StatusOK && current.entry.Outcome == 0 {
			current.entry.Outcome = ledgerError
		}
		s.end(current)
	})
}

// ---------- grpc-go ----------

type grpcPeer struct {
	pb.UnimplementedPeerServer
	server *Server
}

// grpcStats records the wire encodings grpc-go saw and sent for each RPC.
type grpcStats struct{ server *Server }

func (g *grpcStats) TagRPC(ctx context.Context, _ *stats.RPCTagInfo) context.Context {
	address := ""
	if remote, ok := peer.FromContext(ctx); ok {
		address = remote.Addr.String()
	}
	callID := ""
	if values := metadata.ValueFromIncomingContext(ctx, callHeader); len(values) > 0 {
		callID = values[0]
	}
	current := g.server.begin(address, 2, callID)
	g.server.publish(current)
	return context.WithValue(ctx, callKey{}, current)
}

func (g *grpcStats) HandleRPC(ctx context.Context, event stats.RPCStats) {
	current, ok := ctx.Value(callKey{}).(*call)
	if !ok {
		return
	}
	switch event := event.(type) {
	case *stats.InHeader:
		current.entry.ReqEncoding = encodingCode(event.Compression)
		if current.entry.CallID == 0 {
			if values := event.Header.Get(callHeader); len(values) > 0 {
				if id, err := strconv.ParseUint(values[0], 10, 64); err == nil {
					current.entry.CallID = id
				}
			}
		}
		g.server.publish(current)
	case *stats.OutHeader:
		current.entry.Encoding = encodingCode(event.Compression)
	case *stats.End:
		if event.Error != nil && current.entry.Outcome == 0 {
			current.entry.Outcome = ledgerError
			if status.Code(event.Error) == codes.Canceled || status.Code(event.Error) == codes.DeadlineExceeded {
				current.entry.Outcome = ledgerCanceled
			}
		}
		g.server.end(current)
	}
}

func (g *grpcStats) TagConn(ctx context.Context, _ *stats.ConnTagInfo) context.Context { return ctx }
func (g *grpcStats) HandleConn(context.Context, stats.ConnStats)                       {}

func (p *grpcPeer) Unary(ctx context.Context, in *pb.Message) (*pb.Message, error) {
	current := ctx.Value(callKey{}).(*call)
	if current.entry.CallID == 0 {
		current.entry.Outcome = ledgerNoCallID
		return nil, status.Errorf(codes.InvalidArgument, "missing %s", callHeader)
	}
	size := ""
	if values := metadata.ValueFromIncomingContext(ctx, sizeHeader); len(values) > 0 {
		size = values[0]
	}
	response, err := p.server.respond(ctx, current, size, in)
	if err != nil {
		if current.entry.Outcome == ledgerError {
			return nil, status.Error(codes.Internal, err.Error())
		}
		return nil, status.Error(codes.InvalidArgument, err.Error())
	}
	return response, nil
}

// ---------- lifecycle ----------

// MaxStreams reports the HTTP/2 stream limit the server advertises.
func (s *Server) MaxStreams() uint32 {
	if s.config.MaxStreams > 0 {
		return s.config.MaxStreams
	}
	if s.config.Protocol == "grpc" {
		// grpc-go's default (server.go: maxConcurrentStreams: math.MaxUint32).
		return math.MaxUint32
	}
	// net/http's HTTP/2 server default (internal/http2/server.go defaultMaxStreams).
	return 250
}

func StartServer(config ServeConfig) (*Server, error) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	s := &Server{config: config, pattern: map[int]*Pattern{}, live: map[string]*connRecord{}}
	var tracked net.Listener = &trackingListener{Listener: listener, server: s}
	var certificate tls.Certificate
	if config.TLS {
		certificate, err = tls.LoadX509KeyPair(config.CertFile, config.KeyFile)
		if err != nil {
			return nil, err
		}
	}
	switch config.Protocol {
	case "connect", "grpc_web":
		protocols := new(http.Protocols)
		protocols.SetHTTP1(true)
		if config.TLS {
			protocols.SetHTTP2(true)
			tracked = tls.NewListener(tracked, &tls.Config{
				Certificates: []tls.Certificate{certificate}, NextProtos: []string{"h2", "http/1.1"},
			})
		} else {
			protocols.SetUnencryptedHTTP2(true)
		}
		s.http = &http.Server{Handler: s.connectHandler(), Protocols: protocols}
		if config.MaxStreams > 0 {
			s.http.HTTP2 = &http.HTTP2Config{MaxConcurrentStreams: int(config.MaxStreams)}
		}
		s.listener = tracked
		go func() { _ = s.http.Serve(tracked) }()
	case "grpc":
		options := []grpc.ServerOption{grpc.StatsHandler(&grpcStats{server: s})}
		if config.TLS {
			options = append(options, grpc.Creds(credentials.NewTLS(&tls.Config{Certificates: []tls.Certificate{certificate}})))
		}
		if config.MaxStreams > 0 {
			options = append(options, grpc.MaxConcurrentStreams(config.MaxStreams))
		}
		s.grpc = grpc.NewServer(options...)
		pb.RegisterPeerServer(s.grpc, &grpcPeer{server: s})
		s.listener = tracked
		go func() { _ = s.grpc.Serve(tracked) }()
	default:
		_ = listener.Close()
		return nil, fmt.Errorf("unknown protocol %q", config.Protocol)
	}
	return s, nil
}

func (s *Server) Origin() string {
	scheme := "http"
	if s.config.TLS {
		scheme = "https"
	}
	return fmt.Sprintf("%s://%s", scheme, s.listener.Addr().String())
}

func (s *Server) Port() int { return s.listener.Addr().(*net.TCPAddr).Port }

func (s *Server) Close() {
	if s.http != nil {
		_ = s.http.Close()
	}
	if s.grpc != nil {
		s.grpc.Stop()
	}
}

// Ledger returns a copy of every request seen so far, each as it stood when
// last published.
func (s *Server) Ledger() []LedgerEntry {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]LedgerEntry(nil), s.ledger...)
}

func (s *Server) Connections() []map[string]any {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.connectionsLocked()
}

func (s *Server) connectionsLocked() []map[string]any {
	records := make([]map[string]any, 0, len(s.conns))
	for _, record := range s.conns {
		records = append(records, map[string]any{
			"id": record.ID, "accepted": record.Accepted, "closed": record.Closed.Load(),
			"remote_port": record.RemotePort, "calls": record.Calls.Load(),
			"read_in_window": record.ReadInWindow.Load(),
		})
	}
	return records
}

// Finish waits up to drain for in-flight handlers to end, then returns one
// consistent snapshot of the ledger and the connection records: each
// connection's call count equals its ledger entries, and a request still
// running is in the ledger as unfinished rather than missing. It reports
// whether every handler ended within the drain.
func (s *Server) Finish(drain time.Duration) ([]LedgerEntry, []map[string]any, bool) {
	deadline := time.Now().Add(drain)
	drained := true
	for s.inflight.Load() > 0 {
		if !time.Now().Before(deadline) {
			drained = false
			break
		}
		time.Sleep(time.Millisecond)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]LedgerEntry(nil), s.ledger...), s.connectionsLocked(), drained
}

func (s *Server) Gauges() map[string]any {
	return map[string]any{"inflight": s.inflight.Load(), "open_connections": s.openConns.Load()}
}

// countDone counts the requests that completed successfully in [from, to),
// by their done time.
func countDone(ledger []LedgerEntry, from, to uint64) uint64 {
	var count uint64
	for index := range ledger {
		if done := ledger[index].Done; done >= from && done < to && ledger[index].Outcome == ledgerOK {
			count++
		}
	}
	return count
}

// serve runs the server side of the control protocol.
func serve(control *Control, commands <-chan Command) error {
	var server *Server
	var meter *Meter
	for command := range commands {
		switch command.Cmd {
		case "prepare":
			var config ServeConfig
			if err := jsonUnmarshal(command.Config, &config); err != nil {
				return err
			}
			var err error
			if server, err = StartServer(config); err != nil {
				return err
			}
			control.Emit(map[string]any{
				"event": "prepared", "origin": server.Origin(), "max_streams": server.MaxStreams(),
				"environment": goEnvironment(),
			})
		case "schedule":
			schedule := Schedule{command.WarmupStart, command.WindowStart, command.WindowEnd}
			meter = NewMeter(schedule, server.Gauges)
			go meter.Run()
			control.Emit(map[string]any{"event": "scheduled", "quiescent_rss_kb": meter.quiescent})
		case "finish":
			drain := time.Duration(server.config.DrainMS) * time.Millisecond
			if drain <= 0 {
				drain = 2 * time.Second
			}
			ledger, connections, drained := server.Finish(drain)
			if err := writeRecords(server.config.LedgerPath, ledger); err != nil {
				return err
			}
			if err := writeJSON(server.config.ConnectionsPath, connections); err != nil {
				return err
			}
			unfinished := 0
			for index := range ledger {
				if ledger[index].Outcome == ledgerUnfinished {
					unfinished++
				}
			}
			record := map[string]any{
				"event": "record", "requests": len(ledger), "connections": len(connections),
				"unfinished": unfinished, "drained": drained, "max_streams": server.MaxStreams(),
			}
			if meter != nil {
				schedule := meter.schedule
				record["window_requests"] = countDone(ledger, schedule.WindowStart, schedule.WindowEnd)
				from, to := meter.Interval()
				for key, value := range meter.Record(countDone(ledger, from, to)) {
					record[key] = value
				}
			}
			server.Close()
			control.Emit(record)
			return nil
		default:
			return fmt.Errorf("unknown command %q", command.Cmd)
		}
	}
	return errors.New("control input ended before finish")
}

// writeJSON writes value to path as one JSON document; an empty path writes
// nothing.
func writeJSON(path string, value any) error {
	if path == "" {
		return nil
	}
	data, err := json.Marshal(value)
	if err != nil {
		return err
	}
	return os.WriteFile(path, data, 0o644)
}
