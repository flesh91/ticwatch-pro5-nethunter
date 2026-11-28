#!/system/bin/sh
# injtest.sh - перевірка ІН'ЄКЦІЇ кадрів нашим драйвером qca_cld3_wlan.inject.ko (dace).
#
# Що робить `run`: вимикає Wi-Fi через фреймворк, перемикає драйвер у con_mode=4,
# піднімає wlan0, задає канал, N секунд рахує кадри утилітою nhmoncap (pcap),
# повертає con_mode=0 і вмикає Wi-Fi. Працює відв'язано від adb (зв'язок по Wi-Fi
# на час тесту зникає). Окремий процес-сторож після дедлайну (або якщо основний
# процес зник) сам повертає con_mode=0 і Wi-Fi, хай на якому кроці все зупинилось.
#
# Чого НЕ робить: не перезавантажує, не вантажить і не вивантажує модулі,
# не чіпає режим SELinux (лише читає його), нічого не передає в ефір.
#
# Що лишає на пристрої, крім теки $WORK: на час тесту одноразовий скрипт
# $GUARD_DIR/nh-montest-guard.sh (вмикає Wi-Fi після аварійного перезавантаження
# і сам себе видаляє). Вимикається через BOOT_GUARD=0.
#
# Запуск (root, контекст magisk; su лежить у /debug_ramdisk/su):
#   su -c "sh /data/local/tmp/nh-mon/montest.sh dry"        лише читання, без змін
#   su -c "sh /data/local/tmp/nh-mon/montest.sh probe"      один запис "0" у con_mode, коли там уже 0
#   su -c "sh /data/local/tmp/nh-mon/montest.sh run --yes"  повний тест
#   su -c "sh /data/local/tmp/nh-mon/montest.sh status"     стан і хвіст журналу
#   su -c "sh /data/local/tmp/nh-mon/montest.sh restore"    примусове відновлення
#
# Параметри (змінні оточення):
#   CH (9), BW (0 = 20 МГц), CH2 (порожньо), CAP_SECS (15), DEADLINE (360 с),
#   SETTLE (13 с), QUIESCE (cmd | manual), MANUAL_WAIT (120 с), BOOT_GUARD (1), MIN_BATT (30).
#   QUIESCE=manual: скрипт сам Wi-Fi не вимикає, а чекає, поки його вимкнуть на годиннику.
#
# Журнал: $WORK/montest.log. Захват: $WORK/cap-<id>-ch<N>.pcap.

: "${WORK:=/data/local/tmp/nh-mon}"
: "${IF:=wlan0}"
: "${CH:=9}"
: "${BW:=0}"
: "${CH2:=}"
: "${CAP_SECS:=15}"
: "${MAX_PCAP:=16777216}"
: "${SETTLE:=13}"
: "${DEADLINE:=360}"
: "${RESERVE:=125}"
: "${T_MODE:=60}"
: "${RESTORE_TRIES:=4}"
: "${QUIESCE:=cmd}"
: "${MANUAL_WAIT:=120}"
: "${MIN_BATT:=30}"
: "${BOOT_GUARD:=1}"
: "${PROBE_WRITE:=1}"
: "${BIN:=$WORK/nhmoncap}"
: "${INJ_BIN:=$WORK/nhinject}"
: "${INJ_MODE:=probe}"
: "${INJ_DST:=}"
: "${INJ_BSSID:=}"
: "${INJ_COUNT:=5}"
: "${PARAM:=/sys/module/qca_cld3_wlan/parameters/con_mode}"
: "${NET_SYS:=/sys/class/net}"
: "${KMSG:=/dev/kmsg}"
: "${WAKE_LOCK:=/sys/power/wake_lock}"
: "${WAKE_UNLOCK:=/sys/power/wake_unlock}"
: "${WAKEUP_SOURCES:=/sys/kernel/debug/wakeup_sources}"
: "${ICNSS_STATS:=/sys/kernel/debug/icnss/stats}"
: "${GUARD_DIR:=/data/adb/service.d}"
: "${BATT_CAP:=/sys/class/power_supply/battery/capacity}"

LOG="$WORK/montest.log"
GUARD="$GUARD_DIR/nh-montest-guard.sh"
MARK="$WORK/inprogress"
MONUP="$WORK/monup"
IFDIR="$NET_SYS/$IF"
CHNODE="$IFDIR/monitor_mode_channel"
ECHO_OUT=0

