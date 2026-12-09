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
config_get DNS_PORT global dns_port 5353
config_get TPROXY_PORT global tproxy_port 12345
config_get SOCKS_PORT global socks_port 1080
config_get GEODATA_DIR global geodata_dir /usr/share/tmw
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
	case "$mode" in
		direct|dual)
			json_append "$W/outbounds.json" "$(jq -n --arg tag "direct-$sec" --argjson mark "$mark" \
				'{tag:$tag, protocol:"freedom", streamSettings:{sockopt:{mark:$mark}}}')" || return 0
			printf 'direct-%s\n' "$sec" >> "$W/tags.txt"
			if [ "$in_lb" = 1 ]; then
				json_append "$W/pool.json" "$(jq -n --arg t "direct-$sec" '$t')" || return 0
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

# ---------- streamSettings ----------
# build_stream <transport> <tls 0/1> <sni> <alpn> <ws_path> <ws_host> <grpc_service> <mark> <addr>
build_stream() {
	local transport="$1" tls="$2" sni="$3" alpn="$4" ws_path="$5" ws_host="$6" grpc="$7" mark="$8" addr="$9"
	local sec="none" net="$transport"
	[ "$tls" = 1 ] && sec="tls"
	[ -z "$sni" ] && sni="$addr"
	case "$net" in tcp|ws|grpc|httpupgrade) ;; *) net="tcp" ;; esac
	jq -n \
		--arg network "$net" --arg security "$sec" \
		--arg sni "$sni" --arg alpn "$alpn" \
		--arg ws_path "$ws_path" --arg ws_host "$ws_host" \
		--arg grpc "$grpc" --argjson mark "${mark:-0}" \
		'{
			network: $network, security: $security,
			sockopt: (if $mark > 0 then {mark: $mark} else {} end)
		}
		+ (if $network == "ws" then {wsSettings: ({path: $ws_path} + (if $ws_host != "" then {headers: {Host: $ws_host}} else {} end))} else {} end)
		+ (if $network == "grpc" then {grpcSettings: {serviceName: $grpc}} else {} end)
		+ (if $network == "httpupgrade" then {httpupgradeSettings: ({path: $ws_path} + (if $ws_host != "" then {host: $ws_host} else {} end))} else {} end)
		+ (if $security == "tls" then {tlsSettings: ({serverName: $sni} + (if $alpn != "" then {alpn: ($alpn | split(","))} else {} end))} else {} end)'
}

# build_outbound <proto> <tag> <addr> <port> <uuid> <password> <method> <flow> <alterid> <stream_json>
# Cetak JSON outbound, atau "null" bila protokol tidak didukung.
build_outbound() {
	local proto="$1" tag="$2" addr="$3" port="$4" uuid="$5" password="$6" method="$7" flow="$8" alterid="$9" stream="${10}"
	case "$proto" in
		vless)
			jq -n --arg tag "$tag" --arg addr "$addr" --argjson port "$port" \
				--arg uuid "$uuid" --arg flow "$flow" --argjson stream "$stream" \
				'{tag:$tag, protocol:"vless",
				  settings:{vnext:[{address:$addr, port:$port,
				    users:[({id:$uuid, encryption:"none"} + (if $flow != "" then {flow:$flow} else {} end))]}]},
				  streamSettings:$stream}'
			;;
		vmess)
			jq -n --arg tag "$tag" --arg addr "$addr" --argjson port "$port" \
				--arg uuid "$uuid" --argjson alterid "${alterid:-0}" --argjson stream "$stream" \
				'{tag:$tag, protocol:"vmess",
				  settings:{vnext:[{address:$addr, port:$port,
				    users:[{id:$uuid, alterId:$alterid, security:"auto"}]}]},
				  streamSettings:$stream}'
			;;
		trojan)
			jq -n --arg tag "$tag" --arg addr "$addr" --argjson port "$port" \
				--arg password "$password" --argjson stream "$stream" \
				'{tag:$tag, protocol:"trojan",
				  settings:{servers:[{address:$addr, port:$port, password:$password}]},
				  streamSettings:$stream}'
			;;
		shadowsocks)
			jq -n --arg tag "$tag" --arg addr "$addr" --argjson port "$port" \
				--arg password "$password" --arg method "$method" --argjson stream "$stream" \
				'{tag:$tag, protocol:"shadowsocks",
				  settings:{servers:[{address:$addr, port:$port, password:$password, method:$method, uot:false}]},
				  streamSettings:$stream}'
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
			;;
		*)
			warn "node $sec ($name): protokol '$proto' tidak didukung, dilewati"; return 0
			;;
	esac
	if [ -n "$flow" ] && [ "$tls" != 1 ]; then
		warn "node $sec ($name): flow butuh TLS, flow diabaikan"
		flow=""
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
		stream="$(build_stream "$transport" "$tls" "$sni" "$alpn" "$ws_path" "$ws_host" "$grpc" "$mark" "$addr")" || { fail "gagal membangun streamSettings node $sec"; return 0; }
		obj="$(build_outbound "$proto" "$tag" "$addr" "$port" "$uuid" "$password" "$method" "$flow" "$alterid" "$stream")" || { fail "gagal membangun outbound node $sec"; return 0; }
		[ "$obj" = "null" ] && continue
		json_append "$W/outbounds.json" "$obj" || return 0
		printf '%s\n' "$tag" >> "$W/tags.txt"
		if [ "$in_lb" = 1 ]; then
			json_append "$W/pool.json" "$(jq -n --arg t "$tag" '$t')" || return 0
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
	local custom_geosite custom_geoip source_port network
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
			matcher='{"network":"tcp,udp"}'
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
	return 0
}
config_foreach _rule_cb rule

