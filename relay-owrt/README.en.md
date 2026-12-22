[Русский](README.md) · **English**

# dtm_relay — Soty relay for OpenWrt and generic Linux

`dtm_relay` is a LAN relay and tracker for Soty on an OpenWrt router or on generic Linux (Raspberry Pi, NAS, mini-PC). It accepts only opaque encrypted envelopes, keeps them for offline delivery, serves subscribers and answers tracker requests. Its WebSocket protocol is byte-compatible with `dtm_host`, so the app joins the router with the same `soty://host?...` invite it uses for an internet relay.

The router is what makes the messenger work when there is no internet: devices on one LAN exchange messages through it without losing history when the sender goes offline.

## Why a separate Go implementation

`dart compile exe` produces a glibc binary and does not support musl, while a typical router runs musl/mipsel (MT7621) or musl/aarch64. `dtm_host` therefore does not run on a router. `dtm_relay` is built statically (`CGO_ENABLED=0`) and has no dependency on the router's shared libraries.

mips/mipsle requires `GOMIPS=softfloat` because most of those SoCs have no FPU; `openwrt/build-ipk.sh` passes the right flags.

## Build

```sh
cd host/relay-owrt
make test          # go test ./...
make               # vet + test + local binary in dist/
make ipk           # .ipk for mipsel_24kc, mips_24kc, aarch64, armv7, x86_64

# release bundle: 5 relay architectures + 5 LoRa + 2 LuCI + SHA256SUMS + README.txt
VERSION=X.Y.Z+N ./openwrt/build-bundle.sh

# LuCI panel only
VERSION=X.Y.Z+N ./openwrt/build-luci-ipk.sh

# LoRa gateway: USB Meshtastic -> TCP 4403 on the LAN
VERSION=X.Y.Z+N ./openwrt/build-lora-gw-ipk.sh aarch64_cortex-a53
VERSION=X.Y.Z+N ./openwrt/verify-lora-gw-ipk.sh   # allowlist, ELF, version

# Linux asset: amd64, arm64, armv6, riscv64 + install-linux.sh + systemd
VERSION=X.Y.Z+N ./linux/build-linux-tar.sh
```

One package: `openwrt/build-ipk.sh mipsel_24kc` → `dist/dtm_relay_<version>-1_<arch>.ipk`. The package has no dependencies: the binary is static. The `.ipk` is a gzip-compressed tar (`debian-binary`, `control.tar.gz`, `data.tar.gz`), the format opkg reads on OpenWrt 24.10+; older releases should use the buildroot package, which lets OpenWrt produce its own format.

`openwrt/Makefile` is the canonical OpenWrt buildroot package (feed layout). The tested path on a plain Linux host is `build-ipk.sh`; the buildroot variant requires the SDK and a layout where the sources sit next to the `openwrt/` directory.

## Install

Back up and verify first. Installing on a working router without a downloaded copy of the backup is not acceptable.

```sh
sysupgrade -b /tmp/soty-backup.tar.gz
tar -czf /tmp/soty-overlay-backup.tar.gz -C / overlay/upper
scp root@192.168.1.1:/tmp/soty-backup.tar.gz /tmp/soty-overlay-backup.tar.gz .
sha256sum /tmp/soty-backup.tar.gz /tmp/soty-overlay-backup.tar.gz
```

The release `dtm_relay-X.Y.Z+N-ipk.tar.gz` holds five relay `.ipk` files (`aarch64_cortex-a53`, `arm_cortex-a7_neon-vfpv4`, `mips_24kc`, `mipsel_24kc`, `x86_64`), five `dtm_lora_gw` gateway `.ipk` files for the same architectures, two noarch LuCI panels (`luci-app-dtm-relay`, `luci-app-dtm-lora`), `SHA256SUMS` and `README.txt`. Install the package for your router architecture:

```sh
tar -xzf dtm_relay-X.Y.Z+N-ipk.tar.gz
sha256sum -c SHA256SUMS
opkg install dtm_relay_X.Y.Z+N-1_aarch64_cortex-a53.ipk
opkg install luci-app-dtm-relay_X.Y.Z+N-1_all.ipk
# optional radio gateway for a USB-attached node:
opkg install dtm_lora_gw_X.Y.Z+N-1_aarch64_cortex-a53.ipk
opkg install luci-app-dtm-lora_X.Y.Z+N-1_all.ipk
```

