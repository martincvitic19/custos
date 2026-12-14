#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Runtime checks of a flashed Custos, run from a PC on the same network:
#
#   tests/target.sh [ssh target]          (default root@192.168.0.14)
#   CUSTOS_SSH_OPTS="-i ~/.ssh/key" tests/target.sh
#
# Read-only, except the curfew self-tests: they name THIS PC as a temporary
# device with an always-on curfew (and run an always-on curfew for unnamed
# devices), check that its lookups are blocked, and remove everything again
# (also on Ctrl-C). Unnamed devices are blocked for about half a minute.
#
#   CUSTOS_TEST_V6=1 tests/target.sh     also switch vpn.ipv6_direct on and
#                                        off again (reloads network/firewall)
set -u

T="${1:-root@192.168.0.14}"
IP="${T#*@}"
# shellcheck disable=SC2086
r() { ssh -o BatchMode=yes -o ConnectTimeout=5 ${CUSTOS_SSH_OPTS:-} "$T" "$@"; }
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok    $*"; }
bad() { fail=$((fail + 1)); echo "  FAIL  $*"; }
check() {	# <description> <command...>
	d="$1"; shift
	if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi
}
# AdGuard Home reloads ~750k rules after a rule change: about 8 s on a Brume 2.
dns_wait() {	# <name> <want: blocked|open>
	i=0; while [ $i -lt 30 ]; do
		a="$(dns "$1")"
		case "$2:$a" in blocked:0.0.0.0|open:[0-9]*[0-9]) [ "$a" != 0.0.0.0 ] || [ "$2" = blocked ] && return 0;; esac
		/bin/sleep 1; i=$((i + 1))
	done; return 1
}
dns() { nslookup "$1" "$IP" 2>/dev/null | awk '/^Address/ && !/#53/ {print $2}' | head -1; }

echo "==> $T"
r true || { echo "no SSH access to $T" >&2; exit 2; }

echo "-- system"
r 'grep DESCRIPTION /etc/openwrt_release; echo "custos $(cat /usr/share/custos/version)"; uptime; date; ls /dev/rtc* 2>/dev/null || echo "no /dev/rtc*"'
check "custos 1.0.1+" r 'grep -qv "^1.0.0$" /usr/share/custos/version'
check "init status ok" r '/etc/init.d/custos status'
r '/etc/init.d/custos status' | sed 's/^/        /'
check "adguardhome running" r '/etc/init.d/adguardhome running'
check "apply.json state ok" r 'jsonfilter -i /var/run/custos/apply.json -e @.state | grep -qx ok'
check "cron: retry + curfew" r 'grep -q "apply retry" /etc/crontabs/root && grep -q "apply curfew" /etc/crontabs/root'
check "lock is a file (flock)" r '[ ! -d /var/run/custos/apply.lock ]'
check "no agh-req leftovers" r '! ls -d /var/run/custos/agh-req* 2>/dev/null | grep -q .'

check "router resolves only via AdGuard Home" r '[ "$(grep -c ^nameserver /etc/resolv.conf)" = 1 ] && grep -qx "nameserver 127.0.0.1" /etc/resolv.conf'
check "AGH bootstrap/fallback over DoH by IP" r 'curl -s http://127.0.0.1:3000/control/dns_info | jsonfilter -e "@.bootstrap_dns[*]" -e "@.fallback_dns[*]" | grep -qv "^https://[0-9.]*/dns-query$" && exit 1 || true'
check "NTP server by IP" r 'uci get system.ntp.server | grep -q 162.159.200.123'
check "clock synced mark" r '[ -f /var/run/custos/time-synced ]'

echo "-- web"
code="$(curl -s -o /dev/null -w '%{http_code}' "http://$IP/")"
loc="$(curl -s -o /dev/null -w '%{redirect_url}' "http://$IP/")"
case "$loc" in https://*) ok "http redirects to https ($code)";; *) bad "http not redirected ($code $loc)";; esac
check "https answers" curl -skf -o /dev/null "https://$IP/"

