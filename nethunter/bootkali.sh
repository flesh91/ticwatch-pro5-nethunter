#!/system/bin/sh
# Start the Kali chroot (armhf) on the TicWatch Pro 5. Works with SELinux Enforcing,
# does NOT touch setenforce. Mounts proc/sys/dev, sets up DNS and enters the chroot.
# Run as root (Magisk): /debug_ramdisk/su -c 'sh bootkali.sh'
CHROOT=/data/local/nhsystem/kali-arm64
BB=/data/adb/magisk/busybox

[ -d "$CHROOT" ] || { echo "no chroot: $CHROOT (run install-chroot.sh first)"; exit 1; }

busybox() { $BB "$@"; }

mnt() { busybox mountpoint -q "$2" || busybox mount "$@"; }

# /data must be dev,suid, otherwise chroot binaries will not start
busybox mount -o remount,dev,suid /data 2>/dev/null

mnt -o bind /dev            "$CHROOT/dev"
mnt -o bind /dev/pts        "$CHROOT/dev/pts"
mnt -t proc proc            "$CHROOT/proc"
mnt -o bind /sys            "$CHROOT/sys"
# tmpfs for /dev/shm (some tools need it)
busybox mkdir -p "$CHROOT/dev/shm" 2>/dev/null
mnt -t tmpfs -o nosuid,nodev,mode=1777 tmpfs "$CHROOT/dev/shm"

# DNS and hosts
printf 'nameserver 8.8.8.8\nnameserver 1.1.1.1\n' > "$CHROOT/etc/resolv.conf"
[ -f "$CHROOT/etc/hosts" ] || echo '127.0.0.1 localhost' > "$CHROOT/etc/hosts"

export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export TERM=${TERM:-xterm-256color}
export HOME=/root
export LANG=C.UTF-8

CMD="${*:-/bin/bash --login}"
exec $BB chroot "$CHROOT" /usr/bin/env -i \
  HOME=/root PATH=$PATH TERM=$TERM LANG=$LANG \
  /bin/bash -c "$CMD"
