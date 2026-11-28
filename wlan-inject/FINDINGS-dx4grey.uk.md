# Дослідження: як інші роблять ін'єкцію на WCN3990 (2026-11-28)

## Головне
- **TicWatch Pro 3, де ін'єкція «працює» (yesimxev/NetHunter), — чип BROADCOM bcm43436b0 + Nexmon.**
  Це інший виробник і технологія; до нашого Qualcomm qcacld/WCN3990 стосунку не має. Переносити нема що.
- **Форум Kali: TicWatch Pro (Qualcomm, як наш) не підтримали, бо «rebooted during injection»** — наш симптом.
- **Ін'єкцію на WCN3990 (наш чип) ПРОБУЮТЬ** у kernel-проєктах (Poco F1 DX4GREY, OnePlus 9, Pixel 4a5G).
  Жоден не показує підтвердженого тесту aireplay — «full transmission» це НАМІР. Але є конкретні фікси асертів.

## Чим DX4GREY (WCN3990, Poco F1) відрізняється від нашої реалізації
Наша: окремий helper AP-vdev + FW-peer + WMI mgmt TX, потім наївне згортання (msleep) → firmware hang
(`target_if_vdev_mgr_assert_mgmt`).
DX4GREY:
1. **Ін'єкція на vdev МОНІТОРА** (tx_vdev_id = monitor vdev з `cdp_get_mon_vdev_from_pdev`), а НЕ окремий AP-vdev.
2. **Peer «host-only»:** `wma_remove_self_peer` ставить `no_fw_delete=(type==WMI_VDEV_TYPE_MONITOR)` і НЕ шле
   WMI_PEER_DELETE для монітор-peer (wma_dev_if.c:650,663). Пропускає `peer_flush_tids`. Це прибирає асерт
   прошивки при згортанні.
3. **Передача даних через `cdp_tx_non_std(..., OL_TX_SPEC_*, skb)`** (data-шлях ol_txrx з RAW), а не WMI mgmt.
4. Commit-фікси: before peer delete — VDEV_STOP→VDEV_DOWN→чекати стану INIT (інакше FW асертить);
   pre_stop cleanup (flush черги, чекати in-flight, flush TIDs) перед PEER_DELETE/VDEV_DELETE; mutex на WMI.

## Висновок про нашу аварію
Firmware hang майже напевно від НАШОГО helper AP-vdev + FW-peer + наївного teardown, а НЕ від самого факту
TX. Тобто це НЕ глуха стіна прошивки — наш підхід неправильний.

## Два напрями виправлення (обидва = робота + тест із ризиком ребуту)
A. **Переписати на монітор-vdev + host-only peer + data-path RAW** (як DX4GREY). Великий, але це перевірений
   на WCN3990 шлях. Можливо, навіть не треба helper-vdev.
B. **Мінімальний фікс наявного:** helper без FW-peer (лише cdp_peer, host-only), teardown за правилом
   STOP→DOWN→wait-INIT→delete з flush. Менше коду, швидше перевірити гіпотезу.

Джерела: DX4GREY/kernel_xiaomi_beryllium PR#1; kimocoder/qualcomm_android_monitor_mode; ath10k list msg16830-31;
kali.org forum "Hijacker on TicWatch Pro 3"; techspot bcm43436b0.
Код DX4GREY (для адаптації): ref-dx4grey/ (wlan_hdd_frame_inject.c, wma_dev_if.c).
