#!/bin/bash
# Builds bluebinder (mer-hybris) for the Kali chroot, which is armhf (32-bit userland).
# Runs in a kalilinux/kali-rolling linux/arm/v7 container (emulated on arm64/x86 hosts) and
# bundles the libraries the chroot does not have, so nothing is apt-installed on the watch.
# The binary gets DT_RPATH /usr/local/lib/nh-watch (applies to the libraries' own deps too).
#   build/build-bluebinder.sh      -> csbuild/bluebinder/{bluebinder, lib*.so.*, VERSION}
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/csbuild/bluebinder"; SRC="$PWD/csbuild/bluebinder-src"
REV="${BLUEBINDER_REV:-ebab7c3}"
[ -d "$SRC/.git" ] || git clone -q https://github.com/mer-hybris/bluebinder.git "$SRC"
git -C "$SRC" fetch -q origin && git -C "$SRC" checkout -q "$REV"
rm -rf "$OUT"; mkdir -p "$OUT"
docker run --rm --platform linux/arm/v7 -v "$SRC":/src:ro -v "$OUT":/out kalilinux/kali-rolling bash -c '
set -e; export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null
apt-get install -y -qq --no-install-recommends gcc libc6-dev make pkg-config \
  libgbinder-dev libglibutil-dev libglib2.0-dev libbluetooth-dev >/dev/null
cp -r /src /b && cd /b
make USE_SYSTEMD=0 CFLAGS="-O2 -Wl,--disable-new-dtags -Wl,-rpath,/usr/local/lib/nh-watch"
cp bluebinder /out/
L=/usr/lib/arm-linux-gnueabihf
cp -L $L/libgbinder.so.1 $L/libglibutil.so.1 $L/libglib-2.0.so.0 $L/libgobject-2.0.so.0 /out/
dpkg -l libgbinder1 libglibutil1 libglib2.0-0t64 | awk "/^ii/{print \$2, \$3}" > /out/VERSION'
echo "bluebinder $REV" >> "$OUT/VERSION"
cat "$OUT/VERSION"; ls -la "$OUT"
