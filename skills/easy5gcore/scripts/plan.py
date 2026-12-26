#!/usr/bin/env python3
"""Print the Easy5GCore address plan as Markdown and/or JSON.

Standard library only. Never starts at .1, refuses overlaps and duplicates.
The address layout follows the EasyOpen5GS reference architecture guide.
"""
import argparse
import ipaddress
import json
import sys

# Offsets are added to the start address of the node's /24 (default .30).
CORE_NFS = [
    "mme", "sgwu", "amf", "upf", "pcrf", "scp", "hss", "smf", "sgwc",
    "dns", "nrf", "ausf", "udm", "udr", "pcf", "nssf", "bsf",
]  # S+0 .. S+16
IMS_FLOATING = [
    ("pcscf", "P-CSCF"), ("media", "rtpengine media"), ("dns", "IMS DNS"),
    ("xcap", "Ut / XCAP"), ("rx_n5", "Rx and N5 (core facing)"),
    ("pstn_media", "PSTN gateway media"),
]
DEFAULT_HOSTS = {"core": 11, "ims": 21, "epdg": 31, "dns": 41, "manager": 51}
PRODUCTS = ["core", "ims", "epdg", "dns"]
VM_PREFIX = {"core": "EASYOPEN5GS", "ims": "EASYIMS", "epdg": "EPDG", "dns": "EASYDNS", "manager": "EASYMANAGER"}
# EasyManager's pair link (EasyManager's own defaults for POST /ha/pair: own_link, peer_link)
MANAGER_LINK = {"a": "169.254.59.1", "b": "169.254.59.2"}


class PlanError(Exception):
    pass


def net(text, what):
    try:
        n = ipaddress.ip_network(text, strict=True)
    except ValueError as exc:
        raise PlanError("%s: %s" % (what, exc))
    if n.version != 4:
        raise PlanError("%s: IPv4 only" % what)
    return n


def addr_at(network, offset, what):
    if offset < 2:
        raise PlanError("%s: offset .%d is not allowed (never start at .1)" % (what, offset))
    ip = network.network_address + offset
    if ip not in network or ip == network.broadcast_address:
        raise PlanError("%s: .%d does not fit in %s" % (what, offset, network))
    return ip


