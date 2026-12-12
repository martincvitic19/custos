'use strict';
'require view';
'require form';
'require uci';
'require ui';
'require custos.common as cu';

return view.extend({
	load() {
		return Promise.all([ cu.hosts(), uci.load('custos') ]);
	},

	render([ res ]) {
		const hosts = res?.hosts || [];
		const m = new form.Map('custos', _('Devices'),
			_('Give family devices a name, so <em>Home</em> and <em>Activity</em> show who looked something up. Every device on the network is filtered the same way, listed here or not, so new phones and guests are filtered from the first minute.') + '<br>' +
			_('Devices are recognised by their MAC address. Phones use a random ("private") Wi-Fi address per network by default; it stays the same for your home network unless you forget the network on the phone.'));

		const s = m.section(form.GridSection, 'device', _('Your devices'));
		s.addremove = true;
		s.anonymous = true;
		s.nodescriptions = true;
		s.addbtntitle = _('Add device');

		let o = s.option(form.Value, 'name', _('Name'));
		o.rmempty = false;
		o.placeholder = _('e.g. Kid tablet');
		/* No apostrophe: a curfew rule cannot carry it. Unique: AdGuard Home
		 * keeps one client per name. Not an IP address (read as one). */
		o.validate = function(sid, v) {
			if (!/^[A-Za-z0-9 ._-]{1,32}$/.test(v || ''))
				return _('1–32 letters, digits, spaces, . _ -');
			if (/^[0-9.]+$/.test(v))
				return _('Not just digits and dots');
			const dup = L.toArray(uci.sections('custos', 'device')).some((d) => d['.name'] != sid && d.name == v);
			return dup ? _('Another device already has this name') : true;
		};

		o = s.option(form.Value, 'mac', _('Device'), _('Pick a device that is online, or type its MAC address.'));
		o.datatype = 'macaddr';
		o.rmempty = false;
		hosts.sort((a, b) => (a.hostname || a.mac).localeCompare(b.hostname || b.mac)).forEach((h) =>
			o.value(h.mac, '%h (%h%h)'.format(h.hostname || h.name || _('unknown'), h.ip ? h.ip + ', ' : '', h.mac)));

		o = s.option(form.Value, 'tailscale_ip', _('Tailscale address'),
			_('Only for phones with protection on the go (VPN tab): the 100.x address of the phone in your tailnet (Tailscale admin console → Machines). Curfews and the device name then also work on mobile data, and the phone may use Tailscale at home.'));
		o.datatype = 'ip4addr("nomask")';
		o.placeholder = _('optional, e.g. 100.101.1.5');
		o.validate = (sid, v) => (!v || /^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d{1,3}\.\d{1,3}$/.test(v)) || _('A Tailscale address: 100.64.x.x – 100.127.x.x');

		const known = new Set(L.toArray(uci.sections('custos', 'device')).map((d) => (d.mac || '').toLowerCase()));
		const unknown = hosts.filter((h) => h.ip && !known.has(h.mac));

		return m.render().then((node) => E([], [
			cu.style(),
			node,
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Other devices on the network')),
				E('p', { 'class': 'cu-small' }, _('Not named: filtered like every device, but curfews only reach them with <em>Unnamed too</em> (Curfew tab). <em>private MAC</em>: a random Wi-Fi address; a phone that shows up here again under a new one is a device you named before with its old address.')),
				unknown.length ? E('table', { 'class': 'table' }, [
					E('tr', { 'class': 'tr table-titles' }, [
						E('th', { 'class': 'th' }, _('Name')), E('th', { 'class': 'th' }, _('IP address')), E('th', { 'class': 'th' }, _('MAC address')), E('th', { 'class': 'th' }, '')
					])
				].concat(unknown.map((h) => E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, cu.esc(h.hostname || '–')),
					E('td', { 'class': 'td' }, cu.esc(h.ip)),
					E('td', { 'class': 'td' }, [ cu.esc(h.mac), cu.privateMac(h.mac) ? E('span', { 'class': 'cu-small cu-warn', 'title': _('Locally administered (random) address') }, ' · ' + _('private MAC')) : '' ]),
					E('td', { 'class': 'td', 'style': 'text-align:right' }, E('button', {
						'class': 'btn cbi-button-add',
						'title': _('Add this device to Your devices under a name from its host name, and apply'),
						'click': ui.createHandlerFn(this, () => this.nameIt(h))
					}, _('Name it')))
				])))) : E('p', { 'class': 'cu-small' }, _('None – every device seen is listed above.'))
			])
		]));
	},

	/* One click: a device section named after the host name (made unique,
	 * only characters a curfew rule accepts), saved and applied. */
	nameIt(h) {
		const used = new Set(L.toArray(uci.sections('custos', 'device')).map((d) => d.name));
		const base = (h.hostname || '').replace(/\.lan$/, '').replace(/[^A-Za-z0-9 ._-]+/g, '-').replace(/^[-.]+|[-.]+$/g, '').slice(0, 28)
			|| ('Device ' + h.mac.replace(/:/g, '').slice(-6));
		let name = base;
		for (let i = 2; used.has(name); i++)
			name = base.slice(0, 28) + ' ' + i;
		const sid = uci.add('custos', 'device');
		uci.set('custos', sid, 'name', name);
		uci.set('custos', sid, 'mac', h.mac);
		return uci.save().then(() => ui.changes.apply(true));
	}
});
