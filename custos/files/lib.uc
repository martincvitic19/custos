// SPDX-License-Identifier: GPL-2.0-only
// Shared helpers and constants for the Custos scripts and rpcd plugin.
'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';

// --- Paths -------------------------------------------------------------------

export const RUNDIR = '/var/run/custos';
export const STATUS = RUNDIR + '/apply.json';	// result of the last apply
export const LOCK = RUNDIR + '/apply.lock';	// flock()ed while apply runs
export const APPLY = '/usr/libexec/custos/apply';
export const CATALOG = '/usr/share/custos/blocklists.json';
export const FILTERDIR = '/etc/adguardhome/work/data/filters';
export const AGH = 'http://127.0.0.1:3000/control';

// --- Network policy ------------------------------------------------------------

// Encrypted, no-logging upstreams of AdGuard Home (Quad9 and Mullvad DNS);
// names under .lan go to dnsmasq. Keep in sync with adguardhome.yaml.
export const UPSTREAMS = [ 'https://dns.quad9.net/dns-query', 'https://dns.mullvad.net/dns-query', '[/lan/]127.0.0.1:54' ];
// AdGuard Home resolves the upstream names (bootstrap) and falls back over
// DoH by IP address: no plain DNS (53) or DoT (853) leaves this router, so
// the ISP router may block both for the whole LAN (README: Configure the
// CPE). Quad9 only: Mullvad's certificate does not cover its IP address.
export const BOOTSTRAP = [ 'https://9.9.9.9/dns-query', 'https://149.112.112.112/dns-query' ];
export const FALLBACK = BOOTSTRAP;
// The router's own lookups (NTP, Tailscale, list downloads) and dnsmasq's
// upstream: AdGuard Home only, so nothing on this router resolves unfiltered.
export const SELF_DNS = [ '127.0.0.1' ];
// NTP by IP address (Cloudflare, anycast), next to the pool names: after a
// long power cut the clock (no RTC) can be so far behind that no TLS
// certificate checks out, so DoH, and with it every name, fails until NTP
// has set the clock. This server needs neither DNS nor TLS.
export const NTP_IP = '162.159.200.123';
// Pinged to tell "no internet" from "ISP router down" (Quad9, Mullvad).
export const INTERNET_PROBES = [ '9.9.9.9', '194.242.2.2' ];
// SafeSearch: always on, for every engine and every device.
export const SAFESEARCH = { enabled: true, bing: true, duckduckgo: true, ecosia: true, google: true,
	pixabay: true, yandex: true, youtube: true };
// Bypass protection, always on: Firefox canary domain, iCloud Private Relay,
// Opera Mini data saving (pages are fetched by Opera's servers, past Custos).
// Treated like a locked list: never allowed by an own rule.
export const BYPASS_DOMAINS = [ 'use-application-dns.net', 'mask.icloud.com', 'mask-h2.icloud.com',
	'opera-mini.net', 'operamini.com' ];
export const BYPASS_RULES = map(BYPASS_DOMAINS, (d) => `||${d}^`);

// --- Small helpers -------------------------------------------------------------

export function mkdirs(path) {
	let p = '';
	for (let part in split(path, '/')) {
		if (part == '')
			continue;
		p += '/' + part;
		if (!fs.stat(p))
			fs.mkdir(p, 0o755);
	}
};

export function shellquote(s) {
	return "'" + replace(`${s}`, "'", "'\\''") + "'";
};

export function run(cmd) {
	let p = fs.popen(cmd, 'r');
	if (!p)
		return null;
	let out = p.read('all');
	p.close();
	return out;
};

// uci list option (null, a single value or an array) as an array.
export function as_list(v) {
	return v == null ? [] : (type(v) == 'array' ? v : [ v ]);
};

// Same JSON serialisation = same value (order of keys included).
export function same(a, b) {
	return sprintf('%J', a) == sprintf('%J', b);
};

export function read_json(path, dflt) {
	let s = fs.readfile(path);
	let v = s ? json(s) : null;
	return v ?? dflt;
};

export function write_json(path, data) {
	let tmp = path + '.tmp';
	fs.writefile(tmp, sprintf('%J', data));
	fs.rename(tmp, path);
};

// Run apply detached from the caller (rpcd must not wait for it), optionally
// after a delay. Output goes nowhere: apply reports through STATUS and syslog.
export function apply_async(delay) {
	let cmd = APPLY + ' >/dev/null 2>&1';
	if (delay)
		cmd = sprintf('(sleep %d; %s)', delay, cmd);
	system(`( ${cmd} & )`);
};

