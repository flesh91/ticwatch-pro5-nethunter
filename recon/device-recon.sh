#!/system/bin/sh
# Розвідка TicWatch Pro 5 (dace) для етапу 1. ЛИШЕ ЧИТАННЯ: нічого не пише в систему,
# не вантажить і не вивантажує модулі, не чіпає Wi-Fi і SELinux.
# Запуск: від shell (adb shell sh ...) або від root (su -c "sh ..."). Під root збирає більше.
# Результат: $OUT (за замовчуванням /data/local/tmp/tw-recon).

OUT=${1:-/data/local/tmp/tw-recon}
mkdir -p "$OUT" 2>/dev/null
cd "$OUT" || exit 1

sec() { echo; echo "===== $* ====="; }
run() { echo "\$ $*"; "$@" 2>&1; }

{
sec "who"
run id

sec "kernel"
run uname -a
run cat /proc/version
run cat /proc/cmdline

sec "props"
for p in ro.build.fingerprint ro.vendor.build.fingerprint ro.system.build.fingerprint \
         ro.build.version.release ro.build.version.sdk ro.build.version.security_patch \
         ro.product.device ro.product.model ro.product.vendor.device ro.board.platform \
         ro.boot.hardware ro.boot.hardware.platform ro.soc.model ro.soc.manufacturer \
         ro.product.cpu.abi ro.product.cpu.abilist ro.product.cpu.abilist32 ro.product.cpu.abilist64 \
         ro.zygote ro.product.first_api_level ro.vendor.api_level ro.board.api_level \
         ro.boot.verifiedbootstate ro.boot.flash.locked ro.boot.vbmeta.device_state \
         ro.boot.veritymode ro.boot.warranty_bit ro.secure ro.debuggable ro.adb.secure \
         ro.boot.slot_suffix ro.build.ab_update ro.virtual_ab.enabled \
         ro.boot.selinux ro.build.type ro.build.tags \
         ro.kernel.version ro.vendor.qti.soc_name ro.vendor.qti.soc_model; do
  printf '%s=%s\n' "$p" "$(getprop "$p")"
done
echo "--- getprop | wifi/wlan/wcnss/cnss"
getprop | grep -iE 'wifi|wlan|wcnss|cnss|qcacld|icnss' 2>&1

sec "root"
run ls -l /system/bin/su /system/xbin/su /sbin/su /debug_ramdisk/su
run which su magisk
command -v magisk >/dev/null 2>&1 && run magisk -v && run magisk -V
run getenforce

sec "modules (lsmod / /proc/modules)"
run lsmod
run cat /proc/modules

sec "module dirs"
for d in /vendor_dlkm/lib/modules /vendor/lib/modules /system_dlkm/lib/modules /lib/modules /odm/lib/modules; do
  [ -d "$d" ] || continue
  echo "--- $d"
  ls -la "$d" 2>&1 | head -400
  for f in modules.load modules.blocklist modules.options modules.softdep; do
    [ -f "$d/$f" ] && { echo "--- $d/$f"; cat "$d/$f"; }
  done
  [ -f "$d/modules.dep" ] && { echo "--- $d/modules.dep (wlan/cnss)"; grep -iE 'wlan|cld|cnss|icnss|qca|qmi|mhi|ipa' "$d/modules.dep"; }
done
echo "--- wlan-candidate .ko"
find /vendor_dlkm /vendor/lib/modules /system_dlkm -name '*.ko' 2>/dev/null | grep -iE 'wlan|cld|cnss|icnss|qca|wifi' | tee "$OUT/ko-paths.txt"

sec "modinfo"
for k in $(cat "$OUT/ko-paths.txt" 2>/dev/null); do
  echo "--- $k"
  modinfo "$k" 2>&1 | grep -viE '^(alias|parm):'
  echo "  parm:"; modinfo -F parm "$k" 2>&1 | grep -iE 'con_mode|fwpath|country|monitor|prealloc|cfg' | head -40
done

sec "/sys/module wlan/cnss"
for m in /sys/module/*; do
  n=${m##*/}
  case "$n" in *wlan*|*cld*|*cnss*|*icnss*|*qca*) ;; *) continue ;; esac
  echo "--- $n"
  [ -f "$m/version" ] && echo "version: $(cat "$m/version")"
  [ -f "$m/srcversion" ] && echo "srcversion: $(cat "$m/srcversion")"
  [ -f "$m/taint" ] && echo "taint: $(cat "$m/taint")"
  if [ -d "$m/parameters" ]; then
    for p in "$m"/parameters/*; do printf '  %s = %s\n' "${p##*/}" "$(cat "$p" 2>&1 | head -c 300)"; done
  fi
done
echo "--- розмір і секції завантажених wlan-модулів (для звірки зі своєю збіркою)"
for n in qca_cld3_wlan cfg80211 icnss2 cnss_nl cnss_prealloc cnss_utils wlan_firmware_service; do
  m=/sys/module/$n; [ -d "$m" ] || continue
  echo "$n: coresize=$(cat $m/coresize 2>&1) initsize=$(cat $m/initsize 2>&1) taint=$(cat $m/taint 2>&1) holders=[$(ls $m/holders 2>/dev/null | tr '\n' ' ')]"
  echo "  sections: $(ls -a $m/sections 2>&1 | tr '\n' ' ')"
