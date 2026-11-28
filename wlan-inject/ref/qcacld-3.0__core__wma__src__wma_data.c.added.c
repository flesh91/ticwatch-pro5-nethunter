#include "cdp_txrx_ctrl.h"
#include <cdp_txrx_mon.h>

#ifdef FEATURE_FRAME_INJECTION_SUPPORT
#include <linux/atomic.h>
#include <linux/jiffies.h>
#include <linux/moduleparam.h>
#include <linux/mutex.h>
#include <linux/wait.h>
#include <linux/workqueue.h>
#include "wlan_reg_services_api.h"
#include "wlan_vdev_mlme_api.h"

#define WMA_INJECTION_DESC_BASE 0xf000
#define WMA_INJECTION_DESC_MASK 0x0fff
#define WMA_INJECTION_SLOT_COUNT 256
#define WMA_INJECTION_INFLIGHT_LIMIT 1
#define WMA_INJECTION_DP_INFLIGHT_DEFAULT 4
#define WMA_INJECTION_DP_INFLIGHT_MAX 32
#define WMA_INJECTION_QUEUE_LIMIT 256
#define WMA_INJECTION_TIMEOUT (2 * HZ)

static unsigned int wma_injection_dp_inflight_limit =
	WMA_INJECTION_DP_INFLIGHT_DEFAULT;
module_param_named(injection_dp_inflight_limit,
		   wma_injection_dp_inflight_limit, uint, 0644);
MODULE_PARM_DESC(injection_dp_inflight_limit,
		 "Maximum direct-DP frames awaiting completion (1-32)");

struct wma_injection_slot {
	qdf_nbuf_t nbuf;
	uint16_t desc_id;
	unsigned long submitted;
	bool direct_dp;
	bool timeout_reported;
};

struct wma_injection_helper {
	bool created;
	bool wmi_created;
	bool wmi_started;
	bool wmi_up;
	bool fw_peer_created;
	bool dp_attached;
	bool dp_peer_attached;
	bool flow_pool_mapped;
	uint8_t vdev_id;
	uint8_t monitor_vdev_id;
	uint16_t peer_id;
	uint32_t chanfreq;
	uint8_t mac_addr[QDF_MAC_ADDR_SIZE];
	uint8_t peer_addr[QDF_MAC_ADDR_SIZE];
};

static struct {
	spinlock_t lock;
	struct mutex helper_lock;
	struct mutex lifecycle_lock;
	qdf_nbuf_queue_t pending;
	struct work_struct work;
	struct delayed_work reaper;
	wait_queue_head_t refill_wait;
	struct wma_injection_slot slots[WMA_INJECTION_SLOT_COUNT];
	struct wma_injection_helper helper;
	atomic_t refill_busy;
	tp_wma_handle wma;
	uint16_t next_desc;
	uint16_t in_flight;
	bool active;
	bool paused;
	bool channel_change_paused;
} wma_injection_ctx;

static void wma_injection_work(struct work_struct *work);
static void wma_injection_reaper(struct work_struct *work);

struct wma_injection_helper_snapshot {
	uint8_t vdev_id;
	uint16_t peer_id;
	bool direct_dp;
};

static void wma_injection_queue_work(void)
{
	if (READ_ONCE(wma_injection_ctx.active))
		queue_work(system_highpri_wq, &wma_injection_ctx.work);
}

static bool
wma_injection_get_helper_snapshot(uint8_t monitor_vdev_id,
				  uint32_t chanfreq,
				  struct wma_injection_helper_snapshot *snapshot)
{
	struct wma_injection_helper *helper = &wma_injection_ctx.helper;

	if (!smp_load_acquire(&helper->created) ||
	    READ_ONCE(helper->monitor_vdev_id) != monitor_vdev_id ||
	    READ_ONCE(helper->chanfreq) != chanfreq)
		return false;

	snapshot->vdev_id = READ_ONCE(helper->vdev_id);
	snapshot->peer_id = READ_ONCE(helper->peer_id);
	snapshot->direct_dp = READ_ONCE(helper->dp_attached) &&
			      READ_ONCE(helper->dp_peer_attached) &&
			      READ_ONCE(helper->wmi_started) &&
			      READ_ONCE(helper->wmi_up);
	return true;
}

static QDF_STATUS
wma_injection_attach_dp(tp_wma_handle wma,
			struct wma_injection_helper *helper)
{
	ol_txrx_soc_handle soc = cds_get_context(QDF_MODULE_ID_SOC);
	struct cdp_vdev_info vdev_info = {0};
	cdp_config_param_type val = {0};
	QDF_STATUS status;

	if (!soc || !wma->pdev)
		return QDF_STATUS_E_INVAL;

	vdev_info.vdev_mac_addr = helper->mac_addr;
	vdev_info.vdev_id = helper->vdev_id;
	vdev_info.vdev_stats_id = helper->vdev_id;
	vdev_info.op_mode = wlan_op_mode_ap;
	vdev_info.subtype = wlan_op_subtype_none;
	vdev_info.qdf_opmode = QDF_SAP_MODE;
	status = cdp_vdev_attach(soc,
			wlan_objmgr_pdev_get_pdev_id(wma->pdev), &vdev_info);
	if (QDF_IS_STATUS_ERROR(status))
		return status;
	helper->dp_attached = true;

