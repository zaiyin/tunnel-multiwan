#!/bin/sh
# gen-config.sh - generate Xray config.json dari UCI (/etc/config/tunnel-multiwan)
# Pemakaian: gen-config.sh [output.json]
#   Default output: /var/etc/tunnel-multiwan/config.json
# Keluar 0 bila sukses (file ditulis atomik), 1 bila gagal (config lama dipertahankan).
# Butuh: uci, jq, /lib/functions.sh (OpenWrt).
# Untuk tes di host (bukan OpenWrt): set TMW_FUNCTIONS=/path/functions-stub.sh
#   dan TMW_CONFIG_FILE=/path/tunnel-multiwan (file UCI).

[ -n "$TMW_DEBUG" ] && set -x

if [ -n "$TMW_FUNCTIONS" ]; then
	. "$TMW_FUNCTIONS"
else
	. /lib/functions.sh
fi
# tmw-lib.sh: resolver path geodata (tmw_geo_path/tmw_geo_ok/tmw_geo_asset_dir).
_TMW_LIBEXEC="${TMW_LIBEXEC:-$(dirname "$0")}"
[ -f "$_TMW_LIBEXEC/tmw-lib.sh" ] && . "$_TMW_LIBEXEC/tmw-lib.sh"

OUT="${1:-/var/etc/tunnel-multiwan/config.json}"
W="$(mktemp -d /tmp/tmw-gen.XXXXXX)" || exit 1
trap 'rm -rf "$W"' EXIT INT TERM

log() { logger -t tunnel-multiwan "$*" 2>/dev/null; printf 'tunnel-multiwan: %s\n' "$*" >&2; }
warn() { log "WARNING: $*"; }
fail() { log "ERROR: $*"; : > "$W/FAILED"; }

COLLECT_FILE="$W/collect.txt"
_collect_cb() { printf '%s\n' "$1" >> "$COLLECT_FILE"; }

# json_append <file> <json> — tambahkan satu elemen ke array JSON di file.
json_append() {
	local f="$1" j="$2"
	if ! jq --argjson o "$j" '. + [$o]' "$f" > "$f.tmp" 2>"$W/jq.err"; then
		fail "jq gagal: $(cat "$W/jq.err" 2>/dev/null)"
		return 1
	fi
	mv "$f.tmp" "$f"
	return 0
}

# ---------- muat UCI ----------
config_load tunnel-multiwan || { log "ERROR: tidak bisa memuat UCI tunnel-multiwan"; exit 1; }

config_get_bool ENABLED global enabled 1
config_get LOG_LEVEL global log_level warning
# v1.0.0-11: dns_port (5353, Xray) tidak dipakai lagi — DNS LAN lewat
# https-dns-proxy :5053/:5054 (lihat tmw-lib.sh).
config_get TPROXY_PORT global tproxy_port 12345
config_get SOCKS_PORT global socks_port 1080
config_get LAN_IFACE global lan_iface br-lan
# v1.0.0-20: IP LAN IPv4 untuk listen tproxy-in. v19 (listen 0.0.0.0) GAGAL:
# Xray/Go tetap bind socket hanya ke IPv6 "::" (terbukti /proc/net/tcp6
# :3039, /proc/net/tcp kosong) meski config sudah listen 0.0.0.0 — jadi
# paket IPv4 tetap tidak punya socket. Bind ke IP LAN spesifik (10.0.0.1)
# MEMAKSA socket IPv4 (Go tidak bisa bind IPv6 untuk IP v4 spesifik).
LAN_IP="$(ip -o -4 addr show dev "$LAN_IFACE" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)"
[ -n "$LAN_IP" ] || LAN_IP="0.0.0.0"
config_get GEODATA_DIR global geodata_dir /usr/share/tmw
# Health-check LB (1.0.0-32): daemon tmw-health.sh memprobe TCP tiap WAN
# anggota pool; WAN mati ditulis ke health-down dan di sini dikeluarkan
# dari pool, WAN sehat lagi dimasukkan kembali. Balancer tetap roundRobin
# sehingga trafik dibagi rata di antara anggota yang sehat saja
# (3 sehat 33/33/33, 2 sehat 50/50, 1 sehat 100%).
# Latar: 2026-12-21 eth1.20 ping normal tapi TCP mati dan eth1.30 putus
# total; roundRobin tanpa health-check mengirim koneksi ke anggota mati.
config_get_bool LB_HEALTHCHECK global lb_healthcheck 0
# Fallback node otomatis (1.0.0-36): observatory Xray memprobe anggota
# pool dari dalam; balancer leastPing memilih anggota hidup tercepat dan
# berpindah sendiri bila yang dipakai mati, TANPA restart service.
# Berbeda dari health-check daemon: tidak ada restart, tapi trafik tidak
# dibagi rata. Default OFF (roundRobin bagi rata).
config_get_bool NODE_FALLBACK global node_fallback 0
config_get FALLBACK_PROBE_URL global fallback_probe_url https://www.gstatic.com/generate_204
config_get FALLBACK_PROBE_INTERVAL global fallback_probe_interval 10s
HEALTH_DOWN_FILE=/var/run/tunnel-multiwan/health-down
tmw_wan_down() {
	[ "$LB_HEALTHCHECK" = 1 ] || return 1
	[ -f "$HEALTH_DOWN_FILE" ] && grep -qx "$1" "$HEALTH_DOWN_FILE" 2>/dev/null
}
# Path geodata efektif + direktori aset Xray (lihat tmw-lib.sh):
# geoip_path/geosite_path (UCI, kosong = <geodata_dir>/<nama>). Geodata
# OPSIONAL — bila file tidak ada/tidak bisa dibaca, rule geo dilewati
# dengan peringatan (bukan gagal start); rule non-geo tetap jalan.
GEOIP_PATH="$(tmw_geo_path geoip)"
GEOSITE_PATH="$(tmw_geo_path geosite)"
GEO_ASSET_DIR="$(tmw_geo_asset_dir)"
case "$LOG_LEVEL" in debug|info|warning|error|none) ;; *) LOG_LEVEL=warning ;; esac

# ---------- state ----------
echo '[]' > "$W/outbounds.json"
echo '[]' > "$W/rules.json"
echo '[]' > "$W/pool.json"
: > "$W/tags.txt"
: > "$W/node_wan.txt"    # node<TAB>wan
: > "$W/wan_index.txt"   # sec<TAB>mark<TAB>table<TAB>mode<TAB>node<TAB>in_lb
: > "$W/doh_ips.txt"
WAN_IDX=0

