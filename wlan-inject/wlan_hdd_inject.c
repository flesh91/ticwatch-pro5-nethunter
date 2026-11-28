/*
 * Точка входу ін'єкції з монітор-netdev для qcacld-3.0 2.0.9.22D.
 * ndo_start_xmit монітора: зняти radiotap, пропустити лише management-кадри,
 * віддати у wma_injection_tx. Передачі лише у власній мережі користувача.
 */
#ifdef FEATURE_FRAME_INJECTION_SUPPORT
#include <linux/skbuff.h>
#include <linux/ieee80211.h>
#include <linux/netdevice.h>
#include <asm/unaligned.h>
#include <net/ieee80211_radiotap.h>
#include "wlan_hdd_main.h"
#include "wlan_hdd_inject.h"
#include "wma_api.h"
#include "qdf_nbuf.h"

#define HDD_INJ_FCS_LEN 4

static bool hdd_inj_radiotap_flags(const struct sk_buff *skb, uint16_t rtap_len,
				   uint8_t *flags)
{
	const struct ieee80211_radiotap_header *rtap;
	uint32_t present, first_present;
	unsigned int offset;

	*flags = 0;
	if (rtap_len < sizeof(*rtap) || rtap_len > skb->len)
		return false;
	rtap = (const struct ieee80211_radiotap_header *)skb->data;
	first_present = le32_to_cpu(rtap->it_present);
	present = first_present;
	offset = sizeof(*rtap);
	while (present & BIT(IEEE80211_RADIOTAP_EXT)) {
		if (offset + sizeof(uint32_t) > rtap_len)
			return false;
		present = get_unaligned_le32(skb->data + offset);
		offset += sizeof(uint32_t);
	}
	if (!(first_present & BIT(IEEE80211_RADIOTAP_FLAGS)))
		return true;
	if (first_present & BIT(IEEE80211_RADIOTAP_TSFT)) {
		offset = ALIGN(offset, 8);
		if (offset + sizeof(uint64_t) > rtap_len)
			return false;
		offset += sizeof(uint64_t);
	}
	if (offset + sizeof(uint8_t) > rtap_len)
		return false;
	*flags = skb->data[offset];
	return true;
}

static bool hdd_inj_strip_radiotap(struct sk_buff *skb)
{
	const struct ieee80211_radiotap_header *rtap;
	uint16_t rtap_len;
	uint8_t rtap_flags;

	if (skb->len < sizeof(*rtap))
		return true;
	rtap = (const struct ieee80211_radiotap_header *)skb->data;
	if (rtap->it_version != PKTHDR_RADIOTAP_VERSION)
		return true;
	rtap_len = le16_to_cpu(rtap->it_len);
	if (rtap_len < sizeof(*rtap) || rtap_len >= skb->len)
		return false;
	if (!hdd_inj_radiotap_flags(skb, rtap_len, &rtap_flags))
		return false;
	skb_pull(skb, rtap_len);
	if (rtap_flags & IEEE80211_RADIOTAP_F_FCS) {
		if (skb->len <= HDD_INJ_FCS_LEN)
			return false;
		skb_trim(skb, skb->len - HDD_INJ_FCS_LEN);
	}
	return true;
}

static bool hdd_inj_frame_is_mgmt(const struct sk_buff *skb)
{
	const struct ieee80211_hdr *hdr;
	unsigned int hdr_len;

	if (skb->len < sizeof(struct ieee80211_hdr_3addr))
		return false;
	hdr = (const struct ieee80211_hdr *)skb->data;
	hdr_len = ieee80211_hdrlen(hdr->frame_control);
	if (hdr_len < sizeof(struct ieee80211_hdr_3addr) || skb->len < hdr_len)
		return false;
	return ieee80211_is_mgmt(hdr->frame_control);
}

netdev_tx_t hdd_mon_hard_start_xmit(struct sk_buff *skb,
				    struct net_device *dev)
{
	struct hdd_adapter *adapter = WLAN_HDD_GET_PRIV_PTR(dev);
	QDF_STATUS status;

	hdd_err("inject: mon_xmit entered: dev=%s type=%u len=%u",
		dev ? dev->name : "?", dev ? dev->type : 0,
		skb ? skb->len : 0);
	if (!adapter) {
		hdd_err("inject: mon_xmit: no adapter");
		kfree_skb(skb);
		return NETDEV_TX_OK;
	}
	if (!hdd_inj_strip_radiotap(skb)) {
		kfree_skb(skb);
		return NETDEV_TX_OK;
	}
	/* Лише management-кадри: data-тракт на ol_txrx поки не реалізовано. */
	if (!hdd_inj_frame_is_mgmt(skb)) {
		hdd_err("inject: mon_xmit: not mgmt (len=%u fc=0x%02x%02x)",
			skb->len, skb->len > 1 ? skb->data[1] : 0,
			skb->len > 0 ? skb->data[0] : 0);
		kfree_skb(skb);
		return NETDEV_TX_OK;
	}
	/* Packet-сокет лишає своє в skb->cb; QDF-шлях читає там прапори. */
	qdf_nbuf_reset_ctxt((qdf_nbuf_t)skb);

	status = wma_injection_tx((qdf_nbuf_t)skb, adapter->vdev_id);
	if (QDF_IS_STATUS_ERROR(status)) {
		kfree_skb(skb);
		return NETDEV_TX_OK;
	}
	netif_trans_update(dev);
	return NETDEV_TX_OK;
}
#endif /* FEATURE_FRAME_INJECTION_SUPPORT */
