#!/bin/sh
# Build the OpenWrt 25.12 apk feed from the prebuilt router binaries.
#
#   SDK=/path/to/openwrt-sdk-25.12 VERSION=1.7.24+42 ./openwrt/build-apk-feed.sh
#
# The SDK is the x86_64 25.12 SDK (its host apk tool packages the files); the
# target binaries are the static builds in dist/<arch>/ and the noarch LuCI
# packages are extracted from dist/luci-app-*.ipk.
#
# Output: dist/feed/apk/25.12/<arch>/ with four .apk files, signed
# packages.adb and the public key at apk/25.12/soty-25.12.pem.
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SDK="${SDK:?set SDK to an OpenWrt 25.12 SDK directory}"
VERSION="${VERSION:?set VERSION, for example 1.7.24+42}"
OUT="${OUT:-$ROOT/dist/feed}"
SIGN_KEY="${APK_SIGN_KEY:-$ROOT/../../repo-keys/apk.key}"
SIGN_PUB="${APK_SIGN_PUB:-$ROOT/../../repo-keys/apk.pub}"
A="$SDK/staging_dir/host/bin/apk"

case "$VERSION" in
	*+*) ;;
	*) echo "VERSION must be X.Y.Z+N" >&2; exit 1 ;;
esac
PKG_VERSION="${VERSION%%+*}"
PKG_RELEASE="${VERSION##*+}"
APK_VERSION="${PKG_VERSION}-r${PKG_RELEASE}"
ARCHES="$(awk 'NF && $1 !~ /^#/ { print $1 }' "$ROOT/openwrt/arches.txt")"

[ -x "$A" ] || { echo "no apk tool at $A" >&2; exit 1; }
[ -f "$SIGN_KEY" ] || { echo "missing $SIGN_KEY" >&2; exit 1; }
[ -f "$SIGN_PUB" ] || { echo "missing $SIGN_PUB" >&2; exit 1; }

# A freshly unpacked SDK has no .config, and every `make package/…/compile`
# then opens menuconfig and waits for a terminal forever. Configure once with
# the defaults before the first package build.
if [ ! -f "$SDK/.config" ]; then
	echo "== $SDK has no .config; running make defconfig"
	make -C "$SDK" defconfig >/dev/null
fi

for dir in dtm-relay dtm-lora-gw luci-app-dtm-relay luci-app-dtm-lora; do
	mkdir -p "$SDK/package/$dir"
done
cp "$ROOT/openwrt/apk/dtm-relay.Makefile" "$SDK/package/dtm-relay/Makefile"
cp "$ROOT/openwrt/apk/dtm-lora-gw.Makefile" "$SDK/package/dtm-lora-gw/Makefile"
cp "$ROOT/openwrt/apk/luci-app-dtm-relay.Makefile" "$SDK/package/luci-app-dtm-relay/Makefile"
cp "$ROOT/openwrt/apk/luci-app-dtm-lora.Makefile" "$SDK/package/luci-app-dtm-lora/Makefile"

luci_relay_ipk="$ROOT/dist/luci-app-dtm-relay_${VERSION}-1_all.ipk"
luci_lora_ipk="$ROOT/dist/luci-app-dtm-lora_${VERSION}-1_all.ipk"
[ -f "$luci_relay_ipk" ] || { echo "missing $luci_relay_ipk" >&2; exit 1; }
[ -f "$luci_lora_ipk" ] || { echo "missing $luci_lora_ipk" >&2; exit 1; }

echo "== noarch LuCI panels"
for pkg in luci-app-dtm-relay luci-app-dtm-lora; do
	make -C "$SDK" "package/$pkg/clean" >/dev/null 2>&1 || true
	# The panels depend on dtm_relay/dtm_lora_gw, so a clean SDK also builds
	# those two here; give them a real binary and files dir as well.
	make -C "$SDK" "package/$pkg/compile" \
		PKGARCH=all PKG_VERSION="$PKG_VERSION" PKG_RELEASE="$PKG_RELEASE" \
		DTM_LUCI_RELAY_IPK="$luci_relay_ipk" \
		DTM_LUCI_LORA_IPK="$luci_lora_ipk" \
		DTM_BINARY="$ROOT/dist/x86_64/dtm_relay" \
		DTM_LORA_BINARY="$ROOT/dist/x86_64/dtm_lora_gw" \
		DTM_FILES_DIR="$ROOT/openwrt/files" V=s
