#!/bin/bash
# Одноразова підготовка (усередині контейнера збірки): збірка ядра Pixel Watch (той самий SoC,
# 5.15.144, KMI android13-8) з GKI-конфігом самого годинника і збірка платформних WLAN-модулів
# (icnss2, cnss_*).
# На годинник це ядро НЕ ставиться: потрібні заголовки, конфіг і Module.symvers (CRC символів).
#
#   docker run --rm -v <csbuild>:/cs -v <цей каталог build>:/h nh-kbuild bash /h/kernel-prep.sh
#
# Відмінності від конфігу виробника — лише ті, що не змінюють CRC символів:
#   - ThinLTO замість Full LTO (Full LTO не влазить у пам'ять Docker; CFI лишається ввімкненим,
#     бо від нього залежить розкладка struct module, а отже й CRC);
#   - без WERROR (компілятор новіший за clang 14 виробника);
#   - без TRIM_UNUSED_KSYMS (експортуємо все, CRC від цього не залежать).
# Результат: /cs/out (O= каталог ядра), /cs/wlan/platform/Module.symvers.
set -o pipefail
SRC=/cs/msm-kernel
OUT=/cs/out
LOG=/cs/kernel-prep.log
PLAT=/cs/wlan/platform
A=(ARCH=arm64 LLVM=1 LLVM_IAS=1)
J="$(nproc)"
: >> "$LOG"; mkdir -p "$OUT"; cd "$SRC" || exit 2
say() { echo "$*" | tee -a "$LOG"; }

say "== [0] регістрозалежна ФС? ($(date +%H:%M:%S))"
[ -f net/netfilter/xt_DSCP.c ] && [ -f net/netfilter/xt_dscp.c ] || { say "!! ні"; exit 9; }

if [ -s "$OUT/vmlinux.symvers" ] && [ -z "$FORCE" ]; then
  say "== [1] ядро вже зібране (є vmlinux.symvers) — конфіг і збірку пропускаю; FORCE=1, щоб перезібрати"
  SKIP_KERNEL=1
else
  say "== [1] конфіг: GKI-конфіг годинника (/proc/config.gz) + вендорські опції monaco"
  # Основа — конфіг, з яким зібране ядро на годиннику (build/dace-gki.config). Поверх — лише ті
  # опції з vendor/monaco_GKI.config, яких у ньому немає (build/monaco-vendor.fragment): вендорські
  # модулі на кшталт CFG80211=m. Опції GKI фрагмент не чіпає, бо від них залежать CRC символів.
  cp /h/dace-gki.config "$OUT/.config"
  ./scripts/kconfig/merge_config.sh -m -O "$OUT" "$OUT/.config" /h/monaco-vendor.fragment >>"$LOG" 2>&1 || { say "merge FAILED"; exit 3; }
  ./scripts/config --file "$OUT/.config" \
     -d LTO_CLANG_FULL -e LTO_CLANG_THIN -d WERROR -d TRIM_UNUSED_KSYMS -d MODULE_SIG_ALL \
     --set-str UNUSED_KSYMS_WHITELIST "" >>"$LOG" 2>&1
  make O="$OUT" "${A[@]}" olddefconfig >>"$LOG" 2>&1 || { say "olddefconfig FAILED"; exit 3; }
  grep -E '^CONFIG_(LTO_CLANG_THIN|CFI_CLANG|MODVERSIONS|CFG80211|DEBUG_INFO_BTF_MODULES|MODULE_SIG|KASAN_HW_TAGS)=' "$OUT/.config" | tee -a "$LOG"
  cp "$OUT/.config" /cs/kernel.config

fi

# clang 16+ вважає помилками те, що clang 14 виробника лише позначав попередженням
# (напр. "static md_align_offset;" без типу у drivers/soc/qcom/minidump_log.c).
RELAX="-Wno-error -Wno-unknown-warning-option -Wno-error=implicit-int -Wno-error=implicit-function-declaration -Wno-error=int-conversion -Wno-error=incompatible-function-pointer-types"

