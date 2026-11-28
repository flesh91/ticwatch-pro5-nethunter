#!/bin/bash
# Живий стан USB на Mac для налагодження саморобного кабелю даних. ЛИШЕ ЧИТАННЯ:
# дивиться, які USB-пристрої бачить Mac, що каже журнал ядра і чи є пристрій в adb / fastboot.
# Рядок друкується лише тоді, коли щось змінилось. Ctrl+C — вийти.
#
#   bash recon/usb-watch.sh            # зі звуковими сигналами
#   SOUND=0 bash recon/usb-watch.sh    # без звуку
#   FB=1 bash recon/usb-watch.sh       # ще й опитувати fastboot (не вмикати під час прошивки)
#
# Звуки (щоб не дивитися в термінал, поки руки зайняті дротами):
#   дзвіночок  — Mac розпізнав пристрій
#   низький    — з'єднання зникло
#   фанфара    — з'єднання тримається 10 секунд поспіль
PRED='senderImagePath CONTAINS[c] "IOUSBHostFamily" OR senderImagePath CONTAINS[c] "USBXHCI"'
ts() { date +%H:%M:%S; }
snd() { [ "${SOUND:-1}" = 1 ] && afplay "/System/Library/Sounds/$1.aiff" >/dev/null 2>&1 & }
trap 'trap - INT TERM; kill 0' INT TERM

echo "Стежу за USB. Ctrl+C — вийти."
echo "Звуки: дзвіночок — годинник розпізнано; низький — з'єднання зникло; фанфара — тримається 10 с."

# Події ядра: спроби розпізнавання і вмикання портів.
/usr/bin/log stream --style compact --predicate "$PRED" 2>/dev/null | while IFS= read -r l; do
  case "$l" in
    *"persistent enumeration failures"*)
      echo "$(ts)  [!] Mac не зміг розпізнати пристрій і вимкнув порт: вийміть і вставте перехідник. Якщо так щоразу — поміняйте дроти даних місцями" ;;
    *"failed to create device"*)
      echo "$(ts)  [.] спроба розпізнавання не вдалася" ;;
    *"port-hs@"*"powering on"*)  echo "$(ts)  [.] порт увімкнено (перехідник вставлено)" ;;
    *"port-hs@"*"powering off"*) echo "$(ts)  [.] порт вимкнено (перехідник вийнято)" ;;
  esac
done &

prev=""; was=""; since=0; stable=0
while :; do
  usb=$(ioreg -p IOUSB -w0 2>/dev/null | grep -vE 'Root|XHCI' | sed -E 's/^[ |]*\+-o //; s/@.*//' | sort -u | paste -sd, -)
  adbd=$(adb devices 2>/dev/null | awk 'NR>1 && NF {print $2}' | paste -sd, -)
  # fastboot опитуємо лише на прохання (FB=1): паралельний "fastboot devices" займає інтерфейс
  # і заважає справжнім командам fastboot. У режимі bootloader пристрій і так видно в списку USB.
  fbd=""
  [ "${FB:-0}" = 1 ] && command -v fastboot >/dev/null 2>&1 && fbd=$(fastboot devices 2>/dev/null | awk 'NF {print $2}' | paste -sd, -)
  now=$(date +%s)
  if [ -n "$usb" ] && [ -z "$was" ]; then snd Glass; since=$now; stable=0; fi
  if [ -z "$usb" ] && [ -n "$was" ]; then snd Basso; fi
  if [ -n "$usb" ] && [ "$stable" = 0 ] && [ $((now - since)) -ge 10 ]; then
    stable=1; snd Hero; echo "$(ts)  [+] з'єднання тримається 10 секунд"
  fi
  was="$usb"
  cur="USB-пристрої: ${usb:-немає} | adb: ${adbd:-немає} | fastboot: ${fbd:-немає}"
  if [ "$cur" != "$prev" ]; then echo "$(ts)  $cur"; prev="$cur"; fi
  sleep 0.5
done