case "$0" in
/*) SELF="$0" ;;
*) SELF="$PWD/$0" ;;
esac

# ---------------------------------------------------------------- допоміжне

up() {
	read _up_v _up_r < /proc/uptime
	echo "${_up_v%%.*}"
}

log() {
	# printf, а не echo: у рядках із dmesg трапляються зворотні скісні риски
	_lg="$(date '+%m-%d %H:%M:%S') up=$(up) $*"
	printf '%s\n' "$_lg" >> "$LOG"
	[ "$ECHO_OUT" = 1 ] && printf '%s\n' "$_lg"
	return 0
}

rd() {
	cat "$1" 2>/dev/null
}

wr() {
	echo "$2" > "$1"
}

ksay() {
	echo "nh-montest: $*" > "$KMSG" 2>/dev/null
	return 0
}

# run_to <сек> <мітка> <команда...>
# Виконує команду у фоні й чекає не довше ніж <сек>. Після тайм-ауту повертає 124
# і НЕ чекає далі: запис у sysfs може висіти в ядрі без змоги його перервати.
run_to() {
	_rt_t=$1
	_rt_l=$2
	shift 2
	_rt_f="$WORK/.rc.$_rt_l.$$"
	rm -f "$_rt_f"
	( "$@"; echo $? > "$_rt_f" ) &
	_rt_n=0
	while [ ! -s "$_rt_f" ]; do
		if [ "$_rt_n" -ge "$_rt_t" ]; then
			log "TIMEOUT step=$_rt_l after ${_rt_t}s (left running in background)"
			return 124
		fi
		sleep 1
		_rt_n=$((_rt_n + 1))
	done
	read _rt_r < "$_rt_f"
	rm -f "$_rt_f"
	return "${_rt_r:-1}"
}

# Вивід `cmd` забирається через підстановку (це pipe), а не перенаправленням у файл:
# system_server пише у переданий дескриптор сам, і запис у файл на /data йому
# може бути заборонений SELinux, тоді виклик зривається цілком.
wifi_status_file() {
	_wf_o=$(cmd wifi status 2>&1)
	printf '%s\n' "$_wf_o" > "$WORK/.wifi.$$"
}

# Налаштування Wi-Fi у Wear. Поки воно "on", служба WearWifiMediator вмикає Wi-Fi назад за долі
# секунди після "cmd wifi set-wifi-enabled disabled" (перевірено 28.11: ON_NETWORK_REQUEST).
# На час тесту ставимо "off", потім повертаємо збережене значення (файл $WORK/cw_wifi.orig).
CW_KEY=clockwork_wifi_setting
cw_save() {
	[ -s "$WORK/cw_wifi.orig" ] && return 0
	_cw=$(settings get system "$CW_KEY" 2>/dev/null)
	[ -n "$_cw" ] && [ "$_cw" != null ] && echo "$_cw" > "$WORK/cw_wifi.orig"
	log "wear wifi setting saved: '$_cw'"
}
cw_set_off() {
	settings put system "$CW_KEY" off 2>/dev/null
	log "wear wifi setting -> off (rc=$?)"
}
cw_restore() {
	[ -s "$WORK/cw_wifi.orig" ] || return 0
	_cw=$(cat "$WORK/cw_wifi.orig")
	settings put system "$CW_KEY" "$_cw" 2>/dev/null
	log "wear wifi setting restored -> '$_cw' (rc=$?)"
	rm -f "$WORK/cw_wifi.orig"
}

wifi_set() {
	# wifi_set enabled|disabled
	if [ "$1" = disabled ]; then cw_save; cw_set_off; else cw_restore; fi
	_wt_o=$(cmd wifi set-wifi-enabled "$1" 2>&1)
	_wt_r=$?
	[ -n "$_wt_o" ] && log "cmd wifi set-wifi-enabled $1 said: $_wt_o"
	return "$_wt_r"
}

# друкує enabled | disabled | unknown
wifi_state() {
	_ws_e=$ECHO_OUT
	ECHO_OUT=0
	rm -f "$WORK/.wifi.$$"
	run_to 15 wifistatus wifi_status_file
	ECHO_OUT=$_ws_e
	if grep -q "^Wifi is enabled" "$WORK/.wifi.$$" 2>/dev/null; then
		echo enabled
	elif grep -q "^Wifi is disabled" "$WORK/.wifi.$$" 2>/dev/null; then
		echo disabled
	else
		echo unknown
	fi
}

wifi_connected() {
	grep -q "^Wifi is connected" "$WORK/.wifi.$$" 2>/dev/null
}

scan_always() {
	grep -q "scanning is always available" "$WORK/.wifi.$$" 2>/dev/null
}

if_up() {
	_fl=$(rd "$IFDIR/flags")
	[ -n "$_fl" ] || return 1
	[ $((_fl & 1)) -eq 1 ]
}

if_type() {
	rd "$IFDIR/type"
}

kill_ours() {
	# kill_ours <pid>: лише якщо це справді процес цього скрипта
	[ -n "$1" ] || return 0
	grep -qE "injtest|montest" "/proc/$1/cmdline" 2>/dev/null || return 0
	kill -9 "$1" 2>/dev/null
	return 0
}

alive_ours() {
	[ -n "$1" ] || return 1
	grep -qE "injtest|montest" "/proc/$1/cmdline" 2>/dev/null
}

set_link() {
	if command -v ifconfig >/dev/null 2>&1; then
		ifconfig "$IF" "$1"
	else
		ip link set dev "$IF" "$1"
	fi
}

dmesg_seg() {
	dmesg 2>/dev/null | sed -n "/nh-montest: BEGIN $RUNID/,\$p"
}

save_dmesg() {
	dmesg_seg > "$WORK/dmesg-$RUNID-$1.txt" 2>/dev/null
	[ -s "$WORK/dmesg-$RUNID-$1.txt" ] || dmesg 2>/dev/null | tail -n 3000 > "$WORK/dmesg-$RUNID-$1.txt"
}

icnss_snap() {
	[ -r "$ICNSS_STATS" ] || return 0
	grep -E "recovery|IDLE_|PD_SERVICE|FW_READY|FW_EARLY|mode_req|mode_resp" "$ICNSS_STATS" 2>/dev/null |
		tr -s ' ' | tr '\n' ';' > "$WORK/.icnss.$$"
	log "icnss[$1]: $(cat "$WORK/.icnss.$$" 2>/dev/null)"
	rm -f "$WORK/.icnss.$$"
}

wakelock_get() {
	[ -w "$WAKE_LOCK" ] || return 0
	# "<ім'я> <тайм-аут у нс>": блокування зніметься саме, навіть якщо скрипт загине
	echo "nh_montest $((DEADLINE + 600))000000000" > "$WAKE_LOCK" 2>/dev/null
	return 0
}

wakelock_put() {
	[ -w "$WAKE_UNLOCK" ] || return 0
	echo nh_montest > "$WAKE_UNLOCK" 2>/dev/null
	return 0
}

# Блокування драйвера "monitor_mode_wakelock" береться при переході в con_mode=4
# і знімається лише коли con_mode=0 записано при ввімкнених модулях драйвера
# (hdd_stop_present_mode). Якщо воно лишилось, годинник не засинатиме до перезавантаження.
mon_wakelock_check() {
	[ -r "$WAKEUP_SOURCES" ] || return 0
	_wl=$(grep "monitor_mode_wakelock" "$WAKEUP_SOURCES" 2>/dev/null | head -n 1)
	[ -n "$_wl" ] || return 0
	set -- $_wl
	log "wakeup_source: name=$1 active_count=$2 active_since=$6"
	if [ "${6:-0}" != 0 ]; then
		log "WARN monitor_mode_wakelock is still held: the watch will not suspend until it is rebooted"
	fi
	return 0
}

# ------------------------------------------------- страховка на перезавантаження
# Якщо під час тесту ядро впаде і годинник перезавантажиться, Wi-Fi лишиться
# вимкненим у налаштуваннях, а adb доступний лише по Wi-Fi. Одноразовий скрипт
# у service.d Magisk вмикає Wi-Fi після завантаження і сам себе видаляє.

guard_install() {
	[ "$BOOT_GUARD" = 1 ] || return 0
	[ -d "$GUARD_DIR" ] || mkdir -p "$GUARD_DIR" 2>/dev/null
	cat > "$GUARD" <<EOF
#!/system/bin/sh
# Створено montest.sh; видаляє себе після спрацювання.
M="$MARK"
L="$LOG"
W="$WORK"
[ -f "\$M" ] || { rm -f "\$0"; exit 0; }
i=0
while [ "\$(/system/bin/getprop sys.boot_completed)" != 1 ] && [ \$i -lt 120 ]; do
	sleep 2
	i=\$((i + 1))
done
sleep 15
D="\$W/pstore-\$(date +%Y%m%d-%H%M%S)"
if [ -n "\$(ls /sys/fs/pstore 2>/dev/null)" ]; then
	mkdir -p "\$D" && cp /sys/fs/pstore/* "\$D"/ 2>/dev/null
fi
[ -s "\$W/cw_wifi.orig" ] && /system/bin/settings put system clockwork_wifi_setting "\$(cat "\$W/cw_wifi.orig")" && rm -f "\$W/cw_wifi.orig"
O=\$(/system/bin/cmd wifi set-wifi-enabled enabled 2>&1)
R=\$?
echo "\$(date '+%m-%d %H:%M:%S') BOOT-GUARD: test \$(cat "\$M" 2>/dev/null) was interrupted by a reboot; set-wifi-enabled rc=\$R \$O; pstore copy: \$D" >> "\$L"
rm -f "\$M" "\$W/monup" "\$0"
EOF
	chmod 755 "$GUARD" 2>/dev/null
	[ -s "$GUARD" ]
}

guard_remove() {
	rm -f "$GUARD" 2>/dev/null
	return 0
}

# ------------------------------------------------------------------ перевірки

CHK_FAIL=0

chk() {
	# chk <назва> <ok|fail|warn> <деталі>
	log "CHECK $1: $2 ${3:-}"
	[ "$2" = fail ] && CHK_FAIL=1
	return 0
}

preflight() {
	CHK_FAIL=0

	if [ "$(id -u)" = 0 ]; then chk root ok; else chk root fail "need uid 0"; fi

	chk selinux ok "mode=$(getenforce 2>/dev/null) context=$(cat /proc/self/attr/current 2>/dev/null | tr -d '\000')"

	for _t in cmd dmesg nohup grep sed tail date sync; do
		command -v "$_t" >/dev/null 2>&1 || chk "tool-$_t" fail "not found"
	done
	command -v setsid >/dev/null 2>&1 || chk tool-setsid warn "not found, nohup only"
	command -v ifconfig >/dev/null 2>&1 || command -v ip >/dev/null 2>&1 ||
		chk tool-ifconfig fail "neither ifconfig nor ip"

	case "$QUIESCE" in
	cmd | manual) chk quiesce ok "$QUIESCE" ;;
	*) chk quiesce fail "QUIESCE='$QUIESCE' (cmd or manual)" ;;
	esac

	_v=$(rd "$PARAM")
	if [ "$_v" = 0 ]; then chk con_mode ok "value=0"; else chk con_mode fail "value='$_v' (expected 0)"; fi

	_ty=$(if_type)
	if [ "$_ty" = 1 ]; then chk iface ok "$IF type=1"; else chk iface fail "$IF type='$_ty' (expected 1)"; fi
	[ -d "$NET_SYS/p2p0" ] && chk p2p0 ok present || chk p2p0 warn absent

	if [ -x "$BIN" ]; then
		_st=$("$BIN" selftest 2>&1)
		case "$_st" in
		*"SELFTEST PASS"*) chk tool-selftest ok ;;
		*) chk tool-selftest fail "$_st" ;;
		esac
		_in=$("$BIN" info "$IF" 2>&1)
		case "$_in" in
		*"IFINFO"*) chk tool-socket ok "$_in" ;;
		*) chk tool-socket fail "$_in" ;;
		esac
	else
		chk tool fail "$BIN missing or not executable"
	fi

	_ws=$(wifi_state)
	if [ "$_ws" = enabled ]; then
		chk wifi ok "enabled connected=$(wifi_connected && echo 1 || echo 0)"
	else
		chk wifi fail "state=$_ws (the test restores Wi-Fi to enabled, so it must start enabled)"
	fi
	if scan_always; then
		chk scan-always fail "Wi-Fi scanning is always available: the framework would keep $IF up with Wi-Fi off"
	else
		chk scan-always ok
	fi

	if [ -e "$MARK" ]; then
		chk stale-marker fail "$MARK exists (run: restore)"
	else
		chk stale-marker ok
	fi
	if alive_ours "$(rd "$WORK/main.pid")" || alive_ours "$(rd "$WORK/wd.pid")"; then
		chk already-running fail "a previous run is still active"
	fi

	_b=$(rd "$BATT_CAP")
	if [ -z "$_b" ]; then
		chk battery warn "unreadable"
	elif [ "$_b" -ge "$MIN_BATT" ]; then
		chk battery ok "$_b%"
	else
		chk battery fail "$_b% < $MIN_BATT%"
	fi
	if dumpsys battery 2>/dev/null | grep -q "powered: true"; then
		chk charger ok "on power"
	else
		chk charger warn "not charging: Wear may keep Wi-Fi off while the phone is reachable over Bluetooth"
	fi

	if [ -w "$WAKE_LOCK" ]; then
		chk wakelock ok "$WAKE_LOCK writable"
	else
		chk wakelock warn "$WAKE_LOCK not writable: if the watch suspends before monitor mode is entered, the steps stall until it wakes"
	fi

	set -- $(df -k "$WORK" 2>/dev/null | tail -n 1)
	if [ "${4:-0}" -ge 32768 ] 2>/dev/null; then
		chk space ok "${4}K free"
	else
		chk space fail "free='${4:-?}'K (need 32768K)"
	fi

	if [ "$BOOT_GUARD" = 1 ]; then
		if [ -d "$GUARD_DIR" ] && [ -w "$GUARD_DIR" ]; then
			chk boot-guard ok "$GUARD_DIR writable"
		elif [ -w "${GUARD_DIR%/*}" ]; then
			chk boot-guard ok "$GUARD_DIR will be created"
		else
			chk boot-guard fail "$GUARD_DIR not writable (BOOT_GUARD=0 to skip)"
		fi
	else
		chk boot-guard warn "disabled: after a crash-reboot Wi-Fi stays off until enabled by hand"
	fi

	log "info: supplicant=$(getprop init.svc.wpa_supplicant) hal=$(getprop init.svc.vendor.wifi_hal_legacy) wificond=$(getprop init.svc.wificond) wifi_on=$(settings get global wifi_on 2>/dev/null) bt_on=$(settings get global bluetooth_on 2>/dev/null)"
	log "info: power: $(dumpsys battery 2>/dev/null | grep -E 'powered: true|level' | tr -s ' ' | tr '\n' ';')"
	icnss_snap pre

	[ "$CHK_FAIL" = 0 ]
}

dry_extra() {
	_o="$WORK/dry-$RUNID.txt"
	{
		echo "== labels"
		ls -lZ "$PARAM" /dev/wlan "$IFDIR/" 2>&1 | head -n 60
		echo "== cmd wifi status"
		_s=$(cmd wifi status 2>&1)
		echo "$_s" | head -n 6
		echo "== wifi-related settings"
		for _ns in global system secure; do
			settings list "$_ns" 2>/dev/null | grep -i -E 'wifi|clockwork|airplane|bluetooth_on' | sed "s/^/$_ns: /"
		done
		echo "== wifi-related properties"
		getprop 2>/dev/null | grep -i -E 'wifi|wlan|wpa'
		echo "== services"
		dumpsys -l 2>/dev/null | grep -i -E 'wifi|wear|connectiv|mediator'
		echo "== service.d"
		ls -l "$GUARD_DIR" 2>&1
		echo "== pstore"
		ls -l /sys/fs/pstore 2>&1
		echo "== what a kernel panic leads to"
		for _f in /proc/sys/kernel/panic /proc/sys/kernel/panic_on_oops \
			/sys/module/qcom_dload_mode/parameters/download_mode /sys/kernel/dload/dload_mode; do
			echo "$_f: $(cat "$_f" 2>&1)"
		done
		echo "== tools"
		for _t in setsid nohup timeout pkill ifconfig ip iw tcpdump; do
			echo "$_t: $(command -v "$_t" 2>/dev/null || echo absent)"
		done
		echo "== /proc/net/wireless"
		cat /proc/net/wireless 2>&1
		echo "== wakeup sources (wlan)"
		grep -i -E 'wlan|monitor|nh_montest' "$WAKEUP_SOURCES" 2>&1 | head -n 20
		echo "== icnss stats"
		cat "$ICNSS_STATS" 2>&1 | head -n 120
	} > "$_o" 2>&1
	log "dry: extra diagnostics in $_o"
}

# ------------------------------------------------------------- відновлення

# Повертає драйвер у con_mode=0 одним записом, без окремого ifdown: драйвер сам
# зупиняє адаптер монітора, і саме в цій гілці (модулі ввімкнені) він знімає
# monitor_mode_wakelock. Виняток: інтерфейс монітора вже піднімали, а зараз він
# опущений (його опустив хтось інший). Тоді через 10 с (gInterfaceChangeWait)
# драйвер закриває модулі, і запис 0 пропустив би зняття блокування, тому
# інтерфейс спершу піднімається знову.
restore_driver() {
	_rd_tag=$1
	_rd_i=0
	while [ "$_rd_i" -lt "$RESTORE_TRIES" ]; do
		_rd_pre=none
		if [ "$_rd_i" = 0 ] && [ "$(if_type)" = 803 ] && [ -e "$MONUP" ] && ! if_up; then
			log "$_rd_tag: monitor interface was up earlier and is down now: bringing it up before leaving monitor mode"
			run_to 25 "reup" set_link up
			_rd_pre="reup_rc=$?"
		fi
		log "$_rd_tag: try $_rd_i: echo 0 > con_mode (pre=$_rd_pre)"
		sync
		run_to "$T_MODE" "conmode0-$_rd_i" wr "$PARAM" 0
		_rd_rc=$?
		_rd_v=$(rd "$PARAM")
		_rd_ty=$(if_type)
		log "$_rd_tag: write_rc=$_rd_rc con_mode=$_rd_v $IF.type=$_rd_ty p2p0=$([ -d "$NET_SYS/p2p0" ] && echo yes || echo no)"
		if [ "$_rd_v" = 0 ] && [ "$_rd_ty" = 1 ]; then
			rm -f "$MONUP"
			return 0
		fi
		_rd_i=$((_rd_i + 1))
		sleep 8
	done
	log "$_rd_tag: DRIVER NOT RESTORED (con_mode=$_rd_v type=$_rd_ty). A reboot is required."
	return 1
}

restore_wifi() {
	_rw_tag=$1
	_rw_i=0
	while [ "$_rw_i" -lt 3 ]; do
		run_to 30 "wifion$_rw_i" wifi_set enabled
		log "$_rw_tag: set-wifi-enabled enabled rc=$?"
		_rw_n=0
		while [ "$_rw_n" -lt 10 ]; do
			sleep 2
			_rw_s=$(wifi_state)
			if [ "$_rw_s" = enabled ] && [ "$(if_type)" = 1 ] && if_up; then
				log "$_rw_tag: framework reports Wi-Fi enabled and $IF is up"
				return 0
			fi
			_rw_n=$((_rw_n + 1))
		done
		# Фреймворк міг спробувати ввімкнути Wi-Fi сам, поки драйвер був у режимі
		# монітора, і лишитися в проміжному стані: вимкнути й увімкнути ще раз.
		log "$_rw_tag: state=$_rw_s $IF.type=$(if_type) up=$(if_up && echo 1 || echo 0): toggling Wi-Fi off and on"
		run_to 30 "wifitoggle$_rw_i" wifi_set disabled
		sleep 5
		_rw_i=$((_rw_i + 1))
	done
	log "$_rw_tag: Wi-Fi is NOT enabled after 3 attempts"
	return 1
}

# Wi-Fi вмикається лише після того, як драйвер повернувся у звичайний режим:
# запуск HAL і wpa_supplicant поверх інтерфейсу монітора нічого не дасть і лише
# навантажить драйвер у нетиповому стані. Якщо драйвер не відновився, потрібне
# перезавантаження годинника; Wi-Fi після нього ввімкне скрипт у service.d.
restore_wifi_if() {
	# restore_wifi_if <мітка> <код restore_driver>
	if [ "$2" != 0 ]; then
		log "$1: driver is not back in mission mode, Wi-Fi is left disabled; reboot the watch (boot guard: $([ -e "$GUARD" ] && echo present || echo absent))"
		return 1
	fi
	restore_wifi "$1"
}

wait_connected() {
	_wc_n=0
	while [ "$_wc_n" -lt 45 ]; do
		wifi_state >/dev/null
		if wifi_connected; then
			log "restore: Wi-Fi connected after ~$((_wc_n * 2))s"
			return 0
		fi
		sleep 2
		_wc_n=$((_wc_n + 1))
	done
	log "restore: Wi-Fi enabled but not connected within 90s (Wear may keep it idle while Bluetooth is linked)"
	return 1
}

finish_ok() {
	: > "$WORK/done.$RUNID"
	rm -f "$MARK" "$MONUP"
	guard_remove
	# щоб журнал і pcap можна було забрати через adb pull від shell
	chmod -R a+rX "$WORK" 2>/dev/null
	sync
}

# ----------------------------------------------------------------- сторож

watchdog() {
	trap '' HUP PIPE INT QUIT TERM
	echo $$ > "$WORK/wd.pid"
	log "WD: armed, deadline_uptime=$DL (in $((DL - $(up)))s), main pid $MAINPID"
	_wd_why=deadline
	while :; do
		if [ -e "$WORK/done.$RUNID" ]; then
			log "WD: main finished cleanly, nothing to do"
			rm -f "$WORK/wd.pid"
			exit 0
		fi
		[ "$(up)" -ge "$DL" ] && break
		if ! alive_ours "$MAINPID"; then
			# основний процес зник; дати йому мить дописати мітку завершення
			sleep 2
			[ -e "$WORK/done.$RUNID" ] && continue
			_wd_why=main-gone
			break
		fi
		sleep 1
	done

	log "WD: forcing restore (reason=$_wd_why)"
	: > "$WORK/wd-fired.$RUNID"
	sync
	kill_ours "$MAINPID"
	pkill -9 -x nhmoncap 2>/dev/null
	ksay "WATCHDOG $RUNID forcing restore ($_wd_why)"

	restore_driver WD
	_wd_d=$?
	restore_wifi_if WD "$_wd_d"
	_wd_w=$?
	mon_wakelock_check
	save_dmesg wd
	icnss_snap wd
	if [ "$_wd_d" = 0 ] && [ "$_wd_w" = 0 ]; then
		finish_ok
		log "WD: END restore=OK"
	else
		log "WD: END restore=FAILED driver_rc=$_wd_d wifi_rc=$_wd_w (marker and boot guard left in place; reboot the watch)"
	fi
	wakelock_put
	rm -f "$WORK/wd.pid"
	sync
	exit 0
}

# ------------------------------------------------------------ основний тест

MON_ENTERED=0
FRAMES=-1
FAIL_STEP=""

late() {
	# 0 (істина), якщо до дедлайну лишилося менше за резерв на відновлення
	[ "$(up)" -ge $((DL - RESERVE)) ]
}

inject_one() {
	_i_ch=$1
	log "STEP E: set monitor channel $_i_ch bw=$BW"
	sync
	[ -e "$CHNODE" ] && run_to 25 "setchan$_i_ch" wr "$CHNODE" "$_i_ch $BW"
	sleep 1
	_i_mac=$(cat "$IFDIR/address" 2>/dev/null)
	log "STEP F: inject mode=$INJ_MODE via $IF mac=$_i_mac"
	if [ "$INJ_MODE" = deauth ]; then
		run_to 20 inj "$INJ_BIN" "$IF" deauth "$INJ_DST" "$INJ_BSSID" "$INJ_COUNT" > "$WORK/inj-$RUNID.txt" 2>&1
	else
		run_to 20 inj "$INJ_BIN" "$IF" probe "$_i_mac" "$INJ_COUNT" > "$WORK/inj-$RUNID.txt" 2>&1
	fi
	log "inject rc=$? : $(cat "$WORK/inj-$RUNID.txt" 2>/dev/null | tail -1)"
	sleep 2
	_i_helper=$(dmesg_seg | grep -c "inject: helper ready")
	_i_fail=$(dmesg_seg | grep -c "inject: helper setup failed")
	_i_tx=$(dmesg_seg | grep -c "inject:")
	dmesg_seg | grep -E "inject:|wma_mgmt|vdev_up|peer_create|Unable to|assert" | tail -n 20 | while read -r _l; do log "injdmesg: $_l"; done
	log "inject: helper_ready=$_i_helper setup_fail=$_i_fail inject_lines=$_i_tx"
	[ "$_i_helper" -ge 1 ] && [ "$_i_fail" = 0 ] && FRAMES=1 || FRAMES=0
	return 0
}

capture_one() {
	# capture_one <канал>
	_c_ch=$1
	_c_out="$WORK/cap-$RUNID-ch$_c_ch.txt"

	log "STEP E: set monitor channel $_c_ch bw=$BW"
	sync
	if [ -e "$CHNODE" ]; then
		run_to 25 "setchan$_c_ch" wr "$CHNODE" "$_c_ch $BW"
		log "channel via sysfs rc=$? (the node always reports success; errors are in dmesg)"
	else
		log "WARN $CHNODE is absent; falling back to the setMonChan ioctl"
		run_to 25 "setchan$_c_ch" "$BIN" chan "$IF" "$_c_ch" "$BW"
		log "channel via ioctl rc=$?"
	fi
	sleep 1
	_c_err=$(dmesg_seg | grep -c -E "is not in monitor mode|invalid BW|does not support this BW|Invalid CH and BW|Invalid capture channel|Failed to change hw mode|vdev up in progress|Failed to set sme_roam|vdev up timed out|vdev up event time out|Failed monitor mode vdev up")
	log "channel: driver error lines since start: $_c_err"

	if late; then
		FAIL_STEP="late-before-capture"
		return 1
	fi

	log "STEP F: capture ${CAP_SECS}s on channel $_c_ch"
	sync
	run_to $((CAP_SECS + 10)) "cap$_c_ch" "$BIN" cap "$IF" "$CAP_SECS" "$WORK/cap-$RUNID-ch$_c_ch.pcap" "$MAX_PCAP" > "$_c_out" 2>&1
	log "capture rc=$? rx_packets=$(rd "$IFDIR/statistics/rx_packets")"
	grep -E "^(IFINFO|WARN|RESULT)" "$_c_out" 2>/dev/null | while read -r _c_l; do
		log "cap: $_c_l"
	done
	_c_f=$(sed -n 's/^RESULT .* frames=\([0-9][0-9]*\) .*/\1/p' "$_c_out" 2>/dev/null | tail -n 1)
	[ -n "$_c_f" ] || _c_f=0
	[ "$FRAMES" -lt 0 ] && FRAMES=0
	FRAMES=$((FRAMES + _c_f))
	return 0
}

