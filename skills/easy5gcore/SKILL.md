---
name: easy5gcore
description: Deploy, upgrade, control or configure an Easy5GCore cluster, EasyManager first and then the EasyOpen5GS 4G/5G core, EasyDNS, EasyIMS (VoLTE, VoNR, SMS, voicemail), the EasyCore-ePDG (VoWiFi) and the optional EasyAGW Wi-Fi gateway (TWAG, Passpoint), on Proxmox, VMware or bare metal, in L3 (routed, OSPF and BGP) or L2 mode, as an HA cluster of 4 pairs (5 with the Wi-Fi gateway), a single-node managed cluster, or one host per product, all through the products' APIs. Use when the user says "deploy Easy5GCore", or asks to install, rebuild, upgrade, pair, switch over, verify or configure EasyManager, EasyOpen5GS, EasyIMS, EasyDNS, the ePDG or the EasyAGW Wi-Fi gateway, hand a cluster to EasyManager, plan their addresses, peer with a router, load subscribers or SUCI keys, or link the core to IMS, DNS and ePDG.
---

# Easy5GCore: deploy, control and configure a cluster

This skill takes a user from "Deploy Easy5GCore to Proxmox in L3 mode" to a verified cluster that EasyManager owns.
It asks two questions, discovers the rest, shows one plan, gets one confirmation, then runs the steps in order.

The canonical workflow, with its reasons, is EasyManager's `docs/guides/deployment-workflows.md`; this skill is its
call-by-call form. Everything is in this skill's folder: `references/` holds the detail, `scripts/` the tools. Read a
reference when you reach its step, not all at the start.

## What the default cluster is

EasyManager plus an HA cluster of 8 hosts in 4 active/standby pairs on one routed network (9 hosts; 10 with an
EasyManager pair):

| Host or pair | Product | Role | Size |
|---|---|---|---|
| EasyManager (one VM, or a pair) | EasyManager | the start point; owns every pair by API, one console, Make Active, alerts | 4 vCPU, 4 GB |
| core | EasyOpen5GS (builds the NFs from EasyCore-gOpen5GS) | the packet core; adopts EasyDNS and feeds its records | 16 vCPU, 16 GB |
| dns | EasyDNS, ns1 and ns2 (adopted by the core) | DNS for the whole stack | 4 vCPU, 6 GB |
| ims | EasyIMS | VoLTE, VoNR, SMS, MMS, PSTN | 8 vCPU, 16 GB |
| epdg | EasyCore-ePDG deploy kit (single first; the pairing adds `--ha` and the EasyCore-HA controller by API) and the management API | VoWiFi | 8 vCPU, 16 GB |

L3 is the primary mode: a management NIC and a transit NIC per host, OSPF area 0 to the site router, every
service a /32 on a dummy interface. The UE pools never enter OSPF; the core announces them to EasyIMS and
EasyDNS over eBGP, loopback to loopback. EasyManager is never in the data path.

An optional **fifth pair, the Wi-Fi gateway** (EasyAGW, the TWAG: Passpoint / Hotspot 2.0 Wi-Fi access over GTP to the
core) can join the same cluster — DB-less, EasyManager-owned, with its own node web UI. `references/agw.md`.

Other setups, same order and same API-first rule:

- **Single-node managed cluster (L3)**: one core, one EasyIMS, one EasyDNS, one ePDG, EasyManager owning all four,
  no failover (5 hosts). `references/standalone-and-l2.md`.
- **No EasyManager**: the core is the hub (owns EasyDNS, switches every pair). Supported; skip the EasyManager steps.
- **Standalone hosts and L2 mode**: secondary; `references/standalone-and-l2.md`. HA pairs are always L3.

VM names carry the PLMN: `EASYMANAGER-00101`, `EASYOPEN5GS-00101`, `EASYOPEN5GS-00101-B`, `EASYIMS-00101`,
`EPDG-00101`, `EASYDNS-00101`, `EASYAGW-00101` (00101 is MCC 001 plus MNC 01). A second node is `-B`, never a second PLMN number.

