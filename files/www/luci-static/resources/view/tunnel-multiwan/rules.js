'use strict';
'require view';
'require form';
'require fs';
'require ui';

return view.extend({
	render: function() {
		var m, s, o;

		m = new form.Map('tunnel-multiwan', _('Rules'),
			_('Urutan = urutan evaluasi, first match wins. ' +
			  'Rule pertama yang cocok menentukan jalur trafik; rule di bawahnya tidak diperiksa lagi.'));

		s = m.section(form.GridSection, 'rule', _('Rules'));
		s.addremove = true;
		s.anonymous = false;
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

		o = s.option(form.DynamicList, 'domain', _('Domain'));
		o.placeholder = 'bca.co.id';
		o.modalonly = true;

		o = s.option(form.ListValue, 'geosite', _('Geosite'));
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

		o = s.option(form.Value, 'custom_geosite', _('Geosite manual'));
		o.placeholder = 'category-bank-id';
		o.modalonly = true;
		o.depends('geosite', 'custom');

		o = s.option(form.ListValue, 'geoip', _('GeoIP'));
		o.value('private', 'private — ' + _('IP privat (10/8, 172.16/12, 192.168/16)'));
		o.value('id', 'id — ' + _('Indonesia'));
		o.value('sg', 'sg — ' + _('Singapura'));
		o.value('jp', 'jp — ' + _('Jepang'));
		o.value('us', 'us — ' + _('Amerika Serikat'));
		o.value('cn', 'cn — ' + _('Tiongkok'));
		o.value('custom', _('Lainnya (ketik manual)'));
		o.modalonly = true;

		o = s.option(form.Value, 'custom_geoip', _('GeoIP manual'));
		o.placeholder = 'id';
		o.modalonly = true;
		o.depends('geoip', 'custom');

		o = s.option(form.DynamicList, 'ip', _('IP'));
		o.placeholder = '10.0.0.0/8';
		o.modalonly = true;

		o = s.option(form.Value, 'port', _('Port tujuan'));
		o.placeholder = '27015-27030';
		o.modalonly = true;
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

		o = s.option(form.Value, 'wan', _('WAN'));
		o.placeholder = 'wan2';
		o.modalonly = true;

		o = s.option(form.Value, 'node', _('Node'));
		o.placeholder = 'n1';
		o.modalonly = true;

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
