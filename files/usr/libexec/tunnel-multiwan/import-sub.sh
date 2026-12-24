#!/bin/sh
# import-sub.sh - impor node dari subscription (URL atau file lokal)
# Pemakaian: import-sub.sh <URL-atau-path-file>
# Output JSON ke stdout: {"added":N,"skipped":N,"errors":[...]}
# Mendukung: vless://, vmess://, trojan://, ss:// ; isi polos atau base64.
# Sejak 1.0.0-9: VLESS membaca juga fingerprint (fp), REALITY
# (security=reality -> tls=1 + reality=1, pbk, sid, spiderX) — sebelumnya
# node REALITY hasil import mendapat tls=0/reality=0 (VLESS polos, ditolak
# Xray 26 ke alamat publik); Trojan/VMess membaca fp bila ada di link.
# Sejak 1.0.0-10: auto-assign — node pertama yang baru ditambahkan otomatis
# dikaitkan ke WAN yang referensi node-nya kosong/tidak ada (WAN yang sudah
# menunjuk node valid tidak diubah); memperbaiki kegagalan 2026-12-09 (WAN
# 'n1' vs node 'node1', outbound VPN tidak terbentuk).
# Butuh: uci, jq, wget (uclient-fetch), base64.

[ -n "$TMW_DEBUG" ] && set -x

SRC="$1"
[ -n "$SRC" ] || { echo '{"added":0,"skipped":0,"errors":["tidak ada URL/file"]}' ; exit 1; }

W="$(mktemp -d /tmp/tmw-sub.XXXXXX)" || exit 1
trap 'rm -rf "$W"' EXIT INT TERM
: > "$W/errors.txt"
ADDED=0
SKIPPED=0
FIRST_ADDED=""

err() { printf '%s\n' "$*" >> "$W/errors.txt"; }

# ---------- ambil konten ----------
if [ -f "$SRC" ]; then
	cp "$SRC" "$W/raw.txt"
elif printf '%s' "$SRC" | grep -Eq '^https?://'; then
	if ! wget -qO "$W/raw.txt" --timeout=20 "$SRC" 2>"$W/wget.err"; then
		err "gagal mengunduh subscription: $(cat "$W/wget.err" 2>/dev/null | head -n 1)"
		jq -n --argjson e "$(jq -R -s 'split("\n") | map(select(length > 0))' "$W/errors.txt")" \
			'{added:0, skipped:0, errors:$e}'
		exit 0
	fi
else
	err "argumen bukan file maupun URL http(s): $SRC"
	jq -n --argjson e "$(jq -R -s 'split("\n") | map(select(length > 0))' "$W/errors.txt")" \
		'{added:0, skipped:0, errors:$e}'
	exit 0
fi

# kalau isi berupa satu blob base64 tanpa "://", coba decode
if ! grep -q '://' "$W/raw.txt" 2>/dev/null; then
	if base64 -d "$W/raw.txt" > "$W/decoded.txt" 2>/dev/null && grep -q '://' "$W/decoded.txt" 2>/dev/null; then
		mv "$W/decoded.txt" "$W/raw.txt"
	fi
fi
tr -d '\r' < "$W/raw.txt" > "$W/links.txt"

# ---------- helper ----------
# urldecode: %XX -> byte (untuk nama node & parameter)
# Dipakai awk (portabel, tanpa bashisme; dash printf tidak kenal \xHH).
urldecode() {
	local s="$1"
	s="$(printf '%s' "$s" | tr '+' ' ')"
	printf '%s' "$s" | awk '
	function hexval(h,    v, i, c) {
		h = toupper(h); v = 0
		for (i = 1; i <= length(h); i++) {
			c = substr(h, i, 1)
			v = v * 16 + index("0123456789ABCDEF", c) - 1
		}
		return v
	}
	{
		out = ""
		while (match($0, /%[0-9A-Fa-f][0-9A-Fa-f]/)) {
			out = out substr($0, 1, RSTART - 1)
			out = out sprintf("%c", hexval(substr($0, RSTART + 1, 2)))
			$0 = substr($0, RSTART + 3)
		}
		out = out $0
		printf "%s", out
	}'
}

# ambil nilai parameter query (?a=1&b=2) — $1=query, $2=kunci
qparam() {
	local q="$1" k="$2" v=""
	v="$(printf '%s' "$q" | tr '&' '\n' | grep "^$k=" | head -n 1 | cut -d= -f2-)"
	[ -n "$v" ] && urldecode "$v"
}

