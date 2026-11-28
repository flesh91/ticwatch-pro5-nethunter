#ifdef FEATURE_FRAME_INJECTION_SUPPORT
#define DP_TX_INJECTION_DESC_PREFIX 0xf000

static inline bool dp_tx_is_injection_nbuf(qdf_nbuf_t nbuf)
{
	return (QDF_NBUF_CB_MGMT_TXRX_DESC_ID(nbuf) &
		DP_TX_INJECTION_DESC_PREFIX) == DP_TX_INJECTION_DESC_PREFIX;
}

extern bool wma_injection_dp_complete(void *wma_context, qdf_nbuf_t nbuf,
				      int32_t status);
#endif

#ifdef FEATURE_FRAME_INJECTION_SUPPORT
	if (dp_tx_is_injection_nbuf(nbuf))
		wma_injection_dp_complete(NULL, nbuf, 0);
#endif

#ifdef FEATURE_FRAME_INJECTION_SUPPORT
	if (dp_tx_is_injection_nbuf(nbuf))
		wma_injection_dp_complete(NULL, nbuf, ts->status);
#endif
