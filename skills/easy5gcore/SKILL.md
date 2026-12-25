---
name: easy5gcore
description: Deploy, upgrade, control or configure an Easy5GCore cluster, the EasyOpen5GS 4G/5G core, EasyDNS, EasyIMS (VoLTE, VoNR, SMS, voicemail) and the EasyCore-ePDG (VoWiFi), on Proxmox, VMware or bare metal, in L3 (routed, OSPF and BGP) or L2 mode, as an HA cluster of 4 pairs or a single host per product. Use when the user says "deploy Easy5GCore", or asks to install, rebuild, upgrade, pair, switch over, verify or configure EasyOpen5GS, EasyIMS, EasyDNS or the ePDG, plan their addresses, peer with a router, load subscribers or SUCI keys, or link the core to IMS, DNS and ePDG.
---

# Easy5GCore: deploy, control and configure a cluster

This skill takes a user from "Deploy Easy5GCore to Proxmox in L3 mode" to a verified cluster. It asks as few
questions as possible, discovers the rest, shows one plan, gets one confirmation, then runs the steps in order.

Everything is in this skill's folder. Paths below are relative to it: `references/` holds the detail,
`scripts/` holds the tools. Read a reference when you reach its step, not all at the start.

## What the default cluster is

An HA cluster of 8 hosts in 4 active/standby pairs on one routed network:

| Pair | Product | Role | Size |
|---|---|---|---|
| core | EasyOpen5GS (builds the NFs from EasyCore-gOpen5GS) | hub of the cluster; owns the EasyDNS pair | 16 vCPU, 16 GB |
| dns | EasyDNS, ns1 and ns2 (claimed by the core) | DNS for the whole stack | 4 vCPU, 6 GB |
| ims | EasyIMS | VoLTE, VoNR, SMS, MMS, PSTN | 8 vCPU, 16 GB |
| epdg | EasyCore-ePDG deploy kit with `--ha`, plus the EasyCore-HA controller | VoWiFi | 8 vCPU, 16 GB |

L3 is the primary mode: a management NIC and a transit NIC per host, OSPF area 0 to the site router, every
service a /32 on a dummy interface. The UE pools never enter OSPF; the core announces them to EasyIMS and
EasyDNS over eBGP, loopback to loopback. A standalone deploy (one host per product) and L2 mode are
secondary: see `references/standalone-and-l2.md`.

VM names carry the PLMN: `EASYOPEN5GS-00101`, `EASYOPEN5GS-00101-B`, `EASYIMS-00101`, `EPDG-00101`,
`EASYDNS-00101` (00101 is MCC 001 plus MNC 01). A second node is `-B`, never a second PLMN number.

## 0. Safety rules (always)

1. **One confirmation before any VM is created.** Show the full plan (section 4). No hypervisor call and no
   install before the user says yes. After that, do not ask again for steps inside the plan.
2. **Never `systemctl reload frr`.** On Ubuntu 26.04 with FRR 10.5 it replaces `watchfrr` and systemd kills FRR
   two minutes later. Restart it, and only at a quiet moment.
3. **Hand edits to live config win.** The products merge them. Never blanket-overwrite: do not send `overwrite`
   lists you did not show the user, and never edit product-managed files by hand. If a product bug blocks you,
   say so; do not work around it with a hand edit.
4. **Quiet moments for restarts and switchovers.** Before a switchover, an NF restart, `restart-mobility`, an FRR
   restart or a core-build upgrade, check there are no active calls or attached phones that matter
   (`GET /core/status` RAN counts, EasyIMS `GET /ims/overview`). If there are, say what the action drops
   and pick a quiet time. On a fresh cluster with no phones this is free.
5. **Never print secrets.** Not API tokens, setup tokens, passwords, owner codes, join codes, pairing links,
   the ePDG switchover key, subscriber K/OPc/OP, SUCI private keys, TCP-MD5 or OSPF keys, WireGuard private keys.
   Read secrets from environment variables or mode-600 files. Pass them to `curl` with `-K` header files or
   `--data-binary @file`, never on the command line. Report counts and states, not values.
