#ifdef FEATURE_FRAME_INJECTION_SUPPORT
		/* WCN7750 normally suppresses these FP frames to avoid duplicates. */
		if (hal_get_target_type(soc->hal_soc) == TARGET_TYPE_WCN7750)
			pfilter->tlv_filter.fp_mgmt_filter = FILTER_MGMT_ALL;
#endif
