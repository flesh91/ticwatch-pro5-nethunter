#ifdef FEATURE_FRAME_INJECTION_SUPPORT
		wlan_hdd_netif_queue_control(
			adapter, WLAN_START_ALL_NETIF_QUEUE_N_CARRIER,
			WLAN_CONTROL_PATH);
#endif
	if (ret) {
		clear_bit(DEVICE_IFACE_OPENED, &adapter->event_flags);
		return ret;
	set_bit(DEVICE_IFACE_OPENED, &adapter->event_flags);
#ifdef FEATURE_FRAME_INJECTION_SUPPORT
	wlan_hdd_netif_queue_control(adapter,
				     WLAN_START_ALL_NETIF_QUEUE_N_CARRIER,
				     WLAN_CONTROL_PATH);
#endif
	param.policy = BBM_DRIVER_MODE_POLICY;
	param.policy_info.driver_mode = QDF_GLOBAL_MONITOR_MODE;
	ucfg_dp_bbm_apply_independent_policy(hdd_ctx->psoc, &param);
	ucfg_dp_set_current_throughput_level(hdd_ctx->psoc,
					     PLD_BUS_WIDTH_VERY_HIGH);

	return 0;
	.ndo_start_xmit = hdd_hard_start_xmit,
	case QDF_MONITOR_MODE:
		return false;
	QDF_STATUS status;

	if (!hdd_ctx->adapter_ops_wq) {
		hdd_exit();
	}

	status = hdd_monitor_restore_work_init(hdd_ctx);
	if (QDF_IS_STATUS_ERROR(status)) {
		qdf_destroy_workqueue(0, hdd_ctx->adapter_ops_wq);
		hdd_ctx->adapter_ops_wq = NULL;
		hdd_exit();
		return status;
	}
	if (!hdd_ctx->adapter_ops_wq) {
		hdd_exit();
		return;
	}

	hdd_monitor_restore_work_deinit(hdd_ctx);
	hdd_ctx->adapter_ops_wq = NULL;
#if defined(CONFIG_WIRELESS_EXT) && defined(FEATURE_FRAME_INJECTION_SUPPORT)
static int hdd_monitor_wext_giwname(struct net_device *dev,
				    struct iw_request_info *info,
				    union iwreq_data *wrqu, char *extra)
{
	strscpy(wrqu->name, "IEEE 802.11", IFNAMSIZ);

	return 0;
}

static int hdd_monitor_wext_giwmode(struct net_device *dev,
				    struct iw_request_info *info,
				    union iwreq_data *wrqu, char *extra)
{
	struct hdd_adapter *adapter = WLAN_HDD_GET_PRIV_PTR(dev);
	int ret;

	ret = hdd_validate_adapter(adapter);
	if (ret)
		return -EINVAL;

	wrqu->mode = adapter->device_mode == QDF_MONITOR_MODE ?
		IW_MODE_MONITOR : IW_MODE_INFRA;
	return 0;
}

static int hdd_monitor_wext_giwfreq(struct net_device *dev,
				    struct iw_request_info *info,
				    union iwreq_data *wrqu, char *extra)
{
	struct hdd_adapter *adapter = WLAN_HDD_GET_PRIV_PTR(dev);
	struct hdd_monitor_ctx *mon_ctx;
	int ret;

	ret = hdd_validate_adapter(adapter);
	if (ret || adapter->device_mode != QDF_MONITOR_MODE ||
	    !adapter->deflink)
		return -EINVAL;

	mon_ctx = WLAN_HDD_GET_MONITOR_CTX_PTR(adapter->deflink);
	if (!mon_ctx->freq)
		return -ENODATA;

	wrqu->freq.m = mon_ctx->freq;
	wrqu->freq.e = 6;

	return 0;
}

static const iw_handler hdd_monitor_wext_handlers[] = {
	[IW_IOCTL_IDX(SIOCGIWNAME)] = hdd_monitor_wext_giwname,
	[IW_IOCTL_IDX(SIOCGIWFREQ)] = hdd_monitor_wext_giwfreq,
	[IW_IOCTL_IDX(SIOCGIWMODE)] = hdd_monitor_wext_giwmode,
};

static const struct iw_handler_def hdd_monitor_wext_handler_def = {
	.num_standard = QDF_ARRAY_SIZE(hdd_monitor_wext_handlers),
	.standard = hdd_monitor_wext_handlers,
};

static void hdd_register_monitor_wext(struct net_device *dev)
{
	dev->wireless_handlers = &hdd_monitor_wext_handler_def;
}
#else
static inline void hdd_register_monitor_wext(struct net_device *dev)
{
}
#endif

	if (adapter->device_mode == QDF_MONITOR_MODE)
		hdd_register_monitor_wext(adapter->dev);
	else
		hdd_register_wext(adapter->dev);
		wma_injection_pre_stop_cleanup();