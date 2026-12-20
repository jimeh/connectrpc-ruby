package main

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"net"
	"slices"
	"sync"
	"syscall"
	"time"

	"connectrpc.com/connect"
	pb "github.com/jimeh/connectrpc-ruby/interop/grpc/gen"
	"golang.org/x/sys/unix"
)

// FleetConfig is a direct fleet run (docs/plans/benchmarks.md, D10): Servers
// connect-go Peer servers over TLS, each on its own port, with the ones in
// Faulty replaced by a port that refuses ("refused") or never answers
// ("silent"). The origins go to a file in the run's work directory, in
// server order, as do the ledger and the connection records, whose ids are
// unique across the fleet. Plant and MaxStreams are ServeConfig's, on every
// healthy server.
type FleetConfig struct {
	Servers         int    `json:"servers"`
	MaxStreams      uint32 `json:"max_streams"`
	Faulty          []int  `json:"faulty"`
	Fault           string `json:"fault"`
	OriginsPath     string `json:"origins_path"`
	LedgerPath      string `json:"ledger_path"`
	ConnectionsPath string `json:"connections_path"`
	CertFile        string `json:"cert_file"`
	KeyFile         string `json:"key_file"`
	Plant           string `json:"plant"`
}

// FleetEntry is a ledger entry with the index of the server that handled it.
// Its record has 52 bytes: call id, connection id, the time the message was
// checked and the time the request ended (uint64), then server, HTTP major
// version, outcome, request encoding and response encoding (uint32).
type FleetEntry struct {
	LedgerEntry
	Server uint32
}

func (e *FleetEntry) encode(buffer []byte) []byte {
	for _, value := range []uint64{e.CallID, e.ConnID, e.Checked, e.Done} {
		buffer = binary.LittleEndian.AppendUint64(buffer, value)
	}
	for _, value := range []uint32{e.Server, e.HTTP, e.Outcome, e.ReqEncoding, e.Encoding} {
		buffer = binary.LittleEndian.AppendUint32(buffer, value)
	}
	return buffer
}

// Fleet holds one Server per healthy index. Each has its own listener and
// connection table, so a client source port that repeats across destinations
// stays unambiguous.
type Fleet struct {
	config  FleetConfig
	servers []*Server
	faulty  []int
	origins []string
}

// StartFleet listens on every port and checks that each faulty one fails as
// it should.
func StartFleet(config FleetConfig) (*Fleet, error) {
	fleet := &Fleet{config: config, servers: make([]*Server, config.Servers), origins: make([]string, config.Servers)}
	addresses := []string{}
	for index := range config.Servers {
		if slices.Contains(config.Faulty, index) {
			fd, address, err := faultyPort(config.Fault)
			if err != nil {
				fleet.Close()
				return nil, fmt.Errorf("faulty server %d: %w", index, err)
			}
			fleet.faulty = append(fleet.faulty, fd)
			fleet.origins[index] = "https://" + address
			addresses = append(addresses, address)
			continue
		}
		server, err := StartServer(ServeConfig{
			Protocol: "connect", TLS: true, CertFile: config.CertFile, KeyFile: config.KeyFile, Plant: config.Plant,
			MaxStreams: config.MaxStreams, Fleet: true,
		})
		if err != nil {
			fleet.Close()
			return nil, fmt.Errorf("server %d: %w", index, err)
		}
		fleet.servers[index] = server
		fleet.origins[index] = server.Origin()
	}
	if err := probe(config.Fault, addresses); err != nil {
		fleet.Close()
		return nil, err
	}
	return fleet, nil
}

// faultyPort binds a port and never listens on it, or listens with a backlog
// of 0 and fills the accept queue with one connection it never accepts, after
// which Linux drops every further SYN.
func faultyPort(fault string) (int, string, error) {
	fd, err := unix.Socket(unix.AF_INET, unix.SOCK_STREAM|unix.SOCK_CLOEXEC, 0)
	if err != nil {
		return 0, "", err
	}
	fail := func(err error) (int, string, error) {
		_ = unix.Close(fd)
		return 0, "", err
	}
	if err := unix.Bind(fd, &unix.SockaddrInet4{Addr: [4]byte{127, 0, 0, 1}}); err != nil {
		return fail(err)
	}
	bound, err := unix.Getsockname(fd)
	if err != nil {
		return fail(err)
	}
	address := fmt.Sprintf("127.0.0.1:%d", bound.(*unix.SockaddrInet4).Port)
	switch fault {
	case "refused":
	case "silent":
		if err := unix.Listen(fd, 0); err != nil {
			return fail(err)
		}
		// The filler stays open until the process ends.
		filler, err := unix.Socket(unix.AF_INET, unix.SOCK_STREAM|unix.SOCK_CLOEXEC, 0)
		if err != nil {
			return fail(err)
		}
		if err := unix.Connect(filler, bound); err != nil {
			_ = unix.Close(filler)
			return fail(err)
		}
	default:
		return fail(fmt.Errorf("unknown fault %q", fault))
	}
	return fd, address, nil
}