done
panel_relay="$SDK/bin/packages/x86_64/base/luci-app-dtm-relay-${APK_VERSION}.apk"
panel_lora="$SDK/bin/packages/x86_64/base/luci-app-dtm-lora-${APK_VERSION}.apk"
[ -f "$panel_relay" ] && [ -f "$panel_lora" ] || {
	echo "LuCI apk packages were not produced" >&2
	exit 1
}

for arch in $ARCHES; do
	echo "== $arch"
	[ -x "$ROOT/dist/$arch/dtm_relay" ] || {
		echo "missing $ROOT/dist/$arch/dtm_relay; run build-bundle.sh first" >&2
		exit 1
	}
	[ -x "$ROOT/dist/$arch/dtm_lora_gw" ] || {
		echo "missing $ROOT/dist/$arch/dtm_lora_gw; run build-bundle.sh first" >&2
		exit 1
	}
	for pkg in dtm-relay dtm-lora-gw; do
		make -C "$SDK" "package/$pkg/clean" >/dev/null 2>&1 || true
	done
	make -C "$SDK" package/dtm-relay/compile \
		PKGARCH="$arch" PKG_VERSION="$PKG_VERSION" PKG_RELEASE="$PKG_RELEASE" \
		DTM_BINARY="$ROOT/dist/$arch/dtm_relay" \
		DTM_FILES_DIR="$ROOT/openwrt/files" V=s >/dev/null
	make -C "$SDK" package/dtm-lora-gw/compile \
		PKGARCH="$arch" PKG_VERSION="$PKG_VERSION" PKG_RELEASE="$PKG_RELEASE" \
		DTM_LORA_BINARY="$ROOT/dist/$arch/dtm_lora_gw" \
		DTM_FILES_DIR="$ROOT/openwrt/files" V=s >/dev/null

	target="$OUT/apk/25.12/$arch"
	rm -rf "$target"
	mkdir -p "$target"
	cp "$SDK/bin/packages/x86_64/base/dtm_relay-${APK_VERSION}.apk" \
		"$SDK/bin/packages/x86_64/base/dtm_lora_gw-${APK_VERSION}.apk" \
		"$panel_relay" "$panel_lora" "$target/"
	"$A" --allow-untrusted mkndx --sign-key "$SIGN_KEY" \
		-o "$target/packages.adb" "$target"/*.apk >/dev/null
	keys="$OUT/.apk-keys"
	rm -rf "$keys"
	mkdir -p "$keys"
	cp "$SIGN_PUB" "$keys/soty-25.12.pem"
	"$A" verify --keys-dir "$keys" "$target/packages.adb"
	echo "OK  $arch"
done
rm -rf "$OUT/.apk-keys"

mkdir -p "$OUT/apk/25.12"
cp "$SIGN_PUB" "$OUT/apk/25.12/soty-25.12.pem"
cat > "$OUT/apk/25.12/README.txt" <<README
Soty router packages for OpenWrt 25.12 (apk)
===========================================

Feed URL:
  https://repo.soty.su/apk/25.12/<arch>

Install:
  wget -O /tmp/install-soty.sh https://repo.soty.su/install-router.sh
  sh /tmp/install-soty.sh
  sh /tmp/install-soty.sh --lora

Manual:
  echo 'https://repo.soty.su/apk/25.12/<arch>/packages.adb' \\
    >> /etc/apk/repositories.d/customfeeds.list
  wget -O /etc/apk/keys/soty-25.12.pem \\
    https://repo.soty.su/apk/25.12/soty-25.12.pem
  apk update
  apk add dtm_relay luci-app-dtm-relay

Package version: ${APK_VERSION}
The same code is published as ${VERSION} for OpenWrt 24.10 (opkg).
apk does not accept '+' in a version, so the build number is the -r suffix.

The index is signed with usign/apk key soty-25.12.pem; the package hashes
are covered by the signed index. OpenWrt 24.10 uses the opkg feed at /opkg.

Meshtastic TCP 4403 is unauthenticated: keep it on the LAN. The Go binaries
are about 6 MiB each; use a router with 16 MiB+ flash or USB storage.
README
echo "feed $OUT/apk/25.12"
