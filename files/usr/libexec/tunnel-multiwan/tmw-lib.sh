#!/bin/sh
# tmw-lib.sh - helper bersama untuk script Tunnel MultiWAN
# Dipakai gen-config.sh dan setup-net.sh agar penomoran mark/table konsisten.
# Butuh: /lib/functions.sh sudah di-source oleh pemanggil (atau source sendiri).

[ -n "$TMW_LIB_LOADED" ] && return 0
TMW_LIB_LOADED=1

TMW_CONFIG="${TMW_CONFIG:-tunnel-multiwan}"

tmw_log() {
	logger -t tunnel-multiwan "$*" 2>/dev/null
	printf 'tunnel-multiwan: %s\n' "$*" >&2
}

tmw_warn() { tmw_log "WARNING: $*"; }

# tmw_xray_bin — path binary Xray sistem (paket feed xray-core).
# Urutan resolusi (sama di semua script): UCI global.xray_bin ->
# env TMW_XRAY -> /usr/bin/xray. Binary /usr/bin/tmw-xray (bundel lama)
# SUDAH TIDAK dipakai lagi sejak split v1.0.0-2.
tmw_xray_bin() {
	local bin=""
	config_load "$TMW_CONFIG" 2>/dev/null
	config_get bin global xray_bin ""
	[ -n "$bin" ] || bin="${TMW_XRAY:-/usr/bin/xray}"
	printf '%s' "$bin"
}

# tmw_geo_path <geoip|geosite> — cetak path efektif file geodata.
# Urutan: UCI global.geoip_path / global.geosite_path -> <geodata_dir>/<nama>.
# Dipakai gen-config.sh, update-geodata.sh (via uci get), init script.
tmw_geo_path() {
	local kind="$1" dir="" p=""
	config_load "$TMW_CONFIG" 2>/dev/null
	config_get dir global geodata_dir /usr/share/tmw
	case "$kind" in
		geoip) config_get p global geoip_path "$dir/geoip.dat" ;;
		geosite) config_get p global geosite_path "$dir/geosite.dat" ;;
		*) return 1 ;;
	esac
	printf '%s' "$p"
}

# tmw_geo_ok <path> — file geodata valid untuk dipakai: ada, bisa dibaca,
# tidak kosong.
tmw_geo_ok() {
	[ -n "$1" ] && [ -f "$1" ] && [ -r "$1" ] && [ -s "$1" ]
}

# tmw_geo_asset_dir — direktori XRAY_LOCATION_ASSET.# Xray hanya punya SATU direktori aset: geoip.dat + geosite.dat harus di
# direktori yang sama. Path absolut di "ext:" DITOLAK Xray ("asset path must
# stay in asset directory", terverifikasi 26.11.9 + 25.1.30). Bila kedua file
# di direktori berbeda, pakai direktori geoip.dat (bila file itu ada; bila
# tidak, direktori geosite.dat) — rule untuk file yang di luar direktori ini
# tidak bisa dipakai dan dilewati gen-config.sh dengan peringatan.
tmw_geo_asset_dir() {
	local ip gs ipd gsd
	ip="$(tmw_geo_path geoip)"
	gs="$(tmw_geo_path geosite)"
	ipd="${ip%/*}"; [ -n "$ipd" ] || ipd="/"
	gsd="${gs%/*}"; [ -n "$gsd" ] || gsd="/"
	if [ "$ipd" = "$gsd" ]; then
		printf '%s' "$ipd"
	elif tmw_geo_ok "$ip"; then
		printf '%s' "$ipd"
	elif tmw_geo_ok "$gs"; then
		printf '%s' "$gsd"
	else
		printf '%s' "$ipd"
	fi
}

