// SPDX-License-Identifier: GPL-2.0-only
// Unit tests for the pure functions of lib.uc.
//   ucode -L <dir with custos.uc and uci.uc> tests/unit.uc
'use strict';

import * as cu from 'custos';

let failed = 0, total = 0;
function eq(name, got, want) {
	total++;
	if (sprintf('%J', got) != sprintf('%J', want)) {
		failed++;
		warn(`FAIL ${name}: got ${sprintf('%J', got)}, want ${sprintf('%J', want)}\n`);
	}
}
// ucode localtime(): Monday = 1 ... Sunday = 7
function tm(wday, h, m) { return { wday, hour: h, min: m }; }
const MON = 1, TUE = 2, SAT = 6, SUN = 7;

// --- hhmm
eq('hhmm 21:30', cu.hhmm('21:30'), 1290);
eq('hhmm 00:00', cu.hhmm('00:00'), 0);
eq('hhmm 24:00', cu.hhmm('24:00'), null);
eq('hhmm 9:30', cu.hhmm('9:30'), null);
eq('hhmm null', cu.hhmm(null), null);

// --- same-day window, every day
let day = { start: '08:00', stop: '12:00' };
eq('day before', cu.curfew_active(day, tm(MON, 7, 59)), false);
eq('day start', cu.curfew_active(day, tm(MON, 8, 0)), true);
eq('day inside', cu.curfew_active(day, tm(SUN, 11, 59)), true);
eq('day stop is open end', cu.curfew_active(day, tm(MON, 12, 0)), false);

// --- over midnight, school nights (Sun..Thu)
let night = { start: '21:30', stop: '06:30', day: [ 'sun', 'mon', 'tue', 'wed', 'thu' ] };
eq('night sun 22:00', cu.curfew_active(night, tm(SUN, 22, 0)), true);
eq('night mon 03:00 (from sun)', cu.curfew_active(night, tm(MON, 3, 0)), true);
eq('night mon 06:30 end', cu.curfew_active(night, tm(MON, 6, 30)), false);
eq('night fri 22:00 (not listed)', cu.curfew_active(night, tm(5, 22, 0)), false);
eq('night fri 03:00 (from thu)', cu.curfew_active(night, tm(5, 3, 0)), true);
eq('night sat 03:00 (from fri, not listed)', cu.curfew_active(night, tm(SAT, 3, 0)), false);
eq('night sun 03:00 (from sat, not listed)', cu.curfew_active(night, tm(SUN, 3, 0)), false);
eq('night tue 21:29', cu.curfew_active(night, tm(TUE, 21, 29)), false);
eq('POSIX sunday 0', cu.curfew_active(night, tm(0, 22, 0)), true);

// --- broken / degenerate
eq('start == stop', cu.curfew_active({ start: '10:00', stop: '10:00' }, tm(MON, 10, 0)), false);
eq('bad start', cu.curfew_active({ start: '25:00', stop: '06:00' }, tm(MON, 3, 0)), false);
eq('unknown days only = every day', cu.curfew_active({ start: '00:00', stop: '23:59', day: [ 'xyz' ] }, tm(SAT, 12, 0)), true);
eq('single string day', cu.curfew_active({ start: '00:00', stop: '23:59', day: 'mon' }, tm(TUE, 12, 0)), false);

// --- client names
eq('name ok', cu.client_name_ok('Kid tablet'), true);
eq('name quote', cu.client_name_ok("Kid's"), false);
eq('name comma', cu.client_name_ok('a,b'), false);
eq('name pipe', cu.client_name_ok('a|b'), false);

// --- rules
let devs = [ { section: 'd1', name: 'Kid tablet', mac: 'aa' }, { section: 'd2', name: "Bad'name", mac: 'bb' },
	{ section: 'd3', name: 'Offline', mac: 'cc' } ];
