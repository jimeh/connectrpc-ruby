package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"strconv"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	pb "github.com/jimeh/connectrpc-ruby/interop/grpc/gen"
	"golang.org/x/net/http2"
	"golang.org/x/net/http2/hpack"
	"google.golang.org/protobuf/proto"
)

const (
	fallbackPath = "/hardening"
	maxFrameSize = 16_384
	maxBody      = 4_096
	grpcPrefix   = 5 // the flag and length before a gRPC message
)

// What a call or a stalled stream ended with. Only endOK is a success.
const (
	endOK      = "ok"
	endRefused = "refused"
	endReset   = "reset"
	endStatus  = "status"
	endGoAway  = "goaway"
	endClosed  = "closed"
	endTimeout = "timeout"
	endInvalid = "invalid" // a 200 whose body names no process
)

// How a request reaches the host. Each kind has its own expected refusal.
const (
	kindUnary    = "unary" // Connect
	kindGRPC     = "grpc"
	kindFallback = "fallback"
)

// rawH2 is one HTTP/2 client connection driven frame by frame. Nothing on it
// is ever retried.
type rawH2 struct {
	conn    *tls.Conn
	opened  uint64
	replies chan func()
	ended   chan struct{}

	// write guards the framer's output, the next stream id and the counters.
	write  sync.Mutex
	out    *bufio.Writer
	framer *http2.Framer
	nextID uint32
	frames uint64
	bytes  atomic.Uint64

	state     sync.Mutex
	streams   map[uint32]*rawStream
	goaway    *goAway
	goawayAt  uint64
	endErr    error
	endedAt   uint64
	abandoned bool
}

type goAway struct {
	Code         string `json:"code"`
	Debug        string `json:"debug"`
	LastStreamID uint32 `json:"last_stream_id"`
	code         http2.ErrCode
}

// rawStream's fields are the connection's state until done closes.
type rawStream struct {
	id      uint32
	started uint64
	status  int
	body    []byte
	end     string
	code    http2.ErrCode
	endedAt uint64
	done    chan struct{}
}

type countingWriter struct {
	io.Writer
	bytes *atomic.Uint64
}

func (w countingWriter) Write(data []byte) (int, error) {
	n, err := w.Writer.Write(data)
	w.bytes.Add(uint64(n))
	return n, err
}

// openH2 dials, sends the preface and starts reading.
func (r *hardeningRun) openH2(ctx context.Context, address string) (*rawH2, error) {
	opened := monotonic()
	conn, err := r.dialTLS(ctx, address, http2.NextProtoTLS)
	if err != nil {
		return nil, err
	}
	c := &rawH2{
		conn: conn, opened: opened, replies: make(chan func(), 1024), ended: make(chan struct{}),
		nextID: 1, streams: map[uint32]*rawStream{},
	}
	c.out = bufio.NewWriterSize(countingWriter{conn, &c.bytes}, 64<<10)
	c.framer = http2.NewFramer(c.out, conn)
	c.framer.ReadMetaHeaders = hpack.NewDecoder(4096, nil)
	err = c.send(func() error {
		if _, err := c.out.WriteString(http2.ClientPreface); err != nil {
			return err
		}
		if err := c.framer.WriteSettings(); err != nil {
			return err
		}
		// Responses are tiny, so one large grant lasts the connection's life.
		return c.framer.WriteWindowUpdate(0, 1<<30)
	})
	if err != nil {
		c.shut()
		return nil, err
	}
	go c.read()
	go c.reply()
	return c, nil
}

// shut closes the socket itself. A TLS close would first write an alert, which
// can block behind a full send buffer.
func (c *rawH2) shut() { c.conn.NetConn().Close() }

// send writes frames and flushes them as one unit.
func (c *rawH2) send(frames func() error) error {
	c.write.Lock()
	defer c.write.Unlock()
	if err := frames(); err != nil {
		return err
	}
	return c.out.Flush()
}

// reply writes the acknowledgements the reader owes, so that the reader
// keeps seeing RST_STREAM and GOAWAY while a flood blocks in its write.
func (c *rawH2) reply() {
	for {
		select {
		case write := <-c.replies:
			write()
		case <-c.ended:
			return
		}
	}
}

