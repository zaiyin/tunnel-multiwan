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

		/* Preset upstream (v1.0.0-22): mengisi DoH 1 dan DoH 2.
		   '_preset' BUKAN option UCI — write() di-override kosong supaya
		   tidak tersimpan ke config; hanya DoH 1/2 yang disimpan. */
		o = s.option(form.ListValue, '_preset', _('Preset upstream'));
		o.value('', _('Custom (isi manual)'));
		o.value('cloudflare', 'Cloudflare');
		o.value('google', 'Google');
		o.value('quad9', 'Quad9');
		o.default = '';
		o.rmempty = true;
		o.description = _('Pilih preset untuk mengisi DoH 1 dan DoH 2 di bawah, lalu Save & Apply.');
		o.write = function() {};
		o.onchange = function(ev, sid, value) {
			var presets = {
				cloudflare: ['https://cloudflare-dns.com/dns-query', 'https://dns.cloudflare.com/dns-query'],
				google: ['https://dns.google/dns-query', 'https://dns.google.com/dns-query'],
				quad9: ['https://dns.quad9.net/dns-query', 'https://dns10.quad9.net/dns-query']
			};
			var pair = presets[value];
			if (!pair)
				return;
			/* Guard anti-ganda: bila handler terpanggil dua kali untuk
			   preset yang sama (banner notifikasi ganda di v22),
			   panggilan kedua diabaikan. */
			if (this._lastPreset === value)
				return;
			this._lastPreset = value;
			/* Isi lewat API widget LuCI — JANGAN tebak ID DOM. Cara v22
			   (getElementById 'widget.tunnel-multiwan.dns.<opt>') SALAH:
			   ID input sebenarnya 'widget.cbid.tunnel-multiwan.dns.<opt>'
			   (cbid = 'cbid.<config>.<section>.<option>'); fallback
			   querySelector('[id$=".dns.<opt>"]') malah kena frame <div>
			   (id-nya juga berakhiran .dns.<opt> dan muncul duluan di
			   DOM), sehingga nilai input tidak pernah berubah. Di sini:
			   map.lookupOption -> option -> getUIElement -> widget
			   (ui.Textfield) -> setValue + dispatch 'change' pada input,
			   supaya data-changed/widget-change jalan dan formvalue()
			   (yang dibaca saat Save & Apply) mengembalikan nilai baru. */
			var self = this;
			var filled = 0;
			['doh', 'doh2'].forEach(function(opt, idx) {
				var res = null;
				try { res = self.map.lookupOption(opt, sid); } catch (e) { res = null; }
				var optObj = res && res[0];
				var widget = optObj ? optObj.getUIElement(sid) : null;
				if (widget && typeof widget.setValue === 'function') {
					widget.setValue(pair[idx]);
					var input = widget.node ? widget.node.querySelector('input') : null;
					if (input)
						input.dispatchEvent(new Event('change', { bubbles: true }));
					filled++;
				}
			});
			if (filled === 2)
				ui.addNotification(null,
					E('p', _('DoH 1 dan DoH 2 diisi dari preset %s. Klik Save & Apply untuk menyimpan.').format(value)), 'info');
			else
				ui.addNotification(null,
					E('p', _('Preset tidak dapat mengisi DoH 1/2 (widget tidak ditemukan).')), 'warning');
		};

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
