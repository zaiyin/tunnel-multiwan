# Tunnel MultiWAN v1

Aplikasi tunnel multi-WAN ala PassWall2 untuk OpenWrt x86-64, berbasis **Xray-core
stock resmi** (tanpa modifikasi). Manajer tunnel generik saja — **bukan** alat bypass
pembatasan ISP; tidak ada fitur bug-domain / onering dalam bentuk apa pun.

## Yang bisa dilakukan

- **Menu Node** ala PassWall2: VLESS, VMess, Trojan, Shadowsocks; impor dari
  subscription (vless/vmess/trojan/ss link atau blob base64).- **Load balance multi-WAN bagi rata** (round-robin ketat, per koneksi): pool bisa
  campur WAN direct dan WAN VPN.
- **Rules berurutan** (first match wins): domain manual, **geosite** (mis.
  `geosite:category-ads-all` untuk blokir iklan, `geosite:google`), **geoip**
  (mis. `geoip:private`, `geoip:id`), IP/subnet, **destination port** (satu port,
  daftar `80,443`, atau range `27015-27030`), source port, dan network TCP/UDP.
  Contoh bawaan: bank → WAN direct, game → WAN tertentu, iklan → block.
- **1 WAN dual jalur**: satu interface WAN bisa dipakai sebagai direct dan VPN
  sekaligus; jalur dipilih per rule.
- **DNS anti-bocor**: query DNS LAN dialihkan lewat tunnel ke DoH
  (default `https://dns.google/dns-query`, cadangan Cloudflare); firewall
  memblokir port 53 UDP/TCP ke resolver luar dan me-redirect query LAN ke
  DNS tunnel. Geodata **opsional** (sejak 1.0.0-3): tanpa geodata, rule
  geoip/geosite dilewati dengan peringatan dan rule lain tetap jalan;
  geodata bisa dari paket `tunnel-multiwan-geodata`, dari file luar
  (path custom), atau diperbarui dari URL custom (lihat bawah).
- UI LuCI 6 halaman: Status, Node, WAN & Load Balance, Rules, DNS, Settings & Log.
  Tanpa dashboard (sengaja, demi ringan).

## Kebutuhan

- OpenWrt 24.10, arsitektur **x86-64** (router PC/mini-PC).
- Paket terinstal: `luci-base`, `uhttpd`, `rpcd`, `jq`, `ip-full`, `nftables`,
  `ca-bundle`, `kmod-nft-tproxy`, `dnsmasq`, `wget-ssl`, `coreutils-base64`
  (semua sudah jadi Depends di .ipk; opkg akan menarik yang belum ada).
- **Xray sistem**: paket `xray-core` dari feed OpenWrt (binary `/usr/bin/xray`).
  Paket ini TIDAK lagi membundel binary Xray. Path binary bisa diubah lewat
  LuCI (Settings → Path binary Xray, opsi UCI `global.xray_bin`) atau env
  `TMW_XRAY`; default `/usr/bin/xray`.
- **Geodata terpisah & opsional**: paket `tunnel-multiwan-geodata`
  (geoip.dat + geosite.dat full Loyalsoldier di `/usr/share/tmw/`) hanya
  **Recommends**, bukan Depends — paket utama bisa diinstall dan jalan
  TANPA geodata. Tanpa file geo, rule geoip/geosite dilewati dengan
  peringatan di log (`/var/log/tunnel-multiwan.log`); rule domain, port,
  dan lainnya tetap jalan. Bisa juga pakai file `.dat` dari luar: atur
  `global.geoip_path` / `global.geosite_path` (LuCI Settings → Path
  geoip.dat / geosite.dat, mis. `/usr/share/xray/geoip.dat` dari paket
  feed) dan `global.geodata_url` untuk URL update custom. Catatan: file
  `.dat` bawaan feed xray-core **tidak** memuat kode negara `ID`, jadi
  rule `geoip:id` bawaan (KeID) butuh file Loyalsoldier — pakai paket
  geodata atau URL Loyalsoldier.
- RAM (diukur ulang 2026-12-07, Xray 25.1.30 feed di container):
  **~27 MB tanpa geodata** (26,8 MB idle, 27,1 MB setelah trafik),
  **~53 MB dengan geodata Loyalsoldier + 4 rule geo aktif**
  (52,7 MB idle, 52,9 MB setelah trafik) — selisih **~+26 MB**.
  Angka lama (~32 MB / ~39 MB, +7 MB) tidak terulang di pengukuran ini;
  selisih sangat tergantung file `.dat` yang dipakai (kategori
  `category-ads-all` Loyalsoldier jauh lebih besar daripada `.dat`
  bawaan feed). File geodata di disk ~28 MB (geoip.dat 16,7 MB +
  geosite.dat 11,7 MB).

