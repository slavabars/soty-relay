package main

import (
	"bytes"
	"errors"
	"io"
	"testing"
	"testing/iotest"
)

func framed(payload []byte) []byte {
	out := []byte{frameStart0, frameStart1, byte(len(payload) >> 8), byte(len(payload))}
	return append(out, payload...)
}

func TestFrameReaderSkipsConsoleTextAndMarkerBytes(t *testing.T) {
	first := []byte{0x01, 0x02, 0x03}
	second := []byte{0x94, 0xC3, 0xDE, 0xAD}
	input := append([]byte("\x1b[32mINFO\x1b[0m Client wants config\r\n"), framed(first)...)
	input = append(input, []byte("DEBUG | packet sent\r\n")...)
	input = append(input, framed(second)...)

	fr := NewFrameReader(bytes.NewReader(input), 1024)
	for i, want := range [][]byte{first, second} {
		got, err := fr.ReadFrame()
		if err != nil {
			t.Fatalf("frame %d: %v", i, err)
		}
		if !bytes.Equal(got, want) {
			t.Fatalf("frame %d = %x, want %x", i, got, want)
		}
	}
	if _, err := fr.ReadFrame(); !errors.Is(err, io.EOF) {
		t.Fatalf("trailing read = %v, want EOF", err)
	}
}

func TestFrameReaderHandlesSplitReads(t *testing.T) {
	payload := []byte("split over many reads")
	fr := NewFrameReader(iotest.OneByteReader(bytes.NewReader(framed(payload))), 64)
	got, err := fr.ReadFrame()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, payload) {
		t.Fatalf("got %x, want %x", got, payload)
	}
}

func TestFrameReaderRejectsOversizeAndResynchronises(t *testing.T) {
	input := []byte{frameStart0, frameStart1, 0x00, 0x40} // 64 > max 32
	input = append(input, []byte("junk without a marker")...)
	input = append(input, framed([]byte("next"))...)

	fr := NewFrameReader(bytes.NewReader(input), 32)
	got, err := fr.ReadFrame()
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != "next" {
		t.Fatalf("got %q, want next", got)
	}
}

func TestFrameReaderRejectsZeroLengthAndResynchronises(t *testing.T) {
	input := []byte{frameStart0, frameStart1, 0x00, 0x00}
	input = append(input, framed([]byte("ok"))...)

	fr := NewFrameReader(bytes.NewReader(input), 32)
	got, err := fr.ReadFrame()
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != "ok" {
		t.Fatalf("got %q, want ok", got)
	}
}

func TestWriteFrameRoundTrip(t *testing.T) {
	var buf bytes.Buffer
	payload := []byte{0x94, 0xC3, 0x00}
	if err := WriteFrame(&buf, payload, 32); err != nil {
		t.Fatal(err)
	}
	got, err := NewFrameReader(&buf, 32).ReadFrame()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, payload) {
		t.Fatalf("got %x, want %x", got, payload)
	}
}

func TestWriteFrameRejectsEmptyAndOversize(t *testing.T) {
	var buf bytes.Buffer
	if err := WriteFrame(&buf, nil, 32); !errors.Is(err, errEmptyFrame) {
		t.Fatalf("empty frame error = %v, want errEmptyFrame", err)
	}
	if err := WriteFrame(&buf, bytes.Repeat([]byte{1}, 33), 32); err == nil {
		t.Fatal("oversize frame was accepted")
	}
}
