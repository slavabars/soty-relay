#!/usr/bin/env python3
"""Build the static opkg feed from the router .ipk files.

Usage:
  VERSION=1.7.24+42 ./openwrt/build-feed.py \
      --sign-key ../../../repo-keys/opkg.key \
      --public-key ../../../repo-keys/opkg.pub \
      --usign /path/to/usign

The feed layout is:
  dist/feed/opkg/24.10/<arch>/<packages>.ipk
  dist/feed/opkg/24.10/<arch>/Packages{,.gz,.sig}
  dist/feed/opkg/soty.pub
  dist/feed/opkg/README.txt
  dist/feed/install-router.sh

Old .ipk files in the target directories are kept, so the index also serves
previous versions for rollback. The private signing key is never copied into
the feed.
"""

import argparse
import gzip
import hashlib
import io
import os
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ARCHES = ROOT / "openwrt" / "arches.txt"

README = """Soty router packages for OpenWrt 24.10
=====================================

Feed URL:
  https://repo.soty.su/opkg/24.10/<arch>

Install:
  wget -O /tmp/install-soty.sh https://repo.soty.su/install-router.sh
  sh /tmp/install-soty.sh
  # or manually:
  echo 'src/gz soty https://repo.soty.su/opkg/24.10/<arch>' >> /etc/opkg/customfeeds.conf
  opkg update
  opkg install dtm_relay luci-app-dtm-relay

LoRa gateway (optional, Heltec V3/V4):
  opkg install dtm_lora_gw luci-app-dtm-lora

The Meshtastic TCP API on 4403 is unauthenticated. Keep it on the LAN.
The relay and LoRa binaries are static Go builds; installed size is about
6 MiB each, so use a router with 16 MiB+ flash or USB storage.

Signing key fingerprint: {fingerprint}
Public key: https://repo.soty.su/opkg/soty.pub

Русский: добавьте feed, выполните opkg update и установите пакеты.
Порт Meshtastic 4403 не пробрасывайте в интернет.
"""

INSTALLER = """#!/bin/sh
# Install the Soty router packages from repo.soty.su.
#
#   wget -O /tmp/install-soty.sh https://repo.soty.su/install-router.sh
#   sh /tmp/install-soty.sh [--lora]
#
# Supports OpenWrt 24.10 (opkg). OpenWrt 25.12 uses apk; the feed for it is
# not published yet.
set -eu

BASE="${{SOTY_REPO:-https://repo.soty.su}}"
RELEASE="24.10"
LORA=0
[ "${{1:-}}" = "--lora" ] && LORA=1

. /etc/openwrt_release 2>/dev/null || true
case "${{DISTRIB_RELEASE:-}}" in
    24.10*) ;;
    *) echo "This feed supports OpenWrt 24.10, found: ${{DISTRIB_RELEASE:-unknown}}" >&2; exit 1 ;;
esac

command -v opkg >/dev/null 2>&1 || {{ echo "opkg not found" >&2; exit 1; }}
arch="$(opkg print-architecture | awk '$1 != "all" && $1 != "noarch" {{ print $1; exit }}')"
[ -n "$arch" ] || {{ echo "cannot detect the package architecture" >&2; exit 1; }}
feed="$BASE/opkg/$RELEASE/$arch"

if ! grep -qxF "src/gz soty $feed" /etc/opkg/customfeeds.conf 2>/dev/null; then
    echo "src/gz soty $feed" >> /etc/opkg/customfeeds.conf
fi

if command -v uclient-fetch >/dev/null 2>&1; then
    uclient-fetch -q -O /tmp/soty.pub "$BASE/opkg/soty.pub" || true
    if command -v opkg-key >/dev/null 2>&1; then
        opkg-key add /tmp/soty.pub || true
    fi
fi

opkg update
opkg install dtm_relay luci-app-dtm-relay
if [ "$LORA" = 1 ]; then
    opkg install dtm_lora_gw luci-app-dtm-lora
fi

echo "Soty packages installed. LuCI: Services -> Soty relay / Soty radio."
"""


def arches():
    return [
        line.split()[0]
        for line in ARCHES.read_text().splitlines()
        if line.strip() and not line.lstrip().startswith("#")
    ]


def read_control(ipk):
    with tarfile.open(ipk, "r:gz") as outer:
        member = next(
            (m for m in outer.getmembers()
             if m.name.lstrip("./") == "control.tar.gz"),
            None,
        )
        if member is None:
            raise RuntimeError(f"{ipk}: no control.tar.gz")
        control_tar = outer.extractfile(member).read()
    with tarfile.open(fileobj=io.BytesIO(control_tar), mode="r:gz") as inner:
        member = next(
            (m for m in inner.getmembers()
             if m.name.lstrip("./") == "control"),
            None,
        )
        if member is None:
            raise RuntimeError(f"{ipk}: no control file")
        return inner.extractfile(member).read().decode("utf-8")