# ---------- WAN: buat outbound direct + catat pemetaan ----------
_wan_cb() {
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
		*) warn "WAN $sec: mode '$mode' tidak dikenal, pakai direct"; mode=direct ;;
	esac
	[ -z "$mark" ] && mark=$((16 * (WAN_IDX + 1)))
	[ -z "$table" ] && table=$((100 + WAN_IDX))
	WAN_IDX=$((WAN_IDX + 1))
	printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$sec" "$mark" "$table" "$mode" "$node" "$in_lb" >> "$W/wan_index.txt"
	# Outbound direct SELALU dibuat (1.0.0-33), termasuk mode vpn, supaya
	# rule bisa mengarahkan trafik tertentu keluar direct lewat WAN itu di
	# luar pool LB (mis. PortGames -> direct-wan/wwan0). Masuk pool hanya
	# bila mode direct/dual dan in_lb=1 dan WAN sehat.
	json_append "$W/outbounds.json" "$(jq -n --arg tag "direct-$sec" --argjson mark "$mark" \
		'{tag:$tag, protocol:"freedom", streamSettings:{sockopt:{mark:$mark}}}')" || return 0
	printf 'direct-%s\n' "$sec" >> "$W/tags.txt"
	case "$mode" in
		direct|dual)
			if [ "$in_lb" = 1 ] && ! tmw_wan_down "$sec"; then
				json_append "$W/pool.json" "$(jq -n --arg t "direct-$sec" '$t')" || return 0
			elif [ "$in_lb" = 1 ]; then
				warn "WAN $sec mati (health-check), direct-$sec keluar pool"
			fi
			;;
	esac
	case "$mode" in
		vpn|dual)
			[ -n "$node" ] && printf '%s\t%s\n' "$node" "$sec" >> "$W/node_wan.txt"
			;;
	esac
	return 0
}
config_foreach _wan_cb wan

# outbound block (selalu ada)
json_append "$W/outbounds.json" '{"tag":"block","protocol":"blackhole","settings":{"response":{"type":"none"}}}'
printf 'block\n' >> "$W/tags.txt"

# v1.0.0-11: outbound "dns" (modul DNS Xray) DIHAPUS. Alasan (terverifikasi
# di router 2026-12-09 18:43-18:50 WIB): dns-out + rule dns1/dns2 TIDAK
# melayani query DNS klien — modul DNS hanya mengeluarkan SATU request DoH
# (internal/bootstrap, tag xray.system) lalu diam; query klien yang
# "accepted [dns1 -> dns-out]" tidak pernah dijawab dan tidak ada error di
# log. Di VM mekanisme yang sama TERBUKTI jalan (5 eksperimen, DoH
# ter-trigger tiap query), jadi penyebabnya spesifik-router dan tidak bisa
# direproduksi/di-perbaiki dengan yakin dari VM. Sumber Xray 26.11.9
# (proxy/dns/dns.go) menunjukkan jalur ini punya beberapa mode gagal
# DIAM (parse gagal -> drop tanpa log; LookupIP gagal -> tidak ada jawaban
# tanpa error; semua error DNS di level Info, tak terlihat di loglevel
# warning) — tidak layak dipertahankan sebagai jalur DNS LAN.
# Pengganti: https-dns-proxy (paket OpenWrt) yang mendengarkan 127.0.0.1
# :5053/:5054, menerjemahkan DNS -> DoH, dan DoH-nya dilewatkan SOCKS
# Xray 127.0.0.1:1080 (opsi proxy_server socks5://) -> tunnel VLESS.
# SOCKS -> VLESS -> DoH TERBUKTI jalan di router (api.ipify.org via SOCKS
# = IP server VLESS; Google /resolve via SOCKS menjawab). Lihat
# tmw_hdp_setup/tmw_hdp_start di tmw-lib.sh. Objek "dns" di bawah TETAP
# ADA — hanya untuk resolusi INTERNAL Xray (nama node/target tunnel),
# yang terbukti jalan (satu DoH internal di log router); ia tidak lagi
# menerima query klien.

# ---------- streamSettings ----------
# build_stream <transport> <tls 0/1> <sni> <alpn> <ws_path> <ws_host> <grpc_service> <mark> <addr>
#   <fingerprint> <pinned_peer_cert_sha256> <verify_peer_cert_by_name> <utls 0/1> <reality 0/1>
#   <reality_publicKey> <reality_shortId> <reality_spiderX> <ws_heartbeatPeriod> <httpupgrade_host> <httpupgrade_path>
# Catatan Xray 26 (26.11.9): "allowInsecure" DIHAPUS — config yang memuatnya
# DITOLAK xray -test ("migrated to pinnedPeerCertSha256 (pcs) and
# verifyPeerCertByName (vcn)"). Penggantinya: pinnedPeerCertSha256 =
# string hex SHA256 dipisah koma (titik-dua gaya OpenSSL dibuang Xray),
# verifyPeerCertByName = string nama dipisah koma. Keduanya string, BUKAN
# array. Tidak ada field boolean "utls" di tlsSettings — fingerprint yang
# terisi sendiri yang mengaktifkan uTLS; flag utls hanya menjadi gerbang:
# fingerprint dimasukkan bila utls=1 DAN fingerprint tidak kosong.
# REALITY: security="reality" (bukan "tls") + realitySettings {serverName,
# fingerprint, publicKey, shortId, spiderX}.
# v1.0.0-25: pola WS disamakan dengan PassWall2 (Xray 26.11.9): host WS
# sebagai field top-level "host" (bukan headers.Host — deprecated di Xray
# 26, "migrating to independent host"), header User-Agent Chrome 92
# selalu dikirim, ALPN TIDAK ditulis untuk WS ("WebSocket transport with
# ALPN http/1.1 is deprecated"), dan sockopt domainStrategy "UseIP"
# (PassWall2 pakai UseIP + mark 255; Tunnel pakai UseIP + mark WAN).
# v1.0.0-26: fingerprint uTLS juga dihilangkan untuk WS (cermin aturan ALPN
# v25): PassWall2 tidak menulis fingerprint sama sekali di tlsSettings WS
# dan node-nya jalan, sementara Tunnel gagal dengan fingerprint chrome.
# Untuk TCP/TLS dan TCP/REALITY fingerprint tetap dipertahankan.
build_stream() {
	local transport="$1" tls="$2" sni="$3" alpn="$4" ws_path="$5" ws_host="$6" grpc="$7" mark="$8" addr="$9"
	local fingerprint="${10}" pcs="${11}" vcn="${12}" utls="${13}" reality="${14}"
	local reality_publicKey="${15}" reality_shortId="${16}" reality_spiderX="${17}"
	local ws_hb="${18}" hu_host="${19}" hu_path="${20}"
	local sec="none" net="$transport"
	if [ "$tls" = 1 ]; then
		if [ "$reality" = 1 ]; then sec="reality"; else sec="tls"; fi
	fi
	[ -z "$sni" ] && sni="$addr"
	case "$net" in tcp|ws|grpc|httpupgrade) ;; *) net="tcp" ;; esac
	jq -n \
		--arg network "$net" --arg security "$sec" \
		--arg sni "$sni" --arg alpn "$alpn" \
		--arg ws_path "$ws_path" --arg ws_host "$ws_host" \
		--arg grpc "$grpc" --argjson mark "${mark:-0}" \
		--arg fingerprint "$fingerprint" --arg pcs "$pcs" --arg vcn "$vcn" \
		--argjson utls "${utls:-1}" \
		--arg reality_publicKey "$reality_publicKey" --arg reality_shortId "$reality_shortId" \
		--arg reality_spiderX "$reality_spiderX" \
		--arg ws_hb "$ws_hb" --arg hu_host "$hu_host" --arg hu_path "$hu_path" \
		'{
			network: $network, security: $security,
			sockopt: ({domainStrategy: "UseIP"} + (if $mark > 0 then {mark: $mark} else {} end))
		}
		+ (if $network == "ws" then {wsSettings: ({path: $ws_path}
			+ (if $ws_host != "" then {host: $ws_host} else {} end)
			+ {headers: {"User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/92.0.4515.131 Safari/537.36"}}
			+ (if $ws_hb != "" then {heartbeatPeriod: ($ws_hb | tonumber)} else {} end))} else {} end)
		+ (if $network == "grpc" then {grpcSettings: {serviceName: $grpc}} else {} end)
		+ (if $network == "httpupgrade" then {httpupgradeSettings: ({path: (if $hu_path != "" then $hu_path else $ws_path end)}
			+ (if $hu_host != "" then {host: $hu_host} elif $ws_host != "" then {host: $ws_host} else {} end))} else {} end)
		+ (if $security == "tls" then {tlsSettings: ({serverName: $sni}
			+ (if $alpn != "" and $network != "ws" then {alpn: ($alpn | split(","))} else {} end)
			+ (if $utls == 1 and $fingerprint != "" and $network != "ws" then {fingerprint: $fingerprint} else {} end)
			+ (if $pcs != "" then {pinnedPeerCertSha256: $pcs} else {} end)
			+ (if $vcn != "" then {verifyPeerCertByName: $vcn} else {} end))} else {} end)
		+ (if $security == "reality" then {realitySettings: ({serverName: $sni}
			+ {fingerprint: (if $fingerprint != "" then $fingerprint else "chrome" end)}
			+ (if $reality_publicKey != "" then {publicKey: $reality_publicKey} else {} end)
			+ (if $reality_shortId != "" then {shortId: $reality_shortId} else {} end)
			+ (if $reality_spiderX != "" then {spiderX: $reality_spiderX} else {} end))} else {} end)'
}

