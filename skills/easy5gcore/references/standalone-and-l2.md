# The single-node managed cluster, standalone hosts, and L2 mode

All are secondary to the HA cluster in L3. Say so to the user and use them only when they ask or the site forces it.

## The single-node managed cluster (L3)

One core, one EasyIMS, one EasyDNS and one ePDG, each on its own VM, with EasyManager owning all four by API. L3, no
failover. It is the HA cluster's flow with every pair step left out, in the same order: EasyManager first, then the
core, EasyDNS (adopted by the core), EasyIMS, the ePDG, the links, subscribers, verification, and the hand-over to
EasyManager last (`easymanager-mode.md`). A host can be paired later without redeploying.

- `plan.py --mode single --manager-net <EasyManager /24> ...`: 5 hosts; one BGP session core to EasyIMS and one core
  to EasyDNS (a single core peers with ns1's loopback); no ha0, no node B /24s.
- EasyDNS: the core's adoption takes one owner code (`{"codes":{"a":"..."}}`); then the handover from BIND.
- The ePDG: plain `deploy/install.sh` (no `--ha`, no `pair.sh`, no `easycore-ha`, no switchover key), through the
  guest agent (first install only), with `--owner-preseed` where EasyManager has it. Its management API runs as on a pair;
  EasyManager claims it as node `a`. Pair it later with `POST /cluster/pairs/epdg/bootstrap` once a second node is installed and claimed.
- Hand-over: adopt, own the core, own EasyIMS, transfer EasyDNS, own the ePDG node `a`.
- Expected today (known gaps, report them, do not "fix" them on the hosts): EasyManager shows the ePDG as
  `partly_owned` after its one node is owned; the core's cluster view (and every diagram built from it) shows the
  ePDG as `unknown`, because a single ePDG runs no `easycore-ha` role endpoint (EasyManager's own ePDG pages read the
  management API and are right); the own job's detail says "Both nodes of the pair ... are known" for a single node.
- `verify.sh`: give only the `-a` URLs and `--manager`.

## Standalone hosts, L3, without EasyManager

Same flow with four hosts instead of eight, and:

- `plan.py --mode single` gives the layout: no node B, no ha0, no node loopbacks except the BGP loopbacks of the core
  and EasyIMS. The EasyDNS host keeps its two floating-style /32s (authoritative and recursive) and its loopback.
  (Without EasyManager a standalone EasyDNS is optional: the core's own BIND works as DNS. Only adopt EasyDNS if the
  user wants it. Run the core's own steps through the guest agent as well.)
- No pairing steps (`/ha/pairing/*`), no `ha0`, no switchover key. `easycore-ha` is not installed on the ePDG host; the
  kit installs with plain `deploy/install.sh` (no `--ha`), which writes and starts `easycore-epdg.service`.
- The ePDG host network is the same, but the Wi-Fi route and the OSPF `set src <ePDG /32>` go into networkd and FRR
  as in the lab guide, because the /32s are on the host permanently: write the `svc0` dummy with both /32s, the
  `[Route]` to the Wi-Fi network with `PreferredSource=<ePDG /32>`, and `set src <ePDG /32>` on the OSPF import route-map.
- BGP is one session core to EasyIMS (`ims.bgp`) and, with EasyDNS, one core to EasyDNS. EasyIMS UE pool routes use the core's transit address as the
  static fallback gateway.
- A standalone host can be paired later (`/ha/pairing/*`, `core.md` section 6).

## L2 mode

Use only when the site cannot route /32s. The product guides mark L2 as less exercised than L3 and the ePDG as not
supported in L2 (below). An HA pair is always L3: the pair refuses an L2 plan.

### Core
`network.mode: "l2"`; `network.l2` holds the RAN-facing bindings on host NICs (`s1mme`, `s1u`, `n2`, `n3` as
`{"interface":"<nic>","address":"<ip>/24"}`; with 4G and 5G, N3 cannot share S1-U's address because both use UDP 2152).
Every NF otherwise listens on host-local 127.0.0.x. `l2.ims_facing` is one host address (it may be the MGMT address)
on which the PCRF Rx (3868), the SCP SBI (N5, 7777) and DNS (53) also listen, firewalled to `ims.sources`. No
`network.l3`, no OSPF, no dummies. The per-NF layout (`l2.per_nf`) gives each NF its own address on one interface and
is the default for new plans (then `ntp_address` goes there too). BGP is still possible with a directly connected
neighbour (`multihop: 0`); otherwise EasyIMS uses static pool routes (`source:"static"`, gateway = the `ims_facing`
address). Deploy as `core.md` section 4.

### EasyIMS
`POST /ims/addressing/plan {"site":..,"mode":"l2","interface":"<nic>","assign":false,"probe":true}` suggests addresses on
one interface subnet and probes ARP; apply them through the network model flow. No dynamic routing. Site and packet
core steps as `ims.md` with the `ims_facing` address for Rx, N5 and DNS.

### DNS and ePDG
`ims.dns` forwards the IMS zone to EasyIMS; point radios and UEs at the core's reachable DNS (the `ims_facing`
address). The reference architecture guide notes that the "address per function" L2 layout lets the ePDG reach the SMF,
UPF and HSS directly, while the older guide marks VoWiFi in L2 as a gap.
**[GAP / contradiction]** do not promise VoWiFi in L2: say what the guides say, run the L3 ePDG path if the user needs
it, and ask the owner before claiming L2 VoWiFi works.
