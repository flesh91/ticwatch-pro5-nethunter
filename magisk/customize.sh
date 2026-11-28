SKIPUNZIP=0
ui_print "- TicWatch Pro 5 Wi-Fi monitor + inject (flesh91)"
DEV=$(getprop ro.product.device)
ui_print "- Пристрій: $DEV"
case "$DEV" in
  dace|monaco) ;;
  *) abort "! Лише для TicWatch Pro 5 (dace/monaco). Переривання." ;;
esac
[ -f "$MODPATH/qca_cld3_wlan.ko" ] || abort "! У модулі немає qca_cld3_wlan.ko"
ui_print "- Драйвер підміниться автоматично після перезавантаження"
ui_print "- Лог підміни: /data/adb/modules/ticwatch_inject/swap.log"
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