# build_outbound <proto> <tag> <addr> <port> <uuid> <password> <method> <flow> <alterid> <stream_json>
#   <security> <mux_json|null>
# Cetak JSON outbound, atau "null" bila protokol tidak didukung.
# mux_json: objek mux Xray ({enabled, concurrency, xudpConcurrency,
# xudpProxyUDP443}) atau "null" bila mux mati. Mux adalah field level
# outbound, jadi ditambahkan ke semua protokol.
build_outbound() {
	local proto="$1" tag="$2" addr="$3" port="$4" uuid="$5" password="$6" method="$7" flow="$8" alterid="$9" stream="${10}"
	local security="${11:-auto}" mux_json="${12:-null}"
	case "$proto" in
		vless)
			jq -n --arg tag "$tag" --arg addr "$addr" --argjson port "$port" \
				--arg uuid "$uuid" --arg flow "$flow" --argjson stream "$stream" \
				--argjson mux "$mux_json" \
				'({tag:$tag, protocol:"vless",
				  settings:{vnext:[{address:$addr, port:$port,
				    users:[({id:$uuid, encryption:"none"} + (if $flow != "" then {flow:$flow} else {} end))]}]},
				  streamSettings:$stream}
				 + (if $mux != null then {mux:$mux} else {} end))'
			;;
		vmess)
			jq -n --arg tag "$tag" --arg addr "$addr" --argjson port "$port" \
				--arg uuid "$uuid" --argjson alterid "${alterid:-0}" --arg security "$security" \
				--argjson stream "$stream" --argjson mux "$mux_json" \
				'({tag:$tag, protocol:"vmess",
				  settings:{vnext:[{address:$addr, port:$port,
				    users:[{id:$uuid, alterId:$alterid, security:$security}]}]},
				  streamSettings:$stream}
				 + (if $mux != null then {mux:$mux} else {} end))'
			;;
		trojan)
			jq -n --arg tag "$tag" --arg addr "$addr" --argjson port "$port" \
				--arg password "$password" --argjson stream "$stream" --argjson mux "$mux_json" \
				'({tag:$tag, protocol:"trojan",
				  settings:{servers:[{address:$addr, port:$port, password:$password}]},
				  streamSettings:$stream}
				 + (if $mux != null then {mux:$mux} else {} end))'
			;;
		shadowsocks)
			jq -n --arg tag "$tag" --arg addr "$addr" --argjson port "$port" \
				--arg password "$password" --arg method "$method" --argjson stream "$stream" \
				--argjson mux "$mux_json" \
				'({tag:$tag, protocol:"shadowsocks",
				  settings:{servers:[{address:$addr, port:$port, password:$password, method:$method, uot:false}]},
				  streamSettings:$stream}
				 + (if $mux != null then {mux:$mux} else {} end))'
			;;
		*)
			warn "node: protokol '$proto' tidak didukung, dilewati"
			echo 'null'
			return 0
			;;
	esac
}

