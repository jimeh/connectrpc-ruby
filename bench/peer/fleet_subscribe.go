package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/binary"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	"connectrpc.com/connect"
	pb "github.com/jimeh/connectrpc-ruby/interop/grpc/gen"
)

const (
	serverStreamPath = "/connectrpc.grpcinterop.v1.Peer/ServerStream"
	// controlHeader names what a steering call asks the host to do.
	controlHeader = "Bench-Control"
	// Bounds on one fleet connecting, one steering call, one confirming
	// broadcast arriving and the streams ending.
	connectTimeout = 30 * time.Second
	controlTimeout = 30 * time.Second
	settleTimeout  = 10 * time.Second
)

// SubscribeConfig is a held fleet run (docs/plans/benchmarks.md, D10):
// Servers clients, each holding one server stream to Origin on a transport,
// and so a TLS connection, of its own. In a "reconnect" workload the whole
// fleet reconnects over and over from the warm-up's start. The receipts,
// streams and cycles go to files in Work. Plant "missing_stream" leaves the
// last client out.
type SubscribeConfig struct {
	Origin   string `json:"origin"`
	Servers  int    `json:"servers"`
	Workload string `json:"workload"`
	Payload  int    `json:"payload"`
	Work     string `json:"work"`
	CAFile   string `json:"ca_file"`
	Plant    string `json:"plant"`
}

// receipt is one message a client decoded; its record has 24 bytes: push and
// time (uint64), client and generation (uint32).
type receipt struct {
	Push, At           uint64
	Client, Generation uint32
}

func (r *receipt) encode(buffer []byte) []byte {
	buffer = binary.LittleEndian.AppendUint64(buffer, r.Push)
	buffer = binary.LittleEndian.AppendUint64(buffer, r.At)
	buffer = binary.LittleEndian.AppendUint32(buffer, r.Client)
	return binary.LittleEndian.AppendUint32(buffer, r.Generation)
}

// heldStream is one client's stream in one generation, with its connection.
type heldStream struct {
	client     int
	generation int
	transport  *http.Transport
	done       chan struct{}
	read       atomic.Bool

	// mu also guards transport, which hold releases with conns.
	mu     sync.Mutex
	conns  []net.Conn
	dialed []uint64
	hello  uint64
	ended  bool
	// dropped is set before the fleet closes the connection on purpose.
	dropped  bool
	receipts []receipt
}

// wave is one generation of streams: each channel closes once every stream
// has had its hello, or its first message after it.
type wave struct {
	streams            []*heldStream
	hellos, messages   atomic.Int64
	greeted, confirmed chan struct{}
}

type cycle struct {
	Generation int    `json:"generation"`
	Start      uint64 `json:"start"`
	Connected  uint64 `json:"connected"`
	End        uint64 `json:"end"`
}

type Subscriber struct {
	config  SubscribeConfig
	pattern *Pattern
	roots   *x509.CertPool
	control *connect.Client[pb.Message, pb.Message]
	window  atomic.Pointer[Schedule]

	mu     sync.Mutex
	waves  []*wave
	open   map[int]int
	cycles []cycle

	openConns atomic.Int64
	// ending is set before the host is asked to end the streams.
	ending   atomic.Bool
	failOnce sync.Once
	failure  string
	failed   chan struct{}
}

func NewSubscriber(config SubscribeConfig) (*Subscriber, error) {
	pattern, err := NewPattern(config.Payload)
	if err != nil {
		return nil, err
	}
	if config.Plant != "" && config.Plant != "missing_stream" {
		return nil, fmt.Errorf("unknown subscriber plant %q", config.Plant)
	}
	data, err := os.ReadFile(config.CAFile)
	if err != nil {
		return nil, err
	}
	s := &Subscriber{config: config, pattern: pattern, roots: x509.NewCertPool(), open: map[int]int{}, failed: make(chan struct{})}
	if !s.roots.AppendCertsFromPEM(data) {
		return nil, errors.New("CA file holds no certificate")
	}
	s.control = s.newClient(s.newTransport((&net.Dialer{}).DialContext), unaryPath)
	return s, nil
}

