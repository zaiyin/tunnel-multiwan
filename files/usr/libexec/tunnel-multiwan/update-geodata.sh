#!/bin/sh
# update-geodata.sh - update geoip.dat + geosite.dat Tunnel MultiWAN
# Sumber default: Loyalsoldier/v2ray-rules-dat (rilis terbaru).
#   https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/{geoip,geosite}.dat
#   + file .sha256sum resmi untuk verifikasi.
# Tujuan + URL bisa diubah lewat UCI (Settings -> Geodata):
#   global.geoip_path / global.geosite_path (default <geodata_dir>/geoip.dat
#   dan <geodata_dir>/geosite.dat) dan global.geodata_url (base URL).
# Pemakaian: update-geodata.sh
# Output JSON ke stdout: {"updated":bool,"geoip":{...},"geosite":{...},"errors":[...],"geoip_path":...,"geosite_path":...}
# File lama dibackup ke <dir-tujuan>/*.bak-YYYYMMDD-HHMMSS sebelum diganti.
# Bila service sedang jalan, service di-reload agar file baru dipakai
# (Xray membaca geo file saat start; reload = stop+start).
# Env (untuk tes): TMW_GEO_DIR (default dari UCI global.geodata_dir atau
#   /usr/share/tmw; menimpa direktori tujuan kedua file),
#   TMW_GEO_URL_BASE (default URL dari UCI global.geodata_url atau Loyalsoldier),
#   TMW_NO_RESTART=1 (jangan reload service).

[ -n "$TMW_DEBUG" ] && set -x

W="$(mktemp -d /tmp/tmw-geo.XXXXXX)" || { echo '{"updated":false,"errors":["gagal membuat direktori temp"]}'; exit 1; }
trap 'rm -rf "$W"' EXIT INT TERM
: > "$W/errors.txt"
err() { printf '%s\n' "$*" >> "$W/errors.txt"; }

# ---------- tujuan + URL dari UCI (bukan hardcode) ----------
GEO_DIR_DEFAULT="$(uci get tunnel-multiwan.global.geodata_dir 2>/dev/null || echo /usr/share/tmw)"
GEOIP_PATH="$(uci get tunnel-multiwan.global.geoip_path 2>/dev/null)"
GEOSITE_PATH="$(uci get tunnel-multiwan.global.geosite_path 2>/dev/null)"
[ -n "$GEOIP_PATH" ] || GEOIP_PATH="$GEO_DIR_DEFAULT/geoip.dat"
[ -n "$GEOSITE_PATH" ] || GEOSITE_PATH="$GEO_DIR_DEFAULT/geosite.dat"
if [ -n "$TMW_GEO_DIR" ]; then
	GEOIP_PATH="$TMW_GEO_DIR/geoip.dat"
	GEOSITE_PATH="$TMW_GEO_DIR/geosite.dat"
fi
GEOIP_DIR="${GEOIP_PATH%/*}"; [ -n "$GEOIP_DIR" ] || GEOIP_DIR="/"
GEOSITE_DIR="${GEOSITE_PATH%/*}"; [ -n "$GEOSITE_DIR" ] || GEOSITE_DIR="/"
URL_BASE="${TMW_GEO_URL_BASE:-$(uci get tunnel-multiwan.global.geodata_url 2>/dev/null || echo https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download)}"
# Binary Xray sistem (paket feed xray-core) — resolusi sama seperti script
# lain: UCI global.xray_bin -> env TMW_XRAY -> /usr/bin/xray.
# (Saat ini belum dipakai untuk validasi; disimpan agar konsisten bila
# update nanti perlu mengecek versi/load geodata lewat binary.)
XRAY_BIN="$(uci get tunnel-multiwan.global.xray_bin 2>/dev/null)"
[ -n "$XRAY_BIN" ] || XRAY_BIN="${TMW_XRAY:-/usr/bin/xray}"
INIT="${TMW_INIT:-/etc/init.d/tunnel-multiwan}"

mkdir -p "$GEOIP_DIR" "$GEOSITE_DIR" || { echo '{"updated":false,"errors":["tidak bisa membuat direktori geodata"]}'; exit 1; }

