#!/bin/sh
# tmw-status.sh - status Tunnel MultiWAN sebagai JSON (untuk halaman LuCI Status)
# Selalu keluar 0 (kecuali jq tidak ada). Output JSON ke stdout.
# Butuh: uci, jq, /lib/functions.sh, tmw-lib.sh

. /lib/functions.sh
. /lib/functions/network.sh 2>/dev/null
LIBEXEC="${TMW_LIBEXEC:-/usr/libexec/tunnel-multiwan}"
. "$LIBEXEC/tmw-lib.sh"

BIN="$(tmw_xray_bin)"
CFG="/var/etc/tunnel-multiwan/config.json"
PIDFILE="/var/run/tunnel-multiwan.pid"
LOGFILE="/var/log/tunnel-multiwan.log"

RUNNING=0
PID=0
UPTIME=0
VERSION=""
XRAY_PIDFILE="/var/run/tunnel-multiwan-xray.pid"
XRAY_PID=0
XRAY_RUNNING=0
if [ -f "$PIDFILE" ]; then
	PID="$(cat "$PIDFILE" 2>/dev/null)"
	if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
		RUNNING=1
		if [ -f "/proc/$PID/stat" ]; then
			# uptime proses = uptime sistem - starttime (clock ticks)
			START_TICKS="$(awk '{print $22}' "/proc/$PID/stat" 2>/dev/null)"
			UPTIME_SYS="$(awk '{print int($1)}' /proc/uptime 2>/dev/null)"
			HZ="$(getconf CLK_TCK 2>/dev/null || echo 100)"
			if [ -n "$START_TICKS" ] && [ -n "$UPTIME_SYS" ]; then
				UPTIME=$((UPTIME_SYS - START_TICKS / HZ))
				[ "$UPTIME" -lt 0 ] && UPTIME=0
			fi
		fi
	fi
fi
# PID Xray ditulis wrapper tmw-run.sh (pidfile service = PID wrapper).
if [ -f "$XRAY_PIDFILE" ]; then
	XRAY_PID="$(cat "$XRAY_PIDFILE" 2>/dev/null)"
	if [ -n "$XRAY_PID" ] && kill -0 "$XRAY_PID" 2>/dev/null; then
		XRAY_RUNNING=1
	else
		XRAY_PID=0
	fi
fi
if [ -x "$BIN" ]; then
	VERSION="$("$BIN" version 2>/dev/null | head -n 1)"
fi
CONFIG_OK=0
# -test butuh XRAY_LOCATION_ASSET (geosite:/geoip: dibaca dari sana); baca
# direktori aset dari UCI (geoip_path/geosite_path) sebelum config_load
# utama di bawah.
config_load tunnel-multiwan 2>/dev/null
GEO_ASSET_DIR="$(tmw_geo_asset_dir)"
[ -f "$CFG" ] && [ -x "$BIN" ] && XRAY_LOCATION_ASSET="$GEO_ASSET_DIR" "$BIN" -test -config "$CFG" >/dev/null 2>&1 && CONFIG_OK=1

config_get_bool ENABLED global enabled 1
config_get LOG_LEVEL global log_level warning
# v1.0.0-11: DNS LAN lewat https-dns-proxy :5053/:5054 (bukan Xray 5353).
DNS_PORT=5053
config_get_bool DNS_ENABLED dns enabled 1
config_get DOH1 dns doh ''
config_get DOH2 dns doh2 ''
config_get_bool BLOCK53 dns block_port53 1
config_get_bool REDIRECT53 dns redirect_lan53 1

NODES="$(uci show tunnel-multiwan 2>/dev/null | grep -c '^tunnel-multiwan\.[^.]*=node$')"
RULES="$(uci show tunnel-multiwan 2>/dev/null | grep -c '^tunnel-multiwan\.[^.]*=rule$')"
NFT_OK=0
nft list table inet tmw >/dev/null 2>&1 && nft list table inet tmw-nat >/dev/null 2>&1 && NFT_OK=1
DNSMASQ_OK=0
uci show dhcp 2>/dev/null | grep -q "127.0.0.1#$DNS_PORT" && DNSMASQ_OK=1

# daftar WAN (JSON array)
WANS='[]'
_wan_status_cb() {
	# arg: sec mark table mode node in_lb
	local sec="$1" mark="$2" table="$3" mode="$4" node="$5" in_lb="$6"
	local dev="" gw="" up=0 iface
	# Sama seperti setup-net.sh (cara PassWall2): interface UCI adalah nama
	# device (misal wwan0); gateway dari tabel main untuk device itu.
	config_get iface "$sec" interface ""
	if [ -n "$iface" ]; then
		dev="$iface"
		gw="$(ip route show dev "$dev" 2>/dev/null | awk '/^default via/ {print $3; exit}')"
		[ -z "$gw" ] && gw="$(ip route show dev "$dev" 2>/dev/null | awk '/via/ {print $3; exit}')"
	fi
	if [ -z "$dev" ] || [ -z "$gw" ]; then
		network_get_device dev "$sec" 2>/dev/null
		network_get_gateway gw "$sec" 2>/dev/null
	fi
	[ -n "$gw" ] && up=1
	WANS="$(printf '%s' "$WANS" | jq --arg name "$sec" --arg mode "$mode" \
		--arg node "$node" --argjson in_lb "$([ "$in_lb" = 1 ] && echo true || echo false)" \
		--argjson mark "$mark" --argjson table "$table" \
		--arg dev "$dev" --arg gw "$gw" --argjson up "$up" \
		'. + [{name:$name, mode:$mode, node:$node, in_lb:$in_lb, mark:$mark, table:$table, device:$dev, gateway:$gw, up:($up==1)}]')"
}
tmw_wan_each _wan_status_cb