# node sudah ada? (address+port+uuid/password sama)
node_exists() {
	# $1=address $2=port $3=uuid-atau-password
	local addr="$1" port="$2" cred="$3"
	uci show tunnel-multiwan 2>/dev/null | grep -q "=node$" || return 1
	local sec
	for sec in $(uci show tunnel-multiwan 2>/dev/null | grep '=node$' | cut -d. -f2 | cut -d= -f1); do
		local a p u pw
		a="$(uci get "tunnel-multiwan.$sec.address" 2>/dev/null)"
		p="$(uci get "tunnel-multiwan.$sec.port" 2>/dev/null)"
		u="$(uci get "tunnel-multiwan.$sec.uuid" 2>/dev/null)"
		pw="$(uci get "tunnel-multiwan.$sec.password" 2>/dev/null)"
		if [ "$a" = "$addr" ] && [ "$p" = "$port" ] && { [ "$u" = "$cred" ] || [ "$pw" = "$cred" ]; }; then
			return 0
		fi
	done
	return 1
}

add_node() {
	# $1=protocol, lalu pasangan key=value via stdin? — pakai argumen posisi:
	# add_node <proto> <name> <address> <port> <uuid> <password> <method> <flow> <tls> <transport> <sni> <alpn> <ws_path> <ws_host> <grpc>
	#          <fingerprint> <reality 0/1> <reality_publicKey> <reality_shortId> <reality_spiderX>
	local proto="$1" name="$2" addr="$3" port="$4" uuid="$5" password="$6" method="$7" flow="$8" tls="$9" transport="${10}" sni="${11}" alpn="${12}" ws_path="${13}" ws_host="${14}" grpc="${15}"
	local fingerprint="${16}" reality="${17}" reality_publicKey="${18}" reality_shortId="${19}" reality_spiderX="${20}"
	local sec
	sec="$(uci add tunnel-multiwan node 2>/dev/null)" || { err "gagal menambah section node"; return 1; }
	[ -z "$FIRST_ADDED" ] && FIRST_ADDED="$sec"
	uci set "tunnel-multiwan.$sec.enabled=1"
	uci set "tunnel-multiwan.$sec.name=$name"
	uci set "tunnel-multiwan.$sec.protocol=$proto"
	uci set "tunnel-multiwan.$sec.address=$addr"
	uci set "tunnel-multiwan.$sec.port=$port"
	[ -n "$uuid" ] && uci set "tunnel-multiwan.$sec.uuid=$uuid"
	[ -n "$password" ] && uci set "tunnel-multiwan.$sec.password=$password"
	[ -n "$method" ] && uci set "tunnel-multiwan.$sec.method=$method"
	[ -n "$flow" ] && uci set "tunnel-multiwan.$sec.flow=$flow"
	uci set "tunnel-multiwan.$sec.tls=$tls"
	uci set "tunnel-multiwan.$sec.transport=$transport"
	[ -n "$sni" ] && uci set "tunnel-multiwan.$sec.sni=$sni"
	[ -n "$alpn" ] && uci set "tunnel-multiwan.$sec.alpn=$alpn"
	[ -n "$ws_path" ] && uci set "tunnel-multiwan.$sec.ws_path=$ws_path"
	[ -n "$ws_host" ] && uci set "tunnel-multiwan.$sec.ws_host=$ws_host"
	[ -n "$grpc" ] && uci set "tunnel-multiwan.$sec.grpc_service=$grpc"
	[ -n "$fingerprint" ] && uci set "tunnel-multiwan.$sec.fingerprint=$fingerprint"
	[ "$reality" = 1 ] && uci set "tunnel-multiwan.$sec.reality=1"
	[ -n "$reality_publicKey" ] && uci set "tunnel-multiwan.$sec.reality_publicKey=$reality_publicKey"
	[ -n "$reality_shortId" ] && uci set "tunnel-multiwan.$sec.reality_shortId=$reality_shortId"
	[ -n "$reality_spiderX" ] && uci set "tunnel-multiwan.$sec.reality_spiderX=$reality_spiderX"
	uci commit tunnel-multiwan 2>/dev/null
	ADDED=$((ADDED + 1))
	return 0
}