// newTransport has no TLS session cache, so every connection does a full
// handshake.
func (s *Subscriber) newTransport(dial func(context.Context, string, string) (net.Conn, error)) *http.Transport {
	protocols := new(http.Protocols)
	protocols.SetHTTP2(true)
	return &http.Transport{
		DialContext: dial, Protocols: protocols, DisableCompression: true, ForceAttemptHTTP2: true,
		TLSClientConfig: &tls.Config{RootCAs: s.roots},
	}
}

func (s *Subscriber) newClient(transport *http.Transport, path string) *connect.Client[pb.Message, pb.Message] {
	return connect.NewClient[pb.Message, pb.Message](&http.Client{Transport: transport}, s.config.Origin+path,
		connect.WithAcceptCompression("gzip", nil, nil))
}

func (s *Subscriber) fail(format string, arguments ...any) {
	s.failOnce.Do(func() {
		s.failure = fmt.Sprintf(format, arguments...)
		close(s.failed)
	})
}

// heldConn counts itself among the open connections and notes bytes that
// arrive in the window, below TLS.
type heldConn struct {
	net.Conn
	subscriber *Subscriber
	stream     *heldStream
	once       sync.Once
}

func (c *heldConn) Read(buffer []byte) (int, error) {
	count, err := c.Conn.Read(buffer)
	if window := c.subscriber.window.Load(); window != nil && count > 0 && window.InWindow(monotonic()) {
		c.stream.read.Store(true)
	}
	return count, err
}

func (c *heldConn) Close() error {
	c.once.Do(func() { c.subscriber.openConns.Add(-1) })
	return c.Conn.Close()
}

func (s *Subscriber) newStream(client, generation int) *heldStream {
	stream := &heldStream{client: client, generation: generation, done: make(chan struct{})}
	stream.transport = s.newTransport(func(ctx context.Context, network, address string) (net.Conn, error) {
		conn, err := (&net.Dialer{}).DialContext(ctx, network, address)
		if err != nil {
			return nil, err
		}
		s.openConns.Add(1)
		held := &heldConn{Conn: conn, subscriber: s, stream: stream}
		stream.mu.Lock()
		defer stream.mu.Unlock()
		stream.conns = append(stream.conns, held)
		stream.dialed = append(stream.dialed, monotonic())
		return held, nil
	})
	return stream
}

// drop closes the stream's TCP connection without a word to the host.
func (h *heldStream) drop() {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.dropped = true
	for _, conn := range h.conns {
		_ = conn.Close()
	}
}

// request is the pattern message of the generation and client, which its id
// names as Bench::Fleet.call_id does.
func (s *Subscriber) request(client, generation int) *connect.Request[pb.Message] {
	id := uint64(generation)<<32 | uint64(client+1)
	request := connect.NewRequest(&pb.Message{Payload: s.pattern.Fill(nil, id, 0)})
	request.Header().Set(callHeader, strconv.FormatUint(id, 10))
	request.Header().Set(sizeHeader, strconv.Itoa(s.pattern.Size()))
	return request
}

// hold opens the stream and reads it to its end. A stream that the host ends
// before it was asked to fails the run, and so does one that fails other than
// by its own drop, which cannot end it well. What the stream held is released
// then, since a reconnect run keeps every generation's streams until it writes
// their records.
func (s *Subscriber) hold(stream *heldStream, wave *wave) {
	defer close(stream.done)
	err := s.receive(stream, wave)
	if err == nil && !s.ending.Load() {
		s.fail("client %d (generation %d): the host ended the stream before it was asked to", stream.client,
			stream.generation)
	}
	stream.mu.Lock()
	stream.ended = err == nil
	dropped := stream.dropped // A drop from here on did not end this stream.
	greeted := stream.hello != 0
	transport, conns := stream.transport, stream.conns
	stream.transport, stream.conns = nil, nil
	stream.mu.Unlock()
	if greeted {
		s.count(stream.client, -1)
	}
	transport.CloseIdleConnections()
	// A connection that was not idle yet would outlive its transport.
	for _, conn := range conns {
		_ = conn.Close()
	}
	if err != nil && !dropped {
		s.fail("client %d (generation %d): %v", stream.client, stream.generation, err)
	}
}

