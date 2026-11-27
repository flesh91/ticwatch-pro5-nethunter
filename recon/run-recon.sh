#!/usr/bin/env bash
# Хост-обгортка: пушить device-recon.sh на годинник, запускає (від root, якщо він є),
# забирає результат і стокові wlan/cnss-модулі у recon/out/<дата>/ (у .gitignore).
# Лише читання на пристрої: пише тільки в /data/local/tmp/tw-recon.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
serial=${ANDROID_SERIAL:-}
A=(adb ${serial:+-s "$serial"})
out="$here/out/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$out/ko"

"${A[@]}" get-state >/dev/null
"${A[@]}" push "$here/device-recon.sh" /data/local/tmp/tw-recon.sh >/dev/null

if "${A[@]}" shell 'su -c id' 2>/dev/null | grep -q 'uid=0'; then
  echo "root є — збираю під root"
  "${A[@]}" shell 'su -c "sh /data/local/tmp/tw-recon.sh /data/local/tmp/tw-recon; chmod -R a+rX /data/local/tmp/tw-recon"'
else
  echo "root немає — збираю від shell (dmesg/debugfs/lsmod можуть бути порожні)"
  "${A[@]}" shell 'sh /data/local/tmp/tw-recon.sh /data/local/tmp/tw-recon'
fi

"${A[@]}" pull /data/local/tmp/tw-recon/. "$out/" >/dev/null
# стокові модулі для офлайн-аналізу (vermagic, CRC, __versions) — читаються й від shell
if [ -s "$out/ko-paths.txt" ]; then
  while read -r k; do
    [ -n "$k" ] && "${A[@]}" pull "$k" "$out/ko/" >/dev/null 2>&1 || echo "не вдалося забрати $k"
  done < "$out/ko-paths.txt"
fi
for d in /vendor_dlkm/lib/modules /vendor/lib/modules /system_dlkm/lib/modules; do
  for f in modules.dep modules.load; do
    "${A[@]}" pull "$d/$f" "$out/$(echo "$d" | tr / _)$f" >/dev/null 2>&1 || true
  done
done
echo "результат: $out"
ls -la "$out" "$out/ko"
