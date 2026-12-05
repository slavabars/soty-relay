#!/bin/sh
# Build all OpenWrt .ipk files and bundle them into one release asset:
#
#   VERSION=1.7.20+38 openwrt/build-bundle.sh
#   VERSION=1.7.20+38 openwrt/build-bundle.sh --no-build
#
# Output: dist/dtm_relay-<version>-ipk.tar.gz containing the relay and the
# optional LoRa gateway packages for every architecture, both noarch LuCI
# panels, SHA256SUMS and README.txt. build_apps.sh copies it to
# build-artifacts/ for the GitHub release.
set -eu

VERSION="${VERSION:-0.1.0}"
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
OUT="${OUT:-$ROOT/dist}"
NO_BUILD=0
[ "${1:-}" = "--no-build" ] && NO_BUILD=1

arches() {
	awk 'NF && $1 !~ /^#/ { print $1 }' "$ROOT/openwrt/arches.txt"
}

if [ "$NO_BUILD" -eq 0 ]; then
	VERSION="$VERSION" "$ROOT/openwrt/build-ipk.sh" all
	VERSION="$VERSION" "$ROOT/openwrt/build-lora-gw-ipk.sh" all
fi

bundle="dtm_relay-${VERSION}-ipk.tar.gz"
rm -f "$OUT"/dtm_relay-*-ipk.tar.gz
stage="$OUT/bundle"
rm -rf "$stage"
mkdir -p "$stage"

count=0
for arch in $(arches); do
	ipk="$OUT/dtm_relay_${VERSION}-1_${arch}.ipk"
	if [ ! -f "$ipk" ]; then
		echo "missing package: $ipk" >&2
		exit 1
	fi
	cp "$ipk" "$stage/"
	count=$((count + 1))
done
VERSION="$VERSION" "$ROOT/openwrt/build-luci-ipk.sh"
luci="$OUT/luci-app-dtm-relay_${VERSION}-1_all.ipk"
if [ ! -f "$luci" ]; then
	echo "missing LuCI package: $luci" >&2
	exit 1
fi
cp "$luci" "$stage/"
count=$((count + 1))

for arch in $(arches); do
	ipk="$OUT/dtm_lora_gw_${VERSION}-1_${arch}.ipk"
	if [ ! -f "$ipk" ]; then
		echo "missing LoRa package: $ipk" >&2
		exit 1
	fi
	cp "$ipk" "$stage/"
	count=$((count + 1))
done

VERSION="$VERSION" "$ROOT/openwrt/build-lora-luci-ipk.sh"
lora_luci="$OUT/luci-app-dtm-lora_${VERSION}-1_all.ipk"
if [ ! -f "$lora_luci" ]; then
	echo "missing LoRa LuCI package: $lora_luci" >&2
	exit 1
fi
cp "$lora_luci" "$stage/"
count=$((count + 1))

if [ "$count" -ne 12 ]; then
	echo "expected 12 packages (5 relay + 5 LoRa + 2 LuCI), bundled $count" >&2
	exit 1
fi

(
	cd "$stage"
	sha256sum dtm_relay_*.ipk dtm_lora_gw_*.ipk luci-app-*.ipk > SHA256SUMS
)

cat > "$stage/README.txt" <<EOF
Soty router packages (dtm_relay and dtm_lora_gw) $VERSION
========================================================

OpenWrt 24.10+ package set (opkg 2024, gzip-tar .ipk).
Architectures: $(arches | tr '\n' ' ')

Back up the router before installing anything:
  sysupgrade -b /tmp/router-backup.tar.gz
Keep an overlay copy as well if you have custom packages.

Unpack and verify:
  tar -xzf dtm_relay-$VERSION-ipk.tar.gz
  sha256sum -c SHA256SUMS

Install the relay package for your architecture and its LuCI panel:
  opkg install dtm_relay_${VERSION}-1_aarch64_cortex-a53.ipk
  opkg install luci-app-dtm-relay_${VERSION}-1_all.ipk

The LuCI panel lives under Services -> Soty relay. It shows the
service state and metrics and edits /etc/config/dtm_relay.

Enable and start the relay:
  uci set dtm_relay.relay.enabled='1'
  uci commit dtm_relay
  /etc/init.d/dtm_relay enable
  /etc/init.d/dtm_relay start

The invite is printed to the log:
  logread | grep 'soty://host'

Never delete /etc/dtm-relay/identity: it is the relay Ed25519 key and
clients pin it. Federation is off by default; enable it only with
explicit seed URLs.

LoRa gateway (optional, needs a Heltec V3/V4 or another Meshtastic node)
------------------------------------------------------------------------
Install the gateway for your architecture and its panel:
  opkg install dtm_lora_gw_${VERSION}-1_aarch64_cortex-a53.ipk
  opkg install luci-app-dtm-lora_${VERSION}-1_all.ipk

USB mode uses /dev/ttyACM0 by default. Wi-Fi mode connects to the
node's Meshtastic TCP API; set it in LuCI -> Services -> Soty radio
(connection=wifi, host=<node address>). The panel shows the model,
firmware, region, preset and frame counters and edits
/etc/config/dtm_lora_gw.

The Meshtastic TCP API on port 4403 is unauthenticated. Keep it on the
LAN and never forward it to the internet. The gateway stores no
plaintext and no keys; Soty envelopes stay opaque.

Русский: сначала сделайте бекап роутера (sysupgrade -b), распакуйте
архив, сверьте SHA-256 и установите .ipk своей архитектуры. Релей:
dtm_relay + luci-app-dtm-relay. LoRa-шлюз (если есть Heltec):
dtm_lora_gw + luci-app-dtm-lora; панель — Services -> Soty radio.
Ключ /etc/dtm-relay/identity не удалять — клиенты пиннят его. Порт
Meshtastic 4403 не пробрасывать в интернет.
EOF

rm -f "$OUT/$bundle"
tar -C "$stage" --owner=0 --group=0 --numeric-owner --mtime='@0' \
	-czf "$OUT/$bundle" .
rm -rf "$stage"

check="$(mktemp -d)"
trap 'rm -rf "$check"' EXIT
tar -xzf "$OUT/$bundle" -C "$check"
(
	cd "$check"
	sha256sum -c SHA256SUMS >/dev/null
)
files="$(find "$check" -maxdepth 1 -name '*.ipk' | wc -l)"
[ "$files" -eq 12 ] || {
	echo "bundle has $files packages, expected 12" >&2
	exit 1
}

echo "bundle $OUT/$bundle"
( cd "$OUT" && sha256sum "$bundle" )
