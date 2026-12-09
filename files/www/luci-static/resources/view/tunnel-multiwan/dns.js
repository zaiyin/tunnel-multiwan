'use strict';
'require view';
'require form';
'require fs';
'require ui';

return view.extend({
	render: function() {
		var m, s, o;

		m = new form.Map('tunnel-multiwan', _('DNS'),
			_('DNS LAN diteruskan lewat tunnel Xray (anti-bocor): query dari LAN masuk ke dnsmasq, ' +
			  'lalu diteruskan ke server DoH lewat tunnel terenkripsi, sehingga ISP hanya melihat trafik tunnel. ' +
			  'DoH dipakai untuk resolusi internal Xray (nama node dan target tunnel).'));

		s = m.section(form.NamedSection, 'dns', _('Pengaturan DNS'));

		o = s.option(form.Value, 'doh', _('DoH 1'));
		o.placeholder = 'https://dns.google/dns-query';
		o.rmempty = false;

		o = s.option(form.Value, 'doh2', _('DoH 2'));
		o.placeholder = 'https://cloudflare-dns.com/dns-query';

		o = s.option(form.Flag, 'block_port53', _('Blokir port 53 ke luar'));
		o.default = '1';
		o.description = _('Blokir query DNS port 53 langsung ke resolver luar, supaya tidak ada yang lolos dari tunnel.');

		o = s.option(form.Flag, 'redirect_lan53', _('Redirect port 53 LAN'));
		o.default = '1';
		o.description = _('Arahkan query DNS port 53 dari LAN ke DNS Xray (anti-bocor).');

		o = s.option(form.Flag, 'enabled', _('Aktif'));
		o.default = '1';

		var resultBox = E('pre', { 'id': 'tmw-dns-result', 'style': 'max-height:300px; overflow:auto' },
			_('Belum ada hasil tes.'));

		var testBtn = E('button', {
			'class': 'btn cbi-button cbi-button-apply',
			'style': 'margin-bottom:1em',
			'click': function() {
				resultBox.textContent = _('Memeriksa DNS…');
				fs.exec('/etc/init.d/tunnel-multiwan', ['dns-test']).then(function(res) {
					var out = (typeof res === 'string') ? res : (res.stdout || '');
					var result = null;
					try { result = JSON.parse(out); } catch (e) { result = null; }
					if (result) {
						var lines = [
							_('Aturan nftables: ') + (result.nft_ok ? 'OK' : _('Tidak OK')),
							_('dnsmasq: ') + (result.dnsmasq_ok ? 'OK' : _('Tidak OK')),
							_('Resolusi: ') + (result.resolve_ok ? 'OK' : _('Gagal')),
							_('IP hasil resolusi: ') + (result.resolved_ip || '-')
						];
						if (result.notes && result.notes.length > 0)
							lines.push(_('Catatan: ') + result.notes.join('; '));
						resultBox.textContent = lines.join('\n');
						if (!result.resolve_ok)
							ui.addNotification(null, E('p', _('Tes DNS: resolusi gagal.')), 'warning');
					} else {
						resultBox.textContent = out || _('Tes DNS tidak menghasilkan output.');
					}
				}).catch(function(err) {
					resultBox.textContent = _('Tes DNS gagal: ') + String((err && err.message) || err);
				});
			}
		}, _('Periksa DNS'));

		return m.render().then(function(mapNode) {
			return E('div', [
				mapNode,
				E('div', { 'class': 'cbi-section' }, [
					E('h3', _('Tes DNS')),
					testBtn,
					resultBox
				])
			]);
		});
	}
});
