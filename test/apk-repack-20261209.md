# Repack Tunnel MultiWAN 1.0.0-4 (.ipk → .apk) — Laporan 2026-12-09

Repack format paket dari .ipk (opkg) ke .apk (apk-tools v3, OpenWrt 25.12).
ISI PAKET TIDAK BERUBAH — hanya format. TIDAK di-upload ke GitHub.

## Hasil build

| File | Ukuran | sha256 |
|---|---|---|
| `tunnel-multiwan_1.0.0-4_x86_64.apk` | 34.888 byte | `07ea36d762a6e62ab1be2d88015a43a76eeb5e90f4692ecb8a10ba1b68d1a9b2` |
| `tunnel-multiwan-geodata_1.0.0-1_x86_64.apk` | 7.838.904 byte | `bd9e2f26715474218bbfa96f9b41beebdb57cdb845dc43c683a318032a97eaef` |

Lokasi: `~/workspace/tunnel-multiwan/` (berdampingan dengan .ipk lama).

## Metadata paket (dari `apk adbdump`, apk-tools 3.0.5 OpenWrt 25.12.6)

Paket utama:
- name `tunnel-multiwan`, version `1.0.0-r4`, arch `x86_64`, license `GPL-3.0`
- origin `tunnel-multiwan`, maintainer `Muse <muse@local>`
- installed-size 108518
- depends (12): ca-bundle, coreutils-base64, dnsmasq, ip-full, jq,
  kmod-nft-tproxy, luci-base, nftables, rpcd, uhttpd, wget-ssl, xray-core
- recommends: tunnel-multiwan-geodata
- scripts: post-install, pre-deinstall, post-upgrade (isi sama dengan
  postinst/prerm .ipk 1.0.0-4: reload rpcd/uhttpd tanpa enable; stop
  service saat deinstall; post-upgrade = post-install agar upgrade juga
  me-reload seperti opkg)
- conffile: `/etc/config/tunnel-multiwan` (via
  `lib/apk/packages/tunnel-multiwan.conffiles` +
  `.conffiles_static` berisi sha256 file config)
- `.list`: 19 file payload (sama jumlahnya dengan data.tar.gz .ipk)

Paket geodata:
- name `tunnel-multiwan-geodata`, version `1.0.0-r1`, arch `x86_64`
- installed-size 28441560, depends kosong
- `.list`: 2 file (`/usr/share/tmw/geoip.dat`, `/usr/share/tmw/geosite.dat`)

## Cara build

- Skrip: `scripts/build-apk.sh` + `scripts/build-apk.go` (baru, di repo).
- Format .apk v3 (ADB): magic `ADB` + byte kompresi, lalu stream Deflate
  berisi blok ADB (metadata + daftar file + hash) dan blok DATA (isi file).
  Ditulis dengan pustaka Go `github.com/M0Rf30/pkgformat/apk/adb`
  (WritePackage — menulis seperti `apk mkpkg`, teruji vs apk-tools 3.0.9).
- Paket TIDAK ditandatangani; install memakai `apk add --allow-untrusted`.
- Penamaan file keluaran memakai pola .ipk lama
  (`<nama>_<ver>-<rel>_<arch>.apk`); nama+versi DI DALAM paket mengikuti
  konvensi apk (`1.0.0-r4` / `1.0.0-r1`).
- Verifikasi aset sebelum build (sama seperti build-ipk.sh): sha256
  `Xray-linux-64.zip` cocok dengan `.dgst` resmi; sha256 kedua file
  `.dat` Loyalsoldier cocok dengan `.sha256sum` resmi.

## Verifikasi isi (yang sudah dilakukan)

- Verifikasi internal Go builder: VERIFY OK untuk kedua .apk (daftar file +
  sha256 tiap file reguler cocok dengan stage).
- Geodata: sha256 `geoip.dat` (`00e3003d…dc5a0`) dan `geosite.dat`
  (`74b9bfa2…450`) di dalam .apk IDENTIK dengan file di .ipk 1.0.0-1 dan
  dengan `dl/xray/*-loyalsoldier.dat`.
- Jumlah file payload paket utama: 19 file — sama dengan data.tar.gz .ipk.
  Mode file dipertahankan seperti .ipk (config 0660, init/hotplug/libexec
  0755, .js/.json 0644; direktori 0770 seperti .ipk).
- `apk adbdump` (apk-tools 3.0.5 dari rootfs OpenWrt 25.12.6) berhasil
  membaca kedua .apk dan menampilkan metadata + daftar path + skrip
  dengan benar.
