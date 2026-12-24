#!/bin/sh
# tmw-rollback.sh - dead-man switch Tunnel MultiWAN
# Pasang di router sebagai /root/tmw-rollback.sh, lalu arm SEBELUM start tunnel:
#   nohup /root/tmw-rollback.sh 180 >/tmp/tmw-rollback.log 2>&1 &
#   echo $! > /tmp/tmw-rollback.pid
# Bila tes tunnel berhasil dan koneksi aman, batalkan sebelum waktu habis:
#   kill "$(cat /tmp/tmw-rollback.pid)"
# Bila koneksi putus dan tidak dibatalkan, setelah delay tunnel dimatikan
# otomatis: global.enabled=0 + service stop, jaringan kembali direct.

DELAY="${1:-180}"

case "$DELAY" in
	''|*[!0-9]*)
		echo "tmw-rollback: delay harus angka detik, dapat: $DELAY" >&2
		exit 1
		;;
esac

echo "tmw-rollback: armed, tunnel dimatikan otomatis dalam ${DELAY} detik bila tidak dibatalkan"
logger -t tmw-rollback "armed ${DELAY}s" 2>/dev/null

sleep "$DELAY"

echo "tmw-rollback: waktu habis, mematikan Tunnel MultiWAN"
logger -t tmw-rollback "dead-man switch triggered, stopping tunnel" 2>/dev/null

uci set tunnel-multiwan.global.enabled=0
uci commit tunnel-multiwan
/etc/init.d/tunnel-multiwan stop

echo "tmw-rollback: selesai, global.enabled=0 dan service stop"
logger -t tmw-rollback "tunnel stopped, global.enabled=0" 2>/dev/null
