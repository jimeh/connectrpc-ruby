package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptrace"
	"strconv"
	"sync/atomic"
	"time"

	"connectrpc.com/connect"
	pb "github.com/jimeh/connectrpc-ruby/interop/grpc/gen"
	"google.golang.org/protobuf/proto"
)

type soakDriver struct {
	config     soakConfig
	current    atomic.Pointer[soakCounts]
	transports []*http.Transport
	patterns   map[int]*Pattern
}

func newSoakDriver(config soakConfig, c *soakCounts) *soakDriver {
	d := &soakDriver{config: config, patterns: soakPatterns()}
	d.current.Store(c)
	protocols := new(http.Protocols)
	protocols.SetHTTP1(config.H1)
	protocols.SetUnencryptedHTTP2(!config.H1)
	// H1 has a dedicated, single-connection pool for each caller.
	n := 1
	if config.H1 {
		n = config.Callers
	}
	for range n {
		d.transports = append(d.transports, &http.Transport{Protocols: protocols, HTTP2: h2Windows(true), DisableCompression: true, MaxConnsPerHost: 1})
	}
	return d
}
func (d *soakDriver) close() {
	for _, t := range d.transports {
		t.CloseIdleConnections()
	}
}

func (d *soakDriver) worker(i int, start, end uint64) {
	sleepUntil(start)
	for seq := uint64(1); monotonic() < end; seq++ {
		c := d.current.Load()
		id := callID(i, seq)
		size, key := small, "small"
		mix := draw(id+d.config.Seed+0x9e3779b97f4a7c15) % 100
		switch {
		case d.config.H1:
			size, key = large, "large"
		case mix < 10:
			size, key = page, "fallback"
		case mix < 19:
			size, key = large, "large"
		}
		c.inc("calls")
		c.inc(key)
		c.inc(d.call(d.transports[i%len(d.transports)], c, id, size))
	}
}

// Use the unary Connect wire format directly so the cancellation point
// is the return of RoundTrip, before any response body read.
func (d *soakDriver) call(t *http.Transport, c *soakCounts, id uint64, size int) string {
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	fault := !d.config.H1 && selected(d.config.Seed, id)
	if fault {
		c.inc("selected")
	}
	var acquisitions, heads atomic.Int64
	trace := &httptrace.ClientTrace{
		GotConn: func(info httptrace.GotConnInfo) {
			c.inc("acquisitions")
			if !info.Reused {
				c.inc("fresh")
			}
			if acquisitions.Add(1) > 1 {
				c.inc("reacquired")
			}
		},
		WroteHeaders: func() {
			c.inc("heads")
			if heads.Add(1) > 1 {
				c.inc("repeat_heads")
			}
		},
	}
	ctx = httptrace.WithClientTrace(ctx, trace)
	method, path := http.MethodGet, pagePath
	var body io.Reader
	if size != page {
		method, path = http.MethodPost, unaryPath
		message, _ := proto.Marshal(&pb.Message{Payload: d.patterns[size].Fill(nil, id, 0)})
		body = bytes.NewReader(message)
	}
	req, err := http.NewRequestWithContext(ctx, method, "http://"+d.config.Address+path, body)
	if err != nil {
		return "broken"
	}
	req.Header.Set(callHeader, strconv.FormatUint(id, 10))
	req.Header.Set(sizeHeader, strconv.Itoa(size))
	req.Header.Set("Accept-Encoding", "identity")
	if size != page {
		req.Header.Set("Connect-Protocol-Version", "1")
		req.Header.Set("Content-Type", "application/proto")
		req.Header.Set("Connect-Timeout-Ms", "4000")
	}
	res, err := t.RoundTrip(req)
	if err != nil {
		return soakError(err)
	}
	defer res.Body.Close()
	if (d.config.H1 && res.ProtoMajor != 1) || (!d.config.H1 && res.ProtoMajor != 2) || encodingCode(wireEncoding(res.Header)) != encodingNone {
		return "corrupt"
	}
	if fault {
		if ctx.Err() != nil {
			return soakError(ctx.Err())
		}
		cancel()
		c.inc("injected")
		return "error.canceled.headers"
	}
	data, err := io.ReadAll(io.LimitReader(res.Body, 2*page))
	if err != nil {
		return soakError(err)
	}
	if res.StatusCode != 200 {
		var e struct{ Code connect.Code }
		if json.Unmarshal(data, &e) == nil && e.Code >= connect.CodeCanceled && e.Code <= connect.CodeUnauthenticated {
			return "error." + e.Code.String() + ".http"
		}
		return fmt.Sprintf("error.http_%d.status", res.StatusCode)
	}
	if size != page {
		var message pb.Message
		if res.Header.Get("Content-Type") != "application/proto" || proto.Unmarshal(data, &message) != nil {
			return "corrupt"
		}
		data = message.Payload
	}
	if d.patterns[size].Check(id, 0, data) != nil {
		return "corrupt"
	}
	return "ok"
}
func soakError(err error) string {
	if errors.Is(err, context.DeadlineExceeded) {
		return "error.deadline_exceeded.context"
	}
	return fmt.Sprintf("error.unavailable.%T", err)
}
