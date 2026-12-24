#!/bin/sh
# tmw-run.sh — wrapper Xray untuk Tunnel MultiWAN (dijalankan procd sebagai
# command service, BUKAN Xray langsung).
#
# Masalah yang diatasi (insiden 2026-12-07: router tak bisa dikonek setelah
# reboot): dulu start_service menerapkan nft (TPROXY semua trafik LAN ke
# Xray) + upstream dnsmasq (DNS -> Xray) SEBELUM Xray jalan; bila Xray
# mati/crash, aturan itu TETAP ADA sementara Xray mati -> DNS mati total +
# trafik LAN ter-blackhole, dan procd berhenti me-respawn setelah 5x crash
# (3600 5 5). Router jadi tidak bisa dikonek sama sekali.
#
# Alur wrapper (fail-safe):
#   1. jalankan Xray (background), tulis PID-nya ke
#      /var/run/tunnel-multiwan-xray.pid;
#   2. tunggu Xray SEHAT (default maks 15 detik): proses hidup + SOCKS
#      127.0.0.1:$SOCKS_PORT menjawab handshake SOCKS5 (bukti inbound
#      Xray sudah listen). Bila tidak sehat -> bunuh Xray, keluar non-zero
#      TANPA menerapkan apa pun (router tetap direct);
#   3. bila sehat: setup-net.sh up (nft TPROXY + routing per-WAN) +
#      https-dns-proxy (DoH lewat SOCKS Xray; tmw_hdp_start, maks 15 dtk)
#      + upstream dnsmasq ke https-dns-proxy (127.0.0.1:5053/:5054).
#      Bila https-dns-proxy tidak sehat -> batalkan start (bunuh Xray,
#      bersihkan), jangan arahkan dnsmasq ke proxy yang mati;
#   4. tunggu Xray mati (wait); saat Xray mati (crash/kill) -> bersihkan
#      OTOMATIS (setup-net.sh down + stop https-dns-proxy + hapus upstream
#      dnsmasq) lalu keluar, sehingga trafik LAN + DNS kembali direct.
#      procd me-respawn wrapper (maks 5x/3600 dtk); bila procd berhenti
#      pun, router tetap dalam keadaan direct (aman).
#   5. trap TERM/INT (stop via procd): bunuh Xray, bersihkan, keluar.
# DNS (sejak 1.0.0-11): Xray TIDAK lagi melayani DNS (dns-out + inbound
# 5353/5354 dihapus — gagal di router). Jalur DNS: dnsmasq ->
# https-dns-proxy :5053/:5054 -> DoH via SOCKS 1080 -> tunnel VLESS.
#
# Pemakaian: tmw-run.sh [config.json]
#   Default config: /var/etc/tunnel-multiwan/config.json.
# Env: TMW_XRAY (override binary, untuk tes),
#   TMW_HEALTH_TIMEOUT (detik, default 15), TMW_LIBEXEC (untuk tes).

[ -n "$TMW_DEBUG" ] && set -x

. /lib/functions.sh
LIBEXEC="${TMW_LIBEXEC:-/usr/libexec/tunnel-multiwan}"
. "$LIBEXEC/tmw-lib.sh"

CONF="${1:-/var/etc/tunnel-multiwan/config.json}"
LOGFILE="/var/log/tunnel-multiwan.log"
XRAY_PIDFILE="/var/run/tunnel-multiwan-xray.pid"

log() {
	logger -t tunnel-multiwan "$*" 2>/dev/null
	printf 'tunnel-multiwan: %s\n' "$*" >>"$LOGFILE" 2>/dev/null
	printf 'tunnel-multiwan: %s\n' "$*" >&2
}

config_load tunnel-multiwan 2>/dev/null
config_get SOCKS_PORT global socks_port 1080
XRAY_BIN="$(tmw_xray_bin)"
HEALTH_TIMEOUT="${TMW_HEALTH_TIMEOUT:-15}"

# cleanup: hapus perubahan jaringan (idempotent; aman dipanggil berkali-kali,
# juga dari stop_service di init script yang berjalan di proses lain).
CLEANED=0
cleanup() {
	[ "$CLEANED" = 1 ] && return 0
	CLEANED=1
	log "fail-safe: membersihkan aturan nft + https-dns-proxy + upstream dnsmasq (trafik kembali direct)"
	"$LIBEXEC/setup-net.sh" down >>"$LOGFILE" 2>&1
	tmw_hdp_stop
	tmw_dnsmasq_del_upstream
	rm -f "$XRAY_PIDFILE"
	return 0
}

# socks_ok — jawab handshake SOCKS5? Kirim VER=5, NMETHODS=1, NO AUTH;
# Xray yang sehat membalas 05 00. Tanpa nc/hexdump, fallback ke wget
# (busybox: exit 8 = koneksi tersambung tapi protokol ditolak,
# exit 4 = koneksi ditolak/tidak ada listener). Tanpa keduanya,
# fallback terakhir: proses Xray hidup saja.
socks_ok() {
	if command -v nc >/dev/null 2>&1 && command -v hexdump >/dev/null 2>&1; then
		_reply="$( (printf '\005\001\000'; sleep 1) | nc 127.0.0.1 "$SOCKS_PORT" 2>/dev/null | hexdump -v -e '/1 "%02x"' 2>/dev/null )"
		case "$_reply" in
			0500*) return 0 ;;
			*) return 1 ;;
		esac
	fi
	if command -v wget >/dev/null 2>&1; then
		env -u WGETRC wget -q -O /dev/null "http://127.0.0.1:$SOCKS_PORT/" 2>/dev/null
		[ "$?" = 8 ] && return 0
		return 1
	fi
	return 1
}