# ---------- node: satu outbound proxy per WAN yang memakainya ----------
_node_cb() {
	local sec="$1" en name proto addr port uuid password method flow tls sni alpn transport ws_path ws_host grpc alterid
	local security fingerprint pinned_peer_cert_sha256 verify_peer_cert_by_name utls reality reality_publicKey reality_shortId reality_spiderX
	local ws_heartbeatPeriod httpupgrade_host httpupgrade_path mux mux_concurrency mux_xudpConcurrency mux_xudpProxyUDP443
	local _p _v _pcs_norm _vcn_norm _pcs_old _vcn_old _addr_lc _addr_ok _key_len
	config_get_bool en "$sec" enabled 1
	[ "$en" = 1 ] || return 0
	config_get name "$sec" name "$sec"
	config_get proto "$sec" protocol vless
	config_get addr "$sec" address ""
	config_get port "$sec" port ""
	config_get uuid "$sec" uuid ""
	config_get password "$sec" password ""
	config_get method "$sec" method ""
	config_get flow "$sec" flow ""
	config_get_bool tls "$sec" tls 1
	config_get sni "$sec" sni ""
	config_get alpn "$sec" alpn ""
	config_get transport "$sec" transport tcp
	config_get ws_path "$sec" ws_path ""
	config_get ws_host "$sec" ws_host ""
	config_get grpc "$sec" grpc_service ""
	config_get alterid "$sec" alterid 0
	# opsi baru ala PassWall2 (v1.0.0-8); kosong = tidak dipakai (kompatibel
	# mundur: node lama tanpa opsi ini tetap terbaca seperti sebelumnya)
	config_get security "$sec" security auto
	config_get fingerprint "$sec" fingerprint ""
	# pengganti allowInsecure (dihapus Xray 26): pin SHA256 + verifikasi nama
	config_get pinned_peer_cert_sha256 "$sec" pinned_peer_cert_sha256 ""
	config_get verify_peer_cert_by_name "$sec" verify_peer_cert_by_name ""
	config_get_bool utls "$sec" utls 1
	config_get_bool reality "$sec" reality 0
	config_get reality_publicKey "$sec" reality_publicKey ""
	config_get reality_shortId "$sec" reality_shortId ""
	config_get reality_spiderX "$sec" reality_spiderX ""
	config_get ws_heartbeatPeriod "$sec" ws_heartbeatPeriod ""
	config_get httpupgrade_host "$sec" httpupgrade_host ""
	config_get httpupgrade_path "$sec" httpupgrade_path ""
	config_get_bool mux "$sec" mux 0
	config_get mux_concurrency "$sec" mux_concurrency 8
	config_get mux_xudpConcurrency "$sec" mux_xudpConcurrency 8
	config_get mux_xudpProxyUDP443 "$sec" mux_xudpProxyUDP443 reject
	[ -n "$addr" ] || { warn "node $sec ($name): address kosong, dilewati"; return 0; }
	case "$port" in ''|*[!0-9]*) warn "node $sec ($name): port '$port' tidak valid, dilewati"; return 0 ;; esac
	[ "$port" -ge 1 ] && [ "$port" -le 65535 ] || { warn "node $sec ($name): port di luar 1-65535, dilewati"; return 0; }
	case "$proto" in
		vless|vmess)
			[ -n "$uuid" ] || { warn "node $sec ($name): uuid kosong, dilewati"; return 0; }
			;;
		trojan)
			[ -n "$password" ] || { warn "node $sec ($name): password kosong, dilewati"; return 0; }
			;;
		shadowsocks)
			[ -n "$password" ] || { warn "node $sec ($name): password kosong, dilewati"; return 0; }
			[ -n "$method" ] || { warn "node $sec ($name): method kosong, dilewati"; return 0; }
			# Method 2022-blake3 butuh kunci base64 dengan panjang persis
			# (16 byte aes-128, 32 byte aes-256/chacha20). Kunci yang tidak
			# valid membuat SELURUH config ditolak Xray 26 ("invalid key:
			# bad key"), jadi node seperti itu dilewati dengan peringatan.
			case "$method" in
				2022-blake3-aes-128-gcm) _key_len=16 ;;
				2022-blake3-aes-256-gcm|2022-blake3-chacha20-poly1305) _key_len=32 ;;
				*) _key_len=0 ;;
			esac
			if [ "$_key_len" -gt 0 ]; then
				if ! printf '%s' "$password" | base64 -d > "$W/sskey" 2>/dev/null; then
					warn "node $sec ($name): password bukan base64 valid untuk $method, dilewati"
					return 0
				fi
				if [ "$(wc -c < "$W/sskey")" -ne "$_key_len" ]; then
					warn "node $sec ($name): kunci $method harus $_key_len byte (base64), dilewati"
					return 0
				fi
				rm -f "$W/sskey"
			fi
			;;
		*)
			warn "node $sec ($name): protokol '$proto' tidak didukung, dilewati"; return 0
			;;
	esac
	if [ -n "$flow" ] && [ "$tls" != 1 ]; then
		warn "node $sec ($name): flow butuh TLS, flow diabaikan"
		flow=""
	fi
	# validasi opsi baru (v1.0.0-8)
	case "$security" in auto|aes-128-gcm|chacha20-poly1305) ;; *) security=auto ;; esac
	# normalisasi pin sertifikat: Xray 26 minta string hex dipisah koma,
	# tiap pin 64 karakter hex (32 byte); titik-dua/spasi dibuang. Pin yang
	# tidak valid diabaikan dengan peringatan (bukan gagal start).
	if [ -n "$pinned_peer_cert_sha256" ]; then
		_pcs_norm=""; _pcs_old="$IFS"; IFS=','
		for _p in $pinned_peer_cert_sha256; do
			_p="$(printf '%s' "$_p" | tr -d ' :')"
			if printf '%s' "$_p" | grep -Eq '^[0-9a-fA-F]{64}$'; then
				_pcs_norm="${_pcs_norm:+$_pcs_norm,}$(printf '%s' "$_p" | tr 'A-F' 'a-f')"
			else
				warn "node $sec ($name): pin sertifikat '$_p' bukan 64 karakter hex, diabaikan"
			fi
		done
		IFS="$_pcs_old"
		pinned_peer_cert_sha256="$_pcs_norm"
	fi
	# normalisasi verify-by-name: nama dipisah koma, spasi dibuang
	if [ -n "$verify_peer_cert_by_name" ]; then
		_vcn_norm=""; _vcn_old="$IFS"; IFS=','
		for _v in $verify_peer_cert_by_name; do
			_v="$(printf '%s' "$_v" | tr -d ' ')"
			[ -n "$_v" ] && _vcn_norm="${_vcn_norm:+$_vcn_norm,}$_v"
		done
		IFS="$_vcn_old"
		verify_peer_cert_by_name="$_vcn_norm"
	fi
	if [ "$reality" = 1 ] && [ "$tls" != 1 ]; then
		warn "node $sec ($name): REALITY butuh TLS, reality diabaikan"
		reality=0
	fi
	if [ "$reality" = 1 ] && [ -z "$reality_publicKey" ]; then
		warn "node $sec ($name): REALITY tanpa publicKey, node dilewati"
		return 0
	fi
	# Xray 26 melarang VLESS/Trojan TANPA TLS ke alamat publik — satu node
	# seperti itu membuat SELURUH config ditolak xray -test ("vless/trojan
	# without TLS ... is prohibited unless the server address is a private
	# IP or domain"), service tidak bisa start. Node seperti itu dilewati
	# dengan peringatan; yang diizinkan hanya alamat privat/loopback/
	# link-local/localhost (terverifikasi empiris di Xray 26.11.9: 10/8,
	# 172.16/12, 192.168/16, 169.254/16, 127/8, ::1, localhost LOLOS;
	# IP publik dan domain publik GAGAL). VMess/SS tanpa TLS tidak kena
	# larangan ini (punya enkripsi sendiri) dan tetap diizinkan.
	case "$proto" in
		vless|trojan)
			if [ "$tls" != 1 ]; then
				_addr_lc="$(printf '%s' "$addr" | tr 'A-Z' 'a-z')"
				_addr_ok=0
				if [ "$_addr_lc" = localhost ]; then
					_addr_ok=1
				elif printf '%s' "$_addr_lc" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
					case "$_addr_lc" in
						127.*|10.*|192.168.*|169.254.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) _addr_ok=1 ;;
					esac
				elif printf '%s' "$_addr_lc" | grep -Eq ':'; then
					case "$_addr_lc" in
						::1|fc:*|fd:*|fe8:*|fe9:*|fea:*|feb:*) _addr_ok=1 ;;
					esac
				fi
				if [ "$_addr_ok" != 1 ]; then
					warn "node $sec ($name): $proto tanpa TLS ke alamat publik '$addr' dilarang Xray 26 — node dilewati (pakai TLS, atau alamat privat)"
					return 0
				fi
			fi
			;;
	esac
	if [ "$reality" = 1 ] && [ -z "$reality_publicKey" ]; then
		warn "node $sec ($name): REALITY tanpa publicKey — Xray akan menolak config ini"
	fi
	case "$ws_heartbeatPeriod" in ''|*[!0-9]*)
		[ -n "$ws_heartbeatPeriod" ] && warn "node $sec ($name): ws_heartbeatPeriod '$ws_heartbeatPeriod' bukan angka, diabaikan"
		ws_heartbeatPeriod=""
		;;
	esac
	case "$mux_concurrency" in ''|*[!0-9]*) mux_concurrency=8 ;; esac
	case "$mux_xudpConcurrency" in ''|*[!0-9]*) mux_xudpConcurrency=8 ;; esac
	case "$mux_xudpProxyUDP443" in reject|allow|skip) ;; *) mux_xudpProxyUDP443=reject ;; esac
	# objek mux (null bila mux mati) — dibangun sekali, dipakai build_outbound
	local mux_json='null'
	if [ "$mux" = 1 ]; then
		mux_json="$(jq -n --argjson c "$mux_concurrency" --argjson x "$mux_xudpConcurrency" \
			--arg u "$mux_xudpProxyUDP443" '{enabled:true, concurrency:$c, xudpConcurrency:$x, xudpProxyUDP443:$u}')" \
			|| { fail "gagal membangun mux node $sec"; return 0; }
	fi
	case "$alterid" in ''|*[!0-9]*) alterid=0 ;; esac
	# cari WAN yang memakai node ini
	local found=0 w mark in_lb stream obj tag
	while IFS="$(printf '\t')" read -r n w; do
		[ "$n" = "$sec" ] || continue
		found=1
		mark="$(awk -F'\t' -v s="$w" '$1==s {print $2}' "$W/wan_index.txt")"
		in_lb="$(awk -F'\t' -v s="$w" '$1==s {print $6}' "$W/wan_index.txt")"
		[ -n "$mark" ] || continue
		tag="proxy-$sec-$w"
		stream="$(build_stream "$transport" "$tls" "$sni" "$alpn" "$ws_path" "$ws_host" "$grpc" "$mark" "$addr" "$fingerprint" "$pinned_peer_cert_sha256" "$verify_peer_cert_by_name" "$utls" "$reality" "$reality_publicKey" "$reality_shortId" "$reality_spiderX" "$ws_heartbeatPeriod" "$httpupgrade_host" "$httpupgrade_path")" || { fail "gagal membangun streamSettings node $sec"; return 0; }
		obj="$(build_outbound "$proto" "$tag" "$addr" "$port" "$uuid" "$password" "$method" "$flow" "$alterid" "$stream" "$security" "$mux_json")" || { fail "gagal membangun outbound node $sec"; return 0; }
		[ "$obj" = "null" ] && continue
		json_append "$W/outbounds.json" "$obj" || return 0
		printf '%s\n' "$tag" >> "$W/tags.txt"
		if [ "$in_lb" = 1 ] && ! tmw_wan_down "$w"; then
			json_append "$W/pool.json" "$(jq -n --arg t "$tag" '$t')" || return 0
		elif [ "$in_lb" = 1 ]; then
			warn "WAN $w mati (health-check), $tag keluar pool"
		fi
	done < "$W/node_wan.txt"
	[ "$found" = 0 ] && warn "node $sec ($name): tidak dipakai WAN mana pun, dilewati"
	return 0
}
config_foreach _node_cb node