func (c *rawH2) owe(frame func() error) {
	select {
	case c.replies <- func() { _ = c.send(frame) }:
	default: // A peer that outruns 1,024 replies gets no more of them.
	}
}

func (c *rawH2) read() {
	for {
		frame, err := c.framer.ReadFrame()
		at := monotonic()
		var malformed http2.StreamError
		if errors.As(err, &malformed) {
			c.finish(malformed.StreamID, endReset, malformed.Code, at)
			continue
		}
		if err != nil {
			c.lost(err, at)
			return
		}
		switch frame := frame.(type) {
		case *http2.SettingsFrame:
			if !frame.IsAck() {
				c.owe(c.framer.WriteSettingsAck)
			}
		case *http2.PingFrame:
			if !frame.IsAck() {
				data := frame.Data
				c.owe(func() error { return c.framer.WritePing(true, data) })
			}
		case *http2.GoAwayFrame:
			c.goingAway(frame, at)
		case *http2.RSTStreamFrame:
			c.finish(frame.StreamID, endReset, frame.ErrCode, at)
		case *http2.MetaHeadersFrame:
			c.headers(frame, at)
		case *http2.DataFrame:
			c.data(frame, at)
		}
	}
}

func (c *rawH2) headers(frame *http2.MetaHeadersFrame, at uint64) {
	status, _ := strconv.Atoi(frame.PseudoValue("status"))
	c.state.Lock()
	if stream := c.streams[frame.StreamID]; stream != nil && status >= 200 {
		stream.status = status
	}
	c.state.Unlock()
	if frame.StreamEnded() {
		c.finish(frame.StreamID, endOK, 0, at)
	}
}

func (c *rawH2) data(frame *http2.DataFrame, at uint64) {
	c.state.Lock()
	if stream := c.streams[frame.StreamID]; stream != nil && len(stream.body) < maxBody {
		stream.body = append(stream.body, frame.Data()...)
	}
	c.state.Unlock()
	if frame.StreamEnded() {
		c.finish(frame.StreamID, endOK, 0, at)
	}
}

func (c *rawH2) goingAway(frame *http2.GoAwayFrame, at uint64) {
	c.state.Lock()
	// The first error code is why the connection ends; a graceful GOAWAY
	// before it is not.
	if c.goaway == nil || c.goaway.Code == http2.ErrCodeNo.String() {
		c.goaway = &goAway{frame.ErrCode.String(), string(frame.DebugData()), frame.LastStreamID, frame.ErrCode}
		c.goawayAt = at
	}
	var unprocessed []uint32
	for id := range c.streams {
		if id > frame.LastStreamID {
			unprocessed = append(unprocessed, id)
		}
	}
	c.state.Unlock()
	for _, id := range unprocessed {
		c.finish(id, endGoAway, frame.ErrCode, at)
	}
}

func (c *rawH2) finish(id uint32, end string, code http2.ErrCode, at uint64) {
	c.state.Lock()
	defer c.state.Unlock()
	stream := c.streams[id]
	if stream == nil {
		return
	}
	delete(c.streams, id)
	stream.end, stream.code, stream.endedAt = end, code, at
	close(stream.done)
}

func (c *rawH2) lost(err error, at uint64) {
	c.state.Lock()
	c.endErr, c.endedAt = err, at
	end, code := endClosed, http2.ErrCodeNo
	switch {
	case c.goaway != nil:
		end, code = endGoAway, c.goaway.code
	case c.abandoned: // The server never answered; this side gave up.
		end = endTimeout
	}
	open := make([]uint32, 0, len(c.streams))
	for id := range c.streams {
		open = append(open, id)
	}
	c.state.Unlock()
	for _, id := range open {
		c.finish(id, end, code, at)
	}
	close(c.ended)
	c.shut()
}

// retired reports whether the server announced or made this connection's end.
func (c *rawH2) retired() bool {
	c.state.Lock()
	defer c.state.Unlock()
	return c.goaway != nil || c.endedAt != 0
}

// over reports whether the server ended this connection: it is gone, or a
// GOAWAY named an error.
func (c *rawH2) over() bool {
	c.state.Lock()
	defer c.state.Unlock()
	return c.endedAt != 0 || (c.goaway != nil && c.goaway.Code != http2.ErrCodeNo.String())
}

