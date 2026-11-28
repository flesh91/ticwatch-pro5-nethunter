/*
 * Ін'єкція керуючих кадрів для qcacld-3.0 2.0.9.22D (WCN3990/Adrastea, ol_txrx).
 * Адаптовано з nethunter-metroid/wlan-inject (Loukious, WCN7750) під старий тракт даних:
 * лише management-кадри через wmi_mgmt_unified_cmd_send від прихованого AP-vdev.
 * Тракт даних (cdp_tx_send_exc) тут відсутній — це окрема робота.
 *
 * Збирається у wma, коли визначено FEATURE_FRAME_INJECTION_SUPPORT. Вставляється в Kbuild
 * як окрема одиниця; wma_injection_init/deinit викликаються з wma_open/wma_close,
 * wma_injection_complete — з wma_process_mgmt_tx_completion.
 *
 * Передачі лише у власній мережі користувача.
 */
#ifdef FEATURE_FRAME_INJECTION_SUPPORT
#include "wma.h"
#include "wma_api.h"
#include "wmi_unified_api.h"
#include "cds_api.h"
#include "cdp_txrx_cmn.h"
#include "cdp_txrx_ctrl.h"
#include "cdp_txrx_peer_ops.h"
#include "wlan_objmgr_vdev_obj.h"
#include "wlan_vdev_mlme_api.h"
#include "include/wlan_vdev_mlme.h"
#include "wlan_reg_services_api.h"
#include <linux/skbuff.h>
#include <linux/workqueue.h>
#include <linux/jiffies.h>
#include <linux/spinlock.h>
#include <linux/mutex.h>

#define TWI_DESC_BASE 0xf000
#define TWI_DESC_MASK 0x0fff
#define TWI_SLOTS 64
#define TWI_TIMEOUT (2 * HZ)

struct twi_slot {
	qdf_nbuf_t nbuf;
	uint16_t desc_id;
	unsigned long submitted;
};

struct twi_helper {
	bool created;
	bool wmi_created;
	bool wmi_started;
	bool wmi_up;
	bool fw_peer_created;
	bool dp_attached;
	bool dp_peer_attached;
	uint8_t vdev_id;
	uint8_t monitor_vdev_id;
	uint32_t chanfreq;
	uint8_t mac_addr[QDF_MAC_ADDR_SIZE];
	uint8_t peer_addr[QDF_MAC_ADDR_SIZE];
};

static struct {
	spinlock_t lock;
	struct mutex helper_lock;
	struct twi_slot slots[TWI_SLOTS];
	struct twi_helper helper;
	tp_wma_handle wma;
	uint16_t next_desc;
	uint16_t in_flight;
	bool active;
	/* ndo_start_xmit працює в атомарному контексті (softirq) — там не можна
	 * чекати. Тому кадр лише ставимо в чергу, а створення vdev і передачу
	 * (msleep/mutex/WMI) робить воркер у контексті процесу. */
	struct sk_buff_head txq;
	struct work_struct txwork;
	uint8_t txq_mon_vdev;
} twi;

static void twi_txwork(struct work_struct *work);

static uint16_t twi_next_desc(void)
{
	uint16_t d = TWI_DESC_BASE | (twi.next_desc++ & TWI_DESC_MASK);

	return d ? d : TWI_DESC_BASE;
}

static void twi_destroy_helper(tp_wma_handle wma)
{
	struct twi_helper *h = &twi.helper;
	ol_txrx_soc_handle soc = cds_get_context(QDF_MODULE_ID_SOC);

	smp_store_release(&h->created, false);
	if (!wma || !wma->wmi_handle)
		return;

	if (h->wmi_up) {
		wmi_unified_vdev_down_send(wma->wmi_handle, h->vdev_id);
		h->wmi_up = false;
		msleep(100);
	}
	if (h->fw_peer_created) {
		wmi_unified_peer_delete_send(wma->wmi_handle, h->peer_addr,
					     h->vdev_id);
		h->fw_peer_created = false;
		msleep(150);
	}
	if (h->wmi_started) {
		wmi_unified_vdev_stop_send(wma->wmi_handle, h->vdev_id);
		h->wmi_started = false;
		msleep(150);
	}
	if (h->dp_peer_attached && soc) {
		cdp_peer_delete(soc, h->vdev_id, h->peer_addr, 0);
		h->dp_peer_attached = false;
	}
	if (h->dp_attached && soc) {
		cdp_vdev_detach(soc, h->vdev_id, NULL, NULL);
		h->dp_attached = false;
	}
	if (h->wmi_created) {
		wmi_unified_vdev_delete_send(wma->wmi_handle, h->vdev_id);
		h->wmi_created = false;
		msleep(150);
	}
	wma_info("inject: helper released monitor=%u helper=%u",
		 h->monitor_vdev_id, h->vdev_id);
	qdf_mem_zero(h, sizeof(*h));
}