6. **Network changes are confirm-or-revert.** Every product reverts a network change unless confirmed within
   the window (a core deploy job waits 180 s). Check you still reach the host, then confirm
   (`scripts/easyapi.sh confirm`).
7. **Confirm destructive steps**: deleting VMs, keys or subscribers, dissolving a pair, restoring backups,
   any `DELETE`. Restores and deletes are never part of the default flow.
8. **Never invent an API call, field or path.** Use `references/` and the product's own `api/openapi.json`
   (`GET /api/v1/openapi.json` or the repo file). If a field is not in the references, read the product's
   `GET .../site` answer and its OpenAPI schema first. Unverified items are marked **[GAP]**; say so to the user.
9. **Report real results.** Never say a step worked without its check. Say which checks you could not run
   (for example no radio, no phone).

## 1. Two ways to run it

- **Direct mode (complete today).** You drive each product's API yourself, in the order below. Everything in
  this skill works in direct mode.
- **EasyManager mode (coming: EasyManager deploy API, P4).** First deploy one EasyManager VM, then drive its API
  and let it own the cluster. Only read-only adoption exists today. See `references/easymanager-mode.md`.
  Until P4 ships, use direct mode, and say so if the user asks for EasyManager mode.

## 2. The questions (ask once, in one message)

Ask only these. Offer the default in brackets so the user can answer "defaults".

1. **Platform and credentials.**
   - Proxmox: API URL, node name, storage for disks, the VLAN-aware bridge, and an API token
     (`USER@REALM!TOKENID=SECRET`). The user puts the token in `PVE_API_TOKEN`; never ask them to paste it in chat.
   - VMware: vCenter or ESXi URL and login in the `GOVC_*` variables, datastore, port groups. (Untested path.)
   - Bare metal or existing VMs: the hosts exist with Ubuntu 26.04; ask for their management addresses and SSH access.
2. **Service subnets per product** (core, EasyIMS, ePDG, EasyDNS). A /24 each is recommended, plus a second
   /24 for each node B; anything is allowed. Ask the start address [.30]. Never .1.
3. **The MGMT network**: CIDR, gateway, DNS server.
4. **The router peering**: transit VLAN id and CIDR, the router's address on it, OSPF authentication [none],
   transit MTU [9000]. The user (or their network team) configures the router; give them
   `references/router.md`.
5. **The PLMN**: MCC and MNC (keep leading zeros) [001/01].

Defaults you apply without asking: L3, HA, 8 hosts, 4 pairs, Ubuntu 26.04, node B = host number +1,
ASNs 64512 (core) and 64513 (EasyIMS), UE pools internet/ims/xcap, native UPF when the VM has the CPUs,
BIND replaced by EasyDNS. Ask a follow-up only when the plan needs it and discovery cannot find it: the
Wi-Fi client subnet (for ePDG routing and DNS), the RAN subnet(s), TAC, the administrator username, where
the subscriber and SUCI sources are. Full list with defaults: `references/inputs.md`.

## 3. Discover everything else

Do this before the plan, read-only:

- Proxmox: `GET /version`, `GET /cluster/nextid`, `GET /nodes/{node}/storage` (content types, free space,
  an "import" storage for the cloud image), `GET /nodes/{node}/network` (bridges, VLAN aware),
  `GET /cluster/resources?type=vm` (name and address clashes, the VM names you are about to use).
  VMware: `govc about`, `govc datastore.info`, `govc ls`.
- The Ubuntu cloud image: 26.04 published? (`scripts/proxmox.sh image` probes and falls back.)
- Operator machine tools: `curl`, `jq`, `python3`, `ssh`, `dig`. `govc` only for VMware.
- Every product's current release: GitHub Releases of Easy5GCore/EasyOpen5GS, EasyIMS, EasyDNS (tarball plus
  `SHA256SUMS`); EasyCore-ePDG is built from a git checkout on the host.
