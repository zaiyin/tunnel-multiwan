# Tunnel MultiWAN v1 — Design

Aplikasi tunnel generik ala PassWall2 untuk OpenWrt x86-64. Manajer tunnel saja.
BUKAN alat bypass pembatasan ISP; TIDAK ada fitur bug-domain / onering dalam bentuk apa pun.

## Stack (diputuskan 2026-12-07)
- Core: **Xray-core stock resmi** (XTLS/Xray-core GitHub releases, TANPA modifikasi).
  Sejak split 1.0.0-2 binary TIDAK lagi dibundel: dipakai binary sistem dari
  paket feed `xray-core` (`/usr/bin/xray`). Semua pemanggil resolve path lewat
  `tmw_xray_bin()` (tmw-lib.sh) dengan urutan: UCI `global.xray_bin` -> env
  `TMW_XRAY` -> `/usr/bin/xray`; `xray_bin` bisa diubah di LuCI Settings.
  Terukur di VM (diukur ulang 2026-12-07, Xray 25.1.30 feed di container):
  ~27 MB RSS tanpa geodata (26,8 MB idle), ~53 MB dengan geodata
  Loyalsoldier + 4 rule geo aktif (52,7 MB idle) — selisih ~+26 MB.
  Angka lama (~32 MB / ~39 MB, +7 MB) tidak terulang; selisih sangat
  tergantung file `.dat` yang dipakai (kategori `category-ads-all`
  Loyalsoldier jauh lebih besar daripada `.dat` bawaan feed). File
  `.dat` bawaan feed xray-core tidak memuat kode negara `ID`
  (`xray -test` gagal: `code not found in geoip.dat: ID`).
  PERHATIAN: feed 24.10 menyediakan xray-core **25.1.30**, yang TIDAK
  punya inbound `tunnel` — dipakai `dokodemo-door` + field
  `network:"tcp,udp"` (terverifikasi, lihat koreksi 16).
- TIDAK ada dashboard (MetaCubeXD/Zashboard/YACD dihapus dari spek — user: tidak apa-apa asal ringan).
- UI: LuCI (JS views, format OpenWrt 23.05/24.10), menu `Services → Tunnel MultiWAN`.
- Target: OpenWrt 24.10, x86-64, firewall4 (nftables), dnsmasq, uhttpd, rpcd.
- Generator config: shell + `jq` (DEPENDS: +jq).

## Layout package
```
tunnel-multiwan/
  Makefile                        # package OpenWrt standar (untuk build SDK)
  README.md
  DESIGN.md                       # file ini
  dl/                             # aset resmi terunduh (binary, rootfs tes) + MANIFEST.md
  files/                          # isi paket UTAMA (tanpa binary/geodata)
    etc/config/tunnel-multiwan    # UCI default
    etc/init.d/tunnel-multiwan    # start/stop/restart/reload + status
    etc/hotplug.d/iface/99-tunnel-multiwan   # setup ulang saat WAN ifup/ifdown
    usr/libexec/tunnel-multiwan/
      gen-config.sh               # UCI -> /var/etc/tunnel-multiwan/config.json (jq)
      setup-net.sh                # routing table + ip rule + nftables (TPROXY, blokir 53)
      tmw-run.sh                  # wrapper procd: Xray sehat dulu, baru terapkan jaringan; fail-safe
      uci-move.sh                 # geser urutan rule (naik/turun)
      tmw-status.sh               # JSON status untuk halaman LuCI Status
      tmw-lib.sh                  # helper bersama, termasuk tmw_xray_bin()
      update-geodata.sh           # unduh geodata (URL custom) + validasi
    usr/share/luci/menu.d/luci-app-tunnel-multiwan.json
    usr/share/rpcd/acl.d/tunnel-multiwan.json
    www/luci-static/resources/view/tunnel-multiwan/
      status.js  nodes.js  wan.js  rules.js  dns.js  settings.js
  scripts/
    build-ipk.sh                  # rakit DUA .ipk (utama + geodata) tanpa SDK
  test/
    rootfs/                       # OpenWrt x86-64 rootfs (chroot tes)
    README.md                     # catatan hasil tes
```
Paket kedua, `tunnel-multiwan-geodata` (geoip.dat + geosite.dat full
Loyalsoldier di `/usr/share/tmw/`), dirakit build-ipk.sh dari
`dl/xray/{geoip,geosite}-loyalsoldier.dat` (bukan dari files/); di Makefile
SDK dari `dl/xray/` yang sama. Sejak 1.0.0-3 paket geodata hanya
**Recommends** paket utama (bukan Depends) — paket utama bisa diinstall
dan jalan tanpa geodata (lihat koreksi 17).

