# Easy5GCore-Skill

One Claude Code skill that deploys, controls and configures an entire Easy5GCore cluster:
EasyManager first, then EasyOpen5GS (the 4G/5G core), EasyDNS, EasyIMS and the EasyCore-ePDG, on Proxmox,
VMware or bare metal, in L3 (routed) or L2 mode. Everything goes through APIs: the hypervisor's, the products',
EasyManager's and the ePDG's management API.

You load the skill and say "Deploy Easy5GCore to Proxmox in L3 mode". Claude asks only:

- the Proxmox API token, or the VMware login
- the service subnets per product, EasyManager included (a /24 each is recommended; anything is allowed)

It discovers the rest (and asks in one line for what it cannot find, usually the transit VLAN and the router's
address), shows the full plan with every address it will use, asks once, then runs it.

The default cluster is EasyManager plus 8 hosts in 4 active/standby pairs: the core, EasyDNS, EasyIMS and the ePDG
(9 hosts; 10 with an EasyManager pair). The order is EasyManager, core pair, EasyDNS pair, IMS pair, ePDG pair,
links, subscribers, SUCI keys, verification, then the hand-over: EasyManager owns every pair. The single-node managed
cluster (one host per product, EasyManager owning all four, no failover), a cluster without EasyManager, standalone
hosts and L2 mode are covered as secondary paths.

The workflow and its reasons are in EasyManager's
[deployment workflows guide](https://github.com/Easy5GCore/EasyManager/blob/main/docs/guides/deployment-workflows.md);
this skill follows it call by call.

## Install

As a plugin from this repository:

```
/plugin marketplace add Easy5GCore/Easy5GCore-Skill
/plugin install easy5gcore@easy5gcore
```

Manual alternative: copy the skill folder into your skills directory.

```sh
git clone https://github.com/Easy5GCore/Easy5GCore-Skill.git
mkdir -p ~/.claude/skills
cp -r Easy5GCore-Skill/skills/easy5gcore ~/.claude/skills/
```

Start a new Claude Code session and ask, for example:

- "Deploy Easy5GCore to Proxmox in L3 mode"
- "Upgrade the EasyIMS pair, standby first"
- "Make node B of the core pair active"
- "Verify my Easy5GCore cluster"

## What is in the repository

| Path | Purpose |
|---|---|
| `.claude-plugin/plugin.json` | plugin manifest |
| `.claude-plugin/marketplace.json` | marketplace manifest (one plugin, this repository) |
| `skills/easy5gcore/SKILL.md` | the procedure: safety rules, questions, discovery, plan, steps |
| `skills/easy5gcore/references/` | the detail per topic (inputs, addresses, router, VMs, EasyManager, core, DNS, IMS, ePDG, links, verification, operations, troubleshooting, sources and gaps) |
| `skills/easy5gcore/scripts/plan.py` | address plan as Markdown and JSON; refuses `.1`, overlaps and duplicates |
| `skills/easy5gcore/scripts/proxmox.sh` | create VMs through the Proxmox VE API with an API token, and run commands in them through the guest agent (no SSH) |
| `skills/easy5gcore/scripts/vmware.sh` | the same with `govc` (vCenter or ESXi) |
| `skills/easy5gcore/scripts/easyapi.sh` | product and EasyManager API client: first admin, token, call, job wait, network confirm |
| `skills/easy5gcore/scripts/verify.sh` | read-only cluster checks with PASS and FAIL output, EasyManager's ownership included |

## The scripts

All scripts are POSIX-style bash with `curl` and `jq` (or Python 3 standard library only), start with `set -euo pipefail`,
have `--help`, pass `shellcheck`, and never print a secret. Secrets come from environment variables or files, never from arguments.

```sh
skills/easy5gcore/scripts/plan.py --help
skills/easy5gcore/scripts/proxmox.sh --help
skills/easy5gcore/scripts/proxmox.sh create --dry-run ...    # prints every API call, token masked
```

| Variable | Used by | Meaning |
|---|---|---|
| `PVE_URL`, `PVE_API_TOKEN`, `PVE_CACERT` | proxmox.sh | API base, `USER@REALM!TOKENID=SECRET`, CA file |
| `GOVC_URL`, `GOVC_USERNAME`, `GOVC_PASSWORD`, `GOVC_INSECURE` | vmware.sh | govc login |
| `EASY_TOKEN` or `EASY_TOKEN_FILE`, `EASY_CACERT`, `EASY_INSECURE` | easyapi.sh | product API token, trust |
| `EASY_SETUP_TOKEN`, `EASY_PASSWORD` | easyapi.sh | first administrator |
| `EASY_MANAGER_TOKEN`, `EASY_CORE_TOKEN`, `EASY_IMS_TOKEN`, `EASY_DNS_TOKEN` | verify.sh | EasyManager and product API tokens |

## Status

- The complete path today: the skill installs EasyManager first, deploys the cluster through each product's API,
  verifies it, then hands it to EasyManager (adopt, then own the core, EasyIMS, EasyDNS and each ePDG node).
- EasyManager cannot create VMs or deploy products yet (its deploy API, P4, is not built). When it ships, the skill
  creates only EasyManager and calls that API.
- On-host steps no product API covers yet (first installs, upgrades except the ePDG's, the ePDG kit and pairing, the
  ePDG switchover key and owner codes) run through the hypervisor's guest agent. On Proxmox, installing the guest agent
  itself still needs one SSH command per VM.
- Every product is built from `main` (`make dist`): the only release, v0.1.0, predates HA, EasyDNS and EasyManager.
- **VMware is UNTESTED.** There is no VMware lab yet. `vmware.sh` is written from the govc and cloud-init documentation.
- `proxmox.sh image` and `create` were run against a live Proxmox VE 9.3; `guest-exec` is checked with `--dry-run` and shellcheck only.
- Open gaps and contradictions between the sources are listed in `skills/easy5gcore/references/sources-and-gaps.md`.

## Rules the skill follows

API first; SSH only where no API exists, and said so. One confirmation before any VM is created. Hand the cluster
to EasyManager last, after every product is configured and verified. Never `systemctl reload frr` (restart it). Hand edits to live
configuration win; the products merge them. Switchovers and restarts at quiet moments. Never print secrets.
Service /32s never start at `.1`; the BGP session runs loopback to loopback; UE pools never enter OSPF.

All addresses in this repository are documentation values (RFC 5737) or a generic 10.10.x scheme, PLMN 001/01.