def parse_control(text):
    fields = []
    for line in text.splitlines():
        if line.startswith((" ", "\t")) and fields:
            key, value = fields[-1]
            fields[-1] = (key, value + "\n" + line)
        elif ":" in line:
            key, value = line.split(":", 1)
            fields.append((key.strip(), value.strip()))
    return fields


def package_entry(ipk):
    control = read_control(ipk)
    fields = [
        (key, value)
        for key, value in parse_control(control)
        if value.strip() and key.lower() not in
        ("filename", "size", "sha256sum", "description")
    ]
    description = next(
        (value for key, value in parse_control(control)
         if key.lower() == "description"),
        "",
    )
    values = dict(fields)
    digest = hashlib.sha256(ipk.read_bytes()).hexdigest()
    lines = [f"{key}: {value}" for key, value in fields]
    lines.append(f"Filename: {ipk.name}")
    lines.append(f"Size: {ipk.stat().st_size}")
    lines.append(f"SHA256sum: {digest}")
    if description.strip():
        lines.append(f"Description: {description}")
    return (
        values.get("Package", ""),
        values.get("Version", ""),
        "\n".join(lines) + "\n",
    )


def build_index(directory, usign, sign_key, public_key):
    entries = [package_entry(ipk) for ipk in sorted(directory.glob("*.ipk"))]
    if not entries:
        raise RuntimeError(f"{directory}: no .ipk files")
    entries.sort(key=lambda item: (item[0], item[1]))
    packages = directory / "Packages"
    packages.write_text("\n\n".join(entry.rstrip() for _, _, entry in entries) + "\n",
                        encoding="utf-8")
    with open(packages, "rb") as source, \
            open(str(packages) + ".gz", "wb") as raw:
        with gzip.GzipFile(fileobj=raw, mode="wb", compresslevel=9,
                           mtime=0) as compressed:
            compressed.write(source.read())
    signature = Path(str(packages) + ".sig")
    subprocess.run([usign, "-S", "-m", str(packages), "-s", sign_key,
                    "-x", str(signature)], check=True)
    subprocess.run([usign, "-V", "-m", str(packages), "-x", str(signature),
                    "-p", public_key], check=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--version", required=True)
    parser.add_argument("--dist", default=str(ROOT / "dist"))
    parser.add_argument("--out", default=None)
    parser.add_argument("--release", default="24.10")
    parser.add_argument("--sign-key", default=os.environ.get("SOTY_SIGN_KEY"))
    parser.add_argument("--public-key", default=os.environ.get("SOTY_SIGN_PUB"))
    parser.add_argument("--usign", default=os.environ.get("USIGN", "usign"))
    args = parser.parse_args()

    dist = Path(args.dist)
    out = Path(args.out) if args.out else dist / "feed"
    feed_root = out / "opkg"
    feed = feed_root / args.release
    if not (args.sign_key and args.public_key):
        raise SystemExit("--sign-key and --public-key are required")

    fingerprint = subprocess.check_output(
        [args.usign, "-F", "-p", args.public_key], text=True
    ).strip()

    for arch in arches():
        target = feed / arch
        target.mkdir(parents=True, exist_ok=True)
        required = [
            dist / f"dtm_relay_{args.version}-1_{arch}.ipk",
            dist / f"dtm_lora_gw_{args.version}-1_{arch}.ipk",
            dist / f"luci-app-dtm-relay_{args.version}-1_all.ipk",
            dist / f"luci-app-dtm-lora_{args.version}-1_all.ipk",
        ]
        for ipk in required:
            if not ipk.is_file():
                raise SystemExit(f"missing package: {ipk}")
            shutil.copy2(ipk, target / ipk.name)
        build_index(target, args.usign, args.sign_key, args.public_key)
        print(f"index {target}")

    feed_root.mkdir(parents=True, exist_ok=True)
    public = feed_root / "soty.pub"
    shutil.copy2(args.public_key, public)
    (feed_root / "README.txt").write_text(
        README.format(fingerprint=fingerprint), encoding="utf-8"
    )
    installer = out / "install-router.sh"
    installer.write_text(INSTALLER.format(), encoding="utf-8")
    installer.chmod(0o755)
    (feed_root / "index.html").write_text(
        "<!doctype html><meta charset=utf-8><title>Soty router packages</title>"
        "<h1>Soty router packages</h1><p>OpenWrt 24.10 opkg feed.</p>"
        "<pre>sh https://repo.soty.su/install-router.sh</pre>"
        "<p><a href=\"README.txt\">README</a> · "
        "<a href=\"soty.pub\">signing key</a></p>\n",
        encoding="utf-8",
    )
    print(f"fingerprint {fingerprint}")
    print(f"feed {out}")


if __name__ == "__main__":
    main()