## 0. Safety rules (always)

1. **API first. SSH only where no API exists.** Create VMs through the hypervisor's API. Configure every product
   through its API, EasyManager's API, or the ePDG management API. On-host steps no product API covers yet (first
   installs, the core, EasyIMS, EasyDNS and EasyManager upgrades, the ePDG kit's first install and a break-glass owner
   code) run through the
   hypervisor's guest agent API (`scripts/proxmox.sh guest-exec`, VMware guest operations), not SSH. SSH is used
   only to install the guest agent on Proxmox and on bare metal; mark it **SSH: unavoidable today** when you do.
2. **One confirmation before any VM is created.** Show the full plan (section 4). No hypervisor call and no
   install before the user says yes. After that, do not ask again for steps inside the plan.
3. **Hand over to EasyManager last.** An owned product refuses configuration writes from its own tokens
   (`409 managed_by_easymanager`). Finish and verify every product's configuration first, then claim. After the
   hand-over, configure through EasyManager's API forwarder with an EasyManager token
   (`/api/v1/products/{core|ims|dns}[-a|-b]/api/v1/...`, `references/easymanager-mode.md` section 3); never ask the
   user to use the console for something an API can do.
4. **Never `systemctl reload frr`.** On Ubuntu 26.04 with FRR 10.5 it replaces `watchfrr` and systemd kills FRR
   two minutes later. Restart it, and only at a quiet moment.
5. **Hand edits to live config win.** The products merge them. Never blanket-overwrite: do not send `overwrite`
   lists you did not show the user, and never edit product-managed files by hand. If a product bug blocks you,
   say so; do not work around it with a hand edit.
6. **Quiet moments for restarts and switchovers.** Before a switchover, an NF restart, `restart-mobility`, an FRR
   restart or a core-build upgrade, check there are no active calls or attached phones that matter
   (`GET /core/status` RAN counts, EasyIMS `GET /ims/overview`). If there are, say what the action drops
   and pick a quiet time. On a fresh cluster with no phones this is free.
7. **Never print secrets.** Not API tokens, setup tokens, passwords, owner codes, join codes, pairing links,
   the ePDG switchover key or pair key, subscriber K/OPc/OP, SUCI private keys, TCP-MD5 or OSPF keys, WireGuard
   private keys. Read secrets from environment variables or mode-600 files (`guest-exec --out`). Pass them to
   `curl` with `-K` header files or `--data-binary @file`, never on the command line. Report counts and states.
8. **Network changes are confirm-or-revert.** Every product reverts a network change unless confirmed within
   the window (a core deploy job waits 180 s; EasyManager and the ePDG 120 s). Check you still reach the host,
   then confirm (`scripts/easyapi.sh confirm`).
9. **Confirm destructive steps**: deleting VMs, keys or subscribers, dissolving a pair, releasing ownership,
   restoring backups, any `DELETE`. Restores and deletes are never part of the default flow.
10. **Never invent an API call, field or path.** Use `references/` and the product's own `api/openapi.json`
    (`GET /api/v1/openapi.json` or the repo file). If a field is not in the references, read the product's
    `GET .../site` answer and its OpenAPI schema first. Unverified items are marked **[GAP]**; say so to the user.
11. **Report real results.** Never say a step worked without its check. Say which checks you could not run
    (for example no radio, no phone).

## 1. How it runs today

EasyManager first, then the cluster through each product's API, then the hand-over to EasyManager
(`references/easymanager-mode.md`). EasyManager cannot create VMs or deploy products yet (its deploy API, P4, is
not built): this skill does those steps and EasyManager takes the finished cluster. When P4 ships, the skill creates
only EasyManager and calls its deploy API. Without EasyManager, run the same steps and skip 2 and 10.

## 2. The questions (ask once, in one message)