static QDF_STATUS
twi_ensure_helper(tp_wma_handle wma, uint8_t mon_id, uint32_t chanfreq)
{
	struct vdev_create_params create = {0};
	struct vdev_start_params start = {0};
	struct vdev_up_params up = {0};
	struct vdev_set_params encap = {0};
	struct peer_create_params peer = {0};
	struct cdp_vdev_info vdev_info = {0};
	struct twi_helper *h = &twi.helper;
	struct wlan_objmgr_vdev *mon_vdev;
	struct vdev_mlme_obj *mon_mlme;
	struct wlan_channel *mon_chan;
	ol_txrx_soc_handle soc = cds_get_context(QDF_MODULE_ID_SOC);
	uint8_t *mon_mac;
	uint32_t dfs_region = 0;
	const char *stage = "validate";
	int i, max_id;
	QDF_STATUS status;

	if (smp_load_acquire(&h->created) && h->monitor_vdev_id == mon_id &&
	    h->chanfreq == chanfreq)
		return QDF_STATUS_SUCCESS;
	if (smp_load_acquire(&h->created))
		twi_destroy_helper(wma);

	if (!soc || mon_id >= wma->max_bssid || !wma->interfaces[mon_id].vdev)
		return QDF_STATUS_E_INVAL;
	mon_vdev = wma->interfaces[mon_id].vdev;
	mon_mac = wlan_vdev_mlme_get_macaddr(mon_vdev);
	mon_mlme = wlan_vdev_mlme_get_cmpt_obj(mon_vdev);
	mon_chan = wlan_vdev_mlme_get_des_chan(mon_vdev);
	if (!mon_chan || mon_chan->ch_freq != chanfreq)
		mon_chan = wlan_vdev_mlme_get_bss_chan(mon_vdev);
	if (!mon_mac || !mon_mlme || !mon_chan || mon_chan->ch_freq != chanfreq)
		return QDF_STATUS_E_AGAIN;

	max_id = qdf_min((int)wma->max_bssid - 1, CFG_TGT_NUM_VDEV - 2);
	for (i = max_id; i >= 0; i--)
		if (i != mon_id && !wma->interfaces[i].vdev)
			break;
	if (i < 0)
		return QDF_STATUS_E_RESOURCES;

	h->vdev_id = i;
	h->monitor_vdev_id = mon_id;
	h->chanfreq = chanfreq;
	qdf_mem_copy(h->mac_addr, mon_mac, QDF_MAC_ADDR_SIZE);
	/* Монітор уже має local-біт; робимо окрему локальну адресу. */
	h->mac_addr[0] = (h->mac_addr[0] ^ 0x04) | 0x02;
	h->mac_addr[0] &= ~0x01;
	qdf_mem_copy(h->peer_addr, h->mac_addr, QDF_MAC_ADDR_SIZE);

	stage = "vdev_create";
	create.vdev_id = h->vdev_id;
	create.type = WMI_VDEV_TYPE_AP;
	create.nss_2g = 1;
	create.nss_5g = 1;
	status = wmi_unified_vdev_create_send(wma->wmi_handle, h->mac_addr,
					      &create);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;
	h->wmi_created = true;
	msleep(50);

	stage = "dp_vdev_attach";
	vdev_info.vdev_mac_addr = h->mac_addr;
	vdev_info.vdev_id = h->vdev_id;
	vdev_info.vdev_stats_id = h->vdev_id;
	vdev_info.op_mode = wlan_op_mode_ap;
	vdev_info.subtype = wlan_op_subtype_none;
	status = cdp_vdev_attach(soc, wlan_objmgr_pdev_get_pdev_id(wma->pdev),
				 &vdev_info);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;
	h->dp_attached = true;

	stage = "raw_encap";
	encap.vdev_id = h->vdev_id;
	encap.param_id = wmi_vdev_param_tx_encap_type;
	encap.param_value = 2 /* htt_cmn_pkt_type_raw */;
	status = wmi_unified_vdev_set_param_send(wma->wmi_handle, &encap);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;

	stage = "dp_peer_create";
	status = cdp_peer_create(soc, h->vdev_id, h->peer_addr);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;
	h->dp_peer_attached = true;

	stage = "fw_peer_create";
	peer.peer_addr = h->peer_addr;
	peer.peer_type = WMI_PEER_TYPE_DEFAULT;
	peer.vdev_id = h->vdev_id;
	status = wmi_unified_peer_create_send(wma->wmi_handle, &peer);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;
	h->fw_peer_created = true;

	stage = "vdev_start";
	start.vdev_id = h->vdev_id;
	start.channel.chan_id = mon_chan->ch_ieee;
	start.channel.pwr = mon_mlme->mgmt.generic.tx_power;
	start.channel.mhz = chanfreq;
	start.channel.half_rate = mon_mlme->mgmt.rate_info.half_rate;
	start.channel.quarter_rate = mon_mlme->mgmt.rate_info.quarter_rate;
	start.channel.dfs_set = wlan_reg_is_dfs_for_freq(wma->pdev, chanfreq);
	start.channel.allow_ht = mon_mlme->proto.ht_info.allow_ht;
	start.channel.allow_vht = mon_mlme->proto.vht_info.allow_vht;
	start.channel.phy_mode = mon_mlme->mgmt.generic.phy_mode;
	start.channel.cfreq1 = mon_chan->ch_cfreq1 ? mon_chan->ch_cfreq1 :
						     chanfreq;
	start.channel.cfreq2 = mon_chan->ch_cfreq2;
	start.channel.maxpower = mon_mlme->mgmt.generic.maxpower;
	start.channel.minpower = mon_mlme->mgmt.generic.minpower;
	start.channel.maxregpower = mon_mlme->mgmt.generic.maxregpower;
	start.channel.antennamax = mon_mlme->mgmt.generic.antennamax;
	start.channel.reg_class_id = mon_mlme->mgmt.generic.reg_class_id;
	start.preferred_tx_streams = 1;
	start.preferred_rx_streams = 1;
	wlan_reg_get_dfs_region(wma->pdev, &dfs_region);
	start.regdomain = dfs_region;
	start.he_ops = mon_mlme->proto.he_ops_info.he_ops;
	status = wmi_unified_vdev_start_send(wma->wmi_handle, &start);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;
	h->wmi_started = true;
	msleep(50);

	cdp_peer_state_update(soc, h->peer_addr, OL_TXRX_PEER_STATE_AUTH);
	wma_set_peer_param(wma, h->peer_addr, WMI_HOST_PEER_AUTHORIZE, 1,
			   h->vdev_id);

	stage = "vdev_up";
	up.vdev_id = h->vdev_id;
	status = wmi_unified_vdev_up_send(wma->wmi_handle, h->mac_addr, &up);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;
	h->wmi_up = true;
	msleep(50);

	smp_store_release(&h->created, true);
	wma_info("inject: helper ready monitor=%u helper=%u freq=%u mac=%pM",
		 mon_id, h->vdev_id, chanfreq, h->mac_addr);
	return QDF_STATUS_SUCCESS;
fail:
	wma_err("inject: helper setup failed stage=%s status=%d", stage,
		status);
	twi_destroy_helper(wma);
	return status;
}