# ---------- DNS ----------
# Peta host DoH terkenal -> IP (dipakai untuk routing query DoH lewat tunnel
# dan pinning hostname di dns.hosts, supaya tidak perlu bootstrap DNS).
doh_map() {
	case "$1" in
		dns.google) echo "8.8.8.8 8.8.4.4" ;;
		cloudflare-dns.com|one.one.one.one) echo "1.1.1.1 1.0.0.1" ;;
		dns.quad9.net) echo "9.9.9.9 149.112.112.112" ;;
		doh.opendns.com) echo "208.67.222.222 208.67.220.220" ;;
		dns.adguard-dns.com) echo "94.140.14.14 94.140.15.15" ;;
		*) echo "" ;;
	esac
}

config_get_bool DNS_ENABLED dns enabled 1
config_get DOH1 dns doh 'https://dns.google/dns-query'
config_get DOH2 dns doh2 'https://cloudflare-dns.com/dns-query'

build_dns_json() {
	local servers='[]' hosts='{}' url host ips ip _di=0
	for url in "$DOH1" "$DOH2"; do
		[ -z "$url" ] && { _di=$((_di + 1)); continue; }
		case "$url" in
			https://*) ;;
			*) warn "DoH URL '$url' harus https://, dilewati"; _di=$((_di + 1)); continue ;;
		esac
		servers="$(printf '%s' "$servers" | jq --arg u "$url" '. + [{address: $u}]')" || return 1
		host="$(printf '%s' "$url" | sed -e 's#^https://##' -e 's#/.*##' -e 's#:.*##')"
		[ -n "$host" ] || { _di=$((_di + 1)); continue; }
		if printf '%s' "$host" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
			printf '%s\n' "$host" >> "$W/doh_ips.txt"
			printf '%s\n' "$host" >> "$W/doh_ips_$_di.txt"
		else
			ips="$(doh_map "$host")"
			if [ -z "$ips" ]; then
				warn "DoH host '$host' tidak ada di peta bawaan — query DoH ke host ini tidak bisa dipaksa lewat tunnel (tambahkan IP-nya ke doh_map di gen-config.sh)"
				_di=$((_di + 1))
				continue
			fi
			for ip in $ips; do printf '%s\n' "$ip" >> "$W/doh_ips.txt"; printf '%s\n' "$ip" >> "$W/doh_ips_$_di.txt"; done
			hosts="$(printf '%s' "$hosts" | jq --arg h "$host" \
				--argjson a "$(printf '%s' "$ips" | jq -R -s 'split(" ") | map(select(length > 0))')" \
				'. + {($h): $a}')" || return 1
		fi
		_di=$((_di + 1))
	done
	# fallback: bila tidak ada server valid, pakai default
	if [ "$(printf '%s' "$servers" | jq 'length')" = "0" ]; then
		warn "tidak ada upstream DoH valid — pakai default Google + Cloudflare"
		servers='[{"address":"https://dns.google/dns-query"},{"address":"https://cloudflare-dns.com/dns-query"}]'
		hosts='{"dns.google":["8.8.8.8","8.8.4.4"],"cloudflare-dns.com":["1.1.1.1","1.0.0.1"]}'
		printf '8.8.8.8\n8.8.4.4\n1.1.1.1\n1.0.0.1\n' > "$W/doh_ips.txt"
		printf '8.8.8.8\n' > "$W/doh_ips_0.txt"
		printf '1.1.1.1\n' > "$W/doh_ips_1.txt"
	fi
	jq -n --argjson hosts "$hosts" --argjson servers "$servers" \
		'{hosts: $hosts, servers: $servers, queryStrategy: "UseIPv4"}'
}
DNS_JSON="$(build_dns_json)" || { fail "gagal membangun bagian DNS"; exit 1; }

# ---------- rules ----------
# cari tag proxy untuk satu WAN (mode vpn/dual): proxy-<node>-<wan>
wan_proxy_tag() {
	local w="$1" node=""
	node="$(awk -F'\t' -v s="$w" '$1==s {print $5}' "$W/wan_index.txt")"
	[ -n "$node" ] && printf 'proxy-%s-%s' "$node" "$w"
	return 0
}
# cari tag proxy untuk satu node; bila $2 (wan) diisi, pakai itu; bila tidak,
# pakai WAN pertama yang memakai node tersebut.
node_proxy_tag() {
	local node="$1" w="$2"
	if [ -n "$w" ]; then
		printf 'proxy-%s-%s' "$node" "$w"
		return 0
	fi
	w="$(awk -F'\t' -v n="$node" '$1==n {print $2; exit}' "$W/node_wan.txt")"
	[ -n "$w" ] && printf 'proxy-%s-%s' "$node" "$w"
	return 0
}

# _mk_rule <matcher-json> <otag> <btag>
_mk_rule() {
	jq -n --argjson m "$1" --arg o "$2" --arg b "$3" \
		'$m + (if $b != "" then {balancerTag: $b} else {outboundTag: $o} end) + {type: "field"}'
}