let ips = { aa: '192.168.0.101', bb: '192.168.0.102' };
let r = cu.curfew_rules([
	{ '.name': 'c1', name: 'Night', start: '00:00', stop: '23:59', device: [ 'd1', 'd2', 'd3', 'gone' ] },
	{ '.name': 'c2', name: 'Off', enabled: '0', start: '00:00', stop: '23:59', device: [ 'd1' ] },
	{ '.name': 'c3', start: '00:00', stop: '23:59', device: 'd2' }
], devs, (m) => ips[m], tm(MON, 12, 0));
eq('rules', r.rules, [
	"||*^$client='Kid tablet'|192.168.0.101,important",
	'||*^$client=192.168.0.102,important',
	"||*^$client='Offline',important",
	'||*^$client=192.168.0.102,important'
]);
eq('active', r.active, [ { name: 'Night', devices: [ 'Kid tablet', "Bad'name", 'Offline' ] },
	{ name: 'c3', devices: [ "Bad'name" ] } ]);

// --- fail closed: clock unknown -> every enabled curfew is open
let rc = cu.curfew_rules([
	{ '.name': 'c1', name: 'Night', start: '21:00', stop: '06:00', day: [ 'mon' ], device: [ 'd1' ] },
	{ '.name': 'c2', name: 'Off', enabled: '0', start: '21:00', stop: '06:00', device: [ 'd2' ] },
	{ '.name': 'c3', name: 'Broken', start: '25:00', stop: '06:00', device: [ 'd2' ] }
], devs, (m) => ips[m], null);
eq('clock unknown rules', rc.rules, [ "||*^$client='Kid tablet'|192.168.0.101,important" ]);
eq('clock unknown active', rc.active, [ { name: 'Night', devices: [ 'Kid tablet' ] } ]);

// --- Tailscale addresses
eq('tailnet ok', cu.tailnet_ip('100.101.1.5'), '100.101.1.5');
eq('tailnet low', cu.tailnet_ip('100.63.1.5'), null);
eq('tailnet high', cu.tailnet_ip('100.128.1.5'), null);
eq('tailnet lan', cu.tailnet_ip('192.168.0.5'), null);
eq('tailnet junk', cu.tailnet_ip('100.101.1.5; rm'), null);
eq('tailnet null', cu.tailnet_ip(null), null);
let tdevs = [ { section: 'd1', name: 'Kid phone', mac: 'aa', ts_ip: '100.101.1.5' }, { section: 'd2', name: 'TV', mac: 'bb' } ];
let rt = cu.curfew_rules([ { '.name': 'c1', name: 'Night', start: '00:00', stop: '23:59', device: [ 'd1', 'd2' ] } ],
	tdevs, (m) => ips[m], tm(MON, 12, 0));
eq('curfew tailnet', rt.rules, [ "||*^$client='Kid phone'|192.168.0.101|100.101.1.5,important",
	"||*^$client='TV'|192.168.0.102,important" ]);
eq('client ids tailnet', cu.client_data(tdevs[0], '192.168.0.101').ids, [ 'aa', '192.168.0.101', '100.101.1.5' ]);
eq('client ids off home', cu.client_data(tdevs[0], null).ids, [ 'aa', '100.101.1.5' ]);
eq('client ids plain', cu.client_data(tdevs[1], null).ids, [ 'bb' ]);
eq('ts rules', cu.ts_rules(tdevs, (m) => ips[m]), [ "@@||tailscale.com^$client=127.0.0.1|'::1'",
	'@@||login.tailscale.com^', '@@||console.tailscale.com^',
	"@@||tailscale.com^$client='Kid phone'|192.168.0.101" ]);

// --- curfew for unnamed devices (option unknown)
let udevs = [ { section: 'd1', name: 'Kid phone', mac: 'aa', ts_ip: '100.101.1.5' }, { section: 'd2', name: 'TV', mac: 'bb' },
	{ section: 'd3', name: "Dad's", mac: 'cc' } ];
