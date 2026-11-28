# Етап 2a — збірка базового драйвера без годинника (2026-11-27)

Мета етапу: зібрати `qca_cld3_wlan.ko` з тих самих джерел, що й стоковий драйвер (qcacld-3.0 **2.0.9.22D**), під ядро годинника.
«Базовий» означає без жодних змін у коді: спершу треба отримати модуль, еквівалентний стоковому, і лише тоді додавати монітор та ін'єкцію.

**Стан: модуль зібрано, зі стоковим звірено (розділ нижче), на годиннику не пробувано.** CRC збігаються, але набір функцій ще ні, тому вантажити його рано.

## Джерела

Усі на точних комітах, `build/fetch-sources.sh`.

| Що | Репо в AOSP | Коміт | Чому він |
|---|---|---|---|
| qcacld-3.0 | `kernel/msm-modules/qcacld` | `d3fb533af004` | реліз Qualcomm `AU_LINUX_ANDROID_LW.UM.2.3.R1.11.00.00.203.030`; містить `7b2dc5e47e2f` «Release 2.0.9.22D» |
| qca-wifi-host-cmn | `kernel/msm-modules/qca-wfi-host-cmn` | `f63d496526d9` | той самий реліз .030 |
| wlan-platform | `kernel/msm-modules/wlan-platform` | `d2c9f271b42e` | той самий реліз .030 |
| fw-api | `kernel/msm-modules/wlan-fw-api` | `d6e19328d907` | той самий реліз .030 |
| ядро | `kernel/msm` | `88fb410ab1f8` | гілка Pixel Watch під Android 13: 5.15.144, KMI `android13-8` — як у `uname -r` годинника |

Для WLAN-репо береться другий з батьків merge-коміту релізу .030, тобто чисте дерево Qualcomm без правок Google.
Коміт ядра самої Mobvoi (`c8ae98590581`) у відкритих репозиторіях не знайдено.

## Ядро — лише заради CRC символів (`build/kernel-prep.sh`)

- Конфіг: за основу взято **конфіг із самого годинника** (`/proc/config.gz` → `build/dace-gki.config`). Поверх — лише ті опції з `vendor/monaco_GKI.config`, яких у ньому немає (`build/monaco-vendor.fragment`, вендорські модулі на кшталт `CFG80211=m`).
- Свідомі відмінності від конфігу виробника: ThinLTO замість Full LTO, без `WERROR`, без `TRIM_UNUSED_KSYMS`, без `QPNP_SMBLITE` (зарядний драйвер Pixel, якому потрібен заголовок з окремого репо Google). CFI і BTF лишаються ввімкненими, бо від них залежить розкладка `struct module`, а отже й CRC.
- Компілятор: clang 18 (у виробника clang 14). На CRC не впливає; для нього послаблено кілька перевірок.
- Повністю скомпонувати `vmlinux` у Docker на ноутбуці не виходить: крок BTF (`pahole`) вбивається через брак пам'яті. Це не заважає: `vmlinux.symvers` з CRC усіх 15 069 експортів ядра на той момент уже готовий. `cfg80211` і платформні модулі (`icnss2`, `cnss_nl`, `cnss_prealloc`, `cnss_utils`) збираються окремо як зовнішні.

## Драйвер (`build/build-driver.sh`)

Дві речі, без яких не збирається:

1. **`-D__ANDROID_COMMON_KERNEL__`.** Штатна збірка Android додає цей прапор сама (`build.config.common`). Від нього залежить `CFG80211_SINGLE_NETDEV_MULTI_LINK_SUPPORT`, тобто чи драйвер користується cfg80211-API з `link_id`. У ядрі android13-5.15 це API є (бекпорт MLO), і без прапора драйвер не компілюється.
2. **`CONFIG_CNSS_OUT_OF_TREE=y`** — щоб заголовки платформних модулів бралися з `wlan/platform/inc`.

Профілі:

| Профіль | Результат |
|---|---|
| `monaco_gki_wlan` (defconfig для Bazel/DDK) | збирається, але **20 нерозв'язаних символів** (`pktlog_*`, `hdd_debugfs_*`, FTM) і залежність від `cnss_utils`. Списки об'єктів для цього defconfig живуть у `.bzl`, а не в `Kbuild` — та сама розбіжність «Kbuild ≠ DDK», що була на Nothing Phone 3 |
| **`default`** (`configs/default_defconfig`) + `CONFIG_ICNSS2=m CONFIG_CNSS_GENL=m CONFIG_WCNSS_MEM_PRE_ALLOC=m` | **0 нерозв'язаних символів** |