- Dependensi diperiksa terhadap feed resmi 25.12.6 (x86_64): semua nama
  depends tersedia — `luci-base`, `uhttpd`, `rpcd`, `jq`, `ip-full`,
  `nftables` (virtual, disediakan `nftables-json`/`-nojson`),
  `ca-bundle`, `kmod-nft-tproxy` (feed kmods 6.12.112-1-…),
  `dnsmasq`, `wget-ssl`, `coreutils-base64`, `xray-core` (26.11.9-r1).
  Rootfs 25.12.6 yang dipakai untuk tes sudah berisi luci-base, uhttpd,
  rpcd, ca-bundle, dnsmasq, nftables-json; yang belum ada dan disiapkan
  sebagai file lokal: jq, ip-full, kmod-nft-tproxy (+ kmod-nf-tproxy),
  wget-ssl (+ libopenssl3, libpcre2), coreutils-base64 (+ coreutils),
  xray-core (+ libbpf1, libelf1 untuk ip-full).
- Rootfs tes: `openwrt-25.12.6-x86-64-rootfs.tar.gz`, sha256
  `55e52bb34de582a1ebe56bd50f94ff54ac7c77f5bca9cae807656d1930456da4`
  (terverifikasi cocok dengan sha256sums resmi), diekstrak dan `apk`
  di dalamnya jalan (`apk-tools 3.0.5` via chroot).

## Tes install di container 25.12.6 — LOLOS (2026-12-09, setelah persetujuan user)

Rootfs tes disiapkan ulang (rootfs 25.12.6 lama di /tmp hilang): unduh
`openwrt-25.12.6-x86-64-rootfs.tar.gz`, sha256 terverifikasi cocok
(`55e52bb3…da4`); dependensi diunduh dari feed resmi sebagai file lokal
(jq, ip-full, kmod-nft-tproxy + kmod-nf-tproxy, wget-ssl + libopenssl3 +
libpcre2, coreutils-base64 + coreutils, xray-core + libbpf1 + libelf1).
Driver: `chroot /tmp/tmw-apk/rootfs /bin/sh /root/tmw-apk-driver.sh`
(log lengkap di dalam chroot `/root/driver-apk.log`; salinan ringkasan di
bawah). Dua temuan lingkungan (bukan cacat paket): (1) `apk add` file
lokal butuh flag `--force-non-repository` (apk-tools 3 menolak paket
non-repo tanpa itu, exit 99); (2) network dari dalam chroot diblokir
sandbox ("Operation not permitted") — `apk update` dan `wget` di chroot
gagal, jadi cek HTTP LuCI dilakukan dari host (chroot berbagi network
namespace; curl host ke uhttpd chroot = HTTP 200).

### 1. `apk add --allow-untrusted --force-non-repository` — exit 0 ✅
- 14 paket terpasang: coreutils, coreutils-base64, libelf1, libbpf1,
  ip-full, jq, kmod-nf-tproxy, kmod-nft-tproxy, libopenssl3, libpcre2,
  wget-ssl, xray-core 26.11.9-r1, tunnel-multiwan 1.0.0-r4,
  tunnel-multiwan-geodata 1.0.0-r1. "OK: 78.0 MiB in 150 packages".
- Peringatan repo update (network chroot diblokir) tidak menggagalkan
  install file lokal. Satu baris noise: post-install xray-core
  mengeluh tidak bisa membuat `/var/lock/procd_xray.lock` (direktori
  /var/lock tidak ada di rootfs chroot; di router asli ada) — install
  tetap exit 0.

### 2. File terpasang di tempat yang benar ✅
- `/etc/config/tunnel-multiwan`, `/etc/init.d/tunnel-multiwan`,
  8 skrip `/usr/libexec/tunnel-multiwan/` (gen-config, import-sub,
  setup-net, tmw-lib, tmw-run, tmw-status, uci-move, update-geodata),
  hotplug `/etc/hotplug.d/iface/99-tunnel-multiwan`, LuCI JS
  `/www/luci-static/resources/view/tunnel-multiwan/` (6 file:
  status/nodes/wan/rules/dns/settings.js), ACL
  `/usr/share/rpcd/acl.d/tunnel-multiwan.json`.
- Geodata `/usr/share/tmw/geoip.dat` (16.752.043 byte, sha256
  `00e3003d…dc5a0`) + `geosite.dat` (11.689.463 byte, sha256
  `74b9bfa2…450`) — identik dengan .ipk dan dl/xray.