- After the VMs boot: NIC names (`ip -br link`), CPU count, MTU, qemu-guest-agent.

## 4. Plan, preview, confirm

1. Run `scripts/plan.py` with the answers. It refuses `.1`, overlaps and duplicates. Example:

   ```sh
   scripts/plan.py --plmn 001/01 --mode ha \
     --mgmt 192.0.2.0/24 --transit 198.51.100.0/24 --router 198.51.100.1 \
     --core-net 10.10.51.0/24 --core-b-net 10.10.53.0/24 --ims-net 10.10.50.0/24 --ims-b-net 10.10.54.0/24 \
     --epdg-net 10.10.52.0/24 --epdg-b-net 10.10.55.0/24 --dns-net 10.10.57.0/24 --dns-b-net 10.10.58.0/24 \
     --wifi 203.0.113.0/24 --ue-pool internet=10.45.0.0/24 --ue-pool ims=10.46.0.0/24 --ue-pool xcap=10.47.0.0/24 --ntp
   ```

2. Show the user, in one message: the host table (VM name, sizes, MGMT and transit address), **every /32 the plan
   consumes** (the full table from plan.py), the BGP session list, the ordered step list (section 5), what the
   router must provide, the secrets you will need as environment variables, and the time it will take
   (the core and IMS builds take tens of minutes).
3. Ask: "Create these 8 VMs and deploy?" One yes covers the whole plan. Save the plan JSON for later steps.

## 5. The steps, in order

Do each step's check before moving on. If a check fails, stop, show the output, fix the cause (not around it).

1. **Router.** Give the user the router requirements (`references/router.md`). Ask them to confirm OSPF area 0
   is up on the transit VLAN before the core deploy. You cannot test the router; the OSPF neighbours are the test.
2. **VMs.** Create all 8 with `scripts/proxmox.sh` or `scripts/vmware.sh` (`references/vms.md`). Check: SSH works
   to each MGMT address, `ip -br link` shows both NICs, the transit NIC name is known.
3. **Core pair** (`references/core.md`): install node A and node B, first admin and API token on both, core plan
   on node A (L3, PLMN, NF /32s, DNNs, `dummy-bgp` loopback), preview, deploy, confirm the network, check OSPF
   Full and NFs up; then pair node B (`/ha/pairing/*`), check `GET /ha/cluster`.
4. **EasyDNS pair** (`references/dns.md`): install both nodes, make an owner code on each, then one call on the
   core, `POST /easydns/adopt`, claims them, builds their network, forms the pair, sets up DNS. Then the
   handover (`POST /easydns/handover/apply`), which replaces the core's BIND.
5. **EasyIMS pair** (`references/ims.md`): install both nodes, network and OSPF, BGP loopback, IMS site and deploy
   on node A, pair node B, packet-core profile and checks, Wi-Fi settings.
6. **ePDG pair** (`references/epdg.md`): this is the one product with no appliance, so you build the host network
   the EasyCore-ePDG deploy kit does the whole host: `network.sh --ha`, `install.sh --ha`, `pair.sh keys`,
   `controller`, `render`, `init`, then enable `easycore-ha` on A, then B.
7. **Links** (`references/links.md`): core to IMS BGP (loopback to loopback, four sessions), core to EasyDNS
   ownership (done in step 4, check it), the ePDG switchover key given to the core once, core-side VoWiFi
   settings (AAA peers, ePDG address, DNS), IMS-to-core subscriber link.
8. **Subscribers and SUCI keys** (`references/links.md`): SUCI keys first, then core subscribers, then IMS
   subscribers (only those with an MSISDN). Ask the user where the SIM data comes from; never print keys.
9. **Verify** (`references/verification.md`): `scripts/verify.sh`, the pair and BGP checks, the router checks,
   then the radio and phone checks the user can do. Report PASS, FAIL and not-tested separately.

At the end, print: the cluster summary (hosts, VIPs, URLs), what was verified, what was not, and what the user
should do next (point radios at the MME/AMF /32s, set Wi-Fi DHCP DNS, back up). Do not print secrets: say where
the token files are (mode 600).