/* Уся важка робота: лише з контексту процесу (воркер), бо чекає. */
static QDF_STATUS twi_do_send(qdf_nbuf_t nbuf, uint8_t monitor_vdev_id)
{
	tp_wma_handle wma = twi.wma;
	struct wmi_mgmt_params params = {0};
	struct twi_slot *slot;
	uint32_t chanfreq;
	uint16_t desc_id;
	QDF_STATUS status;

	if (!READ_ONCE(twi.active) || !wma)
		return QDF_STATUS_E_AGAIN;
	if (monitor_vdev_id >= wma->max_bssid ||
	    !wma->interfaces[monitor_vdev_id].vdev)
		return QDF_STATUS_E_INVAL;
	chanfreq = wma->interfaces[monitor_vdev_id].ch_freq;
	if (!chanfreq) {
		/* У моніторі ch_freq інтерфейсу може бути 0 — беремо з каналу vdev. */
		struct wlan_objmgr_vdev *mv = wma->interfaces[monitor_vdev_id].vdev;
		struct wlan_channel *mc = wlan_vdev_mlme_get_des_chan(mv);

		if (!mc || !mc->ch_freq)
			mc = wlan_vdev_mlme_get_bss_chan(mv);
		if (mc)
			chanfreq = mc->ch_freq;
	}
	wma_info("inject: send: monitor_vdev=%u chanfreq=%u len=%u",
		 monitor_vdev_id, chanfreq, (unsigned int)qdf_nbuf_len(nbuf));
	if (!chanfreq)
		return QDF_STATUS_E_INVAL;

	mutex_lock(&twi.helper_lock);
	status = twi_ensure_helper(wma, monitor_vdev_id, chanfreq);
	mutex_unlock(&twi.helper_lock);
	if (QDF_IS_STATUS_ERROR(status))
		return status;

	desc_id = twi_next_desc();
	slot = &twi.slots[desc_id % TWI_SLOTS];
	spin_lock_bh(&twi.lock);
	if (slot->nbuf) {
		spin_unlock_bh(&twi.lock);
		return QDF_STATUS_E_BUSY;
	}
	slot->nbuf = nbuf;
	slot->desc_id = desc_id;
	slot->submitted = jiffies;
	twi.in_flight++;
	spin_unlock_bh(&twi.lock);

	params.tx_frame = nbuf;
	params.frm_len = qdf_nbuf_len(nbuf);
	params.vdev_id = twi.helper.vdev_id;
	params.tx_type = GENERIC_NODOWLOAD_ACK_COMP_INDEX;
	params.chanfreq = chanfreq;
	params.desc_id = desc_id;
	params.pdata = qdf_nbuf_data(nbuf);
	params.qdf_ctx = cds_get_context(QDF_MODULE_ID_QDF_DEVICE);
	params.tx_params_valid = true;
	params.tx_param.retry_limit = 1;

	status = wmi_mgmt_unified_cmd_send(wma->wmi_handle, &params);
	if (QDF_IS_STATUS_ERROR(status)) {
		spin_lock_bh(&twi.lock);
		if (slot->nbuf == nbuf && slot->desc_id == desc_id) {
			qdf_mem_zero(slot, sizeof(*slot));
			if (twi.in_flight)
				twi.in_flight--;
		}
		spin_unlock_bh(&twi.lock);
	}
	return status;
}

