	if (pdev->mgmt_pool)
		return;

	if (!pdev->mgmt_pool)
		return;

	pdev->mgmt_pool = NULL;
static bool ol_tx_needs_global_mgmt_pool(void)
{
#ifdef FEATURE_FRAME_INJECTION_SUPPORT
	return true;
#else
	return !ol_tx_get_is_mgmt_over_wmi_enabled();
#endif
}

	if (ol_tx_needs_global_mgmt_pool())
	if (ol_tx_needs_global_mgmt_pool())
	if (ol_tx_needs_global_mgmt_pool())