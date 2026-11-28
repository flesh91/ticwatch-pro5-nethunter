#!/system/bin/sh
# swaptest.sh — тимчасова підміна стокового qca_cld3_wlan.ko нашою збіркою на годиннику (dace).
#
# Нічого не прошиває і не змінює на розділах: модуль вантажиться з /data/local/tmp. Після будь-якого
# перезавантаження годинник знову бере стоковий драйвер з /vendor_dlkm (modules.load).
# Режим SELinux не чіпає.
#
# Працює відв'язано від adb: зв'язок по Wi-Fi на час підміни зникає. Окремий сторож після дедлайну
# повертає стоковий драйвер і вмикає Wi-Fi, якщо наш модуль за цей час не підключився до мережі.
#
# Запуск (root; su лежить у /debug_ramdisk/su):
#   su -c "sh /data/local/tmp/nh-swap/swaptest.sh check"       лише перевірки, нічого не змінює
#   su -c "sh /data/local/tmp/nh-swap/swaptest.sh run --yes"    підміна (відв'язано)
#   su -c "sh /data/local/tmp/nh-swap/swaptest.sh status"       стан і хвіст журналу
#   su -c "sh /data/local/tmp/nh-swap/swaptest.sh restore"      повернути стоковий драйвер
#
# Змінні: OURS (шлях до нашого .ko), DEADLINE (с, 420), CONNECT_WAIT (с, 90), LAST_RESORT_REBOOT (1).
# LAST_RESORT_REBOOT=1: якщо й стоковий драйвер повернути не вдалося, годинник перезавантажується,
# бо перезавантаження і так повертає стоковий драйвер, а без Wi-Fi до нього не дістатися.

WORK=${WORK:-/data/local/tmp/nh-swap}
OURS=${OURS:-$WORK/qca_cld3_wlan.ko}
STOCK=${STOCK:-/vendor_dlkm/lib/modules/qca_cld3_wlan.ko}
MOD=qca_cld3_wlan
# Дедлайн з запасом: вимкнення Wi-Fi ~45 с + заміна ~10 с + підключення до 90 с + власне відновлення
# скрипта ще ~150 с. Сторож не має почати відновлення, поки скрипт робить це сам.
DEADLINE=${DEADLINE:-420}
CONNECT_WAIT=${CONNECT_WAIT:-90}
LAST_RESORT_REBOOT=${LAST_RESORT_REBOOT:-1}
MIN_BATT=${MIN_BATT:-30}
LOG=$WORK/swap.log
STATE=$WORK/state
LOCK=$WORK/running

now() { cut -d' ' -f1 /proc/uptime | cut -d. -f1; }   # монотонний час, секунди від старту
log() { echo "$(date +%H:%M:%S) [$(now)] $*" >> "$LOG"; sync; }
kmsg() { echo "nh-swap: $*" > /dev/kmsg 2>/dev/null; }
setstate() { echo "$1" > "$STATE"; sync; log "STATE $1"; kmsg "state $1"; }

loaded() { [ -d /sys/module/$MOD ]; }
which_loaded() {   # stock | ours | none — за srcversion не вийде (порожній), беремо coresize
  loaded || { echo none; return; }
  cs=$(cat /sys/module/$MOD/coresize 2>/dev/null)
  [ "$cs" = "$STOCK_CORESIZE" ] && echo stock || echo "ours($cs)"
}
STOCK_CORESIZE=13578240

wifi_set() { cmd wifi set-wifi-enabled "$1" > /dev/null 2>&1; }
wifi_status() { cmd wifi status 2>/dev/null | head -3 | tr '\n' ' '; }
connected() { cmd wifi status 2>/dev/null | grep -q 'Wifi is connected'; }

wait_wifi_off() {   # до 30 с, потім ще 12 с: драйвер закриває модулі через 10 с після останнього ifdown
  t=0
  while [ $t -lt 30 ]; do
    cmd wifi status 2>/dev/null | grep -q 'Wifi is disabled' && break
    sleep 1; t=$((t + 1))
  done
  sleep 12
}

do_rmmod() {
  loaded || return 0
  rmmod $MOD >> "$LOG" 2>&1; rc=$?
  sleep 2
  if loaded; then log "rmmod rc=$rc, модуль лишився: refcnt=$(cat /sys/module/$MOD/refcnt 2>/dev/null)"; return 1; fi
  log "rmmod ok"; return 0
}

do_insmod() {   # $1 = шлях
  insmod "$1" >> "$LOG" 2>&1; rc=$?
  sleep 2
  log "insmod $1 rc=$rc, тепер: $(which_loaded)"
  loaded
}

dmesg_mark() { dmesg 2>/dev/null | tail -${2:-60} > "$WORK/dmesg-$1.txt"; }

restore_stock() {   # повернути стоковий драйвер і Wi-Fi; 0 — вдалося
  log "RESTORE: починаю (зараз: $(which_loaded))"
  wifi_set disabled; wait_wifi_off
  case "$(which_loaded)" in
    stock) ;;
    none) do_insmod "$STOCK" ;;
    *) do_rmmod && do_insmod "$STOCK" ;;
  esac
  dmesg_mark restore 120
  if [ "$(which_loaded)" != stock ]; then
    log "RESTORE: стоковий драйвер повернути не вдалося ($(which_loaded))"; return 1
  fi
  wifi_set enabled
  t=0; while [ $t -lt $CONNECT_WAIT ] && ! connected; do sleep 2; t=$((t + 2)); done
  log "RESTORE: стоковий драйвер, Wi-Fi: $(wifi_status)"
  return 0
}

