# Custos

Family-safe DNS filtering for every device in your home, built on
**OpenWrt 25.12.5**. One small box next to your CPE (the router your ISP gave
you), one cable, and every phone, laptop, TV and console on the network gets:

- [HaGeZi](https://github.com/hagezi/dns-blocklists) block lists in AdGuard
  Home: ads, trackers, malware, adult content, social networks, telemetry
- SafeSearch enforced on Google, YouTube (Restricted Mode), Bing, DuckDuckGo
  and others
- blocked apps and services (TikTok, Roblox, Fortnite, …)
- bypass protection: DNS-over-HTTPS resolvers, VPN/proxy services, iCloud
  Private Relay, Opera Mini data saving
- adult content, SafeSearch and bypass protection are **always on** and cannot
  be overridden with *Allow*
- **curfews**: times when a named device gets no internet (e.g. school nights
  21:30–06:30)
- **protection on the go** (optional): family phones send their DNS lookups
  through Tailscale to Custos, also on mobile data, so the same filtering and
  curfews apply away from home. Only DNS goes through the tunnel
- a LuCI web UI: *Home*, *Activity*, *Block lists*, *Curfew*, *VPN*,
  *CPE connection*, *Devices*

![The Custos Home page in LuCI: protection status, checks, numbers, recently and top blocked domains](docs/luci-home.png)

This repository is an **OpenWrt feed**: it holds only the Custos packages and
the build script. The rest is vanilla OpenWrt.

```
build.sh            one command: device config + per-build settings + make
configs/            target and package set per device
custos/             backend package (apply engine, ubus API, AdGuard Home config)
luci-app-custos/    the web UI
tests/              host tests (fake AdGuard Home) and on-device checks
```

## How it works

```text
                       internet
                           │
                  ┌────────┴────────┐
                  │       CPE       │ 192.168.0.1
                  │ gateway, NAT,   │ DHCP server: off
                  │ firewall, Wi-Fi │
                  └──┬─────┬─────┬──┘
                     │     │     │
           ┌─────────┴──┐ phone laptop ...
           │   Custos   │ 192.168.0.14
           │  (Brume 2) │ DHCP + DNS filter
           └────────────┘
```

The CPE stays the router. Custos hands out IP addresses (DHCP) and tells every
device "your gateway is the CPE, your DNS server is me". DNS queries go to
AdGuard Home on Custos; allowed ones are forwarded over DNS-over-HTTPS to
Quad9 and Mullvad DNS. The traffic itself never passes through Custos.

## What you need

- GL.iNet **GL-MT2500 / GL-MT2500A Brume 2**. Other devices supported by
  OpenWrt work too: Custos needs one Ethernet port, 512 MB RAM and 128 MB of
  storage. Closest to the Brume 2 (small, wired only, two or more Ethernet ports) are
  the FriendlyElec NanoPi R2S / R3S / R5S / R6S and the Radxa E20C. Common
  boards like the Raspberry Pi 4 / 5 or any x86-64 PC work as well. The
  GL.iNet Brume 3 (GL-MT5000) is not supported by OpenWrt 25.12 yet. A new
  device needs its own `configs/<device>.config` (copy an existing one and
  change the target lines).
- a PC with an Ethernet port and two Ethernet cables
- admin access to your CPE's web interface (to switch its DHCP off)
- for building: Linux (Debian 12 / Ubuntu 22.04 or newer), ~40 GB free disk,
  1–2 hours for the first build

## Quick start: download a release

You don't have to build anything. Every
[release](https://github.com/martincvitic19/custos/releases/latest) has a
ready-made image for the Brume 2:

| File | For |
|---|---|
| `…-glinet_gl-mt2500-airoha-squashfs-sysupgrade.bin` | Brume 2 with the Airoha PHY (newer units) |
| `…-glinet_gl-mt2500-squashfs-sysupgrade.bin` | older Brume 2 units |
| `sha256sums` | checksums: `sha256sum -c sha256sums --ignore-missing` |
| `*.bom.cdx.json` | the SBOM: every package and version in the image |

A release image expects your CPE at `192.168.0.1` and puts Custos at
`192.168.0.14`; you can change both after the first login under
*CPE connection*. It has **no root password**: the first time you open the
web UI, log in as `root` with an empty password and set one under
*System → Administration*, before anything else. Then continue with
[3. First flash](#3-first-flash).

To bake in your own address, password or SSH key, build the image yourself
(steps 1 and 2).

## 1. Download

Install the
[OpenWrt build prerequisites](https://openwrt.org/docs/guide-developer/toolchain/install-buildsystem),
then get OpenWrt and add Custos as a feed:

```sh
git clone --depth 1 -b v25.12.5 https://github.com/openwrt/openwrt.git
cd openwrt
echo "src-git custos https://github.com/martincvitic19/custos.git;v1.0.1" >> feeds.conf.default
./scripts/feeds update -a
./scripts/feeds install -a
```

## 2. Build

```sh
export CUSTOS_IP=192.168.0.14/24     # a free address in the CPE's network
export CUSTOS_GATEWAY=192.168.0.1    # the CPE
export CUSTOS_TZ=Europe/Zagreb       # default: the build machine's time zone
export CUSTOS_SSH_PUBKEY=~/.ssh/id_ed25519.pub   # optional; disables SSH passwords

./feeds/custos/build.sh glinet_gl-mt2500    # ./feeds/custos/build.sh list shows all devices
```

**Pick the address first.** Open the CPE's web interface: the address in the
browser bar (often `192.168.0.1` or `192.168.1.1`) is `CUSTOS_GATEWAY`. For
`CUSTOS_IP` keep the first three numbers and pick a free last number below the
CPE's DHCP range, e.g. `.14`. Both can be changed later under
*CPE connection*.

**Root password.** The build creates a random root password for every build
and saves it on the build machine (git-ignored). Only its hash goes into the
image. You log in to the web UI (and SSH, unless you set `CUSTOS_SSH_PUBKEY`)
as user `root` with this password:

```sh
cat feeds/custos/.secrets/glinet_gl-mt2500-root-password    # in the openwrt directory
```

Set `CUSTOS_ROOT_PASSWORD` before building to choose your own instead.

The image you need is
`bin/targets/mediatek/filogic/openwrt-mediatek-filogic-glinet_gl-mt2500-airoha-squashfs-sysupgrade.bin`.
Older Brume 2 units without the Airoha PHY use the same file without
`-airoha`; the stock firmware refuses the wrong one.

## 3. First flash

For pictures of the ports and the stock admin page, check out the
[Brume 2 user guide](https://docs.gl-inet.com/router/en/4/user_guide/gl-mt2500/)
([first time setup](https://docs.gl-inet.com/router/en/4/user_guide/gl-mt2500/first_time_setup/),
[firmware upgrade](https://docs.gl-inet.com/router/en/4/interface_guide/firmware_upgrade/)),
which shows the connections more clearly than words can.

1. PC Ethernet → Brume **LAN** port (the stock firmware only allows admin
   access there). Power on and wait about a minute.
2. Open `http://192.168.8.1` and set an admin password if asked.
3. *System → Upgrade → Local Upgrade*, choose the sysupgrade image,
   **untick *Keep Settings***, *Install*.
4. Wait about 3 minutes and don't unplug it.

## 4. Connect

1. Power the Brume off.
2. Cable from the CPE to either Brume port (Custos bridges both ports).
3. Power the Brume on and give it 2–3 minutes to download the block lists.

From now on Custos is reachable over that one cable, including for all
future updates.

## 5. Configure the CPE

Custos only works if it is the **only** place where devices learn their DNS
server. Every CPE names its menus differently, but these are the settings to
look for in its web interface (log in with the address you used for
`CUSTOS_GATEWAY`; the admin password is often on a sticker on the CPE):

| Setting (typical menu) | Set to | Why |
|---|---|---|
| DHCP server, IPv4 (*LAN → DHCP*) | **off** | Custos hands out addresses, with itself as DNS. Two DHCP servers race, and devices take whichever answers first |
| DHCPv6 / stateful IPv6 (*LAN → IPv6*) | **off** | otherwise devices learn the ISP's DNS over IPv6 and skip Custos |
| DNS in IPv6 router advertisements (RDNSS) | **off**, if the CPE has the option | same reason. If you can't control it, block DNS over IPv6 on the CPE (below): devices then get no answer from the ISP's IPv6 DNS and ask Custos |
| Custom DNS servers for the LAN | empty / default | the CPE must not hand out DNS servers through any other path |
| Parental control / DNS filter / "safe browsing" | off | two filters only confuse each other |
| Wi-Fi, NAT, firewall, port forwards | unchanged | the CPE stays the router and the gateway of every device |

Also check that:

- **Custos's address is outside the CPE's old DHCP range**, or reserved for
  the Brume's MAC address, so no other device can get it. Custos hands out
  `.100–.249` itself.
- The CPE stays in **router mode**. "Bridge" or "modem" mode would remove
  the gateway that Custos points devices to.
- Wi-Fi extenders and mesh nodes run as access points (no DHCP of their own).

Then reboot the CPE. If it cannot switch DHCP off at all, Custos still answers
DHCP requests, but devices may take the CPE's answer first. In that case, ask
your ISP for a CPE where DHCP can be switched off.

### Recommended: block outgoing DNS on the CPE

A device with a DNS server typed in by hand (e.g. `8.8.8.8`), or with
Android's *Private DNS* (DNS-over-TLS), never asks Custos. Block plain DNS
(port 53) and DNS-over-TLS/QUIC (port 853) towards the internet on the CPE,
for every device. Custos itself needs neither: AdGuard Home talks to its
upstreams over DNS-over-HTTPS (443) and finds them, and falls back, over
DoH by IP address (Quad9 `9.9.9.9` / `149.112.112.112`). DNS-over-HTTPS
services of other providers are blocked by the bypass list.

| Port | Protocol | IP version | Blocks |
|---|---|---|---|
| 53 | TCP and UDP | IPv4 **and IPv6** | hand-set DNS servers (8.8.8.8, 2001:4860:4860::8888, …) and the ISP's own DNS servers |
| 853 | TCP and UDP | IPv4 **and IPv6** | DNS-over-TLS (Android *Private DNS*), DNS-over-QUIC |

**IPv6 too.** A device with a global IPv6 address can reach any DNS server
over IPv6, and many CPEs announce the ISP's IPv6 DNS servers in their
router advertisements (RDNSS), so devices know them without asking. A rule
that only covers IPv4 leaves that path open. Do not switch IPv6 off on the
LAN for this; block the ports for IPv6 as well:

- If the CPE's port filter has an *IP version* choice, add the two rules for
  IPv4 and for IPv6 (or *Both*).
- If it only filters IPv4, look for an *IPv6 firewall* page and add rules
  for traffic from the LAN to the internet (outbound/"LAN → WAN"):
  destination port 53, TCP and UDP, drop/deny; destination port 853, TCP
  and UDP, drop/deny. Source: any LAN address.
- If the CPE has neither, the remaining safe setting is the one from the
  table above: no SLAAC addresses and no DHCPv6 for LAN devices (stateful
  DHCPv6 off, router advertisements without an autonomous prefix). Devices
  then have no global IPv6 address and cannot reach any IPv6 DNS server;
  IPv6 itself stays on (Custos's *Direct IPv6* for Tailscale, see below,
  needs an address from the CPE, so it does not work in that case). Ask the
  ISP for a CPE with an IPv6 firewall if you need both.

Afterwards a device with a hand-set DNS server, or with *Private DNS* set to
a provider name, has no internet until that setting is removed; Android's
*Private DNS: Automatic* simply falls back to Custos.

**Ubee:** log in to the Ubee's web interface (the `CUSTOS_GATEWAY`
address), open the *Port Filtering* page, add two rules and enable
filtering:

| Start port | End port | Protocol |
|---|---|---|
| 53 | 53 | Both |
| 853 | 853 | Both |

*Both* means TCP and UDP. The Ubee applies these rules to every device on
the LAN, Custos included, which is fine (see above). On the Ubee
EVW32C-0S-010 the page is *Gateway → Advanced → Port Filtering*: fill in
the first two rows, tick *Enabled* on those two only (the other rows show
1–65535; ticking one of them blocks the whole internet) and press *Apply*.
This filter covers IPv4. For IPv6 the Ubee as set up by
`tools/ubee.sh setup` uses the fallback above (no IPv6 addresses for LAN
devices). If your Ubee has no *Port Filtering* page, ask the operator to
set the filter.

Then check from a PC:

- `nslookup example.com 9.9.9.9` must time out;
- on a PC with a global IPv6 address: `nslookup example.com
  2001:4860:4860::8888` must time out too, and so must the IPv6 DNS servers
  the CPE announces (`resolvectl dns` / `nmcli dev show | grep DNS` on Linux,
  `ipconfig /all` on Windows);
- `nslookup example.com` (through Custos) must still answer.

`tests/target.sh` runs these checks and tells "blocked" from "this PC has no
IPv6", which proves nothing.

## 6. Check

Reconnect each device (Wi-Fi off and on) so it gets a new lease. Then:

| Test | Expected |
|---|---|
| IP settings | address `192.168.0.100–249`, gateway `192.168.0.1`, DNS `192.168.0.14` |
| `nslookup pornhub.com` | `0.0.0.0` / `::` |
| `nslookup www.google.com` | `forcesafesearch.google.com` (216.239.38.120) |
| `https://192.168.0.14` (log in as `root`) | *Home* says the network is protected |

Accept the self-signed certificate. SSH: `ssh root@192.168.0.14`.

## Curfews

1. *Devices*: give each device a name (it is matched by its MAC address).
2. *Curfew* → *Add curfew*: a name, the devices, the days (none = every day)
   and the time from–until, e.g. `21:30`–`06:30`. A curfew over midnight
   belongs to the day it starts. *Save & Apply*.
3. *Home* shows which curfew is active now.

**Unnamed devices too.** A curfew with *Unnamed too* also blocks every
device that is not named under *Devices*: a phone that comes back with a
new random ("private") Wi-Fi address, a friend's phone, and **guests**. The
named devices without this curfew and Custos itself are never blocked by
it; phones on mobile data that reach Custos through Tailscale without a
*Tailscale address* count as unnamed. *Devices* lists the devices seen on
the network that are not named, marks random addresses as *private MAC*,
and names one with a single click (*Name it*). *Activity* shows such blocks
as *Curfew (unnamed device)*. **Name access points and mesh nodes, VoIP
adapters, alarm and smart-home hubs, printers and NAS first**, or they lose
their DNS during the curfew too (and after a power cut until the clock is
synced).

During a curfew every name the device looks up is blocked, so apps and sites
stop working within about a minute. Connections that are already open (a
running video, a call) and names the device still has cached can last a
little longer. A curfew overrides *Allow*.

The Brume 2 has no battery-backed clock: after a power cut its clock is
wrong until it gets the time from the internet (NTP). Until then **every
device with a curfew is blocked** (with *Unnamed too*: every unnamed
device as well), whatever the time (fail closed), and
*Home* says so. Without internet nobody has any anyway, and once it is back
NTP sets the clock within seconds and the curfews follow their times again.

## Protection on the go (Tailscale)

Off by default. With it, a phone sends its DNS lookups through Tailscale to
Custos, at home and on mobile data, so block lists, SafeSearch and curfews
apply everywhere. **Only DNS goes through the tunnel**: everything else
leaves the phone directly, Custos is not an exit node. From the tailnet only
the DNS server of Custos answers; your home network is not reachable.

1. *VPN* → *Enable*, *Save & Apply*.
2. *Log in to Tailscale*, open the link and log in with your Tailscale
   account.
3. In the [Tailscale admin console](https://login.tailscale.com/admin):
   - *Machines* → *custos* → *Disable key expiry*
   - *DNS* → *Nameservers* → *Add nameserver* → *Custom*: the `100.x`
     address of Custos (shown on the *VPN* page), and switch on *Override
     local DNS*
4. On each phone: install Tailscale, log in to the same tailnet and keep it
   connected. No exit node is needed.
5. *Devices*: enter each phone's tailnet address (`100.x`, see *Machines* in
   the admin console) under *Tailscale address*. Its curfews then also
   apply on mobile data, *Activity* shows its name, and the phone may use
   Tailscale at home.
6. For children: always-on VPN with "block connections without VPN", on a
   managed phone (MDM), so the child cannot switch Tailscale off or log in
   to another tailnet.

Check on mobile data: `pornhub.com` does not open, Google shows SafeSearch,
and during a curfew nothing opens.

### Direct IPv6 connection (advanced, off by default)

Tailscale connects a phone and Custos directly when it can, otherwise
through its relays (DERP). DNS needs little bandwidth, so the relay is
fine, and **off is the recommended setting**. With *VPN* → *Direct IPv6
connection* on, Custos takes a stable global IPv6 address from the CPE
(from the MAC address, no privacy addresses) so a phone with IPv6 on mobile
data can reach it directly:

- Custos still announces no IPv6 (no RA, no DHCPv6) and does not use the
  ISP's DNS; IPv4 and link-local traffic are unchanged.
- From global IPv6 addresses only UDP 41641 (tailscaled) is open on
  Custos. SSH, the web interface and DNS (53, 54) are rejected.
- The CPE needs a pinhole: allow **incoming UDP 41641 to the IPv6 address
  of Custos** shown on the *VPN* page. Nothing else. The Ubee
  EVW32C-0S-010 has no IPv6 pinhole (its *Advanced → Firewall* page only
  switches the IPv6 firewall on or off): leave this setting off there, and
  do not switch the CPE's IPv6 firewall off for it.
- The CPE must give Custos an IPv6 address (SLAAC or DHCPv6). If the CPE is
  set up to give LAN devices none (see *block outgoing DNS on the CPE*),
  this setting does nothing.

The *VPN* page shows for each phone whether it is connected *direct (IPv6)*,
*direct (IPv4)* or through a *relay*. Switching it off removes the address,
the firewall rules and the interface again.

The bypass protection blocks `tailscale.com` at home, so nobody can run
their own VPN past the filter. Allowed are Custos itself, the login page and
admin console, and the devices with a *Tailscale address*. A curfew blocks
Tailscale too, like everything else.

## When Custos is unplugged or off

Custos is the only DHCP and DNS server of the network, so without it the
network does **not** fall back to unfiltered internet. It simply stops
working:

- **Names stop resolving.** Devices still use `192.168.0.14` as their DNS
  server, which no longer answers, so web pages and apps can't connect.
  Connections that are already open, and anything that uses a plain IP
  address, keep working for a while.
- **No new addresses.** The CPE's DHCP is off, so devices keep their address
  only until their lease runs out (12 hours). A device that joins or
  reconnects in the meantime gets no address (`169.254.x.x`) and no internet.
- **Plugging it back in fixes it by itself.** After about 2 minutes Custos
  answers again and the devices recover without any action. Devices that
  had lost their address get it back after reconnecting their Wi-Fi.

This is deliberate: pulling the cable does not get anyone around the filter,
it takes the whole house offline, and that gets noticed.

If Custos is broken and you need internet without it, switch the CPE's DHCP
server back on and reconnect the devices. They then use the ISP's DNS, which
is **unfiltered**. Switch it off again once Custos is back.

## Updates

Build a new image, then flash it over the network:

```sh
scp -O bin/targets/mediatek/filogic/*gl-mt2500-airoha*sysupgrade.bin root@192.168.0.14:/tmp/fw.bin
ssh root@192.168.0.14 'sysupgrade /tmp/fw.bin'       # keeps settings; -n starts fresh
```

The settings from the build (address, gateway, root password, SSH key, host
name, time zone) are applied on the **first boot only**. An update that keeps
settings leaves whatever you changed on the device alone, so you can update
with a release image or a build with other `CUSTOS_*` values.

The block lists update themselves every 24 hours. Every build also writes
CycloneDX SBOM files next to the images (`*.bom.cdx.json`).

## Tests

`tests/run.sh` runs the backend (apply and the rpcd plugin) on the build
host against a fake AdGuard Home, a fake `uci` and stubs for the system
tools, and records every request, uci commit and reload. `tests/compare.sh`
runs it for `HEAD` and for the working tree and diffs the two, so a
refactoring can be checked for unchanged behaviour:

```sh
./feeds/custos/tests/compare.sh      # needs a built OpenWrt tree (host ucode) and python3
CUSTOS_FEATURE_TESTS=1 ./feeds/custos/tests/run.sh ./feeds/custos /tmp/out
                                     # plus unit tests, curfew and Tailscale scenarios
```

`tests/target.sh` checks a flashed device from a PC on the same network over
SSH: services, HTTPS, SafeSearch, blocking, the port 54 bypass, DNS past
Custos over IPv4 and IPv6 (CPE filter), no IPv6 announcements from Custos,
and real curfews on the PC it runs on, named and unnamed (removed again
afterwards):

```sh
./feeds/custos/tests/target.sh root@192.168.0.14
CUSTOS_TEST_V6=1 ./feeds/custos/tests/target.sh   # also Direct IPv6 on and off
```

## Limits

- DNS filtering is not a firewall. A device with its own VPN, a phone on
  mobile data or an app with hard-coded DNS goes around it. The bypass
  protection and the port filter on the CPE close the common paths, not
  all of them.
- Every device gets the same protection. Device names on the *Devices* page
  are tied to MAC addresses (phones keep their private Wi-Fi address per
  network unless the network is forgotten). A device that changes its MAC
  address escapes its curfew, unless the curfew has *Unnamed too*.
- *Unnamed too* tells named devices apart by their name in AdGuard Home and
  their current IPv4 and Tailscale address, not by a check of the MAC
  address. An unnamed device that is given, by hand, the IPv4 address of a
  named device without a curfew (e.g. of a parent's phone that is out of the
  house) is treated as that device. It stops guests and phones with a new
  random address, not a child who sets a static address on purpose.
- A named device that asks Custos over IPv6 counts as unnamed (Custos only
  announces itself as an IPv4 DNS server, so devices normally don't). In
  the Tailscale admin console use the `100.x` address of Custos as the
  nameserver, not its `fd7a:` address.
- Devices that are not named lose DNS during a curfew with *Unnamed too*:
  name access points, VoIP adapters, alarm and smart-home hubs first.
  A named device that just got a new IPv4 address can be blocked for up to
  about a minute, until Custos has picked up the new address.
- Curfews start and end within about a minute: AdGuard Home needs a few
  seconds to reload its rules. Curfews apply on mobile data only with
  *Protection on the go* and the phone's *Tailscale address* set.
- Through Tailscale only DNS is filtered: an app that uses its own DNS
  server or DNS-over-HTTPS goes around it, as at home. A child who can
  switch Tailscale off is unfiltered on mobile data: use a managed phone.
- Anyone with the root password can change anything.

## License

GPL-2.0-only, like OpenWrt. Custos is an independent project, not affiliated
with OpenWrt, GL.iNet, AdGuard, HaGeZi, Quad9 or Mullvad.