done
echo "--- con_mode anywhere"
ls -l /sys/module/*/parameters/con_mode* 2>&1

sec "kernel config"
if [ -r /proc/config.gz ]; then
  zcat /proc/config.gz > "$OUT/config.txt" 2>/dev/null || gzip -dc /proc/config.gz > "$OUT/config.txt"
  grep -E '^(CONFIG_MODVERSIONS|CONFIG_MODULE_SIG[A-Z_]*|CONFIG_MODULE_FORCE_LOAD|CONFIG_MODULE_UNLOAD|CONFIG_CFG80211[A-Z_]*|CONFIG_MAC80211|CONFIG_NL80211_TESTMODE|CONFIG_USB_XHCI_HCD|CONFIG_USB_EHCI_HCD|CONFIG_USB_DWC3[A-Z_]*|CONFIG_USB_OTG|CONFIG_USB=|CONFIG_PREEMPT|CONFIG_KALLSYMS_ALL|CONFIG_DEBUG_FS|CONFIG_LOCALVERSION|CONFIG_ARM64_4K_PAGES|CONFIG_ARM64_16K_PAGES|CONFIG_COMPAT=|CONFIG_SYSVIPC|CONFIG_PACKET=|CONFIG_TUN)' "$OUT/config.txt"
  echo "(повний конфіг у config.txt)"
else
  echo "/proc/config.gz недоступний"
fi

sec "network / wifi"
run ls -l /sys/class/net
run ls -l /sys/class/ieee80211
for ph in /sys/class/ieee80211/*; do
  [ -d "$ph" ] || continue
  echo "--- $ph"; ls "$ph" 2>&1
  [ -f "$ph/macaddress" ] && echo "mac: (приховано)"
done
run ip link
run cmd wifi status
run cmd wifi get-country-code
echo "--- dumpsys wifi (фрагменти)"
dumpsys wifi 2>&1 | grep -iE 'supported.*band|5ghz|6ghz|60ghz|is5GHz|is24GHz|isDualBand|bands|SupportedFeatures|mIsWifiEnabled|Wi-Fi is|firmware|driver version|Firmware version|ChipCapabilities|isStaApConcurrency|StaStaConcurrency' | head -80
run cmd wifi get-softap-supported-features

sec "firmware / ini"
for d in /vendor/firmware_mnt/image /vendor/firmware /vendor/firmware/wlan /vendor/firmware/wlan/qca_cld \
         /vendor/etc/wifi /vendor/etc/wifi/* /data/vendor/firmware/wlan /data/vendor/wifi /mnt/vendor/persist/wlan \
         /vendor/rfs/msm/mpss/readonly/vendor/firmware; do
  [ -d "$d" ] && { echo "--- $d"; ls -la "$d" 2>&1 | grep -iE 'wlan|wcnss|bdwlan|qca|wpss|regdb|amss|m3|\.ini|cfg|^total' | head -60; }
done
echo "--- WCNSS_qcom_cfg.ini / *.ini"
for f in $(find /vendor /data/vendor /odm /mnt/vendor -iname 'WCNSS_qcom_cfg*.ini' 2>/dev/null); do
  echo "### $f"; cp "$f" "$OUT/" 2>/dev/null
  grep -iE 'monitor|con_mode|gEnable(Mon|Dual|Bmiss)|Band|gDot11Mode|gChannelBondingMode|gEnableSAP|gEnable_?Concurrent|packet_?log|gEnableTxPktCapture|gEnablePacketCapture|^END' "$f" | head -60
done

sec "dmesg (потрібен root)"
dmesg 2>&1 | grep -iE 'wlan|qcacld|icnss|cnss|wpss|fw_build|fw version|hdd_|wma_|cds_|Host SW|FW|ieee80211|cfg80211' | head -300 > "$OUT/dmesg-wlan.txt"
wc -l "$OUT/dmesg-wlan.txt"
grep -iE 'version|build|board|hw_ver|chip|soc_id|fw_build_id|fw_version|Host SW|qcacld|wlan_hdd_driver_version' "$OUT/dmesg-wlan.txt" | head -60
dmesg > "$OUT/dmesg-full.txt" 2>/dev/null

sec "debugfs (потрібен root)"
for f in /sys/kernel/debug/icnss/stats /sys/kernel/debug/icnss/fw_debug /sys/kernel/debug/wlan/version \
         /sys/kernel/debug/cnss/dev_boot /sys/kernel/wifi/wlan/version /sys/wifi/wlan/version \
         /sys/kernel/icnss/wlan_en_delay_ms /sys/kernel/icnss/qmi_record; do
  [ -e "$f" ] && { echo "--- $f"; head -c 2000 "$f" 2>&1; echo; }
done
run ls /sys/kernel/debug/icnss /sys/kernel/debug/wlan /sys/kernel/icnss /sys/kernel/wifi
run cat /proc/net/wireless

sec "ieee80211 phy info (якщо є iw)"
command -v iw >/dev/null 2>&1 && { run iw dev; run iw list > "$OUT/iw-list.txt"; grep -E 'Band|MHz|Supported interface modes|\* monitor|\* AP|\* managed|\* P2P' "$OUT/iw-list.txt" | head -80; } || echo "iw немає на пристрої"

sec "USB (хост?)"
run ls /sys/class/udc
run ls /sys/bus/usb/devices
run cat /sys/class/udc/*/current_speed

sec "storage / partitions"
run ls -l /dev/block/by-name
run df -h /data
} > "$OUT/recon.txt" 2>&1

echo "готово: $OUT/recon.txt ($(wc -l < "$OUT/recon.txt") рядків)"