class Plan:
    def __init__(self, args):
        self.a = args
        self.mode = args.mode
        self.items = []  # dicts
        self.hosts = []  # dicts
        self.warnings = []
        self.errors = []

    def add(self, product, node, role, ip, iface, announced, floating, note=""):
        self.items.append({
            "product": product, "node": node, "role": role, "address": "%s/32" % ip,
            "interface": iface, "ospf": announced, "floating": floating, "note": note,
        })

    def build(self):
        a = self.a
        plmn = a.plmn.split("/")
        if len(plmn) != 2 or not plmn[0].isdigit() or not plmn[1].isdigit() \
                or len(plmn[0]) != 3 or len(plmn[1]) not in (2, 3):
            raise PlanError("--plmn must look like 001/01 (MCC 3 digits, MNC 2 or 3 digits)")
        self.mcc, self.mnc = plmn
        mgmt = net(a.mgmt, "--mgmt")
        transit = net(a.transit, "--transit")
        router = ipaddress.ip_address(a.router)
        if router not in transit:
            raise PlanError("--router %s is not inside --transit %s" % (router, transit))
        hosts = dict(DEFAULT_HOSTS)
        if a.hosts:
            for part in a.hosts.split(","):
                key, _, val = part.partition("=")
                if key not in hosts or not val.isdigit():
                    raise PlanError("--hosts wants core=11,ims=21,epdg=31,dns=41,manager=51")
                hosts[key] = int(val)
        ha = self.mode == "ha"
        nets = {}
        starts = {}
        for p in PRODUCTS:
            nets[p] = {"a": net(getattr(a, "%s_net" % p), "--%s-net" % p)}
            bnet = getattr(a, "%s_b_net" % p)
            nets[p]["b"] = net(bnet, "--%s-b-net" % p) if bnet else nets[p]["a"]
            st = getattr(a, "%s_start" % p)
            starts[p] = st if st is not None else a.start
            if starts[p] < 2:
                raise PlanError("--%s-start: .%d is not allowed (never start at .1)" % (p, starts[p]))
            if starts[p] < 30:
                self.warnings.append("%s starts at .%d: .1 to .29 are normally kept for the site" % (p, starts[p]))
        # Management and transit addresses
        for p in PRODUCTS:
            for node in (["a", "b"] if ha else ["a"]):
                off = hosts[p] + (1 if node == "b" else 0)
                self.hosts.append({
                    "product": p, "node": node,
                    "vm_name": "%s-%s%s%s" % (VM_PREFIX[p], self.mcc, self.mnc, "-B" if node == "b" else ""),
                    "management": str(addr_at(mgmt, off, "management")),
                    "transit": str(addr_at(transit, off, "transit")),
                })
        # EasyManager: one node, or a pair (--manager-pair); its own L3 network
        self.manager = None
        if a.manager_net:
            mn = net(a.manager_net, "--manager-net")
            ms = a.manager_start if a.manager_start is not None else a.start
            if ms < 2:
                raise PlanError("--manager-start: .%d is not allowed (never start at .1)" % ms)
            mnodes = ["a", "b"] if a.manager_pair else ["a"]
            for node in mnodes:
                off = hosts["manager"] + (1 if node == "b" else 0)
                self.hosts.append({
                    "product": "manager", "node": node,
                    "vm_name": "%s-%s%s%s" % (VM_PREFIX["manager"], self.mcc, self.mnc, "-B" if node == "b" else ""),
                    "management": str(addr_at(mgmt, off, "management")),
                    "transit": str(addr_at(transit, off, "transit")),
                })
            pair = len(mnodes) == 2
            self.add("manager", "a", "service", addr_at(mn, ms, "easymanager service"), "svc0", True, pair,
                     "web GUI and API" + (", floating on the active node" if pair else ""))
            if pair:
                self.add("manager", "a", "loopback", addr_at(mn, ms + 1, "easymanager A loopback"), "loop0", True, False, "node loopback")
                self.add("manager", "b", "loopback", addr_at(mn, ms + 2, "easymanager B loopback"), "loop0", True, False, "node loopback")
            self.manager = {"net": mn, "pair": pair}
        # Core
        s = starts["core"]
        na = nets["core"]["a"]
        for i, nf in enumerate(CORE_NFS):
            self.add("core", "a", nf, addr_at(na, s + i, "core " + nf), "dummy-" + nf, True, ha,
                     "floating on the active node" if ha else "")
        n = len(CORE_NFS)
        self.add("core", "a", "bgp-loopback", addr_at(na, s + n, "core bgp loopback"), "dummy-bgp", True, False,
                 "BGP end, loopback to loopback")
        used_a = n + 1
        if ha:
            self.add("core", "a", "ha0", addr_at(na, s + n + 1, "core ha0"), "ha0", False, False, "pair link, never announced")
            used_a += 1
        if a.ntp:
            self.add("core", "a", "ntp", addr_at(na, s + used_a, "core ntp"), "dummy-ntp", True, ha,
                     "NTP for the base stations")
            used_a += 1
        if ha:
            sb = starts["core"] if nets["core"]["b"] != na else s + used_a
            nb = nets["core"]["b"]
            self.add("core", "b", "bgp-loopback", addr_at(nb, sb, "core B loopback"), "dummy-bgp", True, False, "BGP end")
            self.add("core", "b", "ha0", addr_at(nb, sb + 1, "core B ha0"), "ha0", False, False, "pair link, never announced")
        # IMS
        s = starts["ims"]
        na = nets["ims"]["a"]
        for i, (key, desc) in enumerate(IMS_FLOATING):
            self.add("ims", "a", key, addr_at(na, s + i, "ims " + key), "svc0", True, ha, desc)
        n = len(IMS_FLOATING)
        self.add("ims", "a", "bgp-loopback", addr_at(na, s + n, "ims bgp loopback"), "dummy-bgp", True, False, "BGP end")
        used_a = n + 1
        if ha:
            self.add("ims", "a", "ha0", addr_at(na, s + n + 1, "ims ha0"), "ha0", False, False, "pair link, never announced")
            used_a += 1
            nb = nets["ims"]["b"]
            sb = s if nb != na else s + used_a
            self.add("ims", "b", "bgp-loopback", addr_at(nb, sb, "ims B loopback"), "dummy-bgp", True, False, "BGP end")
            self.add("ims", "b", "ha0", addr_at(nb, sb + 1, "ims B ha0"), "ha0", False, False, "pair link, never announced")
        # ePDG
        s = starts["epdg"]
        na = nets["epdg"]["a"]
        self.add("epdg", "a", "epdg", addr_at(na, s, "epdg"), "svc0", True, ha, "IKEv2 (UDP 500, 4500), S2b, API 8080")
        self.add("epdg", "a", "aaa", addr_at(na, s + 1, "aaa"), "svc0", True, ha, "Diameter TCP 3868")
        used_a = 2
        if ha:
            self.add("epdg", "a", "ha0", addr_at(na, s + 3, "epdg ha0"), "ha0", False, False, "pair link, never announced")
            self.add("epdg", "a", "node-loopback", addr_at(na, s + 4, "epdg loopback"), "dummy-node", True, False, "node loopback")
            used_a = 5
            nb = nets["epdg"]["b"]
            sb = s if nb != na else s + used_a
            self.add("epdg", "b", "ha0", addr_at(nb, sb, "epdg B ha0"), "ha0", False, False, "pair link, never announced")
            self.add("epdg", "b", "node-loopback", addr_at(nb, sb + 1, "epdg B loopback"), "dummy-node", True, False, "node loopback")
        # EasyDNS
        s = starts["dns"]
        na = nets["dns"]["a"]
        self.add("dns", "a", "authoritative", addr_at(na, s, "dns auth"), "dummy-dns-auth", True, ha, "authoritative, zone transfers")
        self.add("dns", "a", "recursive", addr_at(na, s + 1, "dns recursive"), "dummy-dns-rec", True, ha, "recursive resolver")
        self.add("dns", "a", "node-loopback", addr_at(na, s + 2, "dns ns1"), "dummy-loopback", True, False, "ns1, also its BGP end")
        used_a = 3
        if ha:
            self.add("dns", "a", "ha0", addr_at(na, s + 3, "dns ha0"), "ha0", False, False, "pair link, never announced")
            used_a = 4
            nb = nets["dns"]["b"]
            sb = s if nb != na else s + used_a
            self.add("dns", "b", "node-loopback", addr_at(nb, sb, "dns ns2"), "dummy-loopback", True, False, "ns2, also its BGP end")
            self.add("dns", "b", "ha0", addr_at(nb, sb + 1, "dns B ha0"), "ha0", False, False, "pair link, never announced")
        self.nets = nets
        self.mgmt, self.transit, self.router = mgmt, transit, router
        self.check(ha)

    def check(self, ha):
        a = self.a
        seen = {}
        for it in self.items:
            k = it["address"]
            if k in seen:
                self.errors.append("duplicate address %s (%s %s %s and %s)" % (
                    k, it["product"], it["node"], it["role"], seen[k]))
            seen[k] = "%s %s %s" % (it["product"], it["node"], it["role"])
        for h in self.hosts:
            for k in ("management", "transit"):
                if h[k] in seen:
                    self.errors.append("host address %s clashes with %s" % (h[k], seen[h[k]]))
                seen[h[k]] = "%s %s %s" % (h["product"], h["node"], k)
        if str(self.router) in seen:
            self.errors.append("router %s is used by %s" % (self.router, seen[str(self.router)]))
        named = [("management", self.mgmt), ("transit", self.transit)]
        uniq = []
        for p in PRODUCTS:
            for nd in ("a", "b"):
                n = self.nets[p][nd]
                if n not in [u[1] for u in uniq]:
                    uniq.append(("%s %s" % (p, nd) if self.nets[p]["b"] != self.nets[p]["a"] else p, n))
        named += uniq
        if self.manager:
            named.append(("easymanager", self.manager["net"]))
        if a.wifi:
            named.append(("wifi", net(a.wifi, "--wifi")))
        for spec in a.ue_pool:
            key, _, val = spec.partition("=")
            named.append(("ue pool " + key, net(val, "--ue-pool " + spec)))
        for i in range(len(named)):
            for j in range(i + 1, len(named)):
                if named[i][1].overlaps(named[j][1]):
                    self.errors.append("%s %s overlaps %s %s" % (named[i][0], named[i][1], named[j][0], named[j][1]))

    def result(self):
        a = self.a
        mcc, mnc = self.mcc, self.mnc
        mnc3 = mnc.zfill(3)
        bgp = []
        if self.mode == "ha":
            core_ends = [i for i in self.items if i["product"] == "core" and i["role"] == "bgp-loopback"]
            for peer in ("ims", "dns"):
                role = "bgp-loopback" if peer == "ims" else "node-loopback"
                for c in core_ends:
                    for p in [i for i in self.items if i["product"] == peer and i["role"] == role]:
                        bgp.append({"core_node": c["node"], "core": c["address"], "peer": peer,
                                    "peer_node": p["node"], "peer_address": p["address"]})
        else:
            c = [i for i in self.items if i["product"] == "core" and i["role"] == "bgp-loopback"][0]
            for peer, role in (("ims", "bgp-loopback"), ("dns", "node-loopback")):
                p = [i for i in self.items if i["product"] == peer and i["role"] == role][0]
                bgp.append({"core_node": "a", "core": c["address"], "peer": peer, "peer_node": "a", "peer_address": p["address"]})
        ha_links = []
        if self.mode == "ha":
            for p in PRODUCTS:
                port = 51852 if p == "epdg" else 51844
                ha_links.append({"pair": p, "wireguard_udp": port, "heartbeat_udp": 7843,
                                 "file_sync_tcp": 7845 if p == "epdg" else None})
        if self.manager and self.manager["pair"]:
            ha_links.append({"pair": "manager", "wireguard_udp": 51844, "heartbeat_udp": 7843, "file_sync_tcp": None,
                             "link": MANAGER_LINK})
        return {
            "plmn": {"mcc": mcc, "mnc": mnc},
            "mode": self.mode,
            "router": str(self.router),
            "management": str(self.mgmt),
            "transit": str(self.transit),
            "wifi": a.wifi,
            "ue_pools": dict(s.split("=", 1) for s in a.ue_pool),
            "asn": {"core": a.asn_core, "ims": a.asn_ims, "note": "the products' defaults; EasyDNS's AS (default 65020) is set by the core's EasyDNS adoption"},
            "manager": ({"pair": self.manager["pair"], "net": str(self.manager["net"]),
                         "service": [i["address"] for i in self.items if i["product"] == "manager" and i["role"] == "service"][0]}
                        if self.manager else None),
            "hosts": self.hosts,
            "addresses": self.items,
            "bgp_sessions": bgp,
            "ha_links": ha_links,
            "names": {
                "epdg": "epdg.epc.mnc%s.mcc%s.pub.3gppnetwork.org" % (mnc3, mcc),
                "aaa": "aaa.epc.mnc%s.mcc%s.3gppnetwork.org" % (mnc3, mcc),
                "pcscf": "pcscf.ims.mnc%s.mcc%s.3gppnetwork.org" % (mnc3, mcc),
                "ims_domain": "ims.mnc%s.mcc%s.3gppnetwork.org" % (mnc3, mcc),
            },
            "warnings": self.warnings,
        }


