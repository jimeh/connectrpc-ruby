package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"maps"
	"net"
	"net/http"
	"runtime"
	"sync"
	"sync/atomic"
	"time"
)

// Every role has its own process. A generation owns counters, never a list
// of calls or closed sockets. Only the command loop appends generations.
type soakCounts struct {
	mu     sync.Mutex
	values map[string]int64
}

func newCounts() *soakCounts { return &soakCounts{values: map[string]int64{}} }
func (c *soakCounts) add(key string, n int64) {
	c.mu.Lock()
	c.values[key] += n
	c.mu.Unlock()
}
func (c *soakCounts) inc(key string) { c.add(key, 1) }
func (c *soakCounts) snapshot() map[string]int64 {
	c.mu.Lock()
	defer c.mu.Unlock()
	return maps.Clone(c.values)
}

func (c *soakCounts) tryReset() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.values["active"] != 0 {
		return false
	}
	clear(c.values)
	return true
}

type soakConfig struct {
	Role, Address string
	H1            bool
	Callers       int
	Seed          uint64
}

type soakProcess struct {
	config      soakConfig
	generations []*soakCounts
	servers     []*http.Server
	relay       net.Listener
	destination atomic.Pointer[route]
	driver      *soakDriver
	workers     sync.WaitGroup
}

func (s *soakProcess) next() *soakCounts {
	c := newCounts()
	s.generations = append(s.generations, c)
	return c
}

func soak(control *Control, commands <-chan Command) error {
	var s soakProcess
	for cmd := range commands {
		reply := map[string]any{"event": cmd.Cmd}
		switch cmd.Cmd {
		case "prepare":
			if err := jsonUnmarshal(cmd.Config, &s.config); err != nil {
				return err
			}
			reply["environment"] = goEnvironment()
			switch s.config.Role {
			case "relay":
				l, err := net.Listen("tcp4", "127.0.0.1:0")
				if err != nil {
					return err
				}
				s.relay = l
				reply["address"] = l.Addr().String()
				s.switchTo(s.config.Address)
				go s.accept()
			case "driver":
				s.driver = newSoakDriver(s.config, s.next())
			case "server":
			default:
				return fmt.Errorf("unknown role")
			}
		case "listen":
			address, err := s.listen()
			if err != nil {
				return err
			}
			reply["address"] = address
		case "switch":
			var address string
			if err := jsonUnmarshal(cmd.Config, &address); err != nil {
				return err
			}
			s.switchTo(address)
			reply["at"] = monotonic()
		case "epoch":
			s.driver.current.Store(s.next())
		case "load":
			for i := 0; i < s.config.Callers; i++ {
				s.workers.Go(func() { s.driver.worker(i, cmd.WindowStart, cmd.WindowEnd) })
			}
		case "join":
			s.workers.Wait()
		case "reset":
			if s.driver != nil {
				s.generations[0] = newCounts()
				s.driver.current.Store(s.generations[0])
				break
			}
			// A client can join before its canceled handler returns.
			c := s.generations[0]
			deadline := time.Now().Add(4 * time.Second)
			for !c.tryReset() {
				if time.Now().After(deadline) {
					return fmt.Errorf("warm-up handlers still active: %d", c.snapshot()["active"])
				}
				time.Sleep(time.Millisecond)
			}
		case "drain":
			index := len(s.servers) - 2
			if string(cmd.Config) == "true" {
				index++
			}
			c := s.generations[index]
			c.add("drain_start", int64(monotonic()))
			c.add("retiring_active", c.snapshot()["active"])
			go drainGo(s.servers[index], c, 3*time.Second)
			s.servers[index] = nil
		case "sample", "finish":
			if cmd.Cmd == "finish" {
				if s.driver != nil {
					s.driver.close()
				}
				if s.relay != nil {
					s.relay.Close()
				}
				runtime.GC()
			}
			var mem runtime.MemStats
			runtime.ReadMemStats(&mem)
			memory := map[string]any{"heap_bytes": mem.HeapAlloc, "gc": mem.NumGC, "rss_kb": nil}
			if rss, ok := statusKB("VmRSS"); ok {
				memory["rss_kb"] = rss
			}
			reply["memory"] = memory
			generations := make([]map[string]int64, len(s.generations))
			for i, c := range s.generations {
				generations[i] = c.snapshot()
			}
			reply["generations"] = generations
		default:
			return fmt.Errorf("unknown command %q", cmd.Cmd)
		}
		control.Emit(reply)
		if cmd.Cmd == "finish" {
			return nil
		}
	}
	return io.ErrUnexpectedEOF
}

func drainGo(server *http.Server, c *soakCounts, grace time.Duration) {
	ctx, cancel := context.WithTimeout(context.Background(), grace)
	defer cancel()
	err := server.Shutdown(ctx)
	switch {
	case err == nil:
		c.inc("graceful")
	case errors.Is(err, context.DeadlineExceeded):
		c.inc("forced")
		c.add("active_at_expiry", c.snapshot()["active"])
		if server.Close() != nil {
			c.inc("broken")
		}
	default:
		c.inc("broken")
	}
	c.add("drain_end", int64(monotonic()))
}

type route struct {
	address string
	counts  *soakCounts
}

func (s *soakProcess) switchTo(address string) {
	s.destination.Store(&route{address, s.next()})
}
func (s *soakProcess) accept() {
	for {
		conn, err := s.relay.Accept()
		if err != nil {
			if !errors.Is(err, net.ErrClosed) {
				s.destination.Load().counts.inc("broken")
			}
			return
		}
		go s.destination.Load().forward(conn.(*net.TCPConn))
	}
}
func resetTCP(conn *net.TCPConn) {
	conn.SetLinger(0)
	conn.Close()
}
func (r *route) forward(in *net.TCPConn) {
	conn, err := net.DialTimeout("tcp4", r.address, 3*time.Second)
	if err != nil {
		r.counts.inc("dial_failed")
		resetTCP(in)
		return
	}
	out := conn.(*net.TCPConn)
	r.counts.inc("paired")
	defer in.Close()
	defer out.Close()
	// A clean FIN still allows traffic in the other direction. On error
	// unblock the other pump and propagate a reset instead of a clean EOF.
	pump := func(dst, src *net.TCPConn) {
		if _, err := io.Copy(dst, src); err != nil {
			resetTCP(dst)
			resetTCP(src)
		} else {
			dst.CloseWrite()
		}
	}
	var wg sync.WaitGroup
	wg.Go(func() { pump(in, out) })
	pump(out, in)
	wg.Wait()
}
