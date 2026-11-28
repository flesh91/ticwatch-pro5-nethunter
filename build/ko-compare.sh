#!/bin/bash
# Статично порівнює зібраний qca_cld3_wlan.ko зі стоковим: версія, vermagic, залежності, розміри
# секцій, набори функцій та імпортів і CRC modversions.
#
#   ko-compare.sh <stock.ko> <ours.ko>
#
# stock.ko: adb pull /vendor_dlkm/lib/modules/qca_cld3_wlan.ko (потрібен root).
# Потрібні llvm-nm, llvm-objcopy, llvm-readelf, modinfo та llvm-strings або strings — усе є в образі
# nh-kbuild (llvm-strings там немає, береться strings):
#   docker run --rm -v <каталог зі stock.ko>:/s:ro -v <каталог з ours.ko>:/o:ro -v "$PWD/build":/h:ro \
#     nh-kbuild bash /h/ko-compare.sh /s/qca_cld3_wlan.ko /o/qca_cld3_wlan.default.ko
# DUMP=<каталог> — додатково зберегти списки відмінностей (f.* функції, i.* імпорти).
STOCK="${1:?usage: ko-compare.sh <stock.ko> <ours.ko>}"
OURS="${2:?usage: ko-compare.sh <stock.ko> <ours.ko>}"
T="${LLVM_BIN:+$LLVM_BIN/}"
command -v "${T}llvm-nm" >/dev/null 2>&1 || { echo "llvm-nm not found (set LLVM_BIN)" >&2; exit 1; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
strs()  { if command -v "${T}llvm-strings" >/dev/null 2>&1; then "${T}llvm-strings" "$1"; else strings "$1"; fi; }
# Символи коду (t/T) як є. Ядро 5.15 = старий clang CFI (не kCFI) + LTO, тож ім'я символу — це не
# завжди ім'я функції з вихідного коду:
#   name.cfi_jt                  запис таблиці переходів CFI (-fno-sanitize-cfi-canonical-jump-tables),
#                                не тіло функції; LOCAL за повного LTO, GLOBAL HIDDEN за ThinLTO
#   __typeid__<тип>_global_addr  якір типу CFI всередині таблиці переходів (1 байт)
#   __cfi_check[_fail]           згенеровані компілятором (kernel/module.c: cfi_init)
#   name.<32 hex>                ThinLTO+CFI (-fsplit-lto-unit): static-функцію піднято в global,
#                                суфікс = id модуля; поруч лишається псевдонім name за тією ж адресою
#   name.llvm.<число>            ThinLTO: static-функцію піднято, бо її імпортує інший модуль
#   name.<число>                 повний LTO: static-функцію перейменовано через колізію імен
rawf()  { "${T}llvm-nm" --defined-only "$1" 2>/dev/null | awk '$2 ~ /^[tT]$/ {print $3}'; }
# Імена рівня вихідного коду: службові символи CFI відкидаємо, суфікси LTO зрізаємо (у циклі — їх
# може бути кілька). __kcfi_typeid_/__cfi_<name>/name.cfi лишено для ядер з kCFI чи канонічними таблицями.
funcs() { grep -vE '\.cfi_jt$|\.cfi$|^__typeid_|^__kcfi_typeid_|^__cfi_|^\$' \
  | sed -E -e ':a' -e 's/(\.llvm\.[0-9]+|\.[0-9a-f]{32}|\.[0-9]+)$//' -e 'ta' | sort -u; }
cnt()   { grep -cE "$1" "$2"; }
imps()  { "${T}llvm-nm" -u "$1" 2>/dev/null | awk '{print $2}' | sort -u; }
secs()  { "${T}llvm-readelf" -S -W "$1" 2>/dev/null | awk '/^ *\[ *[0-9]+\]/ { l=$0; sub(/^ *\[ *[0-9]+\] */,"",l); n=split(l,f," ");
  fl=""; for(i=6;i<=n;i++) if (f[i] ~ /^[WAXMSILOGTCxoEpR]+$/ && f[i] !~ /^[0-9a-f]+$/) { fl=f[i]; break }
  if (fl ~ /A/) print f[1], f[5] }'; }

for n in stock ours; do f=$STOCK; [ $n = ours ] && f=$OURS
  rawf "$f" > "$W/$n.raw"; funcs < "$W/$n.raw" > "$W/$n.f"; imps "$f" > "$W/$n.i"; secs "$f" > "$W/$n.s"
  "${T}llvm-objcopy" --dump-section __versions="$W/$n.ver" "$f" /dev/null 2>/dev/null
  echo "== $n: $(wc -c < "$f" | tr -d ' ') байт"
  echo "   версія:   $(strs "$f" | grep -m1 -E '^2\.0\.[0-9]+\.[0-9]+[A-Z]*( .*)?$')"
  echo "   vermagic: $(modinfo -F vermagic "$f")"
  echo "   depends:  $(modinfo -F depends "$f")"
  echo "   функцій: $(wc -l < "$W/$n.f" | tr -d ' ')  імпортів: $(wc -l < "$W/$n.i" | tr -d ' ')"
  echo "   символів коду: $(wc -l < "$W/$n.raw" | tr -d ' ') (.cfi_jt: $(cnt '\.cfi_jt$' "$W/$n.raw"), __typeid_: $(cnt '^__typeid_' "$W/$n.raw"), .<md5>: $(cnt '\.[0-9a-f]{32}$' "$W/$n.raw"), .llvm.<n>: $(cnt '\.llvm\.[0-9]+$' "$W/$n.raw"), .<n>: $(grep -vE '\.llvm\.[0-9]+$|\.[0-9a-f]{32}$' "$W/$n.raw" | grep -cE '\.[0-9]+$'))"
  odd=$(grep -cvE '^[A-Za-z_][A-Za-z0-9_]*$' "$W/$n.f")
  [ "$odd" = 0 ] || echo "   УВАГА: $odd імен функцій не є ідентифікаторами C після нормалізації (невідомий суфікс?): $(grep -vE '^[A-Za-z_][A-Za-z0-9_]*$' "$W/$n.f" | head -3 | tr '\n' ' ')"
  echo "   .BTF: $("${T}llvm-readelf" -S -W "$f" | grep -c ' \.BTF ')  параметри: $("${T}llvm-nm" "$f" | grep -c ' __param_')"
done

echo "== секції, що вантажаться в пам'ять (байт): стоковий / наш"
python3 -I - "$W/stock.s" "$W/ours.s" <<'PY'
import sys
def load(p):
    d = {}
    for l in open(p):
        n, s = l.split(); d[n] = int(s, 16)
    return d
s, o = load(sys.argv[1]), load(sys.argv[2])
for n in sorted(set(s) | set(o), key=lambda n: -max(s.get(n, 0), o.get(n, 0))):
    a, b = s.get(n, 0), o.get(n, 0)
    if max(a, b) < 4096 and a == b:
        continue
    print("   %-26s %10d %10d  %+d" % (n, a, b, b - a))
print("   %-26s %10d %10d  %+d" % ("разом", sum(s.values()), sum(o.values()), sum(o.values()) - sum(s.values())))
PY

for k in f i; do comm -23 "$W/stock.$k" "$W/ours.$k" > "$W/$k.stock_only"; comm -13 "$W/stock.$k" "$W/ours.$k" > "$W/$k.ours_only"; done
echo "== функції лише у стоковому: $(wc -l < "$W/f.stock_only" | tr -d ' ')   лише в нашому: $(wc -l < "$W/f.ours_only" | tr -d ' ')"
echo "== імпорти лише у стоковому: $(wc -l < "$W/i.stock_only" | tr -d ' ')   лише в нашому: $(wc -l < "$W/i.ours_only" | tr -d ' ')"
echo "   стоковий: $(tr '\n' ' ' < "$W/i.stock_only")"
echo "   наш:      $(tr '\n' ' ' < "$W/i.ours_only")"

python3 -I - "$W/stock.ver" "$W/ours.ver" <<'PY'
import sys
def load(p):
    b = open(p, 'rb').read(); d = {}
    for i in range(0, len(b), 64):
        crc = int.from_bytes(b[i:i+8], 'little'); name = b[i+8:i+64].split(b'\0')[0].decode()
        if name: d[name] = crc
    return d
s, o = load(sys.argv[1]), load(sys.argv[2])
common = set(s) & set(o); bad = [n for n in sorted(common) if s[n] != o[n]]
print("== CRC: стоковий=%d наш=%d спільних=%d НЕ ЗБІГАЄТЬСЯ=%d" % (len(s), len(o), len(common), len(bad)))
for n in bad[:40]:
    print("   %s: стоковий=%#010x наш=%#010x" % (n, s[n], o[n]))
PY

if [ -n "$DUMP" ]; then
  mkdir -p "$DUMP"; cp "$W"/f.stock_only "$W"/f.ours_only "$W"/i.stock_only "$W"/i.ours_only "$DUMP"/ 2>/dev/null
  echo "списки відмінностей: $DUMP"
fi
