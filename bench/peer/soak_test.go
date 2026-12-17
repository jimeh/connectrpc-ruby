package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"syscall"
	"testing"
	"time"

	"golang.org/x/net/http2"
	"golang.org/x/net/http2/hpack"
)

func TestSoakSelectionAndStorage(t *testing.T) {
	c := newCounts()
	for id := uint64(1); id <= 100000; id++ {
		if selected(342, id) {
			c.inc("selected")
		}
		c.inc("requests")
	}
	got := c.snapshot()
	if len(got) != 2 || got["requests"] != 100000 || got["selected"] != 108 || !selected(342, 853) || selected(343, 853) {
		t.Fatal(got)
	}
	if h2Windows(true).MaxReceiveBufferPerConnection+65535 != h2Windows(false).MaxReceiveBufferPerConnection {
		t.Fatal("wrong connection credit")
	}
}

func TestSoakWarmReset(t *testing.T) {
	c := newCounts()
	c.inc("active")
	c.inc("requests")
	if c.tryReset() || c.snapshot()["active"] != 1 {
		t.Fatal("cleared a live warm-up handler", c.snapshot())
	}
	c.add("active", -1)
	if !c.tryReset() || len(c.snapshot()) != 0 {
		t.Fatal("warm-up counts survived reset", c.snapshot())
	}
}

func soakListener(t *testing.T) *net.TCPListener {
	t.Helper()
	l, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	l.SetDeadline(time.Now().Add(5 * time.Second))
	return l
}

func TestSoakRelay(t *testing.T) {
	old, next, relay := soakListener(t), soakListener(t), soakListener(t)
	s := &soakProcess{relay: relay}
	s.switchTo(old.Addr().String())
	go s.accept()
	pair := func(target *net.TCPListener) (*net.TCPConn, *net.TCPConn) {
		a, err := net.DialTCP("tcp4", nil, relay.Addr().(*net.TCPAddr))
		if err != nil {
			t.Fatal(err)
		}
		b, err := target.AcceptTCP()
		if err != nil {
			t.Fatal(err)
		}
		for _, conn := range []*net.TCPConn{a, b} {
			t.Cleanup(func() { conn.Close() })
			conn.SetDeadline(time.Now().Add(5 * time.Second))
		}
		return a, b
	}
	a, b := pair(old)
	s.switchTo(next.Addr().String())
	x, y := pair(next)
	a.Write([]byte("old"))
	a.CloseWrite()
	if data, err := io.ReadAll(b); err != nil || string(data) != "old" {
		t.Fatal(data, err)
	}
	b.Write([]byte("reply"))
	b.CloseWrite()
	if data, err := io.ReadAll(a); err != nil || string(data) != "reply" {
		t.Fatal(data, err)
	}
	resetTCP(y)
	if _, err := x.Read(make([]byte, 1)); !errors.Is(err, syscall.ECONNRESET) {
		t.Fatal(err)
	}
}

func TestSoakShutdown(t *testing.T) {
	for _, forced := range []bool{false, true} {
		l := soakListener(t)
		entered := make(chan struct{})
		server := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			close(entered)
			if forced {
				<-r.Context().Done()
			}
		})}
		go server.Serve(l)
		defer server.Close()
		client := &http.Client{Timeout: 4 * time.Second, Transport: &http.Transport{}}
		done := make(chan error, 1)
		go func() {
			res, err := client.Get("http://" + l.Addr().String())
			if res != nil {
				res.Body.Close()
			}
			done <- err
		}()
		select {
		case <-entered:
		case <-time.After(5 * time.Second):
			t.Fatal("handler never started")
		}
		c := newCounts()
		grace := time.Second
		if forced {
			grace = 20 * time.Millisecond
		}
		drainGo(server, c, grace)
		err := <-done
		if forced && (c.snapshot()["forced"] != 1 || err == nil || errors.Is(err, context.DeadlineExceeded)) || !forced && (err != nil || c.snapshot()["graceful"] != 1) {
			t.Fatal(err, c.snapshot())
		}
	}
}