echo "-- DNS"
a="$(dns www.google.com)"; [ "$a" = 216.239.38.120 ] && ok "SafeSearch google ($a)" || bad "SafeSearch google ($a)"
a="$(dns pornhub.com)"; [ "$a" = 0.0.0.0 ] && ok "adult blocked ($a)" || bad "adult blocked ($a)"
a="$(dns example.com)"; [ -n "$a" ] && [ "$a" != 0.0.0.0 ] && ok "example.com resolves ($a)" || bad "example.com ($a)"
if command -v dig >/dev/null; then
	a="$(dig +short +time=2 +tries=1 -p 54 @"$IP" pornhub.com 2>/dev/null | tail -1)"
	case "$a" in ''|0.0.0.0|*timed*|*refused*|*'no servers'*) ok "port 54 does not resolve adult content (${a:-no answer})";;
		*) bad "S3: port 54 resolves pornhub.com to $a (bypass)";; esac
else
	echo "  skip  port 54 test (no dig)"
fi

echo "-- DNS past Custos (CPE filter, README)"
# leak: answered; blocked: no answer although that network path works;
# skip: this PC has no such path, so the test would say nothing.
cpe_dns() {	# <server> <label>
	if dig +short +time=3 +tries=1 @"$1" example.com 2>/dev/null | grep -q '^[0-9a-f.:]*$'; then
		bad "$2: $1 answers on port 53 (leak)"
	else
		ok "$2: $1 port 53 gives no answer"
	fi
}
# DNS servers this PC was given (any source), except Custos itself
pc_dns() {
	{ nmcli -t -g IP4.DNS,IP6.DNS dev show 2>/dev/null | tr '|' '\n'
	  resolvectl dns 2>/dev/null | sed 's/^[^:]*://' | tr ' ' '\n'
	  awk '/^nameserver/ {print $2}' /etc/resolv.conf; } |
		sed 's/\\//g; s/^ *//; s/ *$//' | grep -v -e '^$' -e '^127\.' -e '^::1$' -e "^$IP\$" | sort -u
}
if command -v dig >/dev/null; then
	GW4="$(ip -4 route show default | awk '{print $3; exit}')"
	GW6="$(ip -6 route show default | awk '/via fe80/ {print $3 "%" $5; exit}')"
	# the CPE's own resolver (a relay there would skip Custos on the LAN)
	[ -n "$GW4" ] && cpe_dns "$GW4" "CPE resolver IPv4"
	[ -n "$GW6" ] && cpe_dns "$GW6" "CPE resolver IPv6 link-local"
	if curl -4 -sk -m 5 -o /dev/null https://9.9.9.9/; then
		cpe_dns 9.9.9.9 "internet IPv4"
	else
		echo "  skip  internet IPv4: no internet from this PC"
	fi
	V6OK=
	if [ -z "$(ip -6 addr show scope global 2>/dev/null | grep 'inet6' | grep -v ' f[cd]')" ]; then
		echo "  skip  internet IPv6: this PC has no global IPv6 address (nothing can leak over IPv6 from here)"
	elif ! curl -6 -sk -m 5 -o /dev/null 'https://[2001:4860:4860::8888]/'; then
		echo "  skip  internet IPv6: global address, but no IPv6 path to the internet"
	else
		V6OK=1
		cpe_dns 2001:4860:4860::8888 "internet IPv6"
	fi
	for ns in $(pc_dns); do
		case "$ns" in
		fe80:*|fc*|fd*) cpe_dns "$ns" "DNS given to this PC (local IPv6)";;
		*:*) if [ -n "$V6OK" ]; then cpe_dns "$ns" "DNS given to this PC (IPv6, e.g. RDNSS)"
		     else echo "  skip  DNS given to this PC: $ns (IPv6, unreachable without a global address)"; fi;;
		*) cpe_dns "$ns" "DNS given to this PC (IPv4)";;
		esac
	done
else
	echo "  skip  CPE filter tests (no dig)"
