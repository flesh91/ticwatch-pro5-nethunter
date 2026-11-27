# Етап 2c — чи переноситься ін'єкція з Nothing Phone 3 на Adrastea (оцінка за кодом)

Порівнюю патч ін'єкції з `nethunter-metroid/wlan-inject/patches` (робота Loukious для WCN7750, qcacld 5.2.1)
з деревом драйвера годинника (qcacld **2.0.9.22D**, WCN3990/Adrastea, старий шлях даних `ol_txrx`).
Це читання коду; на пристрої нічого з цього ще не перевірено.

## Як працює ін'єкція на NP3

1. На монітор-інтерфейс вішається `ndo_start_xmit`: кадр із radiotap розбирається в HDD (`hdd_monitor_mode_tx_inject`).
2. Прошивка відкидає передачу з монітор-vdev, тому WMA створює **прихований допоміжний STA vdev** з власним peer:
   `wmi_unified_vdev_create_send` → `cdp_peer_create` / `wmi_unified_peer_create_send` → `wmi_unified_vdev_start_send` → `wmi_unified_vdev_up_send`.
3. Management-кадри йдуть через `wmi_mgmt_unified_cmd_send` (WMI mgmt TX) від імені цього vdev.
4. Data-кадри (EAPOL тощо) йдуть прямим шляхом даних `cdp_tx_send_exc` з метаданими (діапазон, смуга, швидкість).
5. Підтвердження передачі ловиться в `wma_process_mgmt_tx_completion`.

## Що з цього є в драйвері годинника

| Елемент | У 2.0.9.22D | Коментар |
|---|---|---|
| Монітор-режим (`con_mode=4`) | є, `FEATURE_MONITOR_MODE_SUPPORT=y` | netdev-операції монітора без передачі: у коді прямо написано «doesnot Tx» (`wlan_mon_drv_ops`) |
| WMI: створення vdev/peer, start, up | є всі (`wmi_unified_*_send`) | керівна площина переноситься майже як є |
| WMI mgmt TX (`wmi_mgmt_unified_cmd_send`) | є (`wma_mgmt.c`) | основний кандидат для deauth/probe/auth |
| CDP: `cdp_vdev_attach`, `cdp_peer_create`, `cdp_flow_pool_map` | є | реалізація — `ol_txrx`, а не `dp/wifi3.0` |
| `cdp_tx_send_exc` (data з метаданими) | **немає** в таблиці операцій `ol_txrx` | замість нього в старому шляху є `tx_non_std` з `OL_TX_SPEC_RAW` (сирий 802.11 через HTT) і `txrx_mgmt_send_ext` (mgmt через HTT) |
| Облік монітор-vdev (`pdev->monitor_vdev`) | є | |

У самому патчі NP3 є правки `ol_txrx.c`, `ol_tx_desc.c`, `ol_txrx_flow_control.c` (глобальний mgmt-пул, вимкнення «mgmt через WMI»).
На WCN7750 ці файли не компілюються, тобто це залишок реалізації під старий шлях даних — той самий, що на годиннику.
Отже, схема задумувалась і під `ol_txrx`.

## Висновок

- **Management-кадри (deauth, probe, auth, beacon):** перенесення реалістичне. Усі потрібні виклики WMI є; робота — адаптувати HDD/WMA-частину патча до API 2.0.9 і до `ol_txrx`.
- **Data-кадри (EAPOL, сирі дані):** шлях `cdp_tx_send_exc` доведеться замінити на `tx_non_std`/`OL_TX_SPEC_RAW` або HTT mgmt-шлях. Це окрема робота з невідомим результатом.
- **Головна невідома — прошивка 3.4.1.1.233.0.** Чи дозволить вона другий vdev поруч із монітором і чи передасть кадр із довільною адресою джерела, з коду хоста не видно. У відкритих джерелах підтвердженої ін'єкції на WCN3990 з qcacld-3.0 немає; є лише повідомлення про монітор на прийом.
- **Обмеження заліза:** лише 2,4 ГГц.

Порядок перевірки після root: монітор стоковим драйвером → монітор нашою базовою збіркою → mgmt-ін'єкція через допоміжний vdev (deauth на власний клієнт, підтвердження `tx_compl`) → data-кадри.

Джерела щодо стану питання:
[ath10k: monitor/injection на wcn3990](https://lists.infradead.org/pipermail/ath10k/2024-August/016001.html),
[kimocoder/qualcomm_android_monitor_mode](https://www.github.com/kimocoder/qualcomm_android_monitor_mode),
[NetHunter-ядро Pixel 4a (монітор є, ін'єкції немає)](https://forum.xda-developers.com/t/kernel-nethunter-for-pixel-4a-sunfish-android-12-android-13.4464651/post-87646053).