## Що збігається зі стоковим модулем (профіль `default`)

Звірено з тим, що видно на годиннику без root:

| Ознака | Стоковий | Наш |
|---|---|---|
| Версія | 2.0.9.22D | 2.0.9.22D |
| Ім'я модуля | `qca_cld3_wlan` | `qca_cld3_wlan` |
| Залежності | `icnss2`, `cfg80211`, `cnss_prealloc`, `cnss_nl` (а `cnss_utils` ніким не використовується) | `icnss2`, `cfg80211`, `cnss_prealloc`, `cnss_nl` |
| Параметри (`/sys/module/.../parameters`) | 12: `con_mode`, `con_mode_epping`, `con_mode_ftm`, `country_code`, `enable_11d`, `enable_dfs_chan_scan`, `fwpath`, `pcie_gen_speed`, `prealloc_disabled`, `qdf_log_dump_at_kernel_enable`, `qdf_log_flush_timer_period`, `timer_multiplier` | ті самі 12 |
| Набір секцій у пам'яті (`/sys/module/qca_cld3_wlan/sections`, знято 27.11 по USB) | 22 секції: `.text`, `.rodata`, `.data`, `.bss`, `__param`, `__jump_table`, `__bug_table`, `__ex_table`, `.altinstructions`, `.fixup`, `.plt`, `.init.plt`, `.text.ftrace_trampoline`, `.init.data`, `.exit.text`, `.exit.data`, три `.note.*`, `.gnu.linkonce.this_module`, `.symtab`, `.strtab` | ті самі (у файлі ще `.modinfo` і `__versions`, які ядро в пам'ять не вантажить). Ні там, ні там немає `.init.text`, секцій трасування й експортів |
| vermagic | невідомо (потрібен `.ko`) | `5.15.144-android13-8-gc8ae98590581-ab151 SMP preempt mod_unload modversions aarch64` |

## Що НЕ збігається або невідоме

- **Розмір у пам'яті.** Стоковий займає 13 578 240 байт (`lsmod`). У нашого секції коду й даних дають 7,80 МБ (`.text` 4,11 МБ, `.bss` 1,76 МБ, `.rodata` 1,44 МБ, `.data` 0,37 МБ), а вся таблиця символів у файлі — ще 2,15 МБ, з якої ядро лишає в пам'яті тільки частину. Тобто наш модуль займе щонайбільше близько 9,9 МБ, і **щонайменше 3,6 МБ різниці таблицею символів не пояснити**: у стоковому більше коду або даних. Найімовірніше, це інший набір увімкнених функцій; перевірити можна лише за стоковим файлом.
- `coresize`, `initsize`, `taint` стокового модуля без root не читаються (`Permission denied`), як і `notes/.note.gnu.build-id`.
- **Рядок версії** в нашому модулі: `2.0.9.22D +PANIC_ON_BUG`. Який він у стоковому, покаже `dmesg` або сам файл.
- **CRC 426 імпортованих символів** звірити ні з чим: таблиця `__versions` є лише в стоковому `.ko`.
- **Набір макросів** (як `parity-apply.py` на NP3): невідомо, чи збирала Mobvoi саме профілем `default` і з якими опціями.

## Звірка зі стоковим модулем (2026-11-27, після root)

Стокові модулі забрано з `/vendor_dlkm/lib/modules` (`recon/root-collect.sh`), порівняння — `build/ko-compare.sh`.

**Що збігається**

- **CRC імпортів: 391 спільний символ, розбіжностей 0.** Тобто підготовка ядра (`kernel-prep.sh`) дає саме ті CRC, яких чекає ядро годинника. Ще 36 імпортів нашого модуля у стоковому не трапляються, тож їх звірити ні з чим.
- Версія `2.0.9.22D +PANIC_ON_BUG`, ім'я модуля, 12 параметрів, хвіст vermagic (`SMP preempt mod_unload modversions aarch64`).
- База qcacld правильна: рядок версії стокового модуля перелічує останні 50 комітів гілки, 47 з них є в нашій базі, третій згори — «Release 2.0.9.22D».

**Що відрізняється**

