#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Behaviour tests for the Custos backend, on the build host.
#
#   tests/run.sh <feed dir> <output dir>
#
# Runs apply and the rpcd plugin of <feed dir> against a fake AdGuard Home
# (tests/mock_agh.py on 127.0.0.1:3000), a fake uci module and stubs for
# ubus/ping/ip/logger/init scripts. Everything they do (AGH requests with
# bodies, uci commits, reloads, log lines, final state) is written to
# <output dir>. Running it on two trees and diffing the outputs shows whether
# a change altered behaviour:
#
#   tests/compare.sh            # HEAD vs working tree
#
# Needs: the host ucode from the OpenWrt tree (staging_dir/hostpkg/bin/ucode)
# or UCODE=..., python3, curl.
set -eu

SRC="$(cd "$1" && pwd)"
OUT="$2"
TESTS="$(cd "$(dirname "$0")" && pwd)"
TOP="${OPENWRT_TOP:-$(cd "$TESTS/../.." && pwd)}"
UCODE="${UCODE:-$TOP/staging_dir/hostpkg/bin/ucode}"
[ -x "$UCODE" ] || { echo "host ucode not found: $UCODE (set UCODE=)" >&2; exit 1; }
PORT=3000

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
rm -f "$OUT"/*.txt
WORK="$(mktemp -d "${TMPDIR:-/tmp}/custos-test.XXXXXX")"
ROOT="$WORK/root"
trap 'kill "$AGH_PID" 2>/dev/null; [ -n "${KEEP_WORK:-}" ] || rm -rf "$WORK"' EXIT INT TERM

# --- sandbox: the package files, absolute paths moved under $ROOT ----------
mkdir -p "$ROOT/lib" "$ROOT/bin" "$ROOT/usr/share/custos" "$ROOT/etc/init.d" \
	"$ROOT/usr/libexec/custos" "$ROOT/tmp" "$ROOT/var/run" "$ROOT/lib/apk/db"
patch_paths() {
	sed -e "s|/var/run/custos|$ROOT/var/run/custos|g" \
	    -e "s|/usr/share/custos/|$ROOT/usr/share/custos/|g" \
	    -e "s|/etc/adguardhome/|$ROOT/etc/adguardhome/|g" \
	    -e "s|/tmp/dhcp.leases|$ROOT/tmp/dhcp.leases|g" \
	    -e "s|/lib/apk/db/installed|$ROOT/lib/apk/db/installed|g" \
	    -e "s|/usr/lib/opkg/status|$ROOT/usr/lib/opkg/status|g" \
	    -e "s|/usr/libexec/custos/apply|$ROOT/usr/libexec/custos/apply|g" \
	    -e "s|/etc/init.d/|$ROOT/etc/init.d/|g" \
	    -e "s|/usr/sbin/tailscale|$ROOT/usr/sbin/tailscale|g" \
	    -e "s|^#!/usr/bin/ucode.*||" "$1" > "$2"
}
F="$SRC/custos/files"
patch_paths "$F/lib.uc" "$ROOT/lib/custos.uc"
patch_paths "$F/apply.uc" "$WORK/apply.uc"
patch_paths "$F/rpcd.uc" "$WORK/rpcd.uc"
cp "$TESTS/mock/uci.uc" "$ROOT/lib/uci.uc"
cp "$F/blocklists.json" "$ROOT/usr/share/custos/blocklists.json"

export CUSTOS_TEST_UCI="$WORK/uci.json"
export CUSTOS_TEST_TRACE="$WORK/trace"
SPAWN="$WORK/spawn"

# --- stubs ------------------------------------------------------------------
stub() { printf '#!/bin/sh\n%s\n' "$2" > "$1"; chmod +x "$1"; }
for s in network dnsmasq odhcpd firewall; do
	stub "$ROOT/etc/init.d/$s" "echo \"INIT $s \$*\" >> '$CUSTOS_TEST_TRACE'"
done
stub "$ROOT/usr/libexec/custos/apply" "echo \"SPAWN apply \$*\" >> '$SPAWN'"
stub "$ROOT/bin/logger" "echo \"LOGGER \$*\" >> '$CUSTOS_TEST_TRACE'"
stub "$ROOT/bin/sleep" "echo \"SLEEP \$*\" >> '$SPAWN'"
stub "$ROOT/bin/ping" 'for a; do ip=$a; done
echo "PING $ip" >> "$CUSTOS_TEST_TRACE"
case "$ip" in 192.168.0.1|9.9.9.9) exit 0 ;; *) exit 1 ;; esac'
stub "$ROOT/bin/ip" 'case "$1" in
-o) echo "1: lo    inet 127.0.0.1/8 scope host lo\\       valid_lft forever preferred_lft forever"
    echo "4: br-lan    inet 192.168.0.14/24 brd 192.168.0.255 scope global br-lan\\       valid_lft forever"
    echo "4: br-lan    inet6 fe80::9683:c4ff:fe8b:4603/64 scope link \\       valid_lft forever"
    echo "5: tailscale0    inet 100.102.154.60/32 scope global tailscale0\\       valid_lft forever" ;;
*) echo "192.168.0.101 dev br-lan lladdr 00:11:22:33:44:55 REACHABLE"
   echo "192.168.0.150 dev br-lan lladdr de:ad:be:ef:00:01 STALE" ;;
esac'
stub "$ROOT/bin/ubus" 'case "$*" in
*lan6*) echo "{\"up\":true,\"ipv6-address\":[{\"address\":\"2a05:4f46:70d:f700:9683:c4ff:fe8b:4603\",\"mask\":64}]}" ;;
*adguardhome*) echo "{\"adguardhome\":{\"instances\":{\"adguardhome\":{\"running\":true}}}}" ;;
*) echo "{\"up\":true,\"ipv4-address\":[{\"address\":\"192.168.0.14\",\"mask\":24}]}" ;;
esac'
export PATH="$ROOT/bin:$PATH"

printf '00:00:01 00:11:22:33:44:55 192.168.0.101 kid-tablet *\n00:00:02 aa:bb:cc:dd:ee:ff 192.168.0.102 * *\n' \
	> "$ROOT/tmp/dhcp.leases"

# --- fake AdGuard Home ------------------------------------------------------
AGH_STATE="$WORK/agh.json"
FILTERDIR="$ROOT/etc/adguardhome/work/data/filters"
cat > "$WORK/fixtures.json" <<'EOF'
{
 "adblock/nsfw.txt": ["pornhub.com", "adult.example", "sub.school.org", "deep.sub.school.org"],
 "adblock/nosafesearch.txt": ["search-nosafe.example"],
 "adblock/doh-vpn-proxy-bypass.txt": ["dns.google", "vpn.example"],
 "adblock/pro.txt": ["ads.example", "tracker.example"],
 "adblock/multi.txt": ["ads.example"]
}
EOF
echo '{}' > "$AGH_STATE"
python3 "$TESTS/mock_agh.py" $PORT "$AGH_STATE" "$CUSTOS_TEST_TRACE" "$FILTERDIR" "$WORK/fixtures.json" &
AGH_PID=$!
i=0
until curl -s -o /dev/null "http://127.0.0.1:$PORT/control/status"; do
	i=$((i + 1)); [ $i -lt 50 ] || { echo "mock AGH did not start" >&2; exit 1; }
	/bin/sleep 0.1
done

# --- helpers ----------------------------------------------------------------
agh_fresh() {
	cat > "$AGH_STATE" <<'EOF'
{"filters": [], "user_rules": [], "upstream_dns": ["https://dns10.quad9.net/dns-query"],
 "safesearch": {"enabled": false}, "blocked_services": {"ids": [], "schedule": {"time_zone": "Local"}},
 "clients": [], "next_id": 1}
EOF
}
uci_fresh() {	# <custos sections json>
	cat > "$CUSTOS_TEST_UCI" <<EOF
{
 "custos": $1,
 "network": [
  {".name": "loopback", ".type": "interface", "device": "lo", "proto": "static"},
  {".name": "cfg030f15", ".type": "device", "name": "br-lan", "type": "bridge", "ports": ["lan"]},
  {".name": "lan", ".type": "interface", "device": "br-lan", "proto": "static", "ipaddr": "192.168.1.1", "netmask": "255.255.255.0"},
  {".name": "wan", ".type": "interface", "device": "wan", "proto": "dhcp"},
  {".name": "wan6", ".type": "interface", "device": "wan", "proto": "dhcpv6"}
 ],
 "dhcp": [
  {".name": "cfg01411c", ".type": "dnsmasq", "port": "54"},
  {".name": "lan", ".type": "dhcp", "interface": "lan", "dhcp_option": ["6,0.0.0.0", "3,10.0.0.1"], "force": "1"}
 ]
}
EOF
}
DEFAULT_CUSTOS='[
 {".name": "main", ".type": "custos"},
 {".name": "connection", ".type": "connection", "ipaddr": "192.168.0.14/24", "gateway": "192.168.0.1"},
 {".name": "filtering", ".type": "filtering", "blocklist": ["pro", "tif.medium", "nsfw", "hoster",
   "dns-rebind-protection", "social", "nosafesearch", "native.samsung", "native.winoffice",
   "native.amazon", "native.apple", "native.huawei"]}
]'
rundir_fresh() {
	rm -rf "$ROOT/var/run/custos" "$FILTERDIR"
	: > "$CUSTOS_TEST_TRACE"; : > "$SPAWN"
	touch -d '-2 hours' "$ROOT/lib/apk/db/installed"
}
apply() {
	echo "### apply $*" >> "$CUSTOS_TEST_TRACE"
	set +e
	"$UCODE" -S -L "$ROOT/lib" "$WORK/apply.uc" "$@" >> "$CUSTOS_TEST_TRACE" 2>&1
	echo "### exit $?" >> "$CUSTOS_TEST_TRACE"
	set -e
}
rpcd() {
	echo "### rpcd $*" >> "$CUSTOS_TEST_TRACE"
	"$UCODE" -S -L "$ROOT/lib" "$TESTS/rpcd_driver.uc" "$WORK/rpcd.uc" "$@" >> "$CUSTOS_TEST_TRACE" 2>&1 || true
	/bin/sleep 0.3	# let background spawns land in $SPAWN
}
snapshot() {	# <name>
	o="$OUT/$1.txt"
	{
		echo "=== trace"; cat "$CUSTOS_TEST_TRACE"
		echo "=== spawn"; sort "$SPAWN"
		echo "=== uci"; python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])), indent=1, sort_keys=True))' "$CUSTOS_TEST_UCI"
		echo "=== agh"; python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])), indent=1, sort_keys=True))' "$AGH_STATE"
		echo "=== apply.json"
		[ -f "$ROOT/var/run/custos/apply.json" ] &&
			python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d.pop("time",None); print(json.dumps(d, indent=1, sort_keys=True))' "$ROOT/var/run/custos/apply.json"
		echo "=== rundir"; ls "$ROOT/var/run/custos" 2>/dev/null | grep -v -e '^agh-req' -e '^apply.lock$' || true
		echo "=== apk db touched: $( [ "$(stat -c %Y "$ROOT/lib/apk/db/installed")" -gt "$(( $(date +%s) - 600 ))" ] && echo yes || echo no)"
	} | sed "s|$ROOT|<ROOT>|g; s|$WORK|<WORK>|g" > "$o"
	echo "  $1"
}

echo "==> $SRC"

# A: first boot, empty AdGuard Home
rundir_fresh; agh_fresh; uci_fresh "$DEFAULT_CUSTOS"
apply
snapshot A-fresh

# B: second run changes nothing
: > "$CUSTOS_TEST_TRACE"
apply
snapshot B-idempotent

# C: own rules, devices, services; AGH holds foreign/obsolete/disabled/empty lists
rundir_fresh; uci_fresh '[
 {".name": "main", ".type": "custos"},
 {".name": "connection", ".type": "connection", "ipaddr": "10.0.0.5", "gateway": "10.0.0.1"},
 {".name": "filtering", ".type": "filtering", "blocklist": ["multi", "nsfw", "social"],
  "blocked_service": ["tiktok", "roblox"],
  "block_domain": ["own.example", "Bad Domain!", "UPPER.example"],
  "allow_domain": ["pornhub.com", "www.pornhub.com", "school.org", "fine.org", "BAD..", "Fine2.ORG"]},
 {".name": "cfg01", ".type": "device", "name": "Kid tablet", "mac": "00:11:22:33:44:55"},
 {".name": "cfg02", ".type": "device", "name": "Laptop", "mac": "AA:BB:CC:DD:EE:FF", "role": "trusted"},
 {".name": "cfg03", ".type": "device", "name": "No MAC"}
]'
B=https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock
cat > "$AGH_STATE" <<EOF
{"filters": [
  {"id": 11, "url": "https://example.org/foreign.txt", "name": "Foreign", "enabled": true, "rules_count": 5},
  {"id": 12, "url": "$B/pro.txt", "name": "HaGeZi Pro", "enabled": true, "rules_count": 2},
  {"id": 13, "url": "$B/social.txt", "name": "HaGeZi Social networks", "enabled": false, "rules_count": 3},
  {"id": 14, "url": "$B/nsfw.txt", "name": "HaGeZi Adult content (NSFW)", "enabled": true, "rules_count": 0}],
 "user_rules": ["||old.example^"], "upstream_dns": ["https://dns.quad9.net/dns-query", "https://dns.mullvad.net/dns-query", "[/lan/]127.0.0.1:54"],
 "safesearch": {"enabled": true, "bing": true, "duckduckgo": true, "ecosia": true, "google": true, "pixabay": true, "yandex": false, "youtube": true},
 "blocked_services": {"ids": ["tiktok"], "schedule": {"time_zone": "Local"}},
 "clients": [{"name": "Old device", "ids": ["11:11:11:11:11:11"]},
             {"name": "Laptop", "ids": ["aa:bb:cc:dd:ee:00"], "use_global_settings": true, "filtering_enabled": true,
              "use_global_blocked_services": true, "safe_search": {"enabled": false}}],
 "next_id": 20}
EOF
apply
snapshot C-rules-devices

# D: no internet: list download fails, cron retries until it works
rundir_fresh; agh_fresh; uci_fresh "$DEFAULT_CUSTOS"
python3 - "$AGH_STATE" <<'EOF'
import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["offline"]=True; json.dump(d,open(p,"w"))
EOF
apply
apply retry
python3 - "$AGH_STATE" <<'EOF'
import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["offline"]=False; json.dump(d,open(p,"w"))
EOF
apply retry
apply retry
snapshot D-offline-retry

# E: first boot from uci-defaults: network/dhcp only, nothing reloaded
rundir_fresh; agh_fresh; uci_fresh "$DEFAULT_CUSTOS"
apply boot
snapshot E-boot

# G: cron retry after a good run still busts the LuCI cache once per boot
rundir_fresh; agh_fresh; uci_fresh "$DEFAULT_CUSTOS"
mkdir -p "$ROOT/var/run/custos"
echo '{"state":"ok","time":1,"changes":[],"errors":[]}' > "$ROOT/var/run/custos/apply.json"
apply retry
snapshot G-retry-cachebust

# H: apply while another apply holds the lock
rundir_fresh; agh_fresh; uci_fresh "$DEFAULT_CUSTOS"
apply
python3 - "$AGH_STATE" <<'EOF'
import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["slow_status"]=True; json.dump(d,open(p,"w"))
EOF
: > "$CUSTOS_TEST_TRACE"
"$UCODE" -S -L "$ROOT/lib" "$WORK/apply.uc" > /dev/null 2>&1 &
FIRST=$!
/bin/sleep 0.7
echo "### second apply while the first one runs" >> "$CUSTOS_TEST_TRACE"
"$UCODE" -S -L "$ROOT/lib" "$WORK/apply.uc" >> "$CUSTOS_TEST_TRACE" 2>&1
echo "### exit $?" >> "$CUSTOS_TEST_TRACE"
wait $FIRST
echo "### first apply done, lock released?" >> "$CUSTOS_TEST_TRACE"
python3 - "$AGH_STATE" <<'EOF'
import json,sys; p=sys.argv[1]; d=json.load(open(p)); d.pop("slow_status"); json.dump(d,open(p,"w"))
EOF
apply
snapshot H-locked

# I: curfews (feature test, not part of the HEAD comparison: CUSTOS_FEATURE_TESTS=1)
if [ -n "${CUSTOS_FEATURE_TESTS:-}" ]; then
rundir_fresh; agh_fresh; uci_fresh '[
 {".name": "main", ".type": "custos"},
 {".name": "connection", ".type": "connection", "ipaddr": "192.168.0.14/24", "gateway": "192.168.0.1"},
 {".name": "filtering", ".type": "filtering", "blocklist": ["pro"], "allow_domain": ["fine.org"]},
 {".name": "cfg01", ".type": "device", "name": "Kid tablet", "mac": "00:11:22:33:44:55"},
 {".name": "cfg02", ".type": "device", "name": "Bad\u0027name", "mac": "aa:bb:cc:dd:ee:ff"},
 {".name": "cfg03", ".type": "device", "name": "Offline", "mac": "12:34:56:78:9a:bc"},
 {".name": "cf1", ".type": "curfew", "name": "Always", "enabled": "1", "device": ["cfg01", "cfg02", "cfg03", "nope"], "start": "00:00", "stop": "23:59"},
 {".name": "cf2", ".type": "curfew", "name": "Disabled", "enabled": "0", "device": ["cfg01"], "start": "00:00", "stop": "23:59"},
 {".name": "cf3", ".type": "curfew", "name": "Broken", "device": ["cfg01"], "start": "25:00", "stop": "06:00"}
]'
apply
snapshot I-curfew-noclock
date +%s > "$ROOT/var/run/custos/time-synced"
apply
apply curfew
python3 - "$CUSTOS_TEST_UCI" <<'EOF'
import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["custos"]=[s for s in d["custos"] if s.get(".type")!="curfew"]; json.dump(d,open(p,"w"))
EOF
apply curfew
apply curfew
snapshot I-curfew
fi

# I2: curfew for unnamed devices (feature test)
if [ -n "${CUSTOS_FEATURE_TESTS:-}" ]; then
rundir_fresh; agh_fresh; uci_fresh '[
 {".name": "main", ".type": "custos"},
 {".name": "connection", ".type": "connection", "ipaddr": "192.168.0.14/24", "gateway": "192.168.0.1"},
 {".name": "filtering", ".type": "filtering", "blocklist": ["pro"]},
 {".name": "cfg01", ".type": "device", "name": "Kid tablet", "mac": "00:11:22:33:44:55"},
 {".name": "cfg02", ".type": "device", "name": "Parent phone", "mac": "aa:bb:cc:dd:ee:ff", "tailscale_ip": "100.90.1.2"},
 {".name": "cf1", ".type": "curfew", "name": "Night", "enabled": "1", "unknown": "1", "device": ["cfg01"], "start": "00:00", "stop": "23:59"}
]'
apply
snapshot I2-unknown-noclock
date +%s > "$ROOT/var/run/custos/time-synced"
: > "$CUSTOS_TEST_TRACE"
apply curfew
python3 - "$CUSTOS_TEST_UCI" <<'EOF2'
import json,sys; p=sys.argv[1]; d=json.load(open(p))
for s in d["custos"]:
    if s.get(".type")=="curfew": s["unknown"]="0"
json.dump(d,open(p,"w"))
EOF2
apply curfew
python3 - "$CUSTOS_TEST_UCI" <<'EOF2'
import json,sys; p=sys.argv[1]; d=json.load(open(p))
for s in d["custos"]:
    if s.get(".type")=="curfew": s["unknown"]="1"; s["device"]=[]
json.dump(d,open(p,"w"))
EOF2
apply curfew
snapshot I2-unknown
fi

# V6: direct IPv6 for Tailscale on, then off again (feature test)
if [ -n "${CUSTOS_FEATURE_TESTS:-}" ]; then
mkdir -p "$ROOT/usr/sbin"
TS_STATE="$WORK/ts-running"
stub "$ROOT/etc/init.d/tailscale" "echo \"INIT tailscale \$*\" >> '$CUSTOS_TEST_TRACE'
case \"\$1\" in running) [ -f '$TS_STATE' ] ;; start) touch '$TS_STATE' ;; stop) rm -f '$TS_STATE' ;; esac"
stub "$ROOT/usr/sbin/tailscale" "echo \"TAILSCALE \$*\" >> '$CUSTOS_TEST_TRACE'
[ \"\$1\" = status ] && echo '{\"BackendState\":\"Running\",\"Self\":{\"HostName\":\"custos\",\"TailscaleIPs\":[\"100.101.102.103\"],\"Online\":true},\"Peer\":{\"k1\":{\"HostName\":\"kid\",\"TailscaleIPs\":[\"100.90.1.2\"],\"Online\":true,\"Active\":true,\"CurAddr\":\"[2a00::1]:41641\",\"Relay\":\"fra\"}}}'
exit 0"
rundir_fresh; agh_fresh; uci_fresh "$DEFAULT_CUSTOS"
python3 - "$CUSTOS_TEST_UCI" <<'EOF2'
import json,sys; p=sys.argv[1]; d=json.load(open(p))
d["custos"].append({".name":"vpn",".type":"vpn","enabled":"1"})
d["firewall"]=[{".name":"cfg01dc81",".type":"defaults","input":"REJECT"},
 {".name":"cfg02dc81",".type":"zone","name":"lan","network":["lan"],"input":"ACCEPT","output":"ACCEPT","forward":"ACCEPT"},
 {".name":"cfg03dc81",".type":"zone","name":"wan","network":["wan","wan6"],"input":"REJECT","masq":"1"}]
d["tailscale"]=[{".name":"settings",".type":"settings","port":"12345","state_file":"/etc/tailscale/tailscaled.state"}]
json.dump(d,open(p,"w"))
EOF2
apply
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps({k:d[k] for k in ("network","firewall","dhcp")}, sort_keys=True))' "$CUSTOS_TEST_UCI" > "$WORK/v6-before"
: > "$CUSTOS_TEST_TRACE"
python3 - "$CUSTOS_TEST_UCI" <<'EOF2'
import json,sys; p=sys.argv[1]; d=json.load(open(p))
for s in d["custos"]:
    if s[".name"]=="vpn": s["ipv6_direct"]="1"
json.dump(d,open(p,"w"))
EOF2
apply
rpcd vpn_status
snapshot V6-on
: > "$CUSTOS_TEST_TRACE"
apply
echo "### second apply with ipv6_direct=1 done" >> "$CUSTOS_TEST_TRACE"
python3 - "$CUSTOS_TEST_UCI" <<'EOF2'
import json,sys; p=sys.argv[1]; d=json.load(open(p))
for s in d["custos"]:
    if s[".name"]=="vpn": s["ipv6_direct"]="0"
json.dump(d,open(p,"w"))
EOF2
apply
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps({k:d[k] for k in ("network","firewall","dhcp")}, sort_keys=True))' "$CUSTOS_TEST_UCI" > "$WORK/v6-after"
if cmp -s "$WORK/v6-before" "$WORK/v6-after"; then echo "### RESTORED network/firewall/dhcp: yes" >> "$CUSTOS_TEST_TRACE"; else echo "### RESTORED network/firewall/dhcp: NO" >> "$CUSTOS_TEST_TRACE"; diff "$WORK/v6-before" "$WORK/v6-after" >> "$CUSTOS_TEST_TRACE"; fi
apply
rm -f "$ROOT/usr/sbin/tailscale" "$ROOT/etc/init.d/tailscale" "$TS_STATE"
snapshot V6-off
fi

# V: Tailscale on, then off (feature test)
if [ -n "${CUSTOS_FEATURE_TESTS:-}" ]; then
mkdir -p "$ROOT/usr/sbin"
TS_STATE="$WORK/ts-running"
stub "$ROOT/etc/init.d/tailscale" "echo \"INIT tailscale \$*\" >> '$CUSTOS_TEST_TRACE'
case \"\$1\" in running) [ -f '$TS_STATE' ] ;; start) touch '$TS_STATE' ;; stop) rm -f '$TS_STATE' ;; esac"
stub "$ROOT/usr/sbin/tailscale" "echo \"TAILSCALE \$*\" >> '$CUSTOS_TEST_TRACE'
[ \"\$1\" = status ] && echo '{\"BackendState\":\"Running\",\"Self\":{\"HostName\":\"custos\",\"TailscaleIPs\":[\"100.101.102.103\"],\"Online\":true}}'
exit 0"
rundir_fresh; agh_fresh; uci_fresh "$DEFAULT_CUSTOS"
python3 - "$CUSTOS_TEST_UCI" <<'EOF'
import json,sys; p=sys.argv[1]; d=json.load(open(p))
d["custos"].append({".name":"vpn",".type":"vpn","enabled":"1"})
d["firewall"]=[{".name":"cfg01dc81",".type":"defaults","input":"REJECT"},
 {".name":"cfg02dc81",".type":"zone","name":"lan","network":["lan"],"input":"ACCEPT","output":"ACCEPT","forward":"ACCEPT"},
 {".name":"cfg03dc81",".type":"zone","name":"wan","network":["wan","wan6"],"input":"REJECT","masq":"1"}]
json.dump(d,open(p,"w"))
EOF
apply
snapshot V-vpn-on
: > "$CUSTOS_TEST_TRACE"
apply
rpcd vpn_status
rpcd vpn_login
python3 - "$CUSTOS_TEST_UCI" <<'EOF'
import json,sys; p=sys.argv[1]; d=json.load(open(p))
for s in d["custos"]:
    if s[".name"]=="vpn": s["enabled"]="0"
json.dump(d,open(p,"w"))
EOF
apply
rm -f "$ROOT/usr/sbin/tailscale" "$ROOT/etc/init.d/tailscale"
snapshot V-vpn
fi

# F: the rpcd plugin (web UI) on top of scenario C
rundir_fresh; uci_fresh '[
 {".name": "main", ".type": "custos"},
 {".name": "connection", ".type": "connection", "ipaddr": "192.168.0.14/24", "gateway": "192.168.0.1"},
 {".name": "filtering", ".type": "filtering", "blocklist": ["pro", "nsfw"], "allow_domain": ["fine.org"], "block_domain": "own.example"},
 {".name": "cfg01", ".type": "device", "name": "Kid tablet", "mac": "00:11:22:33:44:55"}
]'
agh_fresh
apply
: > "$CUSTOS_TEST_TRACE"
rpcd status
rpcd hosts
rpcd services
rpcd lists
rpcd list_domains '{"id":"nsfw","search":"school"}'
rpcd list_domains '{"id":"nsfw"}'
rpcd list_domains '{"id":"nsfw","search":"a b"}'
rpcd list_domains '{"id":"nope"}'
rpcd list_domains '{"id":"gambling"}'
rpcd querylog '{"limit":10}'
rpcd querylog '{"limit":9999,"blocked":true,"search":"porn"}'
rpcd querylog '{"search":"x;rm -rf"}'
rpcd check '{"domain":"https://PornHub.com:443/x"}'
rpcd check '{"domain":"www.google.com"}'
rpcd check '{"domain":"own.example"}'
rpcd check '{"domain":"-bad-"}'
rpcd rule '{"domain":"www.pornhub.com","action":"allow"}'
rpcd rule '{"domain":"New.org","action":"allow"}'
rpcd rule '{"domain":"x.org","action":"block"}'
rpcd rule '{"domain":"new.org","action":"remove"}'
rpcd rule '{"domain":"own.example","action":"remove"}'
rpcd rule '{"domain":"x.org","action":"nuke"}'
rpcd set_connection '{"ipaddr":"192.168.0.20/24","gateway":"192.168.0.1"}'
rpcd set_connection '{"ipaddr":"192.168.0.300/24","gateway":"192.168.0.1"}'
rpcd set_connection '{"ipaddr":"192.168.0.20/31","gateway":"192.168.0.1"}'
rpcd refresh_lists
rpcd apply
snapshot F-rpcd

# Unit tests of the pure functions (feature tests)
if [ -n "${CUSTOS_FEATURE_TESTS:-}" ]; then
	"$UCODE" -S -L "$ROOT/lib" "$TESTS/unit.uc" > "$OUT/unit.txt" 2>&1 || { cat "$OUT/unit.txt"; exit 1; }
	echo "  unit: $(tail -1 "$OUT/unit.txt")"
fi

echo "==> results in $OUT"