## Skema UCI (/etc/config/tunnel-multiwan)
```
config global 'global'
  option enabled '0'              # DEFAULT OFF sejak 1.0.0-4: install tidak
                                  # mengaktifkan apa pun; user menyalakan manual
                                  # setelah mengisi node (LuCI Settings -> Aktif)
  option log_level 'warning'      # debug|info|warning|error|none
  # dns_port (5353) DIHAPUS sejak 1.0.0-11 — DNS LAN lewat
  # https-dns-proxy 127.0.0.1:5053/:5054 (tetap).
  option tproxy_port '12345'      # inbound dokodemo-door TPROXY
  option socks_port '1080'        # inbound socks 127.0.0.1 (untuk tes)
  option lan_iface 'br-lan'       # interface LAN yang di-TPROXY
  option geodata_dir '/usr/share/tmw'
  option geoip_path ''            # sejak 1.0.0-3: path custom geoip.dat
                                  # (tidak diset = <geodata_dir>/geoip.dat;
                                  # di config default hanya contoh komentar)
  option geosite_path ''          # sejak 1.0.0-3: path custom geosite.dat
  option geodata_url 'https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download'
                                  # sejak 1.0.0-3: base URL update geodata
                                  # (ganti untuk URL custom)
  option xray_bin '/usr/bin/xray' # binary Xray sistem (xray-core); kosong = default

config node 'n1'                  # section bernama, stabil untuk referensi
  option enabled '1'
  option name 'SG-VLESS-1'
  option protocol 'vless'         # vless|vmess|trojan|shadowsocks
  option address 'sg.example.com'
  option port '443'
  option uuid ''                  # vless/vmess
  option password ''              # trojan/shadowsocks
  option method ''                # shadowsocks method, misal aes-256-gcm
  option flow 'xtls-rprx-vision'  # vless, opsional (kosong = tanpa flow)
  option tls '1'                  # 1 = TLS, 0 = plain
  option sni ''                   # default = address
  option alpn ''                  # misal h2,http/1.1
  option transport 'tcp'          # tcp|ws|grpc|httpupgrade
  option ws_path ''               # ws / httpupgrade
  option ws_host ''
  option grpc_service ''          # grpc
  option alterid '0'              # vmess (legacy)
  # --- baru v1.0.0-8 (menu Node ala PassWall2; semua opsional, kosong =
  #     tidak dipakai — node lama tetap terbaca) ---
  option security 'auto'          # vmess: auto|aes-128-gcm|chacha20-poly1305
  # Xray 26 MENGHAPUS allowInsecure (config yang memuatnya ditolak
  # xray -test); penggantinya pin SHA256 + verifikasi berdasarkan nama:
  option pinned_peer_cert_sha256 ''  # tls: pin SHA256 (hex 64 kar, dipisah koma)
  option verify_peer_cert_by_name '' # tls: nama verifikasi (dipisah koma)
  option fingerprint 'chrome'     # tls: chrome|firefox|safari|ios|random|randomized
  option utls '1'                 # tls: 1 = fingerprint via uTLS
  option reality '0'              # tls: 1 = REALITY (ganti security tls)
  option reality_publicKey ''     # reality: public key server (base64)
  option reality_shortId ''       # reality: shortId hex
  option reality_spiderX ''       # reality: spiderX
  option ws_heartbeatPeriod ''    # ws: heartbeat detik (angka)
  option httpupgrade_host ''      # httpupgrade (fallback: ws_host)
  option httpupgrade_path ''      # httpupgrade (fallback: ws_path)
  option mux '0'                  # 1 = Mux aktif
  option mux_concurrency '8'      # mux
  option mux_xudpConcurrency '8'  # mux
  option mux_xudpProxyUDP443 'reject'  # mux: reject|allow|skip

config wan 'wan'                  # nama section = nama network interface logis
  option enabled '1'
  option interface 'wan'
  option device ''                # device fisik; auto dari ubus network.interface
  option mode 'dual'              # direct|vpn|dual
  option node 'n1'                # node untuk mode vpn/dual
  option in_lb '1'                # masuk pool load-balance
  option mark '16'                # fwmark desimal (16=0x10); kosong = auto 16,32,48...
  option table '100'              # routing table id; kosong = auto 100,101,102...

config rule 'r1'
  option enabled '1'
  option name 'Bank'
  option type 'domain'            # domain|geosite|geoip|ip|port|all
  list domain 'bca.co.id'
  list domain 'klikbca.com'
  option geosite 'category-ads-all'   # jika type=geosite
  option geoip 'private'              # jika type=geoip
  list ip '10.0.0.0/8'                # jika type=ip
  option port '443'                   # jika type=port
  option target 'wan-direct'          # wan-direct|wan-vpn|node|lb|block
  option wan 'wan2'                   # jika target wan-direct/wan-vpn
  option node 'n1'                    # jika target node

config dns 'dns'
  option enabled '1'
  option doh 'https://8.8.8.8/dns-query'
  option doh2 'https://1.1.1.1/dns-query'
  option block_port53 '1'             # blokir port 53 ke resolver luar
  option redirect_lan53 '1'           # redirect port 53 LAN -> DNS Xray
```

## Pemetaan ke config Xray (yang digenerate gen-config.sh)
- `log.loglevel` dari global.log_level.
- `dns`: servers = DoH (hostname, dipin di `hosts` ke IP agar tanpa bootstrap DNS),
  `queryStrategy: UseIPv4`. Modul DNS dipakai HANYA untuk resolusi internal Xray
  (nama node, target tunnel); query DoH-nya mengikuti routing rules (lewat tunnel).
  Xray 26 TIDAK punya inbound `dns` — DNS LAN TIDAK lewat modul ini (sejak
  1.0.0-11 DNS LAN lewat https-dns-proxy :5053/:5054, lihat tmw-lib.sh).
- `inbounds`:
  - (dihapus 1.0.0-11) `dns1`/`dns2` (dokodemo-door 5353/5354) + outbound
    `dns-out` (v1.0.0-10): gagal melayani query klien di router — diganti
    https-dns-proxy.
  - `tproxy-in`: protocol `tunnel` (nama baru dokodemo-door), port tproxy_port,
    settings followRedirect true, allowedNetwork tcp,udp,
    sniffing enabled + destOverride http,tls,quic,
    streamSettings.sockopt.tproxy = "tproxy".
  - `socks-in`: protocol `socks`, listen 127.0.0.1, port socks_port (untuk tes).
- `outbounds` (per WAN aktif):
  - `direct-<wan>`: protocol freedom, streamSettings.sockopt.mark = mark WAN.
    Hanya dibuat jika mode direct atau dual.
  - `proxy-<node>`: vless/vmess/trojan/shadowsocks sesuai node, dengan
    streamSettings.sockopt.mark = mark WAN pemiliknya (node dipakai oleh WAN itu).
    Hanya dibuat jika mode vpn atau dual dan node enabled.
  - `block`: protocol blackhole.
- `balancers`: `lb-pool`: selector = semua outbound pool (direct-<wan> dan
  proxy-<node> dari WAN dengan in_lb=1), strategy `{type: "roundRobin"}` →
  bagi rata ketat per koneksi (bergiliran). `random` TIDAK dipakai karena
  distribusinya hanya acak, tidak dijamin rata.
- `routing` (berurutan, first match wins):
  1. `{"type":"field","ip":["8.8.8.8/32","1.1.1.1/32"],"port":"443","outboundTag":"lb-pool"}`
     — query DoH lewat tunnel (IP disesuaikan dengan doh/doh2 yang dipakai).
  2. Aturan user sesuai urutan UCI: domain/geosite/geoip/ip/port → target:
     wan-direct → `direct-<wan>`; wan-vpn → `proxy-<node milik wan>`; node → `proxy-<node>`;
     lb → `lb-pool`; block → `block`.
  3. IP privat (`geoip:private`) → `direct-<wan pertama>` (bypass, tidak lewat tunnel).
  4. Final: `{"type":"field","network":"tcp,udp","balancerTag":"lb-pool"}`.
     Jika pool kosong: fallback ke direct WAN pertama, lalu node pertama.
- `policy` (opsional v1): lewati — statistik tidak dipakai v1.