// probe dials every faulty port at once: a refusing one must refuse and a
// silent one must time out after 200 ms.
func probe(fault string, addresses []string) error {
	errs := make([]error, len(addresses))
	var done sync.WaitGroup
	for index, address := range addresses {
		done.Go(func() { errs[index] = probeOne(fault, address) })
	}
	done.Wait()
	return errors.Join(errs...)
}

func probeOne(fault, address string) error {
	conn, err := net.DialTimeout("tcp", address, 200*time.Millisecond)
	if err == nil {
		_ = conn.Close()
		return fmt.Errorf("the %s port %s accepted a connection", fault, address)
	}
	var timeout net.Error
	if fault == "refused" && errors.Is(err, syscall.ECONNREFUSED) ||
		fault == "silent" && errors.As(err, &timeout) && timeout.Timeout() {
		return nil
	}
	return fmt.Errorf("the %s port %s failed in another way: %w", fault, address, err)
}

// healthy yields each server with its index.
func (f *Fleet) healthy(yield func(int, *Server) bool) {
	for index, server := range f.servers {
		if server != nil && !yield(index, server) {
			return
		}
	}
}

func (f *Fleet) Schedule(schedule Schedule) {
	for _, server := range f.healthy {
		server.window.Store(&schedule)
	}
}

func (f *Fleet) Gauges() map[string]any {
	var inflight, open, streams int64
	for _, server := range f.healthy {
		inflight += server.inflight.Load()
		open += server.openConns.Load()
		streams += server.streams.Load()
	}
	return map[string]any{
		"inflight": inflight, "open_connections": open, "open_streams": streams, "open_files": openFiles(),
	}
}

// hold answers a server stream with the one message Unary would answer with,
// then keeps the stream open until the client leaves.
func (s *Server) hold(ctx context.Context, request *connect.Request[pb.Message], out *connect.ServerStream[pb.Message]) error {
	current := ctx.Value(callKey{}).(*call)
	s.streams.Add(1)
	defer s.streams.Add(-1)
	response, err := s.answer(ctx, current, request)
	if err != nil {
		return err
	}
	if err := out.Send(response); err != nil {
		return err
	}
	<-ctx.Done()
	return ctx.Err()
}

// Finish gathers every server's snapshot (Server.Finish), each request and
// connection marked with its server's index. The drain bounds all of them.
func (f *Fleet) Finish(drain time.Duration) ([]FleetEntry, []map[string]any, bool) {
	deadline := time.Now().Add(drain)
	entries, connections, drained := []FleetEntry{}, []map[string]any{}, true
	for index, server := range f.healthy {
		ledger, accepted, ended := server.Finish(time.Until(deadline))
		drained = drained && ended
		base := uint64(index) << 32
		for _, entry := range ledger {
			if entry.ConnID != 0 {
				entry.ConnID += base
			}
			entries = append(entries, FleetEntry{LedgerEntry: entry, Server: uint32(index)})
		}
		for _, connection := range accepted {
			connection["id"] = connection["id"].(uint64) + base
			connection["server"] = index
			connections = append(connections, connection)
		}
	}
	return entries, connections, drained
}

func (f *Fleet) Close() {
	for _, server := range f.healthy {
		server.Close()
	}
	for _, fd := range f.faulty {
		_ = unix.Close(fd)
	}
}

// fleet runs the server side of a direct fleet run.
func fleet(control *Control, commands <-chan Command) error {
	var fleet *Fleet
	var meter *Meter
	var quiescent uint64
	for command := range commands {
		switch command.Cmd {
		case "prepare":
			var config FleetConfig
			err := jsonUnmarshal(command.Config, &config)
			if err != nil {
				return err
			}
			if fleet, err = StartFleet(config); err != nil {
				return err
			}
			if err := writeJSON(config.OriginsPath, fleet.origins); err != nil {
				return err
			}
			quiescent, _ = statusKB("VmRSS")
			control.Emit(map[string]any{"event": "prepared", "environment": goEnvironment()})
		case "schedule":
			schedule := Schedule{command.WarmupStart, command.WindowStart, command.WindowEnd}
			fleet.Schedule(schedule)
			meter = NewMeter(schedule, fleet.Gauges)
			meter.quiescent = quiescent
			go meter.Run()
			control.Emit(map[string]any{"event": "scheduled", "quiescent_rss_kb": quiescent})
		case "finish":
			entries, connections, drained := fleet.Finish(2 * time.Second)
			if err := writeRecords(fleet.config.LedgerPath, entries); err != nil {
				return err
			}
			if err := writeJSON(fleet.config.ConnectionsPath, connections); err != nil {
				return err
			}
			record := map[string]any{
				"event": "record", "requests": len(entries), "connections": len(connections), "drained": drained,
			}
			from, to := meter.Interval()
			var completed uint64
			for index := range entries {
				if entry := &entries[index]; entry.Outcome == ledgerOK && entry.Done >= from && entry.Done < to {
					completed++
				}
			}
			for key, value := range meter.Record(completed) {
				record[key] = value
			}
			fleet.Close()
			control.Emit(record)
			return nil
		default:
			return fmt.Errorf("unknown command %q", command.Cmd)
		}
	}
	return errors.New("control input ended before finish")
}
