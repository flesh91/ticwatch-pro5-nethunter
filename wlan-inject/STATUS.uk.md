# Ін'єкція кадрів: стан (2026-11-28)

Написано перший варіант mgmt-ін'єкції під 2.0.9.22D/ol_txrx і запущено збірку.

## Файли (джерело в `wlan-inject/`, застосовуються в csbuild через `apply.sh`)
- `wma_injection.c` — ядро: прихований AP-vdev (create/start/up + self-peer), передача management-кадрів
  через `wmi_mgmt_unified_cmd_send`, завершення, teardown. Синхронно, без черги (перший варіант).
  Тракт даних (direct_dp/cdp_tx_send_exc) ВИРІЗАНО — його на ol_txrx немає.
- `wlan_hdd_inject.c/.h` — `ndo_start_xmit` монітора: зняти radiotap, пропустити лише mgmt, у `wma_injection_tx`.
- `apply.sh` — вносить усе в `csbuild/wlan/qcacld-3.0` (нові .o в Kbuild, хук завершення в wma_mgmt.c,
  init у wma_start, deinit у wma_close, `.ndo_start_xmit` на `wlan_mon_drv_ops`, декларації в wma_api.h).
  `apply.sh revert` знімає (з .inj-orig).
- Прапор `CONFIG_FEATURE_FRAME_INJECTION_SUPPORT := y` у `configs/wear_defconfig`.

## Перевірено перед написанням
Усі API присутні: `wmi_mgmt_unified_cmd_send`, `wmi_unified_vdev_{create,start,up,down,stop,delete}_send`,
`wmi_unified_peer_{create,delete}_send`, `cdp_{vdev_attach,vdev_detach,peer_create,peer_delete,peer_state_update}`,
`wlan_vdev_mlme_get_{macaddr,cmpt_obj,des_chan,bss_chan}`, `wma_set_peer_param`. Структури `wmi_mgmt_params`,
`vdev_{create,start}_params`, `mlme_channel_param`, `cdp_vdev_info` — поля збігаються.
Відсутнє на ol_txrx (не використовуємо): flow_pool_map, get_peer_id, peer_authorize(cdp), refresh_monitor_mode,
txrx_set_vdev_param, cdp_tx_send_exc.

## Далі
1. Збірка TAG=inject (у процесі) — виправити помилки компіляції до чистої.
2. Підмінити модуль (swaptest), увімкнути монітор, надіслати deauth на власного клієнта у власній мережі,
   перевірити `tx_compl`/прийом у власному захваті.
3. Якщо прошивка прийме helper-vdev — додати data-гілку (`tx_non_std`/RAW).

Головна невідома: чи дозволить прошивка 3.4.1.1.233.0 другий vdev поряд із монітором.

## Збірка пройшла (2026-11-28 10:34)

`csbuild/ko/qca_cld3_wlan.inject.ko` (14 340 520 Б, +13 КБ коду до wear). Чисто:
- 0 помилок, 0 нерозв'язаних символів;
- імпортів 433 — **тих самих, що й у wear** (жодного нового → завантажуваний);
- CRC проти стоку 400/400 без розбіжностей; vermagic і depends ті самі;
- символи на місці: `wma_injection_tx`, `wma_injection_complete`, `wma_injection_init/deinit`,
  `hdd_mon_hard_start_xmit`.
- Виправлення під 2.0.9: публічні init/deinit на `void *`; peer_delete і vdev_stop беруть vdev_id,
  а не структуру.

Код компілюється й лінкується. Чи прийме прошивка прихований vdev + передачу — покаже лише годинник.

## Тест на годиннику (наступний крок, за згодою)
1. swaptest підміняє модуль на `inject.ko`.
2. con_mode=4 (монітор), ifup.
3. Надіслати deauth на власного клієнта у власній мережі через AF_PACKET на wlan0
   (radiotap + 802.11 deauth); потрібен невеликий відправник (ще не написано).
4. Дивитись dmesg: `inject: helper ready`, завершення tx; і чи клієнт від'єднався.
Ризик той самий: PANIC_ON_BUG — якщо прошивка не прийме vdev, можливий ребут (повертає стоковий).

## Стан 2026-11-28 ~11:25 (ліміт токенів)

ПРОГРЕС: кадр ін'єкції дійшов до драйвера. Пройдено: вхід у звичайний шлях xmit (wlan_hdd_tx_rx),
увімкнення передачі монітора (netif_carrier_on+tx_start у __hdd_mon_open), обхід черги (nhinject
PACKET_QDISC_BYPASS). Перша аварія — `scheduling while atomic` + panic icnss2/main.c:5037 (ребут,
стоковий повернувся сам, дані цілі): важка робота йшла в атомарному контексті ndo_start_xmit.

ВИПРАВЛЕНО: wma_injection.c переписано на чергу+воркер — wma_injection_tx лише skb_queue_tail+schedule_work,
вся робота (ensure_helper msleep/mutex + wmi_mgmt send) у twi_txwork (контекст процесу). Зібрано
qca_cld3_wlan.inject.ko (14343864). ЗАРАЗ ТЕСТУЄТЬСЯ: run-inj.sh (підміна stock→inject, injtest probe).

