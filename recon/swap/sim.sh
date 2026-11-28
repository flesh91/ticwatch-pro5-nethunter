#!/bin/bash
# Імітація годинника для swaptest.sh: підробні cmd/insmod/rmmod/modinfo/dmesg/reboot і /sys у тимчасовому каталозі.
# Сценарії: ok (наш драйвер підключився), noconnect, insmodfail, rmmodbusy.
set -u
SC=$1; T=$(mktemp -d); B=$T/bin; mkdir -p $B $T/sys/module $T/w
export SIMROOT=$T
cat > $B/cmd <<'X'
#!/bin/bash
S=$SIMROOT
case "$2 $3" in
  "set-wifi-enabled disabled") echo off > $S/wifi ;;
  "set-wifi-enabled enabled") echo on > $S/wifi ;;
  "status "*|"status") w=$(cat $S/wifi); m=$(cat $S/mod 2>/dev/null)
     if [ "$w" = off ]; then echo "Wifi is disabled"
     elif [ "$m" = stock ] || { [ "$m" = ours ] && [ "$(cat $S/scenario)" != noconnect ]; }; then echo "Wifi is enabled"; echo "Wifi is connected to x"
     else echo "Wifi is enabled"; fi ;;
esac
X
cat > $B/insmod <<'X'
#!/bin/bash
S=$SIMROOT; case "$1" in *vendor*) echo stock > $S/mod; echo 13578240 > $S/cs ;; *) [ "$(cat $S/scenario)" = insmodfail ] && { echo "insmod: Exec format error" >&2; exit 1; }; echo ours > $S/mod; echo 8141696 > $S/cs ;; esac
mkdir -p $S/sys/module/qca_cld3_wlan; cp $S/cs $S/sys/module/qca_cld3_wlan/coresize; echo 0 > $S/sys/module/qca_cld3_wlan/refcnt
X
cat > $B/rmmod <<'X'
#!/bin/bash
S=$SIMROOT; [ "$(cat $S/scenario)" = rmmodbusy ] && { echo "rmmod: busy" >&2; exit 1; }; rm -rf $S/sys/module/qca_cld3_wlan; rm -f $S/mod
X
printf '#!/bin/bash\necho "5.15.144-sim SMP preempt"\n' > $B/modinfo
printf '#!/bin/bash\necho dmesg\n' > $B/dmesg
printf '#!/bin/bash\necho REBOOT >> $SIMROOT/rebooted\n' > $B/reboot
printf '#!/bin/bash\necho 5.15.144-sim\n' > $B/uname
printf '#!/bin/bash\nexit 0\n' > $B/sleep
chmod +x $B/*
echo $SC > $T/scenario; echo on > $T/wifi
# стан: стоковий завантажено
mkdir -p $T/sys/module/qca_cld3_wlan; echo 13578240 > $T/sys/module/qca_cld3_wlan/coresize; echo 0 > $T/sys/module/qca_cld3_wlan/refcnt; echo stock > $T/mod
mkdir -p $T/vendor; echo x > $T/vendor/qca_cld3_wlan.ko; echo y > $T/w/qca_cld3_wlan.ko
mkdir -p $T/batt; echo 80 > $T/batt/capacity
# скрипт із підміненими абсолютними шляхами
sed -e "s#/sys/module#$T/sys/module#g" -e "s#/sys/class/power_supply/battery/capacity#$T/batt/capacity#" \
    -e "s#/dev/kmsg#/dev/null#" -e 's#\[ "\$(id -u)" = 0 \]#true#' swaptest.sh > $T/swap.sh
PATH=$B:$PATH WORK=$T/w STOCK=$T/vendor/qca_cld3_wlan.ko DEADLINE=1000 dash $T/swap.sh _run
echo "== $SC: стан=$(cat $T/w/state) драйвер=$(cat $T/mod 2>/dev/null || echo none) wifi=$(cat $T/wifi) reboot=$(cat $T/rebooted 2>/dev/null || echo ні)"
rm -rf $T
