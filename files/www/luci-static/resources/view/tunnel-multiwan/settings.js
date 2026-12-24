'use strict';
'require view';
'require form';
'require fs';
'require ui';

return view.extend({
	load: function() {
		return this.fetchLog();
	},

	fetchLog: function() {
		return fs.exec('/usr/libexec/tunnel-multiwan/tmw-status.sh', []).then(function(res) {
			var out = (typeof res === 'string') ? res : (res.stdout || '');
			try {
				var st = JSON.parse(out);
				return (st.log_tail || []).join('\n');
			} catch (e) {
				return out || _('Gagal membaca log.');
			}
		}).catch(function(err) {
			return _('Gagal membaca log: ') + String((err && err.message) || err);
		});
	},

	render: function(logText) {
		var m, s, o;

		m = new form.Map('tunnel-multiwan', _('Settings & Log'),
			_('Pengaturan global Tunnel MultiWAN. Service default OFF — isi node dulu di halaman Node, ' +
			  'baru aktifkan di sini. Perubahan diterapkan dengan Save & Apply, ' +
			  'yang me-reload service.'));

		s = m.section(form.NamedSection, 'global', _('Pengaturan global'));

		o = s.option(form.Flag, 'enabled', _('Aktif'));
		o.default = '0';
		o.description = _('On/off service. Default OFF: nyalakan hanya setelah mengisi node di halaman Node. Posisi OFF berarti tidak ada perubahan nft/dnsmasq sama sekali; service juga menolak start bila belum ada node valid.');

		/* 1.0.0-35: health-check LB opsional. Default OFF: koneksi WAN
		   yang mati diabaikan (tetap di pool). ON: WAN mati dikeluarkan
		   dari pool dan dimasukkan lagi setelah stabil, dengan restart
		   service tiap perubahan status. */
		o = s.option(form.Flag, 'lb_healthcheck', _('Health-check load balance'));
		o.default = '0';
		o.description = _('OFF (default): koneksi WAN yang mati diabaikan, tetap ikut pool load balance. ON: WAN yang mati dikeluarkan dari pool dan dimasukkan lagi setelah stabil; tiap perubahan status me-restart service, jadi WAN yang putus-nyambung bisa membuat internet sering mati sesaat.');

		o = s.option(form.Flag, 'node_fallback', _('Node berganti otomatis bila mati'));
		o.default = '0';
		o.description = _('ON: Xray memprobe anggota pool dari dalam dan berpindah sendiri ke anggota hidup bila yang dipakai mati, tanpa restart service. Trafik tidak dibagi rata (dipilih yang hidup tercepat). OFF (default): round-robin bagi rata.');

		o = s.option(form.ListValue, 'log_level', _('Level log'));
		o.value('debug', 'debug');
		o.value('info', 'info');
		o.value('warning', 'warning');
		o.value('error', 'error');
		o.value('none', 'none');
		o.default = 'warning';

		/* v1.0.0-11: dns_port (Xray 5353) dihapus — DNS LAN lewat
		   https-dns-proxy 127.0.0.1:5053/:5054 (tetap). */

		/* v1.0.0-21: mode proxy REDIRECT (NAT), bukan TPROXY. Kunci UCI
		   tetap 'tproxy_port' (kompatibilitas config), hanya label yang
		   diganti. */
		o = s.option(form.Value, 'tproxy_port', _('Port Proxy (REDIRECT)'));
		o.datatype = 'port';
		o.default = '12345';
		o.description = _('Port lokal tempat trafik LAN di-redirect (NAT) ke Xray.');

		o = s.option(form.Value, 'socks_port', _('Port SOCKS'));
		o.datatype = 'port';
		o.default = '1080';
		o.description = _('SOCKS di 127.0.0.1, untuk tes.');

		o = s.option(form.Value, 'lan_iface', _('Interface LAN'));
		o.default = 'br-lan';
		o.description = _('Interface LAN yang trafiknya di-redirect ke proxy.');

		o = s.option(form.Value, 'geodata_dir', _('Direktori geodata'));
		o.default = '/usr/share/tmw';
		o.description = _('Direktori berisi geoip.dat dan geosite.dat (dipakai bila path di bawah kosong).');

		o = s.option(form.Value, 'geoip_path', _('Path geoip.dat'));
		o.default = '';
		o.description = _('Kosong = <direktori geodata>/geoip.dat. Bisa file dari luar, mis. /usr/share/xray/geoip.dat (paket xray-core feed) atau file sendiri. Geodata opsional: tanpa file ini rule geoip dilewati dengan peringatan, service tetap jalan.');

		o = s.option(form.Value, 'geosite_path', _('Path geosite.dat'));
		o.default = '';
		o.description = _('Kosong = <direktori geodata>/geosite.dat. Bisa file dari luar, mis. /usr/share/xray/geosite.dat. Kedua file harus di direktori yang sama (Xray hanya punya satu direktori aset).');

		o = s.option(form.Value, 'geodata_url', _('URL update geodata'));
		o.default = 'https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download';
		o.description = _('Base URL tempat tombol Update Geodata mengunduh geoip.dat/geosite.dat (+ .sha256sum). Ganti bila memakai mirror atau file sendiri.');

		o = s.option(form.Value, 'xray_bin', _('Path binary Xray'));
		o.default = '/usr/bin/xray';
		o.description = _('Binary Xray sistem dari paket xray-core. Kosongkan untuk default /usr/bin/xray.');

		var self = this;
		var logBox = E('pre', { 'id': 'tmw-log-tail', 'style': 'max-height:400px; overflow:auto' },
			logText || _('Belum ada log.'));

		var refreshBtn = E('button', {
			'class': 'btn cbi-button cbi-button-reload',
			'style': 'margin-bottom:1em',
			'click': function() {
				logBox.textContent = _('Memuat…');
				self.fetchLog().then(function(text) {
					logBox.textContent = text || _('Belum ada log.');
				});
			}
		}, _('Refresh'));

		var geoBox = E('pre', { 'id': 'tmw-geo-result', 'style': 'max-height:300px; overflow:auto' },
			_('Belum ada hasil update. File geodata (geoip.dat, geosite.dat) dipakai rule geosite:/geoip:.'));

		var geoBtn = E('button', {
			'class': 'btn cbi-button cbi-button-apply',
			'style': 'margin-bottom:1em',
			'click': function() {
				geoBox.textContent = _('Mengunduh geodata terbaru dari URL yang diatur di atas…');
				fs.exec('/usr/libexec/tunnel-multiwan/update-geodata.sh', []).then(function(res) {
					var out = (typeof res === 'string') ? res : (res.stdout || '');
					var result = null;
					try { result = JSON.parse(out); } catch (e) { result = null; }
					if (result) {
						var lines = [ _('Update: ') + (result.updated ? _('berhasil') : _('tidak ada perubahan / gagal')) ];
						if (result.geoip)
							lines.push('geoip.dat: ' + (result.geoip.size || '-') + ' byte, sha256 ' + String(result.geoip.sha256 || '').slice(0, 12) + '…');
						if (result.geosite)
							lines.push('geosite.dat: ' + (result.geosite.size || '-') + ' byte, sha256 ' + String(result.geosite.sha256 || '').slice(0, 12) + '…');
						if (result.errors && result.errors.length > 0)
							lines.push(_('Error: ') + result.errors.join('; '));
						geoBox.textContent = lines.join('\n');
					} else {
						geoBox.textContent = out || _('Update geodata tidak menghasilkan output.');
					}
				}).catch(function(err) {
					geoBox.textContent = _('Update geodata gagal: ') + String((err && err.message) || err);
				});
			}
		}, _('Update Geodata'));

		return m.render().then(function(mapNode) {
			return E('div', [
				mapNode,
				E('div', { 'class': 'cbi-section' }, [
					E('h3', _('Geodata')),
					E('p', _('Geodata itu opsional: tanpa geoip.dat/geosite.dat service tetap jalan dan rule geosite:/geoip: dilewati dengan peringatan di log. ' +
						'File geodata bisa dari paket tunnel-multiwan-geodata, dari path custom di atas, atau diperbarui dari URL custom dengan tombol di bawah. ' +
						'File lama dibackup sebelum diganti; service di-reload bila sedang jalan.')),
					geoBtn,
					geoBox
				]),
				E('div', { 'class': 'cbi-section' }, [
					E('h3', _('Log')),
					refreshBtn,
					logBox
				])
			]);
		});
	}
});
