#!/bin/sh
# build-apk.sh — rakit .apk Tunnel MultiWAN (OpenWrt 25.12, apk-tools v3)
# dari files/ + dl/. Repack dari .ipk 1.0.0-4; 1.0.0-5/1.0.0-6/1.0.0-7
# = perbaikan setup-net.sh (hapus `ip6 udp`/`ip6 tcp` yang bukan sintaks
# nft valid di family inet; chain nat priority -200 -> -199, kernel menolak
# -200: "Chains of type nat must have a priority value above -200";
# lookup device/gateway WAN cara PassWall2); 1.0.0-8 = isi 1.0.0-7 +
# menu Node ala PassWall2 (nodes.js + gen-config.sh: field bersyarat,
# fingerprint/allowInsecure/uTLS/REALITY/mux, security VMess); 1.0.0-9 =
# isi 1.0.0-8 + import-sub.sh membaca fingerprint/REALITY dari link
# (fp, security=reality -> tls=1 + reality=1, pbk, sid, spiderX).
# 1.0.0-10 = isi 1.0.0-9 + perbaikan DNS LAN (outbound "dns" + rule
# dns1/dns2 -> dns-out, DoH HTTPS ganti plain DNS :53 yang diblokir lewat
# tunnel), perintah dns-test (normalisasi strip->underscore sebelum dispatch
# rc.common), dan auto-assign import (node baru dikaitkan ke WAN yang
# referensi node-nya kosong/tidak ada).
# 1.0.0-11 = isi 1.0.0-10 + DNS LAN pindah ke https-dns-proxy (DoH via
# SOCKS Xray), outbound "dns" + inbound 5353/5354 dihapus.
# 1.0.0-12 = isi 1.0.0-11 + perbaikan config https-dns-proxy: global
# HANYA di `config main 'config'` + tepat 2 section instance (v1.0.0-11
# menulis global di section https-dns-proxy -> instance ke-3 mencuri
# port 5053), + start path membunuh proses https-dns-proxy lama dulu.
# Selain itu isi paket tidak berubah, hanya format yang diganti dari .ipk
# (opkg/tar) ke .apk (apk v3/ADB).
#
# Hasil:
#   tunnel-multiwan_1.0.0-12_x86_64.apk         — aplikasi saja (LuCI + script
#     + config). Depends sama seperti .ipk; Recommends tunnel-multiwan-geodata.
#     conffile /etc/config/tunnel-multiwan (via lib/apk/packages/*.conffiles).
#     post-install = postinst .ipk (reload rpcd/uhttpd, TANPA enable);
#     pre-deinstall = prerm .ipk (stop service); post-upgrade = post-install
#     (agar upgrade juga me-reload, seperti opkg yang menjalankan postinst).
#   tunnel-multiwan-geodata_1.0.0-1_x86_64.apk  — geoip.dat + geosite.dat full
#     Loyalsoldier di /usr/share/tmw/ (hash .dat identik dengan .ipk).
#
# Format .apk v3 (ADB): magic "ADB" + 1 byte kompresi, lalu stream Deflate
# berisi blok ADB (metadata + daftar file + hash) dan blok DATA (isi file).
# Ditulis dengan scripts/build-apk.go (pustaka M0Rf30/pkgformat apk/adb,
# WritePackage — menulis seperti "apk mkpkg", teruji vs apk-tools 3.0.9).
# Paket TIDAK ditandatangani; install di router memakai
# "apk add --allow-untrusted". (Verifikasi format dilakukan dengan
# "apk adbdump" + "apk verify --allow-untrusted" dari apk-tools 3.0.5
# OpenWrt 25.12.6, lihat test/README.md.)
#
# Penamaan file keluaran sengaja memakai pola .ipk lama
# (<nama>_<ver>-<rel>_<arch>.apk) agar mudah dikenali berdampingan dengan
# .ipk; nama+versi DI DALAM paket mengikuti konvensi apk
# (tunnel-multiwan 1.0.0-r12, tunnel-multiwan-geodata 1.0.0-r1).
#
# Butuh: tar, gzip, sha256sum, go (>=1.23) + akses jaringan sekali untuk
# mengunduh modul Go (di-cache di ~/go/pkg/mod sesudahnya).
set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VER=1.0.0
REL=37
GEO_REL=1
ARCH=x86_64
TMP="$(mktemp -d /tmp/tmw-build-apk.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

APK_MAIN="$ROOT/tunnel-multiwan_${VER}-${REL}_${ARCH}.apk"
APK_GEO="$ROOT/tunnel-multiwan-geodata_${VER}-${GEO_REL}_${ARCH}.apk"

