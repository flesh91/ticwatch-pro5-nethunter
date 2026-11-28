#!/bin/bash
# Компілює лише об'єкти ін'єкції, щоб швидко ловити помилки (без повної збірки модуля).
set -u
SRC=/cs/msm-kernel; OUT=/cs/out; Q=/cs/wlan/qcacld-3.0
A=(ARCH=arm64 LLVM=1 LLVM_IAS=1)
EXTRASYM="$(cat /cs/extra-symvers.list 2>/dev/null)"
make -C "$SRC" O="$OUT" M="$Q" "${A[@]}" \
  WLAN_ROOT="$Q" WLAN_PROFILE=wear MODNAME=qca_cld3_wlan DEVNAME=wlan BOARD_PLATFORM=monaco \
  CONFIG_QCA_CLD_WLAN=m CONFIG_QCA_WIFI_ISOC=0 CONFIG_QCA_WIFI_2_0=1 \
  CONFIG_CNSS_OUT_OF_TREE=y WLAN_CTRL_NAME=wlan CONFIG_ICNSS2=m CONFIG_CNSS_GENL=m CONFIG_WCNSS_MEM_PRE_ALLOC=m \
  CONFIG_FEATURE_FRAME_INJECTION_SUPPORT=y \
  KBUILD_EXTRA_SYMBOLS="$EXTRASYM" KBUILD_MODPOST_WARN=1 \
  KCFLAGS="-D__ANDROID_COMMON_KERNEL__ -DFEATURE_FRAME_INJECTION_SUPPORT -Wno-error -Wno-unknown-warning-option -Wno-error=implicit-int -Wno-error=implicit-function-declaration -Wno-error=int-conversion -Wno-error=incompatible-function-pointer-types" \
  core/wma/src/wma_injection.o core/hdd/src/wlan_hdd_inject.o core/hdd/src/wlan_hdd_tx_rx.o core/hdd/src/wlan_hdd_main.o 2>&1
