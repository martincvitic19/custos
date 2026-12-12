#!/usr/bin/ucode -S
// SPDX-License-Identifier: GPL-2.0-only
//
// Reconcile /etc/config/custos with the network/DHCP config and with
// AdGuard Home (REST API on loopback). Idempotent: only touches and reloads
// what actually changed. Progress/result: /var/run/custos/apply.json
//
//   apply          everything
//   apply boot     network/DHCP config only, no reloads (from uci-defaults)
//   apply retry    everything, but only if the last run failed (cron)
//   apply curfew   custom rules only, when curfews are configured (cron,
//                  every minute: opens and closes curfew windows)
'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import * as cu from 'custos';

const LISTS = cu.catalog();
const CURFEW = cu.RUNDIR + '/curfew.json';	// open curfews, for the web UI

let errors = [], changes = [];

function status(state) {
	cu.mkdirs(cu.RUNDIR);
	cu.write_json(cu.STATUS, { state, time: time(), changes, errors });
}

// Record the outcome of an AdGuard Home call that changes something.
function agh_result(r, change, what) {
	cu.agh_ok(r) ? push(changes, change) : push(errors, `${what}: ${cu.agh_err(r)}`);
}

// uci helper: set option only if different, remember that the package changed.
function uset(c, dirty, pkg, sec, opt, val) {
	let cur = c.get(pkg, sec, opt);
	if (val == null) {
		if (cur != null) {
			c.delete(pkg, sec, opt);
			dirty[pkg] = true;
		}
		return;
	}
	if (!cu.same(cur, val)) {
		c.set(pkg, sec, opt, val);
		dirty[pkg] = true;
	}
}

// Direct IPv6 (vpn.ipv6_direct): with a global address, anything on the
// internet the CPE lets through would reach this router over IPv6 as zone
// 'lan'. From global unicast addresses (2000::/3) only tailscaled's port is
// open; every other TCP/UDP port (SSH, LuCI, DNS 53/54, ...) is rejected.
// ICMPv6 stays open (neighbour discovery, path MTU); replies to connections
// of this router are let through by fw4 before these rules.
const V6_SECTIONS = {
	custos_v6_ts: [ 'rule', { name: 'Custos-IPv6-Tailscale', src: 'lan', family: 'ipv6', src_ip: [ '2000::/3' ], proto: [ 'udp' ], dest_port: cu.TS_PORT, target: 'ACCEPT' } ],
	custos_v6_deny: [ 'rule', { name: 'Custos-IPv6-no-services', src: 'lan', family: 'ipv6', src_ip: [ '2000::/3' ], proto: [ 'tcp', 'udp' ], target: 'REJECT' } ]
};

// Keep the IPv6 rules (want) or remove them; commits and reloads the
// firewall itself (not at boot). Both rules are recreated together, so the
// ACCEPT always comes before the REJECT.
function sync_v6fw(want, reload) {
	let s = cursor();
	let dirty = {};
	s.load('firewall');
	let names = keys(V6_SECTIONS);
	if (want) {
		if (length(filter(names, (n) => s.get('firewall', n) != V6_SECTIONS[n][0]))) {
			for (let n in names)
				if (s.get('firewall', n))
					s.delete('firewall', n);
			for (let n in names)
				s.set('firewall', n, V6_SECTIONS[n][0]);
			dirty.firewall = true;
		}
		for (let n in names)
			for (let k, v in V6_SECTIONS[n][1])
				uset(s, dirty, 'firewall', n, k, v);
	}
	else
		for (let n in names)
			if (s.get('firewall', n)) {
				s.delete('firewall', n);
				dirty.firewall = true;
			}
	if (dirty.firewall) {
		s.commit('firewall');
		push(changes, 'uci: firewall (IPv6)');
		if (reload)
			system('/etc/init.d/firewall reload >/dev/null 2>&1');
	}
}

// Is network.lan6 the one Custos made (and may remove)?
function own_lan6(s, br) {
	return s.get('network', 'lan6') == 'interface' && s.get('network', 'lan6', 'device') == br &&
		s.get('network', 'lan6', 'proto') == 'dhcpv6' && s.get('network', 'lan6', 'reqprefix') == 'no' &&
		s.get('network', 'lan6', 'peerdns') == '0';
}