def markdown(r):
    out = ["# Easy5GCore address plan", "",
           "PLMN %s/%s, mode %s. Router %s. MGMT %s, transit %s." % (
               r["plmn"]["mcc"], r["plmn"]["mnc"], r["mode"], r["router"], r["management"], r["transit"]), ""]
    for w in r["warnings"]:
        out.append("Warning: " + w)
    out += ["", "## Hosts", "", "| VM name | Product | Node | MGMT | Transit |", "|---|---|---|---|---|"]
    for h in r["hosts"]:
        out.append("| %s | %s | %s | %s | %s |" % (h["vm_name"], h["product"], h["node"], h["management"], h["transit"]))
    out += ["", "## Service addresses (every /32 the plan consumes)", "",
            "| Product | Node | Role | Address | Interface | In OSPF | Floats | Note |", "|---|---|---|---|---|---|---|---|"]
    for i in r["addresses"]:
        out.append("| %s | %s | %s | %s | %s | %s | %s | %s |" % (
            i["product"], i["node"], i["role"], i["address"], i["interface"],
            "yes" if i["ospf"] else "no", "yes" if i["floating"] else "no", i["note"]))
    out += ["", "## BGP sessions (loopback to loopback, multihop 2, BFD)", "",
            "| Core node | Core loopback | Peer | Peer node | Peer loopback |", "|---|---|---|---|---|"]
    for b in r["bgp_sessions"]:
        out.append("| %s | %s | %s | %s | %s |" % (b["core_node"], b["core"], b["peer"], b["peer_node"], b["peer_address"]))
    if r["manager"]:
        out += ["", "EasyManager: %s, service %s (%s)." % (
            "an active/standby pair" if r["manager"]["pair"] else "one node", r["manager"]["service"], r["manager"]["net"])]
    out += ["", "AS numbers: core %s, EasyIMS %s." % (r["asn"]["core"], r["asn"]["ims"]),
            "UE pools never enter OSPF: " + (", ".join("%s %s" % kv for kv in r["ue_pools"].items()) or "none given"), ""]
    if r["ha_links"]:
        out += ["## HA links", "", "| Pair | WireGuard ha0 | Heartbeat | File sync |", "|---|---|---|---|"]
        for h in r["ha_links"]:
            out.append("| %s | UDP %s | UDP %s | %s |" % (
                h["pair"], h["wireguard_udp"], h["heartbeat_udp"], "TCP %s" % h["file_sync_tcp"] if h["file_sync_tcp"] else "database replication"))
        out.append("")
    out += ["## Names", ""] + ["- %s: `%s`" % kv for kv in r["names"].items()]
    return "\n".join(out) + "\n"


