#!/bin/sh
# test-node.sh - ukur latency TCP connect ke node (ms), untuk LuCI Node.
# Pemakaian:
#   test-node.sh <alamat> <port>   -> {"address":..,"port":..,"ok":true,"ms":38}
#   test-node.sh --all             -> {"results":[{"section":..,"address":..,"port":..,"ok":..,"ms":..}, ...]}
# Output JSON ke stdout; selalu keluar 0 bila JSON berhasil ditulis.
# Metode (urutan): curl %{time_connect} bila ada; lalu nc + polling
# /proc/net/tcp{,6} untuk state ESTABLISHED (latensi connect sebenarnya);
# terakhir nc biasa (hanya tahu terhubung/gagal, ms null bila latensi
# tidak terukur). Timeout per node 5 dtk (3 dtk di --all).
# Butuh: jq, date, nc dan/atau curl. Tidak mengubah UCI apa pun.

. /lib/functions.sh

# now_ms - milidetik sejak epoch (date +%s%N; fallback detik bila %N tak ada)
now_ms() {
	local t
	t="$(date +%s%N 2>/dev/null)"
	case "$t" in
		''|*[!0-9]*) t="$(date +%s 2>/dev/null)"; printf '%s' "$((t * 1000))" ;;
		*) printf '%s' "$((t / 1000000))" ;;
	esac
}

# ip_to_hex4 <ipv4> - dotted decimal -> hex little-endian /proc/net/tcp
# contoh: 192.168.1.1 -> 0101A8C0
ip_to_hex4() {
	local a b c d
	IFS=. read -r a b c d <<EOF
$1
EOF
	printf '%02X%02X%02X%02X' "$d" "$c" "$b" "$a"
}

# resolve_ipv4 <host> - hostname -> IPv4 (bagian jawaban nslookup BusyBox);
# bila input sudah IPv4 literal, kembalikan apa adanya. Kosong bila gagal.
resolve_ipv4() {
	local host="$1"
	case "$host" in
		''|*[!0-9.]*) ;;
		*) printf '%s' "$host"; return 0 ;;
	esac
	command -v nslookup >/dev/null 2>&1 || return 0
	nslookup "$host" 2>/dev/null | awk '
		/^Name:/ { in_answer = 1; next }
		in_answer && /^Address/ && $NF ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print $NF; exit }
	' 2>/dev/null
}

# test_one <host> <port> <timeout> - tulis JSON hasil tes satu node ke stdout
test_one() {
	local host="$1" port="$2" timeout="$3"
	local ok=0 ms="" tc start end elapsed ip hexip hexport ncpid i
	[ -n "$timeout" ] || timeout=5

	# Metode 1: curl %{time_connect} (paling akurat bila curl ada).
	if command -v curl >/dev/null 2>&1; then
		tc="$(curl -o /dev/null -s -w '%{time_connect}' --connect-timeout "$timeout" \
			--max-time "$((timeout + 2))" "https://$host:$port/" 2>/dev/null)"
		case "$tc" in
			''|0|0.000|0.000000) ;;
			*)
				ms="$(awk -v t="$tc" 'BEGIN { printf "%d", t * 1000 }' 2>/dev/null)"
				case "$ms" in
					''|*[!0-9]*) ms="" ;;
					*) ok=1 ;;
				esac
				;;
		esac
	fi

	# Metode 2: nc di background + polling /proc/net/tcp{,6} untuk
	# ESTABLISHED (01) ke IP:port tujuan — latensi connect sebenarnya.
	# nc BusyBox menunggu server menutup koneksi (VLESS tidak menutup),
	# jadi jangan ukur dari exit nc; deteksi dari state socket.
	if [ "$ok" != 1 ] && command -v nc >/dev/null 2>&1; then
		ip="$(resolve_ipv4 "$host")"
		if [ -n "$ip" ]; then
			hexip="$(ip_to_hex4 "$ip")"
			hexport="$(printf '%04X' "$port" 2>/dev/null)"
			start="$(now_ms)"
			nc -w "$timeout" "$host" "$port" </dev/null >/dev/null 2>&1 &
			ncpid=$!
			i=0
			while [ "$i" -lt $((timeout * 10)) ]; do
				if grep -q " ${hexip}:${hexport} 01 " /proc/net/tcp /proc/net/tcp6 2>/dev/null; then
					end="$(now_ms)"
					ms=$((end - start))
					ok=1
					break
				fi
				kill -0 "$ncpid" 2>/dev/null || break
				sleep 0.1
				i=$((i + 1))
			done
			kill "$ncpid" 2>/dev/null
			wait "$ncpid" 2>/dev/null
		fi
	fi

	# Metode 3: nc biasa — hanya tahu terhubung/gagal. Bila nc menunggu
	# sampai timeout habis, artinya connect BERHASIL (gagal connect
	# keluar cepat dengan kode non-nol), tapi latensi tidak terukur.
	if [ "$ok" != 1 ] && command -v nc >/dev/null 2>&1; then
		start="$(now_ms)"
		if command -v timeout >/dev/null 2>&1; then
			timeout "$timeout" nc -w "$timeout" "$host" "$port" </dev/null >/dev/null 2>&1
			rc=$?
		else
			nc -w "$timeout" "$host" "$port" </dev/null >/dev/null 2>&1
			rc=$?
		fi
		end="$(now_ms)"
		elapsed=$((end - start))
		if [ "$rc" = 0 ] || [ "$rc" = 124 ]; then
			ok=1
			# Keluar cepat = server menutup cepat, elapsed ~ latensi connect.
			# Menunggu sampai timeout = latensi tidak terukur (ms null).
			if [ "$elapsed" -lt $(((timeout - 1) * 1000)) ]; then
				ms="$elapsed"
			else
				ms=""
			fi
		fi
	fi

	if [ "$ok" = 1 ]; then
		if [ -n "$ms" ]; then
			jq -n --arg host "$host" --argjson port "$port" --argjson ms "$ms" \
				'{address: $host, port: $port, ok: true, ms: $ms}'
		else
			jq -n --arg host "$host" --argjson port "$port" \
				'{address: $host, port: $port, ok: true, ms: null}'
		fi
	else
		if command -v nc >/dev/null 2>&1 || command -v curl >/dev/null 2>&1; then
			jq -n --arg host "$host" --argjson port "$port" \
				'{address: $host, port: $port, ok: false, ms: null, error: "connect gagal / timeout"}'
		else
			jq -n --arg host "$host" --argjson port "$port" \
				'{address: $host, port: $port, ok: false, ms: null, error: "nc/curl tidak tersedia di router"}'
		fi
	fi
}

if [ "$1" = "--all" ]; then
	# Tes semua node UCI, sekuensial, timeout 3 dtk per node.
	config_load tunnel-multiwan
	RESULTS='[]'
	_test_all_cb() {
		local sec="$1" addr port one
		config_get addr "$sec" address ""
		config_get port "$sec" port ""
		[ -n "$addr" ] && [ -n "$port" ] || return 0
		one="$(test_one "$addr" "$port" 3)"
		RESULTS="$(printf '%s' "$RESULTS" | jq --argjson one "$one" --arg section "$sec" \
			'. + [($one + {section: $section})]')"
	}
	config_foreach _test_all_cb node
	jq -n --argjson results "$RESULTS" '{results: $results}'
	exit 0
fi

if [ -n "$1" ] && [ -n "$2" ]; then
	test_one "$1" "$2" 5
	exit 0
fi

echo '{"ok":false,"error":"pemakaian: test-node.sh <alamat> <port> | test-node.sh --all"}'
exit 0
