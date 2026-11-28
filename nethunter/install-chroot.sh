#!/system/bin/sh
# Розгортання Kali rootfs у /data/local/nhsystem/kali-arm64 на годиннику.
# Очікує заздалегідь запушений архів у /data/local/tmp/kali-rootfs.tar.xz.
# Запускати від root: /debug_ramdisk/su -c 'sh install-chroot.sh'
#
# ВАЖЛИВО про архітектуру: годинник має 64-бітне ядро (aarch64) з COMPAT, а Android
# userland 32-бітний. У chroot працюють І armhf, І arm64 бінарі. Застосунок NetHunter
# визначає пристрій як arm64 і шукає chroot за шляхом kali-arm64, тому теку називаємо
# саме kali-arm64 (навіть якщо всередині armhf-rootfs — armhf-бінарі йдуть через COMPAT).
set -e
NHSYS=/data/local/nhsystem
CHROOT=$NHSYS/kali-arm64
TAR=/data/local/tmp/kali-rootfs.tar.xz
BB=/data/adb/magisk/busybox

[ -f "$TAR" ] || { echo "немає архіву: $TAR"; exit 1; }

echo "вільно на /data: $($BB df -h /data | tail -1 | $BB awk '{print $4}')"
rm -rf "$CHROOT"; $BB mkdir -p "$CHROOT"; cd "$CHROOT"

echo "розпаковую (xz, ~5-7 ГБ, кілька хвилин)…"
$BB xzcat "$TAR" | $BB tar xpf - 2>/dev/null

# Архів Kali розпаковується у вкладений каталог (kali-armhf/ або kali-arm64/).
# Якщо так — підіймаємо вміст на рівень вище (миттєві rename, той самий розділ).
inner=$($BB find "$CHROOT" -maxdepth 1 -mindepth 1 -type d -name 'kali-*' | head -n1)
if [ -n "$inner" ] && [ -d "$inner/bin" ]; then
  echo "піднімаю вкладений $($BB basename "$inner") на рівень вище…"
  $BB mv "$CHROOT" "$NHSYS/_outer"
  $BB mv "$NHSYS/_outer/$($BB basename "$inner")" "$CHROOT"
  $BB rmdir "$NHSYS/_outer"
fi

echo "готово. Верхній рівень: $($BB ls "$CHROOT" | tr '\n' ' ')"
[ -f "$CHROOT/etc/os-release" ] && $BB grep PRETTY_NAME "$CHROOT/etc/os-release"
echo "видаляю архів $TAR (звільнити ~1.7 ГБ)"; rm -f "$TAR"
echo "chroot розгорнуто: $CHROOT"
