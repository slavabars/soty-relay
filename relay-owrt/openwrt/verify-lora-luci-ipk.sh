#!/bin/sh
# Verify the noarch luci-app-dtm-lora .ipk built by build-lora-luci-ipk.sh.
#
#   VERSION=X.Y.Z+N ./openwrt/verify-lora-luci-ipk.sh
set -eu

VERSION="${VERSION:-0.1.0}"
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
OUT="${OUT:-$ROOT/dist}"
IPK="$OUT/luci-app-dtm-lora_${VERSION}-1_all.ipk"

fail() { echo "FAIL: $*" >&2; exit 1; }
[ -f "$IPK" ] || fail "missing $IPK"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
tar -xzf "$IPK" -C "$tmp"
members="$(tar -tzf "$IPK" | sed 's#^\./##' | sort | tr '\n' ' ')"
[ "$members" = "control.tar.gz data.tar.gz debian-binary " ] ||
	fail "unexpected .ipk members: $members"

mkdir "$tmp/control" "$tmp/data"
tar -xzf "$tmp/control.tar.gz" -C "$tmp/control"
tar -xzf "$tmp/data.tar.gz" -C "$tmp/data"

grep -qx "Package: luci-app-dtm-lora" "$tmp/control/control" || fail "wrong Package"
grep -qx "Version: ${VERSION}-1" "$tmp/control/control" || fail "wrong Version"
grep -qx "Architecture: all" "$tmp/control/control" || fail "wrong Architecture"
grep -q "Depends:.*dtm_lora_gw" "$tmp/control/control" || fail "missing dtm_lora_gw dependency"
grep -q "Depends:.*dtm_relay" "$tmp/control/control" || fail "missing dtm_relay dependency"

for f in \
	www/luci-static/resources/view/dtm_lora/overview.js \
	www/luci-static/resources/view/dtm_lora/settings.js \
	usr/libexec/dtm-lora-status \
	usr/share/luci/menu.d/luci-app-dtm-lora.json \
	usr/share/rpcd/acl.d/luci-app-dtm-lora.json; do
	[ -f "$tmp/data/$f" ] || fail "missing $f"
done
[ "$(find "$tmp/data/usr/lib/lua/luci/i18n" -name 'luci-app-dtm-lora.*.lmo' | wc -l)" -eq 5 ] ||
	fail "expected 5 compiled translations"
sh -n "$tmp/data/usr/libexec/dtm-lora-status" || fail "invalid helper shell"
command -v node >/dev/null 2>&1 || fail "node is required for JS syntax checks"
node --check "$tmp/data/www/luci-static/resources/view/dtm_lora/overview.js" ||
	fail "overview.js does not parse"
node --check "$tmp/data/www/luci-static/resources/view/dtm_lora/settings.js" ||
	fail "settings.js does not parse"
python3 -m json.tool "$tmp/data/usr/share/luci/menu.d/luci-app-dtm-lora.json" >/dev/null ||
	fail "invalid menu JSON"
python3 -m json.tool "$tmp/data/usr/share/rpcd/acl.d/luci-app-dtm-lora.json" >/dev/null ||
	fail "invalid ACL JSON"
if find "$tmp/data" -type f | grep -qE '\.(po|db|env)$|host\.db|identity'; then
	fail "package contains a forbidden file"
fi

command -v node >/dev/null 2>&1 || fail "node is required for the view render test"
node "$ROOT/luci-app-dtm-lora/test/render.test.js" || fail "the views do not render"

echo "PASS: luci-app-dtm-lora $VERSION"