_rule_cb() {
	local sec="$1" en name type geosite geoip port target wan node otag btag matcher
	local custom_geosite custom_geoip source_port network matcher2
	matcher2=""
	config_get_bool en "$sec" enabled 1
	[ "$en" = 1 ] || return 0
	config_get name "$sec" name "$sec"
	config_get type "$sec" type domain
	config_get geosite "$sec" geosite ""
	config_get geoip "$sec" geoip ""
	config_get custom_geosite "$sec" custom_geosite ""
	config_get custom_geoip "$sec" custom_geoip ""
	config_get port "$sec" port ""
	config_get source_port "$sec" source_port ""
	config_get network "$sec" network ""
	# pilihan "custom" di LuCI: pakai nilai manual
	[ "$geosite" = custom ] && geosite="$custom_geosite"
	[ "$geoip" = custom ] && geoip="$custom_geoip"
	config_get target "$sec" target lb
	config_get wan "$sec" wan ""
	config_get node "$sec" node ""
	otag=""; btag=""
	case "$target" in
		wan-direct) otag="direct-$wan" ;;
		wan-vpn) otag="$(wan_proxy_tag "$wan")" ;;
		node) otag="$(node_proxy_tag "$node" "$wan")" ;;
		lb) btag="lb-pool" ;;
		block) otag="block" ;;
		*) warn "rule $sec ($name): target '$target' tidak dikenal, dilewati"; return 0 ;;
	esac
	if [ -n "$otag" ]; then
		if ! grep -qx "$otag" "$W/tags.txt" 2>/dev/null; then
			warn "rule $sec ($name): target '$otag' tidak ada (WAN/node nonaktif?), dilewati"
			return 0
		fi
	fi
	if [ -n "$btag" ]; then
		if [ "$(jq 'length' "$W/pool.json")" = "0" ]; then
			warn "rule $sec ($name): pool LB kosong, dilewati"
			return 0
		fi
	fi
	case "$type" in
		domain)
			: > "$COLLECT_FILE"
			config_list_foreach "$sec" domain _collect_cb
			matcher="$(jq -n --argjson d "$(jq -R -s 'split("\n") | map(select(length > 0))' "$COLLECT_FILE")" '{domain: $d}')"
			[ "$(printf '%s' "$matcher" | jq '.domain | length')" = "0" ] && { warn "rule $sec ($name): daftar domain kosong, dilewati"; return 0; }
			;;
		geosite)
			[ -n "$geosite" ] || { warn "rule $sec ($name): geosite kosong, dilewati"; return 0; }
			# Geodata OPSIONAL: file hilang/rusak -> rule dilewati, Xray tetap jalan.
			if ! tmw_geo_ok "$GEOSITE_PATH"; then
				warn "rule $sec ($name): geosite.dat tidak ditemukan/tidak bisa dibaca di $GEOSITE_PATH — rule dilewati (geodata opsional; install paket tunnel-multiwan-geodata atau atur geosite_path di Settings)"
				return 0
			fi
			# Xray hanya punya satu direktori aset (XRAY_LOCATION_ASSET):
			# file di luar direktori itu tidak bisa dipakai (path absolut
			# di ext: ditolak Xray), jadi rule dilewati dengan peringatan.
			_gsdir="${GEOSITE_PATH%/*}"
			if [ "$_gsdir" != "$GEO_ASSET_DIR" ]; then
				warn "rule $sec ($name): geosite.dat di luar direktori aset Xray ($GEO_ASSET_DIR) — rule dilewati (samakan geoip_path dan geosite_path ke satu direktori)"
				return 0
			fi
			# geosite:/geoip: butuh XRAY_LOCATION_ASSET=$GEO_ASSET_DIR saat xray jalan
			# (diatur init script); ext: path absolut DITOLAK Xray ("asset path must
			# stay in asset directory").
			matcher="$(jq -n --arg g "$geosite" '{domain: ["geosite:" + $g]}')"
			;;
		geoip)
			[ -n "$geoip" ] || { warn "rule $sec ($name): geoip kosong, dilewati"; return 0; }
			if ! tmw_geo_ok "$GEOIP_PATH"; then
				warn "rule $sec ($name): geoip.dat tidak ditemukan/tidak bisa dibaca di $GEOIP_PATH — rule dilewati (geodata opsional; install paket tunnel-multiwan-geodata atau atur geoip_path di Settings)"
				return 0
			fi
			_gidir="${GEOIP_PATH%/*}"
			if [ "$_gidir" != "$GEO_ASSET_DIR" ]; then
				warn "rule $sec ($name): geoip.dat di luar direktori aset Xray ($GEO_ASSET_DIR) — rule dilewati (samakan geoip_path dan geosite_path ke satu direktori)"
				return 0
			fi
			matcher="$(jq -n --arg g "$geoip" '{ip: ["geoip:" + $g]}')"
			;;
		ip)
			: > "$COLLECT_FILE"
			config_list_foreach "$sec" ip _collect_cb
			matcher="$(jq -n --argjson a "$(jq -R -s 'split("\n") | map(select(length > 0))' "$COLLECT_FILE")" '{ip: $a}')"
			[ "$(printf '%s' "$matcher" | jq '.ip | length')" = "0" ] && { warn "rule $sec ($name): daftar ip kosong, dilewati"; return 0; }
			;;
		port)
			[ -n "$port" ] || { warn "rule $sec ($name): port kosong, dilewati"; return 0; }
			matcher="$(jq -n --arg p "$port" '{port: $p}')"
			;;
		all)
			# v1.0.0-27: type "all" BUKAN berarti "tanpa kondisi". Kalau rule
			# juga mengisi geosite/geoip (mis. rule Iklan: geosite custom
			# oisd-full + geoip custom malicious -> block), kondisi itu WAJIB
			# dipakai sebagai matcher. Sebelum v27, branch ini mengabaikan
			# geosite/geoip dan menghasilkan catch-all {"network":"tcp,udp"}
			# yang menelan SEMUA trafik (socks-in + tproxy-in -> block).
			if [ -n "$geosite" ]; then
				# Validasi sama seperti branch geosite): file hilang/rusak
				# atau di luar direktori aset Xray -> rule dilewati.
				if ! tmw_geo_ok "$GEOSITE_PATH"; then
					warn "rule $sec ($name): geosite.dat tidak ditemukan/tidak bisa dibaca di $GEOSITE_PATH — rule dilewati (geodata opsional; install paket tunnel-multiwan-geodata atau atur geosite_path di Settings)"
					return 0
				fi
				_gsdir="${GEOSITE_PATH%/*}"
				if [ "$_gsdir" != "$GEO_ASSET_DIR" ]; then
					warn "rule $sec ($name): geosite.dat di luar direktori aset Xray ($GEO_ASSET_DIR) — rule dilewati (samakan geoip_path dan geosite_path ke satu direktori)"
					return 0
				fi
				matcher="$(jq -n --arg g "$geosite" '{domain: ["geosite:" + $g]}')"
				if [ -n "$geoip" ]; then
					if ! tmw_geo_ok "$GEOIP_PATH"; then
						warn "rule $sec ($name): geoip.dat tidak ditemukan/tidak bisa dibaca di $GEOIP_PATH — rule dilewati (geodata opsional; install paket tunnel-multiwan-geodata atau atur geoip_path di Settings)"
						return 0
					fi
					_gidir="${GEOIP_PATH%/*}"
					if [ "$_gidir" != "$GEO_ASSET_DIR" ]; then
						warn "rule $sec ($name): geoip.dat di luar direktori aset Xray ($GEO_ASSET_DIR) — rule dilewati (samakan geoip_path dan geosite_path ke satu direktori)"
						return 0
					fi
					# v1.0.0-29: Xray meng-AND-kan domain+ip dalam satu rule,
					# jadi geosite+geoip dalam satu rule hanya memblokir
					# trafik yang cocok KEDUANYA (terbukti 2026-12-20: rule
					# Iklan OISD-FULL+MALICIOUS tidak memblokir domain iklan
					# mana pun). Maksud user adalah OR: pisahkan jadi dua
					# rule dengan target sama, matcher2 diterbitkan di bawah.
					matcher2="$(jq -n --arg g "$geoip" '{ip: ["geoip:" + $g]}')"
				fi
			elif [ -n "$geoip" ]; then
				if ! tmw_geo_ok "$GEOIP_PATH"; then
					warn "rule $sec ($name): geoip.dat tidak ditemukan/tidak bisa dibaca di $GEOIP_PATH — rule dilewati (geodata opsional; install paket tunnel-multiwan-geodata atau atur geoip_path di Settings)"
					return 0
				fi
				_gidir="${GEOIP_PATH%/*}"
				if [ "$_gidir" != "$GEO_ASSET_DIR" ]; then
					warn "rule $sec ($name): geoip.dat di luar direktori aset Xray ($GEO_ASSET_DIR) — rule dilewati (samakan geoip_path dan geosite_path ke satu direktori)"
					return 0
				fi
				matcher="$(jq -n --arg g "$geoip" '{ip: ["geoip:" + $g]}')"
			else
				matcher='{"network":"tcp,udp"}'
				[ "$target" = "block" ] && warn "rule $sec ($name): catch-all ke block tanpa kondisi — semua trafik diblokir"
			fi
			;;
		*)
			warn "rule $sec ($name): type '$type' tidak dikenal, dilewati"; return 0
			;;
	esac
	# filter tambahan: source port + network (berlaku untuk semua tipe match)
	if [ -n "$source_port" ]; then
		matcher="$(printf '%s' "$matcher" | jq --arg p "$source_port" '. + {sourcePort: $p}')" || return 0
	fi
	case "$network" in
		tcp|udp)
			matcher="$(printf '%s' "$matcher" | jq --arg n "$network" '. + {network: $n}')" || return 0
			;;
		''|tcp,udp) ;;
		*) warn "rule $sec ($name): network '$network' tidak dikenal, diabaikan" ;;
	esac
	json_append "$W/rules.json" "$(_mk_rule "$matcher" "$otag" "$btag")" || return 0
	if [ -n "$matcher2" ]; then
		if [ -n "$source_port" ]; then
			matcher2="$(printf '%s' "$matcher2" | jq --arg p "$source_port" '. + {sourcePort: $p}')" || return 0
		fi
		case "$network" in
			tcp|udp) matcher2="$(printf '%s' "$matcher2" | jq --arg n "$network" '. + {network: $n}')" || return 0 ;;
		esac
		json_append "$W/rules.json" "$(_mk_rule "$matcher2" "$otag" "$btag")" || return 0
	fi
	return 0
}
config_foreach _rule_cb rule