risky() {
	# --- A: Wi-Fi вимикається через фреймворк (тут зникає adb по Wi-Fi)
	if [ "$QUIESCE" = manual ]; then
		log "STEP A: waiting up to ${MANUAL_WAIT}s for Wi-Fi to be switched off on the watch itself"
		_lim=$((MANUAL_WAIT / 3))
	else
		log "STEP A: cmd wifi set-wifi-enabled disabled"
		sync
		run_to 30 wifioff wifi_set disabled
		_r=$?
		if [ "$_r" != 0 ]; then
			FAIL_STEP="wifi-off rc=$_r"
			return 1
		fi
		_lim=15
	fi
	_n=0
	while :; do
		_ws=$(wifi_state)
		if [ "$_ws" = disabled ] && ! if_up; then
			break
		fi
		if [ "$_n" -ge "$_lim" ]; then
			FAIL_STEP="wifi-off-wait state=$_ws up=$(if_up && echo 1 || echo 0)"
			return 1
		fi
		sleep 2
		_n=$((_n + 1))
	done
	log "Wi-Fi disabled, $IF is down"

	# --- B: дати драйверу самому закрити модулі (таймер 10 с) і переконатися,
	#        що фреймворк не вмикає Wi-Fi назад
	# Стійко до WearWifiMediator: якщо фреймворк вмикає Wi-Fi назад, не відмовляємось —
	# запис con_mode=4 і так примусово зупинить поточний режим і перемкне в монітор.
	log "STEP B: settle ${SETTLE}s (tolerant)"
	_n=0
	while [ "$_n" -lt "$SETTLE" ]; do
		sleep 2
		_n=$((_n + 3))
		_ws=$(wifi_state)
		if [ "$_ws" != disabled ] || if_up; then
			log "STEP B: framework re-enabled Wi-Fi (state=$_ws) — вимикаю ще раз і йду в монітор"
			run_to 20 wifioff2 wifi_set disabled
			sleep 2
			break
		fi
	done
	_sup=$(getprop init.svc.wpa_supplicant)
	log "after settle: supplicant=$_sup con_mode=$(rd "$PARAM") type=$(if_type) wifi=$(wifi_state)"
	icnss_snap settled
	if late; then
		FAIL_STEP="late-before-mode-switch"
		return 1
	fi

	# --- C: режим монітора
	log "STEP C: echo 4 > con_mode"
	ksay "STEP C $RUNID con_mode 4"
	sync
	run_to "$T_MODE" conmode4 wr "$PARAM" 4
	_r=$?
	_v=$(rd "$PARAM")
	_ty=$(if_type)
	log "con_mode write rc=$_r readback=$_v $IF.type=$_ty chan_node=$([ -e "$CHNODE" ] && echo yes || echo no)"
	sync
	if [ "$_v" != 4 ] || [ "$_ty" != 803 ]; then
		FAIL_STEP="mode-switch rc=$_r con_mode=$_v type=$_ty"
		return 1
	fi
	MON_ENTERED=1
	log "netdevs now: $(ls "$NET_SYS" 2>/dev/null | grep -E '^(wlan|p2p|wifi)' | tr '\n' ' ')"

	# --- D: підняти інтерфейс
	log "STEP D: $IF up"
	sync
	run_to 25 ifup set_link up
	_r=$?
	if [ "$_r" != 0 ] || ! if_up; then
		FAIL_STEP="ifup rc=$_r"
		return 1
	fi
	: > "$MONUP"
	log "$IF is up, flags=$(rd "$IFDIR/flags")"

	# --- E, F: канал і захват
	inject_one "$CH" || return 1
	if [ -n "$CH2" ] && ! late; then
		inject_one "$CH2" || return 1
	fi
	return 0
}