func (s *Subscriber) receive(stream *heldStream, wave *wave) error {
	client := s.newClient(stream.transport, serverStreamPath)
	messages, err := client.CallServerStream(context.Background(), s.request(stream.client, stream.generation))
	if err != nil {
		return fmt.Errorf("the stream did not open: %w", err)
	}
	defer func() { _ = messages.Close() }()
	for messages.Receive() {
		at := monotonic()
		if err := s.accept(stream, wave, at, messages.Msg().Payload); err != nil {
			return err
		}
		if encoding := messages.ResponseHeader().Get("Connect-Content-Encoding"); encodingCode(encoding) != encodingNone {
			return fmt.Errorf("stream encoding %q, scenario expects identity", encoding)
		}
	}
	if err := messages.Err(); err != nil {
		return fmt.Errorf("the stream failed: %w", err)
	}
	return nil
}

// accept checks one message. The first is the hello, which carries call id 0
// and the client's index; every other names its push.
func (s *Subscriber) accept(stream *heldStream, wave *wave, at uint64, payload []byte) error {
	stream.mu.Lock()
	defer stream.mu.Unlock()
	if stream.hello == 0 {
		if err := s.pattern.Check(0, uint32(stream.client), payload); err != nil {
			return fmt.Errorf("hello: %w", err)
		}
		stream.hello = at
		s.count(stream.client, 1)
		if wave.hellos.Add(1) == int64(len(wave.streams)) {
			close(wave.greeted)
		}
		return nil
	}
	if len(payload) < payloadHeader {
		return fmt.Errorf("payload length %d is below its header", len(payload))
	}
	push := binary.LittleEndian.Uint64(payload)
	if err := s.pattern.Check(push, 0, payload); err != nil {
		return err
	}
	stream.receipts = append(stream.receipts, receipt{push, at, uint32(stream.client), uint32(stream.generation)})
	if len(stream.receipts) == 1 && wave.messages.Add(1) == int64(len(wave.streams)) {
		close(wave.confirmed)
	}
	return nil
}

func (s *Subscriber) count(client, change int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.open[client] += change; s.open[client] == 0 {
		delete(s.open, client)
	}
}

// Connect opens the next generation, dropping each client's stream of the
// previous one just before it dials again, and waits for every hello. It
// returns when it started, just before the first drop and with the generation
// already built, and when the last client decoded its hello.
func (s *Subscriber) Connect() (started, connected uint64, err error) {
	clients := s.config.Servers
	if s.config.Plant == "missing_stream" {
		clients--
	}
	s.mu.Lock()
	var previous []*heldStream
	if len(s.waves) > 0 {
		previous = s.waves[len(s.waves)-1].streams
	}
	next := &wave{greeted: make(chan struct{}), confirmed: make(chan struct{})}
	for client := range clients {
		next.streams = append(next.streams, s.newStream(client, len(s.waves)+1))
	}
	s.waves = append(s.waves, next)
	s.mu.Unlock()
	started = monotonic()
	for client, stream := range next.streams {
		go func() {
			if previous != nil {
				previous[client].drop()
			}
			s.hold(stream, next)
		}()
	}
	if !s.wait(next.greeted, connectTimeout) {
		s.fail("%d of %d clients connected within %s", next.hellos.Load(), clients, connectTimeout)
		return 0, 0, errors.New(s.failure)
	}
	for _, stream := range next.streams {
		connected = max(connected, stream.hello)
	}
	return started, connected, nil
}

// wait is false on a timeout or once the run has failed.
func (s *Subscriber) wait(event <-chan struct{}, timeout time.Duration) bool {
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	select {
	case <-event:
		return true
	case <-s.failed:
	case <-timer.C:
	}
	return false
}

// steer makes one control call on the connection kept for them.
func (s *Subscriber) steer(command string, generation int) error {
	ctx, cancel := context.WithTimeout(context.Background(), controlTimeout)
	defer cancel()
	request := s.request(0, generation)
	request.Header().Set(controlHeader, command)
	if _, err := s.control.CallUnary(ctx, request); err != nil {
		return fmt.Errorf("the host's %s call failed: %w", command, err)
	}
	return nil
}

// Cycle reconnects the whole fleet and has the host confirm the new
// generation with one broadcast. It reports whether every client got it; a
// missing one is reconciliation's to name.
func (s *Subscriber) Cycle() bool {
	started, connected, err := s.Connect()
	if err != nil {
		return false
	}
	current := s.waves[len(s.waves)-1]
	if err := s.steer("confirm", len(s.waves)); err != nil {
		s.fail("%v", err)
		return false
	}
	confirmed := s.wait(current.confirmed, settleTimeout)
	s.cycles = append(s.cycles, cycle{len(s.waves), started, connected, monotonic()})
	return confirmed
}