	status = cdp_flow_pool_map(soc, OL_TXRX_PDEV_ID,
				   helper->vdev_id);
	if (QDF_IS_STATUS_ERROR(status))
		goto detach_vdev;
	helper->flow_pool_mapped = true;

	val.cdp_vdev_param_tx_encap = htt_cmn_pkt_type_raw;
	status = cdp_txrx_set_vdev_param(soc, helper->vdev_id,
					   CDP_TX_ENCAP_TYPE, val);
	if (QDF_IS_STATUS_SUCCESS(status))
		return status;

	cdp_flow_pool_unmap(soc, OL_TXRX_PDEV_ID,
			    helper->vdev_id);
	helper->flow_pool_mapped = false;

detach_vdev:
	cdp_vdev_detach(soc, helper->vdev_id, NULL, NULL);
	helper->dp_attached = false;
	return status;
}

static void
wma_injection_detach_dp(struct wma_injection_helper *helper)
{
	ol_txrx_soc_handle soc = cds_get_context(QDF_MODULE_ID_SOC);

	if (helper->dp_peer_attached && soc)
		cdp_peer_delete(soc, helper->vdev_id, helper->peer_addr, 0);
	helper->dp_peer_attached = false;

	if (helper->flow_pool_mapped && soc)
		cdp_flow_pool_unmap(soc, OL_TXRX_PDEV_ID,
				    helper->vdev_id);
	helper->flow_pool_mapped = false;

	if (helper->dp_attached && soc)
		cdp_vdev_detach(soc, helper->vdev_id, NULL, NULL);
	helper->dp_attached = false;
}

static void wma_injection_unmap_free(tp_wma_handle wma, qdf_nbuf_t nbuf)
{
#ifndef CONFIG_HL_SUPPORT
	qdf_nbuf_unmap_single(wma->qdf_dev, nbuf, QDF_DMA_TO_DEVICE);
#endif
	qdf_nbuf_free(nbuf);
}

static void __wma_injection_destroy_helper(tp_wma_handle wma)
{
	struct peer_delete_cmd_params peer_delete = {0};
	struct vdev_stop_params vdev_stop = {0};
	struct wma_injection_helper *helper = &wma_injection_ctx.helper;

	smp_store_release(&helper->created, false);
	if (!wma || !wma->wmi_handle)
		return;

	if (helper->wmi_up) {
		wmi_unified_vdev_down_send(wma->wmi_handle, helper->vdev_id);
		helper->wmi_up = false;
		msleep(50);
	}
	if (helper->fw_peer_created) {
		peer_delete.vdev_id = helper->vdev_id;
		wmi_unified_peer_delete_send(wma->wmi_handle,
					     helper->peer_addr, &peer_delete);
		helper->fw_peer_created = false;
		msleep(50);
	}
	if (helper->wmi_started) {
		vdev_stop.vdev_id = helper->vdev_id;
		wmi_unified_vdev_stop_send(wma->wmi_handle, &vdev_stop);
		helper->wmi_started = false;
		msleep(50);
	}
	wma_injection_detach_dp(helper);
	if (helper->wmi_created) {
		wmi_unified_vdev_delete_send(wma->wmi_handle, helper->vdev_id);
		helper->wmi_created = false;
		msleep(50);
	}
	wma_info("Injection helper released: monitor=%u helper=%u",
		 helper->monitor_vdev_id, helper->vdev_id);
	qdf_mem_zero(helper, sizeof(*helper));
}