main() {
	trap '' HUP PIPE INT QUIT
	echo $$ > "$WORK/main.pid"
	log "=== RUN $RUNID begin: CH=$CH BW=$BW CAP_SECS=$CAP_SECS CH2=${CH2:-none} DEADLINE=$DEADLINE SETTLE=$SETTLE QUIESCE=$QUIESCE"
	sleep 3

	if [ "$PROBE_WRITE" = 1 ]; then
		# Запис "0" при con_mode=0 нічого не змінює (драйвер відповідає
		# "already in the requested mode"), але перевіряє сам шлях запису.
		run_to 20 probe0 wr "$PARAM" 0
		_r=$?
		if [ "$_r" != 0 ] || [ "$(rd "$PARAM")" != 0 ]; then
			log "ABORT: probe write to con_mode failed rc=$_r; nothing was changed"
			rm -f "$WORK/main.pid"
			exit 1
		fi
		log "probe write to con_mode: ok"
	fi

	echo "$RUNID" > "$MARK"
	rm -f "$MONUP"
	if ! guard_install; then
		log "ABORT: cannot install boot guard $GUARD; nothing was changed"
		rm -f "$MARK" "$WORK/main.pid"
		exit 1
	fi
	wakelock_get
	DL=$(($(up) + DEADLINE))
	export RUNID DL
	if command -v setsid >/dev/null 2>&1; then
		setsid nohup sh "$SELF" __watchdog "$RUNID" "$DL" $$ >/dev/null 2>&1 </dev/null &
	else
		nohup sh "$SELF" __watchdog "$RUNID" "$DL" $$ >/dev/null 2>&1 </dev/null &
	fi
	sleep 2
	_wp=$(rd "$WORK/wd.pid")
	if [ -z "$_wp" ] || ! kill -0 "$_wp" 2>/dev/null; then
		log "ABORT: watchdog did not start; nothing was changed"
		rm -f "$MARK" "$WORK/main.pid"
		guard_remove
		wakelock_put
		exit 1
	fi
	ksay "BEGIN $RUNID"
	sync

	risky
	_risky=$?
	[ "$_risky" = 0 ] || log "FAILED at: $FAIL_STEP"
	[ "$MON_ENTERED" = 1 ] && save_dmesg mon
	if dmesg_seg | grep -q "Wifi Turning On from UI"; then
		log "WARN the framework tried to start Wi-Fi during the test window"
	fi

	log "RESTORE: begin"
	restore_driver RESTORE
	_d=$?
	restore_wifi_if RESTORE "$_d"
	_w=$?
	if [ "$_d" = 0 ] && [ "$_w" = 0 ]; then
		finish_ok
	fi
	mon_wakelock_check
	icnss_snap post
	save_dmesg end
	[ "$_w" = 0 ] && wait_connected

	if [ "$MON_ENTERED" != 1 ]; then
		_rx=NOT_ENTERED
	elif [ "$FRAMES" -gt 0 ]; then
		_rx=INJECT_OK
	else
		_rx=INJECT_FAIL
	fi
	if [ "$_d" = 0 ] && [ "$_w" = 0 ]; then
		_rs=OK
	else
		_rs="FAILED(driver_rc=$_d wifi_rc=$_w)"
	fi
	log "VERDICT inject=$_rx helper=$FRAMES restore=$_rs fail_step='${FAIL_STEP}'"
	log "=== RUN $RUNID end"
	# якщо відновлення не вдалося, блокування сну лишається сторожу: він спробує ще раз
	[ "$_rs" = OK ] && wakelock_put
	rm -f "$WORK/main.pid"
	sync
	exit 0
}