| | Стоковий | Наш |
|---|---|---|
| Файл | 23 704 664 байт | 14 249 848 байт |
| У пам'яті (`coresize`) | 13 578 240 | не вантажили |
| vermagic, початок | `5.15.144-g7f9d6c16b5cd-ab151` (не збігається навіть з `uname -r` годинника) | `5.15.144-android13-8-gc8ae98590581-ab151` |
| `depends` у modinfo | лише `cfg80211` | `icnss2,cfg80211,cnss_prealloc,cnss_nl` |
| `.BTF` | є | немає |
| `.text` | 5 492 280 | 4 113 736 |
| `.bss` | 2 028 536 | 1 760 248 |
| `__bug_table` | 127 332 | 7 104 |
| `__jump_table` | 112 640 | 17 632 |
| `.altinstructions` | 122 688 | 59 196 |

- **Імпорти лише у стоковому (10):** `alloc_chrdev_region`, `cdev_init`, `cdev_add`, `cdev_del`, `__class_create`, `class_destroy`, `device_create`, `device_destroy`, `unregister_chrdev_region`, `icnss_is_low_power`. Перші дев'ять — символьний пристрій `/dev/wlan`: через нього Wi-Fi HAL вмикає драйвер (у `dmesg`: `wlan_hdd_state_ctrl_param_write: Wifi Turning On from UI`). У нашій збірці його немає, тобто бракує щонайменше `CONFIG_WLAN_CTRL_NAME="wlan"`. **Без цього наш модуль Wi-Fi на годиннику, найімовірніше, не підніме.**
- **Імпорти лише в нашому (3):** `cfg80211_vendor_cmd_get_sender`, `ktime_get`, `nla_strscpy`.
- **Набір функцій відрізняється:** у стоковому є старий TWT (`hdd_twt_*`), у нашому — новий (`wlan_twt_*`, `osif_twt_*`); є й інші розбіжності. Точні числа поки ненадійні: стоковий зібрано з іншим LTO, і імена функцій у таблиці символів мають інші суфікси, що інструмент порівняння ще не враховує.
- Більший код за меншої кількості функцій і в рази більші `__bug_table` / `__jump_table` / `.altinstructions` схожі на наслідок Full LTO у виробника (у нас ThinLTO): функції частіше вбудовуються в місця виклику. Це припущення, не перевірено.
- **host-cmn у стоковому новіший за нашу базу:** сім виправлень безпеки розбору IE (травень–червень 2024, напр. `I7758c6e4d8` «Add length checks for noninheritance_ie») у стоковому є, а в релізі .030 їх немає. Ще по два-три Change-Id у qcacld і host-cmn у відкритій історії AOSP не знайдено взагалі — це правки виробника.

## Як насправді зібрано стоковий модуль (розбір 2026-11-28)

Сім незалежних перевірок (результати й скрипти — `recon/out/parity/`) дали один висновок: виробник збирав **не Bazel/DDK**, а звичайним Kbuild через Makefile драйвера.

- **Профіль `configs/wear_defconfig`**, `MODNAME=qca_cld3_wlan`, `DEVNAME=wlan`, `WLAN_CTRL_NAME=wlan`. Ознаки у стоковому `.ko`: рядок версії з `cld:<Change-Id…>; cmn:<…>` (його формує лише Kbuild через `git log`), старий TWT, вузол `/dev/wlan`, lock stats, MPC UT, `PANIC_ON_BUG`. Останні три профіль `wear` вмикає сам, бо в ядрі годинника `CONFIG_SLUB_DEBUG=y`.
- **Компілятор** Android clang 14.0.7 (r450784e), **Full LTO** + CFI. Шлях збірки виробника — `wear4-drum-kernel/private/msm-mobvoi-cw-modules/qcacld-3.0`.
- **Джерела.** qcacld і host-cmn — ті самі кінцеві коміти, що в нашій базі. Раніше записане тут «host-cmn у стоковому новіший на сім виправлень безпеки» було **хибним**: у цих Change-Id кілька копій, а пошук узяв пізніші копії з іншої гілки. Відрізнявся лише **fw-api**: у стоковий модуль вшито ревізію WMI 1482, а в релізі .030 — 1473. Потрібний коміт — `d66d9e683dc6` («fw-api: CL 26614150», 2024-05-13), його вже прописано в `build/fetch-sources.sh`.
- **Розміри секцій** (`.text`, `__bug_table`, `__jump_table`, `.altinstructions`) відрізняються через Full LTO: функції частіше вбудовуються в місця виклику. На поведінку це не впливає.
- **`depends: cfg80211`** у стоковому — наслідок того, що виробник лінкував без `Module.symvers` платформних модулів (34 імпорти icnss/cnss без CRC). Наша збірка суворіша, CRC цих символів збігаються зі стоковими модулями icnss2, cnss_nl, cnss_prealloc.

