#!/usr/bin/env bash
# Verify the router release bundle built by openwrt/build-bundle.sh:
#
#   openwrt/verify-bundle.sh dist/dtm_relay-X.Y.Z+N-ipk.tar.gz
#
# The bundle carries five dtm_relay architectures, five dtm_lora_gw
# architectures, the noarch LuCI panels for both, SHA256SUMS and README.txt.
# The checks cover the checksum list, every control file and payload, the
# embedded versions, the ELF targets, the LoRa init/UCI files and the LuCI
# assets. No router and no Meshtastic device are needed.
set -euo pipefail

BUNDLE="${1:-}"
[ -n "$BUNDLE" ] || {
  echo "usage: $0 <dtm_relay-<version>-ipk.tar.gz>" >&2
  exit 64
}
[ -f "$BUNDLE" ] || {
  echo "no such bundle: $BUNDLE" >&2
  exit 1
}

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
NAME="$(basename "$BUNDLE")"
VERSION="${NAME#dtm_relay-}"
VERSION="${VERSION%-ipk.tar.gz}"
[ -n "$VERSION" ] || {
  echo "cannot read the version from $NAME" >&2
  exit 1
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
tar -xzf "$BUNDLE" -C "$TMP"
cd "$TMP"

for required in README.txt SHA256SUMS; do
  [ -f "$required" ] || {
    echo "bundle is missing $required" >&2
    exit 1
  }
done

ARCHES="aarch64_cortex-a53 arm_cortex-a7_neon-vfpv4 mips_24kc mipsel_24kc x86_64"
count="$(find . -maxdepth 1 -name '*.ipk' | wc -l)"
[ "$count" -eq 12 ] || {
  echo "bundle has $count packages, expected 12" >&2
  exit 1
}

# Every package must be listed in SHA256SUMS, and nothing else may be.
find . -maxdepth 1 -name '*.ipk' -printf '%f\n' | sort > "$TMP/files"
awk '{ print $2 }' SHA256SUMS | sort > "$TMP/listed"
cmp -s "$TMP/files" "$TMP/listed" || {
  echo "SHA256SUMS does not list exactly the 12 packages" >&2
  exit 1
}
sha256sum -c SHA256SUMS >/dev/null || {
  echo "SHA256SUMS does not match the packages" >&2
  exit 1
}

check_ipk_layout() {
  ipk="$1"
  members="$(tar -tzf "$ipk")"
  for member in ./debian-binary ./control.tar.gz ./data.tar.gz; do
    grep -qx "$member" <<<"$members" || {
      echo "$ipk: missing $member" >&2
      exit 1
    }
  done
  [ "$(tar -xzOf "$ipk" ./debian-binary)" = "2.0" ] || {
    echo "$ipk: bad debian-binary" >&2
    exit 1
  }
}

for arch in $ARCHES; do
  ipk="dtm_relay_${VERSION}-1_${arch}.ipk"
  [ -f "$ipk" ] || {
    echo "missing $ipk" >&2
    exit 1
  }
  check_ipk_layout "$ipk"

  dir="$TMP/relay-$arch"
  mkdir -p "$dir"
  tar -xzf "$ipk" -C "$dir"
  control="$(tar -xzOf "$dir/control.tar.gz" ./control)"
  grep -qx "Version: ${VERSION}-1" <<<"$control" || {
    echo "$ipk: wrong Version" >&2
    exit 1
  }
  grep -qx "Architecture: $arch" <<<"$control" || {
    echo "$ipk: wrong Architecture" >&2
    exit 1
  }
  tar -xzf "$dir/data.tar.gz" -C "$dir"
  bin="$dir/usr/bin/dtm_relay"
  [ -x "$bin" ] || {
    echo "$ipk: no executable payload" >&2
    exit 1
  }
  strings -a "$bin" | grep -F -- "$VERSION" >/dev/null || {
    echo "$ipk: binary does not embed $VERSION" >&2
    exit 1
  }

  filetype="$(file -b "$bin")"
  case "$arch" in
    aarch64_cortex-a53)
      grep -q 'ARM aarch64' <<<"$filetype" ;;
    arm_cortex-a7_neon-vfpv4)
      grep -q 'ARM' <<<"$filetype" && grep -q 'EABI5' <<<"$filetype" ;;
    mips_24kc)
      grep -q 'MIPS' <<<"$filetype" && grep -q 'MSB' <<<"$filetype" ;;
    mipsel_24kc)
      grep -q 'MIPS' <<<"$filetype" && grep -q 'LSB' <<<"$filetype" ;;
    x86_64)
      grep -q 'x86-64' <<<"$filetype" ;;
  esac || {
    echo "$ipk: unexpected ELF: $filetype" >&2
    exit 1
  }
  echo "OK  dtm_relay  $arch  $VERSION"
done

luci="luci-app-dtm-relay_${VERSION}-1_all.ipk"
[ -f "$luci" ] || {
  echo "missing $luci" >&2
  exit 1
}
check_ipk_layout "$luci"
ldir="$TMP/luci-relay"
mkdir -p "$ldir"
tar -xzf "$luci" -C "$ldir"
lcontrol="$(tar -xzOf "$ldir/control.tar.gz" ./control)"
grep -qx "Version: ${VERSION}-1" <<<"$lcontrol" || {
  echo "$luci: wrong Version" >&2
  exit 1
}
grep -qx "Architecture: all" <<<"$lcontrol" || {
  echo "$luci: wrong Architecture" >&2
  exit 1
}
for dep in luci-base rpcd uclient-fetch dtm_relay; do
  grep -q "Depends:.*$dep" <<<"$lcontrol" || {
    echo "$luci: missing dependency $dep" >&2
    exit 1
  }
done
tar -xzf "$ldir/data.tar.gz" -C "$ldir"
for f in \
  www/luci-static/resources/view/dtm_relay/overview.js \
  www/luci-static/resources/view/dtm_relay/settings.js \
  usr/libexec/dtm-relay-status \
  usr/share/luci/menu.d/luci-app-dtm-relay.json \
  usr/share/rpcd/acl.d/luci-app-dtm-relay.json; do
  [ -f "$ldir/$f" ] || {
    echo "$luci: missing $f" >&2
    exit 1
  }
done
sh -n "$ldir/usr/libexec/dtm-relay-status"
if command -v python3 >/dev/null 2>&1; then
  python3 -m json.tool "$ldir/usr/share/luci/menu.d/luci-app-dtm-relay.json" >/dev/null
  python3 -m json.tool "$ldir/usr/share/rpcd/acl.d/luci-app-dtm-relay.json" >/dev/null
fi
if command -v node >/dev/null 2>&1; then
  node --check "$ldir/www/luci-static/resources/view/dtm_relay/overview.js"
  node --check "$ldir/www/luci-static/resources/view/dtm_relay/settings.js"
fi
echo "OK  luci-app-dtm-relay  $VERSION"

# The LoRa packages have their own detailed verifiers; run them against the
# extracted bundle so release checks and CI share one implementation.
VERSION="$VERSION" OUT="$TMP" "$ROOT/openwrt/verify-lora-gw-ipk.sh"
VERSION="$VERSION" OUT="$TMP" "$ROOT/openwrt/verify-lora-luci-ipk.sh"

if [ "$(uname -m)" = "x86_64" ]; then
  x86="$TMP/relay-x86_64/usr/bin/dtm_relay"
  [ "$("$x86" --version)" = "$VERSION" ] || {
    echo "x86_64 dtm_relay --version does not match $VERSION" >&2
    exit 1
  }
fi

echo "PASS  $NAME"
