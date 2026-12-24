# Pengaman tes Tunnel MultiWAN

Tunnel tetap mati sampai semua langkah ini siap. Jangan start tunnel
dari LuCI lewat Muse: akses Muse lewat Chrome di PC archlinux, dan
internet PC lewat router. Kalau node gagal meneruskan trafik, Muse
ikut putus.

## Fakta config live (cek 2026-12-20)

- PC: hostname `archlinux`, IP 10.0.0.119, pool DHCP 10.0.0.100-249.
- Tidak ada field bypass per-klien / IP sumber di UI Tunnel MultiWAN
  (Rules, Settings, WAN, DNS). Rule "IP" adalah IP tujuan, jadi rule
  bypass khusus PC tidak bisa dibuat dari UI.
- "Aktif" global Tunnel MultiWAN mati. Service Berhenti.

## Urutan tes yang aman (nanti, saat Matsumoto siap di depan PC)

1. Tes config tanpa menjalankan tunnel, dari SSH lokal:

       /etc/init.d/tunnel-multiwan test

   Lanjut hanya bila hasilnya `OK: config valid`.

2. Pasang script rollback di router (sekali saja, dari SSH lokal,
   isi file tmw-rollback.sh di folder ini):

       cat > /root/tmw-rollback.sh <<'EOF'
       (isi tmw-rollback.sh)
       EOF
       chmod +x /root/tmw-rollback.sh

3. Arm dead-man switch 3 menit SEBELUM start:

       nohup /root/tmw-rollback.sh 180 >/tmp/tmw-rollback.log 2>&1 &
       echo $! > /tmp/tmw-rollback.pid

4. Baru nyalakan tunnel:

       uci set tunnel-multiwan.global.enabled=1
       uci commit tunnel-multiwan
       /etc/init.d/tunnel-multiwan start

5. Tes dari perangkat lain dulu (HP), bukan PC. Cek browsing + DNS.
   PC archlinux dipakai untuk memantau LuCI/SSH lokal saja.

6. Bila berhasil dan koneksi stabil, batalkan rollback sebelum habis:

       kill "$(cat /tmp/tmw-rollback.pid)"

   Bila gagal / koneksi putus: jangan panik, tunggu timer habis.
   Tunnel dimatikan otomatis, global.enabled=0, jaringan direct lagi.

## Catatan

- Akses LuCI/SSH ke 10.0.0.1 secara desain dikecualikan dari tangkapan
  tunnel (bypass IP privat + IP LAN router), jadi kontrol lokal harusnya
  tetap bisa. Yang berisiko putus adalah internet PC, bukan LAN lokal.
- Fail-safe aplikasi hanya membuktikan proses Xray + DNS proxy sehat,
  bukan node benar-benar meneruskan trafik umum. Dead-man switch tetap
  wajib untuk tes pertama.