// Run reconnects back to back from the warm-up's start until the window ends.
func (s *Subscriber) Run(schedule Schedule) {
	if s.config.Workload != "reconnect" {
		return
	}
	sleepUntil(schedule.WarmupStart)
	for monotonic() < schedule.WindowEnd && s.Cycle() {
	}
}

// End has the host finish its pushes and end every stream, and waits until
// the last generation has read its end.
func (s *Subscriber) End() {
	s.ending.Store(true)
	if err := s.steer("end", len(s.waves)); err != nil {
		s.fail("%v", err)
		return
	}
	deadline := time.Now().Add(settleTimeout)
	for _, stream := range s.waves[len(s.waves)-1].streams {
		if !s.wait(stream.done, time.Until(deadline)) {
			return
		}
	}
}

func (s *Subscriber) Gauges() map[string]any {
	s.mu.Lock()
	clients, streams := len(s.open), 0
	for _, count := range s.open {
		streams += count
	}
	s.mu.Unlock()
	return map[string]any{
		"clients": clients, "streams": streams, "open_connections": s.openConns.Load(), "open_files": openFiles(),
		"gauged_at": monotonic(),
	}
}

// Write puts every receipt, stream and cycle in the work directory and
// returns the receipts.
func (s *Subscriber) Write() ([]receipt, error) {
	receipts, streams := []receipt{}, []map[string]any{}
	for _, wave := range s.waves {
		for _, stream := range wave.streams {
			stream.mu.Lock()
			receipts = append(receipts, stream.receipts...)
			streams = append(streams, map[string]any{
				"client": stream.client, "generation": stream.generation, "dialed": stream.dialed,
				"hello": stream.hello, "ended": stream.ended, "read_in_window": stream.read.Load(),
			})
			stream.mu.Unlock()
		}
	}
	cycles := s.cycles
	if cycles == nil {
		cycles = []cycle{}
	}
	return receipts, errors.Join(
		writeRecords(filepath.Join(s.config.Work, "client.receipts"), receipts),
		writeJSON(filepath.Join(s.config.Work, "client.streams.json"), streams),
		writeJSON(filepath.Join(s.config.Work, "client.cycles.json"), cycles),
	)
}

// subscribe runs the client side of a held fleet run.
func subscribe(control *Control, commands <-chan Command) error {
	var subscriber *Subscriber
	var meter *Meter
	var quiescent uint64
	done := make(chan struct{})
	for command := range commands {
		switch command.Cmd {
		case "prepare":
			var config SubscribeConfig
			err := jsonUnmarshal(command.Config, &config)
			if err != nil {
				return err
			}
			if subscriber, err = NewSubscriber(config); err != nil {
				return err
			}
			quiescent, _ = statusKB("VmRSS")
			event := map[string]any{"event": "prepared", "environment": goEnvironment()}
			if _, _, err := subscriber.Connect(); err != nil {
				event["failure"] = map[string]any{"check": "stream", "message": err.Error()}
			}
			control.Emit(event)
		case "schedule":
			schedule := Schedule{command.WarmupStart, command.WindowStart, command.WindowEnd}
			subscriber.window.Store(&schedule)
			meter = NewMeter(schedule, subscriber.Gauges)
			meter.quiescent = quiescent
			go meter.Run()
			go func() {
				defer close(done)
				subscriber.Run(schedule)
			}()
			control.Emit(map[string]any{"event": "scheduled", "quiescent_rss_kb": quiescent})
		case "finish":
			<-done
			subscriber.End()
			receipts, err := subscriber.Write()
			if err != nil {
				return err
			}
			from, to := meter.Interval()
			var completed uint64
			for index := range receipts {
				if at := receipts[index].At; at >= from && at < to {
					completed++
				}
			}
			record := map[string]any{"event": "record", "receipts": len(receipts), "cycles": len(subscriber.cycles)}
			for key, value := range meter.Record(completed) {
				record[key] = value
			}
			select {
			case <-subscriber.failed:
				record["failure"] = map[string]any{"check": "stream", "message": subscriber.failure}
			default:
			}
			control.Emit(record)
			return nil
		default:
			return fmt.Errorf("unknown command %q", command.Cmd)
		}
	}
	return errors.New("control input ended before finish")
}