# ---------- parser per skema ----------
parse_vless() {
	# vless://uuid@host:port?params#nama
	local link="$1" rest uuid hostport host port query name tls flow transport sni alpn ws_path ws_host grpc security fingerprint reality reality_publicKey reality_shortId reality_spiderX
	rest="${link#vless://}"
	name="${rest##*#}"; [ "$name" = "$rest" ] && name="" || rest="${rest%#*}"
	name="$(urldecode "$name")"
	query="${rest##*\?}"; [ "$query" = "$rest" ] && query="" || rest="${rest%\?*}"
	uuid="${rest%%@*}"; hostport="${rest#*@}"
	host="${hostport%%:*}"; port="${hostport##*:}"
	[ -z "$name" ] && name="$host:$port"
	# security: tls -> TLS biasa; reality -> TLS + REALITY (butuh tls=1,
	# kalau tidak gen-config mengabaikan reality); lainnya (none/dll) -> polos.
	tls=0; reality=0
	security="$(qparam "$query" security)"
	case "$security" in
		tls) tls=1 ;;
		reality) tls=1; reality=1 ;;
	esac
	flow="$(qparam "$query" flow)"
	transport="$(qparam "$query" type)"; [ -z "$transport" ] && transport=tcp
	sni="$(qparam "$query" sni)"
	alpn="$(qparam "$query" alpn)"
	ws_path="$(qparam "$query" path)"
	ws_host="$(qparam "$query" host)"
	grpc="$(qparam "$query" serviceName)"
	fingerprint="$(qparam "$query" fp)"
	reality_publicKey="$(qparam "$query" pbk)"
	reality_shortId="$(qparam "$query" sid)"
	reality_spiderX="$(qparam "$query" spiderX)"
	node_exists "$host" "$port" "$uuid" && { SKIPPED=$((SKIPPED + 1)); return 0; }
	add_node vless "$name" "$host" "$port" "$uuid" "" "" "$flow" "$tls" "$transport" "$sni" "$alpn" "$ws_path" "$ws_host" "$grpc" "$fingerprint" "$reality" "$reality_publicKey" "$reality_shortId" "$reality_spiderX"
}

parse_vmess() {
	# vmess://base64(json)
	local link="$1" b64 json name addr port uuid aid net tls sni path host transport fingerprint
	b64="${link#vmess://}"
	json="$(printf '%s' "$b64" | base64 -d 2>/dev/null)" || { err "vmess: base64 tidak valid"; return 0; }
	name="$(printf '%s' "$json" | jq -r '.ps // empty')"
	addr="$(printf '%s' "$json" | jq -r '.add // empty')"
	port="$(printf '%s' "$json" | jq -r '.port // empty')"
	uuid="$(printf '%s' "$json" | jq -r '.id // empty')"
	aid="$(printf '%s' "$json" | jq -r '.aid // 0')"
	net="$(printf '%s' "$json" | jq -r '.net // "tcp"')"
	tls=0; [ "$(printf '%s' "$json" | jq -r '.tls // empty')" = "tls" ] && tls=1
	sni="$(printf '%s' "$json" | jq -r '.sni // empty')"
	path="$(printf '%s' "$json" | jq -r '.path // empty')"
	host="$(printf '%s' "$json" | jq -r '.host // empty')"
	fingerprint="$(printf '%s' "$json" | jq -r '.fp // empty')"
	[ -z "$name" ] && name="$addr:$port"
	[ -n "$addr" ] && [ -n "$port" ] && [ -n "$uuid" ] || { err "vmess: field wajib kosong ($name)"; return 0; }
	node_exists "$addr" "$port" "$uuid" && { SKIPPED=$((SKIPPED + 1)); return 0; }
	# alterid disimpan? gen-config pakai default 0 — vmess lama jarang dipakai; abaikan aid.
	add_node vmess "$name" "$addr" "$port" "$uuid" "" "" "" "$tls" "$net" "$sni" "" "$path" "$host" "" "$fingerprint" 0 "" "" ""
}

parse_trojan() {
	# trojan://password@host:port?params#nama
	local link="$1" rest pw hostport host port query name tls transport sni alpn ws_path ws_host fingerprint
	rest="${link#trojan://}"
	name="${rest##*#}"; [ "$name" = "$rest" ] && name="" || rest="${rest%#*}"
	name="$(urldecode "$name")"
	query="${rest##*\?}"; [ "$query" = "$rest" ] && query="" || rest="${rest%\?*}"
	pw="$(urldecode "${rest%%@*}")"; hostport="${rest#*@}"
	host="${hostport%%:*}"; port="${hostport##*:}"
	[ -z "$name" ] && name="$host:$port"
	tls=1
	transport="$(qparam "$query" type)"; [ -z "$transport" ] && transport=tcp
	sni="$(qparam "$query" sni)"
	alpn="$(qparam "$query" alpn)"
	ws_path="$(qparam "$query" path)"
	ws_host="$(qparam "$query" host)"
	fingerprint="$(qparam "$query" fp)"
	node_exists "$host" "$port" "$pw" && { SKIPPED=$((SKIPPED + 1)); return 0; }
	add_node trojan "$name" "$host" "$port" "" "$pw" "" "" "$tls" "$transport" "$sni" "$alpn" "$ws_path" "$ws_host" "" "$fingerprint" 0 "" "" ""
}