# 10 baris log terakhir
LOG_TAIL='[]'
if [ -f "$LOGFILE" ]; then
	LOG_TAIL="$(tail -n 10 "$LOGFILE" 2>/dev/null | jq -R -s 'split("\n") | map(select(length > 0))')"
fi

# v1.0.0-22: statistik nyata dari access log Xray + DHCP leases (untuk
# kartu Status). Timestamp access log UTC, format "YYYY/MM/DD HH:MM:SS.mmm"
# — bandingkan leksikografis dengan cutoff (format lebar tetap, jadi aman).
# active_clients = IP LAN berbeda yang diterima tproxy-in 10 menit terakhir;
# recent_conns = koneksi tproxy-in yang diterima 5 menit terakhir;
# lan_devices = lease DHCP aktif di /tmp/dhcp.leases (expiry > sekarang).
# Semua 0 bila file tidak ada / tidak bisa dibaca — jangan angka palsu.
ACCESS_LOG="/var/log/tunnel-multiwan-access.log"
ACTIVE_CLIENTS=0
RECENT_CONNS=0
NOW_UTC="$(date -u +%s 2>/dev/null)"
if [ -n "$NOW_UTC" ] && [ -f "$ACCESS_LOG" ]; then
	CUT10="$(date -u -d "@$((NOW_UTC - 600))" "+%Y/%m/%d %H:%M:%S" 2>/dev/null)"
	CUT5="$(date -u -d "@$((NOW_UTC - 300))" "+%Y/%m/%d %H:%M:%S" 2>/dev/null)"
	if [ -n "$CUT10" ] && [ -n "$CUT5" ]; then
		ACTIVE_CLIENTS="$(tail -n 500 "$ACCESS_LOG" 2>/dev/null | awk -v cut="$CUT10" '
			$7 == "[tproxy-in" && $5 == "accepted" && ($1 " " substr($2, 1, 8)) >= cut {
				src = $4; sub(/:[0-9]+$/, "", src);
				if (!(src in seen)) { seen[src] = 1; n++ }
			} END { print n + 0 }')"
		RECENT_CONNS="$(tail -n 500 "$ACCESS_LOG" 2>/dev/null | awk -v cut="$CUT5" '
			$7 == "[tproxy-in" && $5 == "accepted" && ($1 " " substr($2, 1, 8)) >= cut { n++ }
			END { print n + 0 }')"
	fi
fi
LAN_DEVICES=0
if [ -f /tmp/dhcp.leases ]; then
	NOW_EPOCH="$(date +%s 2>/dev/null)"
	if [ -n "$NOW_EPOCH" ]; then
		LAN_DEVICES="$(awk -v now="$NOW_EPOCH" '$1 > now { n++ } END { print n + 0 }' /tmp/dhcp.leases 2>/dev/null)"
	fi
fi

jq -n \
	--argjson running "$RUNNING" --argjson pid "$PID" --argjson uptime "$UPTIME" \
	--argjson xray_pid "$XRAY_PID" --argjson xray_running "$XRAY_RUNNING" \
	--arg version "$VERSION" --argjson enabled "$([ "$ENABLED" = 1 ] && echo true || echo false)" \
	--argjson config_ok "$CONFIG_OK" --arg log_level "$LOG_LEVEL" \
	--argjson nodes "$NODES" --argjson rules "$RULES" \
	--argjson active_clients "$ACTIVE_CLIENTS" --argjson recent_conns "$RECENT_CONNS" \
	--argjson lan_devices "$LAN_DEVICES" \
	--argjson wans "$WANS" --argjson nft_ok "$NFT_OK" --argjson dnsmasq_ok "$DNSMASQ_OK" \
	--arg doh "$DOH1" --arg doh2 "$DOH2" \
	--argjson dns_enabled "$([ "$DNS_ENABLED" = 1 ] && echo true || echo false)" \
	--argjson block53 "$([ "$BLOCK53" = 1 ] && echo true || echo false)" \
	--argjson redirect53 "$([ "$REDIRECT53" = 1 ] && echo true || echo false)" \
	--argjson log_tail "$LOG_TAIL" \
	'{
		running: ($running == 1), pid: $pid, uptime: $uptime, version: $version,
		xray_pid: $xray_pid, xray_running: ($xray_running == 1),
		enabled: $enabled, config_ok: ($config_ok == 1), log_level: $log_level,
		nodes: $nodes, rules: $rules,
		active_clients: $active_clients, recent_conns: $recent_conns,
		lan_devices: $lan_devices, wans: $wans,
		dns: {enabled: $dns_enabled, doh: $doh, doh2: $doh2,
		      block_port53: $block53, redirect_lan53: $redirect53,
		      nft_ok: ($nft_ok == 1), dnsmasq_ok: ($dnsmasq_ok == 1)},
		log_tail: $log_tail
	}'
exit 0
