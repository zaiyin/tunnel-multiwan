#!/bin/sh
# setup-net.sh - routing table, ip rule, dan nftables untuk Tunnel MultiWAN
# Pemakaian: setup-net.sh up|down
#   up:   buat tabel routing per WAN + ip rule + tabel nft inet tmw (TPROXY, blokir 53)
#   down: hapus semuanya
# Butuh: ip (ip-full), nft, ubus, uci, /lib/functions/network.sh, tmw-lib.sh

. /lib/functions.sh
. /lib/functions/network.sh
LIBEXEC="${TMW_LIBEXEC:-/usr/libexec/tunnel-multiwan}"
. "$LIBEXEC/tmw-lib.sh"

NFT_FILE="/var/etc/tunnel-multiwan/tmw.nft"
TPROXY_MARK=1
TPROXY_TABLE=99

config_load tunnel-multiwan || { tmw_log "ERROR: tidak bisa memuat UCI"; exit 1; }
config_get LAN_IFACE global lan_iface br-lan
# v1.0.0-11: DNS LAN lewat https-dns-proxy (127.0.0.1:5053/:5054), bukan
# Xray 5353/5354 lagi. Port tetap (default paket https-dns-proxy).
# v1.0.0-14: redirect NAT LAN TIDAK boleh ke :5053 — `redirect` mengarah
# ke IP interface router (10.0.0.1), sedangkan https-dns-proxy HANYA
# listen di 127.0.0.1:5053, jadi query LAN ke 10.0.0.1:5053 tidak ada
# yang menjawab (DNS_PROBE_POSSIBLE) padahal health check dari router
# sendiri ke 127.0.0.1:5053 lolos. Redirect ke :53 (dnsmasq) saja, lalu
# dnsmasq meneruskan ke resolver loopback 5053/5054. Resolver tetap
# loopback-only, tidak perlu dibuka ke LAN.
DNS_PORT=5053
config_get TPROXY_PORT global tproxy_port 12345
config_get_bool DNS_ENABLED dns enabled 1
config_get_bool BLOCK53 dns block_port53 1
config_get_bool REDIRECT53 dns redirect_lan53 1
# Blokir DoH/DoT klien LAN (2026-12-24): Secure DNS browser/aplikasi
# bypass hijack port 53 lewat 8.8.8.8:443 (DoH) / port 853 (DoT).
# Default ON; hanya trafik masuk dari LAN, upstream router sendiri
# (https-dns-proxy/Xray, origin lokal) tidak kena.
config_get_bool BLOCK_DOH_DOT dns block_doh_dot 1

# ---------- WAN: tabel routing + ip rule ----------
_wan_up_cb() {
	# arg: sec mark table mode node in_lb
	local sec="$1" mark="$2" table="$3" mode="$4" node="$5" in_lb="$6"
	local dev gw iface
	# Cara PassWall2: pakai nama device dari UCI (misal wwan0), BUKAN nama
	# network interface. network_get_device/gateway memakai nama network
	# (misal 'wan'), yang di router ini tidak terdaftar (modem = 'SKT'),
	# sehingga selalu kosong dan tabel routing tidak pernah dibuat.
	# Gateway diambil dari tabel main untuk device itu.
	config_get iface "$sec" interface ""
	if [ -n "$iface" ]; then
		dev="$iface"
		gw="$(ip route show dev "$dev" 2>/dev/null | awk '/^default via/ {print $3; exit}')"
		[ -z "$gw" ] && gw="$(ip route show dev "$dev" 2>/dev/null | awk '/via/ {print $3; exit}')"
	fi
	if [ -z "$dev" ] || [ -z "$gw" ]; then
		# fallback: lookup network lama (bila interface kosong / bukan device)
		network_get_device dev "$sec" 2>/dev/null
		network_get_gateway gw "$sec" 2>/dev/null
	fi
	if [ -z "$dev" ] || [ -z "$gw" ]; then
		tmw_warn "WAN $sec: device/gateway tidak ditemukan (interface down?), dilewati"
		return 0
	fi
	ip route replace "$gw/32" dev "$dev" table "$table" 2>/dev/null
	ip route replace default via "$gw" dev "$dev" table "$table" 2>/dev/null
	ip rule add fwmark "$mark" table "$table" priority "$((1000 + table - 100))" 2>/dev/null
	tmw_log "WAN $sec: tabel $table via $gw dev $dev (mark $mark)"
	return 0
}

