package main

import (
	"context"
	"errors"
	"net"
	"net/http"
	"strconv"

	"connectrpc.com/connect"
	pb "github.com/jimeh/connectrpc-ruby/interop/grpc/gen"
)

const streamPath = "/connectrpc.grpcinterop.v1.Peer/ClientStream"
const pagePath = "/soak"
const small = 1024
const large = 64 << 10
const page = 192 << 10

func soakPatterns() map[int]*Pattern {
	patterns := map[int]*Pattern{}
	for _, size := range []int{small, large, page} {
		patterns[size], _ = NewPattern(size)
	}
	return patterns
}

// SplitMix64 finalizer. Selection depends on the logical id, independent
// of goroutine scheduling. A separate draw chooses the traffic mix.
func draw(x uint64) uint64 {
	x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9
	x = (x ^ (x >> 27)) * 0x94d049bb133111eb
	return x ^ (x >> 31)
}
func selected(seed, id uint64) bool { return draw(seed^id)%1000 == 0 }

func h2Windows(client bool) *http.HTTP2Config {
	n := 256 << 10
	if client {
		n -= 65535
	}
	return &http.HTTP2Config{MaxReceiveBufferPerConnection: n, MaxReceiveBufferPerStream: 64 << 10}
}

func (s *soakProcess) listen() (string, error) {
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return "", err
	}
	c := s.next()
	protocols := new(http.Protocols)
	protocols.SetUnencryptedHTTP2(true)
	server := &http.Server{Protocols: protocols, HTTP2: h2Windows(false), Handler: soakHandler(c, s.config.Seed)}
	s.servers = append(s.servers, server)
	go func() {
		if err := server.Serve(l); !errors.Is(err, http.ErrServerClosed) {
			c.inc("broken")
		}
	}()
	return l.Addr().String(), nil
}

func soakHandler(c *soakCounts, seed uint64) http.Handler {
	patterns := soakPatterns()
	check := func(h http.Header, payload []byte, index int) bool {
		id, _ := strconv.ParseUint(h.Get(callHeader), 10, 64)
		size, _ := strconv.Atoi(h.Get(sizeHeader))
		if id == 0 || (size != small && size != large) || patterns[size].Check(id, uint32(index), payload) != nil {
			c.inc("corrupt")
			return false
		}
		return true
	}
	invalid := connect.NewError(connect.CodeInvalidArgument, errors.New("bad payload"))
	mux := http.NewServeMux()
	mux.Handle(unaryPath, connect.NewUnaryHandler(unaryPath, func(_ context.Context, r *connect.Request[pb.Message]) (*connect.Response[pb.Message], error) {
		if !check(r.Header(), r.Msg.Payload, 0) {
			return nil, invalid
		}
		c.inc("checked")
		return connect.NewResponse(r.Msg), nil
	}))
	mux.Handle(streamPath, connect.NewClientStreamHandler(streamPath, func(_ context.Context, r *connect.ClientStream[pb.Message]) (*connect.Response[pb.Message], error) {
		var last *pb.Message
		n := 0
		for r.Receive() {
			last = r.Msg()
			if !check(r.RequestHeader(), last.Payload, n) {
				return nil, invalid
			}
			n++
		}
		if err := r.Err(); err != nil {
			return nil, err
		}
		if n != 3 {
			c.inc("corrupt")
			return nil, invalid
		}
		c.inc("checked_stream")
		return connect.NewResponse(last), nil
	}))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c.inc("active")
		defer c.add("active", -1)
		c.inc("requests")
		id, _ := strconv.ParseUint(r.Header.Get(callHeader), 10, 64)
		if id == 0 || r.ProtoMajor != 2 || encodingCode(wireEncoding(r.Header)) != encodingNone || encodingCode(r.Header.Get("Connect-Content-Encoding")) != encodingNone {
			c.inc("corrupt")
		}
		if selected(seed, id) {
			c.inc("selected")
			c.inc("injected")
			panic(http.ErrAbortHandler)
		}
		mux.ServeHTTP(w, r)
	})
}