# ------------------------------------------------------------------- входи

usage() {
	echo "usage: sh $0 dry | run --yes | status | restore  (INJ_MODE=probe|deauth INJ_DST=.. INJ_BSSID=..)"
}

mkdir -p "$WORK" 2>/dev/null

case "${1:-}" in
dry)
	RUNID=$(date +%Y%m%d-%H%M%S)
	ECHO_OUT=1
	log "=== DRY $RUNID (read-only)"
	if preflight; then
		log "DRY RESULT: preflight OK"
	else
		log "DRY RESULT: preflight FAILED"
	fi
	dry_extra
	;;
probe)
	# Єдина дія: запис "0" у con_mode, коли там уже 0. Драйвер у цьому разі
	# лише друкує "Driver is already in the requested mode" і нічого не перемикає.
	RUNID=$(date +%Y%m%d-%H%M%S)
	ECHO_OUT=1
	log "=== PROBE $RUNID"
	if [ "$(rd "$PARAM")" != 0 ]; then
		log "PROBE: con_mode is '$(rd "$PARAM")', not 0; refusing to write"
		exit 1
	fi
	ksay "BEGIN $RUNID"
	run_to 20 probe0 wr "$PARAM" 0
	_r=$?
	log "PROBE: write rc=$_r readback=$(rd "$PARAM") $IF.type=$(if_type) wifi=$(wifi_state)"
	dmesg_seg | grep -E "already in the requested mode|Driver mode changing|avc: " | tail -n 5 | while read -r _l; do
		log "PROBE dmesg: $_l"
	done
	;;