# ---------- rakit routing ----------
# v1.0.0-11: rule 0 (dns1/dns2 -> dns-out) DIHAPUS bersama outbound dns-out
# (lihat atas). DNS LAN kini lewat https-dns-proxy :5053/:5054, bukan Xray.
# v1.0.0-16: USE_LB dihitung SEKALI di sini dari pool.json. Sebelumnya,
# DOH_RULE, FINAL_RULE, dan BALANCERS masing-masing mengecek pool.json
# sendiri; kalau ketiganya tidak sepakat (atau config basi/race), routing
# bisa merujuk balancer "lb-pool" yang tidak ada di config — Xray -test
# TIDAK menangkap ini (hanya validasi struktur), tapi saat runtime semua
# trafik TPROXY gagal (SYN_SENT/[UNREPLIED]) karena balancer tak ada.
# Dengan satu flag, rules dan balancers dijamin konsisten.
if [ "$(jq 'length' "$W/pool.json" 2>/dev/null)" != "0" ] && [ -s "$W/pool.json" ]; then
	USE_LB=1
else
	USE_LB=0
fi
log "pool LB: $(cat "$W/pool.json" 2>/dev/null) (USE_LB=$USE_LB)"

# 1) DoH lewat tunnel (sebelum rule user)
DOH_RULE='null'
if [ -s "$W/doh_ips.txt" ]; then
	DOH_IPS_JSON="$(jq -R -s 'split("\n") | map(select(length > 0)) | map(. + "/32")' "$W/doh_ips.txt")"
	if [ "$USE_LB" = 1 ]; then
		DOH_RULE="$(jq -n --argjson ips "$DOH_IPS_JSON" '{type:"field", ip:$ips, port:"443", balancerTag:"lb-pool"}')"
	else
		FIRST_DIRECT="$(grep '^direct-' "$W/tags.txt" | head -n 1)"
		if [ -n "$FIRST_DIRECT" ]; then
			DOH_RULE="$(jq -n --argjson ips "$DOH_IPS_JSON" --arg o "$FIRST_DIRECT" '{type:"field", ip:$ips, port:"443", outboundTag:$o}')"
			warn "pool LB kosong — query DoH lewat $FIRST_DIRECT (direct), bukan tunnel"
		fi
	fi
fi

# 2) bypass IP privat -> direct WAN pertama
PRIV_RULE='null'
FIRST_DIRECT="$(grep '^direct-' "$W/tags.txt" | head -n 1)"
if [ -n "$FIRST_DIRECT" ]; then
	PRIV_RULE="$(jq -n --arg o "$FIRST_DIRECT" \
		'{type:"field", ip:["10.0.0.0/8","172.16.0.0/12","192.168.0.0/16"], outboundTag:$o}')"
fi

# 3) final: pool LB, atau direct pertama, atau proxy pertama
FINAL_RULE='null'
if [ "$USE_LB" = 1 ]; then
	FINAL_RULE='{"type":"field","network":"tcp,udp","balancerTag":"lb-pool"}'
elif [ -n "$FIRST_DIRECT" ]; then
	FINAL_RULE="$(jq -n --arg o "$FIRST_DIRECT" '{type:"field", network:"tcp,udp", outboundTag:$o}')"
else
	FIRST_PROXY="$(grep '^proxy-' "$W/tags.txt" | head -n 1)"
	if [ -n "$FIRST_PROXY" ]; then
		FINAL_RULE="$(jq -n --arg o "$FIRST_PROXY" '{type:"field", network:"tcp,udp", outboundTag:$o}')"
	fi
fi
if [ "$FINAL_RULE" = 'null' ]; then
	fail "tidak ada WAN/outbound yang bisa dipakai (semua WAN nonaktif?)"
	exit 1
fi

ROUTING_RULES="$(jq -n \
	--argjson a "$DOH_RULE" --argjson b "$(cat "$W/rules.json")" \
	--argjson c "$PRIV_RULE" --argjson d "$FINAL_RULE" \
	'[$a, $b[], $c, $d] | map(select(. != null))')"

