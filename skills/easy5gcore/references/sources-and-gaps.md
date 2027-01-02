# Sources, gaps and contradictions

This skill was written from the repositories at `origin/main` on 2026-12-25 and brought in line with them on
2026-12-26 (EasyManager as the start point and owner, the ePDG management API, the single-node managed cluster):

| Repo | Commit | Read |
|---|---|---|
| EasyManager | 4e0cf9c | `docs/guides/` (deployment-workflows, installation, adopt-a-cluster, ownership, control, network, high-availability), `api/openapi.json`, `internal/fleet`, `internal/netcfg` |
| EasyOpen5GS | 282b897 | `docs/guides/` (reference-architecture, reference-lab, high-availability, installation, upgrading), `api/openapi.json`, `.claude/skills/deploy-easycore-stack/SKILL.md` |
| EasyIMS | 718c50a | `docs/guides/` (installation, high-availability, open5gs-integration, wifi-calling), `api/openapi.json` |
| EasyDNS | 81e7208 | `docs/guides/` (ha-installation, easyopen5gs-ownership, installation, high-availability), `api/openapi.json` |
| EasyCore-ePDG | 74d9ae9, c4323fe | `deploy/README.md`, `deploy/site.env.example`, `deploy/install.sh` (options), the `easycore-epdg-api` routes |
| EasyCore-HA | 41fd114 | `README.md`, `packaging/epdg/*`, `hanode/net.go` |
| EasyAGW | main @ 4a599a8 (2027-01-02) | live verification this session (EM proxy, role endpoint, core-twag link, upgrade) + merged code (`mgmt/internal/hapair`, `deploy/install.sh`); the deploy kit and address plan read only in part — see the AGW gaps below |

When a guide and a product's own page disagree, the product page wins, as the guides say. When an API field is not
in this skill, read the product's OpenAPI file; do not guess.

## Contradictions and the choice made

1. **Old per-repo skill vs current guides.** The old `deploy-easycore-stack` skill says the core to IMS link is not
   built (do not call `/link/*`), that the stack has three hosts, and that the core's BIND is the DNS. The guides now
   describe an 8-host HA cluster, a link (EasyIMS pairs for subscribers, EasyDNS is owned by the core) and EasyDNS
   replacing BIND. The guides win. Settings between the core and EasyIMS remain explicit on both sides, because the
   EasyIMS pairing sends subscribers only.
2. **NTP /32.** The old skill puts the NTP address at the first free address after the NFs and BIND. The reference
   architecture puts it at S+19, after the BGP loopback (S+17) and ha0 (S+18). plan.py follows the architecture guide.
3. **Fencing.** Older HA plans used hypervisor fencing. The current HA guides of all products say no hypervisor takes
   part: split brain is prevented by the OSPF view and watchdogs. The skill uses no fencing and needs no hypervisor
   credentials after the VMs exist.
4. **ePDG sync trees.** EasyCore-HA's `epdg.yaml.example` listed `trees: [/opt/epdg/config]`; fixed at the source
   (EasyCore-HA 863660b) to the kit's `/opt/epdg/epdg`, `/opt/epdg/aaa`, `/opt/epdg/certs`.
5. **Job status words.** The old skill says `status != running`; the OpenAPI says `pending, running, succeeded, failed or
   partial`. `easyapi.sh job` follows the OpenAPI.
6. **VM size of the core.** The old skill says 8 vCPU; the reference architecture says 16 vCPU and 16 GB. The skill uses 16.
7. **VoWiFi in L2.** The reference architecture says the L2 "address per function" layout lets the ePDG reach the SMF,
   UPF and HSS; the old skill says it is a gap. The skill does not promise it (`standalone-and-l2.md`).
8. **ASNs.** The skill used 64512/64513; the products default to 65030 (core), 65010 (EasyIMS) and 65020 (EasyDNS),
   and the core's page shows its AS read-only. The skill now uses the product defaults.
9. **The start point.** The old skill made the core the hub and EasyManager a later option. EasyManager's
   deployment workflows guide is the source of truth: EasyManager first, then the cluster through the products'
   APIs, hand-over last. Without EasyManager the core stays the hub.
10. **SSH.** The old skill ran installs and kit steps over SSH. The ePDG pairing and the switchover key are now API calls;
    the on-host steps that remain (first installs, upgrades of four products) run through the hypervisor's guest agent
    API; SSH is only for installing the guest agent on Proxmox and for bare metal.
11. **The ePDG pairing.** The old skill ran `pair.sh keys|controller|render|init` over the guest agent on each node,
    installing with `--ha`. The deployment-workflows guide and the kit README now pair two claimed single nodes with one
    EasyManager job, so the skill installs each node single (`--owner-preseed`) and starts the job.

## Checked against the live reference cluster (2026-12-25)

- ePDG pair: the host network, pair link, controller and its configuration come from the EasyCore-ePDG kit
  (`network.sh`, `pair.sh`); the reference pair runs on it (adopted with `--adopt`).
- Every JSON field name in this skill exists in the products' OpenAPI schemas (`nf_addresses` keys are NF names).
- Second IMS neighbour: in the core's network model (`model.routing.bgp.neighbors[]`), rendered per node with the node's
  own update source; the IMS A neighbour stays in the plan's `ims.bgp` (`links.md`).