On OpenWrt 25.12 the same packages come from the apk feed via `sh install-router.sh` (`--lora` adds the gateway and panel) or manual `apk add`; versions there use `X.Y.Z-rN`.

Basic UCI setup and service enablement:

```sh
uci set dtm_relay.relay.enabled='1'
uci set dtm_relay.relay.port='3100'
uci set dtm_relay.relay.identity='/etc/dtm-relay/identity'
uci set dtm_relay.relay.retention_days='30'
uci set dtm_relay.relay.storage='memory'
uci commit dtm_relay
/etc/init.d/dtm_relay enable
/etc/init.d/dtm_relay start
```

The full option list is in “UCI options” below; do not change `identity` without moving the file. After installation the key lives in `/etc/dtm-relay/identity` (mode `0600`, directory `0700`). Keep an encrypted copy off the router; on reinstall or rollback restore that same file instead of generating a new one. Losing the key means `IDENTITY CHANGED` for every client that already added the relay; a corrupt file is a startup error, never a reason to generate a new key.

The log and stdout print an invite:

```text
soty://host?addr=ws%3A%2F%2F192.168.1.1%3A3100%2Fws&pk=<ed25519>
```

Send it to a contact or open it on a device. The app adds the relay from the deep link and subscribes to it. When `announce` is empty the init script substitutes the `br-lan` address (falling back to the UCI LAN address); the binary itself defaults to `ws://127.0.0.1:<port>/ws` when run by hand, so pass `--announce` for a LAN.

The port listens on `0.0.0.0` but is meant for the local network; the OpenWrt `lan` zone accepts input by default, so a firewall rule is only needed after you tighten it. Do not forward `ws://` to the internet: a public relay must sit behind `wss://` (nginx), otherwise the path can be read and rewritten, even though envelope contents stay encrypted.

## Package feed (repo.soty.su)

OpenWrt 24.10 packages are published as a signed opkg feed:

```sh
wget -O /tmp/install-soty.sh https://repo.soty.su/install-router.sh
sh /tmp/install-soty.sh            # dtm_relay + luci-app-dtm-relay
sh /tmp/install-soty.sh --lora     # plus dtm_lora_gw + luci-app-dtm-lora
```

Or manually:

```sh
echo 'src/gz soty https://repo.soty.su/opkg/24.10/aarch64_cortex-a53' \
  >> /etc/opkg/customfeeds.conf
opkg update
opkg install dtm_relay luci-app-dtm-relay
```

The index is signed with `usign`; key fingerprint `9efdbe2602b02dc0`, public key
at `https://repo.soty.su/opkg/soty.pub`. `opkg update` on the Routerich verifies
the signature (`Signature check passed`).

Build and publish the feed:

```sh
cd host/relay-owrt
VERSION=X.Y.Z+N ./openwrt/build-feed.py --version X.Y.Z+N \
  --sign-key ../../repo-keys/opkg.key \
  --public-key ../../repo-keys/opkg.pub --usign /path/to/usign
cd ../.. && scripts/deploy-repo-feed.sh
```
`usign` ships with OpenWrt (`/usr/bin/usign`); on a Linux build host build it from `github.com/openwrt/usign` and pass the path with `--usign`.


The private key lives in `repo-keys/` inside the project, is excluded from Git
and is never published to GitHub; keep an offline backup. The deploy goes to the
SFTP-only `repo@soty.su` account at
`~/web/repo.soty.su/public_html`.

### OpenWrt 25.12 (apk)

The same packages are published as an apk feed for 25.12:

```sh
wget -O /tmp/install-soty.sh https://repo.soty.su/install-router.sh
sh /tmp/install-soty.sh          # the installer picks apk
sh /tmp/install-soty.sh --lora
```

Manual:

