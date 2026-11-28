# Root на TicWatch Pro 5: що зроблено і що лишилось

Стан на 2026-11-27 23:57: завантажувач розблоковано, пропатчений `init_boot` прошито, Magisk працює, **root для `adb shell` є** (`uid=0`, контекст `u:r:magisk:s0`, SELinux `Enforcing`).

## 1. Розблокування завантажувача (зроблено)

Потрібен кабель даних на pogo-контакти — див. `usb-data-cable.uk.md`.

```bash
adb reboot bootloader
fastboot flashing get_unlock_ability   # має бути 1
fastboot flashing unlock               # стирає всі дані; підтвердити на екрані годинника
```

- `fastboot oem unlock` цей завантажувач не знає (`unknown command`).
- Після підтвердження годинник сам проходить через recovery, стирає дані й завантажується. Далі його треба заново налаштувати й увімкнути налагодження ADB.
- Результат: `ro.boot.flash.locked=0`, `ro.boot.verifiedbootstate=orange`. Збірка й ядро не змінюються.
- З першої спроби `adb reboot bootloader` годинник у fastboot на USB не з'явився і за хвилину завантажив Android; з другої з'явився за 6 секунд. Причину різниці не з'ясовано.

## 2. Стоковий `init_boot` (зроблено)

Офіційний OTA Google для `dace` — повний пакет саме нашої збірки (`post-build=Mobvoi/dace/dace:13/TMDB.240925.002/379`, тип `BLOCK`, 1,29 ГБ) з цілими образами розділів. Окремий файл дістається без завантаження всього архіву:

```bash
python3 -I build/ota-extract.py \
  https://android.googleapis.com/packages/data/ota-api/package/2269bd24a774cae37adc720d3d97bd1b76846e2b.zip \
  stock/TMDB.240925.002-379 init_boot.img
```

- `init_boot.img`: 8 388 608 байт, SHA-256 `c128f41b1e1fe4a2062b1b8464bf8e01650419f158ab7d412a3bf1f0099c9884`.
- Заголовок boot v4, ядра немає, ramdisk 1,2 МБ (gzip), є AVB-футер. Стоковий `/init` — 32-бітний ARM.
- Перед прошивкою звірити `ro.build.fingerprint` годинника з `post-build` архіву: образ має бути від тієї самої збірки.

## 3. Патч Magisk (зроблено)

Magisk **v30.7** з офіційних релізів `topjohnwu/Magisk` (SHA-256 APK `e0d32d2123532860f97123d927b1bb86c4e08e6fd8a48bfc6b5bee0afae9ebd5`, збігається з контрольною сумою GitHub).

Чому не новіший v31.1: у ньому прибрано запит на видачу root на екрані, доступ видається наперед у застосунку з повністю переписаним інтерфейсом. Як це поводиться на круглому екрані годинника і для `adb shell`, не перевірено; v30.7 має звичний запит.

Патч виконується на самому годиннику від `shell`, без root і без встановлення застосунку. З APK беруться `lib/armeabi-v7a/lib{magiskboot,magiskinit,magisk,init-ld,busybox}.so` (без префікса `lib` і суфікса `.so`) та `assets/{boot_patch.sh,util_functions.sh,stub.apk}`:

```bash
adb push <набір>/. /data/local/tmp/mgk/
adb push stock/TMDB.240925.002-379/init_boot.img /data/local/tmp/mgk/
adb shell 'cd /data/local/tmp/mgk && chmod 755 * && \
  KEEPVERITY=true KEEPFORCEENCRYPT=true PATCHVBMETAFLAG=false RECOVERYMODE=false LEGACYSAR=false \
  ASH_STANDALONE=1 ./busybox sh ./boot_patch.sh /data/local/tmp/mgk/init_boot.img'
adb pull /data/local/tmp/mgk/new-boot.img stock/TMDB.240925.002-379/init_boot-magisk-v30.7.img
```

- Результат: 8 388 608 байт, SHA-256 `f91233e7bb4516cd204b9d09076e0ffc510854f9922604ef1195b196bd509744`.
- `magiskboot` перепаковує ramdisk із gzip у lz4; ядро годинника це вміє (`CONFIG_RD_LZ4=y`).
- Тимчасову теку на годиннику після цього видалено.

## 4. Прошивка (зроблено 2026-11-27 23:48)

```bash
adb reboot bootloader                  # цього разу fastboot з'явився за 12 с
fastboot getvar unlocked               # yes
fastboot flash init_boot stock/TMDB.240925.002-379/init_boot-magisk-v30.7.img   # 0,3 с
fastboot reboot                        # Android завантажився приблизно за хвилину
adb install stock/dl-magisk-v30.7/Magisk-v30.7.apk
```

Що видно після завантаження:

- Працює демон `magiskd`, його tmpfs змонтовано в `/debug_ramdisk`; заглушку застосунку Magisk він установив сам ще до `adb install`.
- **`su` немає в `PATH`**: у `/system/bin` його не видно, є лише `/debug_ramdisk/su` (посилання на `magisk`). Викликати треба повним шляхом. Чому Magisk не підклав його в `/system/bin`, ще не з'ясовано.
- SELinux лишився `Enforcing`.

**Пастка з першим запитом root.** Запит (`SuRequestActivity`) з'являється, але якщо екран годинника в режимі очікування, його не видно. Через 10 секунд він закривається сам, і Magisk запам'ятовує **відмову назавжди**: наступні виклики `su` одразу повертають `Permission denied`. Саме так вийшло з першою спробою. Перед першим `su` треба розбудити екран і дивитися на годинник.

Виправлення: у застосунку Magisk на годиннику відкрити вкладку Superuser і ввімкнути перемикач для Shell.

Відкат, якщо годинник не завантажиться: зайти в завантажувач кнопками і прошити стоковий образ тією самою командою (`fastboot flash init_boot stock/TMDB.240925.002-379/init_boot.img`).

## 5. adb через Wi-Fi (зроблено)

Щоб не тримати дроти на контактах: з root виставлено `persist.adb.tcp.port=5555` і виконано `adb tcpip 5555`. Далі `adb connect <IP годинника>:5555`. Порт зберігається після перезавантаження; доступ, як і раніше, лише з комп'ютера, чий ключ дозволено на годиннику. Кабель потрібен тільки для fastboot.