static QDF_STATUS
__wma_injection_ensure_helper(tp_wma_handle wma, uint8_t monitor_vdev_id,
			      uint32_t chanfreq)
{
	struct vdev_create_params create = {0};
	struct vdev_start_params start = {0};
	struct vdev_up_params up = {0};
	struct vdev_set_params encap = {0};
	struct peer_create_params peer = {0};
	struct wma_injection_helper *helper = &wma_injection_ctx.helper;
	struct wlan_objmgr_vdev *monitor_vdev;
	struct vdev_mlme_obj *monitor_mlme;
	struct wlan_channel *monitor_chan;
	ol_txrx_soc_handle soc = cds_get_context(QDF_MODULE_ID_SOC);
	uint8_t *monitor_mac;
	uint32_t dfs_region = 0;
	const char *stage = "validate";
	int i, max_id, retries;
	QDF_STATUS status;
	QDF_STATUS peer_state_status;
	QDF_STATUS peer_authorize_status;
	QDF_STATUS fw_authorize_status;

	if (smp_load_acquire(&helper->created) &&
	    helper->monitor_vdev_id == monitor_vdev_id &&
	    helper->chanfreq == chanfreq)
		return QDF_STATUS_SUCCESS;
	if (smp_load_acquire(&helper->created))
		__wma_injection_destroy_helper(wma);

	if (!soc || monitor_vdev_id >= wma->max_bssid ||
	    !wma->interfaces[monitor_vdev_id].vdev)
		return QDF_STATUS_E_INVAL;
	monitor_vdev = wma->interfaces[monitor_vdev_id].vdev;
	monitor_mac = wlan_vdev_mlme_get_macaddr(monitor_vdev);
	if (!monitor_mac)
		return QDF_STATUS_E_INVAL;
	monitor_mlme = wlan_vdev_mlme_get_cmpt_obj(monitor_vdev);
	monitor_chan = wlan_vdev_mlme_get_des_chan(monitor_vdev);
	if (!monitor_chan || monitor_chan->ch_freq != chanfreq)
		monitor_chan = wlan_vdev_mlme_get_bss_chan(monitor_vdev);
	if (!monitor_mlme || !monitor_chan ||
	    monitor_chan->ch_freq != chanfreq)
		return QDF_STATUS_E_AGAIN;

	max_id = qdf_min((int)wma->max_bssid - 1,
			 CFG_TGT_NUM_VDEV - 2);
	for (i = max_id; i >= 0; i--)
		if (i != monitor_vdev_id && !wma->interfaces[i].vdev)
			break;
	if (i < 0)
		return QDF_STATUS_E_RESOURCES;

	helper->vdev_id = i;
	helper->monitor_vdev_id = monitor_vdev_id;
	helper->chanfreq = chanfreq;
	qdf_mem_copy(helper->mac_addr, monitor_mac, QDF_MAC_ADDR_SIZE);
	/* The monitor address already has the local bit set. */
	helper->mac_addr[0] = (helper->mac_addr[0] ^ 0x04) | 0x02;
	helper->mac_addr[0] &= ~0x01;
	qdf_mem_copy(helper->peer_addr, helper->mac_addr, QDF_MAC_ADDR_SIZE);
	helper->peer_id = CDP_INVALID_PEER;

	stage = "vdev_create";
	create.vdev_id = helper->vdev_id;
	create.type = WMI_VDEV_TYPE_AP;
	create.nss_2g = 1;
	create.nss_5g = 1;
	status = wmi_unified_vdev_create_send(wma->wmi_handle,
					      helper->mac_addr, &create);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;
	helper->wmi_created = true;
	msleep(50);

	stage = "dp_attach";
	status = wma_injection_attach_dp(wma, helper);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;

	stage = "raw_encap";
	encap.vdev_id = helper->vdev_id;
	encap.param_id = wmi_vdev_param_tx_encap_type;
	encap.param_value = htt_cmn_pkt_type_raw;
	status = wmi_unified_vdev_set_param_send(wma->wmi_handle, &encap);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;

	stage = "dp_peer_create";
	status = cdp_peer_create(soc, helper->vdev_id, helper->peer_addr);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;
	helper->dp_peer_attached = true;

	stage = "fw_peer_create";
	peer.peer_addr = helper->peer_addr;
	peer.peer_type = WMI_PEER_TYPE_DEFAULT;
	peer.vdev_id = helper->vdev_id;
	status = wmi_unified_peer_create_send(wma->wmi_handle, &peer);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;
	helper->fw_peer_created = true;

	stage = "peer_map";
	for (retries = 0; retries < 20; retries++) {
		helper->peer_id = cdp_get_peer_id(soc, helper->vdev_id,
						 helper->peer_addr);
		if (helper->peer_id != CDP_INVALID_PEER)
			break;
		msleep(10);
	}
	if (helper->peer_id == CDP_INVALID_PEER) {
		status = QDF_STATUS_E_AGAIN;
		goto fail;
	}

	stage = "peer_setup";
	status = cdp_peer_setup(soc, helper->vdev_id,
				helper->peer_addr, NULL);
	if (QDF_IS_STATUS_ERROR(status)) {
		/*
		 * wifi3 rejects setup completion for an AP BSS/self peer after
		 * performing its legacy peer setup. Normal SAP bring-up ignores
		 * that expected return as well; only accept it for the helper's
		 * self peer so other setup failures remain fatal.
		 */
		if (qdf_mem_cmp(helper->peer_addr, helper->mac_addr,
				QDF_MAC_ADDR_SIZE))
			goto fail;
		status = QDF_STATUS_SUCCESS;
	}

	stage = "vdev_start";
	start.vdev_id = helper->vdev_id;
	start.channel.chan_id = monitor_chan->ch_ieee;
	start.channel.pwr = monitor_mlme->mgmt.generic.tx_power;
	start.channel.mhz = chanfreq;
	start.channel.half_rate = monitor_mlme->mgmt.rate_info.half_rate;
	start.channel.quarter_rate = monitor_mlme->mgmt.rate_info.quarter_rate;
	start.channel.dfs_set = wlan_reg_is_dfs_for_freq(wma->pdev,
							 chanfreq);
	start.channel.is_chan_passive = start.channel.dfs_set;
	start.channel.allow_ht = monitor_mlme->proto.ht_info.allow_ht;
	start.channel.allow_vht = monitor_mlme->proto.vht_info.allow_vht;
	/* MLME stores the firmware/WMI phymode required by vdev_start. */
	start.channel.phy_mode = monitor_mlme->mgmt.generic.phy_mode;
	start.channel.cfreq1 = monitor_chan->ch_cfreq1 ?: chanfreq;
	start.channel.cfreq2 = monitor_chan->ch_cfreq2;
	start.channel.maxpower = monitor_mlme->mgmt.generic.maxpower;
	start.channel.minpower = monitor_mlme->mgmt.generic.minpower;
	start.channel.maxregpower = monitor_mlme->mgmt.generic.maxregpower;
	start.channel.antennamax = monitor_mlme->mgmt.generic.antennamax;
	start.channel.reg_class_id = monitor_mlme->mgmt.generic.reg_class_id;
#ifdef WLAN_FEATURE_11BE
	start.channel.puncture_bitmap = monitor_chan->puncture_bitmap;
	start.eht_ops = monitor_mlme->proto.eht_ops_info.eht_ops;
#endif
	start.preferred_tx_streams = 1;
	start.preferred_rx_streams = 1;
	wlan_reg_get_dfs_region(wma->pdev, &dfs_region);
	start.regdomain = dfs_region;
	start.he_ops = monitor_mlme->proto.he_ops_info.he_ops;
	status = wmi_unified_vdev_start_send(wma->wmi_handle, &start);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;
	helper->wmi_started = true;
	msleep(50);

	peer_state_status = cdp_peer_state_update(
			soc, helper->peer_addr, OL_TXRX_PEER_STATE_AUTH);
	peer_authorize_status = cdp_peer_authorize(
			soc, helper->vdev_id, helper->peer_addr, 1);
	fw_authorize_status = wma_set_peer_param(
			wma, helper->peer_addr, WMI_HOST_PEER_AUTHORIZE, 1,
			helper->vdev_id);
	if (QDF_IS_STATUS_ERROR(peer_state_status) ||
	    QDF_IS_STATUS_ERROR(peer_authorize_status) ||
	    QDF_IS_STATUS_ERROR(fw_authorize_status))
		wma_warn("Injection helper authorization incomplete: state=%d host=%d fw=%d",
			 peer_state_status, peer_authorize_status,
			 fw_authorize_status);

	stage = "vdev_up";
	up.vdev_id = helper->vdev_id;
	status = wmi_unified_vdev_up_send(wma->wmi_handle,
					  helper->mac_addr, &up);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;
	helper->wmi_up = true;
	msleep(50);

	stage = "monitor_filters";
	status = cdp_refresh_monitor_mode(soc, OL_TXRX_PDEV_ID,
					  monitor_vdev_id);
	if (QDF_IS_STATUS_ERROR(status))
		goto fail;

	smp_store_release(&helper->created, true);
	wma_info("Injection TX helper ready: monitor=%u helper=%u peer=%u freq=%u mac=%pM bssid=%pM",
		 monitor_vdev_id, helper->vdev_id, helper->peer_id,
		 chanfreq, helper->mac_addr, helper->peer_addr);
	return QDF_STATUS_SUCCESS;
fail:
	wma_err("Injection helper setup failed: stage=%s monitor=%u helper=%u status=%d peer=%u",
		stage, monitor_vdev_id, helper->vdev_id, status,
		helper->peer_id);
	__wma_injection_destroy_helper(wma);
	return status;
}

