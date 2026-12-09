'use strict';
'require view';
'require form';
'require fs';
'require ui';

return view.extend({
	render: function() {
		var m, s, o;

		m = new form.Map('tunnel-multiwan', _('Node'),
			_('Daftar node tunnel (VLESS / VMess / Trojan / Shadowsocks). ' +
			  'Node dipakai oleh WAN dengan mode vpn atau dual, atau langsung oleh rule dengan target node.'));

		s = m.section(form.GridSection, 'node', _('Node'));
		s.addremove = true;
		s.anonymous = false;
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

		o = s.option(form.Value, 'uuid', _('UUID'));
		o.placeholder = _('UUID untuk VLESS / VMess');
		o.modalonly = true;

		o = s.option(form.Value, 'password', _('Password'));
		o.password = true;
		o.placeholder = _('Password untuk Trojan / Shadowsocks');
		o.modalonly = true;

		o = s.option(form.Value, 'method', _('Method'));
		o.placeholder = 'aes-256-gcm';
		o.modalonly = true;

		o = s.option(form.Value, 'flow', _('Flow'));
		o.placeholder = 'xtls-rprx-vision';
		o.modalonly = true;

		o = s.option(form.Flag, 'tls', _('TLS'));
		o.default = '1';
		o.modalonly = true;

		o = s.option(form.ListValue, 'transport', _('Transport'));
		o.value('tcp', 'TCP');
		o.value('ws', 'WebSocket');
		o.value('grpc', 'gRPC');
		o.value('httpupgrade', 'HTTPUpgrade');
		o.default = 'tcp';
		o.modalonly = true;

		o = s.option(form.Value, 'sni', _('SNI'));
		o.placeholder = _('Kosong = sama dengan alamat');
		o.modalonly = true;

		o = s.option(form.Value, 'alpn', _('ALPN'));
		o.placeholder = 'h2,http/1.1';
		o.modalonly = true;

		o = s.option(form.Value, 'ws_path', _('Path WS'));
		o.placeholder = '/';
		o.modalonly = true;

		o = s.option(form.Value, 'ws_host', _('Host WS'));
		o.modalonly = true;

		o = s.option(form.Value, 'grpc_service', _('Service gRPC'));
		o.modalonly = true;

		o = s.option(form.Flag, 'enabled', _('Aktif'));
		o.default = '1';
		o.editable = true;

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

		return m.render().then(function(mapNode) {
			return E('div', [ importBtn, mapNode ]);
		});
	}
});
