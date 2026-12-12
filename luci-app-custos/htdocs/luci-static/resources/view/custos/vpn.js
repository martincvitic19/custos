'use strict';
'require view';
'require form';
'require uci';
'require ui';
'require dom';
'require custos.common as cu';

return view.extend({
	load() {
		return Promise.all([ uci.load('custos'), cu.vpnStatus().catch(() => ({})).then((v) => this.vpn = v) ]);
	},

	render() {
		const m = new form.Map('custos', _('VPN'),
			_('Protection on the go: family phones send their DNS lookups through Tailscale to Custos, also on mobile data, so block lists, SafeSearch and curfews still apply. Only DNS goes through the tunnel; everything else leaves the phone directly. From the tailnet, only the DNS server of Custos is reachable – not your home network.'));
		if (!this.vpn?.installed)
			return E([], [ cu.style(), E('h2', {}, _('VPN')), E('p', { 'class': 'cu-warn' }, _('The tailscale package is not installed in this image.')) ]);

		const s = m.section(form.NamedSection, 'vpn', 'vpn', _('Protection on the go (Tailscale)'),
			_('Switch on, <em>Save & Apply</em>, then log in below.'));
		s.addremove = false;
		let o = s.option(form.Flag, 'enabled', _('Enable'));
		o.rmempty = false;

		o = s.option(form.Flag, 'ipv6_direct', _('Direct IPv6 connection (advanced)'),
			_('Off (recommended): phones reach Custos through a Tailscale relay (DERP) unless a direct path is found; DNS is small, the relay is fine. On: Custos takes a global IPv6 address from the ISP router (no IPv6 is announced from here, no ISP DNS is used), so a phone with IPv6 on mobile data can connect directly. From the internet only UDP %s is open over IPv6; SSH, the web interface and DNS are not. Needs a pinhole on the ISP router: allow incoming UDP %s to the IPv6 address of Custos shown below. Without IPv6 from your ISP this does nothing.').format('41641', '41641'));
		o.rmempty = false;
		o.depends('enabled', '1');
		const vpn = this.renderVpn(this.vpn);

		return m.render().then((node) => E([], [ cu.style(), node, vpn ]));
	},

	renderVpn(v) {
		const out = E('div', {});
		const show = (r) => {
			const ips = (r.ips || []).join(', ');
			const peers = (r.peers || []).filter((p) => p.online);
			const conn = (p) => p.conn == 'direct' ? _('direct') + (p.ipv6 ? ' (IPv6)' : ' (IPv4)')
				: (p.conn == 'relay' ? _('relay (%s)').format(cu.esc(p.relay)) : _('idle'));
			dom.content(out, [
				E('p', {}, [ cu.mark(r.state == 'Running', _('State: %s').format(cu.esc(r.state || '?')), r.state == 'NeedsLogin'),
					ips ? E('span', { 'class': 'cu-small' }, ' · ' + _('tailnet address %s').format(cu.esc(ips))) : '' ]),
				r.ipv6_direct ? E('p', { 'class': 'cu-small' }, (r.ipv6 || []).length
					? _('IPv6 address of Custos (for the pinhole): %s').format(cu.esc(r.ipv6.join(', ')))
					: _('No global IPv6 address from the ISP router (yet): Tailscale uses relays.')) : '',
				peers.length ? E('table', { 'class': 'cu-tbl' }, peers.map((p) => E('tr', {}, [
					E('td', {}, cu.esc(p.name)), E('td', { 'class': 'cu-small' }, cu.esc((p.ips || [])[0])),
					E('td', {}, E('span', { 'class': p.conn == 'direct' ? 'cu-ok' : 'cu-small' }, conn(p)))
				]))) : '',
				r.auth_url ? E('p', {}, [ _('Log in: '), E('a', { 'href': r.auth_url, 'target': '_blank', 'rel': 'noreferrer' }, cu.esc(r.auth_url)) ]) : '',
				(r.enabled && r.state != 'Running') ? E('button', { 'class': 'btn cbi-button-action', 'click': ui.createHandlerFn(this, () => this.login(show)) }, _('Log in to Tailscale')) : '',
				E('div', { 'class': 'cu-small' }, [
					E('p', {}, _('In the Tailscale admin console:')),
					E('ol', {}, [
						E('li', {}, _('Machines → custos → ⋯ → Disable key expiry.')),
						E('li', {}, _('DNS → Nameservers → Add nameserver → Custom: %s, and switch on <em>Override local DNS</em>.').format(cu.esc((r.ips || [])[0] || _('the tailnet address of Custos')))),
						E('li', {}, _('On each phone: Tailscale app, log in to the same tailnet, keep it connected (no exit node needed).')),
						E('li', {}, _('Devices tab: enter the 100.x address of each phone under <em>Tailscale address</em>, so its curfews also apply on mobile data.')),
						E('li', {}, _('For children: always-on VPN with "block connections without VPN", on a managed phone (MDM) so the child cannot switch it off or join another tailnet.'))
					])
				])
			]);
		};
		show(v);
		return E('div', { 'class': 'cbi-section' }, [ E('h3', {}, _('Tailscale status')), out ]);
	},

	login(show) {
		return cu.vpnLogin().then((r) => {
			if (r?.error)
				return ui.addNotification(null, E('p', _('Tailscale: %s').format(cu.esc(r.error))), 'warning');
			if (r.auth_url || r.state == 'Running')
				return cu.vpnStatus().then((v) => show(Object.assign(v, { auth_url: r.auth_url })));
			/* tailscale up needs a moment to get the login URL */
			return new Promise((res) => window.setTimeout(res, 3000)).then(() => this.login(show));
		});
	}
});
