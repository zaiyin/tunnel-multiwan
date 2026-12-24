#!/bin/sh
# tmw-health.sh — health-check per-WAN untuk load balance bagi rata.
# Probe TCP/HTTPS lewat tiap interface WAN anggota pool (paralel). WAN yang
# gagal DOWN_Tx berturut-turut dikeluarkan dari pool (ditulis ke
# health-down, dibaca gen-config.sh), WAN yang sukses UP_Tx dimasukkan
# lagi. Anti-flap 1.0.0-34: default down 3x, up 4x, jeda restart 180s
# (wan3 terbukti flapping keluar-masuk dalam hitungan menit).
# Pool yang tersisa tetap roundRobin = dibagi rata di antara yang sehat:
# 3 sehat -> 33/33/33, 2 sehat -> 50/50, 1 sehat -> 100%.
# Latar 2026-12-21: eth1.20 ping normal tapi TCP mati, eth1.30 putus
# total; roundRobin tanpa health-check mengirim koneksi ke anggota mati.
# Opsi UCI: global.lb_healthcheck (default 1), global.lb_probe_interval
# (detik, default 15), global.lb_probe_url (default https://1.1.1.1/),
# global.lb_probe_url2 (cadangan bila url pertama gagal, default
# https://8.8.8.8/; kosongkan untuk mematikan probe cadangan).

. /lib/functions.sh
STATE_DIR=/var/run/tunnel-multiwan
DOWN_FILE="$STATE_DIR/health-down"
RESTART_LOCK="$STATE_DIR/health-restart.lock"
mkdir -p "$STATE_DIR"
[ -f "$DOWN_FILE" ] || : > "$DOWN_FILE"

log() { logger -t tunnel-multiwan "health: $*"; echo "health: $*"; }

# Daftar WAN anggota pool: sec<TAB>interface. Dibaca ulang tiap siklus
# supaya perubahan in_lb/interface di UCI langsung kepakai tanpa restart
# daemon (mis. wan2/wan3 dimasukkan lagi ke pool).
WAN_LIST=""
_wan_cb() {
	local sec="$1" en iface in_lb
	config_get_bool en "$sec" enabled 1
	[ "$en" = 1 ] || return 0
	config_get_bool in_lb "$sec" in_lb 1
	[ "$in_lb" = 1 ] || return 0
	config_get iface "$sec" interface "$sec"
	WAN_LIST="$WAN_LIST$sec	$iface
"
}
load_wan_list() {
	WAN_LIST=""
	config_load tunnel-multiwan
	config_foreach _wan_cb wan
}

probe_one() { # $1=interface $2=url -> 0 sehat
	curl -sk -m 4 -o /dev/null --interface "$1" "$2" 2>/dev/null
}
probe() { # $1=interface -> 0 sehat (url utama, lalu cadangan)
	probe_one "$1" "$PROBE_URL" && return 0
	[ -n "$PROBE_URL2" ] && [ "$PROBE_URL2" != "$PROBE_URL" ] || return 1
	probe_one "$1" "$PROBE_URL2"
}

is_down() { grep -qx "$1" "$DOWN_FILE" 2>/dev/null; }

# Restart service dari daemon ini harus LEPAS dari instance procd daemon
# sendiri: restart menghentikan semua instance termasuk health, jadi
# pemanggil restart yang masih anak instance health bisa ikut terbunuh
# sebelum fase start jalan. Jalankan terpisah (setsid/nohup) + lock supaya
# siklus berikutnya tidak menumpuk restart kedua selagi yang pertama jalan.
restart_service_detached() {
	if [ -f "$RESTART_LOCK" ]; then
		local age now mtime
		now="$(date +%s 2>/dev/null || echo 0)"
		mtime="$(date -r "$RESTART_LOCK" +%s 2>/dev/null || echo 0)"
		age=$((now - mtime))
		if [ "$age" -lt 180 ]; then
			log "restart sebelumnya masih jalan (${age}s), tunda"
			return 1
		fi
	fi
	: > "$RESTART_LOCK"
	if command -v setsid >/dev/null 2>&1; then
		setsid sh -c 'sleep 1; /etc/init.d/tunnel-multiwan restart >/dev/null 2>&1; rm -f "$1"' _ "$RESTART_LOCK" >/dev/null 2>&1 &
	else
		nohup sh -c 'sleep 1; /etc/init.d/tunnel-multiwan restart >/dev/null 2>&1; rm -f "$1"' _ "$RESTART_LOCK" >/dev/null 2>&1 &
	fi
}

