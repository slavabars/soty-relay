// Command dtm_lora_gw exposes a USB-attached Meshtastic node as a clean TCP
// Stream API on the LAN. It is a modem for the Soty LoRa transport: Soty
// envelopes travel as opaque PRIVATE_APP payloads, and the gateway never sees
// plaintext, keys or identity material.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"os/signal"
	"syscall"
)

// version is injected by the release build: -ldflags "-X main.version=X.Y.Z+N".
var version = "dev"

const usage = `Usage: dtm_lora_gw [options]

Expose a USB Meshtastic node as a clean TCP Stream API for the Soty LoRa
transport. The device's console output is filtered out, and only framed
protobuf messages reach the client. One client at a time.

Options:
  --device <path>        serial device (default /dev/ttyACM0)
  --baud <n>             nominal serial speed (default 115200)
  --listen <addr>        bind address (default 0.0.0.0)
  --port <port>          TCP port (default 4403)
  --max-frame <bytes>    largest accepted frame (default 4096)
  --reconnect <duration> serial retry interval (default 2s)
  --version              print the version and exit
`

func main() {
	if err := run(os.Args[1:], os.Stdout, os.Stderr); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return
		}
		fmt.Fprintln(os.Stderr, "dtm_lora_gw:", err)
		os.Exit(1)
	}
}

func run(args []string, stdout, stderr io.Writer) error {
	fs := flag.NewFlagSet("dtm_lora_gw", flag.ContinueOnError)
	fs.SetOutput(stderr)
	fs.Usage = func() { _, _ = fmt.Fprint(stderr, usage) }

	device := fs.String("device", "/dev/ttyACM0", "serial device")
	baud := fs.Int("baud", 115200, "nominal serial speed")
	listen := fs.String("listen", "0.0.0.0", "bind address")
	port := fs.Int("port", 4403, "TCP port")
	maxFrame := fs.Int("max-frame", defaultMaxFrameBytes, "largest accepted frame")
	reconnect := fs.Duration("reconnect", defaultReconnectWait, "serial retry interval")
	showVersion := fs.Bool("version", false, "print the version and exit")

	if err := fs.Parse(args); err != nil {
		return err
	}
	if *showVersion {
		_, _ = fmt.Fprintln(stdout, version)
		return nil
	}
	if *port < 0 || *port > 65535 {
		return fmt.Errorf("port %d is out of range", *port)
	}
	if *maxFrame <= 0 || *maxFrame > maxWireFrame {
		return fmt.Errorf("max-frame %d is out of range", *maxFrame)
	}
	if *baud <= 0 {
		return fmt.Errorf("baud %d is out of range", *baud)
	}
	if *reconnect <= 0 {
		return fmt.Errorf("reconnect %s is out of range", *reconnect)
	}

	logger := log.New(stderr, "dtm_lora_gw: ", log.LstdFlags)
	cfg := Config{
		Device:    *device,
		Baud:      *baud,
		Listen:    *listen,
		Port:      *port,
		MaxFrame:  *maxFrame,
		Reconnect: *reconnect,
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	return NewGateway(cfg, logger).Run(ctx)
}