- EasyIMS pool route fallback: `recursive: true` (`ims.md`).
- EasyDNS adoption: `zone` = the core's first zone; EasyDNS's AS = its own, or 65020 by default (`dns.md`).

## Open gaps (marked [GAP] in the references)

Product gaps that shape the procedure (from EasyManager's deployment workflows guide; tell the user when one applies):

- **P4 is not built**: EasyManager does not create VMs or deploy products. The skill does, then hands over.
- **Installers take an answer file** (`install.sh --answers FILE`: address, host name, time zone, setup-token hash, owner
  preseed, L3 for EasyManager), so a cloud-init seed can install a node with no shell; EasyManager makes the preseed
  (`POST /cluster/preseeds`) and claims the node by itself. EasyManager creating the VMs and the seed (P4) is not built.
- **No first-boot API**: each product's `install.sh` runs through the guest agent; on Proxmox the guest agent itself
  needs one SSH command (a NoCloud seed ISO through the storage upload API would remove it; `proxmox.sh` cannot make
  one yet). `vmware.sh` user data installs no packages.
- **No upgrade API** for the core, EasyIMS, EasyDNS and EasyManager (Batch 3 is coming; the ePDG has one: `POST /api/v1/epdg/upgrade`).
- **Closed (2026-12-26, on `main`)**, no longer gaps: the ePDG pairing (`POST /api/v1/cluster/pairs/epdg/bootstrap`, the node
  routes `/ha/pair/*`, `/ha/init`, `/ha/controller`, `/ha/rekey`, `/ha/leave`, `/ha/reseed`), the switchover key
  (`GET /ha/switchover-key`, handed to the core by the job), service start/stop/enable/disable, the ePDG's
  `wg_public_key`, `install.sh --owner-preseed`, the API forwarder `/api/v1/products/...`, Make Active of an
  EasyManager-owned EasyDNS, and the unified backup `POST /api/v1/backups`.
- **Owner codes are local-only** by design: an ePDG node's (`easycore-epdg-api owner-code --json`) and the break-glass code
  of the core, EasyIMS and EasyDNS (`easyopen5gsctl|easyimsctl|easydnsctl owner code --json`, `{code, address, fingerprint,
  expires}`) run through the guest agent. Claim at birth (answer file, preseed) makes them unnecessary for new nodes.
- **No ePDG pairing without an EasyManager**: the node API answers only its owner, the owner is a manager, so a manager-less
  pair still uses the kit's `pair.sh` through the guest agent (`epdg.md`, "Manual").
- **`POST /cluster/preseeds`** (preseed at birth for the core, EasyIMS, EasyDNS and each ePDG node, and `via:"preseed"`
  claims) is documented from EasyManager's unattended-install guide; read the OpenAPI of your build before using it.
- **The EasyManager pair** is built but not yet tested on a second VM in the reference lab.
- **Single-node managed cluster**: the core's cluster view shows a single ePDG as `unknown`. A single ePDG node
  upgrades in place through EasyManager (`POST /epdg/upgrade`, Wi-Fi Calling is down during it, `confirm: true`).
- **Releases**: only v0.1.0 of EasyOpen5GS and EasyIMS exists and predates HA, EasyDNS and EasyManager: build every
  product from `main` with `make dist` and record the commits.
- **EasyAGW Wi-Fi gateway (added 2027-01-02, verified live)**: an optional fifth pair (`agw.md`). Confirmed this
  session: EasyManager owns and proxies it at `/api/v1/agw/{a|b}/api/v1/...`; each node serves the public
  `:7846/ha/role` (`product: "agw"`) the core polls for the diagram; the core's gateway pair is set by EasyManager
  (`POST /api/v1/agw/core-twag` → core `PUT /ha/cluster/agw`), never by the core plan, and the core gets **no** gateway
  switchover key (EasyManager switches it); DB-less; canonical join-code pairing (`POST /cluster/pairs/agw/bootstrap`);
  per-node upgrade `POST /api/v1/agw/{node}/api/v1/upgrade {"ref","expected_commit"}`; **≥ 3 GB RAM** (the GTP netlink
  default hash size fails with ENOMEM on 1 GB). [GAP] `plan.py` emits no AGW addresses; the exact `deploy/site.env`
  keys, the `bootstrap` request body, and whether a pair-level `/api/v1/agw/upgrade` exists were not read — use the
  product's OpenAPI and `deploy/README.md`.

Skill-side gaps:

- **Proxmox script:** verified live on Proxmox VE 9.3.1 (2026-12-25): `image` (download-url into the `import` content
  type) and `create` with an API token (import-from the volume id, cloud-init user and SSH key, static MGMT address, tagged
  transit NIC, `--wait-ssh`) built a working Ubuntu 26.04.1 VM. `guest-exec` is checked with `--dry-run` and
  shellcheck only.
- **VMware script:** UNTESTED; there is no VMware lab. NIC names and the OVA network mapping are the likely first problems.
- **License:** the sibling repos carry no license file, so plugin.json has no `license` field. Add one when the owner decides.