# tmw_has_valid_node — return 0 bila ada >=1 node yang enabled DAN valid
# (protokol dikenal, address + port valid, kredensial sesuai protokol).
# Kriteria sama seperti validasi di gen-config.sh. Dipakai guard
# start_service: service TIDAK start tanpa node valid (install default
# tidak punya node aktif) — tulis pesan jelas ke log bila tidak ada.
TMW_NODE_OK=0
_tmw_node_valid_cb() {
	local sec="$1" en proto addr port uuid password method
	config_get_bool en "$sec" enabled 1
	[ "$en" = 1 ] || return 0
	config_get proto "$sec" protocol vless
	config_get addr "$sec" address ""
	config_get port "$sec" port ""
	config_get uuid "$sec" uuid ""
	config_get password "$sec" password ""
	config_get method "$sec" method ""
	[ -n "$addr" ] || return 0
	case "$port" in ''|*[!0-9]*) return 0 ;; esac
	[ "$port" -ge 1 ] && [ "$port" -le 65535 ] || return 0
	case "$proto" in
		vless|vmess) [ -n "$uuid" ] || return 0 ;;
		trojan) [ -n "$password" ] || return 0 ;;
		shadowsocks) { [ -n "$password" ] && [ -n "$method" ]; } || return 0 ;;
		*) return 0 ;;
	esac
	TMW_NODE_OK=1
	return 0
}
tmw_has_valid_node() {
	TMW_NODE_OK=0
	config_load "$TMW_CONFIG" 2>/dev/null
	config_foreach _tmw_node_valid_cb node
	[ "$TMW_NODE_OK" = 1 ]
}

# tmw_proxy_conflict — cetak nama proxy lain yang sedang aktif dan
# return 0 bila ada konflik, 1 bila bersih. Terverifikasi di router
# 2026-12-20: Nikki/mihomo TUN yang masih jalan menangkap dial keluar
# Xray Tunnel MultiWAN sehingga koneksi node EOF dan health-check DNS
# membatalkan start, padahal node/config yang sama sehat begitu mihomo
# mati (dan sehat di PassWall2 dengan Nikki mati). PassWall2 aktif juga
# konflik: dua penangkap trafik LAN sekaligus. Override sadar:
# global.allow_proxy_conflict=1 (hanya peringatan, start diteruskan).
tmw_proxy_conflict() {
	local found=""
	pidof mihomo >/dev/null 2>&1 && found="$found Nikki/mihomo"
	if [ "$(uci -q get passwall2.@global[0].enabled)" = 1 ]; then
		found="$found PassWall2"
	fi
	[ -n "$found" ] || return 1
	printf '%s' "${found# }"
	return 0
}

# Port DNS https-dns-proxy (tetap, sama dengan default paket OpenWrt):
# 5053 = DoH pertama (dns.doh, default Google), 5054 = DoH kedua
# (dns.doh2, default Cloudflare). dnsmasq mengarah ke keduanya; dnsmasq
# menanyakan keduanya dan memakai jawaban tercepat.
TMW_HDP_PORT1=5053
TMW_HDP_PORT2=5054
# Port DNS Xray lama (v1.0.0-10 ke bawah, 5353/5354) — hanya untuk
# membersihkan entri basi saat upgrade ke v1.0.0-11.
TMW_HDP_LEGACY_PORT1=5353
TMW_HDP_LEGACY_PORT2=5354

# tmw_dnsmasq_add_upstream / tmw_dnsmasq_del_upstream — arahkan dnsmasq
# router ke https-dns-proxy (127.0.0.1#5053 dan #5054), atau kembalikan.
# Dipakai init script + tmw-run.sh. ATURAN FAIL-SAFE: upstream ini HANYA
# boleh ada selama tunnel sehat (Xray + https-dns-proxy jalan);
# tmw-run.sh menghapusnya otomatis saat Xray mati, supaya DNS kembali ke
# resolver normal (bukan mati total). del_upstream juga menghapus entri
# lama 5353/5354 (sisa v1.0.0-10, Xray sudah tidak listen di sana).
tmw_dnsmasq_add_upstream() {
	uci show dhcp 2>/dev/null | grep -q "127.0.0.1#$TMW_HDP_PORT1" || \
		uci add_list dhcp.@dnsmasq[0].server="127.0.0.1#$TMW_HDP_PORT1"
	uci show dhcp 2>/dev/null | grep -q "127.0.0.1#$TMW_HDP_PORT2" || \
		uci add_list dhcp.@dnsmasq[0].server="127.0.0.1#$TMW_HDP_PORT2"
	# Null-route dns.google untuk klien LAN (blokir DoH, 2026-12-24):
	# browser tidak bisa resolve endpoint DoH Google. Upstream router
	# sendiri aman walau diset Google: https-dns-proxy pakai bootstrap
	# IP dan Xray mem-pin host di dns.hosts, bukan lewat dnsmasq.
	if [ "$(uci -q get tunnel-multiwan.dns.block_doh_dot)" != 0 ]; then
		uci show dhcp 2>/dev/null | grep -qF "/dns.google/0.0.0.0" || \
			uci add_list dhcp.@dnsmasq[0].address="/dns.google/0.0.0.0"
		uci show dhcp 2>/dev/null | grep -qF "/dns.google/::" || \
			uci add_list dhcp.@dnsmasq[0].address="/dns.google/::"
	fi
	uci commit dhcp
	/etc/init.d/dnsmasq reload 2>/dev/null
}