static bool wma_injection_wait_for_idle(void)
{
	unsigned long flags;
	uint16_t in_flight;
	int retries = 200;

	do {
		spin_lock_irqsave(&wma_injection_ctx.lock, flags);
		in_flight = wma_injection_ctx.in_flight;
		spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);
		if (!in_flight)
			return true;
		msleep(10);
	} while (--retries);

	return false;
}

static bool wma_injection_wait_for_refill(void)
{
	return wait_event_timeout(wma_injection_ctx.refill_wait,
				  !atomic_read_acquire(
					  &wma_injection_ctx.refill_busy),
				  2 * HZ) != 0;
}

static uint16_t wma_injection_next_desc(void)
{
	uint16_t desc = WMA_INJECTION_DESC_BASE |
		(wma_injection_ctx.next_desc++ & WMA_INJECTION_DESC_MASK);

	if (!desc)
		desc = WMA_INJECTION_DESC_BASE;
	return desc;
}

static uint16_t wma_injection_inflight_limit(void)
{
	if (!smp_load_acquire(&wma_injection_ctx.helper.created))
		return WMA_INJECTION_INFLIGHT_LIMIT;

	return clamp_t(unsigned int,
		       READ_ONCE(wma_injection_dp_inflight_limit), 1,
		       WMA_INJECTION_DP_INFLIGHT_MAX);
}

