#!/bin/bash
# Вносить ін'єкцію кадрів у дерево драйвера (csbuild/wlan/qcacld-3.0). Ідемпотентно.
#   bash wlan-inject/apply.sh            # застосувати
#   bash wlan-inject/apply.sh revert     # прибрати (git тут немає, тому — з .orig-копій)
set -eu
REPO="$(cd "$(dirname "$0")/.." && pwd)"
Q="$REPO/csbuild/wlan/qcacld-3.0"
SRC="$REPO/wlan-inject"
MGMT="$Q/core/wma/src/wma_mgmt.c"
MAIN="$Q/core/wma/src/wma_main.c"
API="$Q/core/wma/inc/wma_api.h"
HDDMAIN="$Q/core/hdd/src/wlan_hdd_main.c"
KB="$Q/Kbuild"
MARK="/* NH-INJECT */"

backup() { [ -f "$1.inj-orig" ] || cp "$1" "$1.inj-orig"; }

if [ "${1:-apply}" = revert ]; then
	for f in "$MGMT" "$MAIN" "$API" "$HDDMAIN" "$KB"; do
		[ -f "$f.inj-orig" ] && mv "$f.inj-orig" "$f" && echo "revert $f"
	done
	[ -f "/core/hdd/src/wlan_hdd_tx_rx.c.inj-orig" ] && mv "/core/hdd/src/wlan_hdd_tx_rx.c.inj-orig" "/core/hdd/src/wlan_hdd_tx_rx.c"
	rm -f "$Q/core/wma/src/wma_injection.c" \
	      "$Q/core/hdd/src/wlan_hdd_inject.c" \
	      "$Q/core/hdd/inc/wlan_hdd_inject.h"
	echo "знято."
	exit 0
fi

# 1. нові файли
cp "$SRC/wma_injection.c"   "$Q/core/wma/src/wma_injection.c"
cp "$SRC/wlan_hdd_inject.c" "$Q/core/hdd/src/wlan_hdd_inject.c"
cp "$SRC/wlan_hdd_inject.h" "$Q/core/hdd/inc/wlan_hdd_inject.h"

# 2. wma_api.h — декларації
if ! grep -q "$MARK" "$API"; then
	backup "$API"
	cat >> "$API" <<EOF

$MARK
#define WMA_MGMT_TX_INJECTION_DESC_ID 0xffff
#ifdef FEATURE_FRAME_INJECTION_SUPPORT
void wma_injection_init(void *wma);
void wma_injection_deinit(void *wma);
QDF_STATUS wma_injection_tx(qdf_nbuf_t nbuf, uint8_t monitor_vdev_id);
QDF_STATUS wma_injection_channel_change_begin(uint8_t monitor_vdev_id,
					      uint32_t chanfreq);
void wma_injection_channel_change_end(void);
bool wma_injection_complete(void *wma_handle, uint16_t desc_id,
			    uint32_t status);
bool wma_injection_dp_complete(void *wma_handle, qdf_nbuf_t nbuf,
			       int32_t status);
void wma_injection_pre_stop_cleanup(void);
#endif
EOF
fi

# 3. wma_mgmt.c — хук завершення
if ! grep -q "$MARK" "$MGMT"; then
	backup "$MGMT"
	perl -0pi -e 's/(static int wma_process_mgmt_tx_completion\(tp_wma_handle wma_handle,\s*\n\s*uint32_t desc_id, uint32_t status\)\s*\n\{)/$1\n#ifdef FEATURE_FRAME_INJECTION_SUPPORT \/* NH-INJECT *\/\n\tif (wma_injection_complete(wma_handle, desc_id, status))\n\t\treturn 0;\n#endif/' "$MGMT"
fi

# 4. wma_main.c — init у wma_open (перед return success), deinit на початку wma_close
if ! grep -q "$MARK" "$MAIN"; then
	backup "$MAIN"
	# init: одразу після рядка "wma_handle->interfaces = ..." не завжди є; ставимо в кінці wma_open
	perl -0pi -e 's/(QDF_STATUS wma_open\(struct wlan_objmgr_psoc \*psoc,)/#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n#include "wma_api.h" \/* NH-INJECT *\/\n#endif\n$1/' "$MAIN"
	# deinit на початку wma_close
	perl -0pi -e 's/(QDF_STATUS wma_close\(void\)\s*\n\{\s*\n)/$1#ifdef FEATURE_FRAME_INJECTION_SUPPORT \/* NH-INJECT *\/\n\t{ tp_wma_handle _w = cds_get_context(QDF_MODULE_ID_WMA); if (_w) wma_injection_deinit(_w); }\n#endif\n/' "$MAIN"
	# init наприкінці wma_start success
	perl -0pi -e 's/(QDF_STATUS wma_start\(void\)\s*\n\{)/$1\n#ifdef FEATURE_FRAME_INJECTION_SUPPORT \/* NH-INJECT init goes before the final return via helper *\/\n#endif/' "$MAIN"
fi

