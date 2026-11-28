#!/system/bin/sh
# Збір того, що без root недоступне. ЛИШЕ ЧИТАННЯ: копіює стокові wlan-модулі й тексти
# в /data/local/tmp/tw-root, нічого не вантажить, не вивантажує і не змінює.
# Запуск: adb shell '/debug_ramdisk/su -c "sh /data/local/tmp/root-collect.sh"'
OUT=/data/local/tmp/tw-root
rm -rf "$OUT"; mkdir -p "$OUT/ko"
cd "$OUT" || exit 1
sec() { echo; echo "===== $* ====="; }

{
sec "who"; id; getenforce; magisk -v 2>&1

sec "module dirs"
for d in /vendor_dlkm/lib/modules /vendor/lib/modules /system_dlkm/lib/modules; do
  [ -d "$d" ] || continue
  echo "--- $d: $(ls "$d" | grep -c '\.ko$') .ko"
  ls -la "$d" | grep -iE 'wlan|cld|cnss|icnss|cfg80211|mac80211|qca|modules\.' | head -40
done

sec "copy wlan-related .ko"
for d in /vendor_dlkm/lib/modules /vendor/lib/modules; do
  [ -d "$d" ] || continue
  for f in "$d"/qca_cld3_wlan.ko "$d"/cfg80211.ko "$d"/mac80211.ko "$d"/icnss2.ko "$d"/cnss_nl.ko \
           "$d"/cnss_prealloc.ko "$d"/cnss_utils.ko "$d"/wlan_firmware_service.ko "$d"/cnss_plat_ipc_qmi_svc.ko; do
    [ -f "$f" ] && cp "$f" "$OUT/ko/" && echo "$(sha256sum "$f" | cut -c1-64)  $(stat -c %s "$f")  $f"
  done
  for f in modules.dep modules.load modules.softdep modules.alias modules.blocklist modules.options; do
    [ -f "$d/$f" ] && cp "$d/$f" "$OUT/$(basename "$d")-$(echo "$d" | cut -d/ -f2)-$f"
  done
done

sec "/sys/module (root)"
for n in qca_cld3_wlan cfg80211 icnss2 cnss_nl cnss_prealloc cnss_utils wlan_firmware_service; do
  m=/sys/module/$n; [ -d "$m" ] || { echo "$n: не завантажено"; continue; }
  echo "$n: coresize=$(cat $m/coresize) initsize=$(cat $m/initsize) taint=[$(cat $m/taint)] refcnt=$(cat $m/refcnt 2>/dev/null) srcversion=$(cat $m/srcversion 2>/dev/null) holders=[$(ls $m/holders 2>/dev/null | tr '\n' ' ')]"
done
echo "--- параметри qca_cld3_wlan"
for p in /sys/module/qca_cld3_wlan/parameters/*; do printf '  %s = %s\n' "${p##*/}" "$(cat "$p" 2>&1 | head -c 200)"; done
echo "--- адреси секцій qca_cld3_wlan"
for s in .text .rodata .data .bss .symtab .strtab __param .init.data; do
  [ -f "/sys/module/qca_cld3_wlan/sections/$s" ] && echo "  $s $(cat "/sys/module/qca_cld3_wlan/sections/$s")"
done
echo "--- build-id"
od -A n -t x1 /sys/module/qca_cld3_wlan/notes/.note.gnu.build-id 2>&1 | tr -d '\n'; echo

sec "/proc/modules (wlan)"
grep -E 'qca_cld3_wlan|cfg80211|icnss2|cnss' /proc/modules

sec "dmesg wlan"
dmesg > "$OUT/dmesg-full.txt" 2>&1
grep -iE 'wlan|qcacld|icnss|cnss|wpss|hdd_|wma_|Host SW|cfg80211|con_mode' "$OUT/dmesg-full.txt" | head -400 > "$OUT/dmesg-wlan.txt"
wc -l "$OUT/dmesg-full.txt" "$OUT/dmesg-wlan.txt"
grep -iE 'Host SW|driver.*version|fw_build|FW Version|fw_version|loaded|qcacld|wlan: Loading|wlan_hdd_state|WLAN FW' "$OUT/dmesg-wlan.txt" | head -30

sec "debugfs / sysfs wlan"
for f in /sys/kernel/debug/icnss/stats /sys/kernel/wifi/wlan/version /sys/wifi/wlan/version \
         /sys/kernel/wlan/driver_version /sys/class/net/wlan0/device/uevent; do
  [ -e "$f" ] && { echo "--- $f"; head -c 3000 "$f" 2>&1; echo; }
done
ls /sys/kernel/debug/icnss /sys/kernel/debug/wlan 2>&1 | head -40

sec "magisk: чому su нема в PATH"
ls -la /debug_ramdisk 2>&1 | head -20
grep -E ' /system/bin| /system | magisk' /proc/mounts | head -10
tail -60 /cache/magisk.log 2>&1 > "$OUT/magisk-log-tail.txt"; grep -iE 'error|fail|mount|inject|su|zygisk|bin' "$OUT/magisk-log-tail.txt" | head -30
} > "$OUT/root-collect.txt" 2>&1

chmod -R a+rX "$OUT"
echo "готово: $OUT ($(wc -l < "$OUT/root-collect.txt") рядків), модулів: $(ls "$OUT/ko" | wc -l)"