say "== [2] ядро: Image + modules ($(date +%H:%M:%S))"
if [ -z "$SKIP_KERNEL" ]; then
  make -k O="$OUT" "${A[@]}" -j"$J" KCFLAGS="$RELAX" Image modules >>"$LOG" 2>&1
  say "  make rc=$? ($(date +%H:%M:%S))"
fi
if [ -s "$OUT/Module.symvers" ] && [ -f "$OUT/vmlinux" ]; then
  say "  повна збірка пройшла, рядків у Module.symvers: $(wc -l < "$OUT/Module.symvers")"
  CFGSYM=""
elif [ -s "$OUT/vmlinux.symvers" ]; then
  # Типовий випадок у Docker на ноутбуці: компонування vmlinux.o і modpost пройшли, а крок BTF
  # (pahole над ~1,5 ГБ DWARF) вбито через брак пам'яті. CRC усіх експортів ядра вже лежать у
  # vmlinux.symvers, цього досить. З модулів дерева драйверу потрібен лише cfg80211 — збираємо
  # його окремо, як зовнішній модуль.
  say "  vmlinux не скомпоновано (BTF), але vmlinux.symvers є: $(wc -l < "$OUT/vmlinux.symvers") рядків"
  cp "$OUT/vmlinux.symvers" "$OUT/Module.symvers"
  say "== [2b] cfg80211 окремо -> $OUT/net/wireless/Module.symvers"
  # -I: у режимі зовнішнього модуля trace.c не знаходить свій ./trace.h
  make -C "$SRC" O="$OUT" M=net/wireless "${A[@]}" modules -j"$J" KBUILD_MODPOST_WARN=1 KCFLAGS="$RELAX -I$SRC/net/wireless" >>"$LOG" 2>&1
  say "  make rc=$?  рядків: $(wc -l < "$OUT/net/wireless/Module.symvers" 2>/dev/null)"
  [ -s "$OUT/net/wireless/Module.symvers" ] || { say "!! cfg80211 не дав Module.symvers"; tail -20 "$LOG"; exit 5; }
  CFGSYM="$OUT/net/wireless/Module.symvers"
else
  say "!! немає ні Module.symvers, ні vmlinux.symvers"; grep -E " error:|Error |No rule|Killed" "$LOG" | tail -25; exit 5
fi

say "== [3] платформні WLAN-модулі (icnss2, cnss_utils, cnss_nl, cnss_prealloc) -> $PLAT/Module.symvers"
# qcacld імпортує icnss_*, cnss_utils_*, cld80211_*, wcnss_prealloc_* із сусідніх модулів.
# Набір опцій — icnss2/monaco_gki_defconfig і cnss_utils/monaco_gki_defconfig.
make -C "$SRC" O="$OUT" M="$PLAT" "${A[@]}" modules -j"$J" \
  WLAN_PLATFORM_ROOT="$PLAT" KBUILD_MODPOST_WARN=1 KBUILD_EXTRA_SYMBOLS="$CFGSYM" \
  CONFIG_CNSS_OUT_OF_TREE=y CONFIG_ICNSS2=m CONFIG_ICNSS2_QMI=y CONFIG_ICNSS2_DEBUG=y \
  CONFIG_CNSS_QMI_SVC=m CONFIG_CNSS_PLAT_IPC_QMI_SVC=m CONFIG_CNSS_GENL=m \
  CONFIG_WCNSS_MEM_PRE_ALLOC=m CONFIG_CNSS_UTILS=m \
  KCFLAGS="$RELAX -Wno-missing-prototypes" >>"$LOG" 2>&1
say "  make rc=$?  рядків у symvers: $(wc -l < "$PLAT/Module.symvers" 2>/dev/null)"
[ -s "$PLAT/Module.symvers" ] || { say "!! платформні модулі не дали Module.symvers"; grep -E ' error:' "$LOG" | tail -15; exit 6; }
echo "$CFGSYM $PLAT/Module.symvers" > /cs/extra-symvers.list
say "DONE ($(date +%H:%M:%S)): $OUT і $PLAT/Module.symvers"