parse_ss() {
	# ss://base64(method:password@host:port)#nama  ATAU  ss://base64(method:password)@host:port#nama
	local link="$1" rest name b64 decoded method password hostport host port
	rest="${link#ss://}"
	name="${rest##*#}"; [ "$name" = "$rest" ] && name="" || rest="${rest%#*}"
	name="$(urldecode "$name")"
	if printf '%s' "$rest" | grep -q '@'; then
		# bentuk kedua: base64(method:password)@host:port
		b64="${rest%%@*}"; hostport="${rest#*@}"
		decoded="$(printf '%s' "$b64" | base64 -d 2>/dev/null)"
		method="${decoded%%:*}"; password="${decoded#*:}"
	else
		decoded="$(printf '%s' "$rest" | base64 -d 2>/dev/null)" || { err "ss: base64 tidak valid"; return 0; }
		# decoded = method:password@host:port
		method="${decoded%%:*}"
		password="$(printf '%s' "${decoded#*:}" | cut -d@ -f1)"
		hostport="${decoded##*@}"
	fi
	host="${hostport%%:*}"; port="${hostport##*:}"
	[ -z "$name" ] && name="$host:$port"
	[ -n "$method" ] && [ -n "$password" ] && [ -n "$host" ] && [ -n "$port" ] || { err "ss: field tidak lengkap ($name)"; return 0; }
	node_exists "$host" "$port" "$password" && { SKIPPED=$((SKIPPED + 1)); return 0; }
	add_node shadowsocks "$name" "$host" "$port" "" "$password" "$method" "" 0 tcp "" "" "" "" ""
}

# auto-assign (sejak 1.0.0-10): kaitkan node pertama yang baru ditambahkan
# ke WAN yang referensi node-nya kosong atau menunjuk section yang tidak ada
# (bukan node). Memperbaiki kegagalan 2026-12-09: WAN menunjuk 'n1' sementara
# node hasil import bernama 'node1', sehingga outbound VPN tidak pernah
# terbentuk dan trafik jatuh direct. WAN yang sudah menunjuk node valid
# TIDAK diubah. Log ke stderr (stdout khusus JSON hasil import).
# Cek keberadaan section memakai `uci get <cfg>.<sec>` 2-bagian (bentuk
# kanonik uci asli: mengembalikan tipe section, "node" bila valid) — ini
# benar untuk section bernama MAUPUN anonim (uci add membuat section
# anonim cfgXXXXXX; `uci show` menampilkannya sebagai @node[N], jadi grep
# `uci show` TIDAK bisa memetakan nama cfg ke section dan akan salah
# menganggap referensi ke node anonim sebagai menggantung).
auto_assign_wan() {
	[ -n "$FIRST_ADDED" ] || return 0
	local w node t assigned=0
	for w in $(uci show tunnel-multiwan 2>/dev/null | grep '=wan$' | cut -d. -f2 | cut -d= -f1); do
		node="$(uci get "tunnel-multiwan.$w.node" 2>/dev/null)"
		t=""
		[ -n "$node" ] && t="$(uci get "tunnel-multiwan.$node" 2>/dev/null)"
		if [ "$t" != "node" ]; then
			uci set "tunnel-multiwan.$w.node=$FIRST_ADDED" 2>/dev/null
			assigned=1
			printf 'auto-assign: WAN %s -> node %s (referensi lama "%s" kosong/tidak ada)\n' "$w" "$FIRST_ADDED" "$node" >&2
		fi
	done
	[ "$assigned" = 1 ] && uci commit tunnel-multiwan 2>/dev/null
	return 0
}

# ---------- proses tiap baris ----------
while IFS= read -r line || [ -n "$line" ]; do
	line="$(printf '%s' "$line" | sed -e 's/^[ \t]*//' -e 's/[ \t]*$//')"
	[ -z "$line" ] && continue
	case "$line" in \#*) continue ;; esac
	case "$line" in
		vless://*) parse_vless "$line" ;;
		vmess://*) parse_vmess "$line" ;;
		trojan://*) parse_trojan "$line" ;;
		ss://*) parse_ss "$line" ;;
		*) err "skema tidak didukung: $(printf '%s' "$line" | cut -c1-40)" ;;
	esac
done < "$W/links.txt"

# auto-assign node baru ke WAN yang referensi node-nya rusak/kosong
auto_assign_wan

jq -n --argjson a "$ADDED" --argjson s "$SKIPPED" \
	--argjson e "$(jq -R -s 'split("\n") | map(select(length > 0))' "$W/errors.txt")" \
	'{added:$a, skipped:$s, errors:$e}'
exit 0