# --- verifikasi aset resmi (sama seperti build-ipk.sh) ---
XRAY_ZIP="$ROOT/dl/xray/Xray-linux-64.zip"
[ -f "$XRAY_ZIP" ] || { echo "ERROR: $XRAY_ZIP tidak ada — jalankan unduhan resmi dulu" >&2; exit 1; }
if [ -f "$ROOT/dl/xray/Xray-linux-64.zip.dgst" ]; then
	WANT="$(grep '^SHA2-256=' "$ROOT/dl/xray/Xray-linux-64.zip.dgst" | cut -d= -f2 | tr -d ' ')"
	GOT="$(sha256sum "$XRAY_ZIP" | cut -d' ' -f1)"
	[ "$WANT" = "$GOT" ] || { echo "ERROR: sha256 zip Xray tidak cocok dengan .dgst resmi" >&2; exit 1; }
	echo "OK: sha256 Xray-linux-64.zip cocok dengan .dgst resmi"
fi
for pair in "geoip-loyalsoldier.dat:geoip.dat.sha256sum" "geosite-loyalsoldier.dat:geosite.dat.sha256sum"; do
	f="${pair%%:*}"; sumf="${pair##*:}"
	[ -f "$ROOT/dl/xray/$f" ] || { echo "ERROR: $ROOT/dl/xray/$f tidak ada" >&2; exit 1; }
	WANT="$(awk '{print $1}' "$ROOT/dl/xray/$sumf")"
	GOT="$(sha256sum "$ROOT/dl/xray/$f" | cut -d' ' -f1)"
	[ "$WANT" = "$GOT" ] || { echo "ERROR: sha256 $f tidak cocok dengan $sumf resmi" >&2; exit 1; }
	echo "OK: sha256 $f cocok dengan .sha256sum resmi"
done

# --- helper: metadata apk (conffiles/list) untuk satu stage ---
# $1 = stage dir, $2 = nama paket, $3 = daftar conffile (dipisah spasi, path absolut)
# Menulis lib/apk/packages/<pkg>.conffiles, .conffiles_static, .list
# (format yang sama seperti paket resmi OpenWrt 25.12, lih. adbdump dnsmasq).
# .list = semua file payload (path absolut, urut), TIDAK termasuk ketiga file
# metadata itu sendiri. .conffiles_static = conffile + sha256 isinya.
apk_metadata() {
	local stage="$1" pkg="$2" conffiles="$3"
	local metadir="$stage/lib/apk/packages"
	mkdir -p "$metadir"
	# .list: semua file payload (bukan dir), path absolut, urut
	(cd "$stage" && find . -type f ! -path './lib/apk/packages/*' | sed 's|^\.|/|' | LC_ALL=C sort) > "$metadir/$pkg.list"
	# .conffiles + .conffiles_static
	if [ -n "$conffiles" ]; then
		: > "$metadir/$pkg.conffiles"
		: > "$metadir/$pkg.conffiles_static"
		for cf in $conffiles; do
			printf '%s\n' "$cf" >> "$metadir/$pkg.conffiles"
			rel="${cf#/}"
			if [ -f "$stage/$rel" ]; then
				printf '%s %s\n' "$cf" "$(sha256sum "$stage/$rel" | cut -d' ' -f1)" >> "$metadir/$pkg.conffiles_static"
			fi
		done
	fi
	chmod 0644 "$metadir/$pkg.list" "$metadir/$pkg.conffiles" "$metadir/$pkg.conffiles_static" 2>/dev/null || true
	echo "metadata $pkg: $(wc -l < "$metadir/$pkg.list") file di .list"
}

# --- helper: tulis skrip postinst/prerm ke file temp ---
write_scripts() {
	local dir="$1"
	cat > "$dir/post-install" <<'EOF'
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
	cat > "$dir/pre-deinstall" <<'EOF'
#!/bin/sh
[ -n "$IPKG_INSTROOT" ] || /etc/init.d/tunnel-multiwan stop 2>/dev/null
exit 0
EOF
	# post-upgrade = post-install (opkg menjalankan postinst saat upgrade;
	# apk menjalankan post-upgrade, jadi isinya disamakan).
	cp "$dir/post-install" "$dir/post-upgrade"
}

# --- Go builder (sekali, modul di-cache) ---
export PATH="$HOME/.local/go/bin:$PATH"
export GOTMPDIR="$HOME/tmp-go-build" TMPDIR="$HOME/tmp-go-build"
mkdir -p "$HOME/tmp-go-build"
GO="${GO:-go}"
command -v "$GO" >/dev/null 2>&1 || { echo "ERROR: 'go' tidak ada di PATH (butuh Go >= 1.23)" >&2; exit 1; }
GOBUILD_DIR="$TMP/gobuild"
mkdir -p "$GOBUILD_DIR"
cp "$ROOT/scripts/build-apk.go" "$GOBUILD_DIR/main.go"
cat > "$GOBUILD_DIR/go.mod" <<'EOF'
module tmw-build-apk

go 1.23

