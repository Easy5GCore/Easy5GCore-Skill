# Sources, gaps and contradictions

This skill was written from the repositories at `origin/main` on 2026-12-25:

| Repo | Commit | Read |
|---|---|---|
| EasyOpen5GS | 282b897 | `docs/guides/` (reference-architecture, reference-lab, high-availability, installation, upgrading), `api/openapi.json`, `.claude/skills/deploy-easycore-stack/SKILL.md` |
| EasyIMS | 718c50a | `docs/guides/` (installation, high-availability, open5gs-integration, wifi-calling), `api/openapi.json` |
| EasyDNS | 81e7208 | `docs/guides/` (ha-installation, easyopen5gs-ownership, installation, high-availability), `api/openapi.json` |
| EasyCore-ePDG | 74d9ae9 | `deploy/README.md`, `deploy/site.env.example`, `deploy/install.sh` (options) |
| EasyCore-HA | 41fd114 | `README.md`, `packaging/epdg/*`, `hanode/net.go` |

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

## Checked against the live reference cluster (2026-12-25)

- Every JSON field name in this skill exists in the products' OpenAPI schemas (`nf_addresses` keys are NF names).
- Second IMS neighbour: in the core's network model (`model.routing.bgp.neighbors[]`), rendered per node with the node's
  own update source; the IMS A neighbour stays in the plan's `ims.bgp` (`links.md`).
- EasyIMS pool route fallback: `recursive: true` (`ims.md`).
- EasyDNS adoption: `zone` = the core's first zone; EasyDNS's AS = its own, or 65020 by default (`dns.md`).

## Open gaps (marked [GAP] in the references)

- **ePDG pair link `ha0`:** no recipe (only that it is WireGuard, UDP 51852, and "the deployer's"). `epdg.md` gives the shape.
- **ePDG node loopback:** the interface and file are not documented.
- **ePDG OSPF import `set src`:** valid for a single host; on a pair the floating /32 is not on the standby. Not documented for HA.
- **EasyCore-HA binary:** no release asset is documented; the skill says to build it (`make epdg-dist`).
- **Proxmox script:** verified live on Proxmox VE 9.3.1 (2026-12-25): `image` (download-url into the `import` content
  type) and `create` with an API token (import-from the volume id, cloud-init user and SSH key, static MGMT address, tagged
  transit NIC, `--wait-ssh`) built a working Ubuntu 26.04.1 VM. Install `qemu-guest-agent` after the first boot (`vms.md`).
- **VMware script:** UNTESTED; there is no VMware lab. NIC names and the OVA network mapping are the likely first problems.
- **EasyManager:** only read-only adoption exists. Its design is in a local, unpublished document; this skill paraphrases
  only the phase order and marks the deploy API "coming: EasyManager deploy API (P4)".
- **Releases:** EasyOpen5GS and EasyIMS guides name GitHub Releases tarballs with `SHA256SUMS`; the EasyDNS guide builds with
  `make dist`. EasyCore-ePDG is built on the host from a checkout; the guides do not pin a commit (record the one you used).
- **License:** the sibling repos carry no license file, so plugin.json has no `license` field. Add one when the owner decides.
