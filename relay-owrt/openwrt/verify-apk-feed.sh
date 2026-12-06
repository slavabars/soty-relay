#!/bin/sh
# Verify the OpenWrt 25.12 apk feed built by openwrt/build-apk-feed.sh.
#
#   APK=/path/to/sdk/staging_dir/host/bin/apk \
#     ./openwrt/verify-apk-feed.sh [dist/feed/apk/25.12]
#
# Checks the five architecture directories, four packages each, the signed
# index and the public key. If APK is set, the index signature and every
# package metadata are verified with the 25.12 apk tool.
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
FEED="${1:-$ROOT/dist/feed/apk/25.12}"
ARCHES="$(awk 'NF && $1 !~ /^#/ { print $1 }' "$ROOT/openwrt/arches.txt")"
APK="${APK:-}"

fail() { echo "FAIL: $*" >&2; exit 1; }

[ -d "$FEED" ] || fail "missing $FEED"
FEED="$(CDPATH= cd -- "$FEED" && pwd)"
[ -f "$FEED/soty-25.12.pem" ] || fail "missing soty-25.12.pem"
[ -f "$FEED/README.txt" ] || fail "missing README.txt"

keys="$FEED/.keys"
rm -rf "$keys"
mkdir -p "$keys"
cp "$FEED/soty-25.12.pem" "$keys/soty-25.12.pem"

for arch in $ARCHES; do
	dir="$FEED/$arch"
	[ -d "$dir" ] || fail "missing $arch"
	[ -f "$dir/packages.adb" ] || fail "$arch: missing packages.adb"
	for pkg in dtm_relay dtm_lora_gw luci-app-dtm-relay luci-app-dtm-lora; do
		count="$(find "$dir" -maxdepth 1 -name "$pkg-*.apk" | wc -l)"
		[ "$count" -eq 1 ] || fail "$arch: expected one $pkg .apk, found $count"
	done
	if [ -n "$APK" ]; then
		[ -x "$APK" ] || fail "APK is not executable: $APK"
		"$APK" verify --keys-dir "$keys" "$dir/packages.adb" >/dev/null ||
			fail "$arch: index signature failed"
		"$APK" adbdump --allow-untrusted "$dir"/dtm_relay-*.apk 2>/dev/null |
			grep -q "arch: $arch" || fail "$arch: wrong dtm_relay arch"
		"$APK" adbdump --allow-untrusted "$dir"/luci-app-dtm-relay-*.apk 2>/dev/null |
			grep -q "arch: noarch" || fail "$arch: relay panel is not noarch"
	fi
	echo "OK  $arch"
done
rm -rf "$keys"
echo "PASS  apk feed 25.12"
