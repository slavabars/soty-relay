#!/bin/sh
# Build the generic Linux relay asset from the local source tree:
#
#   VERSION=1.7.23+41 ./linux/build-linux-tar.sh
#   VERSION=1.7.23+41 ./linux/build-linux-tar.sh --no-build
#
# Output: dist/dtm_relay_linux.tar.gz containing
#   bin/dtm_relay-<platform>   static binaries for linux/targets.txt
#   install-linux.sh           self-contained systemd installer
#   dtm_relay.service          systemd unit
#   README.txt                 install notes (ru + short en)
#   VERSION                    the release version
#   SHA256SUMS                 checksums of the files above
#
# The asset name carries no version and no dash after dtm_relay on purpose:
# config/soty.php matches release assets by prefix and 'dtm_relay-' already
# belongs to the OpenWrt router card. An unversioned name also makes
# releases/latest/download/dtm_relay_linux.tar.gz work, like dtm_host.bin.
set -eu

VERSION="${VERSION:-0.1.0}"
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
OUT="${OUT:-$ROOT/dist}"
GO="${GO:-go}"
NO_BUILD=0
[ "${1:-}" = "--no-build" ] && NO_BUILD=1

targets() {
	awk 'NF && $1 !~ /^#/ { print $1, $2, $3 }' "$ROOT/linux/targets.txt"
}

build_one() {
	platform="$1" goarch="$2" goarm="$3"
	[ "$goarm" = "-" ] && goarm=""
	bin="$OUT/linux/$platform/dtm_relay"

	echo "build  $platform (GOARCH=$goarch GOARM=$goarm)"
	mkdir -p "$OUT/linux/$platform"
	(
		cd "$ROOT"
		CGO_ENABLED=0 GOOS=linux GOARCH="$goarch" GOARM="$goarm" \
			"$GO" build -mod=vendor -trimpath \
			-ldflags="-s -w -X main.version=$VERSION" -o "$bin" ./cmd/dtm_relay
	)
}

if [ "$NO_BUILD" -eq 0 ]; then
	targets | while read -r platform goarch goarm; do
		build_one "$platform" "$goarch" "$goarm"
	done
fi

bundle="dtm_relay_linux.tar.gz"
stage="$OUT/linux-tar"
rm -rf "$stage"
mkdir -p "$stage/bin"

count=0
for platform in $(targets | awk '{ print $1 }'); do
	bin="$OUT/linux/$platform/dtm_relay"
	if [ ! -f "$bin" ]; then
		echo "missing binary: $bin" >&2
		exit 1
	fi
	cp "$bin" "$stage/bin/dtm_relay-$platform"
	chmod 0755 "$stage/bin/dtm_relay-$platform"
	count=$((count + 1))
done
if [ "$count" -ne 4 ]; then
	echo "expected 4 platforms, staged $count" >&2
	exit 1
fi

cp "$ROOT/linux/install-linux.sh" "$stage/install-linux.sh"
cp "$ROOT/linux/dtm_relay.service" "$stage/dtm_relay.service"
chmod 0755 "$stage/install-linux.sh"
printf '%s\n' "$VERSION" > "$stage/VERSION"

cat > "$stage/README.txt" <<EOF
Soty LAN relay (dtm_relay) $VERSION for generic Linux
=====================================================

Static binaries for: $(targets | awk '{ print $1 }' | tr '\n' ' ')
No shared libraries, no runtime dependencies.

Install (systemd, root):
  tar -xzf dtm_relay_linux.tar.gz
  sha256sum -c SHA256SUMS
  sudo ./install-linux.sh

The installer picks the binary for this machine, verifies its SHA-256,
creates the dtm-relay user, writes /etc/default/dtm-relay and
/etc/systemd/system/dtm_relay.service, then enables and starts the unit.

Identity: /var/lib/dtm-relay/identity. NEVER delete it: clients pin this
Ed25519 key and will report IDENTITY CHANGED if it changes. Reinstalling
keeps the file; only --uninstall --purge removes it.

Default is ws:// on the LAN, port 3100. Do not forward it to the internet:
a public relay must sit behind wss:// (nginx/caddy). See the repository
README for the nginx snippet.

Status and the invite:
  systemctl status dtm_relay
  journalctl -u dtm_relay -n 50 | grep 'soty://host'

Русский: распакуйте архив, сверьте SHA-256 и запустите ./install-linux.sh
от root. Ключ /var/lib/dtm-relay/identity не удалять — клиенты пиннят его,
переустановка файл сохраняет. По умолчанию это LAN-релей на ws://:3100,
в интернет его пробрасывать нельзя — только за wss://.
EOF

(
	cd "$stage"
	sha256sum bin/* install-linux.sh dtm_relay.service > SHA256SUMS
)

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
bins="$(find "$check/bin" -maxdepth 1 -type f | wc -l)"
[ "$bins" -eq 4 ] || {
	echo "tarball has $bins binaries, expected 4" >&2
	exit 1
}

echo "bundle $OUT/$bundle"
( cd "$OUT" && sha256sum "$bundle" )