# ---------- rakit routing ----------
# 1) DoH lewat tunnel (paling atas, sebelum rule user)
DOH_RULE='null'
if [ -s "$W/doh_ips.txt" ]; then
	DOH_IPS_JSON="$(jq -R -s 'split("\n") | map(select(length > 0)) | map(. + "/32")' "$W/doh_ips.txt")"
	if [ "$(jq 'length' "$W/pool.json")" != "0" ]; then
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
if [ "$(jq 'length' "$W/pool.json")" != "0" ]; then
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
if [ "$(jq 'length' "$W/pool.json")" != "0" ]; then
	BALANCERS="$(jq -n --argjson sel "$(cat "$W/pool.json")" \
		'[{tag:"lb-pool", selector:$sel, strategy:{type:"roundRobin"}}]')"
else
	BALANCERS='[]'
fi

# ---------- inbounds ----------
# DNS: Xray 26 TIDAK punya inbound "dns" (terverifikasi: "unknown config id: dns").
# Sebagai gantinya, dua inbound "dokodemo-door" (5353, 5354) meneruskan query DNS mentah
# ke IP server DoH (port 53) lewat routing -> lb-pool -> tunnel VLESS. Query
# terenkripsi di dalam tunnel, tidak bocor ke ISP. Modul DNS Xray (DoH) dipakai
# untuk resolusi internal Xray sendiri (nama node, target tunnel).
# CATATAN KOMPATIBILITAS: protokol "tunnel" (nama baru dokodemo-door) TIDAK ada di
# Xray 25.1.30 feed OpenWrt ("unknown config id: tunnel") — pakai "dokodemo-door"
# + field "network" (bukan "allowedNetwork", field itu milik "tunnel" dan
# diabaikan dokodemo-door). Terverifikasi -test OK di 25.1.30 DAN 26.11.9.
DNS_INBOUNDS='[]'
_i=0
for _f in "$W/doh_ips_0.txt" "$W/doh_ips_1.txt"; do
	[ -f "$_f" ] || continue
	_ip="$(head -n 1 "$_f")"
	[ -n "$_ip" ] || continue
	_p=$((DNS_PORT + _i))
	_t="dns$((_i + 1))"
	DNS_INBOUNDS="$(printf '%s' "$DNS_INBOUNDS" | jq --argjson port "$_p" --arg ip "$_ip" --arg tag "$_t" \
		'. + [{tag:$tag, protocol:"dokodemo-door", port:$port, settings:{address:$ip, port:53, followRedirect:true, network:"tcp,udp"}}]')" || { fail "gagal membangun inbound DNS"; exit 1; }
	_i=$((_i + 1))
done
INBOUNDS="$(jq -n --argjson dns "$DNS_INBOUNDS" --argjson tproxy_port "$TPROXY_PORT" --argjson socks_port "$SOCKS_PORT" '[
	$dns[],
	{tag:"tproxy-in", protocol:"dokodemo-door", port:$tproxy_port,
	 settings:{followRedirect:true, network:"tcp,udp"},
	 sniffing:{enabled:true, destOverride:["http","tls","quic"], metadataOnly:false},
	 streamSettings:{sockopt:{tproxy:"tproxy"}}},
	{tag:"socks-in", protocol:"socks", listen:"127.0.0.1", port:$socks_port,
	 settings:{auth:"noauth", udp:true}}
]')"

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
			log: {loglevel: $loglevel},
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
		--argjson rules "$ROUTING_RULES" \
		'{
			log: {loglevel: $loglevel},
			dns: $dns,
			inbounds: $inbounds,
			outbounds: $outbounds,
			routing: {domainStrategy: "AsIs", balancers: $balancers, rules: $rules}
		}' > "$OUT.tmp" || { fail "gagal merakit config akhir"; exit 1; }
fi

if [ -f "$W/FAILED" ]; then
	log "ERROR: generate config gagal, config lama dipertahankan"
	exit 1
fi

mv "$OUT.tmp" "$OUT"
log "config ditulis ke $OUT"
exit 0