run)
	if [ "${2:-}" != "--yes" ]; then
		echo "refusing: 'run' cuts adb over Wi-Fi for about a minute; confirm with: run --yes"
		exit 2
	fi
	RUNID=$(date +%Y%m%d-%H%M%S)
	ECHO_OUT=1
	log "=== PREFLIGHT $RUNID"
	if ! preflight; then
		log "PREFLIGHT FAILED: nothing was changed"
		exit 1
	fi
	# ручне вимкнення Wi-Fi забирає час: дедлайн відсувається на час очікування
	[ "$QUIESCE" = manual ] && DEADLINE=$((DEADLINE + MANUAL_WAIT))
	export WORK IF CH BW CH2 CAP_SECS MAX_PCAP SETTLE DEADLINE RESERVE T_MODE RESTORE_TRIES QUIESCE MANUAL_WAIT MIN_BATT BOOT_GUARD PROBE_WRITE BIN PARAM NET_SYS KMSG WAKE_LOCK WAKE_UNLOCK WAKEUP_SOURCES ICNSS_STATS GUARD_DIR BATT_CAP
	if command -v setsid >/dev/null 2>&1; then
		setsid nohup sh "$SELF" __main "$RUNID" >/dev/null 2>&1 </dev/null &
	else
		nohup sh "$SELF" __main "$RUNID" >/dev/null 2>&1 </dev/null &
	fi
	echo "started run $RUNID in background; adb over Wi-Fi will drop in a few seconds."
	echo "hard deadline for automatic restore: ${DEADLINE}s. Log: $LOG"
	;;
