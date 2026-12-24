'use strict';
'require view';
'require form';
'require fs';
'require ui';
'require uci';

return view.extend({
	render: function() {
		var m, s, o;

		m = new form.Map('tunnel-multiwan', _('Rules'),
			_('Urutan = urutan evaluasi, first match wins. ' +
			  'Rule pertama yang cocok menentukan jalur trafik; rule di bawahnya tidak diperiksa lagi.'));

		s = m.section(form.GridSection, 'rule', _('Rules'));
		s.addremove = true;
		s.anonymous = true; /* ID section otomatis: nama node/rule sama tidak saling menimpa (2026-12-22) */
		s.sortable = false;
		s.description = _('Urutan = urutan evaluasi, first match wins.');

		o = s.option(form.Value, 'name', _('Nama'));
		o.rmempty = false;
		o.placeholder = 'Bank';

		o = s.option(form.ListValue, 'type', _('Tipe'));
		o.value('domain', _('Domain'));
		o.value('geosite', _('Geosite'));
		o.value('geoip', _('GeoIP'));
		o.value('ip', _('IP / subnet'));
		o.value('port', _('Port'));
		o.value('all', _('Semua'));
		o.default = 'domain';
		o.rmempty = false;

		/* Field kondisi hanya tampil untuk tipe yang memakainya
		   (2026-12-22): tanpa depends, SAVE rule geoip/geosite
		   terblokir validasi field Domain yang kosong. Tipe 'all'
		   tetap menampilkan geosite+geoip (rule Iklan memakai
		   keduanya sekaligus, lihat gen-config.sh). */
		o = s.option(form.DynamicList, 'domain', _('Domain'));
		o.placeholder = 'bca.co.id';
		o.modalonly = true;
		o.depends('type', 'domain');

		o = s.option(form.ListValue, 'geosite', _('Geosite'));
		o.value('rule-indo', 'rule-indo — ' + _('Indonesia (geodata malikshi)'));
		o.value('category-ads-all', 'category-ads-all — ' + _('semua iklan (untuk blokir)'));
		o.value('category-ads', 'category-ads — ' + _('iklan'));
		o.value('category-games', 'category-games — ' + _('game'));
		o.value('google', 'google');
		o.value('youtube', 'youtube');
		o.value('facebook', 'facebook');
		o.value('apple', 'apple');
		o.value('microsoft', 'microsoft');
		o.value('netflix', 'netflix');
		o.value('steam', 'steam');
		o.value('custom', _('Lainnya (ketik manual)'));
		o.modalonly = true;
		o.depends('type', 'geosite');
		o.depends('type', 'all');

		o = s.option(form.Value, 'custom_geosite', _('Geosite manual'));
		o.placeholder = 'category-bank-id';
		o.modalonly = true;
		o.depends({ type: 'geosite', geosite: 'custom' });
		o.depends({ type: 'all', geosite: 'custom' });

		o = s.option(form.ListValue, 'geoip', _('GeoIP'));
		o.value('private', 'private — ' + _('IP privat (10/8, 172.16/12, 192.168/16)'));
		o.value('id', 'id — ' + _('Indonesia'));
		o.value('sg', 'sg — ' + _('Singapura'));
		o.value('jp', 'jp — ' + _('Jepang'));
		o.value('us', 'us — ' + _('Amerika Serikat'));
		o.value('cn', 'cn — ' + _('Tiongkok'));
		o.value('custom', _('Lainnya (ketik manual)'));
		o.modalonly = true;
		o.depends('type', 'geoip');
		o.depends('type', 'all');

		o = s.option(form.Value, 'custom_geoip', _('GeoIP manual'));
		o.placeholder = 'id';
		o.modalonly = true;
		o.depends({ type: 'geoip', geoip: 'custom' });
		o.depends({ type: 'all', geoip: 'custom' });

		o = s.option(form.DynamicList, 'ip', _('IP'));
		o.placeholder = '10.0.0.0/8';
		o.modalonly = true;
		o.depends('type', 'ip');

		o = s.option(form.Value, 'port', _('Port tujuan'));
		o.placeholder = '27015-27030';
		o.modalonly = true;
		o.depends('type', 'port');
		o.description = _('Satu port (443), range (27015-27030), atau daftar (80,443). Cocok untuk port game.');

		o = s.option(form.Value, 'source_port', _('Port sumber'));
		o.placeholder = '27015-27030';
		o.modalonly = true;
		o.description = _('Opsional: port sumber koneksi (satu port, range, atau daftar).');

		o = s.option(form.ListValue, 'network', _('Network'));
		o.value('', _('Semua (TCP + UDP)'));
		o.value('tcp', 'TCP');
		o.value('udp', 'UDP');
		o.modalonly = true;
		o.description = _('Opsional: batasi rule ke TCP atau UDP saja.');

		o = s.option(form.ListValue, 'target', _('Target'));
		o.value('wan-direct', _('WAN direct'));
		o.value('wan-vpn', _('WAN via VPN'));
		o.value('node', _('Node'));
		o.value('lb', _('Load Balance'));
		o.value('block', _('Blokir'));
		o.default = 'wan-direct';
		o.rmempty = false;
		o.modalonly = true; /* di grid ditampilkan sebagai badge (DummyValue di bawah) */

		/* Badge target di grid (seperti simulasi): Direct hijau, VPN ungu,
		   Blokir merah, Pool/LB biru, Node abu-abu.
		   v1.0.0-24: JANGAN pakai DummyValue + rawhtml + cfgvalue yang
		   mengembalikan string HTML — di LuCI build ini (HEAD 75a306df)
		   rawhtml TIDAK dihormati oleh render GridSection, HTML string
		   di-escape dan tampil sebagai teks mentah (bukti screenshot v23).
		   Ganti dengan override render() yang mengembalikan ELEMEN DOM
		   sungguhan (E()), bukan string. */
		o = s.option(form.DummyValue, '_target_badge', _('Target'));
		o.editable = true; /* tanpa ini GridSection hanya render teks "none" (bug sama seperti Latency, 2026-12-23) */
		/* v1.0.0-23: JANGAN pakai this.map.get — form.Map di LuCI build ini
		   (HEAD 75a306df) TIDAK punya method get; v22 crash di sini
		   (TypeError, halaman Rules blank). Pakai uci.get — Map sudah
		   me-load config saat render, jadi nilainya tersedia. */
		o.render = function(sid) {
			var target = uci.get('tunnel-multiwan', sid, 'target') || '';
			var extra = uci.get('tunnel-multiwan', sid, 'wan') || uci.get('tunnel-multiwan', sid, 'node') || '';
			var label = '', bg = '#eef2f6', fg = '#5d6b7a';
			if (target === 'wan-direct') { label = _('Direct'); bg = '#e2f4e9'; fg = '#1e8e4f'; }
			else if (target === 'wan-vpn') { label = _('VPN'); bg = '#ece7f8'; fg = '#6a4fb3'; }
			else if (target === 'block') { label = _('Blokir'); bg = '#fbe7e4'; fg = '#c0392b'; }
			else if (target === 'lb') { label = _('Pool LB'); bg = '#e3effa'; fg = '#1668b4'; }
			else if (target === 'node') { label = _('Node'); bg = '#eef2f6'; fg = '#5d6b7a'; }
			else { label = target; }
			var text = label + (extra ? ' · ' + extra : '');
			return E('span', {
				'style': 'display:inline-block;font-size:11px;font-weight:700;' +
					'padding:.12rem .5rem;border-radius:20px;white-space:nowrap;' +
					'background:' + bg + ';color:' + fg
			}, [ text ]);
		};

		o = s.option(form.Value, 'wan', _('WAN'));
		o.placeholder = 'wan2';
		o.modalonly = true;
		o.depends('target', 'wan-direct');
		o.depends('target', 'wan-vpn');

		o = s.option(form.Value, 'node', _('Node'));
		o.placeholder = 'n1';
		o.modalonly = true;
		o.depends('target', 'node');

		o = s.option(form.Flag, 'enabled', _('Aktif'));
		o.default = '1';
		o.editable = true;

		/* Tombol Naik / Turun per baris: geser urutan rule di UCI,
		   lalu reload service dan muat ulang halaman. */
		var self = this;
		var move = function(sid, dir) {
			return fs.exec('/usr/libexec/tunnel-multiwan/uci-move.sh', [sid, dir]).then(function() {
				return fs.exec('/etc/init.d/tunnel-multiwan', ['reload']);
			}).then(function() {
				location.reload();
			}).catch(function(err) {
				ui.addNotification(null,
					E('p', _('Gagal memindah rule: %s').format(String((err && err.message) || err))), 'warning');
			});
		};

		o = s.option(form.Button, '_up', _('Naik'));
		o.inputtitle = _('Naik');
		o.inputstyle = 'apply';
		o.editable = true; /* tanpa ini GridSection hanya render teks "none" (form.js renderChildren) */
		o.onclick = function(ev, sid) { return move(sid, 'up'); };

		o = s.option(form.Button, '_down', _('Turun'));
		o.inputtitle = _('Turun');
		o.inputstyle = 'apply';
		o.editable = true; /* tanpa ini GridSection hanya render teks "none" (form.js renderChildren) */
		o.onclick = function(ev, sid) { return move(sid, 'down'); };

		return m.render();
	}
});