// --- AdGuard Home REST API -----------------------------------------------------

// Call the AdGuard Home REST API on loopback. Returns { code, body }.
// A request body goes through a private temporary directory, so apply and the
// rpcd plugin can talk to AdGuard Home at the same time.
export function agh(method, path, body, timeout) {
	mkdirs(RUNDIR);
	let cmd = sprintf("curl -s -m %d -X %s -w '\\n%%{http_code}'", timeout ?? 20, method);
	let tmpdir = null, req = null;
	if (body != null) {
		tmpdir = fs.mkdtemp(RUNDIR + '/agh-req.XXXXXX');
		req = tmpdir ? tmpdir + '/body.json' : RUNDIR + '/agh-req.json';
		fs.writefile(req, sprintf('%J', body));
		cmd += ` -H 'Content-Type: application/json' --data-binary @${shellquote(req)}`;
	}
	let out = run(cmd + ' ' + shellquote(AGH + path)) ?? '';
	if (tmpdir) {
		fs.unlink(req);
		fs.rmdir(tmpdir);
	}
	let nl = rindex(out, '\n');
	let code = +substr(out, nl + 1);
	let text = substr(out, 0, nl);
	let parsed = null;
	try { parsed = length(text) ? json(text) : null; } catch (e) { parsed = text; }
	return { code, body: parsed };
};

export function agh_ok(r) {
	return r.code >= 200 && r.code < 300;
};

// Short, readable reason for a failed AdGuard Home call.
export function agh_err(r) {
	let msg = type(r.body) == 'object' ? (r.body.message ?? sprintf('%J', r.body)) : `${r.body ?? ''}`;
	if (match(msg, /network is unreachable|all upstreams failed|no such host/))
		return `${r.code} no internet connection (retried when WAN comes up)`;
	msg = trim(split(msg, '\n')[0]);
	return `${r.code}${length(msg) ? ' ' + substr(msg, 0, 160) : ''}`;
};

// --- /etc/config/custos ----------------------------------------------------------

export function config() {
	let c = cursor();
	c.load('custos');
	return c;
};

export function normmac(mac) {
	return lc(trim(mac ?? ''));
};

// Devices configured in /etc/config/custos.
// A Tailscale address (100.64.0.0/10), or null.
export function tailnet_ip(v) {
	let m = match(v ?? '', /^100\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/);
	if (!m || +m[1] < 64 || +m[1] > 127 || +m[2] > 255 || +m[3] > 255)
		return null;
	return v;
};

export function devices(c) {
	let list = [];
	c.foreach('custos', 'device', (s) => {
		if (!s.mac)
			return;
		push(list, {
			section: s['.name'],
			name: s.name ?? s.mac,
			mac: normmac(s.mac),
			ts_ip: tailnet_ip(s.tailscale_ip)
		});
	});
	return list;
};

// Known hosts on the LAN: DHCP leases + neighbour table + configured devices.
export function hosts(c) {
	let res = {};
	for (let d in devices(c))
		res[d.mac] = { mac: d.mac, name: d.name, configured: true };

	let leases = fs.readfile('/tmp/dhcp.leases') ?? '';
	for (let line in split(leases, '\n')) {
		let f = split(line, ' ');
		if (length(f) < 4)
			continue;
		let mac = normmac(f[1]);
		res[mac] ??= { mac };
		res[mac].ip = f[2];
		if (f[3] != '*')
			res[mac].hostname = f[3];
	}

	for (let line in split(run('ip -4 neigh show') ?? '', '\n')) {
		let m = match(line, /^([0-9.]+) dev \S+ lladdr ([0-9a-f:]+)/);
		if (!m)
			continue;
		let mac = normmac(m[2]);
		res[mac] ??= { mac };
		res[mac].ip ??= m[1];
	}

	return res;
};

// --- Block list catalog ---------------------------------------------------------
//
// /usr/share/custos/blocklists.json: HaGeZi lists in groups, plus the bypass
// list. Lists marked "locked" (adult content, search engines without
// SafeSearch, DoH/VPN/proxy bypass) are always on and can never be overridden
// by an allow rule. AdGuard Home keeps every list as an adblock file
// ("||domain^" per line) under its work dir.

