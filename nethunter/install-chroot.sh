#!/system/bin/sh
# Deploy a Kali rootfs into /data/local/nhsystem/kali-arm64 on the watch.
# Expects the archive pre-pushed to /data/local/tmp/kali-rootfs.tar.xz.
# Run as root: /debug_ramdisk/su -c 'sh install-chroot.sh'
#
# IMPORTANT about the architecture: the watch has a 64-bit kernel (aarch64) with COMPAT,
# while the Android userland is 32-bit. In the chroot BOTH armhf AND arm64 binaries run.
# The NetHunter app detects the device as arm64 and looks for the chroot at kali-arm64,
# so we name the folder kali-arm64 (even with an armhf rootfs inside - armhf binaries
# run through COMPAT).
set -e
NHSYS=/data/local/nhsystem
CHROOT=$NHSYS/kali-arm64
TAR=/data/local/tmp/kali-rootfs.tar.xz
BB=/data/adb/magisk/busybox

[ -f "$TAR" ] || { echo "no archive: $TAR"; exit 1; }

echo "free on /data: $($BB df -h /data | tail -1 | $BB awk '{print $4}')"
rm -rf "$CHROOT"; $BB mkdir -p "$CHROOT"; cd "$CHROOT"

echo "extracting (xz, ~5-7 GB, a few minutes)..."
$BB xzcat "$TAR" | $BB tar xpf - 2>/dev/null

# The Kali archive extracts into a nested directory (kali-armhf/ or kali-arm64/).
# If so, lift the contents up one level (instant renames, same partition).
inner=$($BB find "$CHROOT" -maxdepth 1 -mindepth 1 -type d -name 'kali-*' | head -n1)
if [ -n "$inner" ] && [ -d "$inner/bin" ]; then
  echo "lifting nested $($BB basename "$inner") up one level..."
  $BB mv "$CHROOT" "$NHSYS/_outer"
  $BB mv "$NHSYS/_outer/$($BB basename "$inner")" "$CHROOT"
  $BB rmdir "$NHSYS/_outer"
fi

echo "done. Top level: $($BB ls "$CHROOT" | tr '\n' ' ')"
[ -f "$CHROOT/etc/os-release" ] && $BB grep PRETTY_NAME "$CHROOT/etc/os-release"
echo "removing archive $TAR (frees ~1.7 GB)"; rm -f "$TAR"
echo "chroot deployed: $CHROOT"
