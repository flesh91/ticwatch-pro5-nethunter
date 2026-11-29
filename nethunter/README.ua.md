# NetHunter userland на TicWatch Pro 5

[English](README.md) | **Українська**

Скрипти для підняття userland Kali NetHunter (Kali chroot + застосунок NetHunter / термінал / стор) поверх драйвера монітор+ін'єкція з цього репо. Драйвер це Magisk-модуль (див. корінь репо), а ця тека шар над ним.

## Що тут
- `install-chroot.sh` — розпакувати Kali rootfs у `/data/local/nhsystem/kali-arm64`.
- `setup-nethunter-apps.sh` — видати root застосункам NetHunter, покласти `busybox_nh` у `/system/bin` (Magisk-модуль), розгорнути `nh-wlan` і `nh-bt`, пропатчити команди монітора, поставити в chroot список для wifite і bluebinder.
- `nh-wlan` — монітор on/off для цього чипа через перемикач `con_mode` у qcacld.
- `nh-bt`: віддає вбудований Bluetooth у BlueZ у chroot (`nh-bt on`) і назад Android (`nh-bt off`) через bluebinder і `hci_vhci`.
- `wifite-narrow/`: список цілей wifite у два рядки для вузького термінала годинника (ставиться як `/usr/local/sbin/wifite` у chroot; пакет wifite не змінюється).
- `bootkali.sh` — зайти в chroot зі звичайного root-шела (монтує proc/sys/dev, працює на SELinux Enforcing).

## Передумови
- Встановлено Magisk-модуль ін'єкції з цього репо (щоб `qca_cld3_wlan` був inject-збіркою).
- Root (Magisk), adb по Wi-Fi.

## Налаштування
1. Встановити застосунки NetHunter (APK зі `store.nethunter.com/repo/`): `com.offsec.nethunter`, `com.offsec.nhterm`, `com.offsec.nethunter.store`. Вони мають `armeabi-v7a`, тож ідуть на 32-біт userland.
2. Взяти Kali rootfs (`kali-nethunter-rootfs-full-armhf.tar.xz` зі `kali.download/nethunter-images/current/rootfs/`), запушити у `/data/local/tmp/kali-rootfs.tar.xz`, потім запустити `install-chroot.sh`.
3. Запустити `setup-nethunter-apps.sh`.
4. **Перезавантажити** (Magisk-модуль `busybox_nh` вмикається лише на буті).

### Чому chroot називається `kali-arm64`
Годинник має 64-бітне ядро (aarch64) з COMPAT, а Android userland 32-бітний. У chroot працюють і armhf, і arm64 бінарі. Застосунок NetHunter визначає пристрій як arm64 і шукає `/data/local/nhsystem/kali-arm64`, тому тека називається саме так, навіть якщо rootfs armhf (його бінарі йдуть через COMPAT).

## Користування
- **Із застосунку NetHunter** (Custom Commands): «Start wlan0 in monitor mode» запускає `nh-wlan monitor 6`, «Stop wlan0 monitor mode» запускає `nh-wlan managed`.
- **З термінала**: `nh-wlan monitor 6`, далі зайти в chroot і запустити `airodump-ng wlan0`, `aireplay-ng` тощо. `nh-wlan managed` повертає Wi-Fi.
- Простий chroot-шел без застосунку: `sh bootkali.sh`.
- **Bluetooth**: `nh-bt on`, далі в chroot `bluetoothctl` (після `service dbus start; bluetoothd &`) або `btmgmt find`. `nh-bt off` знову з'єднує годинник із телефоном. У застосунку те саме робить Bluetooth Arsenal → Bluebinder Start/Stop.

## Нотатки й обмеження
- Монітор тут **глобальний** (`con_mode=4`): Wi-Fi на час монітора падає, тож керуй з термінала на самому годиннику (adb по Wi-Fi теж відвалюється). `nh-wlan managed` повертає Wi-Fi.
- **Лише 2,4 ГГц** (апаратне обмеження, див. README кореня репо).
- UI застосунку NetHunter розрахований на телефони, тож на круглому екрані частина елементів ховається під рамку. Надійний інтерфейс це термінал.

## Лише авторизоване використання
Передавай і захоплюй трафік лише у мережах, які належать тобі або на тестування яких маєш явний письмовий дозвіл.
