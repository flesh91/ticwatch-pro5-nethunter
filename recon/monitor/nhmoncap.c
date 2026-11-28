/*
 * nhmoncap - мінімальний приймач кадрів через AF_PACKET для перевірки
 * режиму монітора без tcpdump/iw (Android, armv7, статичний бінарник).
 *
 * Нічого не передає в ефір: сокет лише читає. Це принципово, бо в стоковому
 * qca_cld3_wlan у net_device_ops монітора (wlan_mon_drv_ops) немає
 * ndo_start_xmit - передача через такий інтерфейс веде до виклику NULL.
 *
 * Режими:
 *   nhmoncap info  <ifname>
 *       надрукувати ifindex, тип ARPHRD і прапорці інтерфейсу (без захвату)
 *   nhmoncap cap   <ifname> <seconds> <out.pcap> [max_pcap_bytes]
 *       рахувати кадри N секунд, писати pcap, наприкінці рядок RESULT
 *   nhmoncap chan  <ifname> <channel|freq_mhz> <bw>
 *       запасний шлях задати канал монітора: приватний ioctl "setMonChan"
 *       (SIOCIWFIRSTPRIV+28, підкоманда 23); bw: 0 = 20 МГц
 *   nhmoncap selftest
 *       перевірка розбору radiotap/802.11 на вбудованому зразку
 *
 * Коди виходу cap: 0 - кадри є; 3 - жодного кадру; 1 - помилка.
 * Тип лінка 803 (ARPHRD_IEEE80211_RADIOTAP) очікується в режимі монітора.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <arpa/inet.h>
#include <net/if.h>
#include <linux/if_ether.h>
#include <linux/if_packet.h>

#ifndef ARPHRD_ETHER
#define ARPHRD_ETHER 1
#endif
#define NH_ARPHRD_IEEE80211          801
#define NH_ARPHRD_IEEE80211_PRISM    802
#define NH_ARPHRD_IEEE80211_RADIOTAP 803

#define NH_DLT_EN10MB             1
#define NH_DLT_IEEE802_11         105
#define NH_DLT_PRISM_HEADER       119
#define NH_DLT_IEEE802_11_RADIO   127
#define NH_DLT_USER0              147

/* wext: приватні ioctl драйвера (значення з include/uapi/linux/wireless.h) */
#define NH_SIOCIWFIRSTPRIV        0x8BE0
#define NH_PRIV_SET_TWO_INT       (NH_SIOCIWFIRSTPRIV + 28) /* WLAN_PRIV_SET_TWO_INT_GET_NONE */
#define NH_WE_SET_MON_MODE_CHAN   23

#define SNAPLEN        65535u
#define RXBUF_SIZE     65536
#define DEF_MAX_PCAP   (16u * 1024u * 1024u)
#define MAX_TA         256
#define MAX_FREQ       8

struct nh_iwreq {               /* розкладка struct iwreq: 16 + 16 байтів */
	char ifn[IFNAMSIZ];
	union {
		char    name[IFNAMSIZ];
		int32_t i[4];
	} u;
};

struct pcap_file_hdr {
	uint32_t magic;
	uint16_t ver_major;
	uint16_t ver_minor;
	int32_t  thiszone;
	uint32_t sigfigs;
	uint32_t snaplen;
	uint32_t linktype;
};

struct pcap_rec_hdr {
	uint32_t ts_sec;
	uint32_t ts_usec;
	uint32_t incl_len;
	uint32_t orig_len;
};

struct stats {
	unsigned long frames, bytes, outgoing_skipped, truncated;
	unsigned long rt_ok, rt_bad;
	unsigned long mgmt, ctrl, data, ext;
	unsigned long beacon, probe_req, probe_resp, auth, deauth, assoc, disassoc, action;
	unsigned long data_null, data_qos, data_protected, eapol;
	unsigned long badfcs;
	unsigned long sig_n;
	long sig_sum;
	int sig_min, sig_max;
	unsigned int n_freq;
	unsigned int freq[MAX_FREQ];
	unsigned long freq_cnt[MAX_FREQ];
	unsigned int n_ta;
	int ta_overflow;
	uint8_t ta[MAX_TA][6];
};

static volatile sig_atomic_t g_stop;

static void on_signal(int sig)
{
	(void)sig;
	g_stop = 1;
}

