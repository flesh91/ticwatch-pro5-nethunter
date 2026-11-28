#!/bin/sh
# Перевірка логіки montest.sh у підробленому середовищі (без годинника).
# Запуск із кореня репозиторію (усередині контейнера Linux, від root):
#   docker run --rm --network none -v "$PWD/recon/monitor":/m:ro nh-kbuild sh /m/sim/sim-run.sh
# Нічого не чіпає поза тимчасовою текою: sysfs, cmd, ifconfig, dmesg, nhmoncap і
# сам "драйвер" тут підроблені. Час прискорено (sleep ділиться на SIM_SPEED).
#
# Сценарії:
#   happy      усе проходить, кадри є
#   ifup-hang  ifconfig up зависає -> тайм-аут кроку -> відновлення основним процесом
#   mode-fail  драйвер відхиляє con_mode=4 -> відновлення
#   reenable   фреймворк сам вмикає Wi-Fi під час паузи -> тест перервано до перемикання
#   reenable-late  те саме, але вже після перемикання в монітор -> попередження і відновлення
#   main-dies  основний процес убито під час захвату -> сторож відновлює одразу
#   deadline   основний процес завис (SIGSTOP) -> сторож відновлює після дедлайну
#   ext-down   хтось опустив інтерфейс монітора під час захвату -> re-up перед con_mode=0
#   stuck-monitor  драйвер не повертається в con_mode=0 -> Wi-Fi не чіпається, мітка і страховка лишаються
#   manual     QUIESCE=manual: Wi-Fi вимикає "користувач", скрипт чекає

M=${M:-/m}
SIM_SPEED=${SIM_SPEED:-10}
export SIM_SPEED
FAILS=0

setup() {
	S=$(mktemp -d /tmp/nhsim.XXXXXX)
	export S
	mkdir -p "$S/bin" "$S/work" "$S/net/wlan0/statistics" "$S/net/p2p0" "$S/service.d"
	echo 0 > "$S/con_mode"; echo 0 > "$S/drv.mode"
	echo 1 > "$S/net/wlan0/type"; echo 0x1003 > "$S/net/wlan0/flags"
	echo 0 > "$S/net/wlan0/statistics/rx_packets"
	echo enabled > "$S/wifi.state"
	: > "$S/kmsg.log"; : > "$S/wake_lock"; : > "$S/wake_unlock"
	echo 80 > "$S/batt"
	echo "monitor_mode_wakelock 1 1 0 0 0 100 100 12345 0" > "$S/wakeup_sources"
	echo "recovery.pdr_fw_crash: 0" > "$S/icnss_stats"
	mkfifo "$S/kmsg"
	( while [ -d "$S" ]; do /bin/cat "$S/kmsg" >> "$S/kmsg.log" 2>/dev/null || exit 0; done ) &
	echo $! > "$S/kmsg.pid"
	cp "$M/montest.sh" "$S/work/montest.sh"

	# "драйвер": реагує на зміну вмісту con_mode
	cat > "$S/bin/drv_tick" <<'T'
#!/bin/sh
want=$(/bin/cat "$S/con_mode" 2>/dev/null); have=$(/bin/cat "$S/drv.mode")
[ "$want" = "$have" ] && { [ "$want" = 0 ] && [ -e "$S/said0" ] || true; exit 0; }
if [ "$want" = 4 ]; then
	if [ -e "$S/fault.mode-fail" ]; then echo 0 > "$S/con_mode"; exit 0; fi
	echo 803 > "$S/net/wlan0/type"; echo 0x1002 > "$S/net/wlan0/flags"
	rm -rf "$S/net/p2p0"; : > "$S/net/wlan0/monitor_mode_channel"
	echo "sim-drv: Driver mode successfully changed to 4" >> "$S/kmsg.log"
elif [ "$want" = 0 ]; then
	if [ -e "$S/fault.stuck-monitor" ]; then echo 4 > "$S/con_mode"; exit 0; fi
	up=$(( $(/bin/cat "$S/net/wlan0/flags") & 1 ))
	echo "sim-drv: leaving monitor, iface_up=$up" >> "$S/kmsg.log"
	[ "$up" = 1 ] && echo "sim-drv: Release wakelock for monitor mode!" >> "$S/kmsg.log"
	echo 1 > "$S/net/wlan0/type"; echo 0x1002 > "$S/net/wlan0/flags"
	mkdir -p "$S/net/p2p0"; rm -f "$S/net/wlan0/monitor_mode_channel"
fi
echo "$want" > "$S/drv.mode"
T
	cat > "$S/bin/cat" <<'T'
#!/bin/sh
"$S/bin/drv_tick"
exec /bin/cat "$@"
T
	cat > "$S/bin/sleep" <<'T'
#!/bin/sh
"$S/bin/drv_tick"
exec /bin/sleep "$(awk "BEGIN{print $1/$SIM_SPEED}")"
T
	cat > "$S/bin/sync" <<'T'
#!/bin/sh
exit 0
T
	cat > "$S/bin/cmd" <<'T'
#!/bin/sh
[ "$1" = wifi ] || exit 1
case "$2" in
status)
	st=$(/bin/cat "$S/wifi.state")
	if [ "$st" = disabled ] && [ -e "$S/fault.reenable" ]; then
		n=$(( $(/bin/cat "$S/reen.n" 2>/dev/null || echo 0) + 1 )); echo $n > "$S/reen.n"
		if [ "$n" -ge 2 ]; then
			st=enabled; echo enabled > "$S/wifi.state"
			echo "sim-hal: wlan_hdd_state_ctrl_param_write: Wifi Turning On from UI" >> "$S/kmsg.log"
			[ "$(/bin/cat "$S/net/wlan0/type")" = 1 ] && echo 0x1003 > "$S/net/wlan0/flags"
		fi
	fi
	echo "Wifi is $st"
	echo "Wifi scanning is only available when wifi is enabled"
	[ "$st" = enabled ] && echo "==== Primary ClientModeManager instance ====" && echo 'Wifi is connected to "sim"'
	;;
