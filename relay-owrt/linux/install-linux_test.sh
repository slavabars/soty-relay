#!/usr/bin/env bash
# Test install-linux.sh from an unpacked dtm_relay_linux.tar.gz.
#
#   ./linux/install-linux_test.sh /path/to/unpacked/tarball
#
# Every case runs with --root, so the test needs no root, no systemd and
# writes only inside a temporary directory. It is the regression for the
# two rules that matter most: a usage error must not touch the disk, and a
# reinstall must never lose the Ed25519 identity.
set -u

SRC="${1:-}"
[ -n "$SRC" ] || { echo "usage: $0 <unpacked-tarball-dir>" >&2; exit 64; }
[ -x "$SRC/install-linux.sh" ] || {
	echo "no install-linux.sh in $SRC" >&2
	exit 64
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail=0
ok() { printf 'ok    %s\n' "$*"; }
bad() { printf 'FAIL  %s\n' "$*"; fail=1; }

# A rejected invocation must exit non-zero and leave no directory behind.
reject() {
	local desc="$1"; shift
	local root="$TMP/reject-$RANDOM"
	if ( cd "$SRC" && ./install-linux.sh --root "$root" "$@" ) >/dev/null 2>&1; then
		bad "$desc: exited 0"
	elif [ -e "$root" ]; then
		bad "$desc: created $root before failing"
	else
		ok "$desc"
	fi
}

reject "unknown platform" --platform mips
reject "non-numeric port" --port abc
reject "port out of range" --port 70000
reject "too many connections" --max-connections 999
reject "unknown storage" --storage ram
reject "zero retention" --retention-days 0
reject "federation without seed" --federation

# A corrupted checksum must abort before writing.
cp -R "$SRC" "$TMP/bad"
printf 'deadbeef  bin/dtm_relay-amd64\n' > "$TMP/bad/SHA256SUMS"
if ( cd "$TMP/bad" && ./install-linux.sh --root "$TMP/bad-root" ) >/dev/null 2>&1; then
	bad "corrupted checksum: exited 0"
elif [ -e "$TMP/bad-root" ]; then
	bad "corrupted checksum: created a root"
else
	ok "corrupted checksum"
fi

# Staging install: layout, mode and generated config.
R="$TMP/root"
( cd "$SRC" && ./install-linux.sh --root "$R" ) >/dev/null 2>&1 || bad "staging install failed"
[ -x "$R/usr/local/bin/dtm_relay" ] && ok "binary installed" || bad "binary missing"
[ -f "$R/etc/systemd/system/dtm_relay.service" ] && ok "unit installed" || bad "unit missing"
[ -f "$R/etc/default/dtm_relay" ] && ok "config installed" || bad "config missing"
grep -qx 'PORT=3100' "$R/etc/default/dtm_relay" && ok "config port" || bad "config port"
grep -q '^ANNOUNCE=ws://' "$R/etc/default/dtm_relay" && ok "config announce" || bad "config announce"
grep -qx "IDENTITY=$R/var/lib/dtm-relay/identity" "$R/etc/default/dtm_relay" &&
	ok "identity path" || bad "identity path"
cmp -s "$SRC/dtm_relay.service" "$R/etc/systemd/system/dtm_relay.service" &&
	ok "unit is shipped verbatim" || bad "unit was rewritten"

# Reinstall keeps an edited config.
sed -i 's/^PORT=3100$/PORT=3200/' "$R/etc/default/dtm_relay"
( cd "$SRC" && ./install-linux.sh --root "$R" ) >/dev/null 2>&1
grep -qx 'PORT=3200' "$R/etc/default/dtm_relay" &&
	ok "config kept on reinstall" || bad "config clobbered on reinstall"

( cd "$SRC" && ./install-linux.sh --root "$R" --force-config ) >/dev/null 2>&1
grep -qx 'PORT=3100' "$R/etc/default/dtm_relay" &&
	ok "force-config rewrites" || bad "force-config did nothing"

# Federation flags end up in EXTRA_ARGS, which the unit splits.
R2="$TMP/root-fed"
( cd "$SRC" && ./install-linux.sh --root "$R2" --federation \
	--seed 'wss://a.example/soty-ws|pk1' ) >/dev/null 2>&1
grep -qx 'EXTRA_ARGS=--federation --seed wss://a.example/soty-ws|pk1' \
	"$R2/etc/default/dtm_relay" && ok "federation args" || bad "federation args"

# Dry run writes nothing.
R3="$TMP/root-dry"
( cd "$SRC" && ./install-linux.sh --root "$R3" --dry-run ) >/dev/null 2>&1
[ ! -e "$R3" ] && ok "dry run writes nothing" || bad "dry run created $R3"

# Uninstall removes the service but never the key; only --purge does.
R4="$TMP/root-un"
( cd "$SRC" && ./install-linux.sh --root "$R4" ) >/dev/null 2>&1
mkdir -p "$R4/var/lib/dtm-relay"
printf 'seed' > "$R4/var/lib/dtm-relay/identity"
( cd "$SRC" && ./install-linux.sh --root "$R4" --uninstall ) >/dev/null 2>&1
[ ! -e "$R4/usr/local/bin/dtm_relay" ] && ok "uninstall removes binary" || bad "uninstall kept binary"
[ -f "$R4/var/lib/dtm-relay/identity" ] && ok "uninstall keeps identity" || bad "uninstall dropped identity"
( cd "$SRC" && ./install-linux.sh --root "$R4" --uninstall --purge ) >/dev/null 2>&1
[ ! -e "$R4/var/lib/dtm-relay/identity" ] && ok "purge removes identity" || bad "purge kept identity"

[ "$fail" -eq 0 ] || exit 1
