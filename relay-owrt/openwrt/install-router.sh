#!/bin/sh
# Install the Soty router packages from repo.soty.su.
#
#   wget -O /tmp/install-soty.sh https://repo.soty.su/install-router.sh
#   sh /tmp/install-soty.sh [--lora]
#
# OpenWrt 24.10 uses opkg; OpenWrt 25.12 uses apk. The script detects the
# package manager and the architecture.
set -eu

BASE="${SOTY_REPO:-https://repo.soty.su}"
LORA=0
[ "${1:-}" = "--lora" ] && LORA=1

. /etc/openwrt_release 2>/dev/null || true

fetch() {
    url="$1"
    dest="$2"
    if command -v uclient-fetch >/dev/null 2>&1; then
        uclient-fetch -q -O "$dest" "$url"
    elif command -v wget >/dev/null 2>&1; then
        wget -q -O "$dest" "$url"
    elif command -v curl >/dev/null 2>&1; then
        curl -fsSL -o "$dest" "$url"
    else
        echo "no HTTP client (uclient-fetch, wget or curl)" >&2
        exit 1
    fi
}

if command -v apk >/dev/null 2>&1; then
    case "${DISTRIB_RELEASE:-}" in
        25.12*) ;;
        *) echo "apk feed supports OpenWrt 25.12, found: ${DISTRIB_RELEASE:-unknown}" >&2; exit 1 ;;
    esac
    arch="$(apk --print-arch)"
    [ -n "$arch" ] || { echo "cannot detect the apk architecture" >&2; exit 1; }
    repo="$BASE/apk/25.12/$arch/packages.adb"
    key="$BASE/apk/25.12/soty-25.12.pem"
    mkdir -p /etc/apk/keys /etc/apk/repositories.d
    fetch "$key" /etc/apk/keys/soty-25.12.pem
    grep -qxF "$repo" /etc/apk/repositories.d/customfeeds.list 2>/dev/null ||
        echo "$repo" >> /etc/apk/repositories.d/customfeeds.list
    apk update
    apk add dtm_relay luci-app-dtm-relay
    if [ "$LORA" = 1 ]; then
        apk add dtm_lora_gw luci-app-dtm-lora
    fi
    echo "Soty packages installed. LuCI: Services -> Soty relay / Soty radio."
    exit 0
fi

if command -v opkg >/dev/null 2>&1; then
    case "${DISTRIB_RELEASE:-}" in
        24.10*) ;;
        *) echo "opkg feed supports OpenWrt 24.10, found: ${DISTRIB_RELEASE:-unknown}" >&2; exit 1 ;;
    esac
    arch="$(opkg print-architecture | awk '$1 != "all" && $1 != "noarch" { print $1; exit }')"
    [ -n "$arch" ] || { echo "cannot detect the opkg architecture" >&2; exit 1; }
    feed="$BASE/opkg/24.10/$arch"
    if ! grep -qxF "src/gz soty $feed" /etc/opkg/customfeeds.conf 2>/dev/null; then
        echo "src/gz soty $feed" >> /etc/opkg/customfeeds.conf
    fi
    fetch "$BASE/opkg/soty.pub" /tmp/soty.pub
    if command -v opkg-key >/dev/null 2>&1; then
        opkg-key add /tmp/soty.pub || true
    fi
    opkg update
    opkg install dtm_relay luci-app-dtm-relay
    if [ "$LORA" = 1 ]; then
        opkg install dtm_lora_gw luci-app-dtm-lora
    fi
    echo "Soty packages installed. LuCI: Services -> Soty relay / Soty radio."
    exit 0
fi

echo "neither apk nor opkg found" >&2
exit 1
