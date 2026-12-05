package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strconv"
	"sync"
	"time"
)

// gatewayStats is a metadata-only view of the modem link. It never stores or
// exposes frame payloads, keys or envelope contents; only counters, the node
// model/firmware and the radio configuration shown by the LuCI panel.
type gatewayStats struct {
	mu        sync.Mutex
	startedAt time.Time
	version   string
	mode      string
	endpoint  string
	upstream  bool
	client    bool
	opens     uint64
	errors    uint64
	framesIn  uint64
	framesOut uint64
	bytesIn   uint64
	bytesOut  uint64
	lastError string
	lastAt    time.Time
	device    deviceInfo
}

type deviceInfo struct {
	nodeNum      uint64
	model        string
	firmware     string
	region       string
	preset       string
	bandwidth    uint64
	spreadFactor uint64
	codingRate   uint64
	hopLimit     uint64
	txPower      uint64
	role         string
	hasWifi      bool
}

func newGatewayStats(version, mode, endpoint string) *gatewayStats {
	return &gatewayStats{
		startedAt: time.Now(),
		version:   version,
		mode:      mode,
		endpoint:  endpoint,
	}
}

func (s *gatewayStats) deviceKnown() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.device.model != "" || s.device.firmware != "" || s.device.nodeNum != 0
}

func (s *gatewayStats) setEndpoint(endpoint string) {
	s.mu.Lock()
	s.endpoint = endpoint
	s.mu.Unlock()
}

func (s *gatewayStats) setUpstream(open bool) {
	s.mu.Lock()
	s.upstream = open
	if open {
		s.opens++
	}
	s.mu.Unlock()
}

func (s *gatewayStats) setClient(connected bool) {
	s.mu.Lock()
	s.client = connected
	s.mu.Unlock()
}

func (s *gatewayStats) fail(err error) {
	if err == nil {
		return
	}
	s.mu.Lock()
	s.errors++
	s.lastError = err.Error()
	s.lastAt = time.Now()
	s.mu.Unlock()
}

func (s *gatewayStats) observeFromRadio(payload []byte) {
	s.mu.Lock()
	s.framesIn++
	s.bytesIn += uint64(len(payload) + frameHeaderSize)
	s.mu.Unlock()
	s.parseFromRadio(payload)
}

func (s *gatewayStats) observeToRadio(payload []byte) {
	s.mu.Lock()
	s.framesOut++
	s.bytesOut += uint64(len(payload) + frameHeaderSize)
	s.mu.Unlock()
}

func (s *gatewayStats) parseFromRadio(payload []byte) {
	r := &pbReader{data: payload}
	for r.more() {
		field, wire, err := r.tag()
		if err != nil {
			return
		}
		switch {
		case field == 3 && wire == 2:
			body, err := r.bytes()
			if err != nil {
				return
			}
			s.parseMyInfo(body)
		case field == 5 && wire == 2:
			body, err := r.bytes()
			if err != nil {
				return
			}
			s.parseConfig(body)
		case field == 13 && wire == 2:
			body, err := r.bytes()
			if err != nil {
				return
			}
			s.parseMetadata(body)
		default:
			if err := r.skip(wire); err != nil {
				return
			}
		}
	}
}

func (s *gatewayStats) parseMyInfo(payload []byte) {
	r := &pbReader{data: payload}
	for r.more() {
		field, wire, err := r.tag()
		if err != nil {
			return
		}
		if field == 1 && wire == 0 {
			value, err := r.varint()
			if err != nil {
				return
			}
			s.mu.Lock()
			s.device.nodeNum = value
			s.mu.Unlock()
			continue
		}
		if err := r.skip(wire); err != nil {
			return
		}
	}
}

func (s *gatewayStats) parseConfig(payload []byte) {
	r := &pbReader{data: payload}
	for r.more() {
		field, wire, err := r.tag()
		if err != nil {
			return
		}
		if field == 6 && wire == 2 {
			body, err := r.bytes()
			if err != nil {
				return
			}
			s.parseLoRa(body)
			continue
		}
		if err := r.skip(wire); err != nil {
			return
		}
	}
}

func (s *gatewayStats) parseLoRa(payload []byte) {
	var region, preset, bandwidth, sf, cr, hop, power uint64
	r := &pbReader{data: payload}
	for r.more() {
		field, wire, err := r.tag()
		if err != nil {
			return
		}
		if wire != 0 {
			if err := r.skip(wire); err != nil {
				return
			}
			continue
		}
		value, err := r.varint()
		if err != nil {
			return
		}
		switch field {
		case 2:
			preset = value
		case 3:
			bandwidth = value
		case 4:
			sf = value
		case 5:
			cr = value
		case 7:
			region = value
		case 8:
			hop = value
		case 10:
			power = value
		}
	}
	s.mu.Lock()
	s.device.region = regionName(region)
	s.device.preset = presetName(preset)
	s.device.bandwidth = bandwidth
	s.device.spreadFactor = sf
	s.device.codingRate = cr
	s.device.hopLimit = hop
	s.device.txPower = power
	s.mu.Unlock()
}

