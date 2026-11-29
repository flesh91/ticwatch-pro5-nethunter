# ticwatch-pro5-nethunter

**English** | [Ukrainian](README.ua.md)

Kali NetHunter on the Mobvoi **TicWatch Pro 5** (`dace`, Snapdragon W5+ Gen 1 / SW5100, `monaco` platform):
**Wi-Fi monitor mode and 802.11 management-frame injection** on the built-in adapter (WCN3990 / Adrastea, qcacld-3.0 2.0.9.22D).
Via a **Magisk module**, no custom kernel: the stock kernel stays, only the Wi-Fi driver module is swapped.

A continuation of the work for the Nothing Phone (3), where the same approach already delivered monitor mode and injection.

## Status

| Stage | What | State |
|---|---|---|
| 1 | On-device recon: kernel/KMI, ABI, bootloader, wlan module, firmware, bands | ✅ — [report](docs/stage1-recon.uk.md) |
| 2a | Build qcacld-3.0 2.0.9.22D equivalent to stock (Kbuild, `wear` profile) | ✅ replaces stock with no reboot — [report](docs/stage2-build.uk.md) |
| 2b | Data cable, unlock, root (Magisk), monitor mode | ✅ monitor works (944 frames in 15 s) — [root](docs/root.uk.md), [monitor](docs/monitor.uk.md) |
| 2c | **Mgmt-frame injection** on Adrastea | ✅ **works, confirmed over the air** (48/50 deauth frames caught by an independent sniffer) |
| 3 | **Magisk module** ships the inject driver, loaded on demand (stock stays for stability) | ✅ verified on device |
| 4 | **NetHunter userland** (Kali chroot + app/terminal) | ✅ working — see [nethunter/](nethunter/) |

2.4 GHz only (`BandCapability=1` in the stock firmware).

## How it works

- A custom `qcacld-3.0` build (`wear` profile, equivalent to stock by symbol CRCs) with an injection patch (`wlan-inject/`, applied by `apply.sh`).
- Mgmt-frame injection: a hidden AP vdev + transmit via `wmi_mgmt_unified_cmd_send`, with heavy work moved to a workqueue (because `ndo_start_xmit` runs in atomic context).
- The inject driver is unstable if left loaded during normal use: a watch constantly suspends and resumes Wi-Fi (WOW wakeups), and the modified driver occasionally crashes its firmware on those transitions, which drops Wi-Fi and sometimes reboots the watch. So the stable stock `qca_cld3_wlan` stays loaded, and `nh-wlan` swaps the injection build in on demand for a monitor session (`rmmod` → `insmod`) and back out afterwards. The stock kernel is untouched.

## Install

> TicWatch Pro 5 (`dace`) only. Requires an unlocked bootloader and Magisk (root). Unlocking wipes data — see [docs/root.uk.md](docs/root.uk.md).

1. Grab `ticwatch-inject-vX.Y.zip` from [Releases](../../releases).
2. Install it as a regular Magisk module: `magisk --install-module ticwatch-inject-vX.Y.zip` (or Magisk app → Modules → Install from storage).
3. **Reboot** the watch. The stable stock driver stays loaded for daily use.
4. Load the inject driver only for a capture session: `nh-wlan monitor [channel]` swaps it in and enters monitor mode; `nh-wlan managed` swaps the stock driver back and restores Wi-Fi. `nh-wlan status` shows which driver is loaded.

To disable — turn off/remove the module in Magisk and reboot: only the stock driver remains.

## Build from source

The driver and module build without the watch (Docker required). Sources and steps — [docs/stage2-build.uk.md](docs/stage2-build.uk.md); the injection patch — `wlan-inject/apply.sh`; module packaging — `build/make-magisk-zip.sh`.

## Connecting the watch (adb over Wi-Fi)

1. On the watch: Settings → System → About → Versions → tap "Build number" 7 times.
2. Developer options → enable **ADB debugging** and **Wireless debugging**.
3. Watch and computer on the same network:
   ```bash
   adb pair <IP>:<pairing-port> <code>
   adb connect <IP>:<wireless-debugging-port>
   ```

## ⚠️ Authorized use only

This tool transmits 802.11 management frames (including deauth) and is meant for security research and education.
**Transmit and capture only on Wi-Fi networks you own or have explicit written permission to test.**
Injection/deauth on networks you do not own is illegal in most jurisdictions. You are responsible for how you use it.