tmw_dnsmasq_del_upstream() {
	uci del_list dhcp.@dnsmasq[0].address="/dns.google/0.0.0.0" 2>/dev/null
	uci del_list dhcp.@dnsmasq[0].address="/dns.google/::" 2>/dev/null
	uci del_list dhcp.@dnsmasq[0].server="127.0.0.1#$TMW_HDP_PORT1" 2>/dev/null
	uci del_list dhcp.@dnsmasq[0].server="127.0.0.1#$TMW_HDP_PORT2" 2>/dev/null
	uci del_list dhcp.@dnsmasq[0].server="127.0.0.1#$TMW_HDP_LEGACY_PORT1" 2>/dev/null
	uci del_list dhcp.@dnsmasq[0].server="127.0.0.1#$TMW_HDP_LEGACY_PORT2" 2>/dev/null
	uci commit dhcp
	/etc/init.d/dnsmasq reload 2>/dev/null
}

# ---------- https-dns-proxy (DNS LAN via DoH lewat tunnel, sejak 1.0.0-11) ----------
# Mekanisme (pengganti outbound "dns" Xray yang gagal di router):
#   dnsmasq -> https-dns-proxy 127.0.0.1:5053/:5054 -> DoH HTTPS
#   -> SOCKS Xray 127.0.0.1:1080 -> tunnel VLESS.
# https-dns-proxy adalah paket OpenWrt resmi (https-dns-proxy, dependensi
# paket ini); opsi UCI proxy_server-nya diteruskan ke binary sebagai
# "-t socks5://..." (terverifikasi dari init script paket 2026.05.06-r1).
# SEMANTIK SECTION UCI PAKET (terverifikasi dari init script
# /etc/init.d/https-dns-proxy 2026.05.06-r1 + config default paket):
#   - `config main 'config'` (SATU, bernama 'config') = opsi GLOBAL.
#     Init script membaca SEMUA global dari section bernama 'config'
#     (load_package_config: config_get ... 'config' ...): listen_addr,
#     proxy_server, force_dns, notrack_dns, dnsmasq_config_update,
#     heartbeat_domain, force_ip_family, user, group.
#   - `config https-dns-proxy` (anonim) = SATU instance resolver.
#     Init script menjalankan SATU instance per section (config_foreach
#     start_instance): bootstrap_dns, resolver_url, listen_port.
#   - listen_port default = counter otomatis mulai 5053 (local port=5053
#     di start_service, +1 tiap instance sukses).
# BUG v1.0.0-11 (diperbaiki 1.0.0-12): tmw_hdp_setup menulis global di
# section PERTAMA bertipe `https-dns-proxy` (tanpa listen_port /
# resolver_url), BUKAN di `config main 'config'`. Akibatnya init script:
#   (a) menganggap section itu instance ke-3 -> listen_port default 5053
#       -> tabrakan dengan instance Google (5053): "Address in use (98)",
#       status "running (2/3)", port 5053 tidak menjawab;
#   (b) semua global jatuh ke default paket (proxy_server KOSONG ->
#       instance Cloudflare :5054 DoH langsung tanpa SOCKS/tunnel;
#       force_dns=1, notrack_dns=1, dnsmasq_config_update='*',
#       heartbeat_domain default). Perbaikan: global HANYA di
#       `config main 'config'` + TEPAT 2 section instance (5053/5054),
#       persis layout config default paket. tmw_hdp_setup memverifikasi
#       hitungan section setelah menulis; gagal -> return 1.
# tmw MENULIS /etc/config/https-dns-proxy dari nol setiap start (deterministik,
# mengikuti dns.doh/dns.doh2 + socks_port UCI tunnel-multiwan) dan menjadi
# pemilik tunggal dnsmasq/nft untuk DNS:
#   - dnsmasq_config_update '' (kosong): https-dns-proxy TIDAK ikut
#     mengubah dnsmasq; tmw yang menambahkan upstream 5053/5054
#     (tmw_dnsmasq_add_upstream) supaya fail-safe tetap di tangan tmw.
#   - force_dns '0' + notrack_dns '0': https-dns-proxy TIDAK menyentuh
#     nftables; tmw yang mengatur redirect/blokir port 53 (setup-net.sh).
#   - heartbeat_domain '-': cek heartbeat paket dimatikan; pemeriksaan
#     resolusi adalah tugas dns_test (init script).
#   - force_ip_family 'ipv4': modem + node VLESS IPv4; hindari percobaan
#     IPv6 yang gagal/timeout.
# Bootstrap DNS (plain DNS ke IP resolver, HANYA untuk me-resolve hostname
# server DoH itu sendiri, bukan query pengguna) memakai IP yang sama
# dengan pinning di gen-config.sh (doh_map).
TMW_HDP_CONF="${TMW_HDP_CONF:-/etc/config/https-dns-proxy}"