// abandon closes a connection the server has not ended, and remembers that.
func (c *rawH2) abandon() {
	c.state.Lock()
	c.abandoned = c.endedAt == 0
	c.state.Unlock()
	c.shut()
}

// describe closes the connection and says how it ended.
func (c *rawH2) describe(r *hardeningRun) map[string]any {
	if !c.over() {
		c.abandon()
	}
	c.shut()
	<-c.ended
	c.write.Lock()
	frames := c.frames
	c.write.Unlock()
	c.state.Lock()
	defer c.state.Unlock()
	facts := map[string]any{
		"opened_ms": r.sinceAttack(c.opened), "frames": frames, "bytes": c.bytes.Load(),
		"port": c.conn.LocalAddr().(*net.TCPAddr).Port,
	}
	switch {
	case c.goaway != nil && (!c.abandoned || c.goaway.Code != http2.ErrCodeNo.String()):
		facts["end"], facts["goaway"], facts["ended_ms"] = endGoAway, c.goaway, r.sinceAttack(c.goawayAt)
	case c.abandoned:
		facts["end"] = "open"
	default:
		facts["end"], facts["ended_ms"] = describeClose(c.endErr), r.sinceAttack(c.endedAt)
	}
	return facts
}

func describeClose(err error) string {
	switch {
	case err == nil, errors.Is(err, io.EOF), errors.Is(err, io.ErrUnexpectedEOF):
		return "eof"
	case errors.Is(err, syscall.ECONNRESET), errors.Is(err, syscall.EPIPE):
		return "connection_reset"
	default:
		return "error: " + err.Error()
	}
}

// requestBlock encodes a request without touching the HPACK dynamic table, so
// a block can be replayed on any connection at any time. A deadline of 0 sends
// none: a hostile request does not ask the server to end it.
func requestBlock(address, kind string, deadline time.Duration) []byte {
	method, path := "POST", unaryPath
	if kind == kindFallback {
		method, path = "GET", fallbackPath
	}
	fields := [][2]string{{":method", method}, {":scheme", "https"}, {":authority", address}, {":path", path}}
	switch kind {
	case kindUnary:
		fields = append(fields, [2]string{"content-type", "application/proto"}, [2]string{"connect-protocol-version", "1"})
		if deadline > 0 {
			fields = append(fields, [2]string{"connect-timeout-ms", strconv.FormatInt(deadline.Milliseconds(), 10)})
		}
	case kindGRPC:
		fields = append(fields, [2]string{"content-type", "application/grpc"}, [2]string{"te", "trailers"})
	}
	var block bytes.Buffer
	encoder := hpack.NewEncoder(&block)
	for _, field := range fields {
		_ = encoder.WriteField(hpack.HeaderField{Name: field[0], Value: field[1], Sensitive: true})
	}
	return block.Bytes()
}

// open starts a stream with a request's header block; body is sent with it
// when not nil, and last says whether that ends the request.
func (c *rawH2) open(block, body []byte, last bool) (*rawStream, error) {
	var stream *rawStream
	err := c.send(func() error {
		stream = c.register()
		if err := c.headerFrames(stream.id, block, last && body == nil); err != nil {
			return err
		}
		if body == nil {
			return nil
		}
		c.frames++
		return c.framer.WriteData(stream.id, last, body)
	})
	return stream, err
}

// register allocates a stream; the caller holds the write lock.
func (c *rawH2) register() *rawStream {
	stream := &rawStream{id: c.nextID, started: monotonic(), done: make(chan struct{})}
	c.nextID += 2
	c.state.Lock()
	defer c.state.Unlock()
	if c.endedAt != 0 {
		stream.end, stream.endedAt = endClosed, stream.started
		close(stream.done)
	} else {
		c.streams[stream.id] = stream
	}
	return stream
}

// headerFrames splits a block into HEADERS and CONTINUATION frames.
func (c *rawH2) headerFrames(id uint32, block []byte, endStream bool) error {
	first, rest := block[:min(len(block), maxFrameSize)], block[min(len(block), maxFrameSize):]
	c.frames++
	err := c.framer.WriteHeaders(http2.HeadersFrameParam{
		StreamID: id, BlockFragment: first, EndHeaders: len(rest) == 0, EndStream: endStream,
	})
	for err == nil && len(rest) > 0 {
		size := min(len(rest), maxFrameSize)
		c.frames++
		err = c.framer.WriteContinuation(id, size == len(rest), rest[:size])
		rest = rest[size:]
	}
	return err
}

