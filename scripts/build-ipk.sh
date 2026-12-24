#!/bin/sh
# build-ipk.sh — rakit .ipk Tunnel MultiWAN (split) dari files/ + dl/
# Tanpa OpenWrt SDK. Dijalankan dari direktori mana pun.
#
# Hasil (dua paket terpisah, sejak 1.0.0-2):
#   tunnel-multiwan_1.0.0-4_x86_64.ipk          — aplikasi saja (LuCI + script
#     + config). TIDAK lagi membundel binary Xray maupun geodata. Depends:
#     xray-core (binary sistem /usr/bin/xray). Geodata OPSIONAL sejak 1.0.0-3:
#     Recommends tunnel-multiwan-geodata (bukan Depends) — paket utama bisa
#     diinstall dan jalan TANPA paket geodata (rule geosite/geoip dilewati
#     dengan peringatan; rule non-geo tetap jalan). Sejak 1.0.0-4: service
#     DEFAULT OFF + tidak auto-enable saat install; fail-safe tmw-run.sh
#     (nft/dnsmasq hanya saat Xray sehat, dibersihkan otomatis saat Xray mati).
#   tunnel-multiwan-geodata_1.0.0-1_x86_64.ipk  — geoip.dat + geosite.dat full
#     Loyalsoldier di /usr/share/tmw/.
#
# Format .ipk: tar gzip berisi ./debian-binary, ./data.tar.gz,
# ./control.tar.gz (bukan arsip ar lama — klaim lama terbukti BENAR lewat uji
# empiris 2026-12-07: opkg 24.10 menolak varian ar dengan "Malformed package
# file", exit 255; lihat DESIGN.md §"Format .ipk" dan test/README.md §8).
#
# Uji format ar: TMW_BUILD_AR_TEST=1 ./scripts/build-ipk.sh — selain dua
# .ipk tar di atas, ikut dibuat tunnel-multiwan-geodata_1.0.0-1_x86_64-ar.ipk
# dalam format ar standar (debian-binary + control.tar.gz + data.tar.gz)
# untuk dicoba install via opkg di container.
#
# Butuh: tar, gzip, sha256sum (verifikasi aset); ar hanya bila TMW_BUILD_AR_TEST=1.
set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VER=1.0.0
REL=37
GEO_REL=1
ARCH=x86_64
TMP="$(mktemp -d /tmp/tmw-build-ipk.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

IPK_MAIN="$ROOT/tunnel-multiwan_${VER}-${REL}_${ARCH}.ipk"
IPK_GEO="$ROOT/tunnel-multiwan-geodata_${VER}-${GEO_REL}_${ARCH}.ipk"
IPK_GEO_AR="$ROOT/tunnel-multiwan-geodata_${VER}-${GEO_REL}_${ARCH}-ar.ipk"

# --- verifikasi aset resmi (jangan rakit .ipk dari aset tak terverifikasi) ---
# Xray zip: binary-nya TIDAK lagi dibundel, tapi dl/xray/xray dipakai sebagai
# binary simulasi saat tes container (pengganti xray-core feed) — verifikasi
# .dgst resmi tetap dijaga agar simulasi itu memakai binary stock terverifikasi.
XRAY_ZIP="$ROOT/dl/xray/Xray-linux-64.zip"
[ -f "$XRAY_ZIP" ] || { echo "ERROR: $XRAY_ZIP tidak ada — jalankan unduhan resmi dulu" >&2; exit 1; }
if [ -f "$ROOT/dl/xray/Xray-linux-64.zip.dgst" ]; then
	WANT="$(grep '^SHA2-256=' "$ROOT/dl/xray/Xray-linux-64.zip.dgst" | cut -d= -f2 | tr -d ' ')"
	GOT="$(sha256sum "$XRAY_ZIP" | cut -d' ' -f1)"
	[ "$WANT" = "$GOT" ] || { echo "ERROR: sha256 zip Xray tidak cocok dengan .dgst resmi" >&2; exit 1; }
	echo "OK: sha256 Xray-linux-64.zip cocok dengan .dgst resmi"