```sh
echo 'https://repo.soty.su/apk/25.12/aarch64_cortex-a53/packages.adb' \
  >> /etc/apk/repositories.d/customfeeds.list
wget -O /etc/apk/keys/soty-25.12.pem \
  https://repo.soty.su/apk/25.12/soty-25.12.pem
apk update
apk add dtm_relay luci-app-dtm-relay
```

The apk version is `X.Y.Z-rN` (`1.7.24-r42` for `1.7.24+42`): apk does not
accept `+` in a version. The `packages.adb` index is signed with
`soty-25.12.pem`; package hashes are covered by the signed index.

Build (requires a 25.12 SDK; the binaries are already in `dist/<arch>/`):

```sh
SDK=/path/to/openwrt-sdk-25.12 VERSION=X.Y.Z+N ./openwrt/build-apk-feed.sh
```

The script builds `dtm_relay`, `dtm_lora_gw` and both noarch panels for five
architectures, signs the indexes and writes `dist/feed/apk/25.12/`.

## Generic Linux (systemd)

The same relay installs on a Raspberry Pi, a NAS, a mini-PC, an old TV box or a thin client. The `dtm_relay_linux.tar.gz` release asset carries four static dependency-free binaries, the installer and the systemd unit:

```sh
tar -xzf dtm_relay_linux.tar.gz
sha256sum -c SHA256SUMS
sudo ./install-linux.sh
```

The installer detects the platform (`amd64`, `arm64`, `armv6`, `riscv64`), verifies SHA-256 **before** writing anything, creates the `dtm-relay` system user, installs the binary to `/usr/local/bin/dtm_relay`, writes `/etc/default/dtm_relay` and `/etc/systemd/system/dtm_relay.service`, then enables and restarts the unit.

| What | Where |
| --- | --- |
| Ed25519 identity | `/var/lib/dtm-relay/identity` (0700, owned by `dtm-relay`) |
| Settings | `/etc/default/dtm_relay` |
| Unit | `/etc/systemd/system/dtm_relay.service` |
| Status and invite | `systemctl status dtm_relay`, `journalctl -u dtm_relay \| grep 'soty://host'` |

A reinstall keeps the identity and an already edited `/etc/default/dtm_relay`; `--force-config` rewrites the settings, `--uninstall` removes the service and keeps the identity, and only `--uninstall --purge` deletes it. `--root DIR` stages the whole install under a directory without root and without systemd, which is how `linux/install-linux_test.sh` tests it.

`armv6` is the only 32-bit ARM build: Go always uses the softfp ABI on `linux/arm`, so one binary runs on armv6, armv7 and armv8l. `--federation --seed 'wss://…'` turns federation on and lands in the config's `EXTRA_ARGS`; by default the relay serves only its own network.

A public relay here also sits behind `wss://`: the unit listens on `0.0.0.0:3100` without capabilities, and ports 80/443 belong to nginx. A journal disk (`--storage disk`) is mounted separately and its directory must be added to the unit's `ReadWritePaths=`, because `ProtectSystem=strict` makes the rest of the filesystem read-only.

## LoRa gateway (dtm_lora_gw)

`dtm_lora_gw` is a separate OpenWrt package: a USB-attached Meshtastic node (Heltec V4 and similar) becomes a clean TCP Stream API on the LAN, as if the node had Wi-Fi enabled. The app connects to `<router>:4403` with the same Meshtastic client it uses for a Wi-Fi node; Soty envelopes travel as opaque `PRIVATE_APP` payloads, and the gateway never sees plaintext or keys. It is not a relay: it stores and forwards nothing.

```sh
cd host/relay-owrt
VERSION=X.Y.Z+N ./openwrt/build-lora-gw-ipk.sh aarch64_cortex-a53
# all architectures: ./openwrt/build-lora-gw-ipk.sh all

opkg install dtm_lora_gw_X.Y.Z+N-1_aarch64_cortex-a53.ipk
opkg install luci-app-dtm-lora_X.Y.Z+N-1_all.ipk
uci set dtm_lora_gw.gw.enabled='1'
uci commit dtm_lora_gw
/etc/init.d/dtm_lora_gw enable
/etc/init.d/dtm_lora_gw start
```

Check it from a laptop in the same LAN:

```sh
meshtastic --host 192.168.1.1:4403 --info
logread | grep dtm_lora_gw
```

