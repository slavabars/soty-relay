package main

import (
	"bufio"
	"errors"
	"fmt"
	"io"
)

// Meshtastic Stream API framing: 0x94 0xC3, a big-endian uint16 payload
// length, then one protobuf message. The same framing runs over USB serial and
// over TCP 4403, but the serial port additionally carries the device's
// human-readable console output. Everything before a valid frame is discarded.
const (
	frameStart0          = 0x94
	frameStart1          = 0xC3
	frameHeaderSize      = 4
	maxWireFrame         = 0xFFFF
	defaultMaxFrameBytes = 4096
)

var (
	errEmptyFrame        = errors.New("empty frame")
	errSerialUnavailable = errors.New("serial device is not open")
)

// FrameReader extracts Stream API frames from a byte stream that also contains
// console text. It validates the declared length before allocating and
// resynchronises one byte at a time after junk or an impossible length, so a
// corrupted header can never make the gateway allocate 64 KiB or lose the next
// valid frame.
type FrameReader struct {
	br  *bufio.Reader
	max int
}

// NewFrameReader bounds every accepted frame to max bytes. A non-positive or
// wire-impossible max falls back to the conservative default.
func NewFrameReader(r io.Reader, max int) *FrameReader {
	if max <= 0 || max > maxWireFrame {
		max = defaultMaxFrameBytes
	}
	bufSize := max + frameHeaderSize
	if bufSize < 4096 {
		bufSize = 4096
	}
	return &FrameReader{br: bufio.NewReaderSize(r, bufSize), max: max}
}

// ReadFrame returns the protobuf payload of the next frame. It blocks until a
// complete frame arrives or the underlying stream fails.
func (fr *FrameReader) ReadFrame() ([]byte, error) {
	for {
		first, err := fr.br.Peek(1)
		if err != nil {
			return nil, err
		}
		if first[0] != frameStart0 {
			if _, err := fr.br.Discard(1); err != nil {
				return nil, err
			}
			continue
		}

		start, err := fr.br.Peek(2)
		if err != nil {
			return nil, err
		}
		if start[1] != frameStart1 {
			if _, err := fr.br.Discard(1); err != nil {
				return nil, err
			}
			continue
		}

		header, err := fr.br.Peek(frameHeaderSize)
		if err != nil {
			return nil, err
		}
		n := int(header[2])<<8 | int(header[3])
		if n == 0 || n > fr.max {
			// Drop only the first marker byte and keep scanning; the bytes
			// that looked like a length may themselves contain the next
			// valid start marker.
			if _, err := fr.br.Discard(1); err != nil {
				return nil, err
			}
			continue
		}

		if _, err := fr.br.Discard(frameHeaderSize); err != nil {
			return nil, err
		}
		payload := make([]byte, n)
		if _, err := io.ReadFull(fr.br, payload); err != nil {
			return nil, err
		}
		return payload, nil
	}
}

// WriteFrame writes one framed protobuf message. An empty payload is rejected:
// Meshtastic never needs a zero-length frame, and accepting one would let a
// client produce endless no-op frames on the radio.
func WriteFrame(w io.Writer, payload []byte, max int) error {
	if len(payload) == 0 {
		return errEmptyFrame
	}
	if max <= 0 || max > maxWireFrame {
		max = maxWireFrame
	}
	if len(payload) > max {
		return fmt.Errorf("frame of %d bytes exceeds the %d-byte cap", len(payload), max)
	}
	header := [frameHeaderSize]byte{
		frameStart0,
		frameStart1,
		byte(len(payload) >> 8),
		byte(len(payload)),
	}
	if _, err := w.Write(header[:]); err != nil {
		return err
	}
	_, err := w.Write(payload)
	return err
}