fi
# Geodata Loyalsoldier: bandingkan dengan .sha256sum resmi di dl/xray/
# (file .sha256sum menyebut nama geoip.dat/geosite.dat; yang dicek adalah
# file -loyalsoldier.dat dengan hash yang sama).
for pair in "geoip-loyalsoldier.dat:geoip.dat.sha256sum" "geosite-loyalsoldier.dat:geosite.dat.sha256sum"; do
	f="${pair%%:*}"; sumf="${pair##*:}"
	[ -f "$ROOT/dl/xray/$f" ] || { echo "ERROR: $ROOT/dl/xray/$f tidak ada" >&2; exit 1; }
	WANT="$(awk '{print $1}' "$ROOT/dl/xray/$sumf")"
	GOT="$(sha256sum "$ROOT/dl/xray/$f" | cut -d' ' -f1)"
	[ "$WANT" = "$GOT" ] || { echo "ERROR: sha256 $f tidak cocok dengan $sumf resmi" >&2; exit 1; }
	echo "OK: sha256 $f cocok dengan .sha256sum resmi"
done

# --- helper: rakit satu .ipk format tar dari stage + control dir ---
# $1 = stage dir (data), $2 = control dir, $3 = path .ipk tujuan
pack_tar() {
	local stage="$1" ctrl="$2" out="$3"
	rm -rf "$TMP/pkg"
	mkdir -p "$TMP/pkg"
	(cd "$stage" && tar --owner=0 --group=0 --sort=name -czf "$TMP/pkg/data.tar.gz" .)
	(cd "$ctrl" && tar --owner=0 --group=0 --sort=name -czf "$TMP/pkg/control.tar.gz" .)
	printf '2.0\n' > "$TMP/pkg/debian-binary"
	rm -f "$out"
	(cd "$TMP/pkg" && tar --owner=0 --group=0 -czf "$out" ./debian-binary ./data.tar.gz ./control.tar.gz)
	echo "OK: $out"
	ls -la "$out"
	sha256sum "$out"
}

# --- helper: rakit satu .ipk format ar standar (hanya untuk uji empiris) ---
# $1 = stage dir (data), $2 = control dir, $3 = path .ipk tujuan
pack_ar() {
	local stage="$1" ctrl="$2" out="$3"
	command -v ar >/dev/null 2>&1 || { echo "ERROR: 'ar' tidak ada (butuh binutils)" >&2; exit 1; }
	rm -rf "$TMP/pkg-ar"
	mkdir -p "$TMP/pkg-ar"
	(cd "$stage" && tar --owner=0 --group=0 --sort=name -czf "$TMP/pkg-ar/data.tar.gz" .)
	(cd "$ctrl" && tar --owner=0 --group=0 --sort=name -czf "$TMP/pkg-ar/control.tar.gz" .)
	printf '2.0\n' > "$TMP/pkg-ar/debian-binary"
	rm -f "$out"
	(cd "$TMP/pkg-ar" && ar cr "$out" debian-binary control.tar.gz data.tar.gz)
	echo "OK (format ar, HANYA untuk uji): $out"
	ls -la "$out"
	sha256sum "$out"
}

# ================= paket utama: tunnel-multiwan 1.0.0-4 =================
STAGE_MAIN="$TMP/stage-main"
CTRL_MAIN="$TMP/ctrl-main"
rm -rf "$STAGE_MAIN" "$CTRL_MAIN"
mkdir -p "$STAGE_MAIN" "$CTRL_MAIN"
# cp -r (bukan -a): preserve ownership gagal di VM ini, tar --owner=0 yang mengatur owner di arsip
cp -r "$ROOT/files/." "$STAGE_MAIN/"
chmod 0755 "$STAGE_MAIN/etc/init.d/tunnel-multiwan"
chmod 0755 "$STAGE_MAIN/usr/libexec/tunnel-multiwan/"*.sh
chmod 0755 "$STAGE_MAIN/etc/hotplug.d/iface/99-tunnel-multiwan"
find "$STAGE_MAIN" -type f -name '*.js' -exec chmod 0644 {} +
find "$STAGE_MAIN" -type f -name '*.json' -exec chmod 0644 {} +
# JANGAN ada lagi binary/geodata di paket utama (verifikasi keras):
[ -e "$STAGE_MAIN/usr/bin/tmw-xray" ] && { echo "ERROR: tmw-xray masih ada di files/" >&2; exit 1; }
[ -e "$STAGE_MAIN/usr/bin/xray" ] && { echo "ERROR: binary xray masih ada di files/" >&2; exit 1; }
[ -n "$(find "$STAGE_MAIN/usr/share/tmw" -type f 2>/dev/null)" ] && { echo "ERROR: geodata masih ada di files/usr/share/tmw/" >&2; exit 1; }

