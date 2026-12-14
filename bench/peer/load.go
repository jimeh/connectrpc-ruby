package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptrace"
	"os"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	"connectrpc.com/connect"
	pb "github.com/jimeh/connectrpc-ruby/interop/grpc/gen"
)

// LoadConfig drives one closed-loop unary run: Concurrency workers, each
// starting its next call when the previous one ends, from the warm-up's
// start until the window's end. Connections "pooled" share one transport;
// "per_call" builds a transport per call, so each dial belongs to its call.
// The call records and the dial records go to files in the run's work
// directory; the side's record carries only their counts.
type LoadConfig struct {
	Origin       string  `json:"origin"`
	Protocol     string  `json:"protocol"`
	HTTP         string  `json:"http"`
	TLS          bool    `json:"tls"`
	CAFile       string  `json:"ca_file"`
	Connections  string  `json:"connections"`
	Concurrency  int     `json:"concurrency"`
	Payload      int     `json:"payload"`
	CallTimeoutS float64 `json:"call_timeout_s"`
	RecordsPath  string  `json:"records_path"`
	DialsPath    string  `json:"dials_path"`
}

type dialRecord struct {
	ID   uint64 `json:"id"`
	Port int    `json:"port"`
	At   uint64 `json:"at"`
}

type Driver struct {
	config   LoadConfig
	pattern  *Pattern
	schedule Schedule
	roots    *x509.CertPool
	client   *connect.Client[pb.Message, pb.Message]

	mu    sync.Mutex
	dials []dialRecord

	outstanding atomic.Int64
	stop        atomic.Bool
	failure     atomic.Pointer[string]

	records [][]CallRecord
	windows []*Histogram
	primed  chan struct{}
}

// callInfo is what the HTTP layer observed for one call.
type callInfo struct {
	port     int
	proto    int
	encoding string
}

type infoKey struct{}

// recordingTransport records each response's HTTP version and encoding.
type recordingTransport struct{ base http.RoundTripper }

func (t recordingTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	response, err := t.base.RoundTrip(request)
	if info, ok := request.Context().Value(infoKey{}).(*callInfo); ok && response != nil {
		info.proto = response.ProtoMajor
		info.encoding = response.Header.Get("Content-Encoding")
		if encoding := response.Header.Get("Grpc-Encoding"); encoding != "" && encoding != "identity" {
			info.encoding = encoding
		}
	}
	return response, err
}

func NewDriver(config LoadConfig) (*Driver, error) {
	pattern, err := NewPattern(config.Payload)
	if err != nil {
		return nil, err
	}
	if config.Concurrency < 1 {
		return nil, errors.New("concurrency must be at least 1")
	}
	if config.CallTimeoutS <= 0 {
		config.CallTimeoutS = 30
	}
	d := &Driver{config: config, pattern: pattern}
	if config.TLS {
		data, err := os.ReadFile(config.CAFile)
		if err != nil {
			return nil, err
		}
		d.roots = x509.NewCertPool()
		if !d.roots.AppendCertsFromPEM(data) {
			return nil, errors.New("CA file holds no certificate")
		}
	}
	if config.Connections == "pooled" {
		d.client = d.newClient(d.newTransport())
	} else if config.Connections != "per_call" {
		return nil, fmt.Errorf("unknown connections %q", config.Connections)
	}
	return d, nil
}

func (d *Driver) dial(ctx context.Context, network, address string) (net.Conn, error) {
	conn, err := (&net.Dialer{}).DialContext(ctx, network, address)
	if err != nil {
		return nil, err
	}
	d.mu.Lock()
	d.dials = append(d.dials, dialRecord{ID: uint64(len(d.dials) + 1), Port: localPort(conn), At: monotonic()})
	d.mu.Unlock()
	return conn, nil
}

func localPort(conn net.Conn) int {
	if address, ok := conn.LocalAddr().(*net.TCPAddr); ok {
		return address.Port
	}
	return 0
}

