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
| 5 | **Bluetooth for Kali** (BlueZ / Bluetooth Arsenal on the built-in controller) | ✅ discovery works (bluetoothctl, btmgmt), see below |

2.4 GHz only (`BandCapability=1` in the stock firmware).

## Watch apps

The NetHunter app, the NetHunter terminal and a matching watch face, adapted for the round screen.
Each has its own repository with the APK in Releases:

| App | Repository | What it adds |
|---|---|---|
| Watch face | [NetHunter-WatchFace](https://github.com/flesh91/NetHunter-WatchFace) | ASCII Kali dragon, dot-matrix clock, Kali prompt with heart rate / steps / weather / battery, 6 themes, always-on mode |
| Terminal | [NetHunter-Terminal-Wear](https://github.com/flesh91/NetHunter-Terminal-Wear) | text area fitted to the circle, key rows above and below it, crown scrolling, Wear-style lists |
| NetHunter app | [NetHunter-App-Wear](https://github.com/flesh91/NetHunter-App-Wear) | top-down section menu, crown scrolling, layouts fitted to the circle, the watch face's always-on mode while the app is open |

![Watch face, terminal and the NetHunter app on the TicWatch Pro 5](docs/images/watch-apps.png)

## How it works

- A custom `qcacld-3.0` build (`wear` profile, equivalent to stock by symbol CRCs) with an injection patch (`wlan-inject/`, applied by `apply.sh`).
- Mgmt-frame injection: a hidden AP vdev + transmit via `wmi_mgmt_unified_cmd_send`, with heavy work moved to a workqueue (because `ndo_start_xmit` runs in atomic context).
- The inject driver is unstable if left loaded during normal use: a watch constantly suspends and resumes Wi-Fi (WOW wakeups), and the modified driver occasionally crashes its firmware on those transitions, which drops Wi-Fi and sometimes reboots the watch. So the stable stock `qca_cld3_wlan` stays loaded, and `nh-wlan` swaps the injection build in on demand for a monitor session (`rmmod` → `insmod`) and back out afterwards. The stock kernel is untouched.
- The module also ships the NetHunter boot animation (the Wear OS variant from `kali-nethunter-installer`, re-rendered to 466×466 for the round screen). Magisk overlays it on `/system/media/bootanimation.zip`, so removing the module restores the stock one.

## Bluetooth (BlueZ in the chroot)

The Bluetooth controller sits inside the Slate co-processor, and only the Android Bluetooth HAL knows how to power it up, so the UART cannot simply be attached to the kernel. Instead:

- `hci_vhci.ko` (built for the stock kernel like the Wi-Fi driver, `build/build-vhci.sh`) gives a virtual controller, `/dev/vhci`. The module loads it on boot; it is passive until opened.
- `bluebinder` ([mer-hybris](https://github.com/mer-hybris/bluebinder), built for the armhf chroot by `build/build-bluebinder.sh`) opens the HAL over hwbinder and bridges its HCI traffic into `/dev/vhci`. BlueZ then sees `hci0` with the watch's real address (Qualcomm, Bluetooth 5.3).
- `nh-bt on` turns Android Bluetooth off, starts bluebinder and powers `hci0` up with BR/EDR + LE; `nh-bt off` stops it and gives Bluetooth back to Android; `nh-bt status`. The NetHunter app's **Bluetooth Arsenal** (Bluebinder Start/Stop) works the same way.

While Linux has Bluetooth, the watch is not connected to the phone. Use `bluetoothctl` or `btmgmt find` for scanning: the kernel uses Bluetooth 5 extended scanning, after which the controller rejects the legacy commands of `hcitool lescan`.

## Install

> TicWatch Pro 5 (`dace`) only. Requires an unlocked bootloader and Magisk (root). Unlocking wipes data — see [docs/root.uk.md](docs/root.uk.md).

1. Grab `ticwatch-inject-vX.Y.zip` from [Releases](../../releases).
2. Install it as a regular Magisk module: `magisk --install-module ticwatch-inject-vX.Y.zip` (or Magisk app → Modules → Install from storage).
3. **Reboot** the watch. The stable stock driver stays loaded for daily use.
4. Load the inject driver only for a capture session: `nh-wlan monitor [channel]` swaps it in and enters monitor mode; `nh-wlan managed` swaps the stock driver back and restores Wi-Fi. `nh-wlan status` shows which driver is loaded.
5. For Bluetooth in Kali: run `nethunter/setup-nethunter-apps.sh` once (installs `nh-bt` and bluebinder into the chroot), then `nh-bt on` / `nh-bt off`.

To disable — turn off/remove the module in Magisk and reboot: only the stock driver remains.

## Build from source

The driver and module build without the watch (Docker required). Sources and steps — [docs/stage2-build.uk.md](docs/stage2-build.uk.md); the injection patch — `wlan-inject/apply.sh`; Bluetooth: `build/build-vhci.sh` and `build/build-bluebinder.sh`; module packaging — `build/make-magisk-zip.sh`.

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
