#!/system/bin/sh
# TicWatch Pro 5 — підміна стокового qca_cld3_wlan на inject-збірку.
# Дзеркалить перевірений swaptest: Wi-Fi off -> rmmod стокового -> insmod нашого -> Wi-Fi повернути.
MODDIR=${0%/*}
KO="$MODDIR/qca_cld3_wlan.ko"
LOG="$MODDIR/swap.log"
: > "$LOG"
exec >>"$LOG" 2>&1
echo "=== $(date) ticwatch-inject swap ==="

# 1. Дочекатися завершення завантаження
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 60 ]; do sleep 2; i=$((i+1)); done
sleep 8

[ -f "$KO" ] || { echo "ПОМИЛКА: немає $KO"; exit 1; }

echo "before: $(lsmod | grep -E '^qca_cld3_wlan' || echo 'не завантажено')"
echo "coresize before=$(cat /sys/module/qca_cld3_wlan/coresize 2>/dev/null)"

# 2. Вимкнути Wi-Fi (специфіка Wear: WearWifiMediator вмикає назад, доки setting=on)
WSET=$(settings get system clockwork_wifi_setting 2>/dev/null)
echo "clockwork_wifi_setting was=$WSET"
settings put system clockwork_wifi_setting off 2>/dev/null
svc wifi disable 2>/dev/null
sleep 3

# 3. Дочекатися, поки модуль не використовується (3-й стовпець lsmod)
j=0
while [ $j -lt 20 ]; do
  used=$(lsmod | awk '/^qca_cld3_wlan/{print $3}')
  echo "try $j usedby=$used"
  { [ "$used" = "0" ] || [ -z "$used" ]; } && break
  sleep 1; j=$((j+1))
done

# 4. Підміна
if rmmod qca_cld3_wlan 2>/dev/null; then
  echo "rmmod OK"
else
  echo "rmmod не вдався (можливо вже вивантажено або зайнятий)"
fi
sleep 1
if insmod "$KO"; then
  echo "insmod OK coresize=$(cat /sys/module/qca_cld3_wlan/coresize 2>/dev/null)"
else
  echo "insmod ПОМИЛКА — повертаю стоковий"
  modprobe qca_cld3_wlan 2>/dev/null || insmod /vendor_dlkm/lib/modules/qca_cld3_wlan.ko 2>/dev/null
fi

# 5. Повернути Wi-Fi як було
if [ "$WSET" = "on" ]; then
  settings put system clockwork_wifi_setting on 2>/dev/null
  svc wifi enable 2>/dev/null
  echo "Wi-Fi повернуто (on)"
fi
echo "=== готово ==="