## Cara install di router

Paket utama **bisa diinstall sendiri** (sejak 1.0.0-3, geodata hanya
Recommends). Dua skenario:

**A. Tanpa geodata (paket utama saja):**
```
opkg update
opkg install /tmp/tunnel-multiwan_1.0.0-4_x86_64.ipk
```
opkg hanya menampilkan `unsatisfied recommendation for
tunnel-multiwan-geodata` dan install tetap berhasil (exit 0). Rule
geoip/geosite dilewati dengan peringatan; rule lain tetap jalan.

**B. Dengan geodata (paket utama + geodata, satu perintah):**
```
opkg update
opkg install /tmp/tunnel-multiwan_1.0.0-4_x86_64.ipk /tmp/tunnel-multiwan-geodata_1.0.0-1_x86_64.ipk
```
Pasang keduanya dalam satu perintah agar dependensi antar-file lokal
terpenuhi. Bila Xray sudah terinstal manual (bukan lewat opkg) di lokasi
lain, atur `global.xray_bin` lewat LuCI Settings setelah install.

Setelah install:
1. Buka LuCI → **Services → Tunnel MultiWAN**:
   - **Node**: tambah node VLESS/VMess/Trojan/Shadowsocks, atau impor subscription.
   - **WAN & Load Balance**: daftarkan tiap WAN (interface, mode direct/vpn/dual,
     node untuk jalur VPN, centang "ikut LB" bila masuk pool).
   - **Rules**: atur urutan rule (tombol Naik/Turun per baris). Default: Bank →
     wan2 direct, Game → wan direct, Iklan (geosite category-ads-all) → block.
   - **DNS**: pastikan DoH aktif; port 53 diblokir otomatis saat service jalan.
   - **Settings & Log**: atur log level, Update Geodata bila perlu.
2. **Nyalakan manual** (service DEFAULT OFF sejak 1.0.0-4 — install tidak
   mengaktifkan apa pun dan tidak mengubah jaringan):
   LuCI Settings → **Aktif** → Save & Apply; atau lewat UCI:
   ```
   uci set tunnel-multiwan.global.enabled=1
   uci commit tunnel-multiwan
   /etc/init.d/tunnel-multiwan enable
   /etc/init.d/tunnel-multiwan start
   ```
   Matikan kapan saja: LuCI Settings → Aktif **mati**, atau
   `/etc/init.d/tunnel-multiwan stop; /etc/init.d/tunnel-multiwan disable`
   (lalu `uci set tunnel-multiwan.global.enabled=0; uci commit`).
   Posisi OFF benar-benar berarti **tidak ada** perubahan nft/dnsmasq.
   Service juga **menolak start** bila belum ada node valid yang
   dikonfigurasi (pesan jelas di log: "tidak ada node valid...").

## Fail-safe (sejak 1.0.0-4)

Aturan nft (TPROXY) + upstream dnsmasq ke Xray **hanya diterapkan setelah
Xray terbukti sehat** (proses hidup + SOCKS 127.0.0.1:1080 menjawab
handshake SOCKS5). Bila Xray tidak sehat saat start, start dibatalkan dan
jaringan **tidak diubah sama sekali**. Bila Xray mati/crash saat jalan,
wrapper (`tmw-run.sh`) otomatis menghapus tabel nft `tmw`/`tmw-nat` +
upstream dnsmasq, sehingga trafik LAN dan DNS kembali ke jalur normal
(direct). `stop_service` juga membersihkan hal yang sama.

Pengecualian di ruleset nft (sejak 1.0.0-4): DHCP (UDP 67/68), broadcast
`255.255.255.255`, multicast `224.0.0.0/4` dan `ff00::/8`, alamat IP LAN
router sendiri, dan TPROXY hanya untuk TCP/UDP (`meta l4proto tcp/udp`) —
jadi DHCP, ICMP/ND, dan akses ke router sendiri tidak pernah masuk tunnel.

## Geodata dari luar (sejak 1.0.0-3)

- **Path custom** (LuCI Settings → Path geoip.dat / geosite.dat, atau UCI
  `global.geoip_path` / `global.geosite_path`): arahkan ke file `.dat`
  milik sendiri, mis. `/usr/share/xray/geoip.dat` dari paket feed, atau
  direktori lain. Default `/usr/share/tmw/geoip.dat` dan
  `/usr/share/tmw/geosite.dat`. File dicek ada + bisa dibaca + tidak
  kosong sebelum dipakai; bila tidak valid, rule geo dilewati dengan
  peringatan (bukan gagal start). Catatan Xray: path geo **harus** berada
  dalam satu direktori aset (`XRAY_LOCATION_ASSET`); bila kedua path
  berbeda direktori, yang dipakai adalah direktori geoip.dat.