def parser():
    p = argparse.ArgumentParser(
        description="Print the Easy5GCore address plan (Markdown and JSON). Refuses .1, overlaps and duplicates.",
        epilog="Example: plan.py --plmn 001/01 --mgmt 192.0.2.0/24 --transit 198.51.100.0/24 --router 198.51.100.1 "
               "--core-net 10.10.51.0/24 --ims-net 10.10.50.0/24 --epdg-net 10.10.52.0/24 --dns-net 10.10.57.0/24")
    p.add_argument("--plmn", required=True, help="MCC/MNC, for example 001/01")
    p.add_argument("--mode", choices=["ha", "single"], default="ha", help="ha (4 pairs, default) or single (4 hosts)")
    p.add_argument("--manager-net", help="EasyManager's service /24 (recommended: EasyManager first, owning the cluster)")
    p.add_argument("--manager-pair", action="store_true", help="plan a second EasyManager node (-B)")
    p.add_argument("--manager-start", type=int, help="first host offset for EasyManager (default --start)")
    p.add_argument("--mgmt", required=True, help="management network CIDR (never advertised)")
    p.add_argument("--transit", required=True, help="transit network CIDR (OSPF area 0)")
    p.add_argument("--router", required=True, help="the router's address on the transit network")
    p.add_argument("--hosts", help="last-octet start per product, default core=11,ims=21,epdg=31,dns=41,manager=51 (node B is +1)")
    for prod in PRODUCTS:
        p.add_argument("--%s-net" % prod, required=True, help="%s service /24 (node A, and node B unless --%s-b-net)" % (prod, prod))
        p.add_argument("--%s-b-net" % prod, help="own /24 for %s node B (recommended in HA)" % prod)
        p.add_argument("--%s-start" % prod, type=int, help="first host offset for %s (default --start)" % prod)
    p.add_argument("--start", type=int, default=30, help="first host offset, default 30; never below 2")
    p.add_argument("--ntp", action="store_true", help="also plan the optional NTP /32 on the core")
    p.add_argument("--wifi", help="Wi-Fi client network CIDR (overlap check only)")
    p.add_argument("--ue-pool", action="append", default=[], metavar="NAME=CIDR", help="UE pool, repeatable (overlap check)")
    p.add_argument("--asn-core", type=int, default=65030, help="core AS, default 65030 (the product default)")
    p.add_argument("--asn-ims", type=int, default=65010, help="EasyIMS AS, default 65010 (the product default)")
    p.add_argument("--format", choices=["md", "json", "both"], default="both")
    p.add_argument("--out", help="write to this prefix: PREFIX.md and PREFIX.json instead of stdout")
    return p


def main(argv=None):
    args = parser().parse_args(argv)
    plan = Plan(args)
    try:
        plan.build()
    except PlanError as exc:
        print("error: %s" % exc, file=sys.stderr)
        return 2
    if plan.errors:
        for e in plan.errors:
            print("error: %s" % e, file=sys.stderr)
        return 2
    res = plan.result()
    md, js = markdown(res), json.dumps(res, indent=2) + "\n"
    if args.out:
        if args.format in ("md", "both"):
            with open(args.out + ".md", "w") as fh:
                fh.write(md)
        if args.format in ("json", "both"):
            with open(args.out + ".json", "w") as fh:
                fh.write(js)
    else:
        if args.format in ("md", "both"):
            sys.stdout.write(md)
        if args.format in ("json", "both"):
            sys.stdout.write(("\n```json\n" if args.format == "both" else "") + js + ("```\n" if args.format == "both" else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
