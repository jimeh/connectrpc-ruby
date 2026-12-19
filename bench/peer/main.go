// The benchmark harness's fixed Go peer (docs/plans/benchmarks.md, D2). It
// holds the other side constant while a Ruby side is measured:
//
//	peer serve      connect-go or grpc-go Peer server with a per-request ledger
//	peer load       connect-go unary closed-loop driver (Go references, Ruby hosts)
//	peer fleet      many connect-go Peer servers, some of them faulty (D10)
//	peer subscribe  many connect-go clients, each holding one stream (D10)
//	peer soak       rolling connect-go servers, TCP relay or sustained load driver
//	peer hardening  one bounded hostile traffic pattern against a loopback host
//
// All speak the control protocol on stdin and stdout (control.go) under
// scripts/bench.rb, scripts/load_soak.rb or scripts/hardening.rb, each in its
// own process group.
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
)

func jsonUnmarshal(data []byte, target any) error {
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	return decoder.Decode(target)
}

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: peer serve|load|fleet|subscribe|soak|hardening")
		os.Exit(2)
	}
	control := &Control{out: os.Stdout}
	commands := readCommands(os.Stdin)
	var err error
	switch os.Args[1] {
	case "soak":
		err = soak(control, commands)
	case "hardening":
		err = hardening(control, commands)
	case "serve":
		err = serve(control, commands)
	case "load":
		err = load(control, commands)
	case "fleet":
		err = fleet(control, commands)
	case "subscribe":
		err = subscribe(control, commands)
	default:
		err = fmt.Errorf("unknown mode %q", os.Args[1])
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "peer %s: %v\n", os.Args[1], err)
		os.Exit(1)
	}
}