static QDF_STATUS
wma_injection_send(tp_wma_handle wma, qdf_nbuf_t nbuf,
		   uint8_t monitor_vdev_id, bool allow_setup)
{
	struct wmi_mgmt_params params = {0};
	struct cdp_tx_exception_metadata tx_exc = {0};
	struct wma_injection_helper_snapshot helper;
	struct wma_injection_slot *slot;
	ol_txrx_soc_handle soc;
	qdf_nbuf_t unsent;
	bool direct_dp;
	uint32_t chanfreq;
	uint16_t desc_id;
	QDF_STATUS status;

	if (monitor_vdev_id >= wma->max_bssid ||
	    !wma->interfaces[monitor_vdev_id].vdev)
		return QDF_STATUS_E_INVAL;
	chanfreq = wma->interfaces[monitor_vdev_id].ch_freq;
	if (!chanfreq)
		return QDF_STATUS_E_INVAL;

	if (!wma_injection_get_helper_snapshot(monitor_vdev_id, chanfreq,
					       &helper)) {
		if (!allow_setup)
			return QDF_STATUS_E_AGAIN;
		mutex_lock(&wma_injection_ctx.helper_lock);
		status = __wma_injection_ensure_helper(wma, monitor_vdev_id,
						       chanfreq);
		if (!QDF_IS_STATUS_ERROR(status) &&
		    !wma_injection_get_helper_snapshot(monitor_vdev_id, chanfreq,
						       &helper))
			status = QDF_STATUS_E_AGAIN;
		mutex_unlock(&wma_injection_ctx.helper_lock);
		if (QDF_IS_STATUS_ERROR(status))
			return status;
	}
	if (!allow_setup && !helper.direct_dp)
		return QDF_STATUS_E_AGAIN;

	desc_id = wma_injection_next_desc();
	slot = &wma_injection_ctx.slots[desc_id % WMA_INJECTION_SLOT_COUNT];
	direct_dp = helper.direct_dp;
	spin_lock_bh(&wma_injection_ctx.lock);
	if (slot->nbuf) {
		spin_unlock_bh(&wma_injection_ctx.lock);
		return QDF_STATUS_E_BUSY;
	}

	params.tx_frame = nbuf;
	params.frm_len = qdf_nbuf_len(nbuf);
	params.vdev_id = helper.vdev_id;
	params.tx_type = GENERIC_NODOWLOAD_ACK_COMP_INDEX;
	params.chanfreq = chanfreq;
	params.desc_id = desc_id;
	params.pdata = qdf_nbuf_data(nbuf);
	params.qdf_ctx = cds_get_context(QDF_MODULE_ID_QDF_DEVICE);
	params.tx_params_valid = true;
	params.tx_param.retry_limit = 1;

	slot->nbuf = nbuf;
	slot->desc_id = desc_id;
	slot->submitted = jiffies;
	slot->direct_dp = direct_dp;
	wma_injection_ctx.in_flight++;
	spin_unlock_bh(&wma_injection_ctx.lock);
	if (direct_dp) {
		soc = cds_get_context(QDF_MODULE_ID_SOC);
		qdf_nbuf_set_next(nbuf, NULL);
		QDF_NBUF_CB_TX_PACKET_TO_FW(nbuf) = 0;
		QDF_NBUF_CB_MGMT_TXRX_DESC_ID(nbuf) = desc_id;
		tx_exc.peer_id = helper.peer_id;
		tx_exc.tid = CDP_INVALID_TID;
		tx_exc.tx_encap_type = htt_cmn_pkt_type_raw;
		tx_exc.sec_type = CDP_INVALID_SEC_TYPE;
		tx_exc.is_tx_sniffer = 1;
		tx_exc.ppdu_cookie = desc_id;
		unsent = soc ? cdp_tx_send_exc(soc, params.vdev_id, nbuf,
					       &tx_exc) : nbuf;
		if (unsent) {
			status = QDF_STATUS_E_BUSY;
		} else {
			/* Completion releases this slot from the wifi3 free path. */
			status = QDF_STATUS_SUCCESS;
		}
	} else {
		status = wmi_mgmt_unified_cmd_send(wma->wmi_handle, &params);
	}
	if (QDF_IS_STATUS_ERROR(status)) {
		spin_lock_bh(&wma_injection_ctx.lock);
		if (slot->nbuf && slot->desc_id == desc_id) {
			qdf_mem_zero(slot, sizeof(*slot));
			if (wma_injection_ctx.in_flight)
				wma_injection_ctx.in_flight--;
		}
		spin_unlock_bh(&wma_injection_ctx.lock);
	}
	return status;
}

