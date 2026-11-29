SKIPUNZIP=0
ui_print "- TicWatch Pro 5 Wi-Fi monitor + inject (flesh91)"
DEV=$(getprop ro.product.device)
ui_print "- Device: $DEV"
case "$DEV" in
  dace|monaco) ;;
  *) abort "! TicWatch Pro 5 only (dace/monaco). Aborting." ;;
esac
[ -f "$MODPATH/qca_cld3_wlan.ko" ] || abort "! qca_cld3_wlan.ko is missing from the module"
ui_print "- Stock driver stays for daily use (stable)"
ui_print "- Load inject on demand: nh-wlan monitor [ch] / nh-wlan managed"
ui_print "- Swap log: /data/adb/modules/ticwatch_inject/swap.log"
ui_print "- NetHunter boot animation (466x466, round) replaces the stock one"
ui_print "- Bluetooth for Kali: hci_vhci loads on boot; nh-bt on/off (needs setup-nethunter-apps.sh)"
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
[ -f "$MODPATH/bluebinder/bluebinder" ] && set_perm "$MODPATH/bluebinder/bluebinder" 0 0 0755
