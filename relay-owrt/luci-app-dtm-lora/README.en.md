[Русский](README.md) · **English**

# luci-app-dtm-lora — Soty LoRa gateway panel

`luci-app-dtm-lora` is the noarch LuCI package for `dtm_lora_gw`. It shows the Meshtastic node (Heltec V3/V4) state, frame and byte metrics, USB/Wi-Fi mode, model, firmware, region and preset. The settings form covers only the gateway; the relay is configured on its own page.

## Install

```sh
opkg install dtm_lora_gw_<version>-1_<arch>.ipk
opkg install luci-app-dtm-lora_<version>-1_all.ipk
```

Then open **LuCI → Services → Soty radio**. Relay settings are on the separate **Soty relay** page (or in `/etc/config/dtm_relay`); the radio page links to it and never writes `dtm_relay` or restarts the relay.

## Settings

| Option | Default | Meaning |
| --- | --- | --- |
| `enabled` | `1` | Start the gateway on boot |
| `connection` | `usb` | `usb` for a Heltec attached to the router; `wifi` connects to the node TCP 4403 |
| `device` | `/dev/ttyACM0` | Heltec V3/V4 serial device |
| `baud` | `115200` | Nominal USB/UART speed |
| `host` | empty | Meshtastic node address in Wi-Fi mode |
| `device_port` | `4403` | Meshtastic TCP port |
| `listen` | `0.0.0.0` | Local API address for the app |
| `port` | `4403` | Local API port |
| `status_listen` | `127.0.0.1` | Read-only `/status` address for the panel |
| `status_port` | `4404` | `/status` port; `0` disables metrics |
| `max_frame` | `4096` | Frame ceiling |
| `reconnect` | `2s` | Reconnect delay |

The radio page writes only `dtm_lora_gw`: Save & Apply stores the config and restarts the gateway, Save only stores it. The relay port, federation and seeds live on the **Soty relay** page, so the same field is never edited from two pages.

## Heltec V3/V4

Both variants are supported: ESP32-S3 native USB (`303a:1001`), CP210x (`10c4:ea60`) and CH340 (`1a86:7523/55d4`). The panel takes the model from `my_info`/metadata (`HELTEC_V3` or `HELTEC_V4`), not only from the USB VID. In Wi-Fi mode the node must be on the same network and expose TCP 4403.

## Security

The gateway moves only opaque Soty envelopes and never stores keys or plaintext. `/status` listens on loopback and exposes device metrics only, never payloads. Do not forward `4403` to the internet: the Meshtastic API is unauthenticated. The panel never reads the relay Ed25519 seed.

## Build

```sh
cd host/relay-owrt
VERSION=X.Y.Z+N ./openwrt/build-lora-gw-ipk.sh all
VERSION=X.Y.Z+N ./openwrt/build-lora-luci-ipk.sh
VERSION=X.Y.Z+N ./openwrt/verify-lora-luci-ipk.sh
```

The LuCI package is part of the `dtm_relay-X.Y.Z+N-ipk.tar.gz` router bundle together with `dtm_lora_gw`; hardware validation in T-121 remains a separate task.

## Verification

```sh
node luci-app-dtm-lora/test/render.test.js
```

The test renders both pages in Node with LuCI stubs (`E`, `form`, `uci`, `fs`) against a real `/status` response, and fails if a page does not render, drops the Heltec metrics or breaks a validator. `verify-lora-luci-ipk.sh` runs it together with the `.ipk` checks.