_wan_down_cb() {
	# arg: sec mark table mode node in_lb
	local sec="$1" mark="$2" table="$3"
	ip rule del fwmark "$mark" table "$table" 2>/dev/null
	ip route flush table "$table" 2>/dev/null
	return 0
}

# ---------- nftables ----------
# DUA tabel (dipisah karena aturan nftables):
#  - "tmw" (filter, prerouting -150): TPROXY ke Xray.
#  - "tmw-nat" (nat, prerouting -199): redirect/drop DNS port 53 LAN.
# "redirect" HANYA valid di chain tipe nat (wiki nftables: "redirect only in
# nat chain type & prerouting/input hook"); di chain filter, `nft -c -f`
# menolak ruleset dan setup-net.sh gagal -> service tidak bisa start.
# Prioritas nat (-199) lebih dulu dari filter (-150) supaya DNS ditangani
# sebelum TPROXY; paket DNS LAN yang di-redirect ke :53 (dnsmasq) dilewati
# TPROXY oleh aturan "ip daddr <IP LAN router> return" di chain filter
# (redirect mengubah daddr ke IP router sendiri). Aturan "return" untuk
# dport 5053/5054 di bawah tetap ada untuk query langsung ke resolver.
# CATATAN: chain nat WAJIB priority > -200 (kernel menolak -200: "Chains of
# type nat must have a priority value above -200"). -199 adalah nilai
# terendah yang valid, tetap sebelum filter -150 dan sebelum dstnat fw4 -100.
write_nft() {
	# IP LAN router sendiri (untuk pengecualian akses ke router): ambil dari
	# interface LAN. Bila tidak ketemu, aturan rentang privat di bawah tetap
	# melindungi LAN RFC1918 standar (192.168/16, 10/8, 172.16/12).
	local lan_ip4 lan_ip6 ip
	lan_ip4="$(ip -o -4 addr show dev "$LAN_IFACE" 2>/dev/null | awk '{print $4}' | cut -d/ -f1)"
	lan_ip6="$(ip -o -6 addr show dev "$LAN_IFACE" 2>/dev/null | awk '{print $4}' | cut -d/ -f1)"
	mkdir -p "$(dirname "$NFT_FILE")"
	{
		echo "table inet tmw {"
		if [ "$DNS_ENABLED" = 1 ] && [ "$BLOCK_DOH_DOT" = 1 ]; then
			# Priority -300: sebelum redirect NAT -199, jadi DoH/DoT
			# klien ditolak, bukan di-proxy Xray ke resolver luar.
			# iifname LAN saja: upstream DoH router sendiri (origin
			# lokal, mis. ganti ke Google) tetap jalan.
			echo "  chain block_lan_doh_dot {"
			echo "    type filter hook prerouting priority -300; policy accept;"
			echo "    iifname \"$LAN_IFACE\" ip daddr { 8.8.8.8, 8.8.4.4 } meta l4proto { tcp, udp } th dport 443 counter reject"
			echo "    iifname \"$LAN_IFACE\" ip6 daddr { 2001:4860:4860::8888, 2001:4860:4860::8844 } meta l4proto { tcp, udp } th dport 443 counter reject"
			echo "    ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 } return"
			echo "    ip6 daddr { fc00::/7, fe80::/10 } return"
			echo "    iifname \"$LAN_IFACE\" meta l4proto { tcp, udp } th dport 853 counter reject"
			echo "  }"
		fi
		echo "  chain prerouting {"
		echo "    type filter hook prerouting priority -150; policy accept;"
		echo "    # lewati loopback & router sendiri"
		echo "    iifname \"lo\" return"
		echo "    # IP privat: langsung, jangan di-proxy"
		echo "    ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 } return"
		echo "    ip6 daddr { fc00::/7, fe80::/10 } return"
		echo "    # DHCP (67/68): klien LAN HARUS bisa dapat IP dari router."
		echo "    # Bila di-TPROXY, DHCP mati -> klien tidak dapat IP -> router"
		echo "    # tidak bisa dikonek sama sekali (terutama setelah reboot)."
		echo "    iifname \"$LAN_IFACE\" udp dport { 67, 68 } return"
		echo "    iifname \"$LAN_IFACE\" udp sport { 67, 68 } return"
		echo "    # broadcast/multicast: mDNS/SSDP/dll, bukan trafik internet"
		echo "    ip daddr 255.255.255.255 return"
		echo "    ip daddr 224.0.0.0/4 return"
		echo "    ip6 daddr ff00::/8 return"
		echo "    # IP LAN router sendiri (akses LuCI/SSH ke router): jangan"
		echo "    # di-TPROXY, apa pun subnet LAN-nya (bukan hanya RFC1918)."
		for ip in $lan_ip4; do echo "    ip daddr $ip return"; done
		for ip in $lan_ip6; do echo "    ip6 daddr $ip return"; done
		echo "    # DNS yang sudah di-redirect ke https-dns-proxy: jangan di-TPROXY"
		echo "    iifname \"$LAN_IFACE\" udp dport { $DNS_PORT, $((DNS_PORT + 1)) } return"
		echo "    iifname \"$LAN_IFACE\" tcp dport { $DNS_PORT, $((DNS_PORT + 1)) } return"
		echo "    # REDIRECT trafik LAN (HANYA TCP+UDP) ke Xray — v1.0.0-21: ganti TPROXY.
		# TPROXY GAGAL total: socket Xray tidak bisa dibuat wildcard IPv4
		# (listen 0.0.0.0 -> Go bind ke IPv6 :: saja; listen IP LAN spesifik
		# -> socket IPv4 tapi bukan wildcard, lookup TPROXY kernel tidak
		# menemukannya untuk destinasi asing). REDIRECT (NAT) tidak butuh
		# socket transparan / IP_TRANSPARENT / policy routing mark — paket
		# di-NAT ke port lokal, socket normal 127.0.0.1 menerimanya, dan
		# dokodemo-door followRedirect membaca SO_ORIGINAL_DST. ICMP/ICMPv6
		# (ping, NDP) TIDAK di-proxy: redirect hanya untuk TCP/UDP."
		echo "    # (Aturan REDIRECT ada di tabel tmw-nat, bukan di sini,
		# karena redirect HANYA valid di chain tipe nat.)"
		echo "  }"
		echo "}"
		echo "table inet tmw-nat {"
		echo "  chain prerouting {"
		echo "    type nat hook prerouting priority -199; policy accept;"
		if [ "$DNS_ENABLED" = 1 ] && [ "$REDIRECT53" = 1 ]; then
			echo "    # DNS LAN -> dnsmasq :53 (anti-bocor); dnsmasq teruskan ke https-dns-proxy 127.0.0.1:5053/5054 (DoH lewat tunnel)"
			# inet family: udp/tcp dport sudah mencakup IPv4+IPv6; "ip6 udp"
			# bukan sintaks nft yang valid (ip6 hanya untuk field header IPv6).
			# JANGAN redirect ke :5053: redirect mengarah ke IP interface
			# router, sedangkan https-dns-proxy hanya listen 127.0.0.1.
			echo "    iifname \"$LAN_IFACE\" udp dport 53 redirect to :53"
			echo "    iifname \"$LAN_IFACE\" tcp dport 53 redirect to :53"
		elif [ "$DNS_ENABLED" = 1 ] && [ "$BLOCK53" = 1 ]; then
			echo "    # DNS langsung ke resolver luar: blokir"
			echo "    iifname \"$LAN_IFACE\" udp dport 53 drop"
			echo "    iifname \"$LAN_IFACE\" tcp dport 53 drop"
		fi
		echo "    # REDIRECT trafik LAN ke Xray :$TPROXY_PORT (v1.0.0-21, ganti TPROXY).
		# Lewati: loopback, IP privat, broadcast/multicast, IP router sendiri,
		# DHCP, dan port DNS https-dns-proxy (5353/5354) — sama seperti bypass
		# di tabel tmw. Counter untuk diagnosa."
		echo "    iifname \"lo\" return"
		echo "    ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 } return"
		echo "    ip6 daddr { fc00::/7, fe80::/10 } return"
		echo "    iifname \"$LAN_IFACE\" udp dport { 67, 68 } return"
		echo "    iifname \"$LAN_IFACE\" udp sport { 67, 68 } return"
		echo "    ip daddr 255.255.255.255 return"
		echo "    ip daddr 224.0.0.0/4 return"
		echo "    ip6 daddr ff00::/8 return"
		for ip in $lan_ip4; do echo "    ip daddr $ip return"; done
		for ip in $lan_ip6; do echo "    ip6 daddr $ip return"; done
		echo "    iifname \"$LAN_IFACE\" udp dport { $DNS_PORT, $((DNS_PORT + 1)) } return"
		echo "    iifname \"$LAN_IFACE\" tcp dport { $DNS_PORT, $((DNS_PORT + 1)) } return"
		echo "    iifname \"$LAN_IFACE\" meta l4proto tcp counter redirect to :$TPROXY_PORT"
		echo "    iifname \"$LAN_IFACE\" meta l4proto udp counter redirect to :$TPROXY_PORT"
		echo "  }"
		echo "}"
	} > "$NFT_FILE"
	if ! nft -c -f "$NFT_FILE" 2>"$NFT_FILE.err"; then
		tmw_log "ERROR: ruleset nft tidak valid: $(cat "$NFT_FILE.err")"
		return 1
	fi
	return 0
}