1. **Hypervisor access.** Proxmox: the API URL and an API token (`USER@REALM!TOKENID=SECRET`), which the user puts
   in `PVE_URL` and `PVE_API_TOKEN`; never ask them to paste it in chat. VMware: the URL and login in the `GOVC_*`
   variables (untested path). Bare metal or existing VMs: their management addresses.
2. **Service subnets per product**: core, EasyIMS, ePDG, EasyDNS and EasyManager. Recommend a /24 each (a second /24
   for each node B is optional); anything is allowed if plan.py finds no overlap.

Discover the rest (section 3) and put it in the plan preview for one confirmation. Ask a follow-up only for what
discovery cannot find, in one line: usually the transit VLAN id, its subnet and the router's address; then the
Wi-Fi client subnet (for the ePDG route and DNS), the RAN subnet(s), where the subscriber and SUCI sources are.
Administrator passwords go in environment variables. Defaults (no question): L3, the HA cluster with one
EasyManager, start address .30 (never .1), PLMN 001/01, Ubuntu 26.04, node B = host number +1, the products'
default ASNs (core 65030, EasyIMS 65010, EasyDNS 65020), UE pools internet/ims/xcap, native UPF when the VM has the
CPUs, EasyDNS replacing the core's BIND, MTU 9000, OSPF without auth. Full list: `references/inputs.md`.

## 3. Discover everything else

Read-only, before the plan:

- Proxmox: `GET /version`, `GET /nodes`, `GET /cluster/nextid`, `GET /nodes/{node}/storage` (content types, free
  space, an "import" storage for the cloud image), `GET /nodes/{node}/network` (bridges, VLAN aware, the management
  subnet and gateway), `GET /cluster/resources?type=vm` (name and address clashes).
  VMware: `govc about`, `govc datastore.info`, `govc ls`.
- The Ubuntu cloud image: 26.04 published? (`scripts/proxmox.sh image` probes and falls back.)
- Operator machine tools: `curl`, `jq`, `python3`, `dig`, Go 1.27+ and Node 22+ for `make dist`. `govc` for VMware.
- What to install: the only releases (v0.1.0) predate HA, EasyDNS and EasyManager. Build each product's tarball from
  `main` with `make dist` (EasyManager, EasyOpen5GS, EasyIMS, EasyDNS) and record the commits and SHA-256;
  EasyCore-ePDG is a git checkout of `main` on the host.
- After the VMs boot, through the guest agent: NIC names (`ip -br link`), CPU count, MTU.

## 4. Plan, preview, confirm

1. Run `scripts/plan.py`. It refuses `.1`, overlaps and duplicates. Example:

   ```sh
   scripts/plan.py --plmn 001/01 --mode ha \
     --mgmt 192.0.2.0/24 --transit 198.51.100.0/24 --router 198.51.100.1 \
     --manager-net 10.10.59.0/24 \
     --core-net 10.10.51.0/24 --core-b-net 10.10.53.0/24 --ims-net 10.10.50.0/24 --ims-b-net 10.10.54.0/24 \
     --epdg-net 10.10.52.0/24 --epdg-b-net 10.10.55.0/24 --dns-net 10.10.57.0/24 --dns-b-net 10.10.58.0/24 \
     --wifi 203.0.113.0/24 --ue-pool internet=10.45.0.0/24 --ue-pool ims=10.46.0.0/24 --ue-pool xcap=10.47.0.0/24 --ntp
   ```

   Add `--manager-pair` for an EasyManager pair. The single-node managed cluster: `--mode single` with the same
   `--manager-net` and no `-b-net` options.
2. Show the user, in one message: the host table (VM name, sizes, MGMT and transit address), **every /32 the plan
   consumes** (the full table from plan.py), the BGP session list, the ordered step list (section 5), what was
   discovered and what was defaulted, what the router must provide, the secrets you will need as environment
   variables, and the time it will take (the core and IMS builds take tens of minutes).
3. Ask: "Create these 9 VMs and deploy?" (or 10, or 5). One yes covers the whole plan. Save the plan JSON.

## 5. The steps, in order