The gateway owns `/dev/ttyACM0`, drops the Meshtastic console text and reopens the device after a USB reset. It serves one client at a time, exactly like the node's own TCP server. Never forward port 4403 to the internet: the API is unauthenticated and can change radio settings. The package is part of the `dtm_relay-X.Y.Z+N-ipk.tar.gz` router bundle together with `dtm_relay`; individual `.ipk` files are not attached to a release.

Soty radio carries text only: photos, voice notes and files never go over LoRa. Hardware validation in T-121 passed on real Heltec V4 nodes (EU_868, MediumFast): in the “radio only” scenario incoming envelopes were stored with `source=lora` and `hops=3` and the receipt returned over radio; in the “radio plus router relay” scenario delivery used `source=host`, the status merged `lora,host`, relay and both gateway counters grew, and the texts decrypted.

| Option | Default | Meaning |
| --- | --- | --- |
| `enabled` | `1` | Start the gateway |
| `device` | `/dev/ttyACM0` | Meshtastic serial device |
| `baud` | `115200` | Nominal speed; irrelevant for USB CDC |
| `listen` | `0.0.0.0` | Listen address; LAN only |
| `port` | `4403` | Meshtastic Stream API TCP port |
| `max_frame` | `4096` | Largest accepted frame |
| `reconnect` | `2s` | Retry delay after a USB reset |

## UCI options

| Option | Default | Meaning |
| --- | --- | --- |
| `enabled` | `1` | Start the relay |
| `port` | `3100` | WebSocket `/ws` port |
| `announce` | auto | Public `ws://`/`wss://` URL; when empty the init script uses the router LAN address (`ws://<lan-ip>:<port>/ws`) |
| `identity` | `/etc/dtm-relay/identity` | Ed25519 seed file, mode `0600` |
| `retention_days` | `30` | How long envelopes for subscribed recipients are kept |
| `max_connections` | `128` | Simultaneous socket ceiling (hard maximum 512) |
| `storage` | `memory` | `memory` (RAM) or `disk` (journal on USB) |
| `path` | `/tmp/dtm-relay` | Journal directory for `storage=disk` |
| `federation` | `0` | Upstream bridge to seed relays, off by default |
| `seeds` | empty | Space-separated seed addresses, each `url` or `url\|pk` |

## Storage and identity

The queue lives in RAM by default. That is deliberate: router flash wears out, and 30-day retention is impossible in 128 MiB anyway. A reboot loses the queue, but subscriptions and devices reconnect on their own.

`storage=disk` enables an append-only `envelopes.ndjson` journal under `path` (for example on a USB drive). The journal is rewritten on prune and shutdown, so it does not grow forever. It is not `fsync`ed per write: a sudden power loss can lose the newest envelopes, which is the accepted price for flash lifetime.

The identity always lives in `/etc` (default `/etc/dtm-relay/identity`) and is **never deleted**: clients pin the Ed25519 key, and losing it means `IDENTITY CHANGED` for everyone who added this relay. The file is created with mode `0600` and its directory with `0700`. A corrupt file is a startup error, never a reason to generate a new key.

In-memory storage is hard-capped at 20 000 envelopes and 32 MiB; the oldest are evicted first. That is a cache bound, not a retention promise: signed Merkle roots cover age- and window-based pruning only.

## Federation

By default the relay serves only its LAN and **opens no outbound connections**. A router must not become an open relay without its owner's knowledge.

Federation is explicit:

```sh
uci set dtm_relay.relay.federation='1'
uci set dtm_relay.relay.seeds='wss://soty.su/soty-ws|fad55cc7...'
uci commit dtm_relay
/etc/init.d/dtm_relay restart
```

A router behind NAT cannot be accepted by an internet host as a federated relay: `dtm_host` verifies that `announce` resolves to the socket address, while the router announces a LAN address. `dtm_relay` therefore works as an **upstream client** of the seed host:

- it subscribes the seed to the X25519 keys of its LAN devices (up to 16 keys) with `SUBSCRIBE`;
- it receives envelopes and live slices for those keys from the seed and delivers them to local subscribers;
- it publishes LAN-originated messages upstream with `PUBLISH`/`PUBLISH_LIVE`, so they reach internet devices.