export function catalog() {
	return read_json(CATALOG, { base: '', groups: [] });
};

// Every list of the catalog, the bypass list included.
export function all_lists(cat) {
	let res = [];
	for (let g in cat.groups)
		for (let l in g.lists)
			push(res, l);
	if (cat.bypass)
		push(res, cat.bypass);
	return res;
};

// Catalog entry of a list id, or null.
export function list_entry(cat, id) {
	for (let l in all_lists(cat))
		if (l.id == id)
			return l;
	return null;
};

// A catalog entry may carry its own url (lists outside the adblock/ folder).
export function list_url(cat, l) {
	return l.url ?? (cat.base + l.id + '.txt');
};

// URL of a list id; ids missing from the catalog still map to the HaGeZi base.
export function id_url(cat, id) {
	return list_url(cat, list_entry(cat, id) ?? { id });
};

// Name shown in AdGuard Home for a list id.
export function list_name(cat, id) {
	for (let g in cat.groups)
		for (let l in g.lists)
			if (l.id == id)
				return 'HaGeZi ' + replace(l.name, /^HaGeZi /, '');
	if (id == cat.bypass?.id)
		return cat.bypass.name;
	return 'HaGeZi ' + id;
};

// Lists Custos manages in AdGuard Home: everything under the HaGeZi base URL
// and every catalog list with its own URL. Other lists are left alone.
export function list_owned(cat, url) {
	if (index(url, cat.base) == 0)
		return true;
	for (let l in all_lists(cat))
		if (l.url == url)
			return true;
	return false;
};

export function locked_ids(cat) {
	return map(filter(all_lists(cat), (l) => l.locked), (l) => l.id);
};

// AdGuard Home filter ids of the locked lists, from /filtering/status.
export function locked_filters(cat, filters) {
	let urls = {};
	for (let l in all_lists(cat))
		if (l.locked)
			urls[list_url(cat, l)] = true;
	let ids = {};
	for (let f in (filters ?? []))
		if (urls[f.url])
			ids[`${f.id}`] = true;
	return ids;
};

function locked_files(ids) {
	return join(' ', map(keys(ids), (id) => shellquote(`${FILTERDIR}/${id}.txt`)));
}

// Is the domain, or a domain above it, a built-in bypass domain?
function bypass_match(domain) {
	let d = lc(domain);
	for (let b in BYPASS_DOMAINS)
		if (d == b || substr(d, -length(b) - 1) == '.' + b)
			return true;
	return false;
}

// Is the domain, or a domain above it, on a locked list (or built in)?
export function locked_match(domain, ids) {
	if (bypass_match(domain))
		return true;
	let files = locked_files(ids);
	if (!length(files))
		return false;
	let parts = split(lc(domain), '.'), args = '';
	for (let i = 0; i < length(parts); i++)
		args += ' -e ' + shellquote('||' + join('.', slice(parts, i)) + '^');
	return system(`grep -qsFx${args} ${files}`) == 0;
};

// Domains below the given one that are on a locked list (or built in).
export function locked_below(domain, ids) {
	let res = filter(BYPASS_DOMAINS, (b) => substr(b, -length(domain) - 1) == '.' + lc(domain));
	let files = locked_files(ids);
	if (!length(files))
		return res;
	let out = run(`grep -hsF -e ${shellquote('.' + lc(domain) + '^')} ${files}`) ?? '';
	for (let line in split(out, '\n')) {
		let m = match(line, /^\|\|([a-z0-9._-]+)\^$/);
		if (m)
			push(res, m[1]);
	}
	return uniq(res);
};

// --- Pure policy (no I/O): what AdGuard Home should hold --------------------------

// List URL -> list id: the configured lists plus the locked ones, which
// cannot be switched off.
export function wanted_lists(cat, blocklist) {
	let want = {};
	for (let id in as_list(blocklist))
		want[id_url(cat, id)] = id;
	for (let id in locked_ids(cat))
		want[id_url(cat, id)] = id;
	return want;
};