// newTransport selects the HTTP version explicitly and turns off transparent
// compression. An HTTP/1.1 pool keeps one idle connection per worker, since
// net/http's default of two would reopen the rest during a warm run.
func (d *Driver) newTransport() *http.Transport {
	protocols := new(http.Protocols)
	switch {
	case d.config.HTTP == "1.1":
		protocols.SetHTTP1(true)
	case d.config.TLS:
		protocols.SetHTTP2(true)
	default:
		protocols.SetUnencryptedHTTP2(true)
	}
	transport := &http.Transport{
		DialContext: d.dial, Protocols: protocols, DisableCompression: true,
		MaxIdleConnsPerHost: d.config.Concurrency, ForceAttemptHTTP2: d.config.HTTP != "1.1",
	}
	if d.config.TLS {
		transport.TLSClientConfig = &tls.Config{RootCAs: d.roots}
	}
	return transport
}

func (d *Driver) newClient(transport *http.Transport) *connect.Client[pb.Message, pb.Message] {
	options := []connect.ClientOption{connect.WithAcceptCompression("gzip", nil, nil)}
	if d.config.Protocol == "grpc" {
		options = append(options, connect.WithGRPC())
	}
	httpClient := &http.Client{Transport: recordingTransport{base: transport}}
	return connect.NewClient[pb.Message, pb.Message](httpClient, d.config.Origin+unaryPath, options...)
}

func (d *Driver) expectedProto() int {
	if d.config.HTTP == "1.1" {
		return 1
	}
	return 2
}

// call makes and checks one call, returning the local port that carried it.
func (d *Driver) call(id uint64, buffer []byte, client *connect.Client[pb.Message, pb.Message]) (int, error) {
	info := &callInfo{}
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(d.config.CallTimeoutS*float64(time.Second)))
	defer cancel()
	ctx = context.WithValue(ctx, infoKey{}, info)
	ctx = httptrace.WithClientTrace(ctx, &httptrace.ClientTrace{
		GotConn: func(got httptrace.GotConnInfo) { info.port = localPort(got.Conn) },
	})
	request := connect.NewRequest(&pb.Message{Payload: buffer})
	request.Header().Set(callHeader, strconv.FormatUint(id, 10))
	request.Header().Set(sizeHeader, strconv.Itoa(d.pattern.Size()))
	response, err := client.CallUnary(ctx, request)
	return info.port, d.check(id, info, response, err)
}

// check applies the protocol's success rule (connect-go reports a non-200
// Connect status, a missing grpc-status trailer or a non-zero grpc-status as
// an error), then the declared HTTP version, identity encoding and payload.
func (d *Driver) check(id uint64, info *callInfo, response *connect.Response[pb.Message], err error) error {
	if err != nil {
		return fmt.Errorf("call failed: %w", err)
	}
	if info.proto != d.expectedProto() {
		return fmt.Errorf("response used HTTP/%d, expected HTTP/%d", info.proto, d.expectedProto())
	}
	if encodingCode(info.encoding) != encodingNone {
		return fmt.Errorf("response encoding %q, scenario expects identity", info.encoding)
	}
	return d.pattern.Check(id, 0, response.Msg.Payload)
}

// callID numbers calls per worker, from 1 so no id is zero, as
// bench/lib/side.rb does.
func callID(worker int, sequence uint64) uint64 { return uint64(worker+1)<<32 | sequence }

func (d *Driver) fail(message string) {
	d.failure.CompareAndSwap(nil, &message)
	d.stop.Store(true)
}

