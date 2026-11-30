# ticwatch-pro5-nethunter

[English](README.md) | **Ukrainian**

Kali NetHunter на годиннику Mobvoi **TicWatch Pro 5** (`dace`, Snapdragon W5+ Gen 1 / SW5100, платформа `monaco`):
**режим монітора Wi-Fi і ін'єкція кадрів керування 802.11** на вбудованому адаптері (WCN3990 / Adrastea, qcacld-3.0 2.0.9.22D).
Через **модуль Magisk**, без кастомного ядра: стокове ядро лишається, підміняється лише модуль драйвера Wi-Fi.

Продовження роботи для Nothing Phone (3), де той самий підхід уже дав монітор та ін'єкцію.

## Стан

| Етап | Що | Стан |
|---|---|---|
| 1 | Розвідка на пристрої: ядро/KMI, ABI, bootloader, wlan-модуль, прошивка, діапазони | ✅ — [звіт](docs/stage1-recon.uk.md) |
| 2a | Збірка qcacld-3.0 2.0.9.22D, еквівалентна стоковій (Kbuild, профіль `wear`) | ✅ замінює стоковий без ребуту — [звіт](docs/stage2-build.uk.md) |
| 2b | Кабель даних, розблокування, root (Magisk), режим монітора | ✅ монітор працює (944 кадри за 15 с) — [root](docs/root.uk.md), [монітор](docs/monitor.uk.md) |
| 2c | **Ін'єкція mgmt-кадрів** на Adrastea | ✅ **працює, підтверджено в ефірі** (48/50 deauth спіймано незалежним сніфером) |
| 3 | **Magisk-модуль** постачає inject-драйвер, вантажиться на вимогу (стоковий лишається для стабільності) | ✅ перевірено на пристрої |
| 4 | **NetHunter userland** (Kali chroot + застосунок/термінал) | ✅ працює — див. [nethunter/](nethunter/) |
| 5 | **Bluetooth для Kali** (BlueZ / Bluetooth Arsenal на вбудованому контролері) | ✅ пошук працює (bluetoothctl, btmgmt), див. нижче |

Лише 2,4 ГГц (`BandCapability=1` у стоковій прошивці).

## Застосунки для годинника

Застосунок NetHunter, термінал NetHunter і циферблат у тому ж стилі, адаптовані під круглий екран.
У кожного свій репозиторій з APK у Releases:

| Що | Репозиторій | Що дає |
|---|---|---|
| Циферблат | [NetHunter-WatchFace](https://github.com/flesh91/NetHunter-WatchFace) | ASCII-дракон Kali, матричний годинник, промпт Kali з пульсом / кроками / погодою / зарядом, 6 тем, режим AOD |
| Термінал | [NetHunter-Terminal-Wear](https://github.com/flesh91/NetHunter-Terminal-Wear) | текстова область під коло, ряди клавіш над і під нею, прокрутка коронкою, списки в стилі Wear |
| Застосунок NetHunter | [NetHunter-App-Wear](https://github.com/flesh91/NetHunter-App-Wear) | меню розділів згори, прокрутка коронкою, розмітка під коло, AOD циферблата, поки відкрито застосунок |

![Циферблат, термінал і застосунок NetHunter на TicWatch Pro 5](docs/images/watch-apps.png)

## Як це працює

- Своя збірка `qcacld-3.0` (профіль `wear`, еквівалентна стоковій за CRC символів) з патчем ін'єкції (`wlan-inject/`, накладається `apply.sh`).
- Ін'єкція mgmt-кадрів: прихований AP-vdev + передача через `wmi_mgmt_unified_cmd_send`, важка робота винесена у workqueue (бо `ndo_start_xmit` працює в атомарному контексті).
- Inject-драйвер нестабільний, якщо тримати його завантаженим під час звичайного користування: годинник постійно присипляє й будить Wi-Fi (WOW-wakeup), і модифікований драйвер іноді кладе свою прошивку на цих переходах, через що падає Wi-Fi, а подеколи й ребутиться годинник. Тому стоковий `qca_cld3_wlan` лишається завантаженим, а `nh-wlan` підмінює inject-збірку на вимогу на час монітор-сесії (`rmmod` → `insmod`) і повертає стоковий після. Стокове ядро не чіпається.
- Модуль також містить бутанімацію NetHunter: Wear OS-варіант із `kali-nethunter-installer`, перемальований під круглий екран 466×466. Magisk накладає її поверх `/system/media/bootanimation.zip`, тому після видалення модуля повертається стокова.

## Bluetooth (BlueZ у chroot)

Bluetooth-контролер сидить у співпроцесорі Slate, і вмикати його вміє лише Android Bluetooth HAL, тому UART не можна просто віддати ядру. Натомість:

- `hci_vhci.ko` (зібраний під стокове ядро так само, як Wi-Fi драйвер, `build/build-vhci.sh`) дає віртуальний контролер `/dev/vhci`. Модуль вантажить його під час старту; поки його не відкрито, він нічого не робить.
- `bluebinder` ([mer-hybris](https://github.com/mer-hybris/bluebinder), зібраний під armhf-chroot скриптом `build/build-bluebinder.sh`) відкриває HAL через hwbinder і передає його HCI-трафік у `/dev/vhci`. BlueZ бачить `hci0` зі справжньою адресою годинника (Qualcomm, Bluetooth 5.3).
- `nh-bt on` вимикає Android Bluetooth, запускає bluebinder і вмикає `hci0` з BR/EDR і LE; `nh-bt off` зупиняє його й повертає Bluetooth Android; `nh-bt status` показує стан. **Bluetooth Arsenal** у застосунку NetHunter (Bluebinder Start/Stop) працює так само.

Поки Bluetooth у Linux, годинник не з'єднаний із телефоном. Для пошуку використовуй `bluetoothctl` або `btmgmt find`: ядро вмикає розширене сканування Bluetooth 5, після чого контролер відхиляє застарілі команди `hcitool lescan`.

## Встановлення

> Лише TicWatch Pro 5 (`dace`). Потрібні розблокований bootloader і Magisk (root). Процес стирає дані при розблокуванні — див. [docs/root.uk.md](docs/root.uk.md).

1. Візьми `ticwatch-inject-vX.Y.zip` з [Releases](../../releases).
2. Встанови як звичайний Magisk-модуль: `magisk --install-module ticwatch-inject-vX.Y.zip` (або через застосунок Magisk → Modules → Install from storage).
3. **Перезавантаж** годинник. Стабільний стоковий драйвер лишається для щоденного користування. Inject вантаж лише на час захоплення: `nh-wlan monitor [канал]` підмінює його й вмикає монітор, `nh-wlan managed` повертає стоковий і Wi-Fi; `nh-wlan status` показує, який драйвер завантажено.
4. Перевірка: `cat /sys/module/qca_cld3_wlan/coresize` має показати inject-збірку (менший розмір, ніж стоковий).
5. Для Bluetooth у Kali: один раз запусти `nethunter/setup-nethunter-apps.sh` (ставить `nh-bt` і bluebinder у chroot), далі `nh-bt on` / `nh-bt off`.

Вимкнути — вимкни/видали модуль у Magisk і перезавантаж: повернеться стоковий драйвер.

## Збірка з джерел

Драйвер і модуль збираються без годинника (потрібен Docker). Джерела й кроки — [docs/stage2-build.uk.md](docs/stage2-build.uk.md); патч ін'єкції — `wlan-inject/apply.sh`; Bluetooth: `build/build-vhci.sh` і `build/build-bluebinder.sh`; пакування модуля — `build/make-magisk-zip.sh`.

## Підключення годинника (adb по Wi-Fi)

1. На годиннику: Налаштування → Система → Про пристрій → Версії → 7 разів торкнутися «Номер збірки».
2. Параметри розробника → увімкнути **Налагодження ADB** і **Налагодження через Wi-Fi**.
3. Годинник і комп'ютер — в одній мережі:
   ```bash
   adb pair <IP>:<порт-пейрингу> <код>
   adb connect <IP>:<порт-Wireless-debugging>
   ```

## ⚠️ Лише авторизоване використання

Цей інструмент передає кадри керування 802.11 (зокрема deauth) і призначений для досліджень безпеки й навчання.
**Передавай і захоплюй трафік лише у Wi-Fi-мережах, які належать тобі або на тестування яких ти маєш явний письмовий дозвіл.**
Ін'єкція/deauth у чужих мережах у більшості юрисдикцій незаконна. Відповідальність за використання — на тобі.