static void wma_injection_refill(bool allow_setup)
{
	qdf_nbuf_t nbuf;
	uint8_t monitor_vdev_id;
	unsigned long flags;
	bool defer_to_worker = false;
	bool kick_worker;
	QDF_STATUS status;

	if (atomic_cmpxchg_acquire(&wma_injection_ctx.refill_busy, 0, 1)) {
		if (!allow_setup)
			wma_injection_queue_work();
		return;
	}

	while (true) {
		spin_lock_irqsave(&wma_injection_ctx.lock, flags);
		if (!wma_injection_ctx.active ||
		    !qdf_nbuf_queue_len(&wma_injection_ctx.pending) ||
		    wma_injection_ctx.paused ||
		    wma_injection_ctx.in_flight >=
					wma_injection_inflight_limit()) {
			spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);
			break;
		}
		nbuf = qdf_nbuf_queue_remove(&wma_injection_ctx.pending);
		spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);

		monitor_vdev_id = qdf_nbuf_get_vdev_ctx(nbuf);
		qdf_nbuf_set_vdev_ctx(nbuf, 0);
		status = wma_injection_send(wma_injection_ctx.wma, nbuf,
					    monitor_vdev_id, allow_setup);
		if (QDF_IS_STATUS_ERROR(status)) {
			if (!allow_setup && status == QDF_STATUS_E_AGAIN) {
				qdf_nbuf_set_vdev_ctx(nbuf, monitor_vdev_id);
				spin_lock_irqsave(&wma_injection_ctx.lock, flags);
				if (wma_injection_ctx.active) {
					qdf_nbuf_queue_insert_head(
						&wma_injection_ctx.pending, nbuf);
					nbuf = NULL;
					defer_to_worker = true;
				}
				spin_unlock_irqrestore(&wma_injection_ctx.lock,
						       flags);
				if (nbuf)
					qdf_nbuf_free(nbuf);
				break;
			}
			wma_err_rl("Injection send failed: status=%d vdev=%u",
				   status, monitor_vdev_id);
			qdf_nbuf_free(nbuf);
		}
	}

	atomic_set_release(&wma_injection_ctx.refill_busy, 0);
	wake_up_all(&wma_injection_ctx.refill_wait);
	spin_lock_irqsave(&wma_injection_ctx.lock, flags);
	kick_worker = wma_injection_ctx.active &&
		      !wma_injection_ctx.paused &&
		      qdf_nbuf_queue_len(&wma_injection_ctx.pending) &&
		      wma_injection_ctx.in_flight <
					wma_injection_inflight_limit();
	spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);
	if (defer_to_worker || kick_worker)
		wma_injection_queue_work();
}

static void wma_injection_work(struct work_struct *work)
{
	wma_injection_refill(true);
}

static void wma_injection_reaper(struct work_struct *work)
{
	struct wma_injection_slot *slot;
	qdf_nbuf_t nbuf;
	bool wake_worker = false;
	int i;

	for (i = 0; i < WMA_INJECTION_SLOT_COUNT; i++) {
		slot = &wma_injection_ctx.slots[i];
		nbuf = NULL;
		spin_lock_bh(&wma_injection_ctx.lock);
		if (!slot->nbuf ||
		    !time_after(jiffies, slot->submitted + WMA_INJECTION_TIMEOUT)) {
			spin_unlock_bh(&wma_injection_ctx.lock);
			continue;
		}
		if (slot->direct_dp) {
			if (!slot->timeout_reported) {
				slot->timeout_reported = true;
				wma_warn("Direct injection completion timed out: desc=%u",
					 slot->desc_id);
			}
			qdf_mem_zero(slot, sizeof(*slot));
			if (wma_injection_ctx.in_flight)
				wma_injection_ctx.in_flight--;
			wake_worker = true;
			spin_unlock_bh(&wma_injection_ctx.lock);
			continue;
		}
		nbuf = slot->nbuf;
		qdf_mem_zero(slot, sizeof(*slot));
		if (wma_injection_ctx.in_flight)
			wma_injection_ctx.in_flight--;
		wake_worker = true;
		spin_unlock_bh(&wma_injection_ctx.lock);
		wma_injection_unmap_free(wma_injection_ctx.wma, nbuf);
	}
	if (wake_worker && wma_injection_ctx.active)
		wma_injection_queue_work();
	if (wma_injection_ctx.active)
		schedule_delayed_work(&wma_injection_ctx.reaper, HZ);
}

QDF_STATUS wma_injection_tx(qdf_nbuf_t nbuf, uint8_t monitor_vdev_id)
{
	unsigned long flags;
	bool kick_worker;

	spin_lock_irqsave(&wma_injection_ctx.lock, flags);
	if (!wma_injection_ctx.active) {
		spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);
		return QDF_STATUS_E_AGAIN;
	}
	if (qdf_nbuf_queue_len(&wma_injection_ctx.pending) >=
	    WMA_INJECTION_QUEUE_LIMIT) {
		spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);
		return QDF_STATUS_E_BUSY;
	}
	qdf_nbuf_set_vdev_ctx(nbuf, monitor_vdev_id);
	qdf_nbuf_queue_add(&wma_injection_ctx.pending, nbuf);
	kick_worker = !wma_injection_ctx.paused &&
		      wma_injection_ctx.in_flight <
					wma_injection_inflight_limit();
	spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);
	if (kick_worker)
		wma_injection_queue_work();
	return QDF_STATUS_SUCCESS;
}

