'use strict';
'require view';
'require fs';
'require ui';
'require poll';

/* Status Tunnel MultiWAN — tampilan kartu mengikuti simulasi UI LuCI
   (simulasi-ui-luci): 4 kartu statistik, kartu per WAN dengan garis kiri
   warna mode, bar distribusi pool LB, ringkasan DNS. Semua nilai dari
   tmw-status.sh (data router nyata, bukan contoh). Mode proxy adalah
   REDIRECT (NAT) sejak v21 — TPROXY tidak bisa di Xray 26.11.9. */
return view.extend({
	load: function() {
		return this.fetchStatus();
	},

	fetchStatus: function() {
		return fs.exec('/usr/libexec/tunnel-multiwan/tmw-status.sh', []).then(function(res) {
			var out = (typeof res === 'string') ? res : (res.stdout || '');
			try {
				return JSON.parse(out);
			} catch (e) {
				return { error: out || _('Gagal membaca status') };
			}
		}).catch(function(err) {
			return { error: String((err && err.message) || err) };
		});
	},

	formatUptime: function(sec) {
		sec = parseInt(sec, 10) || 0;
		var h = Math.floor(sec / 3600);
		var m = Math.floor((sec % 3600) / 60);
		var s = sec % 60;
		var p = function(n) { return (n < 10 ? '0' : '') + n; };
		if (h > 0)
			return h + ':' + p(m) + ':' + p(s);
		return '00:' + p(m) + ':' + p(s);
	},

	/* --- helper tampilan (token warna simulasi) --- */
	esc: function(s) {
		return String(s == null ? '' : s)
			.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
			.replace(/"/g, '&quot;').replace(/'/g, '&#39;');
	},

	badge: function(text, kind) {
		var colors = {
			ok: 'background:#e2f4e9;color:#1e8e4f',
			bad: 'background:#fbe7e4;color:#c0392b',
			warn: 'background:#fdf0da;color:#b26a00',
			info: 'background:#e3effa;color:#1668b4',
			violet: 'background:#ece7f8;color:#6a4fb3',
			grey: 'background:#eef2f6;color:#5d6b7a'
		};
		return '<span style="display:inline-block;font-size:11px;font-weight:700;' +
			'padding:.12rem .5rem;border-radius:20px;white-space:nowrap;' +
			(colors[kind] || colors.grey) + '">' + this.esc(text) + '</span>';
	},

	modeColor: function(mode) {
		if (mode === 'vpn') return '#6a4fb3';
		if (mode === 'direct') return '#1e8e4f';
		if (mode === 'dual') return '#1668b4';
		return '#5d6b7a';
	},

	modePath: function(w) {
		if (w.mode === 'vpn')
			return 'VPN &rarr; ' + this.esc(w.node || '-');
		if (w.mode === 'dual')
			return 'Dual &rarr; Direct dan VPN ' + this.esc(w.node || '-');
		return 'Direct (tanpa tunnel)';
	},

	statCard: function(label, value, sub) {
		return '<div style="border:1px solid #e4e9ee;border-radius:4px;' +
			'padding:.7rem .85rem;background:#fff">' +
			'<div style="font-size:11.5px;text-transform:uppercase;letter-spacing:.6px;' +
			'color:#5d6b7a">' + this.esc(label) + '</div>' +
			'<div style="font-size:19px;font-weight:700;color:#1d2733;margin:.15rem 0">' +
			this.esc(value) + '</div>' +
			'<div style="font-size:12.5px;color:#5d6b7a">' + this.esc(sub) + '</div></div>';
	},

	render: function(data) {
		var self = this;

		var container = E('div', { 'class': 'cbi-map' }, [
			E('h2', { 'name': 'content' }, _('Tunnel MultiWAN — Status')),
			E('div', { 'id': 'tmw-service-line', 'style': 'margin-bottom:.8rem' }, '-'),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('Ringkasan Service')),
				E('div', {
					'id': 'tmw-cards',
					'style': 'display:grid;grid-template-columns:repeat(auto-fit,minmax(210px,1fr));gap:.8rem'
				}, E('p', _('Memuat…')))
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('Status per Interface WAN')),
				E('div', { 'id': 'tmw-wans' }, E('p', _('Memuat…')))
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('Distribusi Load Balance (bagi rata)')),
				E('div', { 'id': 'tmw-lb' }, E('p', _('Memuat…')))
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('DNS')),
				E('div', { 'id': 'tmw-dns' }, E('p', _('Memuat…')))
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('Detail Service')),
				E('div', { 'id': 'tmw-detail' }, E('p', _('Memuat…')))
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('Log terakhir')),
				E('pre', { 'id': 'tmw-log', 'style': 'max-height:300px; overflow:auto' }, _('Memuat…'))
			]),
			E('div', { 'class': 'cbi-page-actions' }, [
				E('button', {
					'class': 'btn cbi-button cbi-button-apply',
					'click': function() { self.handleService('start', container); }
				}, _('Start')),
				' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-reset',
					'click': function() { self.handleService('stop', container); }
				}, _('Stop')),
				' ',
				E('button', {
					'class': 'btn cbi-button cbi-button-reload',
					'click': function() { self.handleService('restart', container); }
				}, _('Restart'))
			])
		]);

		this.updateStatus(container, data);

		poll.add(function() {
			return self.fetchStatus().then(function(st) {
				self.updateStatus(container, st);
			});
		}, 5);

		return container;
	},

	updateStatus: function(container, data) {
		var self = this;
		var setHtml = function(id, html) {
			var el = container.querySelector('#' + id);
			if (el)
				el.innerHTML = html;
		};

		if (!data || data.error) {
			setHtml('tmw-service-line',
				'<span style="color:#c0392b;font-weight:600">' +
				this.esc(_('Tidak dapat membaca status')) + '</span>');
			setHtml('tmw-cards', '<p>' + this.esc((data && data.error) || '') + '</p>');
			var logEl = container.querySelector('#tmw-log');
			if (logEl)
				logEl.textContent = (data && data.error) || _('Kesalahan tidak diketahui');
			return;
		}

		/* Baris status service */
		var pill = data.running
			? '<span style="display:inline-block;width:11px;height:11px;border-radius:50%;' +
			  'background:#1e8e4f;box-shadow:0 0 0 3px #e2f4e9;vertical-align:middle"></span> ' +
			  '<span style="font-weight:600;color:#1d2733">' + this.esc(_('Service berjalan')) + '</span>'
			: '<span style="display:inline-block;width:11px;height:11px;border-radius:50%;' +
			  'background:#c0392b;box-shadow:0 0 0 3px #fbe7e4;vertical-align:middle"></span> ' +
			  '<span style="font-weight:600;color:#1d2733">' + this.esc(_('Service berhenti')) + '</span>';
		setHtml('tmw-service-line', pill);

		/* 4 kartu statistik */
		var ver = '-';
		if (data.version) {
			var m = String(data.version).match(/Xray\s+[\d.]+/);
			ver = m ? m[0] : String(data.version).split(' ')[0];
		}
		var cards = '';
		cards += this.statCard(_('Core'), data.running ? ver : '-',
			'Xray · mode REDIRECT (NAT) · nftables');
		cards += this.statCard(_('Uptime Service'),
			data.running ? this.formatUptime(data.uptime) : '-',
			(data.lan_devices != null ? data.lan_devices : '-') + ' ' + _('perangkat LAN (DHCP)'));
		cards += this.statCard(_('Jumlah Node'),
			String(data.nodes != null ? data.nodes : '-'),
			(data.active_clients != null ? data.active_clients : '-') + ' ' + _('klien aktif (10 mnt terakhir)'));
		cards += this.statCard(_('Jumlah Rule'),
			String(data.rules != null ? data.rules : '-'),
			(data.recent_conns != null ? data.recent_conns : '-') + ' ' + _('koneksi 5 mnt terakhir'));
		setHtml('tmw-cards', cards);

		/* Kartu per WAN */
		var wans = data.wans || [];
		var wansHtml = '';
		if (wans.length === 0) {
			wansHtml = '<p>' + this.esc(_('Belum ada WAN yang dikonfigurasi.')) + '</p>';
		} else {
			wansHtml = '<div style="display:grid;grid-template-columns:repeat(auto-fit,minmax(260px,1fr));gap:.8rem">';
			wans.forEach(function(w) {
				var border = w.up ? self.modeColor(w.mode) : '#c0392b';
				var name = String(w.name || '-').toUpperCase();
				var meta = [w.device || '-', w.gateway || '-'].join(' · ');
				wansHtml += '<div style="border:1px solid #e4e9ee;border-left:4px solid ' + border +
					';border-radius:4px;padding:.7rem .85rem;background:#fff">' +
					'<div style="display:flex;align-items:center;gap:.5rem;flex-wrap:wrap">' +
					'<h3 style="margin:0;font-size:15px;color:#1d2733">' + self.esc(name) + '</h3>' +
					(w.up ? self.badge('UP', 'ok') : self.badge('DOWN', 'bad')) +
					(w.in_lb ? self.badge('POOL LB', 'info') : '') +
					'</div>' +
					'<div style="font-family:monospace;font-size:12.5px;color:#5d6b7a;margin-top:.35rem">' +
					self.esc(meta) + '</div>' +
					'<div style="font-size:13.5px;color:#1d2733;margin-top:.25rem">' +
					self.modePath(w) + '</div>' +
					'<div style="font-size:12.5px;color:#5d6b7a;margin-top:.25rem">' +
					self.esc(_('Mode') + ': ' + (w.mode || '-')) + '</div>' +
					'</div>';
			});
			wansHtml += '</div>';
		}
		setHtml('tmw-wans', wansHtml);

		/* Bar distribusi pool LB (bagi rata; WAN dual = 2 anggota) */
		var members = [];
		wans.forEach(function(w) {
			if (!w.in_lb)
				return;
			var name = String(w.name || '-').toUpperCase();
			if (w.mode === 'direct') {
				members.push({ label: name, sub: 'Direct · ' + _('tanpa tunnel'), color: '#1e8e4f' });
			} else if (w.mode === 'vpn') {
				members.push({ label: name, sub: 'VPN · ' + (w.node || '-'), color: '#6a4fb3' });
			} else if (w.mode === 'dual') {
				members.push({ label: name, sub: 'Direct · ' + _('jalur kedua interface yang sama'), color: '#1e8e4f' });
				members.push({ label: name, sub: 'VPN · ' + (w.node || '-'), color: '#6a4fb3' });
			}
		});
		var lbHtml = '<p style="font-size:13px;color:#5d6b7a">' +
			this.esc(_('Koneksi baru dibagi rata ke semua anggota pool. Rule yang cocok (bank, game, iklan) didahulukan sebelum jatuh ke pool — lihat halaman Routing Rules.')) +
			'</p>';
		if (members.length === 0) {
			lbHtml += '<p>' + this.esc(_('Belum ada WAN di dalam pool. Centang "Masuk pool LB" pada WAN yang ingin ikut.')) + '</p>';
		} else {
			var pct = 100 / members.length;
			var pctText = (Math.round(pct * 10) / 10) % 1 === 0
				? String(Math.round(pct)) : (Math.round(pct * 10) / 10).toFixed(1);
			members.forEach(function(mb) {
				lbHtml += '<div style="display:grid;grid-template-columns:150px 1fr 52px;' +
					'align-items:center;gap:.5rem;margin-bottom:.5rem">' +
					'<div><div style="font-size:13.5px;font-weight:700;color:#1d2733">' +
					self.esc(mb.label) + '</div>' +
					'<div style="font-size:12px;color:#5d6b7a">' + self.esc(mb.sub) + '</div></div>' +
					'<div style="height:16px;background:#eef2f6;border-radius:3px;overflow:hidden">' +
					'<div style="height:100%;width:' + pctText + '%;background:' + mb.color + '"></div></div>' +
					'<div style="font-family:monospace;font-size:13px;text-align:right;color:#1d2733">' +
					pctText + '%</div></div>';
			});
		}
		setHtml('tmw-lb', lbHtml);

		/* Ringkasan DNS */
		var dns = data.dns || {};
		var kvRow = function(label, valueHtml) {
			return '<div style="display:grid;grid-template-columns:210px 1fr;gap:.5rem;' +
				'padding:.35rem 0;border-bottom:1px solid #e4e9ee">' +
				'<div style="font-size:13.5px;color:#5d6b7a">' + self.esc(label) + '</div>' +
				'<div style="font-size:13.5px;color:#1d2733">' + valueHtml + '</div></div>';
		};
		var dnsHtml = '';
		dnsHtml += kvRow(_('Proteksi DNS Leak'),
			(dns.enabled ? this.badge('AKTIF', 'ok') : this.badge('NONAKTIF', 'grey')) +
			' <span style="color:#5d6b7a;font-size:12.5px">' +
			this.esc(_('semua query keluar lewat jalur sesuai rule')) + '</span>');
		var upstream = '-';
		if (dns.doh || dns.doh2) {
			upstream = this.esc(dns.doh || '') +
				(dns.doh2 ? '<br>' + this.esc(dns.doh2) : '');
		}
		dnsHtml += kvRow(_('Upstream DNS'), upstream);
		dnsHtml += kvRow(_('Port 53 keluar WAN'),
			dns.block_port53 ? this.badge('DIBLOKIR', 'ok') : this.badge('TERBUKA', 'bad'));
		dnsHtml += kvRow(_('Redirect port 53 LAN'),
			dns.redirect_lan53 ? this.badge('AKTIF', 'ok') : this.badge('NONAKTIF', 'grey'));
		dnsHtml += kvRow(_('Aturan nftables'),
			dns.nft_ok ? this.badge('OK', 'ok') : this.badge('TIDAK OK', 'bad'));
		dnsHtml += kvRow('dnsmasq',
			dns.dnsmasq_ok ? this.badge('OK', 'ok') : this.badge('TIDAK OK', 'bad'));
		setHtml('tmw-dns', dnsHtml);

		/* Detail service */
		var detHtml = '';
		detHtml += kvRow(_('Status service'),
			data.running ? this.esc(_('Berjalan')) + ' (PID ' + this.esc(String(data.pid || '-')) + ')'
				: this.esc(_('Berhenti')));
		detHtml += kvRow(_('Service diaktifkan'), data.enabled ? _('Ya') : _('Tidak'));
		detHtml += kvRow(_('Konfigurasi'),
			data.config_ok ? this.badge('OK', 'ok') : this.badge(_('Bermasalah'), 'bad'));
		detHtml += kvRow(_('Level log'), this.esc(data.log_level || '-'));
		setHtml('tmw-detail', detHtml);

		/* 10 baris log terakhir */
		var logNode = container.querySelector('#tmw-log');
		if (logNode) {
			var tail = (data.log_tail || []).slice(-10);
			logNode.textContent = tail.length > 0
				? tail.join('\n')
				: _('Belum ada log.');
		}
	},

	handleService: function(action, container) {
		var self = this;
		ui.addNotification(null,
			E('p', _('Menjalankan perintah "%s"…').format(action)), 'info');
		return fs.exec('/etc/init.d/tunnel-multiwan', [action]).then(function(res) {
			var code = (res && typeof res === 'object') ? res.code : 0;
			if (code !== 0 && code != null) {
				ui.addNotification(null,
					E('p', _('Perintah "%s" gagal (kode %d).').format(action, code)), 'warning');
			}
			return self.fetchStatus();
		}).then(function(st) {
			self.updateStatus(container, st);
		}).catch(function(err) {
			ui.addNotification(null,
				E('p', _('Gagal menjalankan perintah: %s').format(String(err))), 'warning');
		});
	}
});
