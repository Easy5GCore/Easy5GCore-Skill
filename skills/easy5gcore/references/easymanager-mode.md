# EasyManager mode (coming: EasyManager deploy API, P4)

EasyManager (repository Easy5GCore/EasyManager) is a single-VM manager for the whole cluster, in the spirit of
vCenter for the Easy stack. It is optional and not HA. When a cluster is owned by EasyManager, it holds the cluster
plan and is the place every change is made from. The products never need it to run: if EasyManager is down, the
cluster keeps serving traffic and fails over as before.

**Status: coming: EasyManager deploy API (P4).** Today only read-only adoption of an existing cluster exists.
Direct mode (this skill's main path) is the complete way to deploy and run a cluster now. If the user asks for
EasyManager mode, say that its deploy API is not built yet and offer direct mode.

## The planned shape

1. The skill takes the same few answers (credentials, product subnets, MGMT, router peering, PLMN).
2. It deploys one EasyManager VM (Ubuntu 26.04, MGMT + a transit NIC, L3 by default, its own service /32 from its
   own /24) with `scripts/proxmox.sh` or `scripts/vmware.sh` and installs EasyManager from its release tarball
   (`sudo ./install.sh --yes`, then the first administrator and an API token, like the other products).
3. It then drives EasyManager's API: the provider (Proxmox API token or vCenter/ESXi login), the address plan
   (start address asked, never `.1`, a preview of every address consumed), the cluster plan, and a deploy job.
   EasyManager creates the VMs from the cloud image with cloud-init, builds or downloads each product, installs them,
   pairs the nodes, makes the links (core to IMS BGP, core to EasyDNS ownership, the ePDG switchover key), loads
   subscribers and SUCI keys, and runs the verification checklist. The order is the same as in direct mode:
   core pair, EasyDNS pair, IMS pair, ePDG pair, links, subscribers.
4. Day two (switchover, upgrade, backup, restore) goes through EasyManager's API in the same way.

## What stays the same in both modes

The safety rules, the question list, the address plan and the verification checklist. `scripts/plan.py` and
`scripts/verify.sh` work in both. Once EasyManager owns a cluster, do not change a product's settings directly: use
EasyManager (it respects hand edits and shows drift, it never blanket-overwrites).

## When the API ships

Read EasyManager's `api/openapi.json` from its main branch and write the call sequence into this file. Do not
invent endpoints before then.
