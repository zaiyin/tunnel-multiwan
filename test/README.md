# Tunnel MultiWAN — Catatan Tes (VM, 2026-12-07)

Semua tes di bawah dijalankan di VM Muse (bukan di router). File pendukung ada di
`test/live/` (config, log, screenshot, skrip) dan `test/rootfs-fresh/` (rootfs
OpenWrt 24.10.8 x86-64 tempat .ipk final di-install bersih).

## Ringkasan hasil

| Tes | Hasil |
|---|---|
| Install bersih .ipk final di rootfs segar | LULUS (opkg exit 0; ACL, binary, geodata, config ada) |
| Render LuCI asli + login + halaman Rules | LULUS (screenshot `luci-rules.png`) |
| Klik Naik di Rules mengubah urutan UCI | LULUS (Game naik ke posisi 1; `luci-rules-after-up.png`) |
| `fs.exec` via ubus (bentuk hasil) | LULUS (`{"code":0,"stdout":"{...}"}` — sama seperti yang dicek `flash.js`) |
| Rule geosite category-ads-all → block | LULUS (access log: `doubleclick.net:443 [socks-in -> block]`) |
| Rule geoip:private → block | LULUS (`10.1.2.3:8080 [socks-in -> block]`, port 8080) |
| Rule geoip:id → direct-wan | LULUS (`103.147.154.10:8080` 3x konsisten → direct-wan) |
| Rule port range 27015-27030 → direct-wan | LULUS (`198.18.10.207:27015 [socks-in -> direct-wan]`) |
| Rule port list 80,443 → LB | LULUS (terbukti lewat rule r9 di tes awal) |
| `xray -test` config lengkap (14 rule) | LULUS (Configuration OK, Xray 26.11.9) |
| `uci-move.sh` up/down/edge/error | LULUS (tukar posisi benar, ujung no-op, section hilang exit 1) |
| Conffiles: force-reinstall | LULUS (config user dipertahankan; default baru di `*-opkg`) |
| Conffiles: remove + reinstall | LULUS (config termodifikasi dipertahankan) |
| Update geodata dari GitHub (SHA-256) | LULUS (`updated: true`, hash sama dengan bundel) |
| RAM: baseline vs +geodata | ~32 MB → ~39 MB (tambahan ~7 MB) |
| `ui.prompt` di LuCI 24.10 | TIDAK ADA (grep 0 di `ui.js`) — nodes.js sudah diperbaiki pakai `ui.showModal` |
| Rule UDP (source port + network udp) | BELUM TERBUKTI live — config lolos `xray -test`; kirim UDP diblokir sandbox VM |
| `nft` / TPROXY di VM | TIDAK BISA DITES — socket NETLINK_NETFILTER diblokir (EPERM); ruleset hanya review + wiki |
| Multi-WAN + node VLESS beneran | BELUM — butuh hardware/router asli |

## Detail per tes

### 1. Routing live (Xray 26.11.9, SOCKS 127.0.0.1:1080)

Config: `test/live/config2-live.json` (dari UCI `test/live/uci2`, 14 rule),
geodata Loyalsoldier di `test/live/assets/`. Bukti di `test/live/access.log`:

```
doubleclick.net:443   [socks-in -> block]        # geosite category-ads-all
10.1.2.3:8080         [socks-in -> block]        # geoip:private
103.147.154.10:8080   [socks-in -> direct-wan]   # geoip:id (3x)
198.18.10.207:27015   [socks-in -> direct-wan]   # port range 27015-27030
```

Catatan jebakan: tes pertama geoip:private (port 80) "gagal" karena rule port-list
r9 (80,443 → LB) cocok lebih dulu dan LB memilih direct-wan — bukan bug rule
geoip. Uji ulang dengan port 8080 (di luar semua rule port) membuktikan geoip
bekerja. Isi file geoip diverifikasi dengan parser protobuf (`PRIVATE` berisi
`10.0.0.0/8` dkk; `ID` 11.271 CIDR).

Semua curl mengembalikan 000 (tidak ada WAN/node beneran di sandbox) — yang
dibuktikan adalah keputusan routing di access log, bukan koneksi sukses.

### 2. RAM geodata

Dua xray jalan bersamaan, config sama kecuali rule geo:
- Minimal (tanpa geosite/geoip): **31.928 kB** idle → **32.476 kB** sesudah trafik.
- Dengan 4 rule geo: **39.496 kB** sesudah trafik.
- Delta **~7 MB**. File geodata di disk 28,4 MB, tapi Xray hanya memuat kategori
  yang dipakai (ads-all, google, id, private) sehingga tambahan RAM kecil.