// --- Network: one network with the ISP router ------------------------------
//
// Both ports join br-lan, so it does not matter which one the ISP router's
// cable is in. The ISP router stays the gateway; this router only answers
// DHCP (gateway = ISP router, DNS = this router) and DNS.
function sync_network(c, boot) {
	let s = cursor();
	let dirty = {};
	s.load('network');
	s.load('dhcp');
	s.load('system');

	let conn = c.get_all('custos', 'connection') ?? {};
	let ip = conn.ipaddr ?? '192.168.0.14/24';
	if (index(ip, '/') < 0)
		ip += '/24';
	let gw = conn.gateway ?? '192.168.0.1';

	let br = s.get('network', 'lan', 'device') ?? 'br-lan';
	let wan = s.get('network', 'wan', 'device');
	s.foreach('network', 'device', (d) => {
		if (d.name != br || d.type != 'bridge' || !wan)
			return;
		let ports = cu.as_list(d.ports);
		if (!(wan in ports))
			uset(s, dirty, 'network', d['.name'], 'ports', [ ...ports, wan ]);
	});

	uset(s, dirty, 'network', 'lan', 'proto', 'static');
	uset(s, dirty, 'network', 'lan', 'netmask', null);
	uset(s, dirty, 'network', 'lan', 'ipaddr', [ ip ]);
	uset(s, dirty, 'network', 'lan', 'gateway', gw);
	uset(s, dirty, 'network', 'lan', 'dns', cu.SELF_DNS);
	for (let i in [ 'wan', 'wan6' ])
		if (s.get('network', i) == 'interface')
			uset(s, dirty, 'network', i, 'disabled', '1');

	// DHCP: gateway = ISP router; no IPv6 RA/DHCPv6 from here (the ISP
	// router routes IPv6, so it is the one to announce it).
	let opts = filter(cu.as_list(s.get('dhcp', 'lan', 'dhcp_option')), (o) => !match(o, /^3,/));
	uset(s, dirty, 'dhcp', 'lan', 'dhcp_option', [ ...opts, '3,' + gw ]);
	uset(s, dirty, 'dhcp', 'lan', 'ra', 'disabled');
	uset(s, dirty, 'dhcp', 'lan', 'dhcpv6', 'disabled');

	// Direct IPv6 for Tailscale (option vpn.ipv6_direct, off by default):
	// a stable global address on br-lan from the ISP router, for the pinhole
	// on the CPE: SLAAC by odhcp6c with the interface id of the link-local
	// address (EUI-64 from the MAC, no privacy addresses), or DHCPv6. No ISP DNS
	// (peerdns 0), no prefix, and still no RA/DHCPv6 from here (dhcp.lan
	// above; odhcpd has no section for lan6). The firewall rules come first
	// when switching on and go last when switching off, so the address never
	// exists without them. Only with Tailscale installed (the rules are for it).
	let v6 = cu.v6_wanted(c);
	if (v6) {
		sync_v6fw(true, !boot);
		if (s.get('network', 'lan6') != 'interface') {
			s.set('network', 'lan6', 'interface');
			dirty.network = true;
		}
		for (let k, v in { device: br, proto: 'dhcpv6', reqaddress: 'try', reqprefix: 'no', peerdns: '0' })
			uset(s, dirty, 'network', 'lan6', k, v);
	}
	else if (own_lan6(s, br)) {
		s.delete('network', 'lan6');
		dirty.network = true;
	}

	let ntp = null;
	s.foreach('system', 'timeserver', (t) => { if (t['.name'] == 'ntp') ntp = t; });
	if (ntp && !(cu.NTP_IP in cu.as_list(ntp.server)))
		uset(s, dirty, 'system', 'ntp', 'server', [ ...cu.as_list(ntp.server), cu.NTP_IP ]);

	for (let p in keys(dirty)) {
		s.commit(p);
		push(changes, `uci: ${p}`);
	}
	if (boot) {
		if (!v6)
			sync_v6fw(false, false);
		return;
	}
	if (dirty.system)
		system('/etc/init.d/sysntpd restart >/dev/null 2>&1');
	if (dirty.network)
		system('/etc/init.d/network reload');
	if (!v6)
		sync_v6fw(false, true);
	if (dirty.dhcp)
		system('/etc/init.d/dnsmasq restart; /etc/init.d/odhcpd restart');
}

