#!/system/bin/sh
# TicWatch Pro 5 - swap the stock qca_cld3_wlan for the inject build.
# Mirrors the verified swaptest: Wi-Fi off -> rmmod stock -> insmod ours -> Wi-Fi back.
MODDIR=${0%/*}
KO="$MODDIR/qca_cld3_wlan.ko"
LOG="$MODDIR/swap.log"
: > "$LOG"
exec >>"$LOG" 2>&1
echo "=== $(date) ticwatch-inject swap ==="

# 1. Wait for boot to finish
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 60 ]; do sleep 2; i=$((i+1)); done
sleep 8

[ -f "$KO" ] || { echo "ERROR: missing $KO"; exit 1; }

echo "before: $(lsmod | grep -E '^qca_cld3_wlan' || echo 'not loaded')"
echo "coresize before=$(cat /sys/module/qca_cld3_wlan/coresize 2>/dev/null)"

# 2. Turn Wi-Fi off (Wear specific: WearWifiMediator re-enables it while setting=on)
WSET=$(settings get system clockwork_wifi_setting 2>/dev/null)
echo "clockwork_wifi_setting was=$WSET"
settings put system clockwork_wifi_setting off 2>/dev/null
svc wifi disable 2>/dev/null
sleep 3

# 3. Wait until the module is no longer in use (3rd lsmod column)
j=0
while [ $j -lt 20 ]; do
  used=$(lsmod | awk '/^qca_cld3_wlan/{print $3}')
  echo "try $j usedby=$used"
  { [ "$used" = "0" ] || [ -z "$used" ]; } && break
  sleep 1; j=$((j+1))
done

# 4. Swap
if rmmod qca_cld3_wlan 2>/dev/null; then
  echo "rmmod OK"
else
  echo "rmmod failed (maybe already unloaded or still busy)"
fi
sleep 1
if insmod "$KO"; then
  echo "insmod OK coresize=$(cat /sys/module/qca_cld3_wlan/coresize 2>/dev/null)"
else
  echo "insmod ERROR - restoring stock"
  modprobe qca_cld3_wlan 2>/dev/null || insmod /vendor_dlkm/lib/modules/qca_cld3_wlan.ko 2>/dev/null
fi

# 5. Restore Wi-Fi to its previous state
if [ "$WSET" = "on" ]; then
  settings put system clockwork_wifi_setting on 2>/dev/null
  svc wifi enable 2>/dev/null
  echo "Wi-Fi restored (on)"
fi
echo "=== done ==="
