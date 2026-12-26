# Inputs: what to ask, what to default, what to discover

The user asks for something like "Deploy Easy5GCore to Proxmox in L3 mode". Ask only two things up front, in one
message; everything else has a default or is discovered, and the plan preview shows it all for one confirmation.

## Asked up front

| Input | Default | Notes |
|---|---|---|
| Hypervisor access | none | Proxmox: API URL and an API token (`PVE_URL`, `PVE_API_TOKEN` in the environment); VMware: URL and login (`GOVC_URL`, `GOVC_USERNAME`, `GOVC_PASSWORD`); existing hosts: their management addresses |
| Product service subnets | one /24 per product | core, EasyIMS, ePDG, EasyDNS and EasyManager. Recommend a /24 per product; a second /24 per product for node B is optional. Anything is accepted if plan.py finds no overlap |

## Discovered, then confirmed in the plan preview

Ask only for what discovery cannot find; say what was found and let the user correct it.

| Input | How it is found | Ask when |
|---|---|---|
| Node, storage, bridge, next VM ids | Proxmox `GET /nodes`, `/nodes/{node}/storage`, `/nodes/{node}/network`, `/cluster/nextid`; VMware `govc ls`, `govc datastore.info` | more than one candidate |
| MGMT network | the bridge's address and gateway on the Proxmox host (`GET /nodes/{node}/network`), or the port group's existing VMs | not found |
| Transit VLAN, its CIDR, the router's address | not discoverable from the hypervisor | always, as one line ("transit VLAN id, subnet and router address?") unless the user gave them |
| OSPF auth, MTU | default none and 9000 (the ePDG runs 3000) | the user's router differs |
| Start address | `.30` | never `.1`; `.1` to `.29` stay with the site. Warn below `.30` |
| PLMN | 001/01 | MCC 3 digits, MNC 2 or 3 digits, keep leading zeros |
| Cluster shape | the HA cluster with one EasyManager | the user asked for a single-node managed cluster, an EasyManager pair, no EasyManager, or L2 |

## Defaults applied without asking

| Input | Default |
|---|---|
| Mode | L3, HA with EasyManager first (4 pairs plus EasyManager, 9 hosts; 10 with an EasyManager pair). The single-node managed cluster: 5 hosts |
| OS | Ubuntu 26.04 LTS amd64 |
| Host numbers on MGMT and transit | core .11/.12, EasyIMS .21/.22, ePDG .31/.32, EasyDNS .41/.42, EasyManager .51/.52 (override with `--hosts`) |
| Sizes | core 16 vCPU / 16 GB, EasyIMS 8 / 16, ePDG 8 / 16, EasyDNS 4 / 6, EasyManager 4 / 4; disk 64 GB (EasyManager 32 GB; the core builds Open5GS on the host; minimum 8 GB free at install) |
| ASNs | the products' defaults: core 65030, EasyIMS 65010, EasyDNS 65020 (set by the core's adoption). Any private AS works |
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
- The commit of `main` to build for each product (`make dist` on the operator's machine; the only release, v0.1.0,
  predates HA, EasyDNS and EasyManager). Record the commits and SHA-256 of each tarball.
- In each VM: transit NIC name (usually `ens19` on Proxmox, often `ens192` on VMware), CPU count, MTU.
- Core `GET /core/host`: the interfaces the product sees.

## Never ask

- Anything the plan can compute: NF addresses, loopbacks, ha0 addresses, FQDNs, VM names.
- Anything a product API returns: the fingerprint of node B, owner-code contents, versions.
- Passwords and tokens in chat: the user sets them in environment variables or files.
