#ifdef FEATURE_FRAME_INJECTION_SUPPORT
QDF_STATUS hdd_monitor_restore_work_init(struct hdd_context *hdd_ctx);
void hdd_monitor_restore_work_deinit(struct hdd_context *hdd_ctx);
#else
static inline QDF_STATUS
hdd_monitor_restore_work_init(struct hdd_context *hdd_ctx)
{
	return QDF_STATUS_SUCCESS;
}

static inline void
hdd_monitor_restore_work_deinit(struct hdd_context *hdd_ctx)
{
}
#endif