/* Воркер: контекст процесу, тут можна чекати. */
static void twi_txwork(struct work_struct *work)
{
	struct sk_buff *skb;
	uint8_t mon_vdev = READ_ONCE(twi.txq_mon_vdev);

	while ((skb = skb_dequeue(&twi.txq))) {
		if (QDF_IS_STATUS_ERROR(twi_do_send((qdf_nbuf_t)skb, mon_vdev)))
			qdf_nbuf_free((qdf_nbuf_t)skb);
		/* завершення звільнить успішний nbuf через wma_injection_complete */
	}
}

/* Вхід із ndo_start_xmit (атомарний контекст): лише в чергу, без очікування. */
QDF_STATUS wma_injection_tx(qdf_nbuf_t nbuf, uint8_t monitor_vdev_id)
{
	if (!READ_ONCE(twi.active))
		return QDF_STATUS_E_AGAIN;
	if (skb_queue_len(&twi.txq) >= 64)
		return QDF_STATUS_E_BUSY;
	WRITE_ONCE(twi.txq_mon_vdev, monitor_vdev_id);
	skb_queue_tail(&twi.txq, (struct sk_buff *)nbuf);
	schedule_work(&twi.txwork);
	return QDF_STATUS_SUCCESS;
}

bool wma_injection_complete(void *wma_context, uint16_t desc_id,
			    uint32_t status)
{
	struct twi_slot *slot;
	qdf_nbuf_t nbuf;

	if ((desc_id & ~TWI_DESC_MASK) != TWI_DESC_BASE)
		return false;
	slot = &twi.slots[desc_id % TWI_SLOTS];
	spin_lock_bh(&twi.lock);
	if (!slot->nbuf || slot->desc_id != desc_id) {
		spin_unlock_bh(&twi.lock);
		return true;
	}
	nbuf = slot->nbuf;
	qdf_mem_zero(slot, sizeof(*slot));
	if (twi.in_flight)
		twi.in_flight--;
	spin_unlock_bh(&twi.lock);
	if (status != WMI_MGMT_TX_COMP_TYPE_COMPLETE_OK)
		wma_warn("inject: completion failed desc=%u status=%u", desc_id,
			 status);
	qdf_nbuf_free(nbuf);
	return true;
}

