#!/bin/bash
# Builds hci_vhci.ko (virtual HCI controller, /dev/vhci) for the watch kernel as an external
# module, against the kernel prepared by kernel-prep.sh (same symbol CRCs as the watch).
# The watch kernel has Bluetooth built in (CONFIG_BT=y) but not CONFIG_BT_HCIVHCI; bluebinder
# needs /dev/vhci to bridge the Android Bluetooth HAL into BlueZ.
#   build/build-vhci.sh            -> csbuild/btvhci/hci_vhci.ko
set -euo pipefail
cd "$(dirname "$0")/.."
CS="$PWD/csbuild"
[ -s "$CS/out/Module.symvers" ] || { echo "run build/kernel-prep.sh first"; exit 1; }
rm -rf "$CS/btvhci"; mkdir -p "$CS/btvhci"
cp "$CS/msm-kernel/drivers/bluetooth/hci_vhci.c" "$CS/btvhci/"
echo 'obj-m += hci_vhci.o' > "$CS/btvhci/Kbuild"
docker run --rm -v "$CS":/cs nh-kbuild bash -c '
set -e
echo "#define UTS_RELEASE \"5.15.144-android13-8-gc8ae98590581-ab151\"" > /cs/out/include/generated/utsrelease.h
make -C /cs/msm-kernel O=/cs/out M=/cs/btvhci ARCH=arm64 LLVM=1 LLVM_IAS=1 -j"$(nproc)" \
  KCFLAGS="-D__ANDROID_COMMON_KERNEL__" modules
llvm-strip --strip-debug /cs/btvhci/hci_vhci.ko
modinfo -F vermagic /cs/btvhci/hci_vhci.ko'
echo "built: $CS/btvhci/hci_vhci.ko"
