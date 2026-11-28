# NetHunter userland on the TicWatch Pro 5

**English** | [Ukrainian](README.ua.md)

Scripts to bring up the Kali NetHunter userland (Kali chroot + NetHunter app / terminal / store) on top of the monitor+injection driver from this repo. The driver is a Magisk module (see the repo root); this directory is the layer above it.

## What is here
- `install-chroot.sh` - extract a Kali rootfs into `/data/local/nhsystem/kali-arm64`.
- `setup-nethunter-apps.sh` - grant root to the NetHunter apps, provide `busybox_nh` in `/system/bin` (a Magisk module), deploy `nh-wlan`, patch the monitor Custom Commands.
- `nh-wlan` - monitor on/off for this chip via the qcacld `con_mode` switch.
- `bootkali.sh` - enter the chroot from a plain root shell (mounts proc/sys/dev, works on SELinux Enforcing).

## Prerequisites
- The injection Magisk module from this repo installed (so `qca_cld3_wlan` is the inject build).
- Root (Magisk), adb over Wi-Fi.

## Setup
1. Install the NetHunter apps (APKs from `store.nethunter.com/repo/`):
   `com.offsec.nethunter`, `com.offsec.nhterm`, `com.offsec.nethunter.store`. They include `armeabi-v7a`, so they run on the 32-bit userland.
2. Get a Kali rootfs (`kali-nethunter-rootfs-full-armhf.tar.xz` from `kali.download/nethunter-images/current/rootfs/`), push it to `/data/local/tmp/kali-rootfs.tar.xz`, then run `install-chroot.sh`.
3. Run `setup-nethunter-apps.sh`.
4. **Reboot** (the `busybox_nh` Magisk module only applies on boot).

### Why the chroot is named `kali-arm64`
The watch has a 64-bit kernel (aarch64) with COMPAT; the Android userland is 32-bit. In a chroot both armhf and arm64 binaries run. The NetHunter app detects the device as arm64 and looks for `/data/local/nhsystem/kali-arm64`, so that is the folder name even though the rootfs is armhf (its binaries run through COMPAT).

## Use
- **From the NetHunter app** (Custom Commands): "Start wlan0 in monitor mode" runs `nh-wlan monitor 6`, "Stop wlan0 monitor mode" runs `nh-wlan managed`.
- **From the terminal**: `nh-wlan monitor 6`, then enter the chroot and run `airodump-ng wlan0`, `aireplay-ng`, etc. `nh-wlan managed` restores Wi-Fi.
- Plain chroot shell without the app: `sh bootkali.sh`.

## Notes and limits
- Monitor mode here is **global** (`con_mode=4`): Wi-Fi drops while monitoring, so drive it from the on-device terminal (adb over Wi-Fi drops too). `nh-wlan managed` brings Wi-Fi back.
- **2.4 GHz only** (hardware limit; see the repo root README).
- The NetHunter app UI is laid out for phones, so on the round screen some controls sit under the bezel. The terminal is the reliable interface.

## Authorized use only
Transmit and capture only on networks you own or have explicit written permission to test.
