		struct scheduler_msg mon_msg = {0};


		/* A monitor no-op still has a synchronous cfg80211 waiter. */
		if (session_entry->bssType == eSIR_MONITOR_MODE) {
			mon_msg.type = eWNI_SME_MONITOR_MODE_VDEV_UP;
			mon_msg.bodyval = session_entry->vdev_id;
			if (QDF_IS_STATUS_ERROR(scheduler_post_message(
				    QDF_MODULE_ID_PE, QDF_MODULE_ID_SME,
				    QDF_MODULE_ID_SME, &mon_msg)))
				pe_err("Failed to acknowledge unchanged monitor channel");
		}