case "$1" in
	up)
		# rute lokal untuk TPROXY (paket ter-mark dikirim ke socket lokal)
		ip rule add fwmark "$TPROXY_MARK" table "$TPROXY_TABLE" priority 100 2>/dev/null
		ip route replace local 0.0.0.0/0 dev lo table "$TPROXY_TABLE" 2>/dev/null
		# v1.0.0-15: TPROXY IPv6 juga butuh tabel 99 — aturan nft ip6 sudah
		# ada, tapi tanpa `ip -6 rule` + `ip -6 route local ::/0`, paket
		# IPv6 ter-mark tidak bisa diantar ke socket Xray dan koneksi
		# abort (ERR_CONNECTION_ABORTED) padahal DNS sudah jalan.
		ip -6 rule add fwmark "$TPROXY_MARK" table "$TPROXY_TABLE" priority 100 2>/dev/null
		ip -6 route replace local ::/0 dev lo table "$TPROXY_TABLE" 2>/dev/null
		tmw_wan_each _wan_up_cb
		write_nft || exit 1
		nft -f "$NFT_FILE" 2>/dev/null || { tmw_log "ERROR: gagal apply nftables (butuh kernel nft_tproxy?)"; exit 1; }
		tmw_log "jaringan siap (nftables + routing per-WAN)"
		;;
	down)
		nft delete table inet tmw 2>/dev/null
		nft delete table inet tmw-nat 2>/dev/null
		ip rule del fwmark "$TPROXY_MARK" table "$TPROXY_TABLE" 2>/dev/null
		ip route flush table "$TPROXY_TABLE" 2>/dev/null
		ip -6 rule del fwmark "$TPROXY_MARK" table "$TPROXY_TABLE" 2>/dev/null
		ip -6 route flush table "$TPROXY_TABLE" 2>/dev/null
		tmw_wan_each _wan_down_cb
		rm -f "$NFT_FILE"
		tmw_log "jaringan dibersihkan"
		;;
	*)
		echo "Pemakaian: $0 up|down" >&2
		exit 1
		;;
esac
exit 0