# init виклик: найнадійніше — наприкінці wma_start перед "return qdf_status;". Робимо точково.
if ! grep -q 'wma_injection_init' "$MAIN"; then
	perl -0pi -e 's/(\n\treturn qdf_status;\n\}\n)(\/\*\*\n \* wma_stop)/\n#ifdef FEATURE_FRAME_INJECTION_SUPPORT \/* NH-INJECT *\/\n\twma_injection_init(wma_handle);\n#endif\n\treturn qdf_status;\n}\n$2/s' "$MAIN" || true
fi

# 5. wlan_hdd_main.c — include + .ndo_start_xmit на монітор
if ! grep -q "$MARK" "$HDDMAIN"; then
	backup "$HDDMAIN"
	perl -0pi -e 's/(static const struct net_device_ops wlan_mon_drv_ops = \{\n\t.ndo_open = hdd_mon_open,)/#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n#include "wlan_hdd_inject.h" \/* NH-INJECT *\/\n#endif\n$1\n#ifdef FEATURE_FRAME_INJECTION_SUPPORT\n\t.ndo_start_xmit = hdd_mon_hard_start_xmit, \/* NH-INJECT *\/\n#endif/' "$HDDMAIN"
fi

# 6. Kbuild — об'єкти + прапор
if ! grep -q "$MARK" "$KB"; then
	backup "$KB"
	perl -0pi -e 's/(WMA_OBJS :=\t\$\(WMA_SRC_DIR\)\/wma_main.o \\)/$1\n\t\t\$(WMA_SRC_DIR)\/wma_injection.o \\ #NH-INJECT/' "$KB"
	perl -0pi -e 's/(HDD_OBJS := \t\$\(HDD_SRC_DIR\)\/wlan_hdd_assoc.o \\)/$1\n\t\t\$(HDD_SRC_DIR)\/wlan_hdd_inject.o \\ #NH-INJECT/' "$KB"
	cat >> "$KB" <<EOF

# NH-INJECT
ifeq (\$(CONFIG_FEATURE_FRAME_INJECTION_SUPPORT), y)
ccflags-y += -DFEATURE_FRAME_INJECTION_SUPPORT
CONFIG_FEATURE_MONITOR_MODE_SUPPORT := y
endif
EOF
fi

echo "застосовано. Нові об'єкти: wma_injection.o, wlan_hdd_inject.o"
grep -c 'NH-INJECT' "$MGMT" "$MAIN" "$API" "$HDDMAIN" "$KB"

# 7. wlan_hdd_tx_rx.c — гілка ін'єкції у звичайний шлях передачі (con_mode=4 лишає wlan0 звичайні ops)
TXRX="$Q/core/hdd/src/wlan_hdd_tx_rx.c"
if ! grep -q 'NH-INJECT-XMIT' "$TXRX"; then
	backup "$TXRX"
	L=$(grep -nm1 '^#include' "$TXRX" | cut -d: -f1)
	perl -pi -e "print '#ifdef FEATURE_FRAME_INJECTION_SUPPORT'.\"\n\".'#include \"wlan_hdd_inject.h\"'.\"\n\".'#include <linux/if_arp.h>'.\"\n\".'#endif'.\"\n\" if \$. == $L" "$TXRX"
	perl -0pi -e 's/(netdev_tx_t hdd_hard_start_xmit\(struct sk_buff \*skb, struct net_device \*net_dev\)\n\{\n)/$1#ifdef FEATURE_FRAME_INJECTION_SUPPORT \/* NH-INJECT-XMIT *\/\n\tif (net_dev->type == ARPHRD_IEEE80211_RADIOTAP)\n\t\treturn hdd_mon_hard_start_xmit(skb, net_dev);\n#endif\n/' "$TXRX"
fi

# 8. wlan_hdd_main.c — увімкнути передачу netdev у монітор-режимі (інакше ядро не кличе ndo_start_xmit)
if ! grep -q 'NH-INJECT-TXON' "$HDDMAIN"; then
	perl -0pi -e 's/(\tif \(!ret\) \{\n\t\tparam.policy = BBM_DRIVER_MODE_POLICY;\n\t\tparam.policy_info.driver_mode = QDF_GLOBAL_MONITOR_MODE;)/#ifdef FEATURE_FRAME_INJECTION_SUPPORT \/* NH-INJECT-TXON *\/\n\tif (!ret) {\n\t\tnetif_carrier_on(dev);\n\t\tnetif_tx_start_all_queues(dev);\n\t}\n#endif\n$1/' "$HDDMAIN"
fi

# 9. wlan_hdd_main.c — очистити прихований vdev на зупинці монітора (поки WMI живий); інакше firmware assert
if ! grep -q 'NH-INJECT-CLEANUP' "$HDDMAIN"; then
	perl -0pi -e 's/(\tcase QDF_MONITOR_MODE:\n\t\tif \(wlan_hdd_is_session_type_monitor\(adapter->device_mode\) &&\n\t\t    adapter->vdev &&)/\tcase QDF_MONITOR_MODE:\n#ifdef FEATURE_FRAME_INJECTION_SUPPORT \/* NH-INJECT-CLEANUP *\/\n\t\twma_injection_pre_stop_cleanup();\n#endif\n\t\tif (wlan_hdd_is_session_type_monitor(adapter->device_mode) \&\&\n\t\t    adapter->vdev \&\&/' "$HDDMAIN"
fi
