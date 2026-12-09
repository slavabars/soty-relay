// Package mdns advertises this relay on the local network as
// `_soty._tcp.local`, so a Soty client on the same Wi-Fi can offer it without
// a central directory. Only one-shot queries are answered, by unicast: the
// relay keeps no cache and sends no unsolicited traffic.
package mdns

import (
	"encoding/binary"
	"fmt"
	"net"
	"strings"
	"sync"
	"time"
)

// Config is what the host publishes.
type Config struct {
	Port     int
	EdPubKey string // 32-byte Ed25519 public key, lowercase hex
	Version  string
	Path     string

	// Service is the DNS-SD service to answer. Empty keeps the relay service;
	// the LoRa gateway sets "_meshtastic._tcp.local" so a phone can find it.
	Service string
	// Instance overrides the DNS-SD instance name.
	Instance string
	// Host overrides the SRV target host name.
	Host string
	// TXT adds entries after the standard ones (e.g. "node=...").
	TXT []string
}

// ServiceName is the DNS-SD service relay clients query for.
const ServiceName = "_soty._tcp.local"

// MeshtasticServiceName is the service a Meshtastic node (or our USB-to-TCP
// gateway) advertises, which the Soty app browses for LoRa discovery.
const MeshtasticServiceName = "_meshtastic._tcp.local"

const (
	defaultInstance = "Soty relay." + ServiceName
	defaultHostName = "soty-relay.local"
	maxAnswers      = 64
)

func (c Config) service() string {
	if c.Service != "" {
		return c.Service
	}
	return ServiceName
}

func (c Config) instance() string {
	if c.Instance != "" {
		return c.Instance
	}
	return "Soty relay." + c.service()
}

func (c Config) host() string {
	if c.Host != "" {
		return c.Host
	}
	return defaultHostName
}

// Advertiser answers mDNS queries on every multicast-capable IPv4 interface.
type Advertiser struct {
	cfg       Config
	conns     []*net.UDPConn
	closed    chan struct{}
	wg        sync.WaitGroup
	mu        sync.Mutex
	windowSec int64
	answers   int
}

// maxAnswersPerSecond bounds responses, so a query flood cannot turn the relay
// into a packet amplifier or keep the LAN busy.
const maxAnswersPerSecond = 20

// Start joins the mDNS group on every usable interface and answers queries.
// A relay that cannot join multicast still runs: the caller logs the error and
// continues, because LAN discovery is an optional convenience.
func Start(cfg Config) (*Advertiser, error) {
	if cfg.Port <= 0 || cfg.Port > 65535 {
		return nil, fmt.Errorf("mdns: invalid port %d", cfg.Port)
	}
	// The relay's service carries the pinned Ed25519 key; a Meshtastic node
	// has no such key, so its service is advertised without one.
	if cfg.service() == ServiceName && len(cfg.EdPubKey) != 64 {
		return nil, fmt.Errorf("mdns: invalid ed25519 key")
	}
	group := &net.UDPAddr{IP: net.IPv4(224, 0, 0, 251), Port: 5353}
	a := &Advertiser{cfg: cfg, closed: make(chan struct{})}
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil, err
	}
	wan := defaultRouteInterface()
	for i := range ifaces {
		iface := ifaces[i]
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagMulticast == 0 {
			continue
		}
		if !usefulInterface(iface.Name) || iface.Name == wan {
			continue
		}
		// Only interfaces with an IPv4 address can serve a client: a bridge
		// parent or a bridged Wi-Fi slave has none and would only duplicate
		// answers.
		if len(interfaceIPv4(&iface)) == 0 {
			continue
		}
		conn, err := net.ListenMulticastUDP("udp4", &iface, group)
		if err != nil {
			continue
		}
		a.conns = append(a.conns, conn)
		a.wg.Add(1)
		go a.serve(conn)
		if len(a.conns) >= 4 {
			break
		}
	}
	if len(a.conns) == 0 {
		return nil, fmt.Errorf("mdns: no multicast interface")
	}
	return a, nil
}

// Close stops answering queries.
func (a *Advertiser) Close() {
	select {
	case <-a.closed:
		return
	default:
	}
	close(a.closed)
	for _, conn := range a.conns {
		_ = conn.Close()
	}
	a.wg.Wait()
}

