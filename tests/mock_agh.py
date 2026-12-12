#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Fake AdGuard Home /control API for the Custos tests.

Records every request (method, path, canonical JSON body) to the trace file
and keeps just enough state for apply/rpcd to behave as on a device.

  mock_agh.py <port> <state.json> <trace> <filterdir> <fixtures.json>

state.json is read at every request (the test resets it between scenarios)
and written back after every change.
"""
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlsplit, parse_qs

PORT, STATE, TRACE, FILTERDIR, FIXTURES = sys.argv[1:6]
PORT = int(PORT)

with open(FIXTURES) as f:
    FIX = json.load(f)   # { "<list url suffix>": ["domain", ...] }


def load():
    with open(STATE) as f:
        return json.load(f)


def save(st):
    with open(STATE, "w") as f:
        json.dump(st, f, indent=1, sort_keys=True)


def domains_for(url):
    for suffix, doms in FIX.items():
        if url.endswith(suffix):
            return doms
    return ["generic-%d.example" % (len(url) % 7)]


def write_filter(fid, url):
    os.makedirs(FILTERDIR, exist_ok=True)
    with open(os.path.join(FILTERDIR, "%d.txt" % fid), "w") as f:
        f.write("! Title: %s\n" % url)
        for d in domains_for(url):
            f.write("||%s^\n" % d)


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code=200, body=None):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def handle_any(self, method):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        body = json.loads(raw) if raw else None
        u = urlsplit(self.path)
        path = u.path[len("/control"):] if u.path.startswith("/control") else u.path
        q = parse_qs(u.query)
        with open(TRACE, "a") as t:
            t.write("AGH %s %s%s %s\n" % (method, path, ("?" + u.query) if u.query else "",
                                          json.dumps(body, sort_keys=True) if body is not None else "-"))
        st = load()
        r = self.route(method, path, q, body, st)
        save(st)
        code, out = r if isinstance(r, tuple) else (200, r)
        self.reply(code, out)

    def route(self, m, p, q, b, st):
        if st.get("down"):
            return (502, {"message": "down"})
        if (m, p) == ("GET", "/status"):
            if st.get("slow_status"):
                import time
                time.sleep(2)
            return {"running": True, "version": "v0.107.76"}
        if (m, p) == ("POST", "/protection"):
            st["protection"] = b["enabled"]
            return None
        if (m, p) == ("GET", "/dns_info"):
            return {k: st.get(k, ["9.9.9.9"]) for k in ("upstream_dns", "bootstrap_dns", "fallback_dns")}
        if (m, p) == ("POST", "/dns_config"):
            for k in ("upstream_dns", "bootstrap_dns", "fallback_dns"):
                if k in b:
                    st[k] = b[k]
            return None
        if (m, p) == ("GET", "/filtering/status"):
            return {"filters": st["filters"], "user_rules": st["user_rules"], "enabled": True}
        if (m, p) == ("POST", "/filtering/remove_url"):
            st["filters"] = [f for f in st["filters"] if f["url"] != b["url"]]
            return None
        if (m, p) == ("POST", "/filtering/add_url"):
            if st.get("offline"):
                return (500, {"message": "dial tcp: lookup raw.githubusercontent.com: no such host"})
            fid = st["next_id"]
            st["next_id"] += 1
            st["filters"].append({"id": fid, "url": b["url"], "name": b["name"], "enabled": True,
                                  "rules_count": len(domains_for(b["url"])), "last_updated": "2026-12-06T10:00:00Z"})
            write_filter(fid, b["url"])
            return None
        if (m, p) == ("POST", "/filtering/set_url"):
            for f in st["filters"]:
                if f["url"] == b["url"]:
                    f["enabled"] = b["data"]["enabled"]
                    f["name"] = b["data"]["name"]
            return None
        if (m, p) == ("POST", "/filtering/refresh"):
            if not st.get("offline"):
                for f in st["filters"]:
                    if not f["rules_count"]:
                        f["rules_count"] = len(domains_for(f["url"]))
                        write_filter(f["id"], f["url"])
            return {"updated": 1}
        if (m, p) == ("POST", "/filtering/set_rules"):
            st["user_rules"] = b["rules"]
            return None
        if (m, p) == ("GET", "/filtering/check_host"):
            name = q["name"][0]
            for f in st["filters"]:
                if name in domains_for(f["url"]):
                    return {"reason": "FilteredBlackList", "rules": [{"filter_list_id": f["id"], "text": "||%s^" % name}]}
            if name == "www.google.com":
                return {"reason": "FilteredSafeSearch", "rules": []}
            return {"reason": "NotFilteredNotFound", "rules": []}
        if (m, p) == ("GET", "/safesearch/status"):
            return st["safesearch"]
        if (m, p) == ("PUT", "/safesearch/settings"):
            st["safesearch"] = b
            return None
        if (m, p) == ("GET", "/blocked_services/get"):
            return st["blocked_services"]
        if (m, p) == ("PUT", "/blocked_services/update"):
            st["blocked_services"] = b
            return None
        if (m, p) == ("GET", "/blocked_services/all"):
            return {"groups": [{"id": "gaming"}], "blocked_services": [
                {"id": "roblox", "name": "Roblox", "group_id": "gaming", "icon_svg": "PHN2Zz4="}]}
        if (m, p) == ("GET", "/clients"):
            return {"clients": st["clients"]}
        if (m, p) == ("POST", "/clients/add"):
            st["clients"].append(b)
            return None
        if (m, p) == ("POST", "/clients/update"):
            st["clients"] = [b["data"] if c["name"] == b["name"] else c for c in st["clients"]]
            return None
        if (m, p) == ("POST", "/clients/delete"):
            st["clients"] = [c for c in st["clients"] if c["name"] != b["name"]]
            return None
        if (m, p) == ("GET", "/stats"):
            return {"num_dns_queries": 1000, "num_blocked_filtering": 123, "num_replaced_safesearch": 4,
                    "avg_processing_time": 0.0123, "top_blocked_domains": [{"ads.example": 50}],
                    "top_clients": [{"192.168.0.101": 600}, {"127.0.0.1": 300}]}
        if (m, p) == ("GET", "/querylog"):
            return {"data": [
                {"time": "2026-12-06T10:00:00Z", "client": "192.168.0.101", "client_info": {"name": "Kid tablet"},
                 "question": {"name": "pornhub.com", "type": "A"}, "elapsedMs": "0.1",
                 "reason": "FilteredBlackList", "rules": [{"filter_list_id": st["filters"][0]["id"] if st["filters"] else 1, "text": "||pornhub.com^"}]},
                {"time": "2026-12-06T10:00:01Z", "client": "192.168.0.102", "client_info": {},
                 "question": {"name": "own.example", "type": "AAAA"}, "elapsedMs": "0.2",
                 "reason": "FilteredBlackList", "rules": [{"filter_list_id": 0, "text": "||own.example^"}]},
                {"time": "2026-12-06T10:00:02Z", "client": "192.168.0.102", "client_info": {},
                 "question": {"name": "www.google.com", "type": "A"}, "elapsedMs": "0.2",
                 "reason": "FilteredSafeSearch", "rules": []}]}
        return (404, {"message": "unknown %s %s" % (m, p)})

    def do_GET(self):
        self.handle_any("GET")

    def do_POST(self):
        self.handle_any("POST")

    def do_PUT(self):
        self.handle_any("PUT")


HTTPServer(("127.0.0.1", PORT), H).serve_forever()
