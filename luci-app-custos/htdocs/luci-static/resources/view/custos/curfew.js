'use strict';
'require view';
'require form';
'require uci';
'require custos.common as cu';

const DAYS = [ [ 'mon', _('Mon') ], [ 'tue', _('Tue') ], [ 'wed', _('Wed') ], [ 'thu', _('Thu') ],
	[ 'fri', _('Fri') ], [ 'sat', _('Sat') ], [ 'sun', _('Sun') ] ];
const HHMM = /^([01][0-9]|2[0-3]):[0-5][0-9]$/;

return view.extend({
	load() {
		return Promise.all([ cu.status().catch(() => ({})), uci.load('custos') ]);
	},

	render([ st ]) {
		const devices = uci.sections('custos', 'device').filter((d) => d.mac);
		const m = new form.Map('custos', _('Curfew'),
			_('Times when a device gets no internet: every name it looks up is blocked, apps and sites stop working within a minute. Connections that are already open (a running video, a call) can last a little longer. Works for the devices named under <em>Devices</em>.'));

		const open = st?.curfew?.active || [];
		const s = m.section(form.GridSection, 'curfew', _('Curfews'),
			st?.curfew?.clock === false
				? '<span class="cu-bad">' + _('The clock of this device is not synced yet (no internet / NTP, e.g. after a power cut): until it is, every device with a curfew is blocked.') + '</span>'
				: (open.length
					? _('Now active: %s').format(open.map((a) => cu.esc(a.name) + ' (' + a.devices.map(cu.esc).concat(a.unknown ? [ _('unnamed devices') ] : []).join(', ') + ')').join('; '))
					: _('No curfew is active now.')));
		s.addremove = true;
		s.anonymous = true;
		s.sortable = true;
		s.nodescriptions = true;
		s.addbtntitle = _('Add curfew');

		let o = s.option(form.Flag, 'enabled', _('On'));
		o.default = '1';
		o.rmempty = false;
		o.editable = true;

		o = s.option(form.Value, 'name', _('Name'));
		o.placeholder = _('e.g. School nights');
		o.rmempty = false;
		o.validate = (sid, v) => /^[A-Za-z0-9 ._\x27-]{1,32}$/.test(v) || _('1–32 letters, digits, spaces');

		const unknown = s.option(form.Flag, 'unknown', _('Unnamed too'),
			_('Also block devices not named in Devices: a phone that comes back with a new random (private) Wi-Fi address, a friend\x27s phone, <strong>guests too</strong>. Named devices without this curfew and this device (Custos) are never blocked by it. <strong>Name your Wi-Fi access points / mesh nodes, VoIP phone adapters, alarm and smart-home hubs, printers and NAS first</strong> (Devices tab), or they lose their internet names during the curfew – and after a power cut until the clock is synced.'));
		unknown.default = devices.length ? '0' : '1';
		unknown.rmempty = false;
		unknown.modalonly = false;

		// A MultiValue without any choice crashes LuCI (ui.Dropdown gets null)
		if (devices.length) {
			o = s.option(form.MultiValue, 'device', _('Devices'));
			devices.forEach((d) => o.value(d['.name'], d.name || d.mac));
			/* this.section: in the edit dialog the options are copies */
			o.validate = function(sid, v) {
				return (v && v.length) || this.section.formvalue(sid, 'unknown') == '1'
					? true : _('Pick at least one device (name it under Devices first), or tick Unnamed too');
			};
		}
		else {
			o = s.option(form.DummyValue, 'device', _('Devices'));
			o.cfgvalue = () => '–';
			/* without named devices only "Unnamed too" makes a curfew do
			 * anything: on by default (see unknown.default) */
		}

		o = s.option(form.MultiValue, 'day', _('Days'), _('None = every day. A curfew over midnight belongs to the day it starts.'));
		DAYS.forEach(([ id, label ]) => o.value(id, label));
		o.display_size = 7;

		o = s.option(form.Value, 'start', _('From'));
		o.placeholder = '21:30';
		o.rmempty = false;
		o.validate = (sid, v) => HHMM.test(v) || _('HH:MM, e.g. 21:30');

		o = s.option(form.Value, 'stop', _('Until'));
		o.placeholder = '06:30';
		o.rmempty = false;
		o.validate = (sid, v) => HHMM.test(v) || _('HH:MM, e.g. 06:30');

		return m.render().then((node) => E([], [
			cu.style(),
			devices.length ? '' : E('p', { 'class': 'cu-warn' }, _('No devices named yet: add them under Devices first.')),
			node
		]));
	}
});
