package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptrace"
	"net/textproto"
	"strconv"
	"strings"
	"time"

	"golang.org/x/net/http2"
)

var echoChecks = []check{
	{"bodies both ways at once, with trailers", func(ctx context.Context, p *peer) error {
		return pingPong(ctx, p, "X-Echo-X-Sum", "42")
	}},
	{"8 streams with 1 MiB both ways", manyStreams},
	{"1 MiB in large frames", largeFrames},
	{"an interim response", interim},
	{"HEAD, 204 and 304", withoutContent},
	{"a CONNECT tunnel", tunnel},
	{"padding", padding},
	{"content short of its content-length", shortContent},
	{"small windows", smallWindows},
	{"a cancelled request, and the connection after it", cancelled},
	{"a server reset", serverReset},
	{"an early response", earlyResponse},
	{"GOAWAY", goaway},
}

var readmeChecks = []check{
	{"bodies both ways at once, with trailers", func(ctx context.Context, p *peer) error {
		return pingPong(ctx, p, "X-Checksum", "1")
	}},
	{"8 streams with 1 MiB both ways", manyStreams},
	{"a refused CONNECT", func(ctx context.Context, p *peer) error {
		_, err := p.request(ctx, http.MethodConnect, "", nil)
		return expectReset(err, http2.ErrCodeConnect)
	}},
	{"a header list over the limit", func(ctx context.Context, p *peer) error {
		request, err := http.NewRequestWithContext(ctx, http.MethodPost, p.origin, http.NoBody)
		if err != nil {
			return err
		}
		for index := range 70 {
			request.Header.Set("X-"+strconv.Itoa(index), strings.Repeat("x", 1000))
		}
		response, err := p.client.Do(request)
		if err != nil {
			return err
		}
		defer response.Body.Close()
		return equal("status", response.StatusCode, http.StatusRequestHeaderFieldsTooLarge)
	}},
}

// Each chunk comes back before the next one is sent.
func pingPong(ctx context.Context, p *peer, trailer, value string) error {
	reader, writer := io.Pipe()
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, p.origin+"/echo", reader)
	if err != nil {
		return err
	}
	request.Trailer = http.Header{"X-Sum": nil}
	response, err := p.client.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	for _, size := range []int{1, 100, 16_384, 70_000} {
		sent, received := make([]byte, size), make([]byte, size)
		rand.Read(sent)
		go writer.Write(sent)
		if _, err := io.ReadFull(response.Body, received); err != nil {
			return err
		}
		if !bytes.Equal(sent, received) {
			return errors.New("content differs")
		}
	}
	request.Trailer.Set("X-Sum", "42")
	writer.Close()
	if rest, err := io.ReadAll(response.Body); err != nil || len(rest) > 0 {
		return fmt.Errorf("%d bytes at the end, %w", len(rest), err)
	}
	return equal("trailer", response.Trailer.Get(trailer), value)
}

func manyStreams(ctx context.Context, p *peer) error {
	results := make(chan error)
	for range 8 {
		go func() {
			sent := make([]byte, 1<<20)
			rand.Read(sent)
			// Not a *bytes.Reader, which would announce a content-length.
			response, err := p.request(ctx, http.MethodPost, "/echo", struct{ io.Reader }{bytes.NewReader(sent)})
			if err != nil {
				results <- err
				return
			}
			defer response.Body.Close()
			received, err := io.ReadAll(response.Body)
			if err == nil && !bytes.Equal(sent, received) {
				err = errors.New("content differs")
			}
			results <- err
		}()
	}
	var failed error
	for range 8 {
		failed = errors.Join(failed, <-results)
	}
	return failed
}

// The other checks keep the default, which is the least frame size there is.
func largeFrames(ctx context.Context, p *peer) error {
	transport := p.transport()
	transport.MaxReadFrameSize = 1 << 20
	defer transport.CloseIdleConnections()
	large := &peer{origin: p.origin, tls: p.tls, client: &http.Client{Transport: transport}}
	response, body, err := large.get(ctx, "/content/1048576")
	if err != nil {
		return err
	}
	for i := range len(body) {
		if body[i] != byte(i%251) {
			return fmt.Errorf("content differs at byte %d", i)
		}
	}
	return errors.Join(equal("content-length", response.ContentLength, 1<<20), equal("size", len(body), 1<<20))
}

