# Етап 2a — збірка базового драйвера без годинника (2026-11-27)

Мета етапу: зібрати `qca_cld3_wlan.ko` з тих самих джерел, що й стоковий драйвер (qcacld-3.0 **2.0.9.22D**), під ядро годинника.
«Базовий» означає без жодних змін у коді: спершу треба отримати модуль, еквівалентний стоковому, і лише тоді додавати монітор та ін'єкцію.

**Стан: модуль зібрано, на годиннику не пробувано.** Завантажувати його до звірки зі стоковим `.ko` не можна — а стоковий `.ko` доступний лише з root.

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
| vermagic | невідомо (потрібен `.ko`) | `5.15.144-android13-8-gc8ae98590581-ab151 SMP preempt mod_unload modversions aarch64` |

## Що НЕ збігається або невідоме

- **Розмір у пам'яті.** Стоковий займає 13 578 240 байт (`lsmod`), у нашого секції коду й даних дають близько 7,8 МБ. Частину різниці пояснюють таблиця символів і BTF (у нашому BTF немає), але скільки саме — без стокового файла не порахувати. Розрив може означати й інший набір увімкнених функцій.
- **Рядок версії** в нашому модулі: `2.0.9.22D +PANIC_ON_BUG`. Який він у стоковому, покаже `dmesg` або сам файл.
- **CRC 426 імпортованих символів** звірити ні з чим: таблиця `__versions` є лише в стоковому `.ko`.
- **Набір макросів** (як `parity-apply.py` на NP3): невідомо, чи збирала Mobvoi саме профілем `default` і з якими опціями.

## Далі (потрібен root)

1. Забрати стоковий `qca_cld3_wlan.ko` і сусідні модулі; порівняти версію, імпорти, CRC, розміри секцій, рядки. Інструмент — `ko-compare.sh` з nethunter-metroid, адаптований під цей модуль.
2. Довести базову збірку до еквівалентності зі стоком.
3. Тест монітора стоковим драйвером (`con_mode=4`), потім підміна в пам'яті нашим базовим.
4. Монітор і ін'єкція — див. `stage2-injection-portability.uk.md`.

Без root, але з годинником у мережі, можна ще зняти `coresize` і список секцій завантаженого стокового модуля (`recon/run-recon.sh` це вже робить).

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