QDF_STATUS
wma_injection_channel_change_begin(uint8_t monitor_vdev_id,
				   uint32_t chanfreq)
{
	tp_wma_handle wma = wma_injection_ctx.wma;
	struct wma_injection_helper *helper = &wma_injection_ctx.helper;
	QDF_STATUS status = QDF_STATUS_SUCCESS;
	unsigned long flags;

	if (!READ_ONCE(wma_injection_ctx.active) || !wma)
		return QDF_STATUS_SUCCESS;
	if (!chanfreq || monitor_vdev_id >= wma->max_bssid ||
	    !wma->interfaces[monitor_vdev_id].vdev)
		return QDF_STATUS_E_INVAL;

	mutex_lock(&wma_injection_ctx.lifecycle_lock);
	spin_lock_irqsave(&wma_injection_ctx.lock, flags);
	if (!wma_injection_ctx.active) {
		spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);
		mutex_unlock(&wma_injection_ctx.lifecycle_lock);
		return QDF_STATUS_SUCCESS;
	}
	if (wma_injection_ctx.channel_change_paused) {
		spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);
		mutex_unlock(&wma_injection_ctx.lifecycle_lock);
		return QDF_STATUS_E_BUSY;
	}
	wma_injection_ctx.paused = true;
	wma_injection_ctx.channel_change_paused = true;
	spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);
	flush_work(&wma_injection_ctx.work);

	if (!wma_injection_wait_for_refill()) {
		wma_warn("Timed out draining injection refill for channel change");
		status = QDF_STATUS_E_TIMEOUT;
	} else {
		mutex_lock(&wma_injection_ctx.helper_lock);
		if (!wma_injection_wait_for_idle()) {
			wma_warn("Timed out draining injection for channel change");
			status = QDF_STATUS_E_BUSY;
		} else if (smp_load_acquire(&helper->created) &&
			   (helper->monitor_vdev_id != monitor_vdev_id ||
			    helper->chanfreq != chanfreq)) {
			__wma_injection_destroy_helper(wma);
		}
		mutex_unlock(&wma_injection_ctx.helper_lock);
	}

	if (QDF_IS_STATUS_ERROR(status)) {
		spin_lock_irqsave(&wma_injection_ctx.lock, flags);
		wma_injection_ctx.channel_change_paused = false;
		wma_injection_ctx.paused = false;
		spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);
	}
	mutex_unlock(&wma_injection_ctx.lifecycle_lock);
	if (QDF_IS_STATUS_ERROR(status))
		wma_injection_queue_work();

	return status;
}

void wma_injection_channel_change_end(void)
{
	unsigned long flags;
	bool resume = false;

	mutex_lock(&wma_injection_ctx.lifecycle_lock);
	spin_lock_irqsave(&wma_injection_ctx.lock, flags);
	if (wma_injection_ctx.channel_change_paused) {
		wma_injection_ctx.channel_change_paused = false;
		if (wma_injection_ctx.active) {
			wma_injection_ctx.paused = false;
			resume = true;
		}
	}
	spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);
	mutex_unlock(&wma_injection_ctx.lifecycle_lock);

	if (resume)
		wma_injection_queue_work();
}

bool wma_injection_complete(void *wma_context, uint16_t desc_id,
			    uint32_t status)
{
	tp_wma_handle wma = wma_context;
	struct wma_injection_slot *slot;
	qdf_nbuf_t nbuf;

	if ((desc_id & ~WMA_INJECTION_DESC_MASK) != WMA_INJECTION_DESC_BASE)
		return false;
	slot = &wma_injection_ctx.slots[desc_id % WMA_INJECTION_SLOT_COUNT];
	spin_lock_bh(&wma_injection_ctx.lock);
	if (!slot->nbuf || slot->desc_id != desc_id) {
		spin_unlock_bh(&wma_injection_ctx.lock);
		return true;
	}
	nbuf = slot->nbuf;
	qdf_mem_zero(slot, sizeof(*slot));
	if (wma_injection_ctx.in_flight)
		wma_injection_ctx.in_flight--;
	spin_unlock_bh(&wma_injection_ctx.lock);
	if (status != WMI_MGMT_TX_COMP_TYPE_COMPLETE_OK)
		wma_warn("Injection completion failed: desc=%u status=%u",
			 desc_id, status);
	wma_injection_unmap_free(wma, nbuf);
	if (wma_injection_ctx.active)
		wma_injection_queue_work();
	return true;
}

bool wma_injection_dp_complete(void *wma_context, qdf_nbuf_t nbuf,
			       int32_t status)
{
	uint16_t desc_id = QDF_NBUF_CB_MGMT_TXRX_DESC_ID(nbuf);
	struct wma_injection_slot *slot;
	bool refill = false;

	(void)wma_context;
	(void)status;

	if ((desc_id & ~WMA_INJECTION_DESC_MASK) != WMA_INJECTION_DESC_BASE)
		return false;
	QDF_NBUF_CB_MGMT_TXRX_DESC_ID(nbuf) = 0;

	slot = &wma_injection_ctx.slots[desc_id % WMA_INJECTION_SLOT_COUNT];
	spin_lock_bh(&wma_injection_ctx.lock);
	if (slot->nbuf == nbuf && slot->desc_id == desc_id && slot->direct_dp) {
		qdf_mem_zero(slot, sizeof(*slot));
		if (wma_injection_ctx.in_flight)
			wma_injection_ctx.in_flight--;
		refill = true;
	}
	spin_unlock_bh(&wma_injection_ctx.lock);

	if (refill && wma_injection_ctx.active)
		wma_injection_refill(false);

	return refill;
}