func (s *gatewayStats) parseMetadata(payload []byte) {
	var firmware, model, role string
	var hwModel uint64
	var hasWifi bool
	r := &pbReader{data: payload}
	for r.more() {
		field, wire, err := r.tag()
		if err != nil {
			return
		}
		switch {
		case field == 1 && wire == 2:
			value, err := r.string()
			if err != nil {
				return
			}
			firmware = value
		case field == 4 && wire == 0:
			value, err := r.varint()
			if err != nil {
				return
			}
			hasWifi = value != 0
		case field == 7 && wire == 0:
			value, err := r.varint()
			if err != nil {
				return
			}
			role = roleName(value)
		case field == 9 && wire == 0:
			value, err := r.varint()
			if err != nil {
				return
			}
			hwModel = value
			model = hardwareModelName(value)
		default:
			if err := r.skip(wire); err != nil {
				return
			}
		}
	}
	s.mu.Lock()
	s.device.firmware = firmware
	s.device.model = model
	s.device.role = role
	s.device.hasWifi = hasWifi
	_ = hwModel
	s.mu.Unlock()
}

type statusPayload struct {
	OK            bool       `json:"ok"`
	TS            int64      `json:"ts"`
	Version       string     `json:"version"`
	Mode          string     `json:"mode"`
	Endpoint      string     `json:"endpoint"`
	Upstream      bool       `json:"upstream"`
	Client        bool       `json:"client"`
	UptimeSeconds int64      `json:"uptimeSeconds"`
	Opens         uint64     `json:"opens"`
	Errors        uint64     `json:"errors"`
	FramesIn      uint64     `json:"framesIn"`
	FramesOut     uint64     `json:"framesOut"`
	BytesIn       uint64     `json:"bytesIn"`
	BytesOut      uint64     `json:"bytesOut"`
	LastError     string     `json:"lastError,omitempty"`
	LastErrorAt   int64      `json:"lastErrorAt,omitempty"`
	Device        deviceView `json:"device"`
}

type deviceView struct {
	NodeNum      uint64 `json:"nodeNum"`
	Model        string `json:"model"`
	Firmware     string `json:"firmware"`
	Region       string `json:"region"`
	Preset       string `json:"preset"`
	Bandwidth    uint64 `json:"bandwidth"`
	SpreadFactor uint64 `json:"spreadFactor"`
	CodingRate   uint64 `json:"codingRate"`
	HopLimit     uint64 `json:"hopLimit"`
	TxPower      uint64 `json:"txPower"`
	Role         string `json:"role"`
	HasWifi      bool   `json:"hasWifi"`
}

func (s *gatewayStats) snapshot() statusPayload {
	s.mu.Lock()
	defer s.mu.Unlock()
	var lastAt int64
	if !s.lastAt.IsZero() {
		lastAt = s.lastAt.UnixMilli()
	}
	return statusPayload{
		OK:            true,
		TS:            time.Now().UnixMilli(),
		Version:       s.version,
		Mode:          s.mode,
		Endpoint:      s.endpoint,
		Upstream:      s.upstream,
		Client:        s.client,
		UptimeSeconds: int64(time.Since(s.startedAt).Seconds()),
		Opens:         s.opens,
		Errors:        s.errors,
		FramesIn:      s.framesIn,
		FramesOut:     s.framesOut,
		BytesIn:       s.bytesIn,
		BytesOut:      s.bytesOut,
		LastError:     s.lastError,
		LastErrorAt:   lastAt,
		Device: deviceView{
			NodeNum:      s.device.nodeNum,
			Model:        s.device.model,
			Firmware:     s.device.firmware,
			Region:       s.device.region,
			Preset:       s.device.preset,
			Bandwidth:    s.device.bandwidth,
			SpreadFactor: s.device.spreadFactor,
			CodingRate:   s.device.codingRate,
			HopLimit:     s.device.hopLimit,
			TxPower:      s.device.txPower,
			Role:         s.device.role,
			HasWifi:      s.device.hasWifi,
		},
	}
}

func (s *gatewayStats) statusHandler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/status", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		_ = json.NewEncoder(w).Encode(s.snapshot())
	})
	return mux
}

// pbReader is a minimal, bounded protobuf reader for the metadata frames the
// panel needs. It never allocates from an untrusted length without a bounds
// check.
type pbReader struct {
	data []byte
	i    int
}