let uips = { aa: '192.168.0.101', cc: '192.168.0.103' };
let own = [ '192.168.0.14', 'fd4d:aa95:5468::1', '100.102.154.60', 'fd7a:115c:a1e0::1' ];
const UNK = "||*^$client=~'Kid phone'|~192.168.0.101|~100.101.1.5|~'TV'|~192.168.0.103|~127.0.0.1|~'::1'|~192.168.0.14|~'fd4d:aa95:5468::1'|~100.102.154.60|~'fd7a:115c:a1e0::1',important";
eq('unknown rule', cu.unknown_rule(udevs, (m) => uips[m], own), UNK);
eq('unknown rule router only', cu.unknown_rule([], (m) => null, null), "||*^$client=~127.0.0.1|~'::1',important");
eq('unknown rule junk own', cu.unknown_rule([], (m) => null, [ '127.0.0.1', 'x;y', '' ]), "||*^$client=~127.0.0.1|~'::1',important");
// named device outside its own curfew: only the unknown rule, which excludes it
let ru = cu.curfew_rules([
	{ '.name': 'c1', name: 'Night', unknown: '1', start: '21:00', stop: '06:00', device: [ 'd1' ] },
	{ '.name': 'c2', name: 'Guests', unknown: '1', start: '00:00', stop: '23:59' }
], udevs, (m) => uips[m], tm(MON, 12, 0), own);
eq('unknown outside device window', ru.rules, [ UNK ]);
eq('unknown active', ru.active, [ { name: 'Guests', devices: [], unknown: true } ]);
let ru2 = cu.curfew_rules([
	{ '.name': 'c1', name: 'Night', unknown: '1', start: '21:00', stop: '06:00', device: [ 'd1' ] }
], udevs, (m) => uips[m], tm(MON, 22, 0), own);
eq('unknown inside window', ru2.rules, [ "||*^$client='Kid phone'|192.168.0.101|100.101.1.5,important", UNK ]);
eq('unknown inside active', ru2.active, [ { name: 'Night', devices: [ 'Kid phone' ], unknown: true } ]);
eq('unknown closed window', cu.curfew_rules([ { name: 'N', unknown: '1', start: '21:00', stop: '06:00' } ], udevs, (m) => uips[m], tm(MON, 12, 0), own).rules, []);
eq('unknown disabled', cu.curfew_rules([ { name: 'N', enabled: '0', unknown: '1', start: '00:00', stop: '23:59' } ], udevs, (m) => uips[m], tm(MON, 12, 0), own).rules, []);
eq('unknown fail closed', cu.curfew_rules([ { name: 'N', unknown: '1', start: '21:00', stop: '06:00', day: [ 'sat' ] } ], udevs, (m) => uips[m], null, own).rules, [ UNK ]);
eq('unknown once for two curfews', length(cu.curfew_rules([ { name: 'A', unknown: '1', start: '00:00', stop: '23:59' }, { name: 'B', unknown: '1', start: '00:00', stop: '23:59' } ], [], (m) => null, tm(MON, 1, 0), []).rules), 1);
eq('unknown 0 unchanged', cu.curfew_rules([ { name: 'N', unknown: '0', start: '00:00', stop: '23:59', device: 'd2' } ], udevs, (m) => uips[m], tm(MON, 1, 0), own),
	{ rules: [ "||*^$client='TV',important" ], active: [ { name: 'N', devices: [ 'TV' ] } ] });
eq('kind unnamed', cu.curfew_kind(UNK), 'unnamed');
eq('kind device', cu.curfew_kind("||*^$client='TV',important"), 'device');
eq('kind list', cu.curfew_kind('||ads.example^'), null);
eq('kind ts allow', cu.curfew_kind("@@||tailscale.com^$client=127.0.0.1|'::1'"), null);
eq('kind null', cu.curfew_kind(null), null);
eq('own addrs', cu.own_addrs(`1: lo    inet 127.0.0.1/8 scope host lo\\       valid_lft forever
1: lo    inet6 ::1/128 scope host \\       valid_lft forever
4: br-lan    inet 192.168.0.14/24 brd 192.168.0.255 scope global br-lan\\ x
4: br-lan    inet6 fd4d:aa95:5468::1/60 scope global noprefixroute \\ x
4: br-lan    inet6 fe80::9683:c4ff:fe8b:4603/64 scope link \\ x
5: tailscale0    inet 100.102.154.60/32 scope global tailscale0\\ x`), [ '127.0.0.1', '::1', '192.168.0.14', 'fd4d:aa95:5468::1', '100.102.154.60' ]);