PENDING_RESTART=0
# Hitungan gagal/sukses berturut-turut per WAN disimpan di variabel
# FAIL_<sec> / OK_<sec> (nama section UCI aman jadi suffix variabel).
while true; do
	load_wan_list
	config_get_bool HC global lb_healthcheck 0
	[ "$HC" = 1 ] || { log "lb_healthcheck=0, daemon berhenti"; exit 0; }
	config_get INTERVAL global lb_probe_interval 15
	config_get PROBE_URL global lb_probe_url https://1.1.1.1/
	config_get PROBE_URL2 global lb_probe_url2 https://8.8.8.8/
	config_get DOWN_T global lb_down_threshold 3
	config_get UP_T global lb_up_threshold 4
	case "$DOWN_T" in ''|*[!0-9]*) DOWN_T=3 ;; esac
	case "$UP_T" in ''|*[!0-9]*) UP_T=4 ;; esac
	case "$INTERVAL" in ''|*[!0-9]*) INTERVAL=15 ;; esac
	[ "$INTERVAL" -lt 5 ] && INTERVAL=5

	CHANGED=0
	TOTAL=0
	OLD_IFS="$IFS"; IFS='
'
	for line in $WAN_LIST; do [ -n "$line" ] && TOTAL=$((TOTAL + 1)); done
	# IFS tetap newline sampai loop evaluasi selesai: baris WAN_LIST
	# berisi TAB pemisah sec/interface yang tidak boleh ikut terpecah.
	[ "$TOTAL" -eq 0 ] && { IFS="$OLD_IFS"; sleep "$INTERVAL"; continue; }

	# Buang entri health-down yang WAN-nya sudah tidak di pool, supaya
	# tidak basi saat WAN itu dimasukkan lagi nanti. Tanpa restart:
	# config berjalan memang sudah tidak memuat WAN tersebut.
	if [ -s "$DOWN_FILE" ]; then
		: > "$DOWN_FILE.prune"
		while IFS= read -r dsec; do
			[ -n "$dsec" ] || continue
			case "
$WAN_LIST" in
				*"
$dsec	"*) echo "$dsec" >> "$DOWN_FILE.prune" ;;
			esac
		done < "$DOWN_FILE"
		mv "$DOWN_FILE.prune" "$DOWN_FILE"
	fi

	# Probe semua WAN paralel: WAN mati timeout-nya tidak menunda
	# penilaian WAN lain (2 WAN mati berurutan = siklus 2x lebih lama).
	for line in $WAN_LIST; do
		[ -n "$line" ] || continue
		sec="${line%%	*}"; iface="${line##*	}"
		( if probe "$iface"; then echo 1; else echo 0; fi > "$STATE_DIR/probe.$sec" ) &
	done
	wait

	for line in $WAN_LIST; do
		[ -n "$line" ] || continue
		sec="${line%%	*}"; iface="${line##*	}"
		eval "f=\${FAIL_$sec:-0}"; eval "o=\${OK_$sec:-0}"
		if [ "$(cat "$STATE_DIR/probe.$sec" 2>/dev/null)" = 1 ]; then
			o=$((o + 1)); f=0
			if is_down "$sec" && [ "$o" -ge "$UP_T" ]; then
				grep -vx "$sec" "$DOWN_FILE" > "$DOWN_FILE.tmp" 2>/dev/null
				mv "$DOWN_FILE.tmp" "$DOWN_FILE"
				log "WAN $sec ($iface) sehat lagi, masuk pool"
				CHANGED=1
			fi
		else
			f=$((f + 1)); o=0
			if ! is_down "$sec" && [ "$f" -ge "$DOWN_T" ]; then
				# pengaman: jangan keluarkan anggota terakhir
				DOWN_N=$(grep -c . "$DOWN_FILE" 2>/dev/null || echo 0)
				if [ $((TOTAL - DOWN_N)) -gt 1 ]; then
					echo "$sec" >> "$DOWN_FILE"
					log "WAN $sec ($iface) gagal probe TCP ${f}x, keluar pool"
					CHANGED=1
				else
					log "WAN $sec ($iface) gagal probe tapi anggota terakhir, tetap di pool"
				fi
			fi
		fi
		eval "FAIL_$sec=$f"; eval "OK_$sec=$o"
	done
	IFS="$OLD_IFS"
	if [ "$CHANGED" = 1 ] || [ "$PENDING_RESTART" = 1 ]; then
		log "pool berubah, restart service. down: $(tr '\n' ' ' < "$DOWN_FILE")"
		if restart_service_detached; then
			PENDING_RESTART=0
		else
			# Perubahan pool belum tentu ikut config restart yang
			# sedang jalan; coba lagi siklus berikutnya.
			PENDING_RESTART=1
		fi
	fi
	sleep "$INTERVAL"
done