func interim(ctx context.Context, p *peer) error {
	links := []string{}
	ctx = httptrace.WithClientTrace(ctx, &httptrace.ClientTrace{
		Got1xxResponse: func(code int, header textproto.MIMEHeader) error {
			links = append(links, strconv.Itoa(code)+" "+header.Get("Link"))
			return nil
		},
	})
	_, body, err := p.get(ctx, "/interim")
	return errors.Join(err, equal("body", body, "Hello\n"),
		equal("interim heads", strings.Join(links, ","), "103 </style.css>; rel=preload"))
}

func withoutContent(ctx context.Context, p *peer) error {
	head, err := p.request(ctx, http.MethodHead, "/", nil)
	if err != nil {
		return err
	}
	head.Body.Close()
	if err := equal("content-length", head.ContentLength, 5); err != nil {
		return err
	}
	for _, status := range []int{http.StatusNoContent, http.StatusNotModified} {
		response, body, err := p.get(ctx, fmt.Sprintf("/status/%d", status))
		if err != nil {
			return err
		}
		if err := errors.Join(equal("status", response.StatusCode, status), equal("body", body, "")); err != nil {
			return err
		}
	}
	return nil
}

func tunnel(ctx context.Context, p *peer) error {
	reader, writer := io.Pipe()
	response, err := p.request(ctx, http.MethodConnect, "", reader)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	for _, text := range []string{"one", "two"} {
		go writer.Write([]byte(text))
		received := make([]byte, 3)
		if _, err := io.ReadFull(response.Body, received); err != nil {
			return err
		}
		if err := equal("tunnelled bytes", string(received), text); err != nil {
			return err
		}
	}
	writer.Close()
	rest, err := io.ReadAll(response.Body)
	return errors.Join(err, equal("rest", string(rest), ""))
}

func cancelled(ctx context.Context, p *peer) error {
	first, before, err := p.get(ctx, "/resets")
	if err != nil {
		return err
	}
	within, cancel := context.WithCancel(ctx)
	defer cancel()
	// More than the client's window, so the server waits for credit.
	response, err := p.request(within, http.MethodGet, "/content/50000000", nil)
	if err != nil {
		return err
	}
	if _, err := io.ReadFull(response.Body, make([]byte, 100)); err != nil {
		return err
	}
	cancel()
	if _, err := io.ReadAll(response.Body); !errors.Is(err, context.Canceled) {
		return fmt.Errorf("reading after the cancel: %v", err)
	}
	for {
		second, after, err := p.get(ctx, "/resets")
		if err != nil {
			return err
		}
		if err := equal("connection", second.Header.Get("X-Connection"), first.Header.Get("X-Connection")); err != nil {
			return err
		}
		if after != before {
			return nil
		}
		time.Sleep(time.Millisecond)
	}
}

func expectReset(err error, code http2.ErrCode) error {
	var reset http2.StreamError
	if !errors.As(err, &reset) {
		return fmt.Errorf("expected a stream error, got %v", err)
	}
	return equal("code", reset.Code, code)
}

func serverReset(ctx context.Context, p *peer) error {
	_, _, err := p.get(ctx, "/reset/11")
	if err := expectReset(err, http2.ErrCodeEnhanceYourCalm); err != nil {
		return err
	}
	_, body, err := p.get(ctx, "/")
	return errors.Join(err, equal("body", body, "Hello\n"))
}

// The server resets the rest of the request with NO_ERROR. That is not an
// error to the client, which keeps the response.
func earlyResponse(ctx context.Context, p *peer) error {
	reader, writer := io.Pipe()
	defer writer.Close()
	response, err := p.request(ctx, http.MethodPost, "/early", reader)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	body, err := io.ReadAll(response.Body)
	if err != nil {
		return err
	}
	_, again, err := p.get(ctx, "/")
	return errors.Join(err, equal("body", string(body), "early"), equal("next body", again, "Hello\n"))
}

// The stream that is open goes on, and the next one gets a new connection.
func goaway(ctx context.Context, p *peer) error {
	reader, writer := io.Pipe()
	open, err := p.request(ctx, http.MethodPost, "/goaway", reader)
	if err != nil {
		return err
	}
	defer open.Body.Close()
	go writer.Write([]byte("before"))
	received := make([]byte, 6)
	if _, err := io.ReadFull(open.Body, received); err != nil {
		return err
	}
	next, _, err := p.get(ctx, "/")
	if err != nil {
		return err
	}
	if next.Header.Get("X-Connection") == open.Header.Get("X-Connection") {
		return errors.New("a new request used the old connection")
	}
	go func() {
		writer.Write([]byte("after"))
		writer.Close()
	}()
	rest, err := io.ReadAll(open.Body)
	return errors.Join(err, equal("rest", string(rest), "after"))
}