- **URL custom** (LuCI Settings → URL update geodata, atau UCI
  `global.geodata_url`): base URL untuk `update-geodata.sh`, mis.
  server HTTP lokal yang menyajikan salinan `.dat` + `.sha256sum`.
  Default rilis Loyalsoldier. Unduhan divalidasi (ukuran ≥1 KB, sha256
  bila `.sha256sum` tersedia) dan file lama tidak ditimpa bila unduhan
  rusak; hasil dalam JSON (`updated`, `errors`, `geoip_path`,
  `geosite_path`).

## Recovery darurat (bila router tidak bisa dikonek)

Bila masih bisa SSH/LuCI: hentikan dan matikan service, bersihkan
perubahan jaringan, lalu restart dnsmasq:
```
/etc/init.d/tunnel-multiwan stop
/etc/init.d/tunnel-multiwan disable
uci set tunnel-multiwan.global.enabled=0; uci commit tunnel-multiwan
uci del_list dhcp.@dnsmasq[0].server="127.0.0.1#5053" 2>/dev/null
uci del_list dhcp.@dnsmasq[0].server="127.0.0.1#5054" 2>/dev/null
uci del_list dhcp.@dnsmasq[0].server="127.0.0.1#5353" 2>/dev/null
uci del_list dhcp.@dnsmasq[0].server="127.0.0.1#5354" 2>/dev/null
uci commit dhcp; /etc/init.d/dnsmasq restart
/etc/init.d/https-dns-proxy stop 2>/dev/null
nft delete table inet tmw 2>/dev/null
nft delete table inet tmw-nat 2>/dev/null
```
Bila router **tidak bisa dikonek sama sekali** (tidak menjawab ping/ARP,
cabut-colok tidak memulihkan): tidak ada recovery lewat jaringan — butuh
akses fisik: mode failsafe OpenWrt (tombol reset saat boot, lalu
`mount_root` + hapus/disable paket seperti di atas) atau konsol serial.
Sejak 1.0.0-4, install baru tidak bisa menyebabkan kondisi ini (default
OFF, tanpa auto-enable, fail-safe otomatis).

## Troubleshooting LuCI / ubus

Bila seluruh LuCI error `Unable to establish ubus connection`
(`luci/util.lua:645`), itu masalah sistem ubus, bukan menu ini:
```
ls -la /var/run/ubus.sock   # socket harus ada
ubus list                    # harus menampilkan daftar objek
ps | grep ubusd              # ubusd harus jalan
```
- Bila `ubus list` gagal padahal ubusd jalan (socket hilang): `kill <PID
  ubusd>` agar procd me-respawn, lalu cek socket muncul lagi
  (`ls -la /var/run/ubus.sock`, `ubus list`). Bila tidak muncul, reboot
  router. **Jangan** pakai `/etc/init.d/ubusd restart` — file itu tidak
  ada di OpenWrt (ubusd dijalankan langsung oleh procd, bukan init
  script).
- Restart uhttpd/rpcd bila perlu: `/etc/init.d/uhttpd restart`,
  `/etc/init.d/rpcd restart`.
- Audit paket ini (2026-12-07): tidak ada file paket (postinst, hotplug,
  init script, semua script libexec, ACL rpcd) yang menyentuh
  `/var/run/ubus.sock`, `ubusd`, atau menghapus socket — satu-satunya
  referensi `/var/run` adalah pidfile service sendiri
  (`/var/run/tunnel-multiwan.pid`). Postinst hanya me-reload rpcd/uhttpd
  (SIGHUP, bukan restart).

## File penting

- Paket: `tunnel-multiwan_1.0.0-4_x86_64.ipk` (33.659 byte, sha256
  `753e0d799fd3ef3c57430adc57a1db23dbab477c66e3f3727056cfb9bd50d24c`) +
  `tunnel-multiwan-geodata_1.0.0-1_x86_64.ipk` (7.315.292 byte, sha256
  `781a4a97e6febf36abb7b98760f187134eb8235ae5944e5d863ccc2216504c65`).
  (Hash .ipk berubah tiap rebuild karena timestamp gzip; isi .dat di
  dalamnya terverifikasi identik dengan rilis Loyalsoldier.)
  Total ~7,3 MB, turun dari 21 MB paket lama 1.0.0-1 yang masih membundel
  Xray 26.11.9 (35,4 MB) + geodata. Binary Xray kini dari paket feed
  `xray-core` (`/usr/bin/xray`, terverifikasi 25.1.30).