fi
check "Custos sends no RA / DHCPv6 (dhcp.lan)" r '[ "$(uci -q get dhcp.lan.ra)" = disabled ] && [ "$(uci -q get dhcp.lan.dhcpv6)" = disabled ]'
LL="$(r 'ip -6 addr show dev br-lan scope link' | sed -n 's/.*inet6 \(fe80::[0-9a-f:]*\)\/.*/\1/p' | head -1)"
if [ -n "$LL" ]; then
	if ip -6 route | grep -q "via $LL "; then bad "this PC has a route via Custos ($LL): Custos sent an RA"
	else ok "no IPv6 route via Custos on this PC (RA)"; fi
fi
check "no ISP DNS on Custos" r '[ -f /tmp/resolv.conf.d/resolv.conf.auto ] && ! grep -q "^nameserver .*:" /tmp/resolv.conf.d/resolv.conf.auto && grep -qx "nameserver 127.0.0.1" /etc/resolv.conf'

echo "-- ubus"
check "ubus custos status" r 'ubus call custos status | jsonfilter -e @.adguardhome | grep -q true'
r 'ubus call custos vpn_status' | sed 's/^/        /'
if [ "$(r 'uci -q get custos.vpn.enabled')" = 1 ]; then
	PCIP="$(ip route get "$IP" | sed -n 's/.* src \([0-9.]*\).*/\1/p')"
	for d in login.tailscale.com console.tailscale.com; do
		check "Tailscale on: $d open for this PC (admin console)" r "curl -s 'http://127.0.0.1:3000/control/filtering/check_host?name=$d&client=$PCIP' | jsonfilter -e @.reason | grep -q '^NotFilteredWhiteList'"
	done
	check "Tailscale on: controlplane.tailscale.com still blocked for unnamed 192.168.0.250" r "curl -s 'http://127.0.0.1:3000/control/filtering/check_host?name=controlplane.tailscale.com&client=192.168.0.250' | jsonfilter -e @.reason | grep -q '^FilteredBlackList'"
else
	echo "  skip  Tailscale checks: protection on the go is off"
fi

check "bypass: Opera Mini (mini5.opera-mini.net) blocked" r 'curl -s "http://127.0.0.1:3000/control/filtering/check_host?name=mini5.opera-mini.net" | jsonfilter -e @.reason | grep -q "^FilteredBlackList"'
check "bypass: Opera Mini cannot be allowed" r 'ubus call custos rule "{\"domain\":\"opera-mini.net\",\"action\":\"allow\"}" | jsonfilter -e @.error | grep -q locked'

echo "-- AdGuard Home client mapping (needed by curfew names)"
r 'curl -s "http://127.0.0.1:3000/control/querylog?limit=200" | jsonfilter -e "@.data[*].client_info.name" | sort | uniq -c | head' | sed 's/^/        /'

echo "-- curfew self-test (this PC)"
MAC="$(ip -o link show "$(ip route get "$IP" | sed -n 's/.* dev \([^ ]*\).*/\1/p')" | sed -n 's/.*link\/ether \([0-9a-f:]*\).*/\1/p')"
if [ -z "$MAC" ]; then
	echo "  skip  (MAC of this PC unknown)"
else
	cleanup() {
		r 'uci -q delete custos.cutest_dev; uci -q delete custos.cutest_cf; uci commit custos; /usr/libexec/custos/apply >/dev/null 2>&1; /usr/libexec/custos/apply curfew >/dev/null 2>&1' || true
	}
	trap cleanup EXIT INT TERM
	r "uci batch <<EOF
set custos.cutest_dev=device
set custos.cutest_dev.name='Custos selftest'
set custos.cutest_dev.mac='$MAC'
set custos.cutest_cf=curfew
set custos.cutest_cf.name='Selftest'
set custos.cutest_cf.enabled='1'
add_list custos.cutest_cf.device='cutest_dev'
set custos.cutest_cf.start='00:00'
set custos.cutest_cf.stop='23:59'
commit custos
EOF
/usr/libexec/custos/apply >/dev/null 2>&1; /usr/libexec/custos/apply curfew >/dev/null 2>&1; true"
	r 'jsonfilter -i /var/run/custos/curfew.json -e @' | sed 's/^/        /'
	r 'curl -s http://127.0.0.1:3000/control/filtering/status | jsonfilter -e "@.user_rules[*]" | grep client' | sed 's/^/        /'
	if dns_wait example.org blocked; then ok "curfew blocks this PC after ${i}s ($a)"; else bad "curfew does not block this PC (${a:-no answer})"; fi
	r 'curl -s "http://127.0.0.1:3000/control/querylog?limit=1" | jsonfilter -e "@.data[0].client_info.name"' | grep -qx 'Custos selftest' && ok "query log shows the device name" || bad "query log has no device name"
	cleanup; trap - EXIT INT TERM
	if dns_wait example.org open; then ok "curfew lifted after ${i}s ($a)"; else bad "curfew still blocks (${a:-no answer})"; fi