// AdGuard Home custom rules from the own block/allow lists.
//   is_locked(d)    -> is d, or a domain above it, on a locked list?
//   locked_below(d) -> locked domains below d
// Returns { rules, refused: [ domain, ... ] }.
//
// Allow rules never reach a locked (adult content) list: a domain on it is
// not allowed at all, and the locked domains below an allowed one stay
// blocked ($important beats a plain @@ rule).
export function custom_rules(block_domain, allow_domain, is_locked, below_fn) {
	let rules = [ '! Managed by Custos - edit in LuCI -> Custos -> Filtering', ...BYPASS_RULES ];
	let refused = [];
	for (let d in as_list(block_domain))
		if (match(d, /^[A-Za-z0-9._-]+$/))
			push(rules, `||${lc(d)}^`);
	for (let d in as_list(allow_domain)) {
		d = lc(d);
		if (!match(d, /^[a-z0-9_-]+(\.[a-z0-9_-]+)+$/))
			continue;
		let below = is_locked(d) ? null : below_fn(d);
		if (below == null || length(below) > 2000) {
			push(refused, d);
			continue;
		}
		push(rules, `@@||${d}^`);
		for (let b in below)
			push(rules, `||${b}^$important`);
	}
	return { rules, refused };
};

// Persistent AdGuard Home client for a configured device. Every device gets
// the same protection (the global settings); the entry only gives it a name
// in the query log and for curfews. A 'role' option left over from older
// configs is ignored. dnsmasq, not AdGuard Home, hands out the addresses, so
// AdGuard Home cannot map a MAC to an IP itself: the current IP goes in too,
// and the Tailscale address for lookups through the tunnel (mobile data).
export function client_data(d, ip) {
	let ids = [ d.mac ];
	if (ip)
		push(ids, ip);
	if (d.ts_ip && d.ts_ip != ip)
		push(ids, d.ts_ip);
	return {
		name: d.name,
		ids,
		tags: [],
		upstreams: [],
		use_global_settings: true,
		use_global_blocked_services: true,
		filtering_enabled: true,
		parental_enabled: false,
		safebrowsing_enabled: false,
		safe_search: { enabled: false },
		// AdGuard Home 0.107.x: a list of service ids plus a separate schedule.
		blocked_services: [],
		blocked_services_schedule: { time_zone: 'Local' },
		ignore_querylog: false,
		ignore_statistics: false
	};
};

// Does the AdGuard Home client e differ from the wanted data in what Custos manages?
export function client_differs(e, data) {
	return !same(e.ids, data.ids) || e.use_global_settings != data.use_global_settings ||
		e.filtering_enabled != data.filtering_enabled ||
		e.use_global_blocked_services != data.use_global_blocked_services ||
		length(filter(keys(data.safe_search), (k) => e.safe_search?.[k] !== data.safe_search[k])) > 0;
};

// --- Curfew (DNS based) -------------------------------------------------------
//
// config curfew: name, enabled, list device (section names of 'config device'),
// list day (mon..sun, empty = every day), start / stop (HH:MM, local time).
// A window with stop < start runs over midnight and belongs to the day it
// starts on. During a curfew every name lookup of the device is blocked.

// localtime().wday is 1..7 with Sunday as 7 in ucode (0 in POSIX): % 7 fits both.
export const DAYS = [ 'sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat' ];

export function hhmm(v) {
	let m = match(v ?? '', /^([01][0-9]|2[0-3]):([0-5][0-9])$/);
	return m ? +m[1] * 60 + +m[2] : null;
};

// Is the curfew window open at tm (a ucode localtime() object)?
export function curfew_active(cf, tm) {
	let start = hhmm(cf.start), stop = hhmm(cf.stop);
	if (start == null || stop == null || start == stop)
		return false;
	let days = filter(as_list(cf.day), (d) => d in DAYS);
	if (!length(days))
		days = DAYS;
	let now = tm.hour * 60 + tm.min;
	let today = DAYS[tm.wday % 7], yesterday = DAYS[(tm.wday + 6) % 7];
	if (start < stop)
		return (today in days) && now >= start && now < stop;
	return ((today in days) && now >= start) || ((yesterday in days) && now < stop);
};

// A device name that can go into a $client modifier without escaping.
export function client_name_ok(name) {
	return match(name ?? '', /^[A-Za-z0-9 ._-]{1,32}$/) != null;
};

// An address for a $client modifier: IPv4 as is, IPv6 in quotes (as
// AdGuard Home's own examples do), anything else null.
function client_addr(a) {
	if (match(a ?? '', /^[0-9.]+$/))
		return a;
	if (match(a ?? '', /^[0-9a-fA-F:]+$/) && index(a, ':') >= 0)
		return `'${a}'`;
	return null;
}