// --- Tailscale peers: direct / relay / idle
eq('ts peers', cu.ts_peers({ Peer: {
	k2: { HostName: 'phone', TailscaleIPs: [ '100.1.1.2' ], Online: true, Active: true, CurAddr: '[2a00::1]:41641', Relay: 'fra' },
	k1: { HostName: 'kid', TailscaleIPs: [ '100.1.1.1' ], Online: true, Active: true, CurAddr: '', Relay: 'fra' },
	k3: { HostName: 'laptop', Online: false, Active: false, CurAddr: '', Relay: 'fra' },
	k4: { HostName: 'pc', Online: true, Active: true, CurAddr: '1.2.3.4:41641', Relay: 'fra' } } }), [
	{ name: 'kid', ips: [ '100.1.1.1' ], online: true, conn: 'relay', ipv6: false, relay: 'fra' },
	{ name: 'laptop', ips: [], online: false, conn: 'idle', ipv6: false, relay: 'fra' },
	{ name: 'pc', ips: [], online: true, conn: 'direct', ipv6: false, relay: 'fra' },
	{ name: 'phone', ips: [ '100.1.1.2' ], online: true, conn: 'direct', ipv6: true, relay: 'fra' } ]);
eq('ts peers none', cu.ts_peers(null), []);

// --- refactored pure helpers keep the old semantics
let cat = { base: 'B/', groups: [ { lists: [ { id: 'a', name: 'HaGeZi A' }, { id: 'r', name: 'R', url: 'X/r.txt', locked: true } ] } ],
	bypass: { id: 'by', name: 'Bypass', locked: true } };
eq('id_url plain', cu.id_url(cat, 'a'), 'B/a.txt');
eq('id_url own url', cu.id_url(cat, 'r'), 'X/r.txt');
eq('id_url bypass', cu.id_url(cat, 'by'), 'B/by.txt');
eq('id_url unknown', cu.id_url(cat, 'zz'), 'B/zz.txt');
eq('list_name group', cu.list_name(cat, 'a'), 'HaGeZi A');
eq('list_name bypass', cu.list_name(cat, 'by'), 'Bypass');
eq('list_name unknown', cu.list_name(cat, 'zz'), 'HaGeZi zz');
eq('wanted', cu.wanted_lists(cat, 'a'), { 'B/a.txt': 'a', 'X/r.txt': 'r', 'B/by.txt': 'by' });
eq('owned base', cu.list_owned(cat, 'B/q.txt'), true);
eq('owned own url', cu.list_owned(cat, 'X/r.txt'), true);
eq('owned foreign', cu.list_owned(cat, 'Y/q.txt'), false);
let cr = cu.custom_rules([ 'Ok.example', 'bad one' ], [ 'locked.example', 'parent.example', 'x' ],
	(d) => d == 'locked.example', (d) => d == 'parent.example' ? [ 'kid.parent.example' ] : []);
eq('custom rules', cr.rules, [ '! Managed by Custos - edit in LuCI -> Custos -> Filtering',
	'||use-application-dns.net^', '||mask.icloud.com^', '||mask-h2.icloud.com^', '||opera-mini.net^',
	'||operamini.com^', '||ok.example^',
	'@@||parent.example^', '||kid.parent.example^$important' ]);
eq('custom refused', cr.refused, [ 'locked.example' ]);
eq('bypass locked: domain', cu.locked_match('opera-mini.net', {}), true);
eq('bypass locked: subdomain', cu.locked_match('Mini5.Opera-Mini.net', {}), true);
eq('bypass locked: lookalike', cu.locked_match('notopera-mini.net', {}), false);
eq('bypass locked: other', cu.locked_match('opera.com', {}), false);
eq('bypass below parent', cu.locked_below('net', {}), [ 'use-application-dns.net', 'opera-mini.net' ]);
eq('bypass below none', cu.locked_below('example.org', {}), []);

print(`${total - failed}/${total} passed\n`);
exit(failed ? 1 : 0);