require github.com/M0Rf30/pkgformat v0.4.3
EOF
(cd "$GOBUILD_DIR" && go mod tidy >/dev/null 2>&1 && go build -o "$TMP/build-apk" .) || { echo "ERROR: build Go builder gagal" >&2; exit 1; }
echo "OK: Go builder siap"

# ================= paket utama: tunnel-multiwan 1.0.0-10 =================
STAGE_MAIN="$TMP/stage-main"
SCRIPTS_MAIN="$TMP/scripts-main"
rm -rf "$STAGE_MAIN" "$SCRIPTS_MAIN"
mkdir -p "$STAGE_MAIN" "$SCRIPTS_MAIN"
cp -r "$ROOT/files/." "$STAGE_MAIN/"
chmod 0755 "$STAGE_MAIN/etc/init.d/tunnel-multiwan"
chmod 0755 "$STAGE_MAIN/usr/libexec/tunnel-multiwan/"*.sh
chmod 0755 "$STAGE_MAIN/etc/hotplug.d/iface/99-tunnel-multiwan"
find "$STAGE_MAIN" -type f -name '*.js' -exec chmod 0644 {} +
find "$STAGE_MAIN" -type f -name '*.json' -exec chmod 0644 {} +
# mode direktori disamakan dengan .ipk (0770); file config tetap 0660.
find "$STAGE_MAIN" -type d -exec chmod 0770 {} +
# JANGAN ada lagi binary/geodata di paket utama (verifikasi keras, sama seperti build-ipk.sh):
[ -e "$STAGE_MAIN/usr/bin/tmw-xray" ] && { echo "ERROR: tmw-xray masih ada di files/" >&2; exit 1; }
[ -e "$STAGE_MAIN/usr/bin/xray" ] && { echo "ERROR: binary xray masih ada di files/" >&2; exit 1; }
[ -n "$(find "$STAGE_MAIN/usr/share/tmw" -type f 2>/dev/null)" ] && { echo "ERROR: geodata masih ada di files/usr/share/tmw/" >&2; exit 1; }

apk_metadata "$STAGE_MAIN" "tunnel-multiwan" "/etc/config/tunnel-multiwan"
write_scripts "$SCRIPTS_MAIN"

"$TMP/build-apk" \
	-stage "$STAGE_MAIN" \
	-out "$APK_MAIN" \
	-name "tunnel-multiwan" \
	-version "$VER-r$REL" \
	-arch "$ARCH" \
	-license "GPL-3.0" \
	-origin "tunnel-multiwan" \
	-url "https://github.com/XTLS/Xray-core" \
	-maintainer "Muse <muse@local>" \
	-desc "Tunnel MultiWAN — manajer tunnel multi-WAN ala PassWall2 berbasis Xray-core." \
	-depends "luci-base,uhttpd,rpcd,jq,ip-full,nftables,ca-bundle,kmod-nft-tproxy,dnsmasq,wget-ssl,coreutils-base64,xray-core,https-dns-proxy" \
	-recommends "tunnel-multiwan-geodata" \
	-postinstall "$SCRIPTS_MAIN/post-install" \
	-predeinstall "$SCRIPTS_MAIN/pre-deinstall" \
	-postupgrade "$SCRIPTS_MAIN/post-upgrade"

# ================= paket geodata: tunnel-multiwan-geodata 1.0.0-1 =================
STAGE_GEO="$TMP/stage-geo"
rm -rf "$STAGE_GEO"
mkdir -p "$STAGE_GEO/usr/share/tmw"
cp "$ROOT/dl/xray/geoip-loyalsoldier.dat" "$STAGE_GEO/usr/share/tmw/geoip.dat"
cp "$ROOT/dl/xray/geosite-loyalsoldier.dat" "$STAGE_GEO/usr/share/tmw/geosite.dat"
chmod 0644 "$STAGE_GEO/usr/share/tmw/"*.dat
find "$STAGE_GEO" -type d -exec chmod 0770 {} +

apk_metadata "$STAGE_GEO" "tunnel-multiwan-geodata" ""

"$TMP/build-apk" \
	-stage "$STAGE_GEO" \
	-out "$APK_GEO" \
	-name "tunnel-multiwan-geodata" \
	-version "$VER-r$GEO_REL" \
	-arch "$ARCH" \
	-license "GPL-3.0" \
	-origin "tunnel-multiwan-geodata" \
	-url "https://github.com/Loyalsoldier/v2ray-rules-dat" \
	-maintainer "Muse <muse@local>" \
	-desc "Geodata full Loyalsoldier (geoip.dat + geosite.dat) untuk Tunnel MultiWAN." \
	-depends "" \
	-recommends ""

echo "SELESAI."
ls -la "$APK_MAIN" "$APK_GEO"
sha256sum "$APK_MAIN" "$APK_GEO"
