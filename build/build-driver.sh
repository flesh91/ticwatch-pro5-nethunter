#!/bin/bash
# Збирає qca_cld3_wlan.ko (qcacld-3.0 2.0.9.22D, Adrastea/monaco) як зовнішній модуль усередині
# контейнера збірки, проти виходу kernel-prep.sh.
#
#   docker run --rm -e TAG=<ім'я> [-e PROFILE=wear|default|monaco_gki_wlan] \
#     -v <csbuild>:/cs -v <цей каталог build>:/h nh-kbuild bash /h/build-driver.sh
#
# Дерево драйвера: /cs/wlan/qcacld-3.0, або /cs/wlan-$TAG/qcacld-3.0, якщо такий каталог є
# (окрема копія з патчами). Результат у /cs/ko: qca_cld3_wlan.$TAG.ko, $TAG-hdd_main.cmd
# (рядок компіляції для звірки макросів), qcacld-$TAG.log.
set -o pipefail
: "${TAG:?задайте TAG}"
PROFILE="${PROFILE:-wear}"
# Vermagic стокових модулів годинника (uname -r). З MODVERSIONS ядро порівнює лише хвіст рядка,
# але хай збігається повністю.
UTS="${UTS_RELEASE:-5.15.144-android13-8-gc8ae98590581-ab151}"
SRC=/cs/msm-kernel; OUT=/cs/out
WL=/cs/wlan; [ -d "/cs/wlan-$TAG/qcacld-3.0" ] && WL="/cs/wlan-$TAG"
Q="$WL/qcacld-3.0"; PLATSYM=/cs/wlan/platform/Module.symvers
# cfg80211 + платформні модулі: список пише kernel-prep.sh
EXTRASYM="$(cat /cs/extra-symvers.list 2>/dev/null || echo "$PLATSYM")"
LOG=/cs/qcacld-$TAG.log; mkdir -p /cs/ko
A=(ARCH=arm64 LLVM=1 LLVM_IAS=1); J="$(nproc)"
: > "$LOG"; cd "$SRC" || exit 2
[ -s "$OUT/Module.symvers" ] && [ -s "$PLATSYM" ] || { echo "!! спершу kernel-prep.sh"; exit 3; }
# Профілі:
#   wear             — configs/wear_defconfig. Ним зібрано стоковий модуль: виробник збирав через
#                      Makefile драйвера (Kbuild), не через Bazel. Ознаки у стоковому .ko: рядок версії
#                      з "cld:...; cmn:..." (його формує лише Kbuild), старий TWT, /dev/wlan,
#                      lock stats, MPC UT, PANIC_ON_BUG. Три останні профіль вмикає сам, бо в ядрі
#                      годинника CONFIG_SLUB_DEBUG=y. Див. docs/stage2-build.uk.md.
#   default          — configs/default_defconfig: близький, але з новим TWT, connectivity logging
#                      і без кількох опцій стокового.
#   monaco_gki_wlan  — defconfig для Bazel/DDK. Через Kbuild не лінкується: три опції Kbuild читає
#                      під іншими іменами (CONFIG_REMOVE_PKT_LOG, WLAN_OPEN_SOURCE,
#                      QCA_WIFI_FTM_NL80211), а cnss_utils вмикає сам defconfig.
# Опції платформи: стоковий модуль користується icnss2, cnss_nl, cnss_prealloc і НЕ користується
# cnss_utils, тому CONFIG_CNSS_UTILS не передаємо. Без цих опцій wear розв'язується в інший драйвер.
# WLAN_CTRL_NAME=wlan: керуючий пристрій /dev/wlan, через який Wi-Fi HAL вмикає драйвер
# (у стоковому він є; значення підтверджено за рядками модуля).
# TARGET_BUILD_VARIANT не задаємо: зі значенням user профіль wear прибирає pktlog і crash_inject,
# а в стоковому є обидва.
PLATOPTS=(CONFIG_CNSS_OUT_OF_TREE=y WLAN_CTRL_NAME=wlan)
[ "$PROFILE" != monaco_gki_wlan ] && PLATOPTS+=(CONFIG_ICNSS2=m CONFIG_CNSS_GENL=m CONFIG_WCNSS_MEM_PRE_ALLOC=m)
MK=(make -C "$SRC" O="$OUT" M="$Q" -j"$J" "${A[@]}"
  WLAN_ROOT="$Q" WLAN_PROFILE="$PROFILE" MODNAME=qca_cld3_wlan DEVNAME=wlan BOARD_PLATFORM=monaco
  CONFIG_QCA_CLD_WLAN=m CONFIG_QCA_WIFI_ISOC=0 CONFIG_QCA_WIFI_2_0=1 "${PLATOPTS[@]}")
# Об'єкти лежать у дереві джерел: після зміни профілю потрібна чиста збірка.
if [ "$(cat "$Q/.built-profile" 2>/dev/null)" != "$PROFILE" ]; then
  echo "== профіль змінився — make clean" | tee -a "$LOG"
  "${MK[@]}" clean >>"$LOG" 2>&1
  find "$WL/qcacld-3.0" "$WL/qca-wifi-host-cmn" \( -name '*.o' -o -name '.*.cmd' -o -name '*.symversions' -o -name '*.mod' -o -name '*.mod.c' \) -delete 2>/dev/null
fi
echo "$PROFILE" > "$Q/.built-profile"
echo "#define UTS_RELEASE \"$UTS\"" > "$OUT/include/generated/utsrelease.h"
# -D__ANDROID_COMMON_KERNEL__: штатна збірка Android додає його через build.config.common.
# Від нього залежить CFG80211_SINGLE_NETDEV_MULTI_LINK_SUPPORT (cmn/os_if/linux/wlan_osif_features.h),
# тобто чи драйвер використовує cfg80211-API з link_id, яке є в ядрі android13-5.15.
echo "== build $TAG, профіль $PROFILE, дерево $Q ($(date +%H:%M:%S)) ==" | tee -a "$LOG"
"${MK[@]}" modules \
  KBUILD_EXTRA_SYMBOLS="$EXTRASYM" KBUILD_MODPOST_WARN=1 \
  KCFLAGS="-D__ANDROID_COMMON_KERNEL__ -Wno-error -Wno-unknown-warning-option -Wno-error=implicit-int -Wno-error=implicit-function-declaration -Wno-error=int-conversion -Wno-error=incompatible-function-pointer-types" \
  >>"$LOG" 2>&1
RC=$?
echo "make rc=$RC ($(date +%H:%M:%S))" | tee -a "$LOG"
grep -E "undefined!|exported twice| error:|No rule to make" "$LOG" | sort -u | tail -30
if [ $RC -ne 0 ]; then echo "!! BUILD FAILED ($TAG)"; tail -25 "$LOG"; exit $RC; fi
K="$Q/qca_cld3_wlan.ko"
cp "$Q/core/hdd/src/.wlan_hdd_main.o.cmd" "/cs/ko/$TAG-hdd_main.cmd" 2>/dev/null
llvm-strip --strip-debug "$K"
echo "vermagic: $(modinfo -F vermagic "$K")  size=$(stat -c%s "$K")" | tee -a "$LOG"
echo "version:  $(strings "$K" | grep -m1 -E '^2\.0\.9\.[0-9]+[A-Z]?$')" | tee -a "$LOG"
cp "$K" "/cs/ko/qca_cld3_wlan.$TAG.ko" && echo "-> /cs/ko/qca_cld3_wlan.$TAG.ko" | tee -a "$LOG"
echo "DONE $TAG"