fi

echo "-- curfew for unnamed devices (this PC, not named)"
if [ -z "$MAC" ]; then
	echo "  skip  (MAC of this PC unknown)"
else
	cleanup2() {
		r 'uci -q delete custos.cutest_unk; uci -q delete custos.cutest_dev; uci commit custos; /usr/libexec/custos/apply >/dev/null 2>&1; /usr/libexec/custos/apply curfew >/dev/null 2>&1' || true
	}
	trap cleanup2 EXIT INT TERM
	r "uci -q delete custos.cutest_dev; uci set custos.cutest_unk=curfew; uci set custos.cutest_unk.name='Selftest unnamed'; uci set custos.cutest_unk.enabled=1; uci set custos.cutest_unk.unknown=1; uci set custos.cutest_unk.start=00:00; uci set custos.cutest_unk.stop=23:59; uci commit custos; /usr/libexec/custos/apply >/dev/null 2>&1; /usr/libexec/custos/apply curfew >/dev/null 2>&1; true"
	t0=$(date +%s)
	if dns_wait example.org blocked; then ok "unnamed PC blocked after $(( $(date +%s) - t0 ))s ($a)"; else bad "unnamed PC not blocked (${a:-no answer})"; fi
	r 'curl -s http://127.0.0.1:3000/control/filtering/status | jsonfilter -e "@.user_rules[*]" | grep "client=~"' | sed 's/^/        /'
	check "router itself still resolves" r 'nslookup example.org 127.0.0.1 | sed -n "/^Name:/,\$p" | grep -q "Address.*[1-9]"'
	check "router: 127.0.0.1 not blocked" r 'curl -s "http://127.0.0.1:3000/control/filtering/check_host?name=pool.ntp.org&client=127.0.0.1" | jsonfilter -e @.reason | grep -qv "^Filtered"'
	check "router: own LAN address not blocked" r 'curl -s "http://127.0.0.1:3000/control/filtering/check_host?name=pool.ntp.org&client=$(uci get network.lan.ipaddr | cut -d/ -f1)" | jsonfilter -e @.reason | grep -qv "^Filtered"'
	check "router: ::1 and every own address not blocked" r 'for a in ::1 $(ip -o addr show | sed -n "s/.* inet6\{0,1\} \([0-9a-f.:]*\)\/.*/\1/p" | grep -v "^fe80"); do curl -s "http://127.0.0.1:3000/control/filtering/check_host?name=pool.ntp.org&client=$a" | jsonfilter -e @.reason | grep -q "^Filtered" && exit 1; done; true'
	check "unnamed Tailscale client (100.64.0.99) blocked" r 'curl -s "http://127.0.0.1:3000/control/filtering/check_host?name=example.org&client=100.64.0.99" | jsonfilter -e @.reason | grep -q "^FilteredBlackList"'
	check "Activity reason: curfew (unnamed device)" r 'ubus call custos querylog "{\"limit\":20,\"search\":\"example.org\"}" | jsonfilter -e "@.entries[*].curfew" | grep -qx unnamed'
	# named now, without a curfew of its own: not blocked any more
	r "uci set custos.cutest_dev=device; uci set custos.cutest_dev.name='Custos selftest'; uci set custos.cutest_dev.mac='$MAC'; uci commit custos; /usr/libexec/custos/apply curfew >/dev/null 2>&1; true"
	t0=$(date +%s)
	if dns_wait example.org open; then ok "named PC (no own curfew) open again after $(( $(date +%s) - t0 ))s ($a)"; else bad "named PC still blocked (${a:-no answer})"; fi
	cleanup2; trap - EXIT INT TERM
	if dns_wait example.org open; then ok "curfew for unnamed devices removed, PC open"; else bad "still blocked after cleanup"; fi
