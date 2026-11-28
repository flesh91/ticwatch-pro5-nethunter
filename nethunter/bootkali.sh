#!/system/bin/sh
# Запуск Kali chroot (armhf) на TicWatch Pro 5. Працює при SELinux Enforcing,
# setenforce НЕ чіпає. Монтує proc/sys/dev, налаштовує DNS і заходить у chroot.
# Запускати від root (Magisk): /debug_ramdisk/su -c 'sh bootkali.sh'
CHROOT=/data/local/nhsystem/kali-arm64
BB=/data/adb/magisk/busybox

[ -d "$CHROOT" ] || { echo "немає chroot: $CHROOT (спершу install-chroot.sh)"; exit 1; }

busybox() { $BB "$@"; }

mnt() { busybox mountpoint -q "$2" || busybox mount "$@"; }

# /data має бути з dev,suid, інакше бінарі chroot не стартують
busybox mount -o remount,dev,suid /data 2>/dev/null

mnt -o bind /dev            "$CHROOT/dev"
mnt -o bind /dev/pts        "$CHROOT/dev/pts"
mnt -t proc proc            "$CHROOT/proc"
mnt -o bind /sys            "$CHROOT/sys"
# tmpfs для /dev/shm (деяким інструментам треба)
busybox mkdir -p "$CHROOT/dev/shm" 2>/dev/null
mnt -t tmpfs -o nosuid,nodev,mode=1777 tmpfs "$CHROOT/dev/shm"

# DNS і hosts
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
