static int hdd_wext_giwfreq(struct net_device *dev,
			    struct iw_request_info *info,
			    struct iw_freq *freq, char *extra)
{
	struct hdd_adapter *adapter = WLAN_HDD_GET_PRIV_PTR(dev);
	struct hdd_monitor_ctx *mon_ctx;
	struct hdd_station_ctx *sta_ctx;
	qdf_freq_t chan_freq = 0;

	if (hdd_validate_adapter(adapter))
		return -EINVAL;

	switch (adapter->device_mode) {
	case QDF_MONITOR_MODE:
		mon_ctx = WLAN_HDD_GET_MONITOR_CTX_PTR(adapter->deflink);
		chan_freq = mon_ctx->freq;
		break;
	case QDF_STA_MODE:
	case QDF_P2P_CLIENT_MODE:
		sta_ctx = WLAN_HDD_GET_STATION_CTX_PTR(adapter->deflink);
		chan_freq = sta_ctx->conn_info.chan_freq;
		break;
	default:
		return -EOPNOTSUPP;
	}

	if (!chan_freq)
		return -ENODATA;

	freq->m = chan_freq;
	freq->e = 6;

	return 0;
}

/* Aircrack-ng reads SIOCGIWFREQ instead of the nl80211 chandef. */
static const iw_handler we_standard[] = {
	[IW_IOCTL_IDX(SIOCGIWFREQ)] = (iw_handler)hdd_wext_giwfreq,
};

	.num_standard = QDF_ARRAY_SIZE(we_standard),
	.standard = we_standard,