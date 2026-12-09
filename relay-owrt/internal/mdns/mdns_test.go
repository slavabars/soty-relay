package mdns

import (
	"bytes"
	"encoding/binary"
	"strings"
	"testing"
)

func testCfg() Config {
	return Config{
		Port:     3100,
		EdPubKey: strings.Repeat("a", 64),
		Version:  "1.7.23+41",
		Path:     "/ws",
	}
}

func query(service string) []byte {
	msg := make([]byte, 12)
	binary.BigEndian.PutUint16(msg[4:6], 1)
	msg = append(msg, encodeName(service)...)
	return append(msg, 0, 12, 0, 1)
}

func TestAnswerCarriesPinPortPathAndAddress(t *testing.T) {
	msg := Answer(testCfg(), []string{"192.168.1.1"}, 120)
	if len(msg) == 0 {
		t.Fatal("empty answer")
	}
	if got := binary.BigEndian.Uint16(msg[6:8]); got != 4 {
		t.Fatalf("answers = %d, want 4", got)
	}
	for _, want := range [][]byte{
		[]byte("ed=" + strings.Repeat("a", 64)),
		[]byte("v=1.7.23+41"),
		[]byte("path=/ws"),
		{192, 168, 1, 1},
		{0x0C, 0x1C}, // port 3100 in the SRV record
	} {
		if !bytes.Contains(msg, want) {
			t.Fatalf("answer misses %q", want)
		}
	}
}

func TestAnswerAdvertisesTheMeshtasticService(t *testing.T) {
	cfg := Config{
		Port:     4403,
		Version:  "1.7.25+43",
		Service:  MeshtasticServiceName,
		Instance: "Soty LoRa gateway." + MeshtasticServiceName,
		Host:     "soty-lora.local",
		TXT:      []string{"node=2455041584"},
	}
	msg := Answer(cfg, []string{"192.168.1.1"}, 120)
	if len(msg) == 0 {
		t.Fatal("empty answer")
	}
	for _, want := range [][]byte{
		encodeName(MeshtasticServiceName),
		[]byte("v=1.7.25+43"),
		[]byte("node=2455041584"),
		{192, 168, 1, 1},
		{0x11, 0x33}, // port 4403 in the SRV record
	} {
		if !bytes.Contains(msg, want) {
			t.Fatalf("answer misses %q", want)
		}
	}
	if bytes.Contains(msg, []byte("ed=")) {
		t.Fatal("a Meshtastic service must not carry a relay key")
	}
	if QueriesService(query(MeshtasticServiceName), MeshtasticServiceName) != true {
		t.Fatal("the Meshtastic service query is not recognised")
	}
}

func TestQueriesServiceAcceptsQueryRejectsResponse(t *testing.T) {
	q := query(ServiceName)
	if !QueriesService(q, ServiceName) {
		t.Fatal("query not recognised")
	}
	if QueriesService(q, "_meshtastic._tcp.local") {
		t.Fatal("unrelated service matched")
	}
	if QueriesService(Answer(testCfg(), []string{"192.168.1.1"}, 120),
		ServiceName) {
		t.Fatal("a response must not be treated as a query")
	}
	if QueriesService([]byte{0, 1}, ServiceName) {
		t.Fatal("a short datagram must be ignored")
	}
	if QueriesService(q[:15], ServiceName) {
		t.Fatal("a truncated query must be ignored")
	}
}

func TestAnswerRefusesAnInvalidKey(t *testing.T) {
	if _, err := Start(Config{Port: 3100, EdPubKey: "short"}); err == nil {
		t.Fatal("expected an error for a short key")
	}
}

func TestUsefulInterfaceKeepsTheLanBridge(t *testing.T) {
	for _, name := range []string{"br-lan", "wlan0", "eth0", "wlp2s0"} {
		if !usefulInterface(name) {
			t.Fatalf("%s must be advertised on", name)
		}
	}
	for _, name := range []string{
		"wan", "pppoe-wan", "wwan0", "tun0", "wg0", "docker0",
		"veth12ab", "virbr0", "br-0123456789ab", "lxcbr0",
	} {
		if usefulInterface(name) {
			t.Fatalf("%s must not be advertised on", name)
		}
	}
}

func TestLocalAddressesSkipsLoopback(t *testing.T) {
	for _, address := range LocalAddresses() {
		if address == "127.0.0.1" {
			t.Fatal("loopback address advertised")
		}
	}
}