func (d *Driver) worker(index int, done *sync.WaitGroup) {
	defer done.Done()
	window := NewHistogram()
	records := make([]CallRecord, 0, 1024)
	buffer := make([]byte, d.pattern.Size())
	sleepUntil(d.schedule.WarmupStart)
	// A pooled HTTP/2 transport dials once per request until a connection
	// exists, so the other workers wait for worker 0's first call; they then
	// share its connection, as the Ruby pooled clients do.
	if index > 0 && d.client != nil {
		<-d.primed
	}
	for sequence := uint64(0); !d.stop.Load(); sequence++ {
		start := monotonic()
		if start >= d.schedule.WindowEnd {
			break
		}
		id := callID(index, sequence)
		client := d.client
		var transport *http.Transport
		if client == nil {
			transport = d.newTransport()
			client = d.newClient(transport)
		}
		d.outstanding.Add(1)
		port, err := d.call(id, d.pattern.Fill(buffer, id, 0), client)
		end := monotonic()
		d.outstanding.Add(-1)
		if transport != nil {
			transport.CloseIdleConnections()
		}
		record := CallRecord{CallID: id, Intended: start, Start: start, End: end, Port: uint32(port), Outcome: callCompleted}
		if err != nil {
			record.Outcome = callFailed
			d.fail(fmt.Sprintf("call %d: %v", id, err))
		} else if d.schedule.InWindow(end) {
			window.Record(end - start)
		}
		records = append(records, record)
		if index == 0 && sequence == 0 {
			close(d.primed)
		}
	}
	if index == 0 && len(records) == 0 {
		close(d.primed)
	}
	d.records[index] = records
	d.windows[index] = window
}

// Run drives the schedule and returns the side's record.
func (d *Driver) Run(schedule Schedule, meter *Meter) map[string]any {
	d.schedule = schedule
	d.records = make([][]CallRecord, d.config.Concurrency)
	d.windows = make([]*Histogram, d.config.Concurrency)
	d.primed = make(chan struct{})
	var done sync.WaitGroup
	for index := 0; index < d.config.Concurrency; index++ {
		done.Add(1)
		go d.worker(index, &done)
	}
	done.Wait()
	window := NewHistogram()
	var all []CallRecord
	for index := range d.records {
		window.Merge(d.windows[index])
		all = append(all, d.records[index]...)
	}
	record := map[string]any{"event": "record", "calls": len(all), "completed": window.count, "histogram": window.JSON()}
	if err := writeRecords(d.config.RecordsPath, all); err != nil {
		d.fail(err.Error())
	}
	dials := d.Dials()
	record["dials"] = len(dials)
	if err := writeJSON(d.config.DialsPath, dials); err != nil {
		d.fail(err.Error())
	}
	from, to := meter.Interval()
	var inInterval uint64
	for index := range all {
		if call := &all[index]; call.Outcome == callCompleted && call.End >= from && call.End < to {
			inInterval++
		}
	}
	for key, value := range meter.Record(inInterval) {
		record[key] = value
	}
	if failure := d.failure.Load(); failure != nil {
		record["failure"] = map[string]any{"check": "call", "message": *failure}
	}
	return record
}

// Dials returns a copy of every completed dial so far.
func (d *Driver) Dials() []dialRecord {
	d.mu.Lock()
	defer d.mu.Unlock()
	return append([]dialRecord(nil), d.dials...)
}

func (d *Driver) Gauges() map[string]any {
	return map[string]any{"outstanding": d.outstanding.Load()}
}

// load runs the driver side of the control protocol.
func load(control *Control, commands <-chan Command) error {
	var driver *Driver
	var result chan map[string]any
	for command := range commands {
		switch command.Cmd {
		case "prepare":
			var config LoadConfig
			if err := jsonUnmarshal(command.Config, &config); err != nil {
				return err
			}
			var err error
			if driver, err = NewDriver(config); err != nil {
				return err
			}
			control.Emit(map[string]any{"event": "prepared", "environment": goEnvironment(), "admission_budget": nil})
		case "schedule":
			schedule := Schedule{command.WarmupStart, command.WindowStart, command.WindowEnd}
			meter := NewMeter(schedule, driver.Gauges)
			go meter.Run()
			result = make(chan map[string]any, 1)
			go func() { result <- driver.Run(schedule, meter) }()
			control.Emit(map[string]any{"event": "scheduled", "quiescent_rss_kb": meter.quiescent})
		case "finish":
			control.Emit(<-result)
			return nil
		default:
			return fmt.Errorf("unknown command %q", command.Cmd)
		}
	}
	return errors.New("control input ended before finish")
}
