#!/system/bin/sh
# Налаштування застосунків NetHunter на TicWatch Pro 5 ПІСЛЯ того, як:
#   - встановлено APK: com.offsec.nethunter, com.offsec.nhterm, com.offsec.nethunter.store
#   - розгорнуто chroot у /data/local/nhsystem/kali-arm64 (install-chroot.sh)
# Робить: root-політики Magisk для застосунків, дозволи сховища, Magisk-модуль із
# busybox_nh у /system/bin (інакше застосунок його не бачить), nh-wlan, патч команд монітора.
# Запускати від root: /debug_ramdisk/su -c 'sh setup-nethunter-apps.sh'
# УВАГА: модуль busybox_nh вмикається лише ПІСЛЯ перезавантаження.
APP=com.offsec.nethunter
KALI=/data/local/nhsystem/kali-arm64
HERE=$(dirname "$(readlink -f "$0")")

log() { echo "[setup] $*"; }

# 1) root-політики Magisk для застосунків NetHunter (policy 2 = allow)
for pkg in com.offsec.nethunter com.offsec.nhterm com.offsec.nethunter.store; do
  uid=$(pm list packages -U | grep "$pkg" | sed -nE 's/.*uid:([0-9]+).*/\1/p')
  [ -n "$uid" ] && magisk --sqlite "REPLACE INTO policies (uid,policy,until,logging,notification) VALUES ($uid,2,0,1,1)" && log "root -> $pkg (uid $uid)"
done

# 2) дозволи сховища головному застосунку (scoped storage)
appops set $APP MANAGE_EXTERNAL_STORAGE allow 2>/dev/null
appops set $APP LEGACY_STORAGE allow 2>/dev/null
log "storage appops: $APP"

# 3) Magisk-модуль: busybox_nh у /system/bin і /system/xbin (застосунок шукає його там).
#    busybox_nh беремо з APK застосунку (armeabi для 32-біт userland).
APK=$(pm path $APP | sed 's/package://' | head -1)
M=/data/adb/modules/nethunter_bbfix
rm -rf /data/local/tmp/nhx; mkdir -p /data/local/tmp/nhx
unzip -o -q "$APK" 'assets/scripts/bin/busybox_nh-armeabi' -d /data/local/tmp/nhx
BBSRC=/data/local/tmp/nhx/assets/scripts/bin/busybox_nh-armeabi
if [ -f "$BBSRC" ]; then
  mkdir -p "$M/system/bin" "$M/system/xbin"
  cp "$BBSRC" "$M/system/bin/busybox_nh"; cp "$BBSRC" "$M/system/xbin/busybox_nh"
  chmod 0755 "$M/system/bin/busybox_nh" "$M/system/xbin/busybox_nh"
  cat > "$M/module.prop" <<P
id=nethunter_bbfix
name=NetHunter busybox_nh in PATH
version=v1
versionCode=1
author=flesh91
description=Кладе busybox_nh у /system/bin, щоб застосунок NetHunter його знаходив (без Magisk-модуля NetHunter).
P
  log "Magisk-модуль nethunter_bbfix створено (діє після ребуту)"
else
  log "busybox_nh-armeabi не знайдено в APK, модуль пропущено"
fi
rm -rf /data/local/tmp/nhx

# 4) nh-wlan у /data/adb/nh-bin (монітор on/off через con_mode)
mkdir -p /data/adb/nh-bin
cp "$HERE/nh-wlan" /data/adb/nh-bin/nh-wlan
chmod 0755 /data/adb/nh-bin/nh-wlan
chcon u:object_r:system_file:s0 /data/adb/nh-bin/nh-wlan 2>/dev/null
log "nh-wlan -> /data/adb/nh-bin/nh-wlan"

# 5) патч команд монітора у базі Custom Commands (на нашому чипі замість airmon-ng)
DB=/data/data/$APP/databases/CustomCommandsFragment
BB=/system/bin/busybox_nh
[ -x "$BB" ] || BB=/data/adb/modules/nethunter_bbfix/system/bin/busybox_nh
if [ -f "$DB" ] && [ ! -L "$DB" ] && [ -x "$KALI/usr/bin/python3" ]; then
  am force-stop $APP; sleep 1
  mkdir -p "$KALI/tmp"; WORK=$("$BB" mktemp -d "$KALI/tmp/nhcc.XXXXXX"); BN=$("$BB" basename "$WORK")
  cp "$DB" "$WORK/db"
  "$BB" chroot "$KALI" /usr/bin/python3 - "/tmp/$BN/db" <<'PY'
import sqlite3, sys
START="""echo -ne "\\033]0;Wlan0 Monitor Mode\\007" && clear; : nethunter-ticwatch; su -c '/data/adb/nh-bin/nh-wlan monitor 6' && sleep 3 && exit"""
STOP ="""echo -ne "\\033]0;Stopping Wlan0 Mon Mode\\007" && clear; : nethunter-ticwatch; su -c '/data/adb/nh-bin/nh-wlan managed' && sleep 2 && exit"""
UPD={"Start wlan0 in monitor mode":START,"Stop wlan0 monitor mode":STOP}
c=sqlite3.connect(sys.argv[1])
for rid,label,cmd in c.execute("select id,CommandLabel,Command from CustomCommandsFragment").fetchall():
    if label in UPD and cmd!=UPD[label]:
        c.execute("update CustomCommandsFragment set Command=?,RuntimeEnv='android' where id=?",(UPD[label],rid)); print(f"patched: {label}")
c.commit()
PY
  if ! cmp -s "$WORK/db" "$DB"; then
    own=$(stat -c '%u:%g' "$DB"); ctx=$(ls -Zd "$DB" | awk '{print $1}')
    TMP=$("$BB" mktemp "$(dirname "$DB")/.nhcc.XXXXXX")
    cat "$WORK/db" > "$TMP"; chown "$own" "$TMP" 2>/dev/null; chcon "$ctx" "$TMP" 2>/dev/null; chmod 660 "$TMP"
    mv -f "$TMP" "$DB" && log "команди монітора пропатчено -> nh-wlan" || rm -f "$TMP"
  fi
  rm -rf "$WORK"
else
  log "базу команд не патчено (застосунок ще не налаштований, або нема python3 у chroot)"
fi

log "ГОТОВО. Перезавантаж годинник, щоб увімкнувся модуль busybox_nh."