// callResult is one call, from before its first frame is written until the
// whole response body and END_STREAM were read.
type callResult struct {
	start, end uint64
	outcome    string
	code       string // the RST_STREAM or GOAWAY code
	status     int
	pid        int
}

var unaryRequest = func() []byte {
	body, err := proto.Marshal(&pb.Message{Payload: []byte("hardening probe!")})
	if err != nil {
		panic(err)
	}
	return body
}()

// call makes one Connect unary call and resets its stream at the deadline.
func (c *rawH2) call(ctx context.Context, address string) callResult {
	result := callResult{start: monotonic()}
	timer := time.NewTimer(callDeadline)
	defer timer.Stop()
	stream, err := c.open(requestBlock(address, kindUnary, callDeadline), unaryRequest, true)
	if err != nil {
		result.end, result.outcome = monotonic(), endClosed
		if c.over() {
			result.outcome = c.lostOutcome()
		}
		return result
	}
	select {
	case <-stream.done:
	case <-timer.C:
		c.finish(stream.id, endTimeout, 0, monotonic())
		_ = c.send(func() error { return c.framer.WriteRSTStream(stream.id, http2.ErrCodeCancel) })
	case <-ctx.Done():
		c.finish(stream.id, endClosed, 0, monotonic())
	}
	<-stream.done
	return stream.result(kindUnary)
}

func (c *rawH2) lostOutcome() string {
	c.state.Lock()
	defer c.state.Unlock()
	if c.goaway != nil {
		return endGoAway
	}
	return endClosed
}

// result classifies a finished stream.
func (s *rawStream) result(kind string) callResult {
	result := callResult{start: s.started, end: s.endedAt, outcome: s.end, status: s.status}
	switch {
	case s.end == endReset && s.code == http2.ErrCodeRefusedStream:
		result.outcome, result.code = endRefused, s.code.String()
	case s.end == endReset, s.end == endGoAway:
		result.code = s.code.String()
	case s.end == endOK && s.status != 200:
		result.outcome = endStatus
	case s.end == endOK:
		if result.pid = responsePID(kind, s.body); result.pid == 0 {
			result.outcome = endInvalid
		}
	}
	return result
}

// responsePID is the pid a host put in its response, or 0.
func responsePID(kind string, body []byte) int {
	if kind == kindGRPC {
		body = body[min(len(body), grpcPrefix):]
	}
	text := string(body)
	if kind != kindFallback {
		var message pb.Message
		if proto.Unmarshal(body, &message) != nil {
			return 0
		}
		text = message.GetValue()
	}
	pid, _ := strconv.Atoi(text)
	return pid
}

// connectFailure is an attempt that began to dial and ended without a process
// naming itself. call is what it counts as when a sibling made it.
type connectFailure struct {
	call callResult
	err  error
}

func (f *connectFailure) Error() string { return f.err.Error() }
func (f *connectFailure) Unwrap() error { return f.err }

func dialFailure(started uint64, err error) error {
	return &connectFailure{callResult{start: started, end: monotonic(), outcome: endClosed}, err}
}

// connectTo dials until a first response names the process. Every dial counts
// against the budget; misdirected counts the ones another process answered.
// Any error other than the budget's or the context's is a connectFailure.
func (r *hardeningRun) connectTo(ctx context.Context, process *hardeningProcess, budget *dialBudget) (conn *rawH2, misdirected int, err error) {
	for {
		if err := budget.take(ctx); err != nil {
			return nil, misdirected, err
		}
		started := monotonic()
		conn, err := r.openH2(ctx, process.address)
		if err != nil {
			return nil, misdirected, dialFailure(started, err)
		}
		result := conn.call(ctx, process.address)
		if result.outcome == endOK && result.pid == process.pid {
			return conn, misdirected, nil
		}
		conn.abandon()
		if result.outcome != endOK {
			return nil, misdirected, &connectFailure{
				result, fmt.Errorf("identifying call ended as %s %s", result.outcome, result.code),
			}
		}
		misdirected++
	}
}
