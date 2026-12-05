#!/bin/sh
# Verify dtm_lora_gw .ipk files built by openwrt/build-lora-gw-ipk.sh.
#
#   VERSION=X.Y.Z+N ./openwrt/verify-lora-gw-ipk.sh
#
# Checks every architecture: package members, allowlist, control fields,
# conffiles, procd/UCI files, the ELF target and the injected version. The
# host binary is also run with --version. It does not touch the router and does
# not need a Meshtastic device.
set -eu

VERSION="${VERSION:-0.1.0}"
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
OUT="${OUT:-$ROOT/dist}"

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

arch_elf() {
	case "$1" in
	mipsel_24kc) echo "MIPS, MIPS32" ;;
	mips_24kc) echo "MIPS, MIPS32" ;;
	aarch64_cortex-a53) echo "ARM aarch64" ;;
	arm_cortex-a7_neon-vfpv4) echo "ARM, EABI5" ;;
	x86_64) echo "x86-64" ;;
	*) echo "" ;;
	esac
}

arches() {
	awk 'NF && $1 !~ /^#/ { print $1 }' "$ROOT/openwrt/arches.txt"
}

check_ipk() {
	arch="$1"
	ipk="$OUT/dtm_lora_gw_${VERSION}-1_${arch}.ipk"
	[ -f "$ipk" ] || fail "missing $ipk"

	tmp="$(mktemp -d)"
	# shellcheck disable=SC2064
	trap "rm -rf '$tmp'" EXIT

	tar -xzf "$ipk" -C "$tmp"
	members="$(tar -tzf "$ipk" | sed 's#^\./##' | sort | tr '\n' ' ')"
	[ "$members" = "control.tar.gz data.tar.gz debian-binary " ] ||
		{ echo "members: $members" >&2; fail "$arch: unexpected .ipk members"; }

	mkdir "$tmp/control" "$tmp/data"
	tar -xzf "$tmp/control.tar.gz" -C "$tmp/control"
	tar -xzf "$tmp/data.tar.gz" -C "$tmp/data"

	files="$(cd "$tmp/data" && find . -type f | sort | tr '\n' ' ')"
	want="./etc/config/dtm_lora_gw ./etc/init.d/dtm_lora_gw ./usr/bin/dtm_lora_gw "
	[ "$files" = "$want" ] || { echo "files: $files" >&2; fail "$arch: unexpected package contents"; }

	grep -qx "Package: dtm_lora_gw" "$tmp/control/control" ||
		fail "$arch: wrong Package"
	grep -qx "Version: ${VERSION}-1" "$tmp/control/control" ||
		fail "$arch: wrong Version"
	grep -qx "Architecture: $arch" "$tmp/control/control" ||
		fail "$arch: wrong Architecture"
	grep -qx "Depends: kmod-usb-acm" "$tmp/control/control" ||
		fail "$arch: wrong Depends"
	grep -qx "/etc/config/dtm_lora_gw" "$tmp/control/conffiles" ||
		fail "$arch: config is not a conffile"
	grep -qx "USE_PROCD=1" "$tmp/data/etc/init.d/dtm_lora_gw" ||
		fail "$arch: init script is not procd"
	grep -q "option port '4403'" "$tmp/data/etc/config/dtm_lora_gw" ||
		fail "$arch: UCI default port is missing"

	elf="$(file -b "$tmp/data/usr/bin/dtm_lora_gw")"
	case "$elf" in
	*"ELF"*"statically linked"*) ;;
	*) fail "$arch: binary is not a static ELF: $elf" ;;
	esac
	want_elf="$(arch_elf "$arch")"
	case "$elf" in
	*"$want_elf"*) ;;
	*) fail "$arch: ELF target mismatch: $elf" ;;
	esac
	strings -a "$tmp/data/usr/bin/dtm_lora_gw" | grep -qF "$VERSION" ||
		fail "$arch: version $VERSION is not embedded"

	echo "ok     $arch"
	rm -rf "$tmp"
	trap - EXIT
}

for arch in $(arches); do
	check_ipk "$arch"
done

host="$OUT/x86_64/dtm_lora_gw"
if [ -x "$host" ]; then
	[ "$("$host" --version)" = "$VERSION" ] ||
		fail "x86_64 --version does not print $VERSION"
	echo "ok     x86_64 --version"
fi

echo "PASS: dtm_lora_gw $VERSION"
