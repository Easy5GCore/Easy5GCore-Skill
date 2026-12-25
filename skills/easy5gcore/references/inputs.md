# Inputs: what to ask, what to default, what to discover

Ask the five groups in the skill in one message. Everything else has a default or is discovered.

## Asked

| Input | Default | Notes |
|---|---|---|
| Platform | none | Proxmox, VMware, or existing hosts (bare metal or any hypervisor) |
| Proxmox: API URL, node, storage, bridge, token | none | token in `PVE_API_TOKEN`, URL in `PVE_URL`; the bridge must be VLAN aware |
| VMware: URL, login, datastore, port groups | none | `GOVC_URL`, `GOVC_USERNAME`, `GOVC_PASSWORD` in the environment |
| Product service subnets | one /24 per product | core, EasyIMS, ePDG, EasyDNS. Recommend a second /24 per product for node B. Anything is accepted if plan.py finds no overlap |
| Start address | `.30` | never `.1`; `.1` to `.29` stay with the site. Warn below `.30` |
| MGMT network | none | CIDR, gateway, DNS. Static address per VM. Never advertised |
| Transit | none | VLAN id, CIDR, router address, OSPF auth (default none), MTU (default 9000; the ePDG runs 3000) |
| PLMN | 001/01 | MCC 3 digits, MNC 2 or 3 digits, keep leading zeros |

## Defaults applied without asking

| Input | Default |
|---|---|
| Mode | L3, HA (4 pairs, 8 hosts) |
| OS | Ubuntu 26.04 LTS amd64 |
| Host numbers on MGMT and transit | core .11/.12, EasyIMS .21/.22, ePDG .31/.32, EasyDNS .41/.42 (override with `--hosts`) |
| Sizes | core 16 vCPU / 16 GB, EasyIMS 8 / 16, ePDG 8 / 16, EasyDNS 4 / 6; disk 64 GB (the core builds Open5GS on the host; minimum 8 GB free at install) |
| ASNs | core 64512, EasyIMS 64513. EasyDNS's AS is set by the core's adoption |
| OSPF | area 0.0.0.0, broadcast, hello 10, dead 40, host priority 0, no auth |
| UE pools | internet 10.45.0.0/24 (NAT), ims 10.46.0.0/24 (purpose ims, no NAT), xcap 10.47.0.0/24 (purpose ut, no NAT); never in OSPF |
| Slices | SST 1, no SD; ask only if the user has SIMs that need an SD |
| UPF | native, 4 workers, `cpu_affinity` from the VM's CPUs, when the VM has 8 or more; else socket |
| TAC | 1 |
| DNS | EasyDNS replaces the core's BIND |
| NTP /32 | optional; plan it only if the user has base stations that need it |

## Ask a follow-up only when needed

- Wi-Fi client subnet(s): needed for the ePDG route, the core's DNS clients and the overlap check. If the user
  does not use VoWiFi yet, still deploy the ePDG pair (it is part of the cluster) and leave the route for later.
- RAN subnet(s): only to tell the user what the router must reach.
- Administrator username and password for each product (12+ characters). The user sets them in environment
  variables; do not ask them to type passwords in chat.
- SIM data: path of the subscriber dump or CSV, and the SUCI key source.
- A carrier SIP trunk for PSTN: later, in EasyIMS, not part of the cluster deploy.

## Discovered

- Hypervisor: next VM id, storage names and free space, bridge names and VLAN awareness, whether the image
  storage allows the "import" content type, whether the VM names are free.
- Ubuntu cloud image release (26.04 or the fallback).
- Release tarball names and checksums (GitHub Releases of each product).
- In each VM: transit NIC name (usually `ens19` on Proxmox, often `ens192` on VMware), CPU count, MTU.
- Core `GET /core/host`: the interfaces the product sees.

## Never ask

- Anything the plan can compute: NF addresses, loopbacks, ha0 addresses, FQDNs, VM names.
- Anything a product API returns: the fingerprint of node B, owner-code contents, versions.