Якщо тест чистий (без ребуту) — дивитись `inject: helper ready` (прошивка прийняла vdev = ІН'ЄКЦІЯ ПРАЦЮЄ)
або `inject: helper setup failed stage=...` (прошивка відмовила на конкретному кроці створення vdev).
Журнал: `/debug_ramdisk/su -c "tail -60 /data/local/tmp/nh-inj/montest.log; dmesg|grep inject:"`;
pstore аварій: `/sys/fs/pstore/console-ramoops-0`.

Відтворити: wlan-inject/apply.sh у csbuild, прапор CONFIG_FEATURE_FRAME_INJECTION_SUPPORT у wear_defconfig,
build-driver.sh TAG=inject. Відправник wlan-inject/nhinject.c (+QDISC_BYPASS). Тест recon/monitor/injtest.sh.
Усе НЕ закомічено. На годиннику: swaptest.sh міняє модуль (stock↔inject) без ребуту, зі сторожем.

## КЛЮЧОВЕ (11:16): прошивка ПРИЙМАЄ прихований vdev
`twi_ensure_helper: inject: helper ready monitor=0 helper=2 freq=2452` — допоміжний AP-vdev створено
й прийнято прошивкою поряд із монітором. Це була головна невідома всього етапу — відповідь ПОЗИТИВНА.
Аварія тієї ж спроби — не відмова прошивки, а атомарний контекст (вже виправлено чергою+воркером).

НЕДОВЕРШЕНО: чистий прогін воркер-білда. Останній цикл (11:26) дав ребут під час insmod нового inject.ko
(причина не з'ясована — перевірити init воркера / можливо повторний свап), далі injtest ішов на стоковому.
Годинник зараз здоровий: стоковий драйвер, Wi-Fi, uptime росте, без нових ребутів.
ДАЛІ: з'ясувати ребут при insmod воркер-білда (dmesg/pstore), довести до чистого INJECT_OK без аварії.

## ВИРІШАЛЬНА ЗНАХІДКА (15:21): прошивка зависає на передачі
Воркер-фікс усунув атомарну аварію (scheduling-while-atomic більше нема). Шлях ін'єкції проходить
повністю В ДРАЙВЕРІ: twi_do_send у kworker → `helper ready monitor=0 helper=2 freq=2452` (прошивка
ПРИЙМАЄ vdev) → кадри в WMI. Але за ~5с після передачі: `target_if_vdev_mgr_assert_mgmt Line 103`
→ `rproc recovery` (q6v5-mss) → `Received firmware hang event` → `icnss_recovery_timeout_hdlr` BUG
→ panic/reboot. Тобто зависає ПРОШИВКА WLAN.HL.3.4.1.c1-00233 на реальній передачі впорскнутого кадру,
а не мій код. Це межа чипа WCN3990 (на WCN7750 з референсу firmware новіша).
Шлях у коді робочий; блокер — firmware (закритий блоб).
НЕ з'ясовано остаточно: зависання від самого факту TX чи від 10 кадрів поспіль. Вирішальний тест —
INJ_COUNT=1 + пауза. Якщо й 1 кадр валить firmware — глуха стіна; якщо ні — питання темпу.
Годинник щоразу оживає сам (стоковий), дані/root цілі. Застарілі lock-файли прибирати перед свапом.

## ВІХА (15:57): firmware hang УСУНЕНО
Фікс (хук wma_injection_pre_stop_cleanup у hdd_stop_adapter_ext QDF_MONITOR_MODE + посилені паузи
згортання 100/150мс) спрацював. Прогін 1 кадр: helper ready → twi_do_send → чисте згортання,
VERDICT INJECT_OK restore=OK, **годинник НЕ перезавантажився** (uptime росте, Wi-Fi ок).
Раніше: firmware hang→icnss BUG 5037→panic. Тепер цього ланцюга НЕМА.
Залишок (НЕсмертельний): WARN `target_if_vdev_mgr_assert_mgmt Line 103` при згортанні VDEV_0 (монітор) —
тепер WARNING, не panic; система продовжує. Можна ще вилизати порядок teardown.
НЕ доведено: реальний вихід кадру в ефір (probe ефекту не має). Доказ = deauth на власний клієнт.
Код ін'єкції (apply.sh кроки 1-9, wma_injection.c воркер+teardown, wlan_hdd_inject.c, hdd hook) — РОБОЧИЙ
без аварії. inject.ko=14343912. НЕ закомічено.

## ✅ ПІДТВЕРДЖЕНО В ЕФІРІ (16:18): ІН'ЄКЦІЯ ПРАЦЮЄ
Незалежний приймач (Nothing Phone 3, монітор ch9, tcpdump) спіймав 48/50 наших deauth від
de:ad:be:ef:ca:fe — двічі незалежно по 48. mgmt subtype 12, BSSID=SA=de:ad:be:ef:ca:fe, DA=broadcast,
reason 7; 2452 МГц (ch9), 1 Mb/s 802.11b; RSSI −39..−35 dBm (годинник поруч). Інших кадрів з цією
адресою немає → це точно наш годинник.

ВИСНОВОК: ін'єкція management-кадрів на TicWatch Pro 5 (WCN3990/Adrastea, qcacld 2.0.9.22D, наша
збірка wear+inject) ПРАЦЮЄ — кадри реально передаються в радіо, без аварії й без ребуту.
Шлях: hdd_mon_hard_start_xmit (hook у hdd_hard_start_xmit на radiotap) → wma_injection_tx (черга) →
twi_txwork (воркер) → прихований AP-vdev → wmi_mgmt_unified_cmd_send. Анти-паніка: netif TX on у
__hdd_mon_open; wma_injection_pre_stop_cleanup у hdd_stop_adapter_ext (QDF_MONITOR_MODE) поки WMI живий;
посилені паузи згортання.

Нюанси: раніший deauth на ноутбук (реальний BSSID, PMF off) не від'єднав його видимо — але TX
підтверджено, тож це поведінка клієнта (швидкий reconnect / ігнор), не наша проблема. 2/50 втрата —
норма для broadcast без retry. Лишається НЕсмертельний WARN target_if_vdev_mgr_assert_mgmt при
згортанні монітора (не валить). Над-ефірний доказ = pcap Nothing Phone 3.
