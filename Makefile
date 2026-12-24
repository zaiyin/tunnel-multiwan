# Tunnel MultiWAN — OpenWrt package Makefile (untuk build via OpenWrt SDK)
#
# Build .ipk yang direkomendasikan: jalankan scripts/build-ipk.sh (merakit .ipk
# langsung dari files/ + aset resmi di dl/, tanpa SDK).
#
# Split sejak 1.0.0-2: binary Xray TIDAK lagi dibundel — paket utama depend ke
# paket feed xray-core (binary sistem /usr/bin/xray), dan geodata dibundel
# terpisah sebagai paket tunnel-multiwan-geodata (geoip.dat + geosite.dat
# Loyalsoldier di /usr/share/tmw/).
#
# Untuk build via SDK, aset geodata harus ada dulu di dl/xray/:
#   dl/xray/geoip-loyalsoldier.dat  -> /usr/share/tmw/geoip.dat
#   dl/xray/geosite-loyalsoldier.dat -> /usr/share/tmw/geosite.dat
# (unduh rilis terbaru Loyalsoldier/v2ray-rules-dat, verifikasi .sha256sum).
#
include $(TOPDIR)/rules.mk

PKG_NAME:=tunnel-multiwan
PKG_VERSION:=1.0.0
PKG_RELEASE:=37
PKG_LICENSE:=GPL-3.0
PKG_MAINTAINER:=Muse <muse@local>

PKG_ARCH:=x86_64

include $(INCLUDE_DIR)/package.mk

define Package/tunnel-multiwan
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Tunnel MultiWAN (manajer tunnel multi-WAN berbasis Xray)
  URL:=https://github.com/XTLS/Xray-core
  # Geodata OPSIONAL sejak 1.0.0-3: bukan Depends lagi — paket utama bisa
  # diinstall dan jalan tanpa tunnel-multiwan-geodata (rule geosite/geoip
  # dilewati dengan peringatan). build-ipk.sh menulis
  # "Recommends: tunnel-multiwan-geodata" ke control .ipk; di Makefile SDK
  # ini tidak ada variabel RECOMMENDS standar, jadi dicatat di sini saja.
  # https-dns-proxy (sejak 1.0.0-11): DNS LAN via DoH lewat SOCKS Xray.
  DEPENDS:=+luci-base +uhttpd +rpcd +jq +ip-full +nftables +ca-bundle +kmod-nft-tproxy +dnsmasq +wget-ssl +xray-core +https-dns-proxy
endef

define Package/tunnel-multiwan/description
  Manajer tunnel multi-WAN ala PassWall2 berbasis Xray-core (stock resmi):
  node VLESS/VMess/Trojan/Shadowsocks, load-balance bagi-rata (round-robin)
  antar WAN (direct + VPN), rules berurutan, DNS anti-bocor lewat tunnel,
  UI LuCI. Tanpa dashboard (sengaja ringan). Binary Xray dipakai dari paket
  sistem xray-core (/usr/bin/xray); geodata OPSIONAL dari paket
  tunnel-multiwan-geodata (/usr/share/tmw/) atau path/URL custom di Settings.
endef

define Package/tunnel-multiwan-geodata
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Tunnel MultiWAN geodata (Loyalsoldier geoip/geosite full)
  URL:=https://github.com/Loyalsoldier/v2ray-rules-dat
  DEPENDS:=
endef

define Package/tunnel-multiwan-geodata/description
  Geodata full Loyalsoldier (geoip.dat + geosite.dat) untuk Tunnel MultiWAN,
  di /usr/share/tmw/. Dipakai rule geosite:/geoip: Xray.
endef

define Build/Compile
	# tidak ada kompilasi (aplikasi shell + LuCI JS; geodata file data)
endef

define Package/tunnel-multiwan/install
	$(CP) ./files/* $(1)/
endef

define Package/tunnel-multiwan-geodata/install
	$(INSTALL_DIR) $(1)/usr/share/tmw
	$(CP) ./dl/xray/geoip-loyalsoldier.dat $(1)/usr/share/tmw/geoip.dat
	$(CP) ./dl/xray/geosite-loyalsoldier.dat $(1)/usr/share/tmw/geosite.dat
endef

define Package/tunnel-multiwan/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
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
endef

define Package/tunnel-multiwan/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || /etc/init.d/tunnel-multiwan stop 2>/dev/null
exit 0
endef

$(eval $(call BuildPackage,tunnel-multiwan))
$(eval $(call BuildPackage,tunnel-multiwan-geodata))