watchdog() {   # $1 = дедлайн (монотонний)
  while [ "$(now)" -lt "$1" ]; do
    [ -f "$LOCK" ] || exit 0
    sleep 5
  done
  [ -f "$LOCK" ] || exit 0
  st=$(cat "$STATE" 2>/dev/null)
  case "$st" in DONE-*) rm -f "$LOCK"; exit 0 ;; esac
  log "WD: дедлайн, стан '$st' — повертаю стоковий драйвер"
  kmsg "watchdog restore"
  if restore_stock; then setstate DONE-restored-by-watchdog
  else
    setstate FAILED-restore
    if [ "$LAST_RESORT_REBOOT" = 1 ]; then log "WD: перезавантаження як останній засіб"; sync; reboot; fi
  fi
  rm -f "$LOCK"
}

preflight() {   # 0 — можна
  ok=0
  chk() { if eval "$2"; then log "CHECK ok   $1"; else log "CHECK FAIL $1"; ok=1; fi; }
  chk "root" '[ "$(id -u)" = 0 ]'
  chk "наш модуль є: $OURS" '[ -s "$OURS" ]'
  chk "стоковий модуль є: $STOCK" '[ -s "$STOCK" ]'
  chk "драйвер завантажено (стоковий або наш)" '[ "$(which_loaded)" != none ]'
  chk "стоковим ніхто не користується (refcnt=0)" '[ "$(cat /sys/module/$MOD/refcnt 2>/dev/null)" = 0 ]'
  chk "vermagic нашого збігається з ядром" 'modinfo -F vermagic "$OURS" 2>/dev/null | grep -q "^$(uname -r) "'
  chk "батарея >= $MIN_BATT%" '[ "$(cat /sys/class/power_supply/battery/capacity 2>/dev/null || echo 0)" -ge "$MIN_BATT" ]'
  chk "не запущено інший тест" '[ ! -f "$LOCK" ]'
  chk "Wi-Fi підключено" 'connected'
  return $ok
}

run() {
  : > "$LOG"; log "=== run, наш модуль $OURS ($(wc -c < "$OURS") байт), ядро $(uname -r)"
  preflight || { log "preflight не пройдено — нічого не змінено"; return 1; }
  touch "$LOCK"; setstate START
  dl=$(( $(now) + DEADLINE ))
  ( watchdog $dl ) < /dev/null > /dev/null 2>&1 &
  log "сторож запущено, дедлайн через $DEADLINE с"
  dmesg_mark before 200

  setstate WIFI-OFF; wifi_set disabled; wait_wifi_off
  setstate RMMOD-STOCK
  if ! do_rmmod; then
    log "стоковий не вивантажився — повертаю Wi-Fi, нічого не змінено"
    wifi_set enabled; setstate DONE-aborted-rmmod; rm -f "$LOCK"; return 1
  fi
  setstate INSMOD-OURS
  if ! do_insmod "$OURS"; then
    dmesg_mark insmod-fail 120
    log "наш модуль не завантажився — повертаю стоковий"
    if restore_stock; then setstate DONE-restored-insmod-failed; else setstate FAILED-restore; fi
    rm -f "$LOCK"; return 1
  fi
  dmesg_mark insmod-ok 200
  setstate WIFI-ON-OURS; wifi_set enabled
  t=0; while [ $t -lt $CONNECT_WAIT ] && ! connected; do sleep 2; t=$((t + 2)); done
  dmesg_mark ours-wifi 300
  if connected; then
    log "НАШ ДРАЙВЕР ПРАЦЮЄ: $(wifi_status); /dev/wlan: $(ls -l /dev/wlan 2>&1)"
    setstate DONE-ours-running
  else
    log "наш драйвер завантажився, але Wi-Fi не підключився за $CONNECT_WAIT с: $(wifi_status)"
    if restore_stock; then setstate DONE-restored-no-connect; else setstate FAILED-restore; fi
  fi
  rm -f "$LOCK"
  if [ "$(cat "$STATE")" = FAILED-restore ] && [ "$LAST_RESORT_REBOOT" = 1 ]; then
    log "перезавантаження як останній засіб"; sync; reboot
  fi
}

mkdir -p "$WORK"
case "$1" in
  check) : > "$LOG.check"; LOG=$LOG.check; preflight; rc=$?; cat "$LOG"; echo "зараз: $(which_loaded); Wi-Fi: $(wifi_status)"; exit $rc ;;
  run)
    [ "$2" = --yes ] || { echo "потрібно: run --yes"; exit 2; }
    # окрема сесія (setsid) + ігнор SIGHUP: процес не має загинути разом із сесією adb
    if command -v setsid > /dev/null 2>&1; then setsid nohup sh "$0" _run < /dev/null > /dev/null 2>&1 &
    else nohup sh "$0" _run < /dev/null > /dev/null 2>&1 & fi
    echo "запущено відв'язано; журнал $LOG. Зв'язок по Wi-Fi зникне на 1-4 хв." ;;
  _run) trap '' HUP; run ;;
  status) echo "стан: $(cat "$STATE" 2>/dev/null); драйвер: $(which_loaded); Wi-Fi: $(wifi_status)"; tail -40 "$LOG" 2>/dev/null ;;
  restore) : >> "$LOG"; restore_stock; echo "драйвер: $(which_loaded)"; tail -10 "$LOG" ;;
  *) sed -n '2,20p' "$0"; exit 2 ;;
esac
