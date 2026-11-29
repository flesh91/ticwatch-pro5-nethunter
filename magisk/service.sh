#!/system/bin/sh
# TicWatch Pro 5 inject module - boot behavior.
#
# The inject qca_cld3_wlan driver is UNSTABLE if left loaded during normal use:
# a watch constantly suspends and resumes Wi-Fi (WOW wakeups), and the modified
# driver occasionally crashes its firmware on those transitions, which drops
# Wi-Fi and sometimes reboots the watch. The stock driver handles this fine.
#
# So this module no longer swaps the driver on boot. The stable stock driver
# stays loaded for daily use, and the inject driver is loaded ON DEMAND, only
# for a monitor session, by nh-wlan (see nethunter/nh-wlan):
#   nh-wlan monitor [channel]   # swap to inject + enter monitor mode
#   nh-wlan managed             # swap back to the stock driver + restore Wi-Fi
#
# The module still ships qca_cld3_wlan.ko (the inject build) for nh-wlan to use,
# plus hci_vhci.ko for Bluetooth in the chroot (see nethunter/nh-bt).
MODDIR=${0%/*}
LOG="$MODDIR/swap.log"
echo "=== $(date) boot: inject NOT loaded on boot (stock kept for stability) ===" >> "$LOG"

# Bluetooth for the Kali chroot: hci_vhci gives bluebinder a virtual controller
# (/dev/vhci) to bridge the Android Bluetooth HAL into. It is passive until opened,
# so it is safe to load on boot; nh-bt / the NetHunter Bluetooth Arsenal use it.
if [ -f "$MODDIR/hci_vhci.ko" ] && ! lsmod | grep -q '^hci_vhci'; then
  insmod "$MODDIR/hci_vhci.ko" && echo "boot: hci_vhci loaded" >> "$LOG" || echo "boot: hci_vhci insmod FAILED" >> "$LOG"
fi
exit 0