- Konfigurasi: `/etc/config/tunnel-multiwan` — **conffile**: opkg tidak akan
  menimpa perubahan Anda saat upgrade/reinstall (file baru, bila ada, disimpan
  sebagai `/etc/config/tunnel-multiwan-opkg`).
- Config Xray hasil generate: `/var/etc/tunnel-multiwan/config.json`.
- Log: halaman Settings & Log, `/var/log/tunnel-multiwan.log`, atau
  `logread | grep tunnel-multiwan`.
- Geodata: `/usr/share/tmw/geoip.dat`, `/usr/share/tmw/geosite.dat`
  (diperbarui via Settings → Update Geodata, atau
  `/usr/libexec/tunnel-multiwan/update-geodata.sh`); atau path custom
  lewat `global.geoip_path` / `global.geosite_path`.

## Yang sudah terverifikasi (di VM, 2026-12-07)

Lihat `test/README.md` untuk bukti lengkap (log, screenshot, cara ulang tes).
Ringkasnya: install bersih .ipk di rootfs OpenWrt 24.10.8 x86-64; render LuCI
asli + login + klik Naik di Rules mengubah urutan UCI; rule geosite
(category-ads-all → block), geoip (private → block, id → direct-wan), dan port
(range 27015-27030 → direct-wan) terbukti jalan di access log Xray 26.11.9;
conffiles bertahan saat force-reinstall dan remove+reinstall; update geodata
dari GitHub berhasil dengan verifikasi SHA-256.

**Split 1.0.0-2 — TERVERIFIKASI di container (2026-12-07):** install bersih
`xray-core` feed 25.1.30 + kedua .ipk baru di rootfs OpenWrt 24.10.8 x86-64
segar (opkg exit 0; tanpa `/usr/bin/tmw-xray`); service jalan dengan
cmdline `/usr/bin/xray`; rule geosite (category-ads-all → block), geoip
(private → block, id → direct-wan), dan port (range 27015-27030 →
direct-wan) terbukti jalan di access log **Xray 25.1.30 feed**; simpan LuCI
(klik Naik di Rules) mengubah urutan UCI (Game naik ke posisi 1). Uji
format ar: opkg 24.10 **menolak** .ipk format ar (`Malformed package
file`, exit 255) — format tar dipertahankan. Dua bug ditemukan &
diperbaiki saat verifikasi ini: (1) config memakai inbound `tunnel` yang
TIDAK ada di 25.1.30 — diganti `dokodemo-door` + field `network`
(terverifikasi `-test` OK di 25.1.30 DAN 26.11.9); (2) perintah `test`
init script memakai template mktemp suffix `.json` yang ditolak busybox
— diperbaiki (mktemp polos + sufiks `.json`). Bukti di `test/live/`
(sufiks `-split`). Lihat `test/README.md` §8.

**Geodata opsional 1.0.0-3 — TERVERIFIKASI di container (2026-12-07):**
(a) install paket utama **saja** dari file lokal tanpa paket geodata dan
tanpa feed geodata → opkg exit 0 (hanya `unsatisfied recommendation`),
`xray -test` lolos, rule port jalan (198.18.10.207:27015 → direct-wan),
rule geo dilewati dengan 4 peringatan di log (geosite category-ads-all
→ direct-wan, bukan block; geoip:id/private dilewati);
(b) `.dat` Loyalsoldier di `/usr/share/xray/` + `geoip_path`/`geosite_path`
ke sana → semua rule geo jalan (doubleclick.net:443 → block,
103.147.154.10:8080 → direct-wan, 10.1.2.3:8080 → block);
(c) update dari server HTTP lokal sebagai URL custom → file terunduh dan
hash cocok dengan sumber (geoip 16.752.043 byte, geosite 11.689.463 byte);
URL rusak → `updated: false`, exit 1, file lama utuh. Bukti di
`test/live/` (driver `tmw-nogeo-driver.sh` + log).