# tmw_hdp_bootstrap <hostname> — cetak IP bootstrap (dipisah koma) untuk
# hostname server DoH; kosong bila tidak dikenal.
tmw_hdp_bootstrap() {
	case "$1" in
		dns.google) printf '%s' "8.8.8.8,8.8.4.4" ;;
		cloudflare-dns.com|one.one.one.one) printf '%s' "1.1.1.1,1.0.0.1" ;;
		dns.quad9.net) printf '%s' "9.9.9.9,149.112.112.112" ;;
		doh.opendns.com) printf '%s' "208.67.222.222,208.67.220.220" ;;
		dns.adguard-dns.com) printf '%s' "94.140.14.14,94.140.15.15" ;;
		*) printf '%s' "" ;;
	esac
}

# tmw_hdp_setup — tulis /etc/config/https-dns-proxy (1 section global
# `config main 'config'` + TEPAT 2 section instance) dari UCI
# tunnel-multiwan. Return 1 bila tidak ada URL DoH valid ATAU hasil
# tulis gagal verifikasi hitungan section (pengaman terhadap regresi
# layout seperti bug v1.0.0-11: section global yang salah tipe jadi
# instance ke-3 dan mencuri port 5053).
tmw_hdp_setup() {
	local doh1 doh2 socks host1 host2 boot1 boot2
	config_load "$TMW_CONFIG" 2>/dev/null
	config_get doh1 dns doh 'https://dns.google/dns-query'
	config_get doh2 dns doh2 'https://cloudflare-dns.com/dns-query'
	config_get socks global socks_port 1080
	# normalisasi: hanya https:// yang dipakai; bila kosong/tidak valid,
	# pakai default Google + Cloudflare (sama seperti gen-config.sh).
	case "$doh1" in https://*) ;; *) doh1='https://dns.google/dns-query' ;; esac
	case "$doh2" in https://*) ;; *) doh2='https://cloudflare-dns.com/dns-query' ;; esac
	host1="$(printf '%s' "$doh1" | sed -e 's#^https://##' -e 's#/.*##' -e 's#:.*##')"
	host2="$(printf '%s' "$doh2" | sed -e 's#^https://##' -e 's#/.*##' -e 's#:.*##')"
	boot1="$(tmw_hdp_bootstrap "$host1")"
	boot2="$(tmw_hdp_bootstrap "$host2")"
	[ -n "$boot1" ] || { tmw_warn "https-dns-proxy: host DoH '$host1' tidak ada di peta bootstrap, pakai 8.8.8.8"; boot1="8.8.8.8"; }
	[ -n "$boot2" ] || { tmw_warn "https-dns-proxy: host DoH '$host2' tidak ada di peta bootstrap, pakai 1.1.1.1"; boot2="1.1.1.1"; }
	mkdir -p "$(dirname "$TMW_HDP_CONF")"
	{
		printf '# https-dns-proxy — DITULIS OTOMATIS oleh tunnel-multiwan (tmw_hdp_setup).\n'
		printf '# Jangan edit manual: akan ditimpa setiap start service.\n'
		printf '# DNS LAN: dnsmasq -> 127.0.0.1:5053/:5054 -> DoH via SOCKS Xray -> tunnel VLESS.\n'
		printf '# Layout WAJIB (init script paket 2026.05.06-r1): global HANYA di\n'
		printf "# config main 'config'; tiap config https-dns-proxy = 1 instance.\n"
		printf '\nconfig main %s\n' "'config'"
		printf "\toption listen_addr '127.0.0.1'\n"
		printf "\toption proxy_server 'socks5://127.0.0.1:%s'\n" "$socks"
		printf "\toption force_dns '0'\n"
		printf "\toption notrack_dns '0'\n"
		printf "\toption dnsmasq_config_update ''\n"
		printf "\toption heartbeat_domain '-'\n"
		printf "\toption force_ip_family 'ipv4'\n"
		printf "\toption user 'nobody'\n"
		printf "\toption group 'nogroup'\n"
		printf '\nconfig https-dns-proxy\n'
		printf "\toption bootstrap_dns '%s'\n" "$boot1"
		printf "\toption resolver_url '%s'\n" "$doh1"
		printf "\toption listen_port '%s'\n" "$TMW_HDP_PORT1"
		printf '\nconfig https-dns-proxy\n'
		printf "\toption bootstrap_dns '%s'\n" "$boot2"
		printf "\toption resolver_url '%s'\n" "$doh2"
		printf "\toption listen_port '%s'\n" "$TMW_HDP_PORT2"
	} > "$TMW_HDP_CONF.tmp" && mv "$TMW_HDP_CONF.tmp" "$TMW_HDP_CONF"
	# Verifikasi layout: tepat 1 section global + tepat 2 instance,
	# port 5053/5054 masing-masing tepat sekali, proxy_server di global.
	local _n_main _n_inst _n_p1 _n_p2
	_n_main="$(grep -c "^config main 'config'$" "$TMW_HDP_CONF" 2>/dev/null || true)"
	_n_inst="$(grep -c '^config https-dns-proxy$' "$TMW_HDP_CONF" 2>/dev/null || true)"
	_n_p1="$(grep -c "option listen_port '$TMW_HDP_PORT1'$" "$TMW_HDP_CONF" 2>/dev/null || true)"
	_n_p2="$(grep -c "option listen_port '$TMW_HDP_PORT2'$" "$TMW_HDP_CONF" 2>/dev/null || true)"
	if [ "$_n_main" != 1 ] || [ "$_n_inst" != 2 ] || [ "$_n_p1" != 1 ] || [ "$_n_p2" != 1 ] || \
	   ! grep -q "option proxy_server 'socks5://127.0.0.1:$socks'$" "$TMW_HDP_CONF" 2>/dev/null; then
		tmw_log "ERROR: https-dns-proxy: config hasil tulis tidak valid (main=$_n_main instance=$_n_inst p5053=$_n_p1 p5054=$_n_p2) — batalkan"
		return 1
	fi
	return 0
}