__main)
	RUNID=$2
	main
	;;
__watchdog)
	RUNID=$2
	DL=$3
	MAINPID=$4
	watchdog
	;;
status)
	echo "con_mode=$(rd "$PARAM") $IF.type=$(if_type) $IF.flags=$(rd "$IFDIR/flags") p2p0=$([ -d "$NET_SYS/p2p0" ] && echo yes || echo no)"
	echo "wifi=$(wifi_state) marker=$([ -e "$MARK" ] && cat "$MARK" || echo none) guard=$([ -e "$GUARD" ] && echo present || echo none)"
	echo "main.pid=$(rd "$WORK/main.pid") wd.pid=$(rd "$WORK/wd.pid")"
	tail -n 40 "$LOG" 2>/dev/null
	;;
restore)
	RUNID=manual-$(date +%Y%m%d-%H%M%S)
	ECHO_OUT=1
	log "=== MANUAL RESTORE $RUNID"
	_wp=$(rd "$WORK/wd.pid")
	_mp=$(rd "$WORK/main.pid")
	kill_ours "$_mp"
	kill_ours "$_wp"
	pkill -9 -x nhmoncap 2>/dev/null
	restore_driver MANUAL
	_d=$?
	restore_wifi_if MANUAL "$_d"
	_w=$?
	mon_wakelock_check
	if [ "$_d" = 0 ] && [ "$_w" = 0 ]; then
		rm -f "$MARK" "$MONUP" "$WORK/main.pid" "$WORK/wd.pid"
		guard_remove
		log "MANUAL RESTORE: OK"
	else
		log "MANUAL RESTORE: FAILED driver_rc=$_d wifi_rc=$_w (reboot the watch)"
	fi
	wakelock_put
	;;
*)
	usage
	exit 2
	;;
esac