## Jaringan (setup-net.sh + wrapper tmw-run.sh, sejak 1.0.0-4)
- Urutan start (init script `start_service`): guard `enabled=1` →
  guard node valid (`tmw_has_valid_node`) → gen-config → `xray -test` →
  procd menjalankan **wrapper** `tmw-run.sh` (bukan Xray langsung).
  Wrapper: start Xray → tunggu sehat (proses hidup + SOCKS
  127.0.0.1:1080 menjawab handshake SOCKS5, maks `TMW_HEALTH_TIMEOUT`
  15 dtk) → BARU `setup-net.sh up` + upstream dnsmasq → `wait` Xray →
  saat Xray mati (apa pun penyebabnya) cleanup otomatis
  (`setup-net.sh down` + hapus upstream) dan exit dengan status Xray.
  Trap TERM/INT (stop via procd) melakukan hal yang sama. Bila Xray
  tidak sehat, start dibatalkan dan jaringan TIDAK diubah sama sekali.
  `stop_service` juga membersihkan (belt-and-braces). Pesan guard
  ditulis ke syslog DAN `/var/log/tunnel-multiwan.log` (helper `_log`).
- Per WAN aktif: ambil device + gateway via ubus `network.interface.<nama> status`
  (atau `ip route`); `ip route add default via <gw> dev <dev> table <table>`;
  `ip rule add fwmark <mark> table <table> priority <1000+idx>`.
- nftables, DUA table `inet` (terpisah dari fw4, jadi tidak hilang saat `fw4 reload`):
  - `inet tmw` (type filter, hook prerouting priority -150):
    - `ip daddr {10/8,172.16/12,192.168/16} accept` (trafik lokal tidak di-proxy)
    - pengecualian SEBELUM TPROXY (sejak 1.0.0-4 — ruleset lama tidak
      punya ini, sehingga DHCP ikut ter-TPROXY dan klien LAN tidak dapat
      IP; lihat koreksi 18): DHCP `udp dport/sport {67,68}`, broadcast
      `ip daddr 255.255.255.255`, multicast `ip daddr 224.0.0.0/4` dan
      `ip6 daddr ff00::/8`, serta alamat IP LAN router sendiri
      (`ip daddr <lan-ip>` / `ip6 daddr <lan-ip6>`, dari `ip addr show
      dev <lan_iface>`).
    - lewati TPROXY untuk port https-dns-proxy (5053/5054) yang sudah di-redirect
    - `iifname <lan> meta l4proto {tcp, udp} tproxy ip to :<tproxy_port>` (+ ip6).
      TPROXY dibatasi `meta l4proto tcp/udp` — tanpa filter ini, ICMP/
      ICMPv6 (ping, ND) dan multicast ikut masuk tunnel dan hilang.
  - `inet tmw-nat` (type nat, hook prerouting priority -199) — khusus DNS:
    - `iifname <lan> udp dport 53` → redirect to :5053 (jika redirect_lan53=1)
      atau drop (jika block_port53=1 dan redirect=0); sama untuk tcp dport 53
      dan untuk IPv6.
  - `redirect` HANYA valid di chain nat — menaruhnya di chain filter membuat
    `nft -c -f` gagal dan service tidak bisa start (bug yang diperbaiki
    2026-12-07). Validasi dengan `nft -c -f` sebelum apply.
  - Chain nat WAJIB priority > -200 (kernel menolak -200). Dipakai -199:
    terendah yang valid, tetap sebelum filter -150 dan dstnat fw4 -100
    (diperbaiki 2026-12-09, v1.0.0-6).
  - Lookup device/gateway WAN (cara PassWall2): `setup-net.sh` dan
    `tmw-status.sh` TIDAK lagi memakai `network_get_device/gateway` dengan
    nama section UCI (`wan`), karena nama itu belum tentu sama dengan nama
    network interface di `/etc/config/network` (di router ini modem =
    `SKT`, `ifstatus wan` = "not found") sehingga lookup selalu kosong dan
    tabel routing per-WAN tidak pernah dibuat. Sebagai gantinya dipakai nama
    device dari field UCI `interface` (misal `wwan0`) dan gateway diambil
    dari tabel main (`ip route show dev <dev>`); lookup network lama tetap
    sebagai fallback bila field kosong (diperbaiki 2026-12-09, v1.0.0-7).
- dnsmasq: wrapper menambah `server=127.0.0.1#5053` dan
  `server=127.0.0.1#5054` (https-dns-proxy) ke `dhcp.@dnsmasq[0].server`
  (uci add_list) HANYA setelah Xray + https-dns-proxy sehat, hapus saat
  stop/cleanup, lalu `/etc/init.d/dnsmasq reload`.
  DNS LAN (sejak 1.0.0-11) → dnsmasq → https-dns-proxy 127.0.0.1:5053/:5054
  → DoH HTTPS via SOCKS Xray 1080 → tunnel VLESS. https-dns-proxy
  dikonfigurasi tmw tiap start (tmw_hdp_setup) dan dijalankan
  tmw-run.sh (tmw_hdp_start/stop); fail-safe: bila Xray mati, proxy
  dihentikan + upstream dnsmasq dihapus (DNS kembali direct).
- Hotplug iface: saat WAN ifup/ifdown, reload service — TAPI hanya bila
  service aktif dan jalan (cek `global.enabled=1` + pidfile hidup; sejak
  1.0.0-4). Sebelumnya reload jalan di tiap ifup/ifdown termasuk saat
  boot dan saat service OFF — pekerjaan tak perlu yang menunda interface
  naik bila netifd menunggu hotplug selesai. Reload berbarengan sudah
  diserialkan `procd_lock` di rc.common.

## Halaman LuCI (6 halaman, tanpa Dashboard)
- Status: status service (jalan/berhenti, versi xray, uptime), daftar WAN + mode,
  jumlah node/rules, status DNS (upstream DoH, blokir 53 aktif), tombol Start/Stop/Restart.
  Data via `fs.exec('/usr/libexec/tunnel-multiwan/tmw-status.sh')`.