static uint64_t now_ms(void)
{
	struct timespec ts;

#ifdef CLOCK_BOOTTIME
	if (clock_gettime(CLOCK_BOOTTIME, &ts) == 0)
		return (uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u;
#endif
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u;
}

static uint16_t rd16(const uint8_t *p)
{
	return (uint16_t)(p[0] | (p[1] << 8));
}

static uint32_t rd32(const uint8_t *p)
{
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
	       ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static const char *arphrd_name(int t)
{
	switch (t) {
	case ARPHRD_ETHER:                 return "ETHER";
	case NH_ARPHRD_IEEE80211:          return "IEEE80211";
	case NH_ARPHRD_IEEE80211_PRISM:    return "IEEE80211_PRISM";
	case NH_ARPHRD_IEEE80211_RADIOTAP: return "IEEE80211_RADIOTAP";
	default:                           return "OTHER";
	}
}

static uint32_t arphrd_to_dlt(int t)
{
	switch (t) {
	case ARPHRD_ETHER:                 return NH_DLT_EN10MB;
	case NH_ARPHRD_IEEE80211:          return NH_DLT_IEEE802_11;
	case NH_ARPHRD_IEEE80211_PRISM:    return NH_DLT_PRISM_HEADER;
	case NH_ARPHRD_IEEE80211_RADIOTAP: return NH_DLT_IEEE802_11_RADIO;
	default:                           return NH_DLT_USER0;
	}
}

static void note_freq(struct stats *st, unsigned int f)
{
	unsigned int i;

	for (i = 0; i < st->n_freq; i++) {
		if (st->freq[i] == f) {
			st->freq_cnt[i]++;
			return;
		}
	}
	if (st->n_freq < MAX_FREQ) {
		st->freq[st->n_freq] = f;
		st->freq_cnt[st->n_freq] = 1;
		st->n_freq++;
	}
}

static void note_ta(struct stats *st, const uint8_t *mac)
{
	unsigned int i;

	for (i = 0; i < st->n_ta; i++)
		if (memcmp(st->ta[i], mac, 6) == 0)
			return;
	if (st->n_ta < MAX_TA) {
		memcpy(st->ta[st->n_ta], mac, 6);
		st->n_ta++;
	} else {
		st->ta_overflow = 1;
	}
}

/*
 * Розбір radiotap: повертає довжину заголовка або 0, якщо він некоректний.
 * Дістає лише перші поля (TSFT, FLAGS, RATE, CHANNEL, FHSS, DBM_ANTSIGNAL) -
 * саме їх і в такому порядку пише qdf_nbuf_update_radiotap() драйвера.
 */
static unsigned int parse_radiotap(const uint8_t *p, unsigned int len,
				   struct stats *st)
{
	unsigned int it_len, off, word;
	uint32_t present;

	if (len < 8 || p[0] != 0)
		return 0;
	it_len = rd16(p + 2);
	if (it_len < 8 || it_len > len)
		return 0;

	present = rd32(p + 4);
	off = 8;
	word = present;
	while (word & 0x80000000u) {            /* розширені бітові маски */
		if (off + 4 > it_len)
			return 0;
		word = rd32(p + off);
		off += 4;
	}

	if (present & (1u << 0)) {              /* TSFT: u64, вирівнювання 8 */
		off = (off + 7u) & ~7u;
		off += 8;
	}
	if (present & (1u << 1)) {              /* FLAGS: u8 */
		if (off + 1 <= it_len && (p[off] & 0x40))
			st->badfcs++;
		off += 1;
	}
	if (present & (1u << 2))                /* RATE: u8 */
		off += 1;
	if (present & (1u << 3)) {              /* CHANNEL: u16 freq, u16 flags */
		off = (off + 1u) & ~1u;
		if (off + 4 <= it_len)
			note_freq(st, rd16(p + off));
		off += 4;
	}
	if (present & (1u << 4)) {              /* FHSS: u16 */
		off = (off + 1u) & ~1u;
		off += 2;
	}
	if (present & (1u << 5)) {              /* DBM_ANTSIGNAL: s8 */
		if (off + 1 <= it_len) {
			int s = (int8_t)p[off];

			if (st->sig_n == 0 || s < st->sig_min)
				st->sig_min = s;
			if (st->sig_n == 0 || s > st->sig_max)
				st->sig_max = s;
			st->sig_sum += s;
			st->sig_n++;
		}
	}
	return it_len;
}

static void classify_80211(const uint8_t *p, unsigned int len, struct stats *st)
{
	unsigned int fc, type, subtype, hdrlen;
	static const uint8_t llc_eapol[8] = {
		0xaa, 0xaa, 0x03, 0x00, 0x00, 0x00, 0x88, 0x8e
	};

	if (len < 10)
		return;
	fc = rd16(p);
	if (fc & 0x0003)                        /* версія протоколу має бути 0 */
		return;
	type = (fc >> 2) & 3u;
	subtype = (fc >> 4) & 0xfu;

	if (len >= 16)                          /* є addr2 (адреса передавача) */
		note_ta(st, p + 10);

	switch (type) {
	case 0:
		st->mgmt++;
		switch (subtype) {
		case 0: case 1: case 2: case 3: st->assoc++; break;
		case 4:  st->probe_req++; break;
		case 5:  st->probe_resp++; break;
		case 8:  st->beacon++; break;
		case 10: st->disassoc++; break;
		case 11: st->auth++; break;
		case 12: st->deauth++; break;
		case 13: case 14: st->action++; break;
		default: break;
		}
		break;
	case 1:
		st->ctrl++;
		break;
	case 2:
		st->data++;
		if (subtype & 0x4) {            /* без корисного навантаження */
			st->data_null++;
			break;
		}
		if (subtype & 0x8)
			st->data_qos++;
		if (fc & 0x4000) {              /* Protected Frame */
			st->data_protected++;
			break;
		}
		hdrlen = 24;
		if ((fc & 0x0300) == 0x0300)    /* ToDS і FromDS: є addr4 */
			hdrlen += 6;
		if (subtype & 0x8) {
			hdrlen += 2;
			if (fc & 0x8000)        /* +HTC */
				hdrlen += 4;
		}
		if (len >= hdrlen + 8 && memcmp(p + hdrlen, llc_eapol, 8) == 0)
			st->eapol++;
		break;
	default:
		st->ext++;
		break;
	}
}

static void account(const uint8_t *p, unsigned int caplen, int arphrd,
		    struct stats *st)
{
	unsigned int rt;

	if (arphrd == NH_ARPHRD_IEEE80211_RADIOTAP) {
		rt = parse_radiotap(p, caplen, st);
		if (!rt) {
			st->rt_bad++;
			return;
		}
		st->rt_ok++;
		classify_80211(p + rt, caplen - rt, st);
	} else if (arphrd == NH_ARPHRD_IEEE80211) {
		classify_80211(p, caplen, st);
	}
}

static int if_query(int fd, const char *ifname, int *ifindex, int *arphrd,
		    unsigned int *flags)
{
	struct ifreq ifr;

	memset(&ifr, 0, sizeof(ifr));
	strncpy(ifr.ifr_name, ifname, IFNAMSIZ - 1);
	if (ioctl(fd, SIOCGIFINDEX, &ifr) < 0) {
		fprintf(stderr, "nhmoncap: SIOCGIFINDEX %s: %s\n", ifname,
			strerror(errno));
		return -1;
	}
	*ifindex = ifr.ifr_ifindex;

	memset(&ifr, 0, sizeof(ifr));
	strncpy(ifr.ifr_name, ifname, IFNAMSIZ - 1);
	if (ioctl(fd, SIOCGIFHWADDR, &ifr) < 0) {
		fprintf(stderr, "nhmoncap: SIOCGIFHWADDR %s: %s\n", ifname,
			strerror(errno));
		return -1;
	}
	*arphrd = ifr.ifr_hwaddr.sa_family;

	memset(&ifr, 0, sizeof(ifr));
	strncpy(ifr.ifr_name, ifname, IFNAMSIZ - 1);
	if (ioctl(fd, SIOCGIFFLAGS, &ifr) < 0) {
		fprintf(stderr, "nhmoncap: SIOCGIFFLAGS %s: %s\n", ifname,
			strerror(errno));
		return -1;
	}
	*flags = (unsigned int)(unsigned short)ifr.ifr_flags;
	return 0;
}

static void print_if(const char *ifname, int ifindex, int arphrd,
		     unsigned int flags)
{
	printf("IFINFO if=%s ifindex=%d arphrd=%d arphrd_name=%s flags=0x%x up=%d running=%d radiotap=%d\n",
	       ifname, ifindex, arphrd, arphrd_name(arphrd), flags,
	       (flags & IFF_UP) ? 1 : 0, (flags & IFF_RUNNING) ? 1 : 0,
	       arphrd == NH_ARPHRD_IEEE80211_RADIOTAP ? 1 : 0);
	fflush(stdout);
}

static int cmd_info(const char *ifname)
{
	int fd, ifindex, arphrd;
	unsigned int flags;

	/* той самий тип сокета, що й для захвату: перевіряє і права */
	fd = socket(AF_PACKET, SOCK_RAW, htons(ETH_P_ALL));
	if (fd < 0) {
		fprintf(stderr, "nhmoncap: socket(AF_PACKET): %s\n",
			strerror(errno));
		return 1;
	}
	if (if_query(fd, ifname, &ifindex, &arphrd, &flags) < 0) {
		close(fd);
		return 1;
	}
	print_if(ifname, ifindex, arphrd, flags);
	close(fd);
	return 0;
}

static void print_result(const char *ifname, int arphrd, unsigned int secs,
			 const struct stats *st, unsigned long kdrops,
			 unsigned long written, const char *reason)
{
	unsigned int i;

	printf("RESULT if=%s arphrd=%d radiotap=%d secs=%u frames=%lu bytes=%lu",
	       ifname, arphrd, arphrd == NH_ARPHRD_IEEE80211_RADIOTAP ? 1 : 0,
	       secs, st->frames, st->bytes);
	printf(" rt_ok=%lu rt_bad=%lu mgmt=%lu ctrl=%lu data=%lu ext=%lu",
	       st->rt_ok, st->rt_bad, st->mgmt, st->ctrl, st->data, st->ext);
	printf(" beacon=%lu probe_req=%lu probe_resp=%lu auth=%lu deauth=%lu assoc=%lu disassoc=%lu action=%lu",
	       st->beacon, st->probe_req, st->probe_resp, st->auth, st->deauth,
	       st->assoc, st->disassoc, st->action);
	printf(" data_null=%lu data_qos=%lu data_protected=%lu eapol=%lu badfcs=%lu",
	       st->data_null, st->data_qos, st->data_protected, st->eapol,
	       st->badfcs);
	printf(" distinct_ta=%u%s", st->n_ta, st->ta_overflow ? "+" : "");
	printf(" freqs=");
	if (!st->n_freq)
		printf("none");
	for (i = 0; i < st->n_freq; i++)
		printf("%s%u:%lu", i ? "," : "", st->freq[i], st->freq_cnt[i]);
	if (st->sig_n)
		printf(" sig_min=%d sig_max=%d sig_avg=%ld", st->sig_min,
		       st->sig_max, st->sig_sum / (long)st->sig_n);
	else
		printf(" sig_min=na sig_max=na sig_avg=na");
	printf(" outgoing_skipped=%lu truncated=%lu kernel_drops=%lu pcap_bytes=%lu stop=%s\n",
	       st->outgoing_skipped, st->truncated, kdrops, written, reason);
	fflush(stdout);
}

static int cmd_cap(const char *ifname, unsigned int secs, const char *out,
		   unsigned long max_pcap)
{
	static uint8_t buf[RXBUF_SIZE];
	static char filebuf[65536];
	struct sockaddr_ll sll;
	struct pcap_file_hdr fh;
	struct pcap_rec_hdr rh;
	struct tpacket_stats tps;
	struct stats st;
	struct sigaction sa;
	struct pollfd pfd;
	struct timespec rt;
	socklen_t slen;
	FILE *fp = NULL;
	uint64_t t0, t_end, t_now, t_tick;
	unsigned long written = 0, kdrops = 0;
	unsigned int flags, caplen;
	int fd, ifindex, arphrd, rcvbuf, n, pcap_full = 0;
	const char *reason = "time";
	ssize_t r;

	memset(&st, 0, sizeof(st));
	memset(&sa, 0, sizeof(sa));
	sa.sa_handler = on_signal;
	sigaction(SIGINT, &sa, NULL);
	sigaction(SIGTERM, &sa, NULL);
	signal(SIGPIPE, SIG_IGN);
	signal(SIGHUP, SIG_IGN);

	fd = socket(AF_PACKET, SOCK_RAW, htons(ETH_P_ALL));
	if (fd < 0) {
		fprintf(stderr, "nhmoncap: socket(AF_PACKET): %s\n",
			strerror(errno));
		return 1;
	}
	if (if_query(fd, ifname, &ifindex, &arphrd, &flags) < 0) {
		close(fd);
		return 1;
	}
	print_if(ifname, ifindex, arphrd, flags);
	if (arphrd != NH_ARPHRD_IEEE80211_RADIOTAP)
		printf("WARN link type is %d, not 803: interface is not a radiotap monitor\n",
		       arphrd);
	if (!(flags & IFF_UP))
		printf("WARN interface is not UP\n");

	rcvbuf = 2 * 1024 * 1024;
#ifdef SO_RCVBUFFORCE
	if (setsockopt(fd, SOL_SOCKET, SO_RCVBUFFORCE, &rcvbuf, sizeof(rcvbuf)) < 0)
#endif
		setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvbuf, sizeof(rcvbuf));

	memset(&sll, 0, sizeof(sll));
	sll.sll_family = AF_PACKET;
	sll.sll_protocol = htons(ETH_P_ALL);
	sll.sll_ifindex = ifindex;
	if (bind(fd, (struct sockaddr *)&sll, sizeof(sll)) < 0) {
		fprintf(stderr, "nhmoncap: bind %s: %s\n", ifname,
			strerror(errno));
		close(fd);
		return 1;
	}

	if (out && strcmp(out, "-") != 0) {
		fp = fopen(out, "wb");
		if (!fp) {
			fprintf(stderr, "nhmoncap: fopen %s: %s\n", out,
				strerror(errno));
			close(fd);
			return 1;
		}
		setvbuf(fp, filebuf, _IOFBF, sizeof(filebuf));
		fh.magic = 0xa1b2c3d4u;
		fh.ver_major = 2;
		fh.ver_minor = 4;
		fh.thiszone = 0;
		fh.sigfigs = 0;
		fh.snaplen = SNAPLEN;
		fh.linktype = arphrd_to_dlt(arphrd);
		fwrite(&fh, sizeof(fh), 1, fp);
		written = sizeof(fh);
	}

	t0 = now_ms();
	t_end = t0 + (uint64_t)secs * 1000u;
	t_tick = t0 + 5000u;
	pfd.fd = fd;
	pfd.events = POLLIN;

	while (!g_stop) {
		t_now = now_ms();
		if (t_now >= t_end)
			break;
		if (t_now >= t_tick) {
			printf("PROGRESS t=%lu frames=%lu bytes=%lu\n",
			       (unsigned long)((t_now - t0) / 1000u), st.frames,
			       st.bytes);
			fflush(stdout);
			if (fp)
				fflush(fp);
			t_tick += 5000u;
		}
		n = poll(&pfd, 1, 200);
		if (n < 0) {
			if (errno == EINTR)
				continue;
			fprintf(stderr, "nhmoncap: poll: %s\n", strerror(errno));
			reason = "poll_error";
			break;
		}
		if (n == 0)
			continue;
		if (pfd.revents & (POLLERR | POLLHUP | POLLNVAL)) {
			int soerr = 0;
			socklen_t l = sizeof(soerr);

			getsockopt(fd, SOL_SOCKET, SO_ERROR, &soerr, &l);
			fprintf(stderr, "nhmoncap: socket error: %s\n",
				strerror(soerr));
			if (soerr == ENETDOWN || soerr == ENODEV || soerr == ENXIO) {
				reason = "iface_down";
				break;
			}
			if (!(pfd.revents & POLLIN))
				continue;
		}

		slen = sizeof(sll);
		r = recvfrom(fd, buf, sizeof(buf), MSG_TRUNC | MSG_DONTWAIT,
			     (struct sockaddr *)&sll, &slen);
		if (r < 0) {
			if (errno == EAGAIN || errno == EINTR)
				continue;
			if (errno == ENETDOWN || errno == ENODEV || errno == ENXIO) {
				reason = "iface_down";
				break;
			}
			fprintf(stderr, "nhmoncap: recvfrom: %s\n",
				strerror(errno));
			reason = "recv_error";
			break;
		}
		if (sll.sll_pkttype == PACKET_OUTGOING) {
			st.outgoing_skipped++;
			continue;
		}
		caplen = (unsigned int)r;
		if (caplen > sizeof(buf)) {
			caplen = sizeof(buf);
			st.truncated++;
		}
		if (caplen > SNAPLEN)
			caplen = SNAPLEN;

		st.frames++;
		st.bytes += (unsigned long)r;
		account(buf, caplen, arphrd, &st);

		if (fp && !pcap_full) {
			if (written + sizeof(rh) + caplen > max_pcap) {
				pcap_full = 1;
				printf("WARN pcap size limit reached, counting only\n");
			} else {
				clock_gettime(CLOCK_REALTIME, &rt);
				rh.ts_sec = (uint32_t)rt.tv_sec;
				rh.ts_usec = (uint32_t)(rt.tv_nsec / 1000);
				rh.incl_len = caplen;
				rh.orig_len = (uint32_t)r;
				fwrite(&rh, sizeof(rh), 1, fp);
				fwrite(buf, 1, caplen, fp);
				written += sizeof(rh) + caplen;
			}
		}
	}
	if (g_stop)
		reason = "signal";

	slen = sizeof(tps);
	memset(&tps, 0, sizeof(tps));
	if (getsockopt(fd, SOL_PACKET, PACKET_STATISTICS, &tps, &slen) == 0)
		kdrops = tps.tp_drops;

	if (fp) {
		fflush(fp);
		fclose(fp);
	}
	close(fd);

	print_result(ifname, arphrd, (unsigned int)((now_ms() - t0) / 1000u),
		     &st, kdrops, written, reason);
	return st.frames ? 0 : 3;
}

static int cmd_chan(const char *ifname, int chan, int bw)
{
	struct nh_iwreq wrq;
	int fd;

	fd = socket(AF_INET, SOCK_DGRAM, 0);
	if (fd < 0) {
		fprintf(stderr, "nhmoncap: socket(AF_INET): %s\n",
			strerror(errno));
		return 1;
	}
	memset(&wrq, 0, sizeof(wrq));
	strncpy(wrq.ifn, ifname, IFNAMSIZ - 1);
	wrq.u.i[0] = NH_WE_SET_MON_MODE_CHAN;   /* підкоманда */
	wrq.u.i[1] = chan;                      /* номер каналу або МГц (>256) */
	wrq.u.i[2] = bw;                        /* enum phy_ch_width: 0 = 20 МГц */
	if (ioctl(fd, NH_PRIV_SET_TWO_INT, &wrq) < 0) {
		fprintf(stderr, "nhmoncap: setMonChan ioctl: %s\n",
			strerror(errno));
		close(fd);
		return 1;
	}
	close(fd);
	printf("CHAN if=%s value=%d bw=%d via=setMonChan rc=0\n", ifname, chan, bw);
	return 0;
}

static int cmd_selftest(void)
{
	/*
	 * radiotap як у qdf_nbuf_update_radiotap(): TSFT, FLAGS, RATE, CHANNEL,
	 * DBM_ANTSIGNAL, DBM_ANTNOISE, ANTENNA; далі beacon і QoS-data з EAPOL.
	 */
	static const uint8_t rtap[] = {
		0x00, 0x00, 0x18, 0x00,                 /* версія, pad, довжина 24 */
		0x6f, 0x00, 0x00, 0x00,                 /* present: біти 0,1,2,3,5,6 */
		0x11, 0x22, 0x33, 0x44, 0x00, 0x00, 0x00, 0x00, /* TSFT */
		0x00,                                   /* FLAGS */
		0x02,                                   /* RATE 1 Мбіт/с */
		0x94, 0x09,                             /* 2452 МГц */
		0xa0, 0x00,                             /* прапорці каналу */
		0xc9,                                   /* -55 дБм */
		0xa0,                                   /* шум -96 дБм */
	};
	static const uint8_t beacon[] = {
		0x80, 0x00, 0x00, 0x00,
		0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
		0x02, 0x00, 0x00, 0x00, 0x00, 0x01,
		0x02, 0x00, 0x00, 0x00, 0x00, 0x01,
		0x10, 0x00,
		0, 0, 0, 0, 0, 0, 0, 0, 0x64, 0x00, 0x01, 0x04,
	};
	static const uint8_t eapol[] = {
		0x88, 0x02, 0x00, 0x00,                 /* QoS data, FromDS */
		0x02, 0x00, 0x00, 0x00, 0x00, 0x02,
		0x02, 0x00, 0x00, 0x00, 0x00, 0x01,
		0x02, 0x00, 0x00, 0x00, 0x00, 0x01,
		0x20, 0x00,
		0x00, 0x00,                             /* QoS control */
		0xaa, 0xaa, 0x03, 0x00, 0x00, 0x00, 0x88, 0x8e,
		0x02, 0x03, 0x00, 0x5f,
	};
	uint8_t f[256];
	struct stats st;
	int ok = 1;

	memset(&st, 0, sizeof(st));
	memcpy(f, rtap, sizeof(rtap));
	memcpy(f + sizeof(rtap), beacon, sizeof(beacon));
	account(f, sizeof(rtap) + sizeof(beacon), NH_ARPHRD_IEEE80211_RADIOTAP, &st);
	memcpy(f + sizeof(rtap), eapol, sizeof(eapol));
	account(f, sizeof(rtap) + sizeof(eapol), NH_ARPHRD_IEEE80211_RADIOTAP, &st);
	f[0] = 1;                                       /* зіпсована версія */
	account(f, sizeof(rtap) + sizeof(eapol), NH_ARPHRD_IEEE80211_RADIOTAP, &st);

	if (st.rt_ok != 2 || st.rt_bad != 1) ok = 0;
	if (st.mgmt != 1 || st.beacon != 1) ok = 0;
	if (st.data != 1 || st.data_qos != 1 || st.eapol != 1) ok = 0;
	if (st.n_freq != 1 || st.freq[0] != 2452 || st.freq_cnt[0] != 2) ok = 0;
	if (st.sig_n != 2 || st.sig_min != -55 || st.sig_max != -55) ok = 0;
	if (st.n_ta != 1 || st.badfcs != 0) ok = 0;
	if (sizeof(struct nh_iwreq) != 32) ok = 0;
	if (sizeof(struct pcap_file_hdr) != 24 || sizeof(struct pcap_rec_hdr) != 16) ok = 0;

	printf("SELFTEST %s rt_ok=%lu rt_bad=%lu beacon=%lu eapol=%lu freq=%u sig=%d ta=%u iwreq=%u\n",
	       ok ? "PASS" : "FAIL", st.rt_ok, st.rt_bad, st.beacon, st.eapol,
	       st.n_freq ? st.freq[0] : 0, st.sig_n ? st.sig_min : 0, st.n_ta,
	       (unsigned int)sizeof(struct nh_iwreq));
	return ok ? 0 : 1;
}

static void usage(void)
{
	fprintf(stderr,
		"usage:\n"
		"  nhmoncap info <ifname>\n"
		"  nhmoncap cap <ifname> <seconds> <out.pcap|-> [max_pcap_bytes]\n"
		"  nhmoncap chan <ifname> <channel|freq_mhz> <bw>\n"
		"  nhmoncap selftest\n");
}

int main(int argc, char **argv)
{
	if (argc >= 2 && strcmp(argv[1], "selftest") == 0)
		return cmd_selftest();

	if (argc == 3 && strcmp(argv[1], "info") == 0)
		return cmd_info(argv[2]);

	if ((argc == 5 || argc == 6) && strcmp(argv[1], "cap") == 0) {
		long secs = strtol(argv[3], NULL, 10);
		unsigned long max_pcap = DEF_MAX_PCAP;

		if (secs < 1 || secs > 3600) {
			fprintf(stderr, "nhmoncap: seconds must be 1..3600\n");
			return 1;
		}
		if (argc == 6) {
			max_pcap = strtoul(argv[5], NULL, 10);
			if (max_pcap < 4096)
				max_pcap = 4096;
		}
		return cmd_cap(argv[2], (unsigned int)secs, argv[4], max_pcap);
	}

	if (argc == 5 && strcmp(argv[1], "chan") == 0)
		return cmd_chan(argv[2], atoi(argv[3]), atoi(argv[4]));

	usage();
	return 1;
}