fi

if [ -n "${CUSTOS_TEST_V6:-}" ]; then
	echo "-- direct IPv6 for Tailscale (vpn.ipv6_direct on, then off)"
	v6_off() { r 'uci set custos.vpn.ipv6_direct=0; uci commit custos; /usr/libexec/custos/apply >/dev/null 2>&1' || true; }
	trap v6_off EXIT INT TERM
	r 'uci show network > /tmp/v6-net.before'
	r 'uci set custos.vpn.ipv6_direct=1; uci commit custos; /usr/libexec/custos/apply >/dev/null 2>&1; sleep 20'
	check "lan6: dhcpv6, no prefix, no ISP DNS" r '[ "$(uci get network.lan6.proto)" = dhcpv6 ] && [ "$(uci get network.lan6.reqprefix)" = no ] && [ "$(uci get network.lan6.peerdns)" = 0 ]'
	r 'echo "lan6 addresses: $(ubus call network.interface.lan6 status | jsonfilter -e "@[\"ipv6-address\"][*].address" | tr "\n" " ")"; ip -6 addr show dev br-lan scope global | grep inet6' | sed 's/^/        /'
	check "nft: UDP 41641 accepted from 2000::/3" r 'nft list ruleset | grep "Custos-IPv6-Tailscale" | grep -q "udp dport 41641"'
	check "nft: other TCP/UDP from 2000::/3 rejected" r 'nft list ruleset | grep "Custos-IPv6-no-services" | grep -q "2000::/3"'
	check "still no RA / DHCPv6 from Custos" r '[ "$(uci -q get dhcp.lan.ra)" = disabled ] && [ "$(uci -q get dhcp.lan.dhcpv6)" = disabled ] && ! uci -q get dhcp.lan6'
	check "still only AdGuard Home as DNS of Custos" r '! grep -q "^nameserver .*:" /tmp/resolv.conf.d/resolv.conf.auto 2>/dev/null && grep -qx "nameserver 127.0.0.1" /etc/resolv.conf'
	check "tailscaled on UDP 41641" r 'netstat -lnu 2>/dev/null | grep -q ":41641 "'
	r 'tailscale netcheck 2>&1 | grep -E "UDP|IPv4|IPv6|Nearest"' | sed 's/^/        /'
	A6="$(r 'ubus call network.interface.lan6 status | jsonfilter -e "@[\"ipv6-address\"][0].address"')"
	if [ -n "$A6" ] && [ -n "${V6OK:-}" ]; then
		# this PC's source is in 2000::/3: the real rule is exercised
		for p in 22 80 443 53 54; do
			if nc -6 -z -w 3 "$A6" $p 2>/dev/null; then bad "TCP $p open on $A6 from a global address"; else ok "TCP $p closed on $A6"; fi
		done
		if dig +short +time=3 +tries=1 @"$A6" example.com 2>/dev/null | grep -q .; then bad "DNS answers on $A6"; else ok "no DNS on $A6"; fi
	else
		echo "  skip  port probes over IPv6 (no lan6 address on Custos, or no global IPv6 on this PC)"
	fi
	if [ -n "${CUSTOS_TS_PEER:-}" ]; then r "tailscale ping -c 3 $CUSTOS_TS_PEER 2>&1 | tail -3" | sed 's/^/        /'; fi
	r 'uci set custos.vpn.ipv6_direct=0; uci commit custos; /usr/libexec/custos/apply >/dev/null 2>&1; sleep 5'
	check "off: lan6 gone, network config as before" r '! uci -q get network.lan6 && uci show network | cmp -s - /tmp/v6-net.before'
	check "off: no IPv6 rules in nft" r '! nft list ruleset | grep -q Custos-IPv6'
	r 'rm -f /tmp/v6-net.before'
	trap - EXIT INT TERM
fi

echo "-- log"
r 'logread -e custos | tail -5' | sed 's/^/        /'

echo "==> $pass ok, $fail failed"
[ "$fail" = 0 ]
