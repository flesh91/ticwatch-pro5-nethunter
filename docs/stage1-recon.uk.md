# Етап 1 — розвідка на пристрої (2026-11-26)

Пристрій: TicWatch Pro 5, `dace`, Wear OS (Android 13), збірка `TMDB.240925.002/379`, патч безпеки 2024-11-01.
Збір — `recon/run-recon.sh` від shell (root немає), плюс `dumpsys wifi`.

## Підтверджено

| Що | Результат |
|---|---|
| Ядро | `5.15.144-android13-8-gc8ae98590581-ab151`, arm64, SMP PREEMPT, clang 14.0.7 (r450784e), зібране 2024-06-13 |
| KMI | **android13-5.15** — підтверджено |
| Userspace | **лише 32-бітний**: `abilist=armeabi-v7a,armeabi`, `zygote32`, `uname -m` з shell = `armv8l`. Ядро з `CONFIG_COMPAT=y`, тож arm64-бінарники (Kali chroot) запускатимуться |
| Bootloader | заблокований: `verifiedbootstate=green`, `flash.locked=1`, `vbmeta.device_state=locked` |
| OEM unlock | `ro.oem_unlock_supported=1`, **`sys.oem_unlock_allowed=1`** (перемикач у параметрах розробника вже дозволяє) |
| Root | немає (`su` відсутній), SELinux Enforcing |
| Розділи | не A/B (без `slot_suffix`), є `init_boot`, `vendor_boot`, `recovery`, `super` (динамічні розділи → є fastbootd) |
| Модулі | `CONFIG_MODVERSIONS=y`, `CONFIG_MODULE_SIG=y` без `_FORCE`, `CONFIG_MODULE_SIG_PROTECT=y`: усі вендорські модулі непідписані (позначка `E`) — модуль, зібраний нами, завантажиться так само, якщо CRC символів збігаються |
| Wlan-модуль | **`qca_cld3_wlan`** (13,5 МБ, `Used by 0`), залежить від `icnss2`, `cnss_prealloc`, `cnss_nl`, `cfg80211`. `cfg80211` тут — вендорський модуль (`E`), не частина GKI |
| Параметри модуля | є `con_mode`, `con_mode_ftm`, `con_mode_epping`, `fwpath`, `country_code` … (значення читає лише root) |
| Версія драйвера | **qcacld 2.0.9.22D** |
| Прошивка Wi-Fi | **FW 3.4.1.1.233.0, HW: WCN3990** — ядро Adrastea/Helium у підсистемі WPSS (`/sys/kernel/icnss/wpss_boot`), шина SNOC через `icnss2` |
| Діапазони | **лише 2,4 ГГц**: `BandCapability=1` у `/vendor/etc/wifi/WCNSS_qcom_cfg.ini`, у скані лише 2412/2452 МГц |
| Інтерфейси | `wlan0` (STA, на власній точці доступу, канал 9), `p2p0`; HAL-комбінації: 1×STA + 1×(P2P) |
| USB | у ядрі **є хост**: `CONFIG_USB_XHCI_HCD=y`, `CONFIG_USB_OTG=y`, `DWC3_DUAL_ROLE`; зараз контролер у режимі пристрою (`/sys/class/udc/4e00000.dwc3`). Живлення адаптера через pogo-піни — окреме питання |

## Відповідність коду AOSP

У `kernel/msm-modules/qcacld`, гілка `android-msm-sw5100-5.15-android15-qpr2`, є коміт
**`7b2dc5e47e2f` «Release 2.0.9.22D»** (2024-05-08) — точно та версія, що на годиннику; ядро годинника зібране через місяць після нього.
Голова гілки — 2.0.9.22W (2025-01). Конфіг `configs/monaco_gki_wlan_defconfig`: `WIFI_3_0_ADRASTEA`, `ICNSS2_HELIUM`, `HIF_SNOC`,
`FEATURE_MONITOR_MODE_SUPPORT=y`, `WLAN_SYSFS_MONITOR_MODE_CHANNEL=y`.
Ті самі гілки є в `qca-wfi-host-cmn` і `wlan-platform`.

