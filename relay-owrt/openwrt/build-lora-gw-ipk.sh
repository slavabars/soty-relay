#!/bin/sh
# Build the OpenWrt .ipk for dtm_lora_gw from the local source tree.
#
#   openwrt/build-lora-gw-ipk.sh                  # all router architectures
#   openwrt/build-lora-gw-ipk.sh aarch64_cortex-a53
#
# The binary is static (CGO_ENABLED=0), so the package needs only kmod-usb-acm.
# Output goes to dist/.
set -eu

VERSION="${VERSION:-0.1.0}"
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
OUT="${OUT:-$ROOT/dist}"
GO="${GO:-go}"

build_one() {
	owrt_arch="$1" goarch="$2" goarm="$3" gomips="$4"
	[ "$goarm" = "-" ] && goarm=""
	[ "$gomips" = "-" ] && gomips=""
	bin="$OUT/$owrt_arch/dtm_lora_gw"

	echo "build  $owrt_arch (GOARCH=$goarch GOARM=$goarm GOMIPS=$gomips)"
	mkdir -p "$OUT/$owrt_arch"
	(
		cd "$ROOT"
		CGO_ENABLED=0 GOOS=linux GOARCH="$goarch" GOARM="$goarm" \
			GOMIPS="$gomips" "$GO" build -mod=vendor -trimpath \
			-ldflags="-s -w -X main.version=$VERSION" -o "$bin" ./lora-gw
	)
	package_one "$owrt_arch" "$bin"
}

package_one() {
	owrt_arch="$1" bin="$2"
	stage="$OUT/$owrt_arch/ipk"
	rm -rf "$stage"
	mkdir -p "$stage/control" "$stage/data/usr/bin" "$stage/data/etc/init.d" \
		"$stage/data/etc/config"

	cp "$bin" "$stage/data/usr/bin/dtm_lora_gw"
	chmod 0755 "$stage/data/usr/bin/dtm_lora_gw"
	cp "$ROOT/openwrt/files/dtm_lora_gw.init" \
		"$stage/data/etc/init.d/dtm_lora_gw"
	chmod 0755 "$stage/data/etc/init.d/dtm_lora_gw"
	cp "$ROOT/openwrt/files/dtm_lora_gw.config" \
		"$stage/data/etc/config/dtm_lora_gw"
	chmod 0644 "$stage/data/etc/config/dtm_lora_gw"

	cat > "$stage/control/control" <<EOF
Package: dtm_lora_gw
Version: $VERSION-1
Depends: kmod-usb-acm
Source: https://github.com/slavabars/soty-relay
SourceName: dtm_lora_gw
License: AGPL-3.0-or-later
Section: net
Priority: optional
Maintainer: Soty <soty@dcns.ru>
Architecture: $owrt_arch
Installed-Size: $(du -sk "$stage/data" | awk '{print $1}')
Description: Soty LoRa gateway for a USB-attached Meshtastic node
 Exposes the node as a clean TCP Stream API on the LAN and filters the
 serial console. Soty envelopes travel as opaque PRIVATE_APP payloads;
 the gateway never sees plaintext or keys.
EOF
	printf '%s\n' /etc/config/dtm_lora_gw > "$stage/control/conffiles"

	cat > "$stage/control/postinst" <<'EOF'
#!/bin/sh
[ -n "${IPKG_INSTROOT}" ] && exit 0
/etc/init.d/dtm_lora_gw enable
if ls /dev/ttyACM* >/dev/null 2>&1; then
	/etc/init.d/dtm_lora_gw start
else
	echo "dtm_lora_gw: no /dev/ttyACM* yet; service enabled but not started"
fi
exit 0
EOF
	chmod 0755 "$stage/control/postinst"

	cat > "$stage/control/prerm" <<'EOF'
#!/bin/sh
[ -n "${IPKG_INSTROOT}" ] && exit 0
/etc/init.d/dtm_lora_gw stop
/etc/init.d/dtm_lora_gw disable
exit 0
EOF
	chmod 0755 "$stage/control/prerm"

	tar -C "$stage/control" --owner=0 --group=0 --numeric-owner \
		--mtime='@0' -czf "$stage/control.tar.gz" .
	tar -C "$stage/data" --owner=0 --group=0 --numeric-owner \
		--mtime='@0' -czf "$stage/data.tar.gz" .
	printf '2.0\n' > "$stage/debian-binary"

	# OpenWrt 24.10+ reads an .ipk as a gzip-tar of these three members.
	ipk="$OUT/dtm_lora_gw_${VERSION}-1_${owrt_arch}.ipk"
	rm -f "$ipk"
	tar -C "$stage" --owner=0 --group=0 --numeric-owner --mtime='@0' \
		-czf "$ipk" ./debian-binary ./control.tar.gz ./data.tar.gz
	echo "ipk    $ipk"
	rm -rf "$stage"
}

arches() {
	awk 'NF && $1 !~ /^#/ { print $1 }' "$ROOT/openwrt/arches.txt"
}

build_named() {
	arch="$1"
	line="$(awk -v a="$arch" '$1 == a { print; exit }' \
		"$ROOT/openwrt/arches.txt")"
	if [ -z "$line" ]; then
		echo "unknown architecture: $arch" >&2
		echo "known: $(arches | tr '\n' ' ')" >&2
		exit 64
	fi
	# shellcheck disable=SC2086
	set -- $line
	build_one "$1" "$2" "$3" "$4"
}

if [ "${1:-all}" = "all" ]; then
	for arch in $(arches); do
		build_named "$arch"
	done
else
	build_named "$1"
fi

echo "done: $OUT"
