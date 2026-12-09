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

# tmw_dnsmasq_add_upstream / tmw_dnsmasq_del_upstream — arahkan dnsmasq
# router ke inbound DNS Xray (127.0.0.1#<dns_port> dan +1), atau kembalikan.
# Dipakai init script + tmw-run.sh. ATURAN FAIL-SAFE: upstream ini HANYA
# boleh ada selama Xray sehat; tmw-run.sh menghapusnya otomatis saat Xray
# mati, supaya DNS kembali ke resolver normal (bukan mati total).
tmw_dnsmasq_add_upstream() {
	local port port2
	config_load "$TMW_CONFIG" 2>/dev/null
	config_get port global dns_port 5353
	port2=$((port + 1))
	uci show dhcp 2>/dev/null | grep -q "127.0.0.1#$port" || \
		uci add_list dhcp.@dnsmasq[0].server="127.0.0.1#$port"
	uci show dhcp 2>/dev/null | grep -q "127.0.0.1#$port2" || \
		uci add_list dhcp.@dnsmasq[0].server="127.0.0.1#$port2"
	uci commit dhcp
	/etc/init.d/dnsmasq reload 2>/dev/null
}

tmw_dnsmasq_del_upstream() {
	local port port2
	config_load "$TMW_CONFIG" 2>/dev/null
	config_get port global dns_port 5353
	port2=$((port + 1))
	uci del_list dhcp.@dnsmasq[0].server="127.0.0.1#$port" 2>/dev/null
	uci del_list dhcp.@dnsmasq[0].server="127.0.0.1#$port2" 2>/dev/null
	uci commit dhcp
	/etc/init.d/dnsmasq reload 2>/dev/null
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
