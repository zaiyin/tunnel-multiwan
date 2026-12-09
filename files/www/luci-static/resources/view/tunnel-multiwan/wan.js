'use strict';
'require view';
'require form';
'require uci';

return view.extend({
	load: function() {
		return uci.load('tunnel-multiwan');
	},

	render: function() {
		var m, s, o;

		m = new form.Map('tunnel-multiwan', _('WAN & Load Balance'),
			_('Setiap WAN punya satu jalur direct dan/atau satu jalur VPN lewat node. ' +
			  'WAN yang dicentang "Masuk pool LB" ikut membagi trafik secara merata (round-robin).'));

		s = m.section(form.GridSection, 'wan', _('WAN'));
		s.addremove = true;
		s.anonymous = false;
		s.sortable = false;

		o = s.option(form.Value, 'interface', _('Interface'));
		o.rmempty = false;
		o.placeholder = 'wan';

		o = s.option(form.ListValue, 'mode', _('Mode'));
		o.value('direct', _('Direct (tanpa tunnel)'));
		o.value('vpn', _('VPN (lewat node)'));
		o.value('dual', _('Dual (direct + VPN)'));
		o.default = 'direct';
		o.rmempty = false;

		o = s.option(form.Value, 'node', _('Node'));
		o.placeholder = 'n1';
		o.description = _('Nama section node, misal n1. Dipakai untuk mode vpn / dual.');

		o = s.option(form.Flag, 'in_lb', _('Masuk pool LB'));
		o.default = '1';
		o.editable = true;

		o = s.option(form.Value, 'mark', _('Mark'));
		o.datatype = 'uinteger';
		o.placeholder = _('Kosong = otomatis');
		o.modalonly = true;

		o = s.option(form.Value, 'table', _('Tabel routing'));
		o.datatype = 'uinteger';
		o.placeholder = _('Kosong = otomatis');
		o.modalonly = true;

		o = s.option(form.Flag, 'enabled', _('Aktif'));
		o.default = '1';
		o.editable = true;

		/* Daftar WAN yang masuk pool LB + keterangan bagi rata. */
		var pool = [];
		uci.sections('tunnel-multiwan', 'wan', function(sec) {
			if (sec.in_lb === '1' && sec.enabled !== '0')
				pool.push(sec.interface || sec['.name']);
		});

		var poolNode = E('div', { 'class': 'cbi-section' }, [
			E('h3', _('Pool Load Balance')),
			pool.length > 0
				? E('p', _('WAN di dalam pool (bagi rata / round-robin): ') + pool.join(', ') + '.')
				: E('p', _('Belum ada WAN di dalam pool. Centang "Masuk pool LB" pada WAN yang ingin ikut.')),
			E('p', _('Trafik yang masuk pool dibagi rata antar WAN di pool, bergiliran per koneksi (round-robin). ' +
				'Satu koneksi panjang (misal satu unduhan besar) tetap lewat satu WAN sampai selesai. ' +
				'WAN dengan mode direct menyumbang jalur direct-nya, WAN dual menyumbang jalur direct dan VPN-nya.'))
		]);

		return m.render().then(function(mapNode) {
			return E('div', [ mapNode, poolNode ]);
		});
	}
});