Do each step's check before moving on. If a check fails, stop, show the output, fix the cause (not around it).

1. **Router.** Give the user the router requirements (`references/router.md`): OSPF area 0 on the transit VLAN,
   every product /24 accepted. You cannot test the router; the OSPF neighbours are the test.
2. **VMs.** Create them with `scripts/proxmox.sh` or `scripts/vmware.sh`, EasyManager's first (`references/vms.md`).
   Install the guest agent (on Proxmox the one **SSH: unavoidable today** step). Check through the agent:
   `ip -br link` shows both NICs and the transit NIC name.
3. **EasyManager** (`references/easymanager-mode.md` section 1): `install.sh --yes --l3 ...` through the guest
   agent, first administrator and token, `GET /system/network` OSPF Full: the first proof the router works.
   Optional pair now (`install.sh --join` on B, `POST /ha/pair` on A).
4. **Core pair** (`references/core.md`): install node A and node B, first admin and API token on both, core plan
   on node A (L3, PLMN, NF /32s, DNNs, `dummy-bgp` loopback), preview, deploy, confirm the network, check OSPF
   Full and NFs up; then pair node B (`/ha/pairing/*`), check `GET /ha/cluster`.
5. **EasyDNS pair** (`references/dns.md`): install both nodes, an owner code on each, then one call on the core,
   `POST /easydns/adopt`, which claims them, builds their network, forms the pair and sets up DNS. Then the
   handover (`POST /easydns/handover/apply`), which replaces the core's BIND.
6. **EasyIMS pair** (`references/ims.md`): install both nodes, network and OSPF, BGP loopback, IMS site and deploy
   on node A, pair node B, packet-core profile and checks, Wi-Fi settings.
7. **ePDG pair** (`references/epdg.md`): install each node single through the guest agent (the one step with no API
   yet): `network.sh`, `install.sh --owner-preseed` (it installs the management API and claims the node at birth). Then
   EasyManager does the rest: claim both nodes, `POST /api/v1/cluster/pairs/epdg/bootstrap` (a job: keys, controller,
   render, init, start A then B, switchover key to the core), follow it. No `pair.sh` over a shell.
8. **Links** (`references/links.md`): core to IMS BGP (loopback to loopback, four sessions), core to EasyDNS
   (done in step 5, check it), the ePDG switchover key on the core (the pairing job gives it; check),
   core-side VoWiFi settings (AAA peers, ePDG address, DNS), the IMS-to-core subscriber link.
9. **Subscribers and SUCI keys** (`references/links.md`): SUCI keys first, then core subscribers, then IMS
   subscribers (only those with an MSISDN). Ask the user where the SIM data comes from; never print keys.
10. **Verify, then hand over** (`references/verification.md`, `references/easymanager-mode.md` section 2):
    `scripts/verify.sh`, the pair, BGP and router checks, one Make Active per pair and back; then adopt on
    EasyManager, own the core, own EasyIMS, transfer EasyDNS, check each ePDG node is owned (claimed at birth or
    before the pairing; the break-glass owner code needs the guest agent); `scripts/verify.sh --manager ...` shows everything owned. Then the radio and phone checks the user can
    do. Report PASS, FAIL and not-tested separately.