# tmw_hdp_ports_free — return 0 bila TIDAK ADA socket server (local
# address) di 5053/5054 (cek /proc/net/udp{,6} + tcp{,6} kolom local
# saja, supaya socket klien dnsmasq ke 5053 tidak salah dihitung sibuk).
tmw_hdp_ports_free() {
	local _p _hex _f
	for _p in "$TMW_HDP_PORT1" "$TMW_HDP_PORT2"; do
		_hex="$(printf '%04X' "$_p")"
		for _f in /proc/net/udp /proc/net/udp6 /proc/net/tcp /proc/net/tcp6; do
			[ -f "$_f" ] || continue
			awk -v h="$_hex" 'NR>1 && toupper($2) ~ (":" h "$") {found=1; exit} END{exit found?0:1}' "$_f" 2>/dev/null && return 1
		done
	done
	return 0
}

# tmw_hdp_kill_stale — hentikan SEMUA proses https-dns-proxy yang masih
# hidup (termasuk yang TIDAK dikelola procd, mis. instance config default
# paket yang start saat boot/install sebelum tmw menulis confignya):
# stop via init script + killall, lalu tunggu maks ~5 dtk sampai port
# 5053/5054 bebas. Idempotent; SELALU return 0 (bila port masih terisi,
# health check tmw_hdp_start nanti yang menggagalkan start — fail-safe
# tetap jalan; fungsi ini hanya memberi peringatan).
tmw_hdp_kill_stale() {
	[ -x /etc/init.d/https-dns-proxy ] && /etc/init.d/https-dns-proxy stop >/dev/null 2>&1
	if command -v killall >/dev/null 2>&1; then
		killall https-dns-proxy 2>/dev/null
	elif command -v pkill >/dev/null 2>&1; then
		pkill -x https-dns-proxy 2>/dev/null
	fi
	local _i=0
	while [ "$_i" -lt 5 ]; do
		tmw_hdp_ports_free && return 0
		sleep 1
		_i=$((_i + 1))
	done
	tmw_hdp_ports_free && return 0
	tmw_warn "https-dns-proxy: port $TMW_HDP_PORT1/$TMW_HDP_PORT2 masih terisi setelah stop+kill — start mungkin gagal (cek proses lain di 5053/5054)"
	return 0
}