- Node: GridSection nodes — tambah/edit/hapus, kolom nama/protokol/address/port/
  aktif; tombol import subscription (URL, fetch daftar node, tambah yang baru).
  Form bersyarat ala PassWall2 (sejak 1.0.0-8) — UUID hanya bila
  protokol VLESS/VMess, password hanya bila Trojan/Shadowsocks, field TLS
  (SNI Domain, ALPN, pinned cert, verify-by-name, fingerprint, uTLS,
  REALITY) hanya bila TLS aktif, field WS hanya bila transport WS, dst.
  `depends()` ganda = OR; `depends({a:.., b:..})` = AND (terverifikasi
  dari form.js LuCI master, 2026-12-09). Field baru v1.0.0-8: security +
  alterid (VMess), pinned_peer_cert_sha256, verify_peer_cert_by_name,
  fingerprint, utls, reality + publicKey/shortId/spiderX,
  ws_heartbeatPeriod, httpupgrade_host/path, mux + concurrency/
  xudpConcurrency/xudpProxyUDP443. "Allow Insecure" ala PassWall2 SENGAJA
  tidak diadopsi: Xray 26 menghapus allowInsecure (xray -test menolak
  config yang memuatnya); penggantinya pin SHA256 + verify-by-name di
  atas. Field PassWall2 lain yang SENGAJA tidak diadopsi: plugin
  Shadowsocks (Xray outbound SS tidak mendukung plugin),
  fragmentasi paket (Xray tidak punya; itu fitur sing-box), protokol baru
  (hysteria2/tuic/wireguard — di luar spek Xray-only), TCP header guise,
  gRPC multiMode, WS early-data, ECH.
  Guard validasi (v1.0.0-8, ditemukan saat tes chroot Xray 26.11.9) —
  satu node cacat membuat SELURUH config ditolak xray -test, jadi
  gen-config.sh MELEWATI node cacat dengan peringatan, bukan membiarkan
  service gagal start: (1) VLESS/Trojan TANPA TLS ke alamat publik
  dilarang Xray 26 ("without TLS ... is prohibited unless the server
  address is a private IP or domain") — diizinkan hanya ke IP privat/
  loopback/link-local (10/8, 172.16/12, 192.168/16, 169.254/16, 127/8,
  ::1, fc00::/7, fe80::/10) atau `localhost`; VMess/SS tanpa TLS tidak
  kena larangan ini. (2) Method SS 2022-blake3 butuh kunci base64
  panjang persis (16 byte aes-128, 32 byte aes-256/chacha20) — kunci
  tidak valid ditolak Xray 26 ("invalid key: bad key"). (3) REALITY
  tanpa publicKey ditolak Xray 26 ("empty password") — node dilewati
  dengan peringatan (bukan gagal start).
  Import subscription membaca fingerprint/REALITY (1.0.0-9) — menutup
  kesenjangan 1.0.0-8: `import-sub.sh` kini parse `fp`, `security=reality`
  (→ tls=1 + reality=1), `pbk`, `sid`, `spiderX` dari link VLESS, dan
  `fp` dari Trojan/VMess. Sebelumnya node REALITY hasil import mendapat
  tls=0/reality=0 (VLESS polos → ditolak Xray 26 ke alamat publik, atau
  dilewati guard). Terverifikasi host 2026-12-09 dengan subscription
  asli user (`/tmp/sub1-20261209.txt`: 33 dari 40 link VLESS adalah
  REALITY): import 3 link uji — kedua kandidat REALITY + kandidat TLS —
  masuk dengan field benar (tls/reality/flow/sni/pbk/sid/fingerprint).
  DNS LAN lewat DoH HTTPS (1.0.0-10) — perbaikan akar masalah
  DNS_PROBE_POSSIBLE di router 2026-12-09: inbound dns1/dns2
  (dokodemo-door 5353/5354) sebelumnya meneruskan query mentah ke
  8.8.8.8:53/1.1.1.1:53 (plain DNS port 53) yang DIBLOKIR lewat tunnel
  (nslookup 5353+5354 timeout, sementara HTTPS/443 jalan — DoH Google
  /resolve via SOCKS mengembalikan jawaban). Sejak 1.0.0-10, gen-config
  menambah outbound `dns-out` (protocol `dns`) + rule routing paling atas
  (inboundTag dns1/dns2 → dns-out): query LAN di-resolve modul DNS Xray
  lewat DoH HTTPS (dns.google / cloudflare-dns.com, port 443, lewat
  tunnel via rule DoH). Inbound dokodemo-door tidak berubah (address/port
  tetap ada, diabaikan dns-out).
  DNS LAN via https-dns-proxy (1.0.0-11) — PENGGANTI 1.0.0-10. v1.0.0-10
  GAGAL di router asli 2026-12-09 18:43-18:50 WIB: config aktif (dns-out
  + rule dns1/dns2), log menunjukkan query "accepted [dns1 -> dns-out]",
  TAPI dns_test tetap resolve_ok=false; modul DNS hanya mengeluarkan SATU
  request DoH (internal/bootstrap, tag xray.system, sesaat setelah
  restart) dan TIDAK ADA DoH untuk query klien berikutnya, tanpa error
  apa pun. Di VM mekanisme yang sama TERBUKTI jalan (5 eksperimen:
  dokodemo-door -> dns-out selalu me-trigger DoH tiap query), jadi
  penyebabnya spesifik-router dan tidak bisa direproduksi dari VM.
  Sumber Xray 26.11.9 (proxy/dns/dns.go) menunjukkan jalur dns-out punya
  mode gagal DIAM: parse query gagal -> drop tanpa log; LookupIP gagal
  (bukan ErrEmptyResponse) -> tidak ada jawaban tanpa error; semua error
  DNS di level Info (tak terlihat di loglevel warning). Kesimpulan:
  dns-out untuk query klien tidak layak dipertahankan — diganti, bukan
  di-tweak. Mekanisme baru: https-dns-proxy (paket OpenWrt resmi,
  dependensi paket ini, tersedia di feed 25.12.6 x86_64 versi
  2026.05.06-r1) mendengarkan 127.0.0.1:5053 (doh) + :5054 (doh2),
  menerjemahkan DNS -> DoH, dan DoH-nya dilewatkan SOCKS Xray
  127.0.0.1:1080 (UCI proxy_server -> flag binary "-t
  socks5://127.0.0.1:1080", terverifikasi dari init script paket) ->
  tunnel VLESS. Transport ini TERBUKTI di router (SOCKS ke api.ipify.org
  = IP server VLESS 38.145.220.193; Google /resolve via SOCKS menjawab).
  tmw menulis /etc/config/https-dns-proxy tiap start (tmw_hdp_setup di
  tmw-lib.sh; global di `config main 'config'`: proxy_server socks5,
  force_dns 0, notrack_dns 0, dnsmasq_config_update '' (tmw yang mengatur
  dnsmasq), heartbeat off, force_ip_family ipv4; TEPAT 2 section instance
  dari dns.doh/dns.doh2 + bootstrap IP yang sama dengan doh_map
  gen-config.sh; tmw_hdp_setup memverifikasi hitungan section setelah
  menulis). tmw-run.sh: setelah Xray sehat + nft, tmw_hdp_start
  (bersihkan proses https-dns-proxy lama dulu, tunggu 5053/5054 menjawab,
  maks 15 dtk; gagal -> batalkan start) lalu tmw_dnsmasq_add_upstream
  (5053/5054; del juga menghapus sisa 5353/5354 v1.0.0-10); cleanup/stop
  menghentikan https-dns-proxy. gen-config.sh: dns-out + inbound
  dns1/dns2 + rule 0 DIHAPUS; objek "dns" TETAP ADA hanya untuk resolusi
  INTERNAL Xray (terbukti jalan). setup-net.sh: redirect/bypass DNS ke
  5053/5054. dns_test: cek 5053. Opsi UCI dns_port (5353) + field
  LuCI-nya dihapus. Batasan: BINARY https-dns-proxy tidak dijalankan di
  VM ini (tidak diekstrak/dijalankan); init script + config default
  paket 2026.05.06-r1 DIBACA sebagai teks dari .apk resmi
  downloads.openwrt.org saat 1.0.0-12 (itu yang membuktikan semantik
  section di atas). Bukti mekanisme lain: transport SOCKS/DoH yang
  terbukti di router. Verifikasi akhir tetap di router asli (dns_test
  resolve_ok=true + browsing HP).
  Port conflict 5053 (1.0.0-12) — PENGGANTI config https-dns-proxy
  1.0.0-11. v1.0.0-11 GAGAL di router asli 2026-12-09 19:28-19:42 WIB:
  install OK (r11 + https-dns-proxy terinstall), nft_ok + dnsmasq_ok
  true, TAPI dns_test tetap resolve_ok=false; logread berulang
  "Error binding on 127.0.0.1:5053 UDP: Address in use (98)", status
  https-dns-proxy "running (2/3)", tmw-run.sh "ERROR: https-dns-proxy
  tidak sehat dalam 15 dtk - membatalkan start" + fail-safe; kill semua
  proses + restart TIDAK menyembuhkan (konflik berulang). Akar masalah
  (TERVERIFIKASI dari init script + config default paket
  https-dns-proxy 2026.05.06-r1, dibaca sebagai teks dari .apk resmi):
  (1) init script menjalankan SATU instance per section
  `config https-dns-proxy` (config_foreach start_instance) dan
  listen_port default = counter otomatis mulai 5053; tmw v11 menulis
  TIGA section bertipe itu — section "global" (tanpa listen_port /
  resolver_url) merebut 5053 duluan, instance Google (5053) gagal bind;
  (2) SEMUA opsi global hanya dibaca dari section bernama 'config'
  (`config main 'config'`; load_package_config: config_get ... 'config'
  ...) — tmw v11 tidak menulis section itu, jadi global jatuh ke
  default paket: proxy_server KOSONG (instance Cloudflare :5054 DoH
  langsung tanpa SOCKS/tunnel), force_dns=1, notrack_dns=1,
  dnsmasq_config_update='*', heartbeat default. Perbaikan 1.0.0-12:
  global HANYA di `config main 'config'` + TEPAT 2 section instance
  (5053 Google, 5054 Cloudflare), persis layout config default paket;
  tmw_hdp_setup memverifikasi hitungan section; tmw_hdp_start/stop
  membunuh proses https-dns-proxy lama dulu (stop via init + killall,
  tunggu port bebas maks ~5 dtk) supaya instance config default yang
  start saat boot/install tidak bisa menahan port.
  Perintah `dns-test` (1.0.0-10) — EXTRA_COMMANDS berisi `dns_test` tapi
  help menampilkan `dns-test`; rc.common mencocokkan EXTRA_COMMANDS
  secara harfiah dan memanggil `$action` harfiah sebagai nama fungsi
  (nama fungsi tidak boleh berisi strip), jadi `dns-test` selalu
  menampilkan Syntax help. Perbaikan: init script menormalisasi
  `[ "$action" = "dns-test" ] && action="dns_test"` SEBELUM dispatch
  (init script di-source rc.common sebelum dispatch), jadi `dns-test`
  dan `dns_test` sama-sama jalan. EXTRA_COMMANDS="dns-test" saja TIDAK
  cukup (list_contains lolos tapi pemanggilan fungsi gagal exit 127) —
  terverifikasi di dash + simulasi dispatch rc.common 25.12.6.
  Auto-assign import (1.0.0-10) — `import-sub.sh` mengaitkan node
  pertama yang baru ditambahkan ke WAN yang referensi node-nya kosong
  atau menunjuk section yang tidak ada (WAN yang sudah menunjuk node
  valid TIDAK diubah); memperbaiki kegagalan 2026-12-09 (WAN 'n1' vs
  node 'node1', outbound VPN tidak terbentuk). Log ke stderr.
- WAN & Load Balance: GridSection wans — interface, mode (direct/vpn/dual), node,
  masuk pool LB (checkbox); bagian pool: daftar WAN di pool + keterangan bagi rata.
- Rules: GridSection rules — nama, tipe match, target; tombol Naik/Turun (panggil
  uci-move.sh), tambah/edit/hapus. Urutan di UCI = urutan evaluasi.
- DNS: form dns — upstream DoH 1 & 2, toggle blokir 53, toggle redirect LAN 53,
  tombol "Periksa DNS" (jalankan tes: aturan nft ada, upstream dnsmasq =
  https-dns-proxy, resolusi contoh via 127.0.0.1#5053, tampilkan resolver
  yang terdeteksi).
- Settings & Log: global (enabled, log level, port-port), tombol Apply;
  log viewer (tail /var/log/tunnel-multiwan.log + logread).
- Menu: `/usr/share/luci/menu.d/luci-app-tunnel-multiwan.json`,
  views di `www/luci-static/resources/view/tunnel-multiwan/*.js`.
  Referensi format: repo PassWall2 (xiaorouji/openwrt-passwall2) — baca sebagai
  referensi format menu/view, JANGAN salin kode PassWall.

## Build .ipk (scripts/build-ipk.sh)
- Rakit manual tanpa SDK, dua paket terpisah (sejak 1.0.0-2):
  - `tunnel-multiwan_1.0.0-4_x86_64.ipk` (33.659 byte, sha256
    `753e0d79…d50d24c`): seluruh files/ saja.
    Control: Package tunnel-multiwan, Version 1.0.0-4, Architecture x86_64,
    Depends (termasuk `xray-core`), **Recommends: tunnel-multiwan-geodata**
    (sejak 1.0.0-3, bukan Depends); + postinst/prerm, conffiles
    `/etc/config/tunnel-multiwan`. Build script MEMVERIFIKASI keras bahwa
    stage utama tidak berisi binary/geodata. Postinst sejak 1.0.0-4
    TIDAK lagi me-`enable` service (default OFF) dan hanya me-`reload`
    rpcd/uhttpd (SIGHUP, bukan restart).
  - `tunnel-multiwan-geodata_1.0.0-1_x86_64.ipk` (7.315.297 byte):
    geoip.dat + geosite.dat full Loyalsoldier (hash diverifikasi terhadap
    `.sha256sum` resmi di dl/xray/) di `/usr/share/tmw/`; tanpa postinst.
  - Dibanding paket lama 1.0.0-1 (21.091.298 byte, Xray 26.11.9 + geodata
    terbundel): total baru ~7,0 MB.
- Makefile tetap disediakan untuk build via OpenWrt SDK (dua stanza
  BuildPackage; geodata diambil dari dl/xray/).

## Format .ipk: tar vs ar (status uji 2026-12-07 — TERBUKTI)
- Format yang dipakai saat ini: tar gzip berisi `./debian-binary`,
  `./data.tar.gz`, `./control.tar.gz`. Format ini TERBUKTI diterima opkg
  24.10 (install bersih 1.0.0-1, exit 0, sesi sebelumnya; dan install
  bersih 1.0.0-2 + geodata, exit 0, sesi ini).
- Klaim lama di build-ipk.sh (opkg 24.10 menolak format ar standar dengan
  "Malformed package file") kini TERBUKTI BENAR: uji empiris 2026-12-07 —
  `opkg install tunnel-multiwan-geodata_1.0.0-1_x86_64-ar.ipk` (ar valid,
  `ar t` + `file` memastikan format) ditolak opkg 24.10 dengan
  `pkg_init_from_file: Malformed package file`, exit 255. Format tar
  DIPERTAHANKAN; jangan pindah ke ar.

## Rencana tes (VM ini — tanpa docker/qemu)
- Rootfs OpenWrt 24.10 x86-64 di test/rootfs, jalankan via `unshare -Urm` + chroot
  (user namespace, tanpa root). Network namespace terpisah untuk `ip rule` dsb.
- Tes: opkg install .ipk (atau ekstrak manual + postinst), `uci show`, jalankan
  gen-config.sh → validasi `xray -test -config` (binary sistem /usr/bin/xray),
  jalankan xray + cek socks/DNS, jalankan uhttpd+rpcd+luci di chroot → curl +
  screenshot halaman LuCI via Playwright dari host VM, validasi `nft -c -f`
  untuk ruleset.
- Yang TIDAK bisa dites di VM: multi-WAN dengan interface fisik beneran, node VLESS
  beneran, TPROXY kernel di hardware, DoH langsung (egress VM lewat proxy).
  Semua dicatat di test/README.md + README utama.

## Koreksi dari verifikasi 2026-12-07 (diuji langsung dengan binary Xray 26.11.9)

1. **Xray 26 TIDAK punya inbound `dns`** — `xray -test` menolak dengan
   `unknown config id: dns`, dan halaman dokumennya 404. DNS LAN TIDAK bisa
   masuk ke modul DNS Xray. Solusi v1: dua inbound `tunnel` (5353/5354) yang
   meneruskan query DNS mentah ke IP server DoH (port 53) lewat routing
   (lb-pool → tunnel VLESS). Query terenkripsi di dalam tunnel. Modul DNS Xray
   (DoH + `hosts` pinning) tetap dipakai untuk resolusi internal Xray.
   Mekanisme tunnel ini terverifikasi live (TCP echo lewat inbound tunnel).
   (Awalnya memakai protokol `tunnel`; sejak verifikasi split diganti
   `dokodemo-door` karena `tunnel` tidak ada di Xray 25.1.30 — lihat koreksi 16.)
   CATATAN 2026-12-09: jalur 5353/5354 (lalu dns-out v1.0.0-10) GAGAL
   melayani DNS LAN di router asli — sejak v1.0.0-11 DNS LAN lewat
   https-dns-proxy :5053/:5054 (lihat catatan v1.0.0-11 di atas).
2. **Balancer `roundRobin`** (bukan `random`): `random` hanya acak, tidak dijamin
   rata; `roundRobin` bergiliran per koneksi → bagi rata sesuai spek.
   Catatan: koneksi panjang (satu download besar) tetap di satu WAN.
3. **Routing rule geosite/geoip**: TIDAK ada field `geosite`/`geoip` terpisah.
   Yang benar: `domain: ["geosite:category-ads-all"]` dan `ip: ["geoip:us"]`.
   (Config dengan field terpisah ditolak: `this rule has no effective fields`.)
4. **Inbound TPROXY = protocol `tunnel`** (nama baru dokodemo-door), settings
   `followRedirect: true` + `allowedNetwork: "tcp,udp"`; `sockopt.tproxy`
   HARUS eksplisit `"tproxy"` (kalau kosong, Xray diam-diam jadi `"redirect"`,
   hanya TCP). Terverifikasi `xray -test` OK.
5. **geoip.dat bundel Xray = lite** (hanya CN/IR/RU + PRIVATE). Paket ini
   mengirim **geoip.dat + geosite.dat full Loyalsoldier** (rilis 202612062204,
   hash terverifikasi) agar rule `geoip:`/`geosite:` apa pun jalan.
   Terverifikasi: `geoip:us` gagal dengan file lite, lolos dengan file full.
6. **Tidak ada `category-bank` generik** di geosite — hanya per negara
   (cn/ir/jp/mm/ru). Bank Indonesia tidak tercakup → rule bank memakai
   daftar domain custom (lihat config default).
7. **DNS LAN = plain DNS di dalam tunnel terenkripsi** (bukan DoH end-to-end
   untuk query LAN). Ini memenuhi inti spek ("DNS jangan sampai bocor":
   ISP hanya melihat trafik tunnel). DoH dipakai untuk resolusi internal Xray.
   Follow-up v1.1: DoH penuh untuk query LAN (mis. https-dns-proxy lewat
   SOCKS Xray) bila user meminta.
8. **TPROXY butuh mark + rute lokal**: paket LAN di-mark 0x1 sebelum
   `tproxy`, plus `ip rule fwmark 1 table 99` + `ip route add local
   0.0.0.0/0 dev lo table 99` (setup-net.sh). Tanpa ini, paket tidak
   sampai ke socket lokal Xray.
9. **Geo file dibaca dari asset directory, bukan dari path config** —
   `geosite:`/`geoip:` dicari di direktori aset Xray (env
   `XRAY_LOCATION_ASSET`, lalu direktori binary, lalu CWD). Init script
   WAJIB men-set `XRAY_LOCATION_ASSET=<geodata_dir>` (default
   `/usr/share/tmw`, dibaca dari UCI `global.geodata_dir`) saat `-test`
   maupun saat jalan via procd; tanpa itu `xray -test` gagal
   `failed to open geosite.dat` di router (binary di /usr/bin, tidak ada
   geo file di sana). Jalan pintas `ext:/path/absolut/file.dat:tag`
   DITOLAK Xray 26: `asset path must stay in asset directory` — jangan
   dipakai. (Di host, `-test` tanpa env lolos karena direktori binary
   kebetulan berisi geosite.dat bundel; jangan terkecoh.)
10. **Rule geodata + port (tambahan spek 2026-12-07)** — halaman Rules:
    geosite/geoip sebagai ListValue + field custom (geosite: category-ads-all,
    google, …; geoip: private, id, sg, …); port tujuan tanpa `datatype: 'port'`
    (agar range `27015-27030` dan daftar `80,443` lolos validasi LuCI);
    `source_port` + `network` (all/tcp/udp) digabung ke setiap matcher rule
    oleh gen-config.sh. Geodata full Loyalsoldier dibundel; update lewat
    Settings → `update-geodata.sh` (unduh rilis latest + verifikasi SHA-256,
    backup file lama, reload service bila jalan). Terverifikasi live di VM:
    geosite ads → block, geoip private → block, geoip id → direct-wan,
    port range → direct-wan (lihat `test/README.md`).
11. **Bug `update-geodata.sh` (dash)**: `local name="$1" url="$URL_BASE/$name"`
    — dalam satu statement `local`, `$name` masih kosong saat diekspansi,
    sehingga URL unduhan kosong dan wget gagal instan tanpa pesan. Perbaiki
    dengan memecah jadi statement `local` terpisah per variabel. Pola yang
    sama dicek di semua script lain — hanya tempat ini yang bermasalah.
12. **`ui.prompt` TIDAK ADA di LuCI 24.10** (grep 0 di `ui.js`) — tombol impor
    subscription di nodes.js yang memakainya akan throw saat runtime. Diganti
    `ui.showModal` + input teks + tombol Batal/Import (pola stock
    `system/flash.js`).
13. **Tombol `form.Button` di GridSection butuh `editable = true`** — tanpa itu
    `CBIGridSection.renderChildren` (form.js) hanya me-render nilai teks
    ("none" untuk nilai null). Ini membuat tombol Naik/Turun Rules tidak tampil
    sampai diperbaiki; setelah diperbaiki, klik Naik terbukti mengubah urutan
    UCI lewat LuCI asli (lihat `test/README.md` §3).
14. **RAM geodata diukur ulang (2026-12-07)**: tanpa geodata 26,8 MB RSS
    idle / 27,1 MB setelah trafik; dengan geodata Loyalsoldier + 4 rule
    geo 52,7 MB idle / 52,9 MB setelah trafik (delta ~+26 MB; Xray
    25.1.30 feed di container). Angka lama (~32 MB / ~39 MB, +7 MB)
    tidak terulang — selisih sangat tergantung file `.dat` (kategori
    `category-ads-all` Loyalsoldier besar). File `.dat` bawaan feed
    xray-core tidak memuat kode `ID` (`xray -test` gagal).
15. **Split paket 1.0.0-2 (2026-12-07)** — binary Xray keluar dari paket utama
    (pakai Xray sistem `/usr/bin/xray` dari feed `xray-core`), geodata jadi
    paket sendiri `tunnel-multiwan-geodata`. Resolver tunggal `tmw_xray_bin()`
    (UCI `global.xray_bin` -> env `TMW_XRAY` -> `/usr/bin/xray`) dipakai init
    script (start + `test`, plus cek `-x` dengan pesan jelas bila binary
    tidak ada), `tmw-status.sh`, dan `update-geodata.sh`; `gen-config.sh`
    terverifikasi tidak memanggil binary sama sekali (hanya komentar
    `XRAY_LOCATION_ASSET`). `update-geodata.sh` tidak berubah perilaku
    (unduh ke `global.geodata_dir`, default `/usr/share/tmw/`); variabel
    `XRAY_BIN`-nya hanya diperbaiki default-nya (belum dipakai untuk
    validasi). Upgrade dari 1.0.0-1: opkg menghapus file lama yang tidak ada
    di paket baru (`/usr/bin/tmw-xray` ikut terhapus saat upgrade; geodata
    lama digantikan paket geodata). Verifikasi container + uji format ar
    SELESAI 2026-12-07 (lihat koreksi 16).
16. **Verifikasi split + dua bug (2026-12-07, setelah persetujuan user)** —
    install bersih xray-core feed 25.1.30 + kedua .ipk di rootfs 24.10.8
    segar; service jalan dengan cmdline `/usr/bin/xray`; rule geosite/geoip/
    port terbukti di access log Xray 25.1.30; simpan LuCI (klik Naik)
    mengubah UCI. Uji format ar: opkg 24.10 MENOLAK ar (`Malformed package
    file`, exit 255) — klaim lama kini TERBUKTI, format tar dipertahankan.
    Bug 1: config memakai inbound `tunnel` yang TIDAK ada di 25.1.30
    (`unknown config id: tunnel`) — diganti `dokodemo-door` + field
    `network:"tcp,udp"` (bukan `allowedNetwork`, yang diabaikan
    dokodemo-door; dicek di sumber Xray v25.1.30 `infra/conf/dokodemo.go`);
    `-test` OK di 25.1.30 DAN 26.11.9; forwarding TCP lewat dokodemo-door
    terverifikasi live di 25.1.30. Bug 2: perintah `test` init script
    memakai `mktemp /tmp/tmw-test.XXXXXX.json` — ditolak busybox mktemp
    (`Invalid argument`); file tanpa ekstensi ditolak xray (`Failed to get
    format`) — diperbaiki: mktemp polos + sufiks `.json`. .ipk utama
    hasil rebuild: sha256 `913b7d72…408272` (26.788 byte).
17. **Geodata opsional + geodata luar (1.0.0-3, 2026-12-07)** — pemicu:
    user install paket utama saja di router asli dan opkg GAGAL karena
    Depends geodata tidak terpenuhi dari file lokal. Perbaikan: geodata
    pindah Depends → Recommends; `gen-config.sh` melewati rule geoip/
    geosite bila file tidak ditemukan (peringatan jelas di log, bukan
    gagal start); rule non-geo tetap jalan; config hasil generate lolos
    `xray -test` di kedua kondisi. Opsi UCI baru `global.geoip_path` /
    `global.geosite_path` (path custom, default `<geodata_dir>/geoip.dat`
    / `geosite.dat`) + `global.geodata_url` (base URL update, default
    Loyalsoldier) + field LuCI di Settings; `update-geodata.sh` memakai
    pengaturan ini (validasi ukuran ≥1 KB + sha256 bila tersedia, tidak
    menimpa file lama bila unduhan rusak). `tmw_geo_path` /
    `tmw_geo_ok` / `tmw_geo_asset_dir` di tmw-lib.sh; Xray menolak path
    absolut `ext:` di luar direktori aset, jadi satu direktori aset
    dipakai (geoip menang bila beda). Terverifikasi di container:
    install utama saja exit 0; rule geo dilewati; path luar jalan;
    update dari HTTP lokal hash cocok. Lihat README + test/README §9.
18. **Fail-safe + default OFF (1.0.0-4, 2026-12-07)** — pemicu: setelah
    install + reboot, router tidak bisa dikonek sama sekali. Analisis
    parent terkonfirmasi di kode: (1) postinst me-`enable` + default
    `enabled '1'` → auto-start tiap boot; (2) `start_service` lama
    menerapkan setup-net (TPROXY semua trafik LAN ke Xray) + upstream
    dnsmasq ke Xray SEBELUM Xray jalan; (3) bila Xray mati, nft +
    upstream tetap ada (hanya `stop_service` yang membersihkan; procd
    tidak memanggilnya saat crash) dan respawn procd `3600 5 5`
    berhenti setelah 5 crash → DNS mati + trafik ter-blackhole.
    Temuan tambahan dari audit: ruleset lama **tanpa pengecualian DHCP**
    — `iifname br-lan … tproxy` cocok untuk SEMUA paket LAN termasuk
    DHCP UDP 67/68 ke 255.255.255.255 (tidak tercakup pengecualian
    destinasi privat), ICMP/ICMPv6 (tanpa filter `l4proto` — ping/ND
    rusak), dan multicast (mDNS/SSDP rusak). DHCP yang di-TPROXY ke
    dokodemo-door Xray dibuang → klien LAN tidak dapat IP setelah reboot
    → "tidak bisa konek sama sekali" meski Xray sehat. Perbaikan:
    default `enabled '0'` + postinst tanpa `enable`; guard node valid;
    wrapper `tmw-run.sh` (sehat dulu, baru terapkan jaringan; cleanup
    otomatis saat Xray mati / TERM); pengecualian nft DHCP/broadcast/
    multicast/IP-LAN + TPROXY hanya tcp/udp; hotplug hanya reload bila
    service aktif dan jalan; pesan guard ke syslog + file log.
    **Audit boot-macet (START=99) + "tidak menjawab ARP"**: jalur boot
    (`start_service` → gen-config → `xray -test` → setup-net → dnsmasq
    reload → procd) tidak mengandung perintah yang menunggu jaringan,
    loop tanpa batas, unduhan luar, atau menunggu input; satu-satunya
    penundaan berbatas adalah panggilan ubus (timeout ~30 dtk) bila
    netifd/procd sudah macet. Tidak ada perintah `ip link`/`ifconfig`/
    `wifi`/`bridge`/MTU/route-default/reboot di paket; tabel nft `inet`
    tidak pernah melihat paket ARP (layer 2); IP router 10.0.0.1
    tercakup pengecualian destinasi privat. Jadi paket ini **tidak
    punya mekanisme** untuk mematikan ARP atau menurunkan br-lan/WiFi;
    gejala "tidak ada balasan ARP sama sekali" tidak dapat dijelaskan
    oleh perubahan jaringan paket ini dan mengarah ke masalah sistem
    (boot tidak selesai / interface turun / ubusd yang sudah macet
    sebelum insiden) — perlu diagnosis via failsafe/konsol. Catatan:
    upgrade ke 1.0.0-4 TIDAK menonaktifkan service yang sudah
    ter-`enable` di 1.0.0-2 (conffile + symlink milik user dipertahankan)
    — matikan manual bila perlu (lihat README Recovery darurat).
19. **Audit ubus (2026-12-07)** — pemicu: seluruh LuCI error
    `Unable to establish ubus connection` (util.lua:645); fakta router:
    ubusd JALAN (PID 1461) tapi `/var/run/ubus.sock` HILANG;
    `/etc/init.d/ubusd` TIDAK ADA (normal — ubusd dijalankan procd).
    Audit grep seluruh paket: tidak ada yang menyentuh `/var/run/
    ubus.sock`, `ubusd`, atau menghapus socket; satu-satunya referensi
    `/var/run` adalah pidfile service sendiri; tidak ada `ubus call`
    di kode kita (hanya pustaka sistem `network.sh` +
    rc.common/procd); tidak ada `kill`/`pkill` kecuali `kill -0`;
    ACL rpcd + menu JSON valid. Postinst hanya me-`reload` rpcd/uhttpd
    (SIGHUP). Kesimpulan: socket hilang padahal ubusd jalan adalah
    kondisi sistem di router itu (ubusd macet / socket terhapus pihak
    lain), **bukan** disebabkan paket ini. Verifikasi container:
    setelah install, ubusd/rpcd/uhttpd tetap jalan dengan PID yang
    sama, `ubus list` jalan, LuCI HTTP 200. Recovery yang benar:
    `kill <PID ubusd>` agar procd respawn, atau reboot.
20. **Bug `sleep 0.5` di wrapper + hotplug (2026-12-07)** — busybox
    OpenWrt menolak pecahan: `sleep: invalid number '0.5'` (exit 1).
    Dampak: loop `kill_wait`/trap tanpa jeda (KILL hampir langsung
    setelah TERM) dan loop health tanpa jeda (timeout jadi ~2× lipat).
    Diperbaiki: `sleep 1` bulat + loop health berbasis waktu
    (`date +%s`). Terverifikasi di container (wrapper sehat, F1/F2/F3
    lulus). Hotplug: cek `enabled=1` + pidfile hidup sebelum reload.
