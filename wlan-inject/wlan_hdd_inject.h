/* Ін'єкція з монітор-netdev — прототип точки входу. */
#ifndef __WLAN_HDD_INJECT_H
#define __WLAN_HDD_INJECT_H
#ifdef FEATURE_FRAME_INJECTION_SUPPORT
#include <linux/netdevice.h>
netdev_tx_t hdd_mon_hard_start_xmit(struct sk_buff *skb,
				    struct net_device *dev);
#endif
#endif