func (r *pbReader) more() bool { return r.i < len(r.data) }

func (r *pbReader) tag() (int, int, error) {
	v, err := r.varint()
	if err != nil {
		return 0, 0, err
	}
	return int(v >> 3), int(v & 7), nil
}

func (r *pbReader) varint() (uint64, error) {
	var out uint64
	var shift uint
	for {
		if r.i >= len(r.data) {
			return 0, fmt.Errorf("truncated varint")
		}
		b := r.data[r.i]
		r.i++
		out |= uint64(b&0x7F) << shift
		if b&0x80 == 0 {
			return out, nil
		}
		shift += 7
		if shift > 63 {
			return 0, fmt.Errorf("varint is too long")
		}
	}
}

func (r *pbReader) bytes() ([]byte, error) {
	n, err := r.varint()
	if err != nil {
		return nil, err
	}
	if n > uint64(len(r.data)-r.i) {
		return nil, fmt.Errorf("truncated bytes")
	}
	out := r.data[r.i : r.i+int(n)]
	r.i += int(n)
	return out, nil
}

func (r *pbReader) string() (string, error) {
	b, err := r.bytes()
	if err != nil {
		return "", err
	}
	return string(b), nil
}

func (r *pbReader) skip(wire int) error {
	switch wire {
	case 0:
		_, err := r.varint()
		return err
	case 1:
		return r.advance(8)
	case 2:
		_, err := r.bytes()
		return err
	case 5:
		return r.advance(4)
	default:
		return fmt.Errorf("unsupported wire type %d", wire)
	}
}

func (r *pbReader) advance(n int) error {
	if n < 0 || n > len(r.data)-r.i {
		return fmt.Errorf("truncated field")
	}
	r.i += n
	return nil
}

func hardwareModelName(v uint64) string {
	switch v {
	case 43:
		return "HELTEC_V3"
	case 44:
		return "HELTEC_WSL_V3"
	case 110:
		return "HELTEC_V4"
	case 132:
		return "HELTEC_V4_R8"
	case 53:
		return "HELTEC_HT62"
	case 5:
		return "HELTEC_V2_0"
	case 10:
		return "HELTEC_V2_1"
	case 11:
		return "HELTEC_V1"
	default:
		return "UNKNOWN_" + strconv.FormatUint(v, 10)
	}
}

func regionName(v uint64) string {
	names := []string{
		"UNSET", "US", "EU_433", "EU_868", "CN", "JP", "ANZ", "KR",
		"TW", "RU", "IN", "NZ_865", "TH", "LORA_24", "UA_433", "UA_868",
		"MY_433", "MY_919", "SG_923", "PH_433", "PH_868", "PH_915",
		"ANZ_433", "KZ_433", "KZ_863", "NP_865", "BR_902", "ITU1_2M",
		"ITU2_2M", "EU_866", "EU_874", "EU_917", "EU_N_868", "ITU3_2M",
	}
	if v < uint64(len(names)) {
		return names[v]
	}
	return "UNKNOWN_" + strconv.FormatUint(v, 10)
}

func presetName(v uint64) string {
	names := []string{
		"LONG_FAST", "LONG_SLOW", "VERY_LONG_SLOW", "MEDIUM_SLOW",
		"MEDIUM_FAST", "SHORT_SLOW", "SHORT_FAST", "LONG_MODERATE",
		"SHORT_TURBO", "LONG_TURBO", "LITE_FAST", "LITE_SLOW",
		"NARROW_FAST", "NARROW_SLOW",
	}
	if v < uint64(len(names)) {
		return names[v]
	}
	return "UNKNOWN_" + strconv.FormatUint(v, 10)
}

func roleName(v uint64) string {
	names := []string{
		"CLIENT", "CLIENT_MUTE", "ROUTER", "ROUTER_CLIENT", "REPEATER",
		"TRACKER", "SENSOR", "TAK", "CLIENT_HIDDEN", "LOST_AND_FOUND",
		"TAK_TRACKER", "ROUTER_LATE", "CLIENT_BASE",
	}
	if v < uint64(len(names)) {
		return names[v]
	}
	return "UNKNOWN_" + strconv.FormatUint(v, 10)
}

// encodeWantConfig asks the Meshtastic node for my_info, metadata, config and
// channels. The gateway sends this once per upstream open so the LuCI panel
// has model/firmware/radio data even before an app connects.
func encodeWantConfig(id uint32) []byte {
	out := []byte{0x18} // field 3, wire type 0 (want_config_id)
	v := uint64(id)
	for v >= 0x80 {
		out = append(out, byte(v&0x7F)|0x80)
		v >>= 7
	}
	return append(out, byte(v))
}
