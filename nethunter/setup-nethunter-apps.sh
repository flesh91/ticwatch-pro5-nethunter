#!/system/bin/sh
# Set up the NetHunter apps on the TicWatch Pro 5 AFTER:
#   - the APKs are installed: com.offsec.nethunter, com.offsec.nhterm, com.offsec.nethunter.store
#   - the chroot is deployed at /data/local/nhsystem/kali-arm64 (install-chroot.sh)
# Does: Magisk root policies for the apps, storage permissions, a Magisk module that puts
# busybox_nh in /system/bin (otherwise the app cannot find it), nh-wlan, monitor command patch,
# a narrow-screen target list for wifite, Bluetooth for the chroot (nh-bt + bluebinder).
# Run as root: /debug_ramdisk/su -c 'sh setup-nethunter-apps.sh'
# NOTE: the busybox_nh module only takes effect AFTER a reboot.
APP=com.offsec.nethunter
KALI=/data/local/nhsystem/kali-arm64
HERE=$(dirname "$(readlink -f "$0")")

log() { echo "[setup] $*"; }

# 1) Magisk root policies for the NetHunter apps (policy 2 = allow)
for pkg in com.offsec.nethunter com.offsec.nhterm com.offsec.nethunter.store; do
  uid=$(pm list packages -U | grep "$pkg" | sed -nE 's/.*uid:([0-9]+).*/\1/p')
  [ -n "$uid" ] && magisk --sqlite "REPLACE INTO policies (uid,policy,until,logging,notification) VALUES ($uid,2,0,1,1)" && log "root -> $pkg (uid $uid)"
done

# 2) storage permissions for the main app (scoped storage)
appops set $APP MANAGE_EXTERNAL_STORAGE allow 2>/dev/null
appops set $APP LEGACY_STORAGE allow 2>/dev/null
log "storage appops: $APP"

# 3) Magisk module: busybox_nh in /system/bin and /system/xbin (the app looks for it there).
#    busybox_nh is taken from the app's APK (armeabi for the 32-bit userland).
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
description=Puts busybox_nh in /system/bin so the NetHunter app can find it (without the NetHunter Magisk module).
P
  log "Magisk module nethunter_bbfix created (applies after reboot)"
else
  log "busybox_nh-armeabi not found in APK, module skipped"
fi
rm -rf /data/local/tmp/nhx

# 4) nh-wlan in /data/adb/nh-bin (monitor on/off via con_mode)
mkdir -p /data/adb/nh-bin
cp "$HERE/nh-wlan" /data/adb/nh-bin/nh-wlan
chmod 0755 /data/adb/nh-bin/nh-wlan
chcon u:object_r:system_file:s0 /data/adb/nh-bin/nh-wlan 2>/dev/null
log "nh-wlan -> /data/adb/nh-bin/nh-wlan"

# 5) patch the monitor commands in the Custom Commands DB (use nh-wlan instead of airmon-ng on our chip)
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
    mv -f "$TMP" "$DB" && log "monitor commands patched -> nh-wlan" || rm -f "$TMP"
  fi
  rm -rf "$WORK"
else
  log "command DB not patched (app not configured yet, or no python3 in the chroot)"
fi

# 6) wifite: two-line target list on the narrow watch terminal (package untouched;
#    /usr/local/sbin/wifite runs ahead of /usr/sbin/wifite in the chroot PATH)
if [ -d "$KALI/usr/lib/python3/dist-packages/wifite" ]; then
  mkdir -p "$KALI/usr/local/lib/nh-watch" "$KALI/usr/local/sbin"
  cp "$HERE/wifite-narrow/wifite_narrow.py" "$KALI/usr/local/lib/nh-watch/wifite_narrow.py"
  cp "$HERE/wifite-narrow/wifite" "$KALI/usr/local/sbin/wifite"
  chmod 0644 "$KALI/usr/local/lib/nh-watch/wifite_narrow.py"; chmod 0755 "$KALI/usr/local/sbin/wifite"
  log "wifite narrow-screen list -> $KALI/usr/local/sbin/wifite"
else
  log "wifite not installed in the chroot, narrow list skipped"
fi

# 7) Bluetooth for the chroot: nh-bt + bluebinder (armhf bundle shipped in the Magisk module).
#    bluebinder bridges the Android Bluetooth HAL into /dev/vhci (hci_vhci.ko, loaded on boot by the
#    module), so BlueZ and the NetHunter Bluetooth Arsenal see the watch's own controller as hci0.
#    The app's Arsenal looks for /usr/sbin/bluebinder; the link keeps the real file in /usr/local.
cp "$HERE/nh-bt" /data/adb/nh-bin/nh-bt
chmod 0755 /data/adb/nh-bin/nh-bt
chcon u:object_r:system_file:s0 /data/adb/nh-bin/nh-bt 2>/dev/null
log "nh-bt -> /data/adb/nh-bin/nh-bt"
BBSRC=/data/adb/modules/ticwatch_inject/bluebinder
if [ -x "$BBSRC/bluebinder" ] && [ -d "$KALI/usr" ]; then
  mkdir -p "$KALI/usr/local/lib/nh-watch" "$KALI/usr/local/sbin"
  cp "$BBSRC"/lib*.so.* "$KALI/usr/local/lib/nh-watch/"
  cp "$BBSRC/bluebinder" "$KALI/usr/local/sbin/bluebinder"
  chmod 0644 "$KALI"/usr/local/lib/nh-watch/lib*.so.*; chmod 0755 "$KALI/usr/local/sbin/bluebinder"
  [ -e "$KALI/usr/sbin/bluebinder" ] || ln -s ../local/sbin/bluebinder "$KALI/usr/sbin/bluebinder"
  # libgbinder: Android 13 binder protocols
  [ -f "$KALI/etc/gbinder.conf" ] || printf '[General]\nApiLevel = %s\n' "$(getprop ro.build.version.sdk)" > "$KALI/etc/gbinder.conf"
  log "bluebinder -> $KALI/usr/local/sbin/bluebinder (+ /usr/sbin link, libs in /usr/local/lib/nh-watch)"
else
  log "bluebinder not installed (module without bluebinder/, or no chroot yet)"
fi

log "DONE. Reboot the watch to enable the busybox_nh module."
