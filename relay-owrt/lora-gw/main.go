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

	"github.com/slavabars/soty-relay/relay-owrt/internal/mdns"
)

// version is injected by the release build: -ldflags "-X main.version=X.Y.Z+N".
var version = "dev"

const usage = `Usage: dtm_lora_gw [options]

Expose a USB Meshtastic node as a clean TCP Stream API for the Soty LoRa
transport. The device's console output is filtered out, and only framed
protobuf messages reach the client. One client at a time. The gateway also
advertises _meshtastic._tcp on the LAN, so the Soty app can find a node that
has no Wi-Fi of its own.

Options:
  --connection <usb|wifi> upstream type (default usb)
  --device <path>        USB serial device (default /dev/ttyACM0)
  --baud <n>             nominal serial speed (default 115200)
  --host <addr>          Meshtastic node address in wifi mode
  --device-port <port>   Meshtastic TCP port in wifi mode (default 4403)
  --listen <addr>        bind address for the local API (default 0.0.0.0)
  --port <port>          local API port (default 4403)
  --status-listen <addr> status listener address (default 127.0.0.1)
  --status-port <port>   status port, 0 disables (default 4404)
  --max-frame <bytes>    largest accepted frame (default 4096)
  --reconnect <duration> upstream retry interval (default 2s)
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

	connection := fs.String("connection", "usb", "upstream: usb or wifi")
	device := fs.String("device", "/dev/ttyACM0", "USB serial device")
	baud := fs.Int("baud", 115200, "nominal serial speed")
	host := fs.String("host", "", "Meshtastic node address in wifi mode")
	devicePort := fs.Int("device-port", 4403, "Meshtastic TCP port in wifi mode")
	listen := fs.String("listen", "0.0.0.0", "bind address")
	port := fs.Int("port", 4403, "TCP port")
	statusListen := fs.String("status-listen", "127.0.0.1", "status bind address")
	statusPort := fs.Int("status-port", 4404, "status port, 0 disables")
	maxFrame := fs.Int("max-frame", defaultMaxFrameBytes, "largest accepted frame")
	reconnect := fs.Duration("reconnect", defaultReconnectWait, "upstream retry interval")
	showVersion := fs.Bool("version", false, "print the version and exit")

	if err := fs.Parse(args); err != nil {
		return err
	}
	if *showVersion {
		_, _ = fmt.Fprintln(stdout, version)
		return nil
	}
	if *connection != "usb" && *connection != "wifi" {
		return fmt.Errorf("connection must be usb or wifi")
	}
	if *connection == "wifi" && *host == "" {
		return fmt.Errorf("host is required in wifi mode")
	}
	if *port < 0 || *port > 65535 {
		return fmt.Errorf("port %d is out of range", *port)
	}
	if *devicePort <= 0 || *devicePort > 65535 {
		return fmt.Errorf("device-port %d is out of range", *devicePort)
	}
	if *statusPort < 0 || *statusPort > 65535 {
		return fmt.Errorf("status-port %d is out of range", *statusPort)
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
		Connection:   *connection,
		Device:       *device,
		Baud:         *baud,
		Host:         *host,
		DevicePort:   *devicePort,
		Listen:       *listen,
		Port:         *port,
		StatusListen: *statusListen,
		StatusPort:   *statusPort,
		MaxFrame:     *maxFrame,
		Reconnect:    *reconnect,
		Version:      version,
	}

	// A phone browses _meshtastic._tcp to find a node. A USB-attached Heltec
	// has no Wi-Fi of its own, so the gateway advertises the service on its
	// behalf. Best-effort: a router without multicast still serves the TCP
	// API, and the operator can still type the address by hand.
	if adv, err := mdns.Start(mdns.Config{
		Port:     cfg.Port,
		Version:  version,
		Service:  mdns.MeshtasticServiceName,
		Instance: "Soty LoRa gateway." + mdns.MeshtasticServiceName,
		Host:     "soty-lora.local",
		TXT:      []string{"gateway=soty"},
	}); err != nil {
		logger.Printf("[lora-gw] mdns disabled: %v", err)
	} else {
		defer adv.Close()
		logger.Printf("[lora-gw] mdns %s on port %d",
			mdns.MeshtasticServiceName, cfg.Port)
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	return NewGateway(cfg, logger).Run(ctx)
}