- Angka "~10-20 MB idle" di DESIGN.md awal ternyata terlalu optimis untuk config
  lengkap; terukur ~32 MB baseline di VM ini.

### 3. LuCI asli di chroot (ubusd + rpcd + uhttpd)

- Rootfs: `test/rootfs-fresh` (salinan `test/rootfs`, OpenWrt 24.10.8 x86-64),
  .ipk final di-install bersih via `opkg install` (exit 0), lalu
  force-reinstall untuk update JS.
- Daemon dijalankan manual di chroot (tanpa procd): `ubusd -s
  /var/run/ubus/ubus.sock`, `rpcd`, `uhttpd -f -h /www -x /cgi-bin -u /ubus
  -U /var/run/ubus/ubus.sock -p 127.0.0.1:8080`.
- Login root/test123 berhasil; halaman Rules menampilkan 4 rule + tombol
  Naik/Turun per baris; klik Naik pada baris Game mengubah urutan UCI menjadi
  Game, Bank, Iklan (verifikasi via `chroot ... uci get`).
- Klik ini sekaligus membuktikan file ACL rpcd bekerja end-to-end (sesi LuCI
  bisa memanggil `file exec` → `uci-move.sh` dan tulis UCI).

### 4. `fs.exec` (bentuk hasil, via ubus CLI asli)

```
ubus call file exec '{"command":"/usr/libexec/tunnel-multiwan/tmw-status.sh","params":[]}'
→ {"code": 0, "stdout": "{...JSON status...}"}
```
Bentuk `{code, stdout, stderr}` sesuai yang diharapkan `fs.js` / `flash.js`.

### 5. Conffiles (dua langkah)

- (a) Ubah config (tambah rule `MARKER-CONFFILES-A`), `opkg install
  --force-reinstall` .ipk yang sama → marker tetap ada; opkg menaruh default
  baru di `/etc/config/tunnel-multiwan-opkg`.