func (a *Advertiser) allowAnswer() bool {
	now := time.Now().Unix()
	a.mu.Lock()
	defer a.mu.Unlock()
	if now != a.windowSec {
		a.windowSec = now
		a.answers = 0
	}
	if a.answers >= maxAnswersPerSecond {
		return false
	}
	a.answers++
	return true
}

func (a *Advertiser) serve(conn *net.UDPConn) {
	defer a.wg.Done()
	buf := make([]byte, 1500)
	for {
		n, src, err := conn.ReadFromUDP(buf)
		if err != nil {
			return
		}
		if !QueriesService(buf[:n], a.cfg.service()) || !a.allowAnswer() {
			continue
		}
		answer := Answer(a.cfg, LocalAddresses(), 120)
		_, _ = conn.WriteToUDP(answer, src)
	}
}

// LocalAddresses returns up to four non-loopback IPv4 addresses.
func LocalAddresses() []string {
	out := make([]string, 0, 4)
	ifaces, err := net.Interfaces()
	if err != nil {
		return out
	}
	wan := defaultRouteInterface()
	seen := map[string]bool{}
	for i := range ifaces {
		iface := ifaces[i]
		if !usefulInterface(iface.Name) || iface.Name == wan {
			continue
		}
		for _, text := range interfaceIPv4(&iface) {
			if seen[text] {
				continue
			}
			seen[text] = true
			out = append(out, text)
			if len(out) == 4 {
				return out
			}
		}
	}
	return out
}

// interfaceIPv4 returns the global unicast IPv4 addresses of an interface.
func interfaceIPv4(iface *net.Interface) []string {
	addrs, err := iface.Addrs()
	if err != nil {
		return nil
	}
	out := make([]string, 0, 2)
	for _, addr := range addrs {
		ipnet, ok := addr.(*net.IPNet)
		if !ok || ipnet.IP.IsLoopback() || ipnet.IP.IsLinkLocalUnicast() {
			continue
		}
		if ip := ipnet.IP.To4(); ip != nil {
			out = append(out, ip.String())
		}
	}
	return out
}

// defaultRouteInterface names the interface the default route leaves through
// (the WAN on a router), so the relay never answers multicast from there.
func defaultRouteInterface() string {
	conn, err := net.Dial("udp4", "8.8.8.8:53")
	if err != nil {
		return ""
	}
	defer conn.Close()
	local, ok := conn.LocalAddr().(*net.UDPAddr)
	if !ok {
		return ""
	}
	ifaces, err := net.Interfaces()
	if err != nil {
		return ""
	}
	for i := range ifaces {
		for _, text := range interfaceIPv4(&ifaces[i]) {
			if text == local.IP.String() {
				return ifaces[i].Name
			}
		}
	}
	return ""
}

// QueriesService reports whether msg is a DNS query (not a response) that asks
// for service. The parser is bounded and ignores malformed packets.
func QueriesService(msg []byte, service string) bool {
	if len(msg) < 12 {
		return false
	}
	if msg[2]&0x80 != 0 {
		return false // response
	}
	questions := int(binary.BigEndian.Uint16(msg[4:6]))
	if questions == 0 || questions > 16 {
		return false
	}
	offset := 12
	for i := 0; i < questions; i++ {
		name, next, ok := readName(msg, offset)
		if !ok {
			return false
		}
		offset = next
		if offset+4 > len(msg) {
			return false
		}
		offset += 4
		if name == service {
			return true
		}
	}
	return false
}