## 6. Controlling and configuring a running cluster

- **Switch a pair** from any product, at a quiet moment: `POST /ha/cluster/switchover` with
  `{"pair":"core"|"ims"|"epdg"|"dns","node":"a"|"b"}` (name the node that becomes active, never "the other").
  `GET /ha/cluster` shows `switch.available` per pair first. Details: `references/operate.md`.
- **Change configuration** with the product's own flow: `GET` the site or plan, edit a copy, `PUT`, preview,
  deploy as a job with the preview's `expect`; the hand-edit rules apply. A core plan change on a live core
  can restart NFs: read the preview's impact and risks to the user first.
- **Upgrade** one node at a time (standby first), only after a backup, never a core-build change with phones
  attached without warning: `references/operate.md`.
- **Add or replace a node, dissolve a pair, rotate pair keys**: `references/operate.md`.
- **Troubleshooting** by symptom: `references/troubleshooting.md`.

## 7. Style and behaviour

- Plain English, short sentences. Quote UI labels exactly as the product shows them (for example
  "Make Active", "Pair with EasyIMS", "Read its certificate", "Keep").
- Examples and docs use RFC 5737 (192.0.2.0/24, 198.51.100.0/24, 203.0.113.0/24) or a generic 10.10.x scheme,
  PLMN 001/01, ASNs 64512 and 64513. Never copy site values into this skill's repo.
- Service /32s start at the chosen start address (default .30), never .1. `POST /core/allocate` and
  `POST /ims/addressing/plan` with `assign:true` fill from the block's first free address; send explicit
  addresses instead (`nf_addresses`, `keep`).
- The BGP session always runs loopback to loopback (`dummy-bgp` /32, advertised into OSPF), never from transit
  addresses. UE pools never enter OSPF.
- Use `scripts/easyapi.sh` for API calls so tokens stay out of command lines. Use `scripts/verify.sh` for checks.
- Tell the user early what you cannot do from here: the router, radios, phones, SIM cards.

## 8. Script reference

| Script | Use |
|---|---|
| `scripts/plan.py` | address plan, Markdown and JSON; refuses `.1`, overlaps, duplicates |
| `scripts/proxmox.sh` | `image` (download the cloud image) and `create` (VM with cloud-init) through the Proxmox API; `--dry-run` |
| `scripts/vmware.sh` | the same with `govc` (UNTESTED); `--dry-run` |
| `scripts/easyapi.sh` | `setup`, `login`, `call`, `job`, `confirm` for the product APIs, tokens in files |
| `scripts/verify.sh` | read-only cluster checks with PASS/FAIL output |

Every script has `--help` and never prints a secret.

## 9. References

| File | Content |
|---|---|
| `references/inputs.md` | every input, default, who decides, what to discover |
| `references/address-plan.md` | the /32 layout per product and node, naming, rules |
| `references/router.md` | what the site router must provide, OSPF settings, checks |
| `references/vms.md` | VM sizing, Proxmox and VMware scripts, bare metal, first boot |
| `references/core.md` | install, API access, core plan, deploy, BGP loopback, core pairing |
| `references/dns.md` | EasyDNS pair, owner codes, adoption, handover |
| `references/ims.md` | EasyIMS install, network, site, pairing, packet core, Wi-Fi |
| `references/epdg.md` | ePDG host network, deploy kit, EasyCore-HA pair, AAA |
| `references/links.md` | BGP, core settings for IMS and VoWiFi, subscribers, SUCI, switchover key |
| `references/verification.md` | checks per layer, with expected results |
| `references/operate.md` | switchover, upgrade, backup, replace, dissolve, maintenance |
| `references/standalone-and-l2.md` | one host per product, and L2 mode |
| `references/easymanager-mode.md` | EasyManager mode (coming: EasyManager deploy API, P4) |
| `references/troubleshooting.md` | symptoms and fixes |
| `references/sources-and-gaps.md` | where each fact comes from, open gaps and contradictions |