QDF_STATUS wma_injection_channel_change_begin(uint8_t monitor_vdev_id,
					      uint32_t chanfreq)
{
	mutex_lock(&twi.helper_lock);
	if (smp_load_acquire(&twi.helper.created))
		twi_destroy_helper(twi.wma);
	mutex_unlock(&twi.helper_lock);
	return QDF_STATUS_SUCCESS;
}

void wma_injection_channel_change_end(void)
{
}

bool wma_injection_dp_complete(void *wma_context, qdf_nbuf_t nbuf,
			       int32_t status)
{
	return false;
}

void wma_injection_pre_stop_cleanup(void)
{
	int i;

	/* Зупинити нові кадри й дочекатися воркера (він тримає helper_lock
	 * під час передачі), перш ніж брати helper_lock тут — інакше deadlock. */
	skb_queue_purge(&twi.txq);
	cancel_work_sync(&twi.txwork);
	/* Дренувати передачі в польоті: зносити прихований vdev, поки firmware
	 * ще передає впорснутий кадр, лишає "orphaned vdev" і дає assert vdev-mgr
	 * при згортанні монітора. Чекаємо до ~300 мс. */
	for (i = 0; i < 15 && READ_ONCE(twi.in_flight); i++)
		msleep(20);

	mutex_lock(&twi.helper_lock);
	if (smp_load_acquire(&twi.helper.created))
		twi_destroy_helper(twi.wma);
	mutex_unlock(&twi.helper_lock);
}

void wma_injection_init(void *vwma)
{
	tp_wma_handle wma = vwma;
	int i;

	qdf_mem_zero(&twi, sizeof(twi));
	spin_lock_init(&twi.lock);
	mutex_init(&twi.helper_lock);
	for (i = 0; i < TWI_SLOTS; i++)
		twi.slots[i].nbuf = NULL;
	skb_queue_head_init(&twi.txq);
	INIT_WORK(&twi.txwork, twi_txwork);
	twi.wma = wma;
	twi.active = true;
	wma_info("inject: initialised");
}

void wma_injection_deinit(void *vwma)
{
	tp_wma_handle wma = vwma;
	int i;

	WRITE_ONCE(twi.active, false);
	cancel_work_sync(&twi.txwork);
	skb_queue_purge(&twi.txq);
	mutex_lock(&twi.helper_lock);
	twi_destroy_helper(wma);
	mutex_unlock(&twi.helper_lock);
	for (i = 0; i < TWI_SLOTS; i++) {
		spin_lock_bh(&twi.lock);
		if (twi.slots[i].nbuf) {
			qdf_nbuf_free(twi.slots[i].nbuf);
			twi.slots[i].nbuf = NULL;
		}
		spin_unlock_bh(&twi.lock);
	}
}
#endif /* FEATURE_FRAME_INJECTION_SUPPORT */