cat > "$CTRL_MAIN/control" <<EOF
Package: tunnel-multiwan
Version: $VER-$REL
Architecture: $ARCH
Maintainer: Muse <muse@local>
Section: net
Priority: optional
Depends: luci-base, uhttpd, rpcd, jq, ip-full, nftables, ca-bundle, kmod-nft-tproxy, dnsmasq, wget-ssl, coreutils-base64, xray-core
Recommends: tunnel-multiwan-geodata
Description: Tunnel MultiWAN — manajer tunnel multi-WAN ala PassWall2 berbasis Xray-core.
 Node VLESS/VMess/Trojan/Shadowsocks, load-balance bagi-rata (round-robin) antar WAN
 (direct + VPN), rules berurutan, DNS anti-bocor lewat tunnel, UI LuCI.
 Binary Xray dipakai dari paket sistem xray-core (/usr/bin/xray); geodata
 OPSIONAL (paket tunnel-multiwan-geodata, atau path/URL custom di Settings).
EOF
cat > "$CTRL_MAIN/postinst" <<'EOF'
#!/bin/sh
[ -n "$IPKG_INSTROOT" ] || {
	# TIDAK ada enable di sini (sejak 1.0.0-4): service DEFAULT OFF dan
	# tidak auto-start saat install/boot — user menyalakan manual setelah
	# mengisi node (LuCI Settings -> Aktif, atau UCI + enable + start).
	# reload (bukan restart): rpcd membaca ulang file ACL (SIGHUP),
	# uhttpd membaca ulang konfigurasi — tanpa memutus sesi LuCI yang
	# sedang berjalan dan tanpa menyentuh ubusd (ubusd dijalankan procd
	# sendiri, bukan oleh paket ini).
	/etc/init.d/rpcd reload 2>/dev/null
	/etc/init.d/uhttpd reload 2>/dev/null
}
exit 0
EOF
cat > "$CTRL_MAIN/prerm" <<'EOF'
#!/bin/sh
[ -n "$IPKG_INSTROOT" ] || /etc/init.d/tunnel-multiwan stop 2>/dev/null
exit 0
EOF
# conffiles: config UCI JANGAN ditimpa saat upgrade/reinstall — tanpanya opkg
# menimpa /etc/config/tunnel-multiwan dengan default dan menghapus node/rules user.
printf '/etc/config/tunnel-multiwan\n' > "$CTRL_MAIN/conffiles"
chmod 0755 "$CTRL_MAIN/postinst" "$CTRL_MAIN/prerm"

pack_tar "$STAGE_MAIN" "$CTRL_MAIN" "$IPK_MAIN"

# ================= paket geodata: tunnel-multiwan-geodata 1.0.0-1 =================
STAGE_GEO="$TMP/stage-geo"
CTRL_GEO="$TMP/ctrl-geo"
rm -rf "$STAGE_GEO" "$CTRL_GEO"
mkdir -p "$STAGE_GEO/usr/share/tmw" "$CTRL_GEO"
cp "$ROOT/dl/xray/geoip-loyalsoldier.dat" "$STAGE_GEO/usr/share/tmw/geoip.dat"
cp "$ROOT/dl/xray/geosite-loyalsoldier.dat" "$STAGE_GEO/usr/share/tmw/geosite.dat"
chmod 0644 "$STAGE_GEO/usr/share/tmw/"*.dat

cat > "$CTRL_GEO/control" <<EOF
Package: tunnel-multiwan-geodata
Version: $VER-$GEO_REL
Architecture: $ARCH
Maintainer: Muse <muse@local>
Section: net
Priority: optional
Description: Geodata full Loyalsoldier (geoip.dat + geosite.dat) untuk Tunnel MultiWAN.
 Dipakai rule geosite:/geoip: Xray. File di /usr/share/tmw/; bisa diperbarui dari
 halaman Settings Tunnel MultiWAN (update-geodata.sh) tanpa upgrade paket ini.
EOF
# tanpa postinst/prerm/conffiles: murni file data.

pack_tar "$STAGE_GEO" "$CTRL_GEO" "$IPK_GEO"

# ================= varian ar (uji empiris saja) =================
if [ -n "$TMW_BUILD_AR_TEST" ]; then
	pack_ar "$STAGE_GEO" "$CTRL_GEO" "$IPK_GEO_AR"
fi

echo "SELESAI."
ls -la "$IPK_MAIN" "$IPK_GEO"