// --- Tailscale: protection on the go ----------------------------------------
//
// Family phones send their DNS lookups through Tailscale to this router, so
// filtering and curfews follow them onto mobile data. Only DNS goes through
// the tunnel; everything else leaves the phone directly. fw4 is the only
// firewall (tailscaled runs with --netfilter-mode=off):
//  - zone 'tailscale' (tailscale0): input only DNS and ping on this router,
//    no forwarding at all (not an exit node, no routes to the home LAN)
// No admin (SSH/LuCI) over the tailnet.
const TS_SECTIONS = {
	custos_ts: [ 'zone', { name: 'tailscale', device: [ 'tailscale0' ], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT' } ],
	custos_ts_dns: [ 'rule', { name: 'Custos-Tailscale-DNS', src: 'tailscale', proto: [ 'tcp', 'udp' ], dest_port: '53', target: 'ACCEPT' } ],
	custos_ts_icmp: [ 'rule', { name: 'Custos-Tailscale-ICMP', src: 'tailscale', proto: 'icmp', family: 'ipv4', target: 'ACCEPT' } ]
};
// Sections of the exit node of Custos 1.0.1-r1..r3, removed on sight.
const TS_OLD = [ 'custos_ts_dnat', 'custos_ts_dot', 'custos_ts_nolan', 'custos_ts_nov6', 'custos_ts_lan' ];

// dnsmasq (port 54) only serves AdGuard Home (names under .lan, reverse
// lookups). A device asking it directly would reach AdGuard Home as
// 127.0.0.1: no curfew, no device name. Not reachable from the LAN.
const NO54 = [ 'rule', { name: 'Custos-no-dnsmasq-port', src: 'lan', proto: [ 'tcp', 'udp' ], dest_port: '54', target: 'REJECT' } ];

function sync_vpn(c) {
	let ts = fs.stat(cu.TAILSCALE) != null;
	let on = ts && c.get('custos', 'vpn', 'enabled') == '1';
	let v6 = cu.v6_wanted(c);
	let s = cursor();
	let dirty = {};
	s.load('firewall');

	if (s.get('firewall', 'custos_no54') != NO54[0]) {
		s.set('firewall', 'custos_no54', NO54[0]);
		dirty.firewall = true;
	}
	for (let k, v in NO54[1])
		uset(s, dirty, 'firewall', 'custos_no54', k, v);

	let lan = null;
	s.foreach('firewall', 'zone', (z) => { if (z.name == 'lan') lan = z['.name']; });

	for (let name, def in TS_SECTIONS) {
		if (on) {
			if (s.get('firewall', name) != def[0]) {
				s.set('firewall', name, def[0]);
				dirty.firewall = true;
			}
			for (let k, v in def[1])
				uset(s, dirty, 'firewall', name, k, v);
		}
		else if (s.get('firewall', name)) {
			s.delete('firewall', name);
			dirty.firewall = true;
		}
	}
	for (let name in TS_OLD)
		if (s.get('firewall', name)) {
			s.delete('firewall', name);
			dirty.firewall = true;
		}
	// Masquerading of the tailnet (old exit node): only if it was ours.
	if (lan && cu.same(s.get('firewall', lan, 'masq_src'), [ cu.TS_NET ])) {
		uset(s, dirty, 'firewall', lan, 'masq', null);
		uset(s, dirty, 'firewall', lan, 'masq_src', null);
	}
	if (dirty.firewall) {
		s.commit('firewall');
		push(changes, 'uci: firewall');
		system('/etc/init.d/firewall reload >/dev/null 2>&1');
	}
	if (!ts)
		return;

	// A fixed port for the pinhole on the CPE (the package default; kept).
	let restart = false;
	if (v6) {
		let t = cursor();
		t.load('tailscale');
		if (t.get('tailscale', 'settings') && t.get('tailscale', 'settings', 'port') != cu.TS_PORT) {
			t.set('tailscale', 'settings', 'port', cu.TS_PORT);
			t.commit('tailscale');
			push(changes, 'uci: tailscale');
			restart = true;
		}
	}

	let running = system('/etc/init.d/tailscale running') == 0;
	if (restart && running) {
		system('/etc/init.d/tailscale restart >/dev/null 2>&1');
		push(changes, 'vpn: tailscale restarted');
	}
	if (on && !running) {
		system('/etc/init.d/tailscale enable; /etc/init.d/tailscale start >/dev/null 2>&1');
		push(changes, 'vpn: tailscale started');
		for (let i = 0; i < 10 && cu.vpn_status().state == 'NoState'; i++)
			system('sleep 1');
	}
	else if (!on && running) {
		system('/etc/init.d/tailscale stop >/dev/null 2>&1; /etc/init.d/tailscale disable');
		push(changes, 'vpn: tailscale stopped');
	}
	// Keep the node's settings (also after a login from the web UI). Prefs
	// can be set in any state once tailscaled answers; at boot it may still
	// be starting.
	let state = on ? cu.vpn_status().state : null;
	for (let i = 0; on && i < 10 && state in [ 'Stopped', 'NoState' ]; i++) {
		system('sleep 1');
		state = cu.vpn_status().state;
	}
	if (on && !(state in [ 'Stopped', 'NoState' ]))
		system(`${cu.TAILSCALE} set ${cu.TS_FLAGS} >/dev/null 2>&1`);
}

// --- AdGuard Home ---------------------------------------------------------

function agh_wait() {
	for (let i = 0; i < 60; i++) {
		let r = cu.agh('GET', '/status', null, 3);
		if (cu.agh_ok(r))
			return true;
		system('sleep 1');
	}
	return false;
}

// Protection cannot be switched off: adult content, SafeSearch and the
// bypass protection are always enforced.
function sync_protection() {
	cu.agh('POST', '/protection', { enabled: true });
}

function sync_upstreams() {
	let dns = cu.agh('GET', '/dns_info');
	if (cu.agh_ok(dns) && !cu.same(dns.body.upstream_dns, cu.UPSTREAMS))
		agh_result(cu.agh('POST', '/dns_config', { upstream_dns: cu.UPSTREAMS }), 'agh: upstreams', 'agh upstreams');
	if (cu.agh_ok(dns) && (!cu.same(dns.body.bootstrap_dns, cu.BOOTSTRAP) || !cu.same(dns.body.fallback_dns, cu.FALLBACK)))
		agh_result(cu.agh('POST', '/dns_config', { bootstrap_dns: cu.BOOTSTRAP, fallback_dns: cu.FALLBACK }),
			'agh: bootstrap', 'agh bootstrap');
}

// Filter lists: we own every list under the HaGeZi base URL (cu.list_owned).
function sync_lists(c) {
	let want = cu.wanted_lists(LISTS, c.get('custos', 'filtering', 'blocklist'));

	let st = cu.agh('GET', '/filtering/status');
	let have = {};
	for (let f in (st.body?.filters ?? []))
		have[f.url] = f;

	for (let url, f in have)
		if (cu.list_owned(LISTS, url) && !want[url])
			agh_result(cu.agh('POST', '/filtering/remove_url', { url, whitelist: false }),
				`agh: removed ${f.name}`, `remove ${f.name}`);

	for (let url, id in want) {
		if (!have[url]) {
			// AdGuard Home downloads the list synchronously; allow slow links.
			status('adding list ' + id);
			agh_result(cu.agh('POST', '/filtering/add_url', { name: cu.list_name(LISTS, id), url, whitelist: false }, 600),
				`agh: added ${id}`, `add ${id}`);
		}
		else if (!have[url].enabled) {
			cu.agh('POST', '/filtering/set_url', { url, whitelist: false,
				data: { name: have[url].name, url, enabled: true } });
		}
	}

	// Lists that are configured but empty: AdGuard Home started without
	// internet (boot without cable, or a flash that dropped its work dir)
	// and would only retry after filters_update_interval.
	let empty = filter(keys(have), (url) => want[url] && !have[url].rules_count);
	if (length(empty)) {
		status('downloading lists');
		cu.agh('POST', '/filtering/refresh', { whitelist: false }, 600);
		st = cu.agh('GET', '/filtering/status');
		for (let f in (st.body?.filters ?? []))
			if (want[f.url] && !f.rules_count)
				push(errors, `list ${want[f.url]} not downloaded`);
			else if (want[f.url] && index(empty, f.url) >= 0)
				push(changes, `agh: downloaded ${want[f.url]}`);
	}
}

function curfews(c) {
	let list = [];
	c.foreach('custos', 'curfew', (s) => push(list, s));
	return list;
}

// Rules of the curfews open now; CURFEW tells the web UI which ones are open
// and the log gets a line whenever one opens or closes.
function curfew_rules(c) {
	let cfs = curfews(c);
	let before = map(cu.read_json(CURFEW, {})?.active ?? [], (a) => a.name);
	if (!length(cfs)) {
		for (let n in before)
			push(changes, `curfew off: ${n}`);
		if (fs.stat(CURFEW))
			fs.unlink(CURFEW);
		return [];
	}
	// Fail closed: until NTP has set the clock, every curfew counts as open.
	let clock = cu.clock_ok();
	let was = cu.read_json(CURFEW, {})?.clock;
	if (!clock && was !== false)
		push(changes, 'clock not synced yet (NTP), devices with a curfew are blocked');
	else if (clock && was === false)
		push(changes, 'clock synced');
	let hosts = cu.hosts(c);
	// Own addresses only for a curfew on unnamed devices (never block this router).
	let own = length(filter(cfs, (cf) => cf.unknown == '1')) ? cu.own_addrs(cu.run('ip -o addr show')) : [];
	let r = cu.curfew_rules(cfs, cu.devices(c), (mac) => hosts[mac]?.ip, clock ? localtime(time()) : null, own);
	let after = map(r.active, (a) => a.name);
	for (let a in r.active)
		if (!(a.name in before))
			push(changes, `curfew on: ${a.name} (${join(', ', [ ...a.devices, ...(a.unknown ? [ 'unnamed devices' ] : []) ])})`);
	for (let n in before)
		if (!(n in after))
			push(changes, `curfew off: ${n}`);
	cu.mkdirs(cu.RUNDIR);
	cu.write_json(CURFEW, { clock, active: r.active });
	return r.rules;
}

// Custom rules: bypass protection, own block and allow lists.
function sync_rules(c) {
	let st = cu.agh('GET', '/filtering/status');
	let locked = cu.locked_filters(LISTS, st.body?.filters);
	let res = cu.custom_rules(
		c.get('custos', 'filtering', 'block_domain'),
		c.get('custos', 'filtering', 'allow_domain'),
		(d) => cu.locked_match(d, locked),
		(d) => cu.locked_below(d, locked));
	for (let d in res.refused)
		push(changes, `allow ${d} refused: adult content`);
	let vpn = [];
	if (c.get('custos', 'vpn', 'enabled') == '1') {
		let hosts = cu.hosts(c);
		vpn = cu.ts_rules(cu.devices(c), (mac) => hosts[mac]?.ip);
	}
	let rules = [ ...res.rules, ...vpn, ...curfew_rules(c) ];
	if (!cu.same(st.body?.user_rules, rules))
		agh_result(cu.agh('POST', '/filtering/set_rules', { rules }), 'agh: custom rules', 'rules');
}

function sync_safesearch() {
	let cur = cu.agh('GET', '/safesearch/status').body ?? {};
	if (length(filter(keys(cu.SAFESEARCH), (k) => cur[k] !== cu.SAFESEARCH[k])))
		agh_result(cu.agh('PUT', '/safesearch/settings', cu.SAFESEARCH), 'agh: safesearch', 'safesearch');
}

// Blocked services, for every device.
function sync_services(c) {
	let svc = { ids: sort(cu.as_list(c.get('custos', 'filtering', 'blocked_service'))),
		schedule: { time_zone: 'Local' } };
	let bs = cu.agh('GET', '/blocked_services/get');
	if (!cu.same(sort(bs.body?.ids ?? []), svc.ids))
		agh_result(cu.agh('PUT', '/blocked_services/update', svc), 'agh: blocked services', 'services');
}

// Persistent clients: every configured device, so the query log shows its
// name. Clients that are not configured (any more) are removed.
function sync_clients(c) {
	let cl = cu.agh('GET', '/clients');
	let existing = {};
	for (let x in (cl.body?.clients ?? []))
		existing[x.name] = x;
	let devs = cu.devices(c);
	let wanted = {};
	for (let d in devs)
		wanted[d.name] = true;
	// Delete first: a renamed device keeps its MAC, and AdGuard Home refuses
	// a second client with the same id.
	for (let name in keys(existing))
		if (!wanted[name])
			cu.agh('POST', '/clients/delete', { name });
	let hosts = cu.hosts(c), used = {};
	for (let d in devs) {
		let ip = hosts[d.mac]?.ip;
		if (ip && used[ip])
			ip = null;
		if (ip)
			used[ip] = true;
		let data = cu.client_data(d, ip);
		if (!existing[d.name])
			agh_result(cu.agh('POST', '/clients/add', data), `agh: client ${d.name}`, `client ${d.name}`);
		else if (cu.client_differs(existing[d.name], data))
			cu.agh('POST', '/clients/update', { name: d.name, data });
	}
}

function sync_agh(c) {
	if (!agh_wait()) {
		push(errors, 'AdGuard Home API not reachable');
		return;
	}
	sync_protection();
	sync_upstreams();
	sync_lists(c);
	sync_rules(c);
	sync_safesearch();
	sync_services(c);
	sync_clients(c);
}

// LuCI loads its scripts with ?v=<mtime of the package database>. A new
// image carries the build time, which is also the clock of a router without
// RTC until NTP has synced, so browsers would keep the previous Custos pages
// from their cache. Once per boot, with a synced clock, give it a new mtime.
// Runs before the retry check on purpose: the cron retry is what catches the
// moment NTP has synced on a boot where the first apply was too early.
function cache_bust() {
	const DB = fs.stat('/lib/apk/db/installed') ? '/lib/apk/db/installed' : '/usr/lib/opkg/status';
	const BUSTED = cu.RUNDIR + '/cache-bust';
	if (!fs.stat(BUSTED) && fs.stat(DB) && time() - fs.stat(DB).mtime > 3600) {
		cu.mkdirs(cu.RUNDIR);
		system(`touch ${DB}`);
		fs.writefile(BUSTED, '');
	}
}

// One apply at a time. flock() is released by the kernel when the process
// ends, however it ends, so a crashed apply never blocks the next one.
function lock() {
	cu.mkdirs(cu.RUNDIR);
	if (fs.stat(cu.LOCK)?.type == 'directory')
		fs.rmdir(cu.LOCK);	// lock of a Custos version before 1.0.1
	let f = fs.open(cu.LOCK, 'w');
	return (f && f.lock('xn')) ? f : null;
}

let c = cu.config();

if (ARGV[0] == 'boot') {
	sync_network(c, true);
	exit(0);
}

// Cron, every minute: open/close curfew windows. Cheap when there are none.
if (ARGV[0] == 'curfew') {
	if (!length(curfews(c)) && !fs.stat(CURFEW))
		exit(0);
	let held = lock();
	if (!held || !cu.agh_ok(cu.agh('GET', '/status', null, 3)))
		exit(0);	// a full apply is running, or AdGuard Home is not up
	sync_clients(c);	// follow DHCP address changes of the devices
	sync_rules(c);
	if (length(changes) || length(errors))
		system(`logger -t custos ${cu.shellquote('curfew: ' + (join('; ', changes) || 'no changes') + (length(errors) ? ' ERRORS: ' + join('; ', errors) : ''))}`);
	held.close();
	exit(length(errors) ? 1 : 0);
}

cache_bust();

if (ARGV[0] == 'retry' && cu.read_json(cu.STATUS, { state: 'error' }).state != 'error')
	exit(0);

let held = lock();
if (!held) {
	warn('apply already running\n');
	exit(0);
}

status('running');
sync_network(c, false);
sync_vpn(c);
sync_agh(c);
status(length(errors) ? 'error' : 'ok');
if (length(changes) || length(errors))
	system(`logger -t custos ${cu.shellquote('apply: ' + (join('; ', changes) || 'no changes') + (length(errors) ? ' ERRORS: ' + join('; ', errors) : ''))}`);
held.close();
exit(length(errors) ? 1 : 0);
