package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"strings"

	"golang.org/x/net/http2"
	"golang.org/x/net/http2/hpack"
)

// What x/net's Transport never does, with its Framer.
type raw struct {
	net.Conn
	*http2.Framer
	// The fields of the last HEADERS frame that ended a stream.
	trailers []hpack.HeaderField
}

func (p *peer) raw(ctx context.Context, settings ...http2.Setting) (*raw, error) {
	connection, err := p.dial(ctx)
	if err != nil {
		return nil, err
	}
	if deadline, ok := ctx.Deadline(); ok {
		connection.SetDeadline(deadline)
	}
	r := &raw{Conn: connection, Framer: http2.NewFramer(connection, connection)}
	r.ReadMetaHeaders = hpack.NewDecoder(4096, nil)
	_, err = io.WriteString(connection, http2.ClientPreface)
	return r, errors.Join(err, r.WriteSettings(settings...))
}

func (r *raw) open(path string, padding uint8, ended bool, extra ...[2]string) error {
	var block bytes.Buffer
	encoder := hpack.NewEncoder(&block)
	fields := [][2]string{{":method", "POST"}, {":scheme", "http"}, {":path", path}, {":authority", "x"}}
	for _, field := range append(fields, extra...) {
		encoder.WriteField(hpack.HeaderField{Name: field[0], Value: field[1]})
	}
	return r.WriteHeaders(http2.HeadersFrameParam{
		StreamID: 1, BlockFragment: block.Bytes(), EndHeaders: true, EndStream: ended, PadLength: padding,
	})
}

// next returns the next DATA frame's content, and whether it was the last one.
func (r *raw) next() (string, bool, error) {
	for {
		frame, err := r.ReadFrame()
		if err != nil {
			return "", false, err
		}
		switch frame := frame.(type) {
		case *http2.DataFrame:
			return string(frame.Data()), frame.StreamEnded(), nil
		case *http2.MetaHeadersFrame:
			if frame.StreamEnded() {
				r.trailers = frame.Fields
				return "", true, nil
			}
		case *http2.SettingsFrame:
			if !frame.IsAck() {
				if err := r.WriteSettingsAck(); err != nil {
					return "", false, err
				}
			}
		case *http2.GoAwayFrame, *http2.RSTStreamFrame:
			return "", false, fmt.Errorf("unexpected %v", frame)
		}
	}
}

func padding(ctx context.Context, p *peer) error {
	r, err := p.raw(ctx)
	if err != nil {
		return err
	}
	defer r.Close()
	if err := errors.Join(r.open("/echo", 200, false), r.WriteDataPadded(1, false, []byte("padded"), make([]byte, 255)),
		r.WriteDataPadded(1, true, nil, make([]byte, 10))); err != nil {
		return err
	}
	var content strings.Builder
	for {
		text, ended, err := r.next()
		if err != nil {
			return err
		}
		content.WriteString(text)
		if ended {
			return equal("content", content.String(), "padded")
		}
	}
}

// The server may never send more than the window, which opens byte by byte.
func smallWindows(ctx context.Context, p *peer) error {
	r, err := p.raw(ctx, http2.Setting{ID: http2.SettingInitialWindowSize, Val: 3})
	if err != nil {
		return err
	}
	defer r.Close()
	if err := r.open("/content/100", 0, true); err != nil {
		return err
	}
	window, received := 3, 0
	for {
		text, ended, err := r.next()
		if err != nil {
			return err
		}
		received += len(text)
		if window -= len(text); window < 0 {
			return errors.New("more than the window allows")
		}
		if ended {
			return equal("content", received, 100)
		}
		if window == 0 {
			window = received%7 + 1
			if err := r.WriteWindowUpdate(1, uint32(window)); err != nil {
				return err
			}
		}
	}
}

// Content that ends short of its content-length is not reset, as x/net's
// server does not reset it: the server's read fails, and it still answers.
func shortContent(ctx context.Context, p *peer) error {
	r, err := p.raw(ctx)
	if err != nil {
		return err
	}
	defer r.Close()
	if err := errors.Join(r.open("/echo", 0, false, [2]string{"content-length", "10"}),
		r.WriteData(1, true, []byte("abc"))); err != nil {
		return err
	}
	var content strings.Builder
	for {
		text, ended, err := r.next()
		if err != nil {
			return err
		}
		content.WriteString(text)
		if ended {
			break
		}
	}
	var failure string
	for _, field := range r.trailers {
		if field.Name == "x-echo-error" {
			failure = field.Value
		}
	}
	return errors.Join(equal("content", content.String(), "abc"),
		equal("error", failure, "Content ended after 3 bytes, short of its content-length of 10"))
}