// Observe actual request HEADERS across a REFUSED_STREAM on one h2c socket.
// GotConn by itself cannot establish a second on-wire request.
func TestSoakReacquisition(t *testing.T) {
	l := soakListener(t)
	c := newCounts()
	d := newSoakDriver(soakConfig{Address: l.Addr().String(), Seed: 9}, c)
	defer d.close()
	result := make(chan string, 1)
	go func() { result <- d.call(d.transports[0], c, 1, page) }()
	conn, err := l.Accept()
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := io.CopyN(io.Discard, conn, int64(len(http2.ClientPreface))); err != nil {
		t.Fatal(err)
	}
	f := http2.NewFramer(conn, conn)
	if err := f.WriteSettings(); err != nil {
		t.Fatal(err)
	}
	for heads := 0; heads < 2; {
		frame, err := f.ReadFrame()
		if err != nil {
			t.Fatal(err)
		}
		if h, ok := frame.(*http2.HeadersFrame); ok {
			heads++
			if heads == 1 {
				err = f.WriteRSTStream(h.StreamID, http2.ErrCodeRefusedStream)
			} else {
				err = f.WriteHeaders(http2.HeadersFrameParam{StreamID: h.StreamID, BlockFragment: []byte{0x8d}, EndHeaders: true, EndStream: true})
			}
			if err != nil {
				t.Fatal(err)
			}
		}
	}
	if got := <-result; got != "error.http_404.status" || c.snapshot()["repeat_heads"] != 1 || c.snapshot()["reacquired"] != 1 {
		t.Fatal(got, c.snapshot())
	}
}

func TestSoakInjection(t *testing.T) {
	// Seed 342 selects 853. Aborting a real h2 request before reading
	// its body must yield INTERNAL_ERROR even though no handler replied.
	s := &soakProcess{config: soakConfig{Seed: 342}}
	address, err := s.listen()
	if err != nil {
		t.Fatal(err)
	}
	defer s.servers[0].Close()
	d := newSoakDriver(soakConfig{Address: address, Seed: 9}, newCounts())
	defer d.close()
	conn, err := net.DialTimeout("tcp4", address, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(5 * time.Second))
	f := http2.NewFramer(conn, conn)
	io.WriteString(conn, http2.ClientPreface)
	if err := f.WriteSettings(); err != nil {
		t.Fatal(err)
	}
	var fields bytes.Buffer
	enc := hpack.NewEncoder(&fields)
	for _, h := range [][2]string{{":method", "POST"}, {":scheme", "http"}, {":authority", address}, {":path", unaryPath}, {"bench-call", "853"}} {
		if err := enc.WriteField(hpack.HeaderField{Name: h[0], Value: h[1]}); err != nil {
			t.Fatal(err)
		}
	}
	if err := f.WriteHeaders(http2.HeadersFrameParam{StreamID: 1, BlockFragment: fields.Bytes(), EndHeaders: true}); err != nil {
		t.Fatal(err)
	}
	for {
		frame, err := f.ReadFrame()
		if err != nil {
			t.Fatal(err)
		}
		if rst, ok := frame.(*http2.RSTStreamFrame); ok {
			if rst.ErrCode != http2.ErrCodeInternal || rst.StreamID != 1 {
				t.Fatal(rst)
			}
			break
		}
	}
	counts := s.generations[0].snapshot()
	if counts["injected"] != 1 || counts["checked"] != 0 {
		t.Fatal(counts)
	}
	// Cancel at response headers on a fresh request that the server accepts.
	d.config.Seed = 854
	if got := d.call(d.transports[0], d.current.Load(), 854, small); got != "error.canceled.headers" || d.current.Load().snapshot()["injected"] != 1 {
		t.Fatal(got, d.current.Load().snapshot())
	}
}
