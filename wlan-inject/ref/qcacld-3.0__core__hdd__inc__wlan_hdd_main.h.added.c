 * @monitor_restore_work: work that reopens a station preserved for monitor use
 * @monitor_restore_work_status: initialization state of monitor restore work
 * @monitor_restore_iface: name of the preserved station interface
 * @monitor_restore_pending: whether a preserved station needs reopening
#ifdef FEATURE_FRAME_INJECTION_SUPPORT
	qdf_work_t monitor_restore_work;
	enum hdd_work_status monitor_restore_work_status;
	char monitor_restore_iface[IFNAMSIZ];
	bool monitor_restore_pending;
#endif