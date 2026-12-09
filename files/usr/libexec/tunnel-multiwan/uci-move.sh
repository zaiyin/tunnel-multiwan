#!/bin/sh
# uci-move.sh - geser satu section rule satu langkah (naik/turun) di file UCI
# Pemakaian: uci-move.sh <nama-section-rule> <up|down>
# Contoh: uci-move.sh r2 up
# Menulis ulang /etc/config/tunnel-multiwan dengan blok rule ditukar posisinya.
# Keluar 0 bila berhasil (atau sudah di ujung), 1 bila section tidak ditemukan.

CFG="${TMW_CONFIG_FILE:-/etc/config/tunnel-multiwan}"
SEC="$1"
DIR="$2"

[ -n "$SEC" ] && { [ "$DIR" = up ] || [ "$DIR" = down ]; } || {
	echo "Pemakaian: $0 <section-rule> <up|down>" >&2
	exit 1
}
[ -f "$CFG" ] || { echo "file $CFG tidak ada" >&2; exit 1; }

awk -v sec="$SEC" -v dir="$DIR" '
function flush_block(   i) {
	# simpan blok yang sedang berjalan ke array blocks[]
	if (blen == 0) return
	n++
	for (i = 1; i <= blen; i++) blocks[n SUBSEP i] = b[i]
	blines[n] = blen
	btype[n] = bsec
	bisrule[n] = isrule
	blen = 0
}
# kumpulkan baris sebelum "config" pertama sebagai blok 0 (komentar/header)
/^config[ \t]/ {
	flush_block()
	bsec = ""
	isrule = 0
	# ambil nama section: config rule '\''r1'\''
	if ($2 == "rule") {
		s = $0; sub(/^config[ \t]+rule[ \t]+/, "", s); gsub(/['\''"]/, "", s); bsec = s
		isrule = 1
	}
	blen = 1; b[1] = $0
	next
}
{ blen++; b[blen] = $0 }
END {
	flush_block()
	# cari indeks blok rule target
	target = 0
	for (i = 1; i <= n; i++) if (bisrule[i] && btype[i] == sec) { target = i; break }
	if (target == 0) { print "section rule '"'"'" sec "'"'"' tidak ditemukan" > "/dev/stderr"; exit 1 }
	# cari tetangga rule terdekat ke arah dir (lewati blok bukan-rule)
	other = 0
	if (dir == "up") {
		for (i = target - 1; i >= 1; i--) if (bisrule[i]) { other = i; break }
	} else {
		for (i = target + 1; i <= n; i++) if (bisrule[i]) { other = i; break }
	}
	if (other == 0) { # sudah di ujung: tulis ulang tanpa perubahan
		for (i = 1; i <= n; i++) for (j = 1; j <= blines[i]; j++) print blocks[i SUBSEP j]
		exit 0
	}
	# tukar blok target dan tetangga
	for (i = 1; i <= n; i++) {
		k = i
		if (i == target) k = other
		else if (i == other) k = target
		for (j = 1; j <= blines[k]; j++) print blocks[k SUBSEP j]
	}
}
' "$CFG" > "$CFG.tmp" || exit 1
mv "$CFG.tmp" "$CFG"
exit 0
