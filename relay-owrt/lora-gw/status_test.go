package main

import (
	"encoding/json"
	"net/http/httptest"
	"testing"
)

func pbVarint(v uint64) []byte {
	var out []byte
	for v >= 0x80 {
		out = append(out, byte(v&0x7F)|0x80)
		v >>= 7
	}
	return append(out, byte(v))
}

func pbTag(field, wire int) []byte {
	return pbVarint(uint64(field<<3 | wire))
}

func pbUint(field int, value uint64) []byte {
	return append(pbTag(field, 0), pbVarint(value)...)
}

func pbBytes(field int, body []byte) []byte {
	out := pbTag(field, 2)
	out = append(out, pbVarint(uint64(len(body)))...)
	return append(out, body...)
}

func capturedFromRadio() []byte {
	myInfo := pbUint(1, 0x9254f630)
	lora := append([]byte{}, pbUint(2, 0)...)
	lora = append(lora, pbUint(3, 250)...)
	lora = append(lora, pbUint(4, 11)...)
	lora = append(lora, pbUint(5, 5)...)
	lora = append(lora, pbUint(7, 3)...)
	lora = append(lora, pbUint(8, 3)...)
	lora = append(lora, pbUint(10, 27)...)
	config := pbBytes(6, lora)
	metadata := append(pbBytes(1, []byte("2.7.26.54e0d8d")), pbUint(4, 1)...)
	metadata = append(metadata, pbUint(7, 0)...)
	metadata = append(metadata, pbUint(9, 110)...)

	var out []byte
	out = append(out, pbBytes(3, myInfo)...)
	out = append(out, pbBytes(5, config)...)
	out = append(out, pbBytes(13, metadata)...)
	return out
}

func TestStatusParsesHeltecMetadataAndConfig(t *testing.T) {
	stats := newGatewayStats("1.7.24+42", "wifi", "192.168.1.100:4403")
	stats.observeFromRadio(capturedFromRadio())
	snapshot := stats.snapshot()

	if snapshot.Version != "1.7.24+42" || snapshot.Mode != "wifi" {
		t.Fatalf("unexpected status header: %+v", snapshot)
	}
	if snapshot.FramesIn != 1 || snapshot.BytesIn == 0 {
		t.Fatalf("frame counters were not updated: %+v", snapshot)
	}
	device := snapshot.Device
	if device.Model != "HELTEC_V4" {
		t.Fatalf("model = %q, want HELTEC_V4", device.Model)
	}
	if device.Firmware != "2.7.26.54e0d8d" {
		t.Fatalf("firmware = %q", device.Firmware)
	}
	if device.Region != "EU_868" || device.Preset != "LONG_FAST" {
		t.Fatalf("region/preset = %q/%q", device.Region, device.Preset)
	}
	if device.Bandwidth != 250 || device.SpreadFactor != 11 ||
		device.CodingRate != 5 || device.HopLimit != 3 ||
		device.TxPower != 27 {
		t.Fatalf("radio config was not parsed: %+v", device)
	}
	if device.NodeNum != 0x9254f630 || !device.HasWifi || device.Role != "CLIENT" {
		t.Fatalf("node metadata was not parsed: %+v", device)
	}
}

func TestStatusHandlerExposesOnlyMetrics(t *testing.T) {
	stats := newGatewayStats("1.7.24+42", "usb", "/dev/ttyACM0")
	stats.observeFromRadio(capturedFromRadio())
	recorder := httptest.NewRecorder()
	request := httptest.NewRequest("GET", "/status", nil)
	stats.statusHandler().ServeHTTP(recorder, request)

	if recorder.Code != 200 {
		t.Fatalf("status code = %d", recorder.Code)
	}
	var body map[string]any
	if err := json.Unmarshal(recorder.Body.Bytes(), &body); err != nil {
		t.Fatalf("invalid JSON: %v", err)
	}
	if body["mode"] != "usb" || body["endpoint"] != "/dev/ttyACM0" {
		t.Fatalf("unexpected endpoint: %+v", body)
	}
	device, _ := body["device"].(map[string]any)
	if device["model"] != "HELTEC_V4" {
		t.Fatalf("unexpected device: %+v", device)
	}
	for _, forbidden := range []string{"payload", "ciphertext", "signature", "seed"} {
		if contains(recorder.Body.String(), forbidden) {
			t.Fatalf("status JSON leaks %q: %s", forbidden, recorder.Body.String())
		}
	}
}

func TestStatusIgnoresMalformedFrames(t *testing.T) {
	stats := newGatewayStats("dev", "usb", "/dev/ttyACM0")
	stats.observeFromRadio([]byte{0x1a, 0x7f, 0x01})
	stats.observeFromRadio([]byte{0xff, 0xff, 0xff})
	snapshot := stats.snapshot()
	if snapshot.FramesIn != 2 {
		t.Fatalf("framesIn = %d", snapshot.FramesIn)
	}
}

func contains(haystack, needle string) bool {
	for i := 0; i+len(needle) <= len(haystack); i++ {
		if haystack[i:i+len(needle)] == needle {
			return true
		}
	}
	return false
}

func TestHardwareModelNamesCoverHeltecV3AndV4(t *testing.T) {
	cases := map[uint64]string{
		43:  "HELTEC_V3",
		110: "HELTEC_V4",
		132: "HELTEC_V4_R8",
		999: "UNKNOWN_999",
	}
	for value, want := range cases {
		if got := hardwareModelName(value); got != want {
			t.Fatalf("hardwareModelName(%d) = %q, want %q", value, got, want)
		}
	}
}
