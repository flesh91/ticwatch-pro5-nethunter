#!/bin/bash
# Забирає джерела під стоковий драйвер TicWatch Pro 5 (qcacld 2.0.9.22D) — по одному знімку
# без історії, рівно на потрібних комітах. Запускати на РЕГІСТРОЗАЛЕЖНІЙ файловій системі
# (у ядрі є xt_DSCP.c і xt_dscp.c): на macOS — окремий APFS-том, див. README.
#
#   build/fetch-sources.sh <каталог>        # напр. csbuild
#
# Чому саме ці коміти:
#   Стоковий драйвер — 2.0.9.22D. В AOSP він прийшов із релізом Qualcomm
#   AU_LINUX_ANDROID_LW.UM.2.3.R1.11.00.00.203.030 (Wear). Для чотирьох WLAN-репо беремо
#   другого з батьків merge-коміту цього релізу, тобто чисте дерево Qualcomm без правок Google.
#   Ядро — kernel/msm, гілка android13 Pixel Watch (той самий SoC), 5.15.144, KMI android13-8:
#   та сама версія і те саме покоління KMI, що в `uname -r` годинника.
set -euo pipefail
dst=${1:?каталог призначення}
mkdir -p "$dst"; cd "$dst"
G=https://android.googlesource.com

fetch() { # <шлях> <репо> <коміт>
  local path=$1 repo=$2 sha=$3
  if [ -d "$path/.git" ] && [ "$(git -C "$path" rev-parse HEAD 2>/dev/null)" = "$sha" ]; then
    echo "== $path: вже на $sha"; return
  fi
  echo "== $path <- $repo @ ${sha:0:12}"
  mkdir -p "$path"
  git -C "$path" init -q
  git -C "$path" remote remove origin 2>/dev/null || true
  git -C "$path" remote add origin "$G/$repo"
  git -C "$path" fetch -q --depth 1 origin "$sha"
  git -C "$path" -c advice.detachedHead=false checkout -q FETCH_HEAD
}

# ядро: "Merge android13-5.15-2024-03_r5 into android13-msm-pixelwatch-5.15-tm"
fetch msm-kernel                 kernel/msm                          88fb410ab1f847cc2a39a4405003182c962fe6b7
# WLAN, реліз LW.UM.2.3.R1.11.00.00.203.030
fetch wlan/qcacld-3.0            kernel/msm-modules/qcacld           d3fb533af00439e76d2d3c1d98ebe26451f061f5  # містить 7b2dc5e47e2f "Release 2.0.9.22D"
fetch wlan/qca-wifi-host-cmn     kernel/msm-modules/qca-wfi-host-cmn f63d496526d98d04ec8a5e0ff8389125016abf51
fetch wlan/platform              kernel/msm-modules/wlan-platform    d2c9f271b42ecb1eae847ba696bc3e8240644978
# fw-api: не з релізу .030 (там ревізія WMI 1473), а коміт "fw-api: CL 26614150" (2024-05-13) з
# ревізією 1482 — саме вона вшита у стоковий модуль (init_cmd_send_tlv, 0x5ca).
fetch wlan/fw-api                kernel/msm-modules/wlan-fw-api      d66d9e683dc6f0b7afa8d65c28089540ff2d155b

echo
grep -E 'QWLAN_VERSIONSTR' wlan/qcacld-3.0/core/mac/inc/qwlan_version.h
sed -n 2,4p msm-kernel/Makefile | tr '\n' ' '; echo
[ -f msm-kernel/net/netfilter/xt_DSCP.c ] && [ -f msm-kernel/net/netfilter/xt_dscp.c ] \
  && echo "файлова система регістрозалежна: ok" \
  || { echo "!! xt_DSCP.c / xt_dscp.c злиплися: файлова система не розрізняє регістр"; exit 9; }