set-wifi-enabled)
	echo "$3" > "$S/wifi.state"
	if [ "$3" = disabled ]; then echo 0x1002 > "$S/net/wlan0/flags"
	elif [ "$(/bin/cat "$S/net/wlan0/type")" = 1 ]; then echo 0x1003 > "$S/net/wlan0/flags"; fi
	;;
esac
exit 0
T
	cat > "$S/bin/ifconfig" <<'T'
#!/bin/sh
if [ "$2" = up ]; then
	[ -e "$S/fault.ifup-hang" ] && exec /bin/sleep 100000
	echo 0x1003 > "$S/net/wlan0/flags"
else
	echo 0x1002 > "$S/net/wlan0/flags"
fi
exit 0
T
	cat > "$S/bin/dmesg" <<'T'
#!/bin/sh
exec /bin/cat "$S/kmsg.log"
T
	cat > "$S/bin/getprop" <<'T'
#!/bin/sh
case "$1" in
init.svc.wpa_supplicant) [ "$(/bin/cat "$S/wifi.state")" = enabled ] && echo running || echo stopped ;;
*) echo running ;;
esac
T
	printf '#!/bin/sh\necho 1\n' > "$S/bin/settings"
	printf '#!/bin/sh\n[ "$1" = battery ] && { echo "  AC powered: true"; echo "  level: 80"; }\nexit 0\n' > "$S/bin/dumpsys"
	printf '#!/bin/sh\necho Enforcing\n' > "$S/bin/getenforce"
	cat > "$S/work/nhmoncap" <<'T'
#!/bin/sh
case "$1" in
selftest) echo "SELFTEST PASS (sim)" ;;
info) echo "IFINFO if=$2 ifindex=9 arphrd=$(/bin/cat "$S/net/wlan0/type") flags=0x1003 (sim)" ;;
chan) echo "CHAN (sim)" ;;
cap)
	echo "IFINFO if=$2 ifindex=9 arphrd=803 (sim)"
	[ -e "$S/fault.ext-down" ] && echo 0x1002 > "$S/net/wlan0/flags"
	if [ -e "$S/fault.reenable-late" ]; then
		echo enabled > "$S/wifi.state"
		echo "sim-hal: wlan_hdd_state_ctrl_param_write: Wifi Turning On from UI" >> "$S/kmsg.log"
	fi
	if [ -e "$S/fault.cap-long" ]; then /bin/sleep 100000; fi
	"$S/bin/sleep" "$3"
	: > "$4"; echo 321 > "$S/net/wlan0/statistics/rx_packets"
	echo "RESULT if=$2 arphrd=803 radiotap=1 secs=$3 frames=321 bytes=45678 rt_ok=321 rt_bad=0 mgmt=300 freqs=2452:321 stop=time"
	;;
