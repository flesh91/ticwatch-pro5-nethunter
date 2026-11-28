	if (qdf_unlikely(msdu_info->htt.info.frame_type == htt_pkt_type_mgmt)) {
		if (!pdev->mgmt_pool) {
			ol_txrx_err("management tx pool unavailable");
			return NULL;
		}

	}

	return ol_tx_desc_alloc(pdev, vdev, vdev->pool);