# ---------- unduh + verifikasi ----------
# $1 = nama file (geoip.dat / geosite.dat); isi $W/<nama> + $W/<nama>.meta
# Validasi sebelum dipakai: file harus ada, tidak kosong, minimal 1 KB
# (file .dat asli berukuran MB; yang lebih kecil hampir pasti halaman error),
# dan bila server menyediakan .sha256sum, hash HARUS cocok — bila tidak,
# file tidak dipasang.
fetch_one() {
	local name="$1"
	local url="$URL_BASE/$name"
	local sumurl="$URL_BASE/$name.sha256sum"
	local want got size sha
	# env -u WGETRC: variabel WGETRC dari luar (mis. host VM) bisa menunjuk
	# ke file yang tidak ada di router/chroot sehingga wget gagal instan.
	if ! env -u WGETRC wget -qO "$W/$name" --timeout=60 "$url" 2>"$W/$name.wget.err"; then
		err "gagal mengunduh $name: $(head -n 1 "$W/$name.wget.err" 2>/dev/null)"
		return 1
	fi
	size="$(stat -c %s "$W/$name" 2>/dev/null || wc -c < "$W/$name" 2>/dev/null)"
	if [ -z "$size" ] || [ "$size" -lt 1024 ]; then
		err "$name: file hasil unduh tidak valid (ukuran ${size:-0} byte, kurang dari 1 KB) — tidak dipasang"
		return 1
	fi
	if env -u WGETRC wget -qO "$W/$name.sha256sum" --timeout=30 "$sumurl" 2>/dev/null; then
		want="$(awk '{print $1}' "$W/$name.sha256sum" 2>/dev/null)"
		got="$(sha256sum "$W/$name" 2>/dev/null | awk '{print $1}')"
		if [ -n "$want" ] && [ "$want" != "$got" ]; then
			err "$name: sha256 tidak cocok (mau $want, dapat $got) — tidak dipasang"
			return 1
		fi
	else
		err "$name: file .sha256sum tidak bisa diunduh dari $URL_BASE — verifikasi hash dilewati"
	fi
	sha="$(sha256sum "$W/$name" 2>/dev/null | awk '{print $1}')"
	printf '{"size":%s,"sha256":"%s"}' "${size:-0}" "$sha" > "$W/$name.meta"
	return 0
}

OK_GEOIP=0; OK_GEOSITE=0
fetch_one geoip.dat && OK_GEOIP=1
fetch_one geosite.dat && OK_GEOSITE=1
[ "$OK_GEOIP" = 1 ] || [ "$OK_GEOSITE" = 1 ] || {
	jq -n --argjson e "$(jq -R -s 'split("\n") | map(select(length > 0))' "$W/errors.txt")" \
		'{updated:false, errors:$e}'
	exit 1
}

# ---------- pasang (dengan backup, ke direktori tujuan masing-masing) ----------
TS="$(date +%Y%m%d-%H%M%S 2>/dev/null || echo unknown)"
UPDATED=0
install_one() {
	local name="$1" ok="$2" dest="$3"
	[ "$ok" = 1 ] || return 0
	if [ -f "$dest/$name" ]; then
		cp "$dest/$name" "$dest/$name.bak-$TS" 2>/dev/null || err "backup $name gagal"
	fi
	if cp "$W/$name" "$dest/$name" 2>/dev/null; then
		chmod 0644 "$dest/$name" 2>/dev/null
		UPDATED=1
	else
		err "gagal memasang $name ke $dest"
	fi
}
install_one geoip.dat "$OK_GEOIP" "$GEOIP_DIR"
install_one geosite.dat "$OK_GEOSITE" "$GEOSITE_DIR"

# ---------- reload service bila sedang jalan ----------
if [ "$UPDATED" = 1 ] && [ -z "$TMW_NO_RESTART" ]; then
	if [ -f /var/run/tunnel-multiwan.pid ] && kill -0 "$(cat /var/run/tunnel-multiwan.pid 2>/dev/null)" 2>/dev/null; then
		if [ -x "$INIT" ]; then
			"$INIT" reload >/dev/null 2>&1 || err "reload service gagal — jalankan manual: $INIT restart"
		else
			err "init script tidak ditemukan — restart service manual agar geo baru dipakai"
		fi
	fi
fi

META_GEOIP='null'; META_GEOSITE='null'
[ -f "$W/geoip.dat.meta" ] && META_GEOIP="$(cat "$W/geoip.dat.meta")"
[ -f "$W/geosite.dat.meta" ] && META_GEOSITE="$(cat "$W/geosite.dat.meta")"
jq -n --argjson updated "$([ "$UPDATED" = 1 ] && echo true || echo false)" \
	--argjson geoip "$META_GEOIP" --argjson geosite "$META_GEOSITE" \
	--argjson e "$(jq -R -s 'split("\n") | map(select(length > 0))' "$W/errors.txt")" \
	--arg geoip_path "$GEOIP_PATH" --arg geosite_path "$GEOSITE_PATH" \
	'{updated:$updated, geoip:$geoip, geosite:$geosite, errors:$e, geoip_path:$geoip_path, geosite_path:$geosite_path}'
exit 0