// The rule of a curfew with 'option unknown 1': every client except the
// named devices and this router. Built with exclusions only ($client=~..):
// AdGuard Home matches a named device by its client name (MAC and current
// address, see client_data) and, to be safe, by its current and Tailscale
// address. The router is never blocked (own lookups come from 127.0.0.1/::1;
// its own addresses for anything else): it needs DNS for NTP, the block
// lists and Tailscale. Unnamed Tailscale clients (100.x) are not excluded.
export function unknown_rule(devs, ip_of, own) {
	let ex = [];
	for (let d in devs) {
		if (client_name_ok(d.name))
			push(ex, `~'${d.name}'`);
		let ip = ip_of(d.mac);
		if (ip && match(ip, /^[0-9.]+$/))
			push(ex, `~${ip}`);
		if (d.ts_ip && d.ts_ip != ip)
			push(ex, `~${d.ts_ip}`);
	}
	for (let a in uniq([ '127.0.0.1', '::1', ...(own ?? []) ])) {
		let c = client_addr(a);
		if (c)
			push(ex, `~${c}`);
	}
	return `||*^$client=${join('|', uniq(ex))},important`;
};

// Addresses of this router (`ip -o addr` output), link-local excluded.
export function own_addrs(ip_out) {
	let res = [];
	for (let line in split(ip_out ?? '', '\n')) {
		let m = match(line, /\sinet6? ([0-9a-fA-F.:]+)\//);
		if (m && !match(m[1], /^fe80:/i))
			push(res, m[1]);
	}
	return uniq(res);
};

// Is the rule text one of the curfew rules? 'device' or 'unnamed', or null.
export function curfew_kind(text) {
	if (match(text ?? '', /^\|\|\*\^\$client=~.*,important$/))
		return 'unnamed';
	if (match(text ?? '', /^\|\|\*\^\$client=.*,important$/))
		return 'device';
	return null;
};

// AdGuard Home rules for the curfews open at tm.
//   curfews: config curfew sections, devs: devices(), ip_of(mac) -> IPv4 or null
//   tm: localtime(), or null when the clock is not known yet: then every
//   enabled curfew counts as open (fail closed, e.g. after a power cut)
//   own: addresses of this router (for curfews with 'option unknown 1')
// A device is matched by its AdGuard Home client name, by its current
// address (DHCP lease) and by its Tailscale address (mobile data), so it is
// caught even when AdGuard Home cannot map the address to the MAC.
// $important: no allow rule lifts a curfew.
// Returns { rules, active: [ { name, devices: [ name, ... ] } ] }.
export function curfew_rules(curfews, devs, ip_of, tm, own) {
	let by_section = {};
	for (let d in devs)
		by_section[d.section] = d;
	let rules = [], active = [], any_unknown = false;
	for (let cf in curfews) {
		let open = (tm != null) ? curfew_active(cf, tm)
			: (hhmm(cf.start) != null && hhmm(cf.stop) != null && cf.start != cf.stop);
		if (cf.enabled == '0' || !open)
			continue;
		let names = [];
		for (let sid in as_list(cf.device)) {
			let d = by_section[sid];
			if (!d)
				continue;
			let clients = [];
			if (client_name_ok(d.name))
				push(clients, `'${d.name}'`);
			let ip = ip_of(d.mac);
			if (ip && match(ip, /^[0-9.]+$/))
				push(clients, ip);
			if (d.ts_ip && d.ts_ip != ip)
				push(clients, d.ts_ip);
			if (!length(clients))
				continue;
			push(rules, `||*^$client=${join('|', clients)},important`);
			push(names, d.name);
		}
		let unknown = cf.unknown == '1';
		if (unknown)
			any_unknown = true;
		if (length(names) || unknown)
			push(active, unknown ? { name: cf.name ?? cf['.name'], devices: names, unknown: true }
				: { name: cf.name ?? cf['.name'], devices: names });
	}
	if (any_unknown)
		push(rules, unknown_rule(devs, ip_of, own));
	return { rules, active };
};

// Is the clock right? The Brume 2 has no RTC: after a power cut it starts at
// the time of its newest file in /etc (sysfixtime), which can be hours or
// days behind. Only NTP knows: /etc/hotplug.d/ntp/60-custos marks the first
// sync since boot (the mark lives in RAM, so every boot starts unknown).
export const TIME_SYNCED = RUNDIR + '/time-synced';
export function clock_ok() {
	return fs.stat(TIME_SYNCED) != null;
};

// --- Tailscale (protection on the go) --------------------------------------------

export const TAILSCALE = '/usr/sbin/tailscale';
// Node settings, kept by apply with `tailscale set`. Only DNS goes through
// the tunnel: no exit node, no routes. (=false also undoes the exit node of
// Custos 1.0.1-r1..r3.)
export const TS_FLAGS = '--advertise-exit-node=false --accept-dns=false --hostname=custos';
// First login (`tailscale up`): also hand the firewall to fw4.
export const TS_UP_FLAGS = TS_FLAGS + ' --netfilter-mode=off';
export const TS_NET = '100.64.0.0/10';
// The locked DoH/VPN/Proxy bypass list blocks tailscale.com for everyone.
// Allowed while protection on the go is on: the router itself (control plane
// and DERP relays), the login page and admin console for the parent
// (login.tailscale.com redirects to console.tailscale.com), and the devices
// with a Tailscale address, so their always-on VPN also connects at home.
// Every other device still cannot run Tailscale (controlplane and DERP stay
// blocked). A curfew ($important) still blocks it.
export function ts_rules(devs, ip_of) {
	let rules = [ "@@||tailscale.com^$client=127.0.0.1|'::1'", '@@||login.tailscale.com^',
		'@@||console.tailscale.com^' ];
	for (let d in devs) {
		if (!d.ts_ip)
			continue;
		let clients = [];
		if (client_name_ok(d.name))
			push(clients, `'${d.name}'`);
		let ip = ip_of(d.mac);
		if (ip && match(ip, /^[0-9.]+$/))
			push(clients, ip);
		if (length(clients))
			push(rules, `@@||tailscale.com^$client=${join('|', clients)}`);
	}
	return rules;
};

// Direct IPv6 for Tailscale wanted (and possible): Tailscale installed and
// on, vpn.ipv6_direct on. One answer for the address and the firewall rules.
export function v6_wanted(c) {
	return fs.stat(TAILSCALE) != null && c.get('custos', 'vpn', 'enabled') == '1' &&
		c.get('custos', 'vpn', 'ipv6_direct') == '1';
};

// Fixed UDP port of tailscaled (also the package default): the pinhole on
// the CPE for a direct IPv6 connection points at it.
export const TS_PORT = '41641';

// How each peer is reached, from `tailscale status --json` (with peers):
// 'direct' (CurAddr set: a direct UDP path, the address shows which one),
// 'relay' (through a DERP relay) or 'idle' (no traffic lately).
export function ts_peers(st) {
	let res = [];
	for (let k, p in (st?.Peer ?? {})) {
		let conn = 'idle';
		if (length(p.CurAddr ?? ''))
			conn = 'direct';
		else if (p.Active && length(p.Relay ?? ''))
			conn = 'relay';
		push(res, {
			name: p.HostName ?? p.DNSName,
			ips: p.TailscaleIPs ?? [],
			online: !!p.Online,
			conn,
			ipv6: conn == 'direct' && substr(p.CurAddr, 0, 1) == '[',
			relay: p.Relay
		});
	}
	return sort(res, (a, b) => (a.name ?? '') < (b.name ?? '') ? -1 : ((a.name ?? '') > (b.name ?? '') ? 1 : 0));
};

export function vpn_peers() {
	if (!fs.stat(TAILSCALE))
		return [];
	let out = run(`${TAILSCALE} status --json 2>/dev/null`);
	let st = null;
	try { st = out ? json(out) : null; } catch (e) { st = null; }
	return ts_peers(st);
};

// `tailscale status --json`, reduced to what the web UI shows.
export function vpn_status() {
	if (!fs.stat(TAILSCALE))
		return { installed: false };
	let out = run(`${TAILSCALE} status --json --peers=false 2>/dev/null`);
	let st = null;
	try { st = out ? json(out) : null; } catch (e) { st = null; }
	let self = st?.Self ?? {};
	return {
		installed: true,
		state: st?.BackendState ?? 'Stopped',
		auth_url: length(st?.AuthURL ?? '') ? st.AuthURL : null,
		hostname: self.HostName,
		dns_name: self.DNSName,
		ips: self.TailscaleIPs ?? [],
		online: !!self.Online,
		exit_node: !!self.ExitNodeOption,
		tailnet: st?.CurrentTailnet?.Name
	};
};