## Збірка `wear` (2026-11-28)

`PROFILE=wear` тепер за замовчуванням у `build/build-driver.sh`; fw-api оновлено. Результат `csbuild/ko/qca_cld3_wlan.wear.ko`: 0 нерозв'язаних символів, рядок версії `2.0.9.22D +PANIC_ON_BUG`.

| | Стоковий | `default` (було) | **`wear`** |
|---|---|---|---|
| Імпорти | 433 | 426 | **433, той самий набір** |
| Імпорти лише в одному з модулів | — | 10 / 3 | **0 / 0** |
| CRC спільних імпортів | — | 391 / 0 розбіжностей | **400 / 0 розбіжностей** |
| Функції лише у стоковому / лише в нашому | — | 132 / 536 | **56 / 145** |
| `.bss` | 2 028 536 | 1 760 248 | **2 028 528** |
| `.data` | 370 144 | 370 768 | 369 216 |
| `.rodata` | 1 429 432 | 1 441 928 | 1 404 584 |
| Символи `.cfi_jt` / `__typeid_` | 2729 / 868 | — | **2729 / 868** |

Імпорти збігаються повністю, `.bss` відрізняється на 8 байт, кількість CFI-переходників і типів CFI однакова. Залишкові 56/145 функцій — переважно різниця вбудовування (Full LTO проти ThinLTO). Повна приймальна перевірка (таблиці INI/sysfs/vendor-команд, розкладка структур, ризики завантаження) — в `recon/out/parity2/`.

**CFI сумісний** (`recon/out/cfi/`): ядро годинника при порушенні CFI робить `panic`, тож це перевірено окремо. Усі 1552 ідентифікатори типів у `__cfi_check` і всі 999 у непрямих викликах із модуля збігаються зі стоковим, попри clang 18 замість 14.

Інші ризики завантаження теж перевірено (релокації, PAC/BTI, shadow call stack, зсув канарки стека, шляхи до файлів) — розбіжностей немає, див. `recon/swap/README.uk.md`. Там само скрипт підміни `swaptest.sh` зі сторожем.

**На годиннику: 2026-11-28 наш модуль замінив стоковий без перезавантаження, прошивка прийняла його, Wi-Fi підключився за 3 с, помилок ядра немає** — див. `recon/swap/README.uk.md`. Підміна — окремий крок за згодою: стоковий драйвер зібрано з `PANIC_ON_BUG`, тож помилка може перезавантажити годинник.

## Далі

1. ~~Довести збірку до еквівалентності~~ — зроблено профілем `wear` (див. вище); лишається дочитати приймальну перевірку.
2. Тест монітора стоковим драйвером (`con_mode=4`): набір `recon/monitor/` (`montest.sh` + `nhmoncap`), перед запуском — незалежна рецензія.
3. Підміна модуля збіркою `wear` — лише за окремою згодою.
4. Монітор і ін'єкція — див. `stage2-injection-portability.uk.md`.

## Відтворення

```bash
# регістрозалежний том (macOS)
hdiutil create -type SPARSE -fs 'Case-sensitive APFS' -size 40g -volname twbuild ~/nethunter-ticwatch-build.sparseimage
hdiutil attach ~/nethunter-ticwatch-build.sparseimage -mountpoint csbuild -nobrowse

build/fetch-sources.sh csbuild
docker run --rm -v "$PWD/csbuild":/cs -v "$PWD/build":/h nh-kbuild bash /h/kernel-prep.sh      # ~35 хв
docker run --rm -e TAG=default -v "$PWD/csbuild":/cs -v "$PWD/build":/h nh-kbuild bash /h/build-driver.sh   # ~30 хв
# результат: csbuild/ko/qca_cld3_wlan.default.ko
```

Образ `nh-kbuild` — `docker/Dockerfile` з репозиторію nethunter-metroid (Ubuntu 24.04, clang 18).