### 3. Service TIDAK aktif setelah install (default OFF) ✅
- `enabled=0`, tanpa symlink rc.d, tanpa proses xray, tanpa config
  hasil generate (`/var/etc/tunnel-multiwan/` tidak ada), tanpa
  upstream dnsmasq `127.0.0.1#`. PID ubusd/rpcd/uhttpd tidak berubah
  (post-install hanya reload, tanpa restart).
- Simulasi boot OFF: tidak ada xray/nft/upstream; hotplug `ifup wan`
  saat OFF exit 0, baris log 0 → 0 (tanpa reload).
- Catatan: `boot`/`enable`/`start`/`stop` via rc.common di chroot
  awalnya exit 1 karena `/var/lock/` tidak ada di rootfs (rc.common
  gagal membuat `procd_*.lock`) — artefak chroot, bukan cacat paket.
  Setelah `mkdir /var/lock` di rootfs, `enable`/`start`/`stop`
  exit 0 (lihat §6).

### 4. `uci show tunnel-multiwan` terbaca ✅
- `tunnel-multiwan.global.enabled='0'`, log_level, dns_port 5353,
  tproxy_port 12345, socks_port 1080, dst.

### 5. LuCI bisa diakses ✅
- Dari host (network chroot diblokir, jadi curl dari host):
  `http://127.0.0.1:8080/` → HTTP 200 (664 B) pra-install,
  pasca-install, dan sesudah boot-OFF. File view
  `/luci-static/resources/view/tunnel-multiwan/status.js` → HTTP 200
  (6.786 B), `nodes.js` → HTTP 200 berisi kode view LuCI yang valid.
  (Cek `/cgi-bin/luci/` mengembalikan 500 di tes awal — rpcd belum
  jalan penuh saat itu; halaman statis + view JS terverifikasi 200.)

### 6. Conffile bertahan saat del + install ulang ✅
- Ubah config (`log_level=debug` + marker `conffile_marker=
  apk-test-20261209`), lalu `apk del tunnel-multiwan` (exit 0,
  pre-deinstall jalan): **conffile tetap ada dengan marker utuh**.
- `apk add` ulang (exit 0): apk memasang config bawaan sebagai
  `etc/config/tunnel-multiwan.apk-new` dan **mempertahankan config
  pengguna** (`log_level=debug` + marker masih ada), `enabled=0`.

### 7. (Tambahan) ON dengan node valid — config generate + xray -test ✅
- Setelah `/var/lock` dibuat: `enable` exit 0 (symlink K10/S99),
  `start` gagal hanya di "Failed to connect to ubus" (procd tidak
  ada di chroot — diharapkan, sama seperti tes 24.10),
  `config.json` tergenerate (4.185 byte) dengan outbound vless
  `proxy-n1-wan3`, `/etc/init.d/tunnel-multiwan test` exit 0
  ("Configuration OK", "OK: config valid"), `stop` exit 0, tanpa
  proses xray. Perilaku identik dengan .ipk 1.0.0-4 di 24.10.

## Yang masih belum terverifikasi
- Install di hardware router asli 25.12.6 (multi-WAN nyata, nft/TPROXY,
  DoH live, UDP) — sama seperti batasan .ipk 1.0.0-4 (lihat README).
- `apk add` dari repository (bukan file lokal) — butuh repo/feed yang
  menyajikan .apk ini; instalasi file lokal sudah terbukti.
- Perilaku `apk upgrade` antar versi (hanya satu versi yang dites).
- Tampilan LuCI di-render penuh (Playwright) — hanya HTTP 200 + isi JS
  yang dicek di container ini; render LuCI sudah terbukti untuk isi
  paket yang sama di 24.10.

## Catatan

- Mode direktori dipertahankan 0770 seperti .ipk (artefak build lama),
  bukan 0755 standar paket resmi — fungsional sama di OpenWrt (semua
  service jalan sebagai root); bisa diubah ke 0755 bila diinginkan.
- Deskripsi paket memakai baris pertama deskripsi .ipk (format apk
  hanya punya satu field deskripsi, tanpa deskripsi panjang terpisah).
- File `.apk` referensi resmi yang dipakai untuk mempelajari format:
  `dnsmasq-2.93-r4.apk`, `ca-bundle-20260816-r2.apk`,
  `luci-base-26.339.72443~397a3fe.apk`, `nftables-json-1.1.6-r2.apk`
  (di `/tmp/tmw-apk/ref/`, bukan bagian repo).
- Rootfs + paket dependensi tes ada di `/tmp/tmw-apk/` (ephemeral,
  bisa diunduh ulang dari downloads.openwrt.org bila hilang).
