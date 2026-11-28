# Перенесення ін'єкції кадрів на драйвер годинника (qcacld-3.0 2.0.9.22D, Adrastea/ol_txrx)

Джерело: `nethunter-metroid/wlan-inject/patches/0001` (Loukious, WCN7750, dp/wifi3.0).
Ціль: `csbuild/wlan/qcacld-3.0` на годиннику. Усі згадані нижче API перевірено в дереві годинника.

## Архітектура з патча NP3

Вхід `hdd_hard_start_xmit` на монітор-netdev → `hdd_monitor_mode_tx_inject` → `wma_injection_tx(nbuf, mon_vdev_id)`.
`wma_injection_tx` має дві гілки:
- `direct_dp=false` (керуючі кадри) → `wmi_mgmt_unified_cmd_send(wmi_handle, &params)`;
- `direct_dp=true` (дані) → `cdp_tx_send_exc(soc, vdev_id, nbuf, &tx_exc)` з `is_tx_sniffer=1`, `tx_encap_type=raw`.

Передача йде від імені **прихованого допоміжного vdev** (`wma_injection_helper`: vdev_id/peer_id), бо прошивка
відкидає tx із монітор-vdev.

## Що лягає на годинник як є

| Елемент NP3 | На годиннику | Дія |
|---|---|---|
| `wmi_mgmt_unified_cmd_send` (mgmt) | є (`core/wma/src/wma_mgmt.c`) | **переносимо напряму** — головний шлях deauth/probe/auth/beacon |
| Створення/підняття helper-vdev (`wmi_unified_*_send`) | є | переносимо, звіривши сигнатури 2.0.9 |
| Вхід `hdd_monitor_mode_tx_inject` + `ndo_start_xmit` на `wlan_mon_drv_ops` | `wlan_mon_drv_ops` без tx (рядок 6102 `wlan_hdd_main.c`) | додаємо `.ndo_start_xmit` |
| Облік desc/слотів, reaper, channel-change | не залежить від шляху даних | переносимо |

## Що треба замінити (тракт даних ol_txrx ≠ dp/wifi3.0)

- `cdp_tx_send_exc` на годиннику **не реалізовано** в `ol_txrx` (таблиця `cdp_ol_ops` має `.tx.tx=ol_tx_data` і
  `.txrx_mgmt_send_ext=ol_txrx_mgmt_send_ext`, рядок 6322, але не `tx_send_exc`).
- Заміна для сирих/EAPOL-кадрів: `ol_txrx_mgmt_send_ext` (mgmt через HTT) або `tx_non_std` з `OL_TX_SPEC_RAW`
  (обидва є в `core/dp/txrx/ol_txrx.c`). Це окрема гілка `direct_dp` під Adrastea.
- Файли патча `dp/wifi3.0/*`, `dp_mon*.c`, `dp_be_tx.c`, `dp_rx_err.c` — не стосуються годинника, відкидаємо.

## Порядок (від найнадійнішого)

1. **Лише mgmt-ін'єкція** під прапором `FEATURE_FRAME_INJECTION_SUPPORT`: helper-vdev + `wmi_mgmt_unified_cmd_send`,
   вхід із монітора лише для кадрів типу management. Зібрати, підмінити модуль (swaptest), deauth на власного
   клієнта у власній мережі, підтвердження `tx_compl`. Передачі даних поки немає.
2. Якщо mgmt працює — додати data-гілку через `ol_txrx_mgmt_send_ext`/`tx_non_std` RAW, тест EAPOL.

## Головна невідома

Прошивка `WLAN.HL.3.4.1.c1-00233`: чи дозволить другий (допоміжний) vdev поряд із монітором і чи передасть
кадр із довільною адресою джерела. З коду хоста не видно; покаже лише крок 1 на годиннику.

## Межі (незмінні для цього проєкту)

Передачі лише у власній мережі користувача. Нічого не передавати в чужі мережі.

## Перевірка API в дереві годинника (2026-11-28)

Усі виклики, потрібні для mgmt-ін'єкції і допоміжного vdev, у `csbuild/wlan/` ПРИСУТНІ:
- mgmt-передача: `wmi_mgmt_unified_cmd_send`, `ol_txrx_mgmt_send_ext`;
- створення vdev: `wmi_unified_vdev_{create,set_param,start,up,down,stop,delete}_send`,
  `wmi_unified_peer_{create,delete}_send`, `cdp_vdev_attach`, `cdp_peer_create`, `cdp_flow_pool_map`;
- сирі дані (заміна `cdp_tx_send_exc`): `tx_non_std` + `OL_TX_SPEC_RAW`.

Відсутнє (WCN7750-специфічне, не потрібне): `cdp_tx_send_exc` у ol_txrx, `wmi_desc_pool`.

Висновок: перенесення mgmt-ін'єкції обмежене лише адаптацією сигнатур 5.2.1→2.0.9 і логікою, а не
відсутністю API. Референсний доданий код витягнуто у `wlan-inject/ref/*.added.c` як основу адаптації.

Лишається написати код під 2.0.9 (helper-vdev + mgmt-гілка + вхід із монітора), зібрати профілем `wear`
з прапором `FEATURE_FRAME_INJECTION_SUPPORT`, підмінити модуль (`swaptest.sh`) і перевірити deauth на
власному клієнті у власній мережі.
