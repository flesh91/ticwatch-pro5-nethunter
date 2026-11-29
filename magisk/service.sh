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
# The module still ships qca_cld3_wlan.ko (the inject build) for nh-wlan to use.
MODDIR=${0%/*}
LOG="$MODDIR/swap.log"
echo "=== $(date) boot: inject NOT loaded on boot (stock kept for stability) ===" >> "$LOG"
exit 0
