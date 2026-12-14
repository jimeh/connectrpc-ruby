package main

import (
	"bytes"
	"encoding/binary"
	"fmt"
)

// Payloads match bench/lib/pattern.rb: a 12-byte header (the call id as a
// little-endian uint64, then the message index as a little-endian uint32)
// followed by a fixed per-position byte pattern, so a check compares content
// as well as length.
const payloadHeader = 12

func patternByte(position int) byte { return byte((position*131 + 17) & 0xff) }

// Pattern is one size's payload, generated once before the warm-up.
type Pattern struct{ body []byte }

func NewPattern(size int) (*Pattern, error) {
	if size < payloadHeader {
		return nil, fmt.Errorf("payload size %d is below the %d-byte header", size, payloadHeader)
	}
	body := make([]byte, size)
	for position := payloadHeader; position < size; position++ {
		body[position] = patternByte(position)
	}
	return &Pattern{body: body}, nil
}

func (p *Pattern) Size() int { return len(p.body) }

// Fill writes the header for one call into a copy of the pattern.
func (p *Pattern) Fill(buffer []byte, callID uint64, message uint32) []byte {
	if cap(buffer) < len(p.body) {
		buffer = make([]byte, len(p.body))
	}
	buffer = buffer[:len(p.body)]
	copy(buffer, p.body)
	binary.LittleEndian.PutUint64(buffer, callID)
	binary.LittleEndian.PutUint32(buffer[8:], message)
	return buffer
}

// Check verifies length, header and every pattern byte.
func (p *Pattern) Check(callID uint64, message uint32, got []byte) error {
	if len(got) != len(p.body) {
		return fmt.Errorf("payload length %d, expected %d", len(got), len(p.body))
	}
	if id := binary.LittleEndian.Uint64(got); id != callID {
		return fmt.Errorf("payload carries call %d, expected %d", id, callID)
	}
	if index := binary.LittleEndian.Uint32(got[8:]); index != message {
		return fmt.Errorf("payload carries message %d, expected %d", index, message)
	}
	if !bytes.Equal(got[payloadHeader:], p.body[payloadHeader:]) {
		for position := payloadHeader; position < len(got); position++ {
			if got[position] != p.body[position] {
				return fmt.Errorf("payload byte %d differs from the pattern", position)
			}
		}
	}
	return nil
}

// CheckStream verifies a stream carried exactly the expected messages, each
// with its index. Phase 1 has no streaming load; the check exists so the
// short-stream control holds for Go sides too.
func (p *Pattern) CheckStream(callID uint64, expected int, messages [][]byte) error {
	if len(messages) != expected {
		return fmt.Errorf("stream carried %d messages, expected %d", len(messages), expected)
	}
	for index, message := range messages {
		if err := p.Check(callID, uint32(index), message); err != nil {
			return fmt.Errorf("message %d: %w", index, err)
		}
	}
	return nil
}