# tmw_hdp_ok — return 0 bila kedua port https-dns-proxy menjawab query DNS
# (nslookup; bila nslookup tidak ada, cek listener via /proc/net/udp).
tmw_hdp_ok() {
	local out ip
	if command -v nslookup >/dev/null 2>&1; then
		out="$(nslookup -port="$TMW_HDP_PORT1" example.com 127.0.0.1 2>&1)"
		ip="$(printf '%s' "$out" | awk '/^Name:/{f=1; next} f && /^Address/{print $NF; exit}')"
		[ -n "$ip" ] || return 1
		out="$(nslookup -port="$TMW_HDP_PORT2" example.com 127.0.0.1 2>&1)"
		ip="$(printf '%s' "$out" | awk '/^Name:/{f=1; next} f && /^Address/{print $NF; exit}')"
		[ -n "$ip" ] || return 1
		return 0
	fi
	# tanpa nslookup: cek socket UDP listen di /proc/net/udp (port hex)
	grep -qi ":$(printf '%04X' "$TMW_HDP_PORT1") " /proc/net/udp 2>/dev/null || return 1
	grep -qi ":$(printf '%04X' "$TMW_HDP_PORT2") " /proc/net/udp 2>/dev/null || return 1
	return 0
}

# tmw_hdp_start — setup config + (re)start service https-dns-proxy, lalu
# tunggu kedua port menjawab (maks ~15 dtk). Return 1 bila binary tidak
# ada atau service tidak sehat — pemanggil harus membatalkan start
# (fail-safe: jangan arahkan dnsmasq ke proxy yang mati).
# Sebelum setup: bersihkan dulu proses https-dns-proxy lama (stop via
# init + kill leftovers, tmw_hdp_kill_stale) supaya instance config
# default paket (yang start saat boot/install) tidak bisa menduduki
# port 5053/5054.
tmw_hdp_start() {
	[ -x /usr/sbin/https-dns-proxy ] || {
		tmw_log "ERROR: /usr/sbin/https-dns-proxy tidak ada — install paket https-dns-proxy (apk add https-dns-proxy)"
		return 1
	}
	tmw_hdp_kill_stale
	tmw_hdp_setup || return 1
	/etc/init.d/https-dns-proxy restart >/dev/null 2>&1
	local _end=$(( $(date +%s) + 15 )) _i=0
	while [ "$(date +%s)" -lt "$_end" ]; do
		if tmw_hdp_ok; then
			tmw_log "https-dns-proxy sehat (127.0.0.1:$TMW_HDP_PORT1/:$TMW_HDP_PORT2 menjawab DNS via DoH lewat SOCKS)"
			return 0
		fi
		sleep 1
	done
	tmw_log "ERROR: https-dns-proxy tidak sehat dalam 15 dtk (port $TMW_HDP_PORT1/$TMW_HDP_PORT2 tidak menjawab) — membatalkan start"
	return 1
}

# tmw_hdp_stop — hentikan service https-dns-proxy (idempotent). Dipanggil
# saat cleanup/stop supaya dnsmasq tidak mengarah ke proxy yang mati.
# Memakai kill_stale (stop via init + kill leftovers) supaya tidak ada
# proses yatim yang menahan port 5053/5054.
tmw_hdp_stop() {
	tmw_hdp_kill_stale
	return 0
}