With `federation=0` the router opens no outbound connections and serves only its LAN. With `federation=1` and a seed, the bridge is active; the router needs no public address or port. Pin the seed: `wss://soty.su/soty-ws|<ed25519>`. Limit: 16 LAN keys per seed; more devices need a second seed or a future protocol extension.

## Endpoints

| Path | Purpose |
| --- | --- |
| `/ws` | Relay and tracker protocol (WebSocket) |
| `/status` | Aggregate counters and process health, no keys or addresses |
| `/healthz` | `{"ok":true}` |
| `/directory` | Public relay entry: own address and Ed25519, plus internet-reachable federated members |

## Security and limits

- Envelopes are opaque: the relay verifies the signature and id but never decrypts or logs ciphertext or plaintext.
- The verification order is fixed: rate limit → clock skew → Ed25519 → id → dedup.
- Every number is copied from `app-src/lib/core/security_limits.dart` into `internal/limits`; a divergence shows up in the diff. Frame 256 KiB, 16 subscription keys per connection, 256 gossip items, hop ceiling 3, 64 presence keys, 8192 known peers.
- Duplicate ids are dropped, the `since` window is clamped to 30 days, and subscriptions and peers have TTLs.
- `/status` contains no identity, client addresses or envelope metadata.
- `federation=1` opens **outbound** seed connections only. An inbound client never gets a federated role, even if it claims the seed host's public Ed25519 key: knowing the key is not enough. Inbound federation is off by default.
- The seed may read only envelopes for the X25519 keys the router subscribed it to (up to 16), never the whole store.
- Do not forward port 3100 from WAN. On the test Routerich the `wan` zone has `input REJECT`, no 3100 rule/redirect exists, and a connection to the public IP does not establish.
- If UPnP is enabled on the router, any LAN device can request a port forward; the relay itself does not use UPnP. Disable UPnP if it is not needed.

## LuCI

The `luci-app-dtm-relay` package adds **Services → Soty relay** to LuCI: service state, metrics, `Start`/`Stop`/`Restart` and a UCI form. Metrics come from the local `/status` through `/usr/libexec/dtm-relay-status`; the seed is never read. The package is noarch, installs next to the relay and does not change the protocol. See [`luci-app-dtm-relay/README.en.md`](luci-app-dtm-relay/README.en.md).

## Verification

```sh
go test ./...
python3 ../../scripts/host_probe.py ws://192.168.1.1:3100/ws <pinned-ed25519>

# Linux asset: allowlist, ELF, version, installer tests, live /status
../../scripts/verify_linux_tar.sh dist/dtm_relay_linux.tar.gz --version X.Y.Z+N
```

`verify_linux_tar.sh` also runs every binary: the host one directly, the others through `qemu-*-static` when `qemu-user-static` is installed, and requires `/status` to report `ok:true` and the version. Without qemu the foreign architectures are checked only by ELF machine and the embedded version string.

`host_probe.py` performs the same handshake and key check the app does when adding a relay. For an end-to-end check with the app's real code (not just a Go client), use `../tool/interop_relay.dart`: it connects to a running relay, subscribes, publishes and receives an envelope built by `createEnvelopeForPubKey`, and checks presence, `PEER_LIST` and live delivery.

## Back up before a router test

Any test on a working router starts with a verified backup: `sysupgrade -b`, a copy of the overlay upper, `/etc`, the package list and SHA-256. Install only after the backup is downloaded and checked; a rollback must restore the same `uci export` and `opkg list-installed`. The finished bundle is published in Soty releases as `dtm_relay-X.Y.Z+N-ipk.tar.gz`; individual `.ipk` files are not attached to a release.

## Not in this version

- Media over radio and the gateway's `bridge` mode (`dtm_lora_gw`) are separate tasks; `modem` mode already builds and ships in the router bundle.
- TLS termination on the router itself: `wss://` is an nginx concern, the relay stays on loopback.
- A full replacement for a server-side `dtm_host`: the server host has SQLite, a Merkle audit trail and a larger connection ceiling; a router serves one LAN.