# ---------- balancers ----------
OBSERVATORY='null'
if [ "$USE_LB" = 1 ]; then
	POOL_N="$(jq 'length' "$W/pool.json")"
	if [ "$NODE_FALLBACK" = 1 ] && [ "$POOL_N" -ge 2 ]; then
		BALANCERS="$(jq -n --argjson sel "$(cat "$W/pool.json")" \
			'[{tag:"lb-pool", selector:$sel, strategy:{type:"leastPing"}}]')"
		OBSERVATORY="$(jq -n --argjson sel "$(cat "$W/pool.json")" \
			--arg url "$FALLBACK_PROBE_URL" --arg iv "$FALLBACK_PROBE_INTERVAL" \
			'{subjectSelector:$sel, probeUrl:$url, probeInterval:$iv, enableConcurrency:true}')"
	else
		BALANCERS="$(jq -n --argjson sel "$(cat "$W/pool.json")" \
			'[{tag:"lb-pool", selector:$sel, strategy:{type:"roundRobin"}}]')"
	fi
else
	BALANCERS='[]'
fi

# ---------- inbounds ----------
# v1.0.0-11: inbound DNS Xray (dokodemo-door 5353/5354, "dns1"/"dns2")
# DIHAPUS. DNS LAN kini dilayani https-dns-proxy (127.0.0.1:5053/:5054),
# bukan Xray — lihat tmw-lib.sh (tmw_hdp_setup). Xray hanya menyediakan
# SOCKS 1080 (transport DoH https-dns-proxy -> tunnel VLESS) + TPROXY.
# Riwayat: v1.0.0-9 ke bawah, dokodemo-door meneruskan query mentah ke
# :53 (plain DNS) yang DIBLOKIR lewat tunnel; v1.0.0-10 menggantinya
# dengan outbound "dns" + rule dns1/dns2, tapi di router itu tidak
# melayani query klien (hanya satu DoH internal, lalu diam) — dihapus
# di v1.0.0-11. Objek "dns" (DoH internal Xray) TETAP ADA di config.
# CATATAN KOMPATIBILITAS: protokol "tunnel" (nama baru dokodemo-door)
# TIDAK ada di Xray 25.1.30 feed OpenWrt ("unknown config id: tunnel") —
# pakai "dokodemo-door" + field "network" (bukan "allowedNetwork", field
# itu milik "tunnel" dan diabaikan dokodemo-door). Terverifikasi -test OK
# di 25.1.30 DAN 26.11.9.
# routeOnly:true (2026-12-24): domain hasil sniff hanya untuk routing
# (geosite Iklan), IP tujuan TIDAK dioverride ke domain — tanpa ini proxy
# me-resolve ulang lewat Google (DNS Google muncul di BrowserLeaks), dan
# metadataOnly:true mematikan adblock geosite. Jangan diubah salah satu.
INBOUNDS="$(jq -n --argjson tproxy_port "$TPROXY_PORT" --argjson socks_port "$SOCKS_PORT" --arg lan_ip "$LAN_IP" '[
	{tag:"tproxy-in", protocol:"dokodemo-door", listen:"0.0.0.0", port:$tproxy_port,
	 settings:{followRedirect:true, network:"tcp,udp"},
	 sniffing:{enabled:true, destOverride:["http","tls","quic"], metadataOnly:false, routeOnly:true}},
	{tag:"socks-in", protocol:"socks", listen:"127.0.0.1", port:$socks_port,
	 settings:{auth:"noauth", udp:true}}
]')"

# v1.0.0-21: GANTI TPROXY -> REDIRECT (NAT). TPROXY GAGAL total meski socket
# IPv4 ada (v20, listen 10.0.0.1): socket IPv4 spesifik bukan wildcard,
# lookup TPROXY kernel untuk destinasi asing tidak menemukannya; socket
# wildcard 0.0.0.0 selalu dibind Go/Xray ke IPv6 "::" saja. REDIRECT tidak
# butuh socket transparan / IP_TRANSPARENT / policy routing mark — paket
# di-NAT ke port lokal, socket normal menerimanya, dokodemo-door
# followRedirect membaca SO_ORIGINAL_DST. nft redirect HANYA valid di chain
# nat (tabel tmw-nat), bukan di filter tmw. Inbound tproxy-in: listen
# 0.0.0.0, TANPA sockopt tproxy. (Tag tetap "tproxy-in" agar log konsisten.)
# ---------- rakit config akhir ----------
mkdir -p "$(dirname "$OUT")"
if [ "$BALANCERS" = '[]' ]; then
	jq -n \
		--arg loglevel "$LOG_LEVEL" \
		--argjson dns "$DNS_JSON" \
		--argjson inbounds "$INBOUNDS" \
		--argjson outbounds "$(cat "$W/outbounds.json")" \
		--argjson rules "$ROUTING_RULES" \
		'{
			log: {loglevel: $loglevel, access: "/var/log/tunnel-multiwan-access.log"},
			dns: $dns,
			inbounds: $inbounds,
			outbounds: $outbounds,
			routing: {domainStrategy: "AsIs", rules: $rules}
		}' > "$OUT.tmp" || { fail "gagal merakit config akhir"; exit 1; }
else
	jq -n \
		--arg loglevel "$LOG_LEVEL" \
		--argjson dns "$DNS_JSON" \
		--argjson inbounds "$INBOUNDS" \
		--argjson outbounds "$(cat "$W/outbounds.json")" \
		--argjson balancers "$BALANCERS" \
		--argjson observatory "$OBSERVATORY" \
		--argjson rules "$ROUTING_RULES" \
		'{
			log: {loglevel: $loglevel, access: "/var/log/tunnel-multiwan-access.log"},
			dns: $dns,
			inbounds: $inbounds,
			outbounds: $outbounds,
			routing: {domainStrategy: "AsIs", balancers: $balancers, rules: $rules}
		} + (if $observatory != null then {observatory: $observatory} else {} end)' > "$OUT.tmp" || { fail "gagal merakit config akhir"; exit 1; }
fi

# Validasi konsistensi (v1.0.0-16): setiap balancerTag yang dirujuk rules
# HARUS ada di routing.balancers. Xray -test tidak menangkap rujukan
# balancer yang hilang, tapi saat runtime trafik yang kena rule itu gagal
# total (SYN_SENT/[UNREPLIED]). Kalau tidak konsisten, batalkan — config
# lama dipertahankan, jangan tulis config rusak.
if ! jq -e '[.routing.rules[] | select(.balancerTag != null) | .balancerTag] as $refs | [.routing.balancers[]? | .tag] as $defs | ($refs - $defs) | length == 0' "$OUT.tmp" >/dev/null 2>&1; then
	log "ERROR: routing merujuk balancer yang tidak ada di config (refs: $(jq -c '[.routing.rules[] | select(.balancerTag != null) | .balancerTag]' "$OUT.tmp" 2>/dev/null), defs: $(jq -c '[.routing.balancers[]? | .tag]' "$OUT.tmp" 2>/dev/null)) — config dibatalkan, config lama dipertahankan"
	rm -f "$OUT.tmp"
	exit 1
fi

if [ -f "$W/FAILED" ]; then
	log "ERROR: generate config gagal, config lama dipertahankan"
	exit 1
fi

mv "$OUT.tmp" "$OUT"
log "config ditulis ke $OUT"
exit 0
