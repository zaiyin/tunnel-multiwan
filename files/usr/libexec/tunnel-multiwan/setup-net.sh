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
config_get DNS_PORT global dns_port 5353
config_get TPROXY_PORT global tproxy_port 12345
config_get_bool DNS_ENABLED dns enabled 1
config_get_bool BLOCK53 dns block_port53 1
config_get_bool REDIRECT53 dns redirect_lan53 1

# ---------- WAN: tabel routing + ip rule ----------
_wan_up_cb() {
	# arg: sec mark table mode node in_lb
	local sec="$1" mark="$2" table="$3" mode="$4" node="$5" in_lb="$6"
	local dev gw
	network_get_device dev "$sec" 2>/dev/null
	network_get_gateway gw "$sec" 2>/dev/null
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
#  - "tmw-nat" (nat, prerouting -200): redirect/drop DNS port 53 LAN.
# "redirect" HANYA valid di chain tipe nat (wiki nftables: "redirect only in
# nat chain type & prerouting/input hook"); di chain filter, `nft -c -f`
# menolak ruleset dan setup-net.sh gagal -> service tidak bisa start.
# Prioritas nat (-200) lebih dulu dari filter (-150) supaya DNS ditangani
# sebelum TPROXY; paket yang sudah di-redirect ke :5353 dilewati TPROXY
# (aturan "return" untuk dport 5353/5354 di chain filter).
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
		echo "    # DNS yang sudah di-redirect ke inbound tunnel Xray: jangan di-TPROXY"
		echo "    iifname \"$LAN_IFACE\" udp dport { $DNS_PORT, $((DNS_PORT + 1)) } return"
		echo "    iifname \"$LAN_IFACE\" tcp dport { $DNS_PORT, $((DNS_PORT + 1)) } return"
		echo "    # TPROXY trafik LAN (HANYA TCP+UDP) ke Xray. ICMP/ICMPv6"
		echo "    # (ping, NDP IPv6) TIDAK di-proxy: TPROXY hanya untuk TCP/UDP."
		echo "    iifname \"$LAN_IFACE\" meta l4proto tcp meta mark set $TPROXY_MARK tproxy ip to :$TPROXY_PORT"
		echo "    iifname \"$LAN_IFACE\" meta l4proto udp meta mark set $TPROXY_MARK tproxy ip to :$TPROXY_PORT"
		echo "    iifname \"$LAN_IFACE\" meta l4proto tcp meta mark set $TPROXY_MARK tproxy ip6 to :$TPROXY_PORT"
		echo "    iifname \"$LAN_IFACE\" meta l4proto udp meta mark set $TPROXY_MARK tproxy ip6 to :$TPROXY_PORT"
		echo "  }"
		echo "}"
		echo "table inet tmw-nat {"
		echo "  chain prerouting {"
		echo "    type nat hook prerouting priority -200; policy accept;"
		if [ "$DNS_ENABLED" = 1 ] && [ "$REDIRECT53" = 1 ]; then
			echo "    # DNS LAN -> inbound tunnel Xray (anti-bocor)"
			echo "    iifname \"$LAN_IFACE\" udp dport 53 redirect to :$DNS_PORT"
			echo "    iifname \"$LAN_IFACE\" tcp dport 53 redirect to :$DNS_PORT"
			echo "    iifname \"$LAN_IFACE\" ip6 udp dport 53 redirect to :$DNS_PORT"
			echo "    iifname \"$LAN_IFACE\" ip6 tcp dport 53 redirect to :$DNS_PORT"
		elif [ "$DNS_ENABLED" = 1 ] && [ "$BLOCK53" = 1 ]; then
			echo "    # DNS langsung ke resolver luar: blokir"
			echo "    iifname \"$LAN_IFACE\" udp dport 53 drop"
			echo "    iifname \"$LAN_IFACE\" tcp dport 53 drop"
			echo "    iifname \"$LAN_IFACE\" ip6 udp dport 53 drop"
			echo "    iifname \"$LAN_IFACE\" ip6 tcp dport 53 drop"
		fi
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
