'use strict';
'require view';
'require form';
'require fs';
'require ui';
'require uci';

return view.extend({
	render: function() {
		var m, s, o;

		m = new form.Map('tunnel-multiwan', _('Node'),
			_('Daftar node tunnel (VLESS / VMess / Trojan / Shadowsocks). ' +
			  'Node dipakai oleh WAN dengan mode vpn atau dual, atau langsung oleh rule dengan target node.'));

		s = m.section(form.GridSection, 'node', _('Node'));
		s.addremove = true;
		s.anonymous = true; /* ID section otomatis: nama node/rule sama tidak saling menimpa (2026-12-22) */
		s.sortable = false;

		o = s.option(form.Value, 'name', _('Nama'));
		o.rmempty = false;
		o.placeholder = 'SG-VLESS-1';

		o = s.option(form.ListValue, 'protocol', _('Protokol'));
		o.value('vless', 'VLESS');
		o.value('vmess', 'VMess');
		o.value('trojan', 'Trojan');
		o.value('shadowsocks', 'Shadowsocks');
		o.default = 'vless';
		o.rmempty = false;

		o = s.option(form.Value, 'address', _('Alamat'));
		o.datatype = 'host';
		o.rmempty = false;
		o.placeholder = 'sg.example.com';

		o = s.option(form.Value, 'port', _('Port'));
		o.datatype = 'port';
		o.rmempty = false;
		o.placeholder = '443';

		/* UUID hanya untuk VLESS / VMess (depends ganda = OR, lihat
		   form.js: beberapa panggilan depends() adalah alternatif). */
		o = s.option(form.Value, 'uuid', _('UUID'));
		o.placeholder = _('UUID untuk VLESS / VMess');
		o.modalonly = true;
		o.depends('protocol', 'vless');
		o.depends('protocol', 'vmess');

		/* Password hanya untuk Trojan / Shadowsocks. */
		o = s.option(form.Value, 'password', _('Password'));
		o.password = true;
		o.placeholder = _('Password untuk Trojan / Shadowsocks');
		o.modalonly = true;
		o.depends('protocol', 'trojan');
		o.depends('protocol', 'shadowsocks');

		/* Method hanya untuk Shadowsocks (daftar metode PassWall2). */
		o = s.option(form.ListValue, 'method', _('Method'));
		o.value('aes-128-gcm', 'aes-128-gcm');
		o.value('aes-256-gcm', 'aes-256-gcm');
		o.value('chacha20-poly1305', 'chacha20-poly1305');
		o.value('chacha20-ietf-poly1305', 'chacha20-ietf-poly1305');
		o.value('xchacha20-poly1305', 'xchacha20-poly1305');
		o.value('xchacha20-ietf-poly1305', 'xchacha20-ietf-poly1305');
		o.value('2022-blake3-aes-128-gcm', '2022-blake3-aes-128-gcm');
		o.value('2022-blake3-aes-256-gcm', '2022-blake3-aes-256-gcm');
		o.value('2022-blake3-chacha20-poly1305', '2022-blake3-chacha20-poly1305');
		o.default = 'aes-256-gcm';
		o.modalonly = true;
		o.depends('protocol', 'shadowsocks');

		/* Security enkripsi VMess (gen-config.sh dulu hardcode "auto"). */
		o = s.option(form.ListValue, 'security', _('Security (VMess)'));
		o.value('auto', 'auto');
		o.value('aes-128-gcm', 'aes-128-gcm');
		o.value('chacha20-poly1305', 'chacha20-poly1305');
		o.default = 'auto';
		o.modalonly = true;
		o.depends('protocol', 'vmess');

		o = s.option(form.Value, 'alterid', _('Alter ID'));
		o.datatype = 'uinteger';
		o.rmempty = true;
		o.default = '0';
		o.placeholder = '0';
		o.modalonly = true;
		o.depends('protocol', 'vmess');

		/* Flow hanya untuk VLESS + TLS (depends objek = AND, lihat form.js:
		   pasangan nama=>nilai dalam satu objek harus terpenuhi semua). */
		o = s.option(form.ListValue, 'flow', _('Flow'));
		o.value('', _('Tanpa flow'));
		o.value('xtls-rprx-vision', 'xtls-rprx-vision');
		o.value('xtls-rprx-vision-udp443', 'xtls-rprx-vision-udp443');
		o.default = '';
		o.modalonly = true;
		o.depends({ protocol: 'vless', tls: '1' });

		o = s.option(form.Flag, 'tls', _('TLS'));
		o.default = '1';
		o.modalonly = true;

		o = s.option(form.Value, 'sni', _('SNI Domain'));
		o.placeholder = _('Kosong = sama dengan alamat');
		o.modalonly = true;
		o.depends('tls', '1');

		o = s.option(form.ListValue, 'alpn', _('ALPN'));
		o.value('h2', 'h2');
		o.value('http/1.1', 'http/1.1');
		o.value('h2,http/1.1', 'h2,http/1.1');
		o.value('', _('Kosong (default Xray)'));
		o.default = 'h2,http/1.1';
		o.rmempty = true;
		/* ALPN kosong harus bisa tersimpan (patch live 2026-12-23, terverifikasi
		   di node Indo): LuCI membuang opsi kosong saat simpan sehingga UI
		   kembali ke h2,http/1.1. cfgvalue '' bila opsi tidak ada (backend
		   membaca kosong = default Xray), write/remove menulis nilai apa adanya. */
		o.cfgvalue = function(sid) {
			return uci.get('tunnel-multiwan', sid, 'alpn') || '';
		};
		o.write = function(sid, value) {
			uci.set('tunnel-multiwan', sid, 'alpn', value);
		};
		o.remove = function(sid) {
			uci.set('tunnel-multiwan', sid, 'alpn', '');
		};
		o.modalonly = true;
		o.depends('tls', '1');

		/* Xray 26 (26.11.9 di feed) MENGHAPUS "allowInsecure" — config yang
		   memuatnya DITOLAK xray -test ("migrated to pinnedPeerCertSha256
		   (pcs) and verifyPeerCertByName (vcn)"). Penggantinya (seperti
		   3x-ui/v2rayA): pin SHA256 sertifikat peer + verifikasi berdasarkan
		   nama. Keduanya string dipisah koma di JSON Xray. */
		o = s.option(form.Value, 'pinned_peer_cert_sha256', _('Pinned Cert SHA256'));
		o.placeholder = _('Hex 64 karakter, boleh dipisah koma / titik-dua');
		o.modalonly = true;
		o.depends('tls', '1');

		o = s.option(form.Value, 'verify_peer_cert_by_name', _('Verify Cert by Name'));
		o.placeholder = _('Nama dipisah koma, kosong = verifikasi nama SNI');
		o.modalonly = true;
		o.depends('tls', '1');

		o = s.option(form.ListValue, 'fingerprint', _('Fingerprint (uTLS)'));
		o.value('chrome', 'chrome');
		o.value('firefox', 'firefox');
		o.value('safari', 'safari');
		o.value('ios', 'ios');
		o.value('random', 'random');
		o.value('randomized', 'randomized');
		o.default = 'chrome';
		o.modalonly = true;
		o.depends('tls', '1');

		o = s.option(form.Flag, 'utls', _('uTLS'));
		o.default = '1';
		o.modalonly = true;
		o.depends('tls', '1');

		o = s.option(form.Flag, 'reality', _('REALITY'));
		o.default = '0';
		o.modalonly = true;
		o.depends('tls', '1');

		o = s.option(form.Value, 'reality_publicKey', _('Public Key REALITY'));
		o.placeholder = _('Base64 public key server');
		o.modalonly = true;
		o.depends('reality', '1');

		o = s.option(form.Value, 'reality_shortId', _('Short ID REALITY'));
		o.placeholder = _('Hex, misal 6ba85179e30d4fc2');
		o.modalonly = true;
		o.depends('reality', '1');

		o = s.option(form.Value, 'reality_spiderX', _('SpiderX REALITY'));
		o.placeholder = '/';
		o.modalonly = true;
		o.depends('reality', '1');

		o = s.option(form.ListValue, 'transport', _('Transport'));
		o.value('tcp', 'TCP');
		o.value('ws', 'WebSocket');
		o.value('grpc', 'gRPC');
		o.value('httpupgrade', 'HTTPUpgrade');
		o.default = 'tcp';
		o.modalonly = true;

		o = s.option(form.Value, 'ws_path', _('Path WS'));
		o.placeholder = '/';
		o.modalonly = true;
		o.depends('transport', 'ws');

		o = s.option(form.Value, 'ws_host', _('Host WS'));
		o.modalonly = true;
		o.depends('transport', 'ws');

		o = s.option(form.Value, 'ws_heartbeatPeriod', _('Heartbeat WS (detik)'));
		o.datatype = 'uinteger';
		o.rmempty = true;
		o.placeholder = '30';
		o.modalonly = true;
		o.depends('transport', 'ws');

		o = s.option(form.Value, 'grpc_service', _('Service gRPC'));
		o.modalonly = true;
		o.depends('transport', 'grpc');

		o = s.option(form.Value, 'httpupgrade_host', _('Host HTTPUpgrade'));
		o.modalonly = true;
		o.depends('transport', 'httpupgrade');

		o = s.option(form.Value, 'httpupgrade_path', _('Path HTTPUpgrade'));
		o.placeholder = '/';
		o.modalonly = true;
		o.depends('transport', 'httpupgrade');

		o = s.option(form.Flag, 'mux', _('Mux'));
		o.default = '0';
		o.modalonly = true;

		o = s.option(form.Value, 'mux_concurrency', _('Mux Concurrency'));
		o.datatype = 'uinteger';
		o.rmempty = true;
		o.default = '8';
		o.placeholder = '8';
		o.modalonly = true;
		o.depends('mux', '1');

		o = s.option(form.Value, 'mux_xudpConcurrency', _('Mux XUDP Concurrency'));
		o.datatype = 'uinteger';
		o.rmempty = true;
		o.default = '8';
		o.placeholder = '8';
		o.modalonly = true;
		o.depends('mux', '1');

		o = s.option(form.ListValue, 'mux_xudpProxyUDP443', _('Mux XUDP Proxy UDP443'));
		o.value('reject', 'reject');
		o.value('allow', 'allow');
		o.value('skip', 'skip');
		o.default = 'reject';
		o.modalonly = true;
		o.depends('mux', '1');

		o = s.option(form.Flag, 'enabled', _('Aktif'));
		o.default = '1';
		o.editable = true;

		/* Kolom Latency (v1.0.0-22): DummyValue berisi <span id="tmw-lat-<sid>">
		   yang diisi hasil test-node.sh (TCP connect ke alamat:port node).
		   Warna seperti simulasi: hijau <80 ms, kuning <160 ms, merah
		   >=160 ms atau gagal. Latensi tidak disimpan di UCI (ephemeral).
		   v1.0.0-24: JANGAN pakai rawhtml + cfgvalue string HTML — di LuCI
		   build ini rawhtml TIDAK dihormati, tag span tampil sebagai teks
		   mentah (bukti screenshot v23). Override render() dan kembalikan
		   ELEMEN DOM sungguhan; paintLatency tetap menemukan span lewat
		   getElementById('tmw-lat-' + sid). */
		o = s.option(form.DummyValue, '_latency', _('Latency'));
		o.editable = true; /* tanpa ini GridSection hanya render teks "none", ping tidak pernah tampil (patch live 2026-12-23) */
		o.render = function(sid) {
			return E('span', { 'id': 'tmw-lat-' + sid }, [ '—' ]);
		};

		var paintLatency = function(sid, ok, ms) {
			var el = document.getElementById('tmw-lat-' + sid);
			if (!el)
				return;
			el.style.fontWeight = '700';
			if (!ok) {
				el.textContent = _('gagal');
				el.style.color = '#c0392b';
			} else if (ms == null) {
				el.textContent = _('terhubung');
				el.style.color = '#5d6b7a';
			} else {
				el.textContent = ms + ' ms';
				el.style.color = ms < 80 ? '#1e8e4f' : (ms < 160 ? '#b26a00' : '#c0392b');
			}
		};

		o = s.option(form.Button, '_test_lat', _('Tes Latency'));
		o.inputtitle = _('Tes');
		o.inputstyle = 'apply';
		o.editable = true; /* tanpa ini GridSection hanya render teks "none" */
		o.onclick = function(ev, sid) {
			/* v1.0.0-23: JANGAN pakai m.get — form.Map tidak punya method
			   get (crash yang sama seperti rules.js v22). Pakai uci.get
			   (nilai TERSIMPAN; node baru/baru diedit harus di-Save dulu). */
			var addr = uci.get('tunnel-multiwan', sid, 'address');
			var port = uci.get('tunnel-multiwan', sid, 'port');
			if (!addr || !port) {
				ui.addNotification(null,
					E('p', _('Node belum punya alamat/port tersimpan. Simpan dulu bila node baru/baru diedit.')), 'warning');
				return;
			}
			var el = document.getElementById('tmw-lat-' + sid);
			if (el)
				el.textContent = _('Menguji…');
			return fs.exec('/usr/libexec/tunnel-multiwan/test-node.sh',
				[String(addr), String(port)]).then(function(res) {
				var out = (typeof res === 'string') ? res : (res.stdout || '');
				var result = null;
				try { result = JSON.parse(out); } catch (e) { result = null; }
				if (result)
					paintLatency(sid, result.ok, result.ms);
				else
					paintLatency(sid, false, null);
			}).catch(function(err) {
				paintLatency(sid, false, null);
			});
		};

		var importBtn = E('button', {
			'class': 'btn cbi-button cbi-button-apply',
			'style': 'margin-bottom:1em',
			/* ui.prompt TIDAK ada di LuCI 24.10 — pakai showModal + input
			   (pola yang sama dipakai view bawaan, mis. system/flash.js). */
			'click': function() {
				var input = E('input', {
					'type': 'text',
					'class': 'cbi-input-text',
					'style': 'width:100%',
					'placeholder': 'https://example.com/sub'
				});
				var doImport = function() {
					var url = input.value;
					ui.hideModal();
					if (url == null || String(url).trim() === '')
						return;
					ui.addNotification(null,
						E('p', _('Mengimpor subscription…')), 'info');
					return fs.exec('/usr/libexec/tunnel-multiwan/import-sub.sh', [String(url).trim()]).then(function(res) {
						var out = (typeof res === 'string') ? res : (res.stdout || '');
						var result = null;
						try { result = JSON.parse(out); } catch (e) { result = null; }
						if (result) {
							var msg = _('Import selesai: %d ditambahkan, %d dilewati.').format(
								result.added || 0, result.skipped || 0);
							if (result.errors && result.errors.length > 0)
								msg += ' ' + _('Error: ') + result.errors.join('; ');
							ui.addNotification(null, E('p', msg),
								(result.errors && result.errors.length > 0) ? 'warning' : 'info');
						} else {
							ui.addNotification(null,
								E('p', _('Import selesai, tapi hasilnya tidak dapat dibaca: %s').format(out || '-')), 'warning');
						}
						location.reload();
					}).catch(function(err) {
						ui.addNotification(null,
							E('p', _('Import gagal: %s').format(String((err && err.message) || err))), 'warning');
					});
				};
				ui.showModal(_('Import Subscription'), [
					E('p', _('Masukkan URL subscription (atau path file di router):')),
					input,
					E('div', { 'class': 'right' }, [
						E('button', { 'class': 'btn', 'click': ui.hideModal }, [ _('Batal') ]),
						' ',
						E('button', { 'class': 'btn cbi-button-action important', 'click': doImport }, [ _('Import') ])
					])
				]);
			}
		}, _('Import Subscription'));

		/* Tombol Import Akun (v1.0.0-23): popup berisi textarea untuk
		   menempel link akun (vmess://, vless://, trojan://, ss://, satu
		   per baris). Link di-decode oleh import-link.sh (thin wrapper
		   import-sub.sh — parser tidak diduplikasi) dan masuk ke kolom
		   akun. Pola modal + notifikasi sama seperti Import Subscription. */
		var importAccountBtn = E('button', {
			'class': 'btn cbi-button cbi-button-apply',
			'style': 'margin-bottom:1em;margin-left:.5em',
			'click': function() {
				var ta = E('textarea', {
					'class': 'cbi-input-textarea',
					'style': 'width:100%;min-height:120px;font-family:monospace',
					'placeholder': 'vmess://...\nvless://...\ntrojan://...\nss://...'
				});
				var doImport = function() {
					var text = ta.value;
					ui.hideModal();
					if (text == null || String(text).trim() === '')
						return;
					ui.addNotification(null,
						E('p', _('Mengimpor akun…')), 'info');
					return fs.exec('/usr/libexec/tunnel-multiwan/import-link.sh', [String(text)]).then(function(res) {
						var out = (typeof res === 'string') ? res : (res.stdout || '');
						var result = null;
						try { result = JSON.parse(out); } catch (e) { result = null; }
						if (result) {
							var msg = _('Import selesai: %d ditambahkan, %d dilewati.').format(
								result.added || 0, result.skipped || 0);
							if (result.errors && result.errors.length > 0)
								msg += ' ' + _('Error: ') + result.errors.join('; ');
							ui.addNotification(null, E('p', msg),
								(result.errors && result.errors.length > 0) ? 'warning' : 'info');
						} else {
							ui.addNotification(null,
								E('p', _('Import selesai, tapi hasilnya tidak dapat dibaca: %s').format(out || '-')), 'warning');
						}
						location.reload();
					}).catch(function(err) {
						ui.addNotification(null,
							E('p', _('Import gagal: %s').format(String((err && err.message) || err))), 'warning');
					});
				};
				ui.showModal(_('Import Akun'), [
					E('p', _('Tempel satu atau lebih link akun, satu per baris (vmess://, vless://, trojan://, ss://). Link otomatis di-decode dan masuk ke kolom akun.')),
					ta,
					E('div', { 'class': 'right' }, [
						E('button', { 'class': 'btn', 'click': ui.hideModal }, [ _('Batal') ]),
						' ',
						E('button', { 'class': 'btn cbi-button-action important', 'click': doImport }, [ _('Import') ])
					])
				]);
			}
		}, _('Import Akun'));

		var testAllBtn = E('button', {
			'class': 'btn cbi-button cbi-button-apply',
			'style': 'margin-bottom:1em;margin-left:.5em',
			'click': function() {
				ui.addNotification(null,
					E('p', _('Menguji semua node…')), 'info');
				return fs.exec('/usr/libexec/tunnel-multiwan/test-node.sh', ['--all']).then(function(res) {
					var out = (typeof res === 'string') ? res : (res.stdout || '');
					var result = null;
					try { result = JSON.parse(out); } catch (e) { result = null; }
					if (result && result.results) {
						var okCount = 0;
						result.results.forEach(function(r) {
							if (r.ok)
								okCount++;
							paintLatency(r.section, r.ok, r.ms);
						});
						ui.addNotification(null,
							E('p', _('Tes selesai: %d/%d node terhubung.').format(okCount, result.results.length)), 'info');
					} else {
						ui.addNotification(null,
							E('p', _('Tes latency gagal dibaca: %s').format(out || '-')), 'warning');
					}
				}).catch(function(err) {
					ui.addNotification(null,
						E('p', _('Tes latency gagal: %s').format(String((err && err.message) || err))), 'warning');
				});
			}
		}, _('Tes Semua Latency'));

		return m.render().then(function(mapNode) {
			return E('div', [
				E('div', [ importBtn, importAccountBtn, testAllBtn ]),
				mapNode
			]);
		});
	}
});