# kill_wait <pid> — TERM lalu tunggu maks ~5 dtk, lalu KILL.
# CATATAN: sleep busybox OpenWrt TIDAK terima pecahan (sleep 0.5 gagal
# "invalid number") — pakai sleep 1 bulat saja.
kill_wait() {
	local _p="$1" _i=0
	kill "$_p" 2>/dev/null
	while kill -0 "$_p" 2>/dev/null && [ "$_i" -lt 5 ]; do sleep 1; _i=$((_i + 1)); done
	kill -9 "$_p" 2>/dev/null
	wait "$_p" 2>/dev/null
	return 0
}

# --- 1) jalankan Xray ---
[ -x "$XRAY_BIN" ] || { log "ERROR: binary Xray tidak ditemukan: $XRAY_BIN"; exit 1; }
[ -f "$CONF" ] || { log "ERROR: config Xray tidak ada: $CONF"; exit 1; }
mkdir -p /var/etc/tunnel-multiwan /var/log /var/run
"$XRAY_BIN" run -config "$CONF" >>"$LOGFILE" 2>&1 &
XRAY_PID=$!
echo "$XRAY_PID" > "$XRAY_PIDFILE"
log "Xray dijalankan (PID $XRAY_PID), menunggu sehat (maks ${HEALTH_TIMEOUT} dtk)..."

# --- trap: stop via procd (TERM/INT) ---
_term() {
	log "tmw-run menerima TERM/INT — menghentikan Xray + membersihkan jaringan"
	kill "$XRAY_PID" 2>/dev/null
	_i=0
	while kill -0 "$XRAY_PID" 2>/dev/null && [ "$_i" -lt 5 ]; do sleep 1; _i=$((_i + 1)); done
	kill -9 "$XRAY_PID" 2>/dev/null
	wait "$XRAY_PID" 2>/dev/null
	cleanup
	exit 0
}
trap _term TERM INT

# --- 2) tunggu sehat: proses hidup + SOCKS menjawab ---
# Loop berbasis waktu (date +%s), bukan hitungan iterasi — sleep busybox
# hanya terima detik bulat dan socks_ok sendiri makan ~1 dtk.
HEALTHY=0
_END=$(( $(date +%s) + HEALTH_TIMEOUT ))
while [ "$(date +%s)" -lt "$_END" ]; do
	if ! kill -0 "$XRAY_PID" 2>/dev/null; then
		break
	fi
	if socks_ok; then
		HEALTHY=1
		break
	fi
	sleep 1
done
if [ "$HEALTHY" != 1 ]; then
	if kill -0 "$XRAY_PID" 2>/dev/null; then
		log "ERROR: Xray tidak sehat dalam ${HEALTH_TIMEOUT} dtk (SOCKS 127.0.0.1:$SOCKS_PORT tidak menjawab handshake) — membatalkan start, jaringan TIDAK diubah"
		kill_wait "$XRAY_PID"
	else
		log "ERROR: Xray mati sebelum sehat — membatalkan start, jaringan TIDAK diubah"
		wait "$XRAY_PID" 2>/dev/null
	fi
	cleanup
	exit 1
fi
log "Xray sehat (SOCKS 127.0.0.1:$SOCKS_PORT menjawab handshake) — menerapkan jaringan"

# --- 3) terapkan jaringan (HANYA setelah sehat) ---
if ! "$LIBEXEC/setup-net.sh" up >>"$LOGFILE" 2>&1; then
	log "ERROR: setup jaringan gagal — membatalkan start, membersihkan"
	kill_wait "$XRAY_PID"
	cleanup
	exit 1
fi
# DNS via https-dns-proxy (DoH lewat SOCKS Xray) — HANYA setelah Xray
# sehat + nft diterapkan. Bila proxy DNS tidak sehat, batalkan start
# (jangan arahkan dnsmasq ke proxy mati).
if ! tmw_hdp_start >>"$LOGFILE" 2>&1; then
	log "ERROR: https-dns-proxy gagal start/sehat — membatalkan start, membersihkan"
	kill_wait "$XRAY_PID"
	cleanup
	exit 1
fi
tmw_dnsmasq_add_upstream
log "jaringan diterapkan (nft TPROXY + https-dns-proxy + upstream dnsmasq ke 127.0.0.1:5053/:5054)"

# --- 4) tunggu Xray mati, lalu bersihkan otomatis ---
wait "$XRAY_PID"
XRAY_STATUS=$?
log "Xray mati (exit $XRAY_STATUS) — fail-safe: membersihkan jaringan"
cleanup
exit "${XRAY_STATUS:-1}"