esac
exit 0
T
	chmod 755 "$S"/bin/* "$S/work/nhmoncap"
}

run_script() {
	# run_script <args...> : запускає montest.sh у підробленому середовищі
	env PATH="$S/bin:$PATH" WORK="$S/work" PARAM="$S/con_mode" NET_SYS="$S/net" KMSG="$S/kmsg" \
		WAKE_LOCK="$S/wake_lock" WAKE_UNLOCK="$S/wake_unlock" WAKEUP_SOURCES="$S/wakeup_sources" \
		ICNSS_STATS="$S/icnss_stats" GUARD_DIR="$S/service.d" BATT_CAP="$S/batt" \
		DEADLINE="${DEADLINE:-150}" RESERVE="${RESERVE:-20}" CAP_SECS=5 SETTLE=6 T_MODE=20 \
		sh "$S/work/montest.sh" "$@"
}

wait_end() {
	# чекає на завершення сторожа (він виходить останнім) не довше ніж $1 с;
	# завислі фонові кроки (підроблений "запис, що висить у ядрі") лишаються навмисно
	i=0
	while [ "$i" -lt "$1" ]; do
		if grep -q -E "=== RUN .* end|ABORT|PREFLIGHT FAILED" "$S/work/montest.log" 2>/dev/null ||
			grep -q "WD: END" "$S/work/montest.log" 2>/dev/null; then
			if ! pgrep -f "$S/work/montest.sh __watchdog" >/dev/null 2>&1; then return 0; fi
		fi
		/bin/sleep 1; i=$((i + 1))
	done
	return 1
}

expect() {
	# expect <назва> <шаблон grep для журналу>
	if grep -q -E "$2" "$S/work/montest.log"; then
		echo "    ok   $1"
	else
		echo "    FAIL $1 (no match: $2)"; FAILS=$((FAILS + 1))
	fi
}

expect_state() {
	m=$(/bin/cat "$S/con_mode"); t=$(/bin/cat "$S/net/wlan0/type"); w=$(/bin/cat "$S/wifi.state")
	if [ "$m" = 0 ] && [ "$t" = 1 ] && [ "$w" = enabled ] && [ -d "$S/net/p2p0" ]; then
		echo "    ok   final state: con_mode=0 type=1 wifi=enabled p2p0 present"
	else
		echo "    FAIL final state: con_mode=$m type=$t wifi=$w"; FAILS=$((FAILS + 1))
	fi
	if [ "$3" = keep-guard ]; then return 0; fi
	if [ -e "$S/work/inprogress" ] || [ -e "$S/service.d/nh-montest-guard.sh" ]; then
		echo "    FAIL marker or boot guard left behind"; FAILS=$((FAILS + 1))
	else
		echo "    ok   marker and boot guard removed"
	fi
}

teardown() {
	pkill -9 -f "$S/work/montest.sh" >/dev/null 2>&1
	kill "$(/bin/cat "$S/kmsg.pid")" >/dev/null 2>&1
	if [ -n "${KEEP:-}" ]; then echo "    (kept $S)"; else rm -rf "$S"; fi
}

scenario() {
	name=$1
	echo "== $name"
	setup
	case "$name" in
	happy) ;;
	ifup-hang) : > "$S/fault.ifup-hang" ;;
	mode-fail) : > "$S/fault.mode-fail" ;;
	reenable) : > "$S/fault.reenable" ;;
	reenable-late) : > "$S/fault.reenable-late" ;;
	main-dies | deadline) : > "$S/fault.cap-long" ;;
	ext-down) : > "$S/fault.ext-down" ;;
	stuck-monitor) : > "$S/fault.stuck-monitor" ;;
	manual) QUIESCE=manual; MANUAL_WAIT=30; export QUIESCE MANUAL_WAIT ;;
	esac
	[ "$name" = deadline ] && { DEADLINE=30; RESERVE=5; export DEADLINE RESERVE; }
	run_script run --yes > "$S/run.out" 2>&1
	grep -q "started run" "$S/run.out" || { echo "    FAIL did not start:"; /bin/cat "$S/run.out"; FAILS=$((FAILS + 1)); }
	case "$name" in
	manual)
		# "користувач" вимикає Wi-Fi на годиннику через кілька секунд
		/bin/sleep 2; env PATH="$S/bin:$PATH" cmd wifi set-wifi-enabled disabled
		;;
	main-dies)
		i=0; while [ $i -lt 60 ] && ! grep -q "STEP F" "$S/work/montest.log" 2>/dev/null; do /bin/sleep 1; i=$((i + 1)); done
		kill -9 "$(/bin/cat "$S/work/main.pid")"
		;;
	deadline)
		i=0; while [ $i -lt 60 ] && ! grep -q "STEP F" "$S/work/montest.log" 2>/dev/null; do /bin/sleep 1; i=$((i + 1)); done
		kill -STOP "$(/bin/cat "$S/work/main.pid")"
		;;
	esac
	wait_end 120 || { echo "    FAIL processes still running"; FAILS=$((FAILS + 1)); }
	unset DEADLINE RESERVE QUIESCE MANUAL_WAIT
	case "$name" in
	happy)
		expect "verdict PASS" "VERDICT monitor_rx=PASS frames=321 restore=OK"
		expect "watchdog stood down" "WD: main finished cleanly"
		expect "direct write 0 while iface up" "RESTORE: try 0: echo 0 > con_mode \(pre=none\)"
		grep -q "Release wakelock for monitor mode" "$S/kmsg.log" && echo "    ok   driver released its wakelock path" || { echo "    FAIL wakelock path"; FAILS=$((FAILS + 1)); }
		;;
	ifup-hang)
		expect "step timeout" "TIMEOUT step=ifup"
		expect "failed at ifup" "FAILED at: ifup"
		expect "verdict" "VERDICT monitor_rx=ZERO_FRAMES frames=-1 restore=OK"
		;;
	mode-fail)
		expect "failed at mode switch" "FAILED at: mode-switch"
		expect "verdict" "VERDICT monitor_rx=NOT_ENTERED .* restore=OK"
		;;
	reenable)
		expect "aborted before switch" "FAILED at: framework re-enabled Wi-Fi by itself"
		grep -q "STEP C" "$S/work/montest.log" && { echo "    FAIL reached STEP C"; FAILS=$((FAILS + 1)); } || echo "    ok   never reached STEP C"
		;;
	reenable-late)
		expect "warned about framework" "WARN the framework tried to start Wi-Fi during the test window"
		expect "restored" "restore=OK"
		;;
	main-dies)
		expect "watchdog noticed" "WD: forcing restore \(reason=main-gone\)"
		expect "watchdog restored" "WD: END restore=OK"
		;;
	deadline)
		expect "watchdog deadline" "WD: forcing restore \(reason=deadline\)"
		expect "watchdog restored" "WD: END restore=OK"
		;;
	stuck-monitor)
		expect "driver not restored" "RESTORE: DRIVER NOT RESTORED"
		expect "Wi-Fi left alone" "RESTORE: driver is not back in mission mode, Wi-Fi is left disabled"
		expect "watchdog retried" "WD: forcing restore \(reason=main-gone\)"
		expect "watchdog reported failure" "WD: END restore=FAILED"
		if [ -e "$S/work/inprogress" ] && [ -e "$S/service.d/nh-montest-guard.sh" ] && [ "$(/bin/cat "$S/wifi.state")" = disabled ]; then
			echo "    ok   marker and boot guard kept, Wi-Fi not touched"
		else
			echo "    FAIL marker/guard/Wi-Fi state after a failed restore"; FAILS=$((FAILS + 1))
		fi
		sh -n "$S/service.d/nh-montest-guard.sh" && echo "    ok   boot guard script parses" || { echo "    FAIL boot guard syntax"; FAILS=$((FAILS + 1)); }
		[ -n "${VERBOSE:-}" ] && sed 's/^/      | /' "$S/work/montest.log"
		teardown
		return 0
		;;
	manual)
		expect "waited for manual switch-off" "STEP A: waiting up to 30s for Wi-Fi to be switched off on the watch itself"
		expect "verdict" "VERDICT monitor_rx=PASS frames=321 restore=OK"
		;;
	ext-down)
		expect "re-up before leaving" "monitor interface was up earlier and is down now"
		expect "verdict" "VERDICT monitor_rx=PASS frames=321 restore=OK"
		;;
	esac
	expect_state
	[ -n "${VERBOSE:-}" ] && sed 's/^/      | /' "$S/work/montest.log"
	teardown
}

for sc in ${SCENARIOS:-happy manual ifup-hang mode-fail reenable reenable-late main-dies deadline ext-down stuck-monitor}; do
	scenario "$sc"
done

# окремо: dry і probe нічого не перемикають
echo "== dry/probe"
setup
run_script dry > "$S/dry.out" 2>&1
grep -q "DRY RESULT: preflight OK" "$S/dry.out" && echo "    ok   dry preflight OK" || { echo "    FAIL dry"; /bin/cat "$S/dry.out"; FAILS=$((FAILS + 1)); }
run_script probe > "$S/probe.out" 2>&1
grep -q "PROBE: write rc=0 readback=0" "$S/probe.out" && echo "    ok   probe" || { echo "    FAIL probe"; /bin/cat "$S/probe.out"; FAILS=$((FAILS + 1)); }
[ "$(/bin/cat "$S/drv.mode")" = 0 ] && [ "$(/bin/cat "$S/wifi.state")" = enabled ] && echo "    ok   nothing changed" || { echo "    FAIL state changed"; FAILS=$((FAILS + 1)); }
run_script run > "$S/noyes.out" 2>&1
grep -q "refusing" "$S/noyes.out" && echo "    ok   run without --yes refused" || { echo "    FAIL run without --yes"; FAILS=$((FAILS + 1)); }
teardown

echo
if [ "$FAILS" = 0 ]; then echo "SIM RESULT: all scenarios passed"; else echo "SIM RESULT: $FAILS check(s) failed"; fi
exit "$FAILS"