# tmw_wan_each <callback>
# Iterasi semua WAN yang enabled, sesuai urutan file UCI.
# Callback dipanggil dengan argumen: sec mark table mode node in_lb
# mark/table otomatis bila kosong di UCI: mark=16*(idx+1), table=100+idx.
_TMW_WAN_CB=""
_TMW_WAN_IDX=0
_tmw_wan_each_cb() {
	local sec="$1" en iface mode node in_lb mark table
	config_get_bool en "$sec" enabled 1
	[ "$en" = 1 ] || return 0
	config_get iface "$sec" interface "$sec"
	config_get mode "$sec" mode direct
	config_get node "$sec" node ""
	config_get_bool in_lb "$sec" in_lb 1
	config_get mark "$sec" mark ""
	config_get table "$sec" table ""
	case "$mode" in
		direct|vpn|dual) ;;
		*) tmw_warn "WAN $sec: mode '$mode' tidak dikenal, pakai direct"; mode=direct ;;
	esac
	[ -z "$mark" ] && mark=$((16 * (_TMW_WAN_IDX + 1)))
	[ -z "$table" ] && table=$((100 + _TMW_WAN_IDX))
	_TMW_WAN_IDX=$((_TMW_WAN_IDX + 1))
	[ -n "$_TMW_WAN_CB" ] && "$_TMW_WAN_CB" "$sec" "$mark" "$table" "$mode" "$node" "$in_lb"
	return 0
}
tmw_wan_each() {
	_TMW_WAN_CB="$1"
	_TMW_WAN_IDX=0
	config_load "$TMW_CONFIG"
	config_foreach _tmw_wan_each_cb wan
	_TMW_WAN_CB=""
	return 0
}

# tmw_wan_get <sec> <varprefix>
# Isi variabel <prefix>_mark, <prefix>_table, <prefix>_mode, <prefix>_node,
# <prefix>_in_lb, <prefix>_enabled untuk satu WAN. Return 1 bila tidak ada/disabled.
tmw_wan_get() {
	local sec="$1" p="$2" en mark table mode node in_lb
	config_load "$TMW_CONFIG"
	config_get_bool en "$sec" enabled 1
	[ "$en" = 1 ] || return 1
	config_get mode "$sec" mode direct
	config_get node "$sec" node ""
	config_get_bool in_lb "$sec" in_lb 1
	config_get mark "$sec" mark ""
	config_get table "$sec" table ""
	# hitung idx (urutan WAN enabled) untuk nilai auto
	local idx=0 found=0
	_TMW_WAN_IDX=0
	_tmw_wan_idx_cb() {
		local s="$1"
		[ "$s" = "$sec" ] && { found=1; idx="$_TMW_WAN_IDX"; }
		_TMW_WAN_IDX=$((_TMW_WAN_IDX + 1))
	}
	# ulangi iterasi internal tanpa callback luar
	local _old_cb="$_TMW_WAN_CB"
	_TMW_WAN_CB=_tmw_wan_idx_cb
	_TMW_WAN_IDX=0
	config_foreach _tmw_wan_each_cb wan
	_TMW_WAN_CB="$_old_cb"
	[ "$found" = 1 ] || return 1
	[ -z "$mark" ] && mark=$((16 * (idx + 1)))
	[ -z "$table" ] && table=$((100 + idx))
	eval "${p}_mark=\"\$mark\""
	eval "${p}_table=\"\$table\""
	eval "${p}_mode=\"\$mode\""
	eval "${p}_node=\"\$node\""
	eval "${p}_in_lb=\"\$in_lb\""
	eval "${p}_enabled=1"
	return 0
}

# tmw_node_wans <node> — cetak nama WAN (satu per baris) yang memakai node itu
# (mode vpn/dual, WAN enabled).
tmw_node_wans() {
	local node="$1"
	_TMW_NW_NODE="$node"
	_TMW_NW_OUT=""
	_tmw_nw_cb() {
		# arg: sec mark table mode node in_lb
		[ "$5" = "$_TMW_NW_NODE" ] || return 0
		case "$4" in vpn|dual) printf '%s\n' "$1" ;; esac
		return 0
	}
	tmw_wan_each _tmw_nw_cb
	return 0
}