void wma_injection_pre_stop_cleanup(void)
{
	unsigned long flags;

	if (!wma_injection_ctx.active)
		return;
	mutex_lock(&wma_injection_ctx.lifecycle_lock);
	spin_lock_irqsave(&wma_injection_ctx.lock, flags);
	wma_injection_ctx.paused = true;
	wma_injection_ctx.channel_change_paused = false;
	spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);
	flush_work(&wma_injection_ctx.work);
	if (!wma_injection_wait_for_refill()) {
		wma_warn("Timed out draining injection refill before WLAN stop");
	} else {
		mutex_lock(&wma_injection_ctx.helper_lock);
		if (!wma_injection_wait_for_idle())
			wma_warn("Timed out draining injection before WLAN stop");
		__wma_injection_destroy_helper(wma_injection_ctx.wma);
		mutex_unlock(&wma_injection_ctx.helper_lock);
	}
	mutex_unlock(&wma_injection_ctx.lifecycle_lock);
}

static void wma_injection_init(tp_wma_handle wma)
{
	qdf_mem_zero(&wma_injection_ctx, sizeof(wma_injection_ctx));
	spin_lock_init(&wma_injection_ctx.lock);
	mutex_init(&wma_injection_ctx.helper_lock);
	mutex_init(&wma_injection_ctx.lifecycle_lock);
	qdf_nbuf_queue_init(&wma_injection_ctx.pending);
	atomic_set(&wma_injection_ctx.refill_busy, 0);
	init_waitqueue_head(&wma_injection_ctx.refill_wait);
	INIT_WORK(&wma_injection_ctx.work, wma_injection_work);
	INIT_DELAYED_WORK(&wma_injection_ctx.reaper, wma_injection_reaper);
	wma_injection_ctx.wma = wma;
	wma_injection_ctx.active = true;
	schedule_delayed_work(&wma_injection_ctx.reaper, HZ);
}

static void wma_injection_deinit(tp_wma_handle wma)
{
	unsigned long flags;
	qdf_nbuf_t nbuf;
	int i;

	spin_lock_irqsave(&wma_injection_ctx.lock, flags);
	wma_injection_ctx.active = false;
	wma_injection_ctx.paused = true;
	wma_injection_ctx.channel_change_paused = false;
	spin_unlock_irqrestore(&wma_injection_ctx.lock, flags);
	cancel_delayed_work_sync(&wma_injection_ctx.reaper);
	cancel_work_sync(&wma_injection_ctx.work);
	mutex_lock(&wma_injection_ctx.lifecycle_lock);
	if (!wma_injection_wait_for_refill()) {
		wma_warn("Timed out draining injection refill during WMA deinit");
		wait_event(wma_injection_ctx.refill_wait,
			   !atomic_read_acquire(
				   &wma_injection_ctx.refill_busy));
	}
	mutex_lock(&wma_injection_ctx.helper_lock);
	if (!wma_injection_wait_for_idle())
		wma_warn("Timed out draining injection during WMA deinit");
	__wma_injection_destroy_helper(wma);
	mutex_unlock(&wma_injection_ctx.helper_lock);
	mutex_unlock(&wma_injection_ctx.lifecycle_lock);
	while ((nbuf = qdf_nbuf_queue_remove(&wma_injection_ctx.pending)))
		qdf_nbuf_free(nbuf);
	for (i = 0; i < WMA_INJECTION_SLOT_COUNT; i++) {
		bool direct_dp;

		spin_lock_bh(&wma_injection_ctx.lock);
		nbuf = wma_injection_ctx.slots[i].nbuf;
		direct_dp = wma_injection_ctx.slots[i].direct_dp;
		qdf_mem_zero(&wma_injection_ctx.slots[i],
			     sizeof(wma_injection_ctx.slots[i]));
		spin_unlock_bh(&wma_injection_ctx.lock);
		if (nbuf && !direct_dp)
			wma_injection_unmap_free(wma, nbuf);
	}
}
#endif /* FEATURE_FRAME_INJECTION_SUPPORT */
#ifdef FEATURE_FRAME_INJECTION_SUPPORT
	if (desc_id == WMA_MGMT_TX_INJECTION_DESC_ID) {
		qdf_nbuf_free(netbuf);
		return;
	}
#endif
#ifdef FEATURE_FRAME_INJECTION_SUPPORT
	if (QDF_NBUF_CB_MGMT_TXRX_DESC_ID(netbuf) ==
	    WMA_MGMT_TX_INJECTION_DESC_ID)
		return;
#endif

#ifdef FEATURE_FRAME_INJECTION_SUPPORT
	wma_injection_init(wma_handle);
#endif

#ifdef FEATURE_FRAME_INJECTION_SUPPORT
	wma_injection_deinit(wma_handle);
#endif
