#!/bin/sh
# Patch Tunnel MultiWAN live: hapus field "interface" dari StreamSettings
# hasil generate. Xray 26.3.27 menolak field itu ("unknown field interface")
# sehingga config test gagal dan service tidak pernah start.
# Binding per-WAN tetap lewat sockopt mark + tabel routing (cara v27).
#
# Script ini TIDAK menjalankan tunnel. Ia justru mematikan "Aktif" global
# dulu, mem-backup file yang diubah, lalu memvalidasi dengan
# /etc/init.d/tunnel-multiwan test (generate + xray -test, tanpa start).
#
# Jalankan di router sebagai root:  sh patch-interface.sh
# Rollback: salin kembali file *.bak-interface-* yang disebut di output.

set -u

DIR=/usr/libexec/tunnel-multiwan
STAMP=$(date +%Y%m%d-%H%M%S)

echo "== 1. Pastikan tunnel mati =="
uci set tunnel-multiwan.global.enabled=0 2>/dev/null
uci commit tunnel-multiwan 2>/dev/null
/etc/init.d/tunnel-multiwan stop 2>/dev/null
echo "Aktif global: $(uci get tunnel-multiwan.global.enabled 2>/dev/null)"

echo "== 2. Cari penulisan field interface di generator =="
grep -rn 'interface' "$DIR" 2>/dev/null | grep -v 'config_get' | head -40

CHANGED=0
for f in "$DIR"/*.sh; do
	[ -f "$f" ] || continue
	# Hanya file yang menulis interface sebagai field JSON/jq.
	grep -Eq 'interface[[:space:]]*:|\"interface\"[[:space:]]*:' "$f" || continue

	cp "$f" "$f.bak-interface-$STAMP"
	echo "-- patch $f (backup: $f.bak-interface-$STAMP)"

	# Pola jq yang mungkin dipakai versi live:
	#   + (if $iface != "" then {interface: $iface} else {} end)
	#   + {interface: $iface}
	#   interface: $iface,   /   , interface: $iface
	#   "interface": "$iface",  /  , "interface": "$iface"
	sed -i \
		-e 's/[[:space:]]*+[[:space:]]*(if[[:space:]]*\$[A-Za-z_][A-Za-z0-9_]*[[:space:]]*!=[[:space:]]*""[[:space:]]*then[[:space:]]*{[[:space:]]*interface[[:space:]]*:[[:space:]]*\$[A-Za-z_][A-Za-z0-9_]*[[:space:]]*}[[:space:]]*else[[:space:]]*{[[:space:]]*}[[:space:]]*end)//g' \
		-e 's/[[:space:]]*+[[:space:]]*{[[:space:]]*interface[[:space:]]*:[[:space:]]*\$[A-Za-z_][A-Za-z0-9_]*[[:space:]]*}//g' \
		-e 's/interface[[:space:]]*:[[:space:]]*\$[A-Za-z_][A-Za-z0-9_]*[[:space:]]*,[[:space:]]*//g' \
		-e 's/,[[:space:]]*interface[[:space:]]*:[[:space:]]*\$[A-Za-z_][A-Za-z0-9_]*//g' \
		-e 's/"interface"[[:space:]]*:[[:space:]]*"[^"]*"[[:space:]]*,[[:space:]]*//g' \
		-e 's/,[[:space:]]*"interface"[[:space:]]*:[[:space:]]*"[^"]*"//g' \
		"$f"

	if cmp -s "$f" "$f.bak-interface-$STAMP"; then
		echo "   TIDAK BERUBAH: pola tidak cocok, file dibiarkan apa adanya."
		rm -f "$f.bak-interface-$STAMP"
	else
		CHANGED=1
		echo "   berubah. Sisa penulisan interface:"
		grep -n 'interface' "$f" | grep -v 'config_get' | head -10
	fi

	if ! sh -n "$f" 2>/dev/null; then
		echo "   ERROR sintaks setelah patch, mengembalikan backup!"
		cp "$f.bak-interface-$STAMP" "$f"
		CHANGED=0
	fi
done

if [ "$CHANGED" = 0 ]; then
	echo "== Tidak ada file yang berhasil di-patch. =="
	echo "Kirim output grep di langkah 2 ke Muse supaya polanya disesuaikan."
	exit 1
fi

echo "== 3. Validasi tanpa menjalankan tunnel =="
/etc/init.d/tunnel-multiwan test
RC=$?
echo "exit code test: $RC"
echo "Aktif global tetap: $(uci get tunnel-multiwan.global.enabled 2>/dev/null) (tunnel TIDAK dijalankan)"
if [ "$RC" = 0 ]; then
	echo "OK: config valid. Tunnel siap dites kapan pun dengan pengaman rollback."
else
	echo "Config masih gagal. Kirim output di atas ke Muse; backup tersedia untuk rollback."
fi
exit $RC
