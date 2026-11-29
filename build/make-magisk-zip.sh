#!/usr/bin/env bash
# Assembles the Magisk module into dist/ticwatch-inject-<ver>.zip, embedding the built inject.ko,
# hci_vhci.ko and the armhf bluebinder bundle (installed into the chroot by setup-nethunter-apps.sh).
# The .ko binary is NOT committed - it is pulled in at packaging time and ships only in the release.
# Usage: build/make-magisk-zip.sh [path-to-inject.ko]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
KO_SRC="${1:-csbuild/ko/qca_cld3_wlan.inject.ko}"
VER=$(grep '^version=' magisk/module.prop | cut -d= -f2)
OUT="$ROOT/dist/ticwatch-inject-${VER}.zip"

[ -f "$KO_SRC" ] || { echo "no .ko: $KO_SRC"; exit 1; }

VHCI_KO="${VHCI_KO:-csbuild/btvhci/hci_vhci.ko}"      # build/build-vhci.sh
BLUEBINDER_DIR="${BLUEBINDER_DIR:-csbuild/bluebinder}"  # build/build-bluebinder.sh
[ -f "$VHCI_KO" ] || { echo "no hci_vhci.ko: $VHCI_KO (build/build-vhci.sh)"; exit 1; }
[ -x "$BLUEBINDER_DIR/bluebinder" ] || { echo "no bluebinder: $BLUEBINDER_DIR (build/build-bluebinder.sh)"; exit 1; }

TMP=$(mktemp -d)
cp -R magisk/. "$TMP"/
cp "$KO_SRC" "$TMP/qca_cld3_wlan.ko"
cp "$VHCI_KO" "$TMP/hci_vhci.ko"
mkdir -p "$TMP/bluebinder" && cp "$BLUEBINDER_DIR"/* "$TMP/bluebinder/"
find "$TMP" -name .DS_Store -delete

mkdir -p "$ROOT/dist"
rm -f "$OUT"
( cd "$TMP" && zip -r -X -q "$OUT" . )
rm -rf "$TMP"

echo "built: $OUT"
echo "size: $(ls -lh "$OUT" | awk '{print $5}')"
echo "sha256: $(shasum -a 256 "$OUT" | awk '{print $1}')"
echo "--- contents ---"
unzip -l "$OUT"