**Fail-safe 1.0.0-4 — TERVERIFIKASI di container (2026-12-07):** install
bersih → `enabled=0`, tanpa symlink rc.d, tanpa proses xray, tanpa
config/nft/upstream, ubusd/rpcd/uhttpd tetap jalan dengan PID yang sama,
LuCI HTTP 200; simulasi boot OFF → tidak ada perubahan jaringan dan LuCI
tetap 200; hotplug `ifup wan` saat OFF → langsung exit tanpa reload; ON
tanpa node valid → guard menolak (tidak ada xray/config/upstream, pesan
di `/var/log/tunnel-multiwan.log`); ON dengan node valid → config
tergenerate + `xray -test` lolos (gagal hanya di panggilan ubus ke procd,
yang memang tidak ada di chroot); wrapper: Xray sehat (SOCKS handshake)
→ nft + upstream diterapkan, routing SOCKS terbukti (port → direct-wan,
doubleclick → direct-wan2, 103.147.154.10 → direct-wan3); `kill -9`
Xray → wrapper keluar (exit 137) + cleanup otomatis (delete table
`tmw`/`tmw-nat`, upstream hilang); TERM ke wrapper → cleanup yang sama;
Xray tidak sehat (`/bin/false`, atau binary tidur tanpa SOCKS) → exit 1,
tanpa perubahan jaringan. Bukti di `test/live/`
(driver `tmw-failsafe-driver.sh` + log).

**Diagnostik "router tidak menjawab ARP" (2026-12-07):** audit kode
menemukan **tidak ada** mekanisme di paket ini yang bisa mematikan ARP
atau menurunkan br-lan/WiFi — tidak ada perintah `ip link`/`ifconfig`/
`wifi`/`bridge`/MTU/route-default/reboot; tabel nft `inet` tidak pernah
melihat paket ARP (layer 2); IP router 10.0.0.1 tercakup pengecualian
destinasi privat. Jalur boot (`start_service` → gen-config → `xray -test`
→ setup-net → dnsmasq reload → procd) tidak mengandung perintah yang
menunggu jaringan, loop tanpa batas, unduhan luar, atau menunggu input —
satu-satunya penundaan berbatas adalah panggilan ubus (timeout ~30 dtk)
bila netifd/procd sudah macet. Dua bahaya nyata yang **sudah diperbaiki**
di 1.0.0-4: (1) ruleset lama tanpa pengecualian DHCP — DHCP LAN ikut
di-TPROXY ke Xray sehingga klien tidak dapat IP (penyebab hilangnya
konektivitas LAN yang paling mungkin dari sisi paket); (2) Xray mati
tapi nft + upstream dnsmasq tetap ada (blackhole + DNS mati). Perbaikan
tambahan: hotplug hanya reload bila service aktif dan jalan (sebelumnya
reload di tiap ifup/ifdown WAN, termasuk saat boot dan saat service OFF),
dan `sleep 0.5` di wrapper diganti `sleep 1` (busybox OpenWrt menolak
pecahan — `sleep: invalid number '0.5'`). Gejala "tidak ada balasan ARP
sama sekali" tetap **tidak dapat dijelaskan** oleh perubahan jaringan
paket ini dan mengarah ke masalah sistem (boot tidak selesai / interface
turun / ubusd yang sudah macet sebelum insiden) — perlu diagnosis di
router via failsafe/konsol.

**RAM diukur ulang 2026-12-07 (Xray 25.1.30 feed):** tanpa geodata 26,8 MB
idle / 27,1 MB setelah trafik; dengan geodata Loyalsoldier + 4 rule geo
52,7 MB idle / 52,9 MB setelah trafik (selisih ~+26 MB). Angka lama
(~32 MB / ~39 MB) tidak terulang; selisih tergantung file `.dat`
(kategori ads-all Loyalsoldier besar). File `.dat` bawaan feed xray-core
**tidak** memuat kode `ID` — `xray -test` gagal
(`code not found in geoip.dat: ID`) bila dipakai untuk config default.

## Yang masih butuh tes di hardware asli

- Multi-WAN dengan interface beneran (2+ WAN aktif, failover, load balance
  nyata antar WAN).
- Node VLESS/VMess/Trojan/Shadowsocks beneran (di VM hanya config valid +
  routing; tidak ada node hidup).
- nftables/TPROXY di router asli (di VM perintah `nft` tidak bisa jalan sama
  sekali — ruleset hanya lolos review + `nft -c` tidak bisa dijalankan).
- DoH live + blokir port 53 di LAN nyata.
- Rule UDP end-to-end (mis. game UDP 27015): config lolos `xray -test`, tapi
  kirim UDP dari VM diblokir sandbox, jadi bukti routing UDP di VM tidak ada.
- Update geodata dari router (butuh internet di router; di VM sudah terbukti).

## Batasan yang diketahui

- Bagi-rata memakai strategi `roundRobin` Xray (ketat per koneksi).
- DNS LAN lewat tunnel adalah DNS polos di dalam tunnel terenkripsi, bukan
  DoH end-to-end dari LAN; DoH penuh untuk query LAN direncanakan v1.1.
- `geoip:private` pada praktiknya redundan dengan rule bypass IP privat
  bawaan (keduanya mencakup 10/8, 172.16/12, 192.168/16).