Для порівняння: на Nothing Phone 3 джерела відставали від бінарника (123 проти 123K), і дельту довелося шукати на CodeLinaro. Тут точний реліз лежить в AOSP.

## Не перевірено (потрібен root)

- `modinfo` стокового `.ko`: vermagic, srcversion, таблиця `__versions` (CRC). SELinux не дає shell навіть `stat` у `/vendor_dlkm/lib/modules`.
- `dmesg`, debugfs `icnss`, значення `con_mode`.
- Пункт 5: чи вмикається монітор стоковим драйвером (`con_mode=4`) і чи ловить кадри.

## Висновок щодо шляху через модуль

Життєздатний, з двома умовами:

1. **Root обов'язковий.** Без нього модуль не завантажити і не забрати стоковий `.ko` для звірки CRC. Для root потрібні: data-кабель на pogo-піни, `fastboot flashing unlock` (**стирає всі дані годинника**), стоковий `init_boot` цієї збірки для патчу Magisk. Взяти його з годинника до root неможливо, варіанти — `fastboot fetch init_boot` після розблокування (перевірити, чи підтримує fastbootd годинника) або дамп прошивки з тієї ж збірки від спільноти.
2. **Ін'єкція — дослідницька задача.** Код ін'єкції з NP3 (Loukious) написаний під Kiwi (прихований STA vdev, прямий шлях даних WCN7750). Adrastea — інше покоління прошивки, і готового порту немає. Монітор на прийом — реалістична мінімальна ціль.

## План етапу 2

**2a. Без годинника (можна починати одразу):**
1. Дерева: `qcacld` на `7b2dc5e47e2f` (22D); `qca-wfi-host-cmn` і `wlan-platform` — найближчі коміти до 2024-05-08 у тій самій гілці; ACK `kernel/common` android13-5.15 на `c8ae98590581` (5.15.144).
2. Збірка GKI-ядра з ACK заради `Module.symvers` (KMI-символи), потім `qca_cld3_wlan.ko` через Kbuild з `monaco_gki_wlan_defconfig`. Використати Docker-образ і скрипти з nethunter-metroid (`build-driver.sh`, `ko-compare.sh`, `kocrc.py`), адаптувавши під 5.15/Adrastea.
3. Порівняти зібране з тим, що Kbuild/DDK вмикають у Pixel Watch 2 (паритет макросів, як `parity-apply.py` на NP3).

**2b. Після root (потрібна твоя згода на розблокування):**
1. Забрати стокові `qca_cld3_wlan.ko`, `icnss2.ko`, `cnss_*.ko`, `cfg80211.ko`; витягти `__versions`, доповнити symvers вендорськими CRC.
2. `ko-compare.sh`: та сама версія, ті самі імпорти, 0 розбіжностей CRC — лише тоді пробувати на годиннику.
3. Пункт 5 етапу 1: стоковий драйвер, `con_mode=4`, прийом кадрів на каналі своєї точки.
4. Підміна в пам'яті (`rmmod`/`insmod`, як `swap-test.sh` на NP3; модуль `Used by 0`), перевірка, що звичайний Wi-Fi працює.

**2c. Ін'єкція на Adrastea (оцінка):**
1. Розібрати, як 2.0.9.22D відправляє management-кадри (WMI mgmt tx by-reference) і чи приймає прошивка 3.4.1.1 TX з монітор-vdev або з прихованого STA vdev (ідея Loukious).
2. Спершу management-кадри (deauth/probe) з підтвердженням `tx_compl`, далі сирі дані (EAPOL). Перевірки — лише на власній точці доступу.
3. Ризик: assert прошивки WPSS → перезапуск підсистеми Wi-Fi (на NP3 це траплялося і відновлювалось саме).