- (b) `opkg remove` → `opkg install` → marker tetap ada (opkg: "Not deleting
  modified conffile"). Catatan: `opkg install` biasa pada versi sama adalah
  no-op ("up to date"); (a) memakai `--force-reinstall` agar benar-benar
  menguji jalur conffiles.

### 6. Update geodata

`update-geodata.sh` (dengan `TMW_GEO_DIR` sementara + `TMW_NO_RESTART=1`)
mengunduh geoip.dat + geosite.dat + `.sha256sum` dari
`github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download`, memverifikasi
hash, lalu memasang. Hasil: `updated: true`, hash identik dengan file bundel
(rilis 202612062204).

Bug yang ditemukan & diperbaiki saat tes ini: `fetch_one()` memakai
`local name="$1" url="$URL_BASE/$name" ...` — di `dash`, `$name` di statement
`local` yang sama masih kosong, jadi URL unduhan kosong dan wget gagal instan.
Diperbaiki dengan memecah jadi tiga statement `local` terpisah. Pola serupa
dicek di semua script lain — hanya tempat ini yang bermasalah.

### 7. Bug tombol Naik/Turun ("none")

Tes LuCI pertama menemukan kolom Naik/Turun menampilkan teks "none", bukan
tombol. Penyebab: `CBIGridSection.renderChildren` di `form.js` LuCI 24.10 hanya
me-render widget asli bila `opt.editable` true; bila tidak, ia me-render nilai
teks (`renderTextValue` → "none" untuk nilai null). `form.Button` di rules.js
tidak menyetel `editable`. Perbaikan: `o.editable = true` pada kedua tombol
(komentar di kode menjelaskan kenapa). Setelah rebuild + reinstall, 4 tombol
Naik + 4 Turun tampil dan klik terbukti mengubah UCI.

## Batasan sandbox VM (kenapa sebagian tes tidak bisa jalan di sini)

- **VM sempat restart** di tengah pekerjaan (uptime 1 menit saat dicek 13:47 UTC);
  `/tmp` (tmpfs) terhapus — semua artefak tes dipindah ke `test/live/` yang
  persisten di workspace.
- **UDP**: semua `sendto` UDP dari proses user diblokir (EPERM), termasuk ke
  localhost. Tes routing UDP (rule source port + network udp) tidak bisa
  dibuktikan live; hanya `xray -test` + bentuk matcher yang sama lewat TCP.
- **nft**: socket NETLINK_NETFILTER diblokir; tidak ada perintah `nft` yang bisa
  jalan di VM. Perbaikan ruleset dua-tabel (filter + nat) bersandar pada
  dokumentasi wiki nftables + review; tes definitif harus di router.
- **procd tidak jalan** di chroot: objek ubus `system` tidak ada, sehingga
  header tema LuCI crash (`ubus.call('system','board')` → null). Solusi tes:
  patch satu baris di `test/rootfs-fresh/.../themes/bootstrap/header.ut`
  (`?? {}`) — HANYA di rootfs tes, bukan di aplikasi.
- **/dev chroot kosong**: bind-mount dan `mknod` diblokir; `ubusd` butuh
  `/dev/urandom` — diatasi dengan file reguler berisi 1 MB data acak di
  `test/rootfs-fresh/dev/urandom` (cukup untuk start ubusd di tes ini).
- **ucode `ubus.publish()`** tidak berhasil mendaftarkan objek palsu (kemungkinan
  butuh event loop uloop yang tidak tersedia); pendekatan fake-system object
  ditinggalkan, diganti patch header di atas.

## File tes

- `test/live/uci2`, `config2.json`, `config2-live.json`, `access.log`,
  `error.log` — config + log routing live.
- `test/live/uci-min`, `config-min.json`, `config-min-live.json` — config
  pembanding tanpa rule geo (RAM).
- `test/live/udp-test.py` — tes SOCKS5 UDP ASSOCIATE (gagal di sandbox, EPERM).
- `test/live/luci-test.py` — skrip Playwright (login + buka Rules + klik Naik).
- `test/live/luci-login.png`, `luci-after-login.png`, `luci-rules.png`,
  `luci-rules-after-up.png` — screenshot.
- `test/live/fake-system.uc` — percobaan objek ubus system palsu (tidak dipakai).
- `test/rootfs-fresh/` — rootfs tes (jangan dipakai sebagai rootfs produksi;
  berisi patch header tes + /dev/urandom palsu + config MARKER).
- `test/rootfs/` — rootfs asli dari koordinator sebelumnya (ipk lama 1.0.0-1
  tanpa ACL masih terinstal di sana; jangan dipakai lagi — pakai rootfs-fresh).

## 8. Split 1.0.0-2 — verifikasi container + uji format ar (SELESAI 2026-12-07)

Dilakukan setelah persetujuan eksplisit user (21:17 WIB). Rootfs tes baru
`test/rootfs-split/` (salinan `test/rootfs-fresh`, paket lama 1.0.0-1
dihapus via opkg, config MARKER dibersihkan). Bukti baru di `test/live/`
dengan sufiks `-split`.

| Tes | Hasil |
|---|---|
| Install bersih xray-core feed 25.1.30 | LULUS (opkg exit 0; `Xray 25.1.30 (go1.23.12 linux/amd64)`) |
| Install bersih kedua .ipk baru | LULUS (opkg exit 0; tanpa `/usr/bin/tmw-xray`; ACL + geodata ada) |
| `xray -test` config 14 rule (feed 25.1.30) | LULUS (`Configuration OK`, via `/etc/init.d/tunnel-multiwan test`) |
| Service jalan, cmdline `/usr/bin/xray` | LULUS (`ps`: `/usr/bin/xray run -config /tmp/cfg-split-live.json`) |
| Rule geosite category-ads-all → block | LULUS (`doubleclick.net:443 [socks-in -> block]`, Xray 25.1.30) |
| Rule geoip:private → block | LULUS (`10.1.2.3:8080 [socks-in -> block]`) |
| Rule geoip:id → direct-wan | LULUS (`103.147.154.10:8080 [socks-in -> direct-wan]`) |
| Rule port range 27015-27030 → direct-wan | LULUS (`198.18.10.207:27015 [socks-in -> direct-wan]`) |
| Simpan LuCI (klik Naik, Game → posisi 1) | LULUS (`uci show`: Game, Bank, Iklan; screenshot `-split`) |
| Uji format ar vs tar | TERBUKTI: opkg 24.10 **menolak** ar (`Malformed package file`, exit 255); format tar DIPERTAHANKAN |

### 8a. Temuan penting: inbound `tunnel` TIDAK ada di Xray 25.1.30

Config hasil generate memakai inbound `tunnel` (dns1/dns2/tproxy-in).
`xray -test` dengan binary feed 25.1.30 menolak:
`infra/conf: failed to load inbound detour config. > infra/conf: unknown
config id: tunnel`. Artinya paket split **tidak akan jalan** dengan Xray
feed 24.10 tanpa perbaikan.

**Perbaikan (diterapkan + terverifikasi):** `gen-config.sh` kini memakai
`dokodemo-door` + field `network:"tcp,udp"` untuk ketiga inbound itu.
Alasan field ikut diganti: `DokodemoConfig` di 25.1.30 (dan semua versi)
hanya punya field `network` — `allowedNetwork` (field milik `tunnel`)
diabaikan begitu saja, sehingga UDP akan jatuh ke default (kemungkinan
hanya TCP). Dicek langsung di sumber Xray v25.1.30
(`infra/conf/dokodemo.go`). Verifikasi:
- `xray -test` config lengkap: **OK di 25.1.30 DAN 26.11.9** (dokodemo-door
  + `network`).
- Forwarding TCP lewat dokodemo-door di 25.1.30: **OK** (echo server lokal,
  kedua varian field; skrip `test/live/udp-dd-test.sh`).
- Forwarding UDP: TIDAK BISA dibuktikan di VM (semua `sendto` UDP dari
  proses user diblokir EPERM, termasuk ke localhost) — `network` adalah
  field native yang didokumentasikan, jadi risiko tersisa kecil; bukti
  definitif tetap butuh router.
- Bug kedua saat verifikasi ini: perintah `test` di init script memakai
  `mktemp /tmp/tmw-test.XXXXXX.json` — template suffix ditolak busybox
  mktemp OpenWrt (`Invalid argument`), dan file tanpa ekstensi ditolak
  xray (`Failed to get format`). Diperbaiki: mktemp polos + sufiks
  `.json` pada path (komentar di kode menjelaskan kedua syarat itu).
- Setelah kedua perbaikan: rebuild `.ipk` utama → sha256 baru
  `913b7d7206dc11cbf0a1f54b416865c9ecc2b013e25dc677ce46ce1eea408272`
  (26.788 byte); geodata di-rebuild tanpa perubahan isi (hash berubah
  karena timestamp gzip).

### 8b. Catatan lain dari sesi ini

- Perintah `start` init script tidak bisa jalan di chroot (butuh procd yang
  tidak berjalan; `Failed to connect to ubus`) — keterbatasan lingkungan
  tes, bukan bug aplikasi; perintah yang akan dijalankan procd
  (`/usr/bin/xray run -config ...` + `XRAY_LOCATION_ASSET`) sudah
  dibuktikan jalan langsung di atas.
- `pkill -f` sempat mematikan shell exec sendiri (pola cocok dengan
  command line shell) — pakai PID eksplisit untuk kill berikutnya.
- Skrip Playwright lama menunjuk venv python3.11 yang sudah tidak ada;
  jalankan dengan `~/playwright-venv/bin/python` (python3.12, playwright
  1.65.3). File tes split: `test/live/luci-test-split.py`.
- Paket feed `xray-core_25.1.30-r1_x86_64.ipk` (sha256
  `a898346eb3055357f5c98e52cde08cb20321d01b42cec28ada4ed8b1a108e2c5`)
  disalin ke `dl/openwrt-pkgs/` agar tidak hilang saat VM restart.

## 9. Geodata opsional + geodata luar 1.0.0-3 (SELESAI 2026-12-07)

Driver: `test/live/tmw-nogeo-driver.sh`, log:
`test/rootfs-nogeo/root/driver-nogeo.log`. Rootfs `test/rootfs-nogeo/`
(1.0.0-3 terinstal + UCI tes + geo Loyalsoldier). Server HTTP lokal
`python3 -m http.server 18080` menyajikan `test/live/geoserver/`
(salinan `.dat` Loyalsoldier + `.sha256sum`).

| Tes | Hasil |
|---|---|
| (a) Install paket utama SAJA dari file lokal, tanpa paket geodata & tanpa feed geodata | LULUS (opkg exit 0; hanya `unsatisfied recommendation for tunnel-multiwan-geodata`) |
| (a) `xray -test` tanpa geo | LULUS (`Configuration OK`, 4 peringatan rule geo dilewati: r3 Iklan, r6 GoogleCustom, r7 KeID, r12 PrivatGeoIP) |
| (a) Rule port tanpa geo | LULUS (`198.18.10.207:27015 → direct-wan`) |
| (a) Rule geo dilewati, bukan block | LULUS (`doubleclick.net:443 → direct-wan`; `103.147.154.10:8080 → direct-wan2`; `10.1.2.3:8080 → direct-wan`) |
| (b) `.dat` Loyalsoldier di `/usr/share/xray/` + `geoip_path`/`geosite_path` ke sana | LULUS (config berisi ke-4 rule geo; `doubleclick.net:443 → block`, `103.147.154.10:8080 → direct-wan`, `10.1.2.3:8080 → block`) |
| (c) Update dari URL custom (HTTP lokal) | LULUS (`updated: true`, hash cocok sumber: geoip 16.752.043 byte sha256 `00e3003d…dc5a0`, geosite 11.689.463 byte sha256 `74b9bfa2…450`) |
| (c) URL rusak | LULUS (`updated: false`, exit 1, file lama utuh) |
| Isi paket utama (tar) | LULUS (tidak ada binary Xray, tidak ada `.dat`) |

Gotcha sesi ini: env host membocorkan `WGETRC` ke chroot sehingga
busybox wget gagal — jalankan perintah chroot dengan `env -u WGETRC`;
`/proc` tidak termount di chroot (ukur RSS dari host); `cp -a` rootfs
memberi warning ownership (copy tetap jalan); busybox `nc` tanpa `-z`.

### 9a. Temuan saat verifikasi ulang 1.0.0-4 (2026-12-07)

- **jq chroot tanpa ONIGURUMA**: `jq` di rootfs dikompilasi tanpa
  pustaka regex — `test()` gagal (`jq was compiled without ONIGURUMA
  regex library`, exit 5) sehingga pengecekan rule geo di driver
  (yang memakai `test("geosite:")`) diam-diam kosong. Diperbaiki:
  driver memakai `startswith()` (builtin, tanpa regex). Pelajaran:
  jangan pakai `test()`/`match()` jq di script yang jalan di router.
- **Kebocoran WGETRC ke `update-geodata.sh`**: fase C(c) pertama gagal
  (`wget: WGETRC points to /opt/hatch/runtime-cell/etc/wgetrc, which
  couldn't be accessed`) karena env host bocor ke chroot. Diperbaiki:
  `update-geodata.sh` kini memanggil wget via `env -u WGETRC`
  (mengikuti preseden `tmw-run.sh`); driver juga menjalankan script
  dengan `env -u WGETRC`. C(c) diulang manual dan LULUS (lihat log).
- **UCI default hanya 3 rule** (Bank, Game, Iklan): UCI kaya 14 rule
  dari sesi 1.0.0-3 hilang saat reset rootfs (config dihapus manual).
  Dipulihkan dari `test/live/uci2` sebagai `test/live/uci-container`
  (geodata_dir diubah ke `/usr/share/tmw`) dan dipakai untuk
  verifikasi ulang ini.
- Salinan log bukti: `test/live/driver-nogeo-1.0.0-4.log`.

## 10. Fail-safe + default OFF 1.0.0-4 (SELESAI 2026-12-07)

Driver: `test/live/tmw-failsafe-driver.sh`, log:
`test/rootfs-nogeo/root/driver-failsafe.log`. Rootfs direset bersih
(paket lama di-remove, config/symlink/`/usr/share/tmw` dihapus), lalu
install 1.0.0-4 saja. Daemon ubusd/rpcd/uhttpd dijalankan di chroot
(PID awal dicatat). `nft`/`ip` di-stub (kernel VM memblokir NETLINK) —
yang diverifikasi adalah perintah nft/ip yang dikeluarkan wrapper +
perubahan UCI dnsmasq yang nyata; `ubus call` ke procd gagal seperti
yang diharapkan (tidak ada procd di chroot).

| Tes | Hasil |
|---|---|
| Install bersih 1.0.0-4 (paket utama saja) | LULUS (opkg exit 0; `enabled=0`; tanpa symlink rc.d; tanpa xray/config/nft/upstream; daemon PID sama; LuCI HTTP 200) |
| Simulasi boot OFF | LULUS (refuse, tanpa perubahan jaringan, LuCI HTTP 200) |
| Hotplug `ifup wan` saat OFF | LULUS (exit 0, 0 baris log baru = tidak ada reload) |
| ON tanpa node valid | LULUS (guard menolak; tanpa xray/config/upstream; pesan di `/var/log/tunnel-multiwan.log`) |
| ON dengan node valid | LULUS (config tergenerate, `proxy-n1-wan3` ada, `xray -test` OK; gagal hanya di ubus procd) |
| Wrapper: Xray sehat → terapkan jaringan | LULUS (SOCKS handshake `05 00`; nft `-f tmw.nft` + upstream `127.0.0.1#5353/#5354` ada; routing SOCKS: port → direct-wan, doubleclick → direct-wan2, 103.147.154.10 → direct-wan3) |
| F1: `kill -9` Xray | LULUS (wrapper keluar, exit 137; `nft delete table inet tmw` + `tmw-nat`; upstream hilang; pidfile hilang) |
| F2: TERM ke wrapper | LULUS (wrapper keluar; xray mati; delete table; upstream hilang) |
| F3: Xray tidak sehat (`/bin/false` via UCI; binary tidur tanpa SOCKS) | LULUS (keduanya exit 1; tanpa apply nft/upstream; fake-xray ter-kill) |
| `xray -test` | LULUS (`Configuration OK`) |
| File nft hasil generate | LULUS (pengecualian DHCP 67/68, `255.255.255.255`, `224.0.0.0/4`, `ff00::/8`, `192.168.1.1`, `fd00::1`; TPROXY hanya `l4proto tcp/udp`) |

### 10a. Temuan saat verifikasi ini

- **`sleep 0.5` ditolak busybox** (`sleep: invalid number '0.5'`):
  `tmw-run.sh` memakai `sleep 0.5` di `kill_wait`, trap TERM, dan loop
  health — semuanya gagal instan (tanpa jeda). Diperbaiki: `sleep 1`
  bulat + loop health berbasis waktu (`date +%s`). Rebuild → .ipk
  1.0.0-4 sha256 `753e0d799fd3ef3c57430adc57a1db23dbab477c66e3f3727056cfb9bd50d24c`
  (33.659 byte). Salinan log bukti: `test/live/driver-failsafe-1.0.0-4.log`.
- **`TMW_XRAY` diabaikan bila UCI `xray_bin` terisi** — resolusi
  `tmw_xray_bin()` mengutamakan UCI. Tes F3 pertama "macet" karena
  wrapper tetap menjalankan `/usr/bin/xray` (sehat!) dan menunggu
  selamanya — bukan bug wrapper, tapi tes yang salah. Diperbaiki:
  override F3 lewat UCI `xray_bin`.
- **Pesan guard** awalnya hanya ke syslog (`logger`) sehingga tidak
  terlihat di chroot tanpa logd. Diperbaiki: helper `_log` di init
  script menulis ke syslog DAN `/var/log/tunnel-multiwan.log`
  (terverifikasi: kedua pesan penolakan muncul di file log).
- Cleanup F3 selalu menjalankan `nft delete table inet tmw/tmw-nat`
  meski tidak ada yang diterapkan — idempotent, bukan apply; yang
  dicek adalah tidak adanya `nft -f tmw.nft`.

### 10b. RAM diukur ulang (2026-12-07, Xray 25.1.30 feed, di chroot)

Config: `test/live/config-nogeo.json` (0 rule geo) vs
`test/live/config-geo.json` (4 rule geo), `.dat` Loyalsoldier di
`/usr/share/tmw/`, VmRSS dibaca dari host `/proc/<pid>/status`
(PID xray asli, bukan proses `chroot`).

| Kondisi | VmRSS idle | VmRSS setelah trafik |
|---|---|---|
| Tanpa geodata | 26.840 kB (~26,2 MB) | 27.084 kB (~26,5 MB) |
| Geodata Loyalsoldier + 4 rule geo | 52.652 kB (~51,4 MB) | 52.884 kB (~51,6 MB) |

Selisih ~+26 MB — jauh di atas angka lama (+7 MB) yang tidak terulang.
Selisih tergantung file `.dat` (kategori `category-ads-all`
Loyalsoldier besar). Tambahan: file `.dat` bawaan feed xray-core
**tidak** memuat kode `ID` — `xray -test` config geo gagal
(`code not found in geoip.dat: ID`), jadi bukan pengganti
Loyalsoldier untuk config default.

### 10c. Yang TIDAK bisa dibuktikan di VM (tetap)

- nft/TPROXY kernel di router asli (di VM `nft` di-stub; ruleset hanya
  lolos review + isi file).
- Procd-driven start (di chroot gagal di panggilan ubus ke procd).
- Multi-WAN/VLESS live, DoH live, UDP end-to-end.
- Penyebab "router tidak menjawab ARP" di router asli — audit kode
  (lihat README §Diagnostik) tidak menemukan mekanisme di paket ini;
  perlu diagnosis via failsafe/konsol di router.
