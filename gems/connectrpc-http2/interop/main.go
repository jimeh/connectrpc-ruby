// Command interop is x/net's HTTP/2 client against a server of
// connectrpc-http2. It knows nothing about RPC.
//
//	interop echo|readme ORIGIN [CERTIFICATE]
//
// "echo" expects scripts/echo_server.rb, and "readme" the README's example.
package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strings"
	"time"

	"golang.org/x/net/http2"
)

type peer struct {
	origin string
	tls    *tls.Config
	client *http.Client
}

type check struct {
	name string
	run  func(context.Context, *peer) error
}

func main() {
	if len(os.Args) < 3 {
		fail(errors.New("usage: interop echo|readme ORIGIN [CERTIFICATE]"))
	}
	p := &peer{origin: os.Args[2]}
	if len(os.Args) > 3 {
		pem, err := os.ReadFile(os.Args[3])
		if err != nil {
			fail(err)
		}
		roots := x509.NewCertPool()
		if !roots.AppendCertsFromPEM(pem) {
			fail(errors.New("no certificate in " + os.Args[3]))
		}
		p.tls = &tls.Config{RootCAs: roots, NextProtos: []string{"h2"}, MinVersion: tls.VersionTLS12}
	}
	checks := map[string][]check{"echo": echoChecks, "readme": readmeChecks}[os.Args[1]]
	if checks == nil {
		fail(errors.New("unknown mode " + os.Args[1]))
	}
	for _, c := range checks {
		p.client = &http.Client{Transport: p.transport()}
		ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
		err := c.run(ctx, p)
		cancel()
		p.client.CloseIdleConnections()
		if err != nil {
			fail(fmt.Errorf("%s: %w", c.name, err))
		}
		fmt.Printf("PASS %s %s: %s\n", os.Args[1], p.origin[:strings.Index(p.origin, ":")], c.name)
	}
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, "FAIL", err)
	os.Exit(1)
}

func (p *peer) dial(ctx context.Context) (net.Conn, error) {
	address := p.origin[strings.Index(p.origin, "//")+2:]
	if p.tls == nil {
		return (&net.Dialer{}).DialContext(ctx, "tcp", address)
	}
	return (&tls.Dialer{Config: p.tls}).DialContext(ctx, "tcp", address)
}

func (p *peer) transport() *http2.Transport {
	return &http2.Transport{
		AllowHTTP: true,
		DialTLSContext: func(ctx context.Context, _, _ string, _ *tls.Config) (net.Conn, error) {
			return p.dial(ctx)
		},
	}
}

func (p *peer) request(ctx context.Context, method, path string, body io.Reader) (*http.Response, error) {
	request, err := http.NewRequestWithContext(ctx, method, p.origin+path, body)
	if err != nil {
		return nil, err
	}
	return p.client.Do(request)
}

// get returns the response and its whole content.
func (p *peer) get(ctx context.Context, path string) (*http.Response, string, error) {
	response, err := p.request(ctx, http.MethodGet, path, nil)
	if err != nil {
		return nil, "", err
	}
	defer response.Body.Close()
	body, err := io.ReadAll(response.Body)
	return response, string(body), err
}

func equal[T comparable](what string, got, want T) error {
	if got != want {
		return fmt.Errorf("%s is %v, expected %v", what, got, want)
	}
	return nil
}
