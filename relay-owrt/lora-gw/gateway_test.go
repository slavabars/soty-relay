package main

import (
	"context"
	"io"
	"log"
	"net"
	"testing"
	"time"
)

func newTestGateway(t *testing.T) (*Gateway, net.Conn) {
	t.Helper()

	gwSide, devSide := net.Pipe()
	gw := NewGateway(Config{
		Device:        "fake",
		Listen:        "127.0.0.1",
		MaxFrame:      4096,
		Reconnect:     20 * time.Millisecond,
		DisableConfig: true,
	}, log.New(io.Discard, "", 0))
	gw.open = func() (io.ReadWriteCloser, error) { return gwSide, nil }

	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		_ = gw.Run(ctx)
	}()

	select {
	case <-gw.Ready():
	case <-time.After(2 * time.Second):
		t.Fatal("gateway did not become ready")
	}

	t.Cleanup(func() {
		cancel()
		_ = devSide.Close()
		_ = gwSide.Close()
		select {
		case <-done:
		case <-time.After(2 * time.Second):
			t.Error("gateway did not stop")
		}
	})
	return gw, devSide
}

func dialTestClient(t *testing.T, gw *Gateway) net.Conn {
	t.Helper()
	conn, err := net.Dial("tcp", gw.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	return conn
}

func waitForClient(t *testing.T, gw *Gateway) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		gw.mu.Lock()
		ok := gw.client != nil
		gw.mu.Unlock()
		if ok {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatal("client did not attach")
}

func TestGatewayForwardsClientFramesToSerial(t *testing.T) {
	gw, dev := newTestGateway(t)
	client := dialTestClient(t, gw)
	waitForClient(t, gw)

	want := []byte("to-radio")
	if err := WriteFrame(client, want, 4096); err != nil {
		t.Fatal(err)
	}
	_ = dev.SetReadDeadline(time.Now().Add(2 * time.Second))
	got, err := NewFrameReader(dev, 4096).ReadFrame()
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != string(want) {
		t.Fatalf("serial got %q, want %q", got, want)
	}
}

func TestGatewayForwardsSerialFrameAndDropsConsoleText(t *testing.T) {
	gw, dev := newTestGateway(t)
	client := dialTestClient(t, gw)
	waitForClient(t, gw)

	go func() {
		_, _ = dev.Write([]byte("\x1b[32mINFO\x1b[0m console line\r\n"))
		_ = WriteFrame(dev, []byte("from-radio"), 4096)
	}()

	_ = client.SetReadDeadline(time.Now().Add(2 * time.Second))
	got, err := NewFrameReader(client, 4096).ReadFrame()
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != "from-radio" {
		t.Fatalf("client got %q, want from-radio", got)
	}
}

func TestGatewayDropsOversizeSerialFrameAndResynchronises(t *testing.T) {
	gw, dev := newTestGateway(t)
	client := dialTestClient(t, gw)
	waitForClient(t, gw)

	go func() {
		_, _ = dev.Write([]byte{frameStart0, frameStart1, 0xFF, 0xFF})
		_, _ = dev.Write([]byte("no marker here"))
		_ = WriteFrame(dev, []byte("valid"), 4096)
	}()

	_ = client.SetReadDeadline(time.Now().Add(2 * time.Second))
	got, err := NewFrameReader(client, 4096).ReadFrame()
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != "valid" {
		t.Fatalf("client got %q, want valid", got)
	}
}

func TestGatewayDropsOversizeClientFrameAndResynchronises(t *testing.T) {
	gw, dev := newTestGateway(t)
	client := dialTestClient(t, gw)
	waitForClient(t, gw)

	if _, err := client.Write([]byte{frameStart0, frameStart1, 0xFF, 0xFF}); err != nil {
		t.Fatal(err)
	}
	if _, err := client.Write([]byte("junk without a marker")); err != nil {
		t.Fatal(err)
	}
	if err := WriteFrame(client, []byte("valid"), 4096); err != nil {
		t.Fatal(err)
	}

	_ = dev.SetReadDeadline(time.Now().Add(2 * time.Second))
	got, err := NewFrameReader(dev, 4096).ReadFrame()
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != "valid" {
		t.Fatalf("serial got %q, want valid", got)
	}
}

func TestGatewayServesOneClientAtATime(t *testing.T) {
	gw, _ := newTestGateway(t)
	_ = dialTestClient(t, gw)
	waitForClient(t, gw)

	second, err := net.Dial("tcp", gw.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer second.Close()
	_ = second.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, err := second.Read(make([]byte, 1)); err == nil {
		t.Fatal("second client stayed connected")
	}
}

func TestGatewayClosesClientWhenSerialFails(t *testing.T) {
	gw, dev := newTestGateway(t)
	client := dialTestClient(t, gw)
	waitForClient(t, gw)

	_ = dev.Close()
	_ = client.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, err := client.Read(make([]byte, 1)); err == nil {
		t.Fatal("client stayed connected after the serial device failed")
	}
}
