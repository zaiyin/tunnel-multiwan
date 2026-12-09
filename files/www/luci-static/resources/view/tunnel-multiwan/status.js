'use strict';
'require view';
'require fs';
'require ui';
'require poll';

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
		if (h > 0)
			return h + 'j ' + m + 'm ' + s + 'd';
		if (m > 0)
			return m + 'm ' + s + 'd';
		return s + 'd';
	},

	/* Membangun kerangka halaman sekali, lalu updateStatus() hanya
	   mengisi ulang isi tiap field saat poll. */
	render: function(data) {
		var self = this;

		var rows = [
			[ _('Status service'), 'tmw-running' ],
			[ _('PID'), 'tmw-pid' ],
			[ _('Uptime'), 'tmw-uptime' ],
			[ _('Versi Xray'), 'tmw-version' ],
			[ _('Service diaktifkan'), 'tmw-enabled' ],
			[ _('Konfigurasi'), 'tmw-config' ],
			[ _('Level log'), 'tmw-loglevel' ],
			[ _('Jumlah node'), 'tmw-nodes' ],
			[ _('Jumlah rule'), 'tmw-rules' ]
		];

		var tableRows = rows.map(function(r) {
			return E('tr', [
				E('td', { 'style': 'width:40%' }, r[0]),
				E('td', { 'id': r[1] }, '-')
			]);
		});

		var container = E('div', { 'class': 'cbi-map' }, [
			E('h2', { 'name': 'content' }, _('Tunnel MultiWAN — Status')),
			E('div', { 'class': 'cbi-section' }, [
				E('div', { 'class': 'cbi-section-node' }, [
					E('table', { 'class': 'table' }, tableRows)
				])
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('WAN')),
				E('div', { 'id': 'tmw-wans' }, E('p', _('Memuat…')))
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', _('DNS')),
				E('div', { 'id': 'tmw-dns' }, E('p', _('Memuat…')))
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
		var setText = function(id, text) {
			var el = container.querySelector('#' + id);
			if (el)
				el.textContent = text;
		};

		if (!data || data.error) {
			setText('tmw-running', _('Tidak dapat membaca status'));
			var logEl = container.querySelector('#tmw-log');
			if (logEl)
				logEl.textContent = (data && data.error) || _('Kesalahan tidak diketahui');
			return;
		}

		setText('tmw-running', data.running ? _('Berjalan') : _('Berhenti'));
		setText('tmw-pid', data.running && data.pid ? String(data.pid) : '-');
		setText('tmw-uptime', data.running ? this.formatUptime(data.uptime) : '-');
		setText('tmw-version', data.version || '-');
		setText('tmw-enabled', data.enabled ? _('Ya') : _('Tidak'));
		setText('tmw-config', data.config_ok ? _('OK') : _('Bermasalah — periksa konfigurasi'));
		setText('tmw-loglevel', data.log_level || '-');
		setText('tmw-nodes', String(data.nodes != null ? data.nodes : '-'));
		setText('tmw-rules', String(data.rules != null ? data.rules : '-'));

		/* Daftar WAN */
		var wansEl = container.querySelector('#tmw-wans');
		if (wansEl) {
			wansEl.textContent = '';
			var wans = data.wans || [];
			if (wans.length === 0) {
				wansEl.appendChild(E('p', _('Belum ada WAN yang dikonfigurasi.')));
			} else {
				var rows = wans.map(function(w) {
					return E('tr', [
						E('td', w.name || '-'),
						E('td', w.mode || '-'),
						E('td', w.node || '-'),
						E('td', w.in_lb ? _('Ya') : _('Tidak')),
						E('td', w.device || '-'),
						E('td', w.gateway || '-'),
						E('td', w.up ? _('Up') : _('Down'))
					]);
				});
				wansEl.appendChild(E('table', { 'class': 'table' }, [
					E('tr', { 'class': 'tr table-titles' }, [
						E('th', { 'class': 'th' }, _('WAN')),
						E('th', { 'class': 'th' }, _('Mode')),
						E('th', { 'class': 'th' }, _('Node')),
						E('th', { 'class': 'th' }, _('Masuk pool LB')),
						E('th', { 'class': 'th' }, _('Device')),
						E('th', { 'class': 'th' }, _('Gateway')),
						E('th', { 'class': 'th' }, _('Status'))
					])
				].concat(rows)));
			}
		}

		/* Status DNS */
		var dnsEl = container.querySelector('#tmw-dns');
		if (dnsEl) {
			dnsEl.textContent = '';
			var dns = data.dns || {};
			var dnsRows = [
				[ _('DNS diaktifkan'), dns.enabled ? _('Ya') : _('Tidak') ],
				[ _('DoH 1'), dns.doh || '-' ],
				[ _('DoH 2'), dns.doh2 || '-' ],
				[ _('Blokir port 53'), dns.block_port53 ? _('Aktif') : _('Tidak aktif') ],
				[ _('Redirect port 53 LAN'), dns.redirect_lan53 ? _('Aktif') : _('Tidak aktif') ],
				[ _('Aturan nftables'), dns.nft_ok ? _('OK') : _('Tidak OK') ],
				[ _('dnsmasq'), dns.dnsmasq_ok ? _('OK') : _('Tidak OK') ]
			];
			dnsEl.appendChild(E('table', { 'class': 'table' },
				dnsRows.map(function(r) {
					return E('tr', [
						E('td', { 'style': 'width:40%' }, r[0]),
						E('td', r[1])
					]);
				})));
		}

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
