#!/usr/bin/env bash
# Збирає Magisk-модуль у dist/ticwatch-inject-<ver>.zip, вкладаючи зібраний inject.ko.
# Бінарник .ko НЕ комітиться — він береться на етапі пакування і йде лише в реліз.
# Використання: build/make-magisk-zip.sh [шлях-до-inject.ko]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
KO_SRC="${1:-csbuild/ko/qca_cld3_wlan.inject.ko}"
VER=$(grep '^version=' magisk/module.prop | cut -d= -f2)
OUT="$ROOT/dist/ticwatch-inject-${VER}.zip"

[ -f "$KO_SRC" ] || { echo "немає .ko: $KO_SRC"; exit 1; }

TMP=$(mktemp -d)
cp -R magisk/. "$TMP"/
cp "$KO_SRC" "$TMP/qca_cld3_wlan.ko"
find "$TMP" -name .DS_Store -delete

mkdir -p "$ROOT/dist"
rm -f "$OUT"
( cd "$TMP" && zip -r -X -q "$OUT" . )
rm -rf "$TMP"

echo "зібрано: $OUT"
echo "розмір: $(ls -lh "$OUT" | awk '{print $5}')"
echo "sha256: $(shasum -a 256 "$OUT" | awk '{print $1}')"
echo "--- вміст ---"
unzip -l "$OUT"