At the end, print: the cluster summary (hosts, floating addresses, EasyManager's URL), what was verified, what was
not, the known gaps that applied, and what the user should do next (point radios at the MME/AMF /32s, set Wi-Fi DHCP
DNS, back up). Do not print secrets: say where the token files are (mode 600).

## 6. Controlling and configuring a running cluster

- **With EasyManager**: `GET /cluster` for state and ownership; **Make Active** with `POST /cluster/switchover`
  `{"pair":"core"|"ims"|"epdg"|"agw","node":"a"|"b"}` (name the node that becomes active, never "the other"); the ePDG's
  settings, services, logs, backups, re-seed and rekey through `/api/v1/epdg/{a|b}/...` and its upgrade through
  `POST /api/v1/epdg/upgrade`. The EasyAGW Wi-Fi gateway works the same way through `/api/v1/agw/{a|b}/...`: switch it
  with `POST /cluster/switchover {"pair":"agw",...}` and upgrade it per node (standby first) with
  `POST /api/v1/agw/{b|a}/api/v1/upgrade` (`references/agw.md`). EasyManager switches an EasyDNS pair it owns itself. Configuration of an owned core,
  EasyIMS or EasyDNS goes through the API forwarder `/api/v1/products/{core|ims|dns}[-a|-b]/api/v1/...` with an
  EasyManager token (`references/easymanager-mode.md`). One backup of everything: `POST /api/v1/backups`.
- **Without EasyManager**: `POST /ha/cluster/switchover {"pair":"core"|"ims"|"epdg"|"dns","node":"a"|"b"}` from any
  product; `GET /ha/cluster` shows `switch.available` per pair first.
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
  PLMN 001/01, the products' default ASNs. Never copy site values into this skill's repo.
- Service /32s start at the chosen start address (default .30), never .1. `POST /core/allocate` and
  `POST /ims/addressing/plan` with `assign:true` fill from the block's first free address; send explicit
  addresses instead (`nf_addresses`, `keep`).
- The BGP session always runs loopback to loopback (`dummy-bgp` /32, advertised into OSPF), never from transit
  addresses. UE pools never enter OSPF.
- Use `scripts/easyapi.sh` for API calls so tokens stay out of command lines, `scripts/proxmox.sh guest-exec` for
  on-host steps, and `scripts/verify.sh` for checks.
- Tell the user early what you cannot do from here: the router, radios, phones, SIM cards.

## 8. Script reference

| Script | Use |
|---|---|
| `scripts/plan.py` | address plan, Markdown and JSON, EasyManager included; refuses `.1`, overlaps, duplicates |
| `scripts/proxmox.sh` | `image` (download the cloud image), `create` (VM with cloud-init) and `guest-exec` (run a command in a VM through the guest agent, output to a mode-600 file) through the Proxmox API; `--dry-run` |
| `scripts/vmware.sh` | VMs with `govc` (UNTESTED); `--dry-run` |
| `scripts/easyapi.sh` | `setup`, `login`, `call`, `job`, `confirm` for the product and EasyManager APIs, tokens in files |
| `scripts/verify.sh` | read-only checks with PASS/FAIL output; `--manager` for EasyManager's ownership and live state |

Every script has `--help` and never prints a secret.

## 9. References

| File | Content |
|---|---|
| `references/inputs.md` | the two questions, what is discovered, every default |
| `references/address-plan.md` | the /32 layout per product and node, naming, rules |
| `references/router.md` | what the site router must provide, OSPF settings, checks |
| `references/vms.md` | VM sizing, Proxmox and VMware scripts, bare metal, the guest agent, running commands in a VM |
| `references/easymanager-mode.md` | install EasyManager first, the hand-over, day two through EasyManager, P4 |
| `references/core.md` | install, API access, core plan, deploy, BGP loopback, core pairing |
| `references/dns.md` | EasyDNS pair, owner codes, adoption, handover, transfer to EasyManager |
| `references/ims.md` | EasyIMS install, network, site, pairing, packet core, Wi-Fi |
| `references/epdg.md` | ePDG host network, deploy kit, EasyCore-HA pair, management API, AAA |
| `references/agw.md` | EasyAGW Wi-Fi gateway: node UI, DB-less HA, cluster-diagram link, switchover, upgrade |
| `references/links.md` | BGP, core settings for IMS and VoWiFi, subscribers, SUCI, switchover key |
| `references/verification.md` | checks per layer, with expected results |
| `references/operate.md` | switchover, upgrade, backup, replace, dissolve, maintenance |
| `references/standalone-and-l2.md` | the single-node managed cluster, one host per product, and L2 mode |
| `references/troubleshooting.md` | symptoms and fixes |
| `references/sources-and-gaps.md` | where each fact comes from, open gaps and contradictions |
