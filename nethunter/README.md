# NetHunter userland on the TicWatch Pro 5

**English** | [Ukrainian](README.ua.md)

Scripts to bring up the Kali NetHunter userland (Kali chroot + NetHunter app / terminal / store) on top of the monitor+injection driver from this repo. The driver is a Magisk module (see the repo root); this directory is the layer above it.

## What is here
- `install-chroot.sh` - extract a Kali rootfs into `/data/local/nhsystem/kali-arm64`.
- `setup-nethunter-apps.sh` - grant root to the NetHunter apps, provide `busybox_nh` in `/system/bin` (a Magisk module), deploy `nh-wlan` and `nh-bt`, patch the monitor Custom Commands, install the wifite narrow list and bluebinder into the chroot.
- `nh-wlan` - monitor on/off for this chip via the qcacld `con_mode` switch.
- `nh-bt` - hand the built-in Bluetooth to BlueZ in the chroot (`nh-bt on`) and back to Android (`nh-bt off`), via bluebinder and `hci_vhci`.
- `wifite-narrow/` - a two-line target list for wifite on the narrow watch terminal (installed as `/usr/local/sbin/wifite` in the chroot; the wifite package is untouched).
- `bootkali.sh` - enter the chroot from a plain root shell (mounts proc/sys/dev, works on SELinux Enforcing).

## Prerequisites
- The injection Magisk module from this repo installed (so `qca_cld3_wlan` is the inject build).
- Root (Magisk), adb over Wi-Fi.

## Setup
1. Install the NetHunter apps. For the round screen, use the watch builds:
   [NetHunter-App-Wear](https://github.com/flesh91/NetHunter-App-Wear/releases) (`com.offsec.nethunter`) and
   [NetHunter-Terminal-Wear](https://github.com/flesh91/NetHunter-Terminal-Wear/releases) (`com.offsec.nhterm`);
   the NetHunter Store (`com.offsec.nethunter.store`) comes from `store.nethunter.com/repo/`. They include
   `armeabi-v7a`, so they run on the 32-bit userland. The watch builds are signed with a different key than the
   Store builds, so uninstall a Store build of the same app first.
2. Get a Kali rootfs (`kali-nethunter-rootfs-full-armhf.tar.xz` from `kali.download/nethunter-images/current/rootfs/`), push it to `/data/local/tmp/kali-rootfs.tar.xz`, then run `install-chroot.sh`.
3. Run `setup-nethunter-apps.sh`.
4. **Reboot** (the `busybox_nh` Magisk module only applies on boot).

### Why the chroot is named `kali-arm64`
The watch has a 64-bit kernel (aarch64) with COMPAT; the Android userland is 32-bit. In a chroot both armhf and arm64 binaries run. The NetHunter app detects the device as arm64 and looks for `/data/local/nhsystem/kali-arm64`, so that is the folder name even though the rootfs is armhf (its binaries run through COMPAT).

## Use
- **From the NetHunter app** (Custom Commands): "Start wlan0 in monitor mode" runs `nh-wlan monitor 6`, "Stop wlan0 monitor mode" runs `nh-wlan managed`.
- **From the terminal**: `nh-wlan monitor 6`, then enter the chroot and run `airodump-ng wlan0`, `aireplay-ng`, etc. `nh-wlan managed` restores Wi-Fi.
- Plain chroot shell without the app: `sh bootkali.sh`.
- **Bluetooth**: `nh-bt on`, then in the chroot `bluetoothctl` (after `service dbus start; bluetoothd &`) or `btmgmt find`. `nh-bt off` reconnects the watch to the phone. In the app, Bluetooth Arsenal → Bluebinder Start/Stop does the same.

## Notes and limits
- Monitor mode here is **global** (`con_mode=4`): Wi-Fi drops while monitoring, so drive it from the on-device terminal (adb over Wi-Fi drops too). `nh-wlan managed` brings Wi-Fi back.
- **2.4 GHz only** (hardware limit; see the repo root README).
- The Store builds of the NetHunter app and terminal are laid out for phones, so on the round screen some controls sit under the bezel. The watch builds above fix that.

## Authorized use only
Transmit and capture only on networks you own or have explicit written permission to test.