// Answer builds the DNS-SD response: PTR, SRV, TXT and one A per address.
func Answer(cfg Config, addresses []string, ttl uint32) []byte {
	path := cfg.Path
	if path == "" && cfg.service() == ServiceName {
		path = "/ws"
	}
	entries := make([]string, 0, 5+len(cfg.TXT))
	if cfg.EdPubKey != "" {
		entries = append(entries, "ed="+cfg.EdPubKey)
	}
	if cfg.Version != "" {
		entries = append(entries, "v="+cfg.Version)
	}
	if path != "" {
		entries = append(entries, "path="+path)
	}
	entries = append(entries, cfg.TXT...)
	txt := encodeTXT(entries)
	if len(addresses) > 4 {
		addresses = addresses[:4]
	}
	answers := 3 + len(addresses)
	if answers > maxAnswers {
		return nil
	}
	service := cfg.service()
	instance := cfg.instance()
	host := cfg.host()
	msg := make([]byte, 12, 512)
	msg[2] = 0x84 // authoritative response
	msg[3] = 0x00
	binary.BigEndian.PutUint16(msg[4:6], 0)
	binary.BigEndian.PutUint16(msg[6:8], uint16(answers))
	msg = appendRecord(msg, service, 12, ptrData(instance), ttl)
	srv := []byte{0, 0, 0, 0, byte(cfg.Port >> 8), byte(cfg.Port)}
	srv = append(srv, encodeName(host)...)
	msg = appendRecord(msg, instance, 33, srv, ttl)
	msg = appendRecord(msg, instance, 16, txt, ttl)
	for _, address := range addresses {
		ip := net.ParseIP(address).To4()
		if ip == nil {
			continue
		}
		msg = appendRecord(msg, host, 1, ip, ttl)
	}
	return msg
}

func ptrData(name string) []byte { return encodeName(name) }

// usefulInterface excludes container bridges, which are not a LAN a phone
// could reach.
func usefulInterface(name string) bool {
	switch {
	case strings.HasPrefix(name, "docker"),
		strings.HasPrefix(name, "podman"),
		strings.HasPrefix(name, "veth"),
		strings.HasPrefix(name, "virbr"),
		strings.HasPrefix(name, "pppoe"),
		strings.HasPrefix(name, "wwan"),
		strings.HasPrefix(name, "wan"),
		strings.HasPrefix(name, "tun"),
		strings.HasPrefix(name, "wg"),
		name == "lxcbr0":
		return false
	}
	// Docker's bridges are `br-<12 hex>`; the router's LAN bridge is `br-lan`
	// and must stay discoverable.
	if strings.HasPrefix(name, "br-") && len(name) == 15 {
		hexOnly := true
		for _, r := range name[3:] {
			if !((r >= '0' && r <= '9') || (r >= 'a' && r <= 'f')) {
				hexOnly = false
				break
			}
		}
		if hexOnly {
			return false
		}
	}
	return true
}

func encodeName(name string) []byte {
	out := make([]byte, 0, len(name)+2)
	for _, label := range strings.Split(strings.TrimSuffix(name, "."), ".") {
		if label == "" || len(label) > 63 {
			continue
		}
		out = append(out, byte(len(label)))
		out = append(out, label...)
	}
	return append(out, 0)
}

func encodeTXT(entries []string) []byte {
	out := make([]byte, 0, 128)
	for _, entry := range entries {
		if len(entry) > 255 {
			continue
		}
		out = append(out, byte(len(entry)))
		out = append(out, entry...)
	}
	return out
}

func appendRecord(dst []byte, name string, rrtype uint16, data []byte, ttl uint32) []byte {
	dst = append(dst, encodeName(name)...)
	dst = binary.BigEndian.AppendUint16(dst, rrtype)
	dst = binary.BigEndian.AppendUint16(dst, 1) // IN
	dst = binary.BigEndian.AppendUint32(dst, ttl)
	dst = binary.BigEndian.AppendUint16(dst, uint16(len(data)))
	return append(dst, data...)
}

// readName decodes one DNS name, following compression pointers with a depth
// limit, and returns the offset just past the name in the original message.
func readName(msg []byte, offset int) (string, int, bool) {
	labels := make([]string, 0, 4)
	end := -1
	depth := 0
	for {
		if offset >= len(msg) {
			return "", 0, false
		}
		length := int(msg[offset])
		offset++
		if length == 0 {
			break
		}
		if length&0xC0 == 0xC0 {
			if offset >= len(msg) || depth >= 8 {
				return "", 0, false
			}
			pointer := (length&0x3F)<<8 | int(msg[offset])
			offset++
			if end < 0 {
				end = offset
			}
			offset = pointer
			depth++
			continue
		}
		if length > 63 || offset+length > len(msg) {
			return "", 0, false
		}
		labels = append(labels, strings.ToLower(string(msg[offset:offset+length])))
		offset += length
	}
	if end < 0 {
		end = offset
	}
	return strings.Join(labels, "."), end, true
}
