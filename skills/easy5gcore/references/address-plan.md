# The address plan

`scripts/plan.py` computes it. This page explains it so you can check the output.

## Rules

- Each product has a /24 for its service /32s. Recommended: a second /24 for node B of each pair. If node B
  has no /24 of its own, plan.py puts node B's addresses in the same /24 after node A's block.
- Offsets start at the chosen start address S (default `.30`). Never `.1`. `.1` to `.29` stay with the site.
- Service /32s sit on dummy interfaces and go into OSPF. The pair link address (ha0) is never announced.
  UE pools never enter OSPF.
- The "floating" /32s move to the active node of the pair. Each node also has its own loopback /32, always
  announced by that node.
- The BGP session runs loopback to loopback. The loopbacks are `dummy-bgp` on the core and EasyIMS and the
  node loopbacks on EasyDNS (ns1, ns2). The ePDG, the Wi-Fi gateway (EasyAGW) and EasyManager have no BGP (they are
  not in the core↔IMS/DNS route exchange).
- MGMT and transit have one address per host, the same host number on both.
- Every address must be unique, inside its network, and no network may overlap another (MGMT, transit,
  product /24s, Wi-Fi, UE pools). plan.py refuses otherwise.

## Layout, per product (S is the start offset)

| Product | Node A (floating on the active node unless noted) | Node B |
|---|---|---|
| Core | S MME, S+1 SGW-U, S+2 AMF, S+3 UPF, S+4 PCRF, S+5 SCP, S+6 HSS, S+7 SMF, S+8 SGW-C, S+9 DNS (adopted by EasyDNS), S+10 NRF, S+11 AUSF, S+12 UDM, S+13 UDR, S+14 PCF, S+15 NSSF, S+16 BSF; S+17 BGP loopback (own, not floating); S+18 ha0; S+19 NTP (optional, floating) | S BGP loopback; S+1 ha0 |
| EasyIMS | S P-CSCF, S+1 media, S+2 IMS DNS, S+3 Ut/XCAP, S+4 Rx and N5 (core facing), S+5 PSTN media; S+6 BGP loopback; S+7 ha0 | S BGP loopback; S+1 ha0 |
| ePDG | S ePDG, S+1 AAA; S+3 ha0; S+4 node loopback | S ha0; S+1 node loopback |
| EasyDNS | S authoritative, S+1 recursive; S+2 node loopback (ns1, BGP end); S+3 ha0 | S node loopback (ns2, BGP end); S+1 ha0 |
| EasyManager | S service (on `svc0`; floating only in a pair); paired: S+1 node loopback (`loop0`); pair link 169.254.59.1 | paired: S+2 node loopback; pair link 169.254.59.2 |
| EasyAGW (optional) | **[GAP]** `plan.py` does not emit these — allocate by hand in the gateway's own /24, on the ePDG pattern: a floating **TWAG_IP** /32 (RADIUS/service, on the active node), a node loopback /32 and an ha0 /32 | [GAP] node loopback, ha0 |

The layout follows the reference architecture guide of EasyOpen5GS. The core's DNS /32 (S+9) stays in the
core plan; after the EasyDNS handover EasyDNS takes it over as its own floating address.
The core's traffic toward the routed network leaves from the SCP address (`source_nf: scp`).
The ePDG host routes the Wi-Fi network via the router with source = the ePDG /32. The Wi-Fi gateway (EasyAGW) is
addressed on the same idea — its own /24 and a floating TWAG_IP /32 — but `plan.py` does not lay it out yet (`agw.md`).

## Hosts

| Host | Name |
|---|---|
| core A, B | `EASYOPEN5GS-<MCC><MNC>`, `EASYOPEN5GS-<MCC><MNC>-B` |
| EasyIMS | `EASYIMS-<MCC><MNC>`, `...-B` |
| ePDG | `EPDG-<MCC><MNC>`, `...-B` |
| EasyDNS | `EASYDNS-<MCC><MNC>`, `...-B` (ns1 and ns2 are the DNS names) |
| EasyManager | `EASYMANAGER-<MCC><MNC>`, `...-B` when paired |
| EasyAGW (optional) | `EASYAGW-<MCC><MNC>`, `...-B` |

`<MCC><MNC>` is the digits joined: 001 and 01 give `00101`. A second node is `-B`, never a second PLMN number.

## Names derived from the PLMN

With MNC padded to three digits (`mnc001`):

| Name | Value |
|---|---|
| ePDG FQDN (phones look it up) | `epdg.epc.mnc001.mcc001.pub.3gppnetwork.org` |
| AAA identity | `aaa.epc.mnc001.mcc001.3gppnetwork.org` |
| P-CSCF identity (Rx) | `pcscf.ims.mnc001.mcc001.3gppnetwork.org` |
| IMS domain | `ims.mnc001.mcc001.3gppnetwork.org` |
| SMSC URI | `sip:smsc.ims.mnc001.mcc001.3gppnetwork.org:7090;transport=tcp` |

## Preview before applying

Always show the user the whole table before any VM exists, then again (the relevant rows) before each
product's plan is deployed. The planners of EasyOpen5GS and EasyIMS ask for a start address and preview the
addresses they use; give them explicit addresses so they never fall back to `.1`.

## HA node-unique /32s

Each node's own /32s (loopback, ha0) come from that node's own /24 when one is given. They are not part of any
floating block. The core's OSPF import on every host accepts only /32s of the service subnets, so put every
product /24 (node A and node B) on the router's list of expected networks.
