# Wi-Fi gateway pair (EasyAGW, the TWAG)

EasyAGW is the trusted Wi-Fi access gateway: Wi-Fi clients authenticate (Passpoint / Hotspot 2.0; access modes
auth-only (default), GRE and VLAN) and reach the network through it, using GTP to the core. Unlike the ePDG it has a
**full node web UI of its own** — admin username-and-password login and the same look as the core/IMS/DNS nodes,
including the canonical HA page (Overview / Actions / Pairing, the shared cluster diagram folded into Overview). The UI
and API are served by `easyagw-api` (HTTPS 8443 on the management address); EasyManager's Wi-Fi Gateway pages embed and
drive it. It is **DB-less**: no MariaDB, no database replication and no re-seed data archives — only the node's identity
and keys are set aside on dissolve/leave. Sources: EasyManager `docs/guides/deployment-workflows.md`, EasyAGW
`deploy/README.md` and `mgmt/internal/hapair/` (the canonical join-code pairing). [GAP] the exact 3GPP interface to the
core (S2a-style GTP is implied by the GTP data path) — read `deploy/README.md`.

The EasyAGW deploy kit (`deploy/`) does the host: `install.sh` installs `easyagw-api`, builds the web UI on the node,
installs the data-plane `easyagw.service`, and installs the EasyCore-HA controller **inert** — gated by
`ConditionPathExists=/etc/easyagw/node.yaml`, so it does nothing until the node is paired. `network.sh` sets the L3 host
network, FRR and the floating TWAG address. On a pair, **only the active node** runs `easyagw.service` and holds the
floating **TWAG_IP** (the RADIUS/service /32); the standby takes it over on switchover or failure.

How it differs from the ePDG (both are DB-less, EM-owned, and serve `:7846/ha/role`):

- AGW has its own web UI and admin login; the ePDG has none (its only console is EasyManager).
- AGW pairs with the **canonical join-code flow** (`mgmt/internal/hapair`, adopt/join), **not** the ePDG's `pair.sh` /
  `POST /ha/controller`. EasyManager drives it with `POST /api/v1/cluster/pairs/agw/bootstrap` (a job), same idea as the
  ePDG bootstrap. [GAP] the exact request body — read `GET /cluster/pairs/agw/bootstrap` and the product's openapi.
- The core is **not** given a gateway switchover key: **EasyManager** switches the gateway pair. (The core switches the
  ePDG with a key, but never the gateway.)
- The core plan **never names the gateway**; EasyManager tells the core its gateway pair for the cluster diagram (§2).

Naming follows the convention: `EASYAGW-00101`, `EASYAGW-00101-B`. Do the core first; EasyManager wires the rest.

## 1. Ownership, login and the node UI

- EasyManager owns both nodes and proxies them at **`/api/v1/agw/{a|b}/api/v1/<path>`** (the ePDG/agw forwarder pattern;
  note core/ims/dns instead use `/api/v1/products/{core|ims|dns}[-a|-b]/api/v1/...`).
- The node UI and API take an **admin username and password** (seeded `admin` / `admin`; change it in My Account — there
  is no forced first-login change); the EasyManager owner token also works. Never print either.

## 2. The cluster-diagram link (EasyManager sets the core's gateway pair)

The core builds the shared diagram by polling each pair member's public role, but its plan never names the gateway, so
EasyManager must set it:

- Each node serves `GET http://<mgmt>:7846/ha/role` (no sign-in, `product: "agw"`): one active, one standby, `healthy`.
  (An authenticated `/api/v1/ha/role` also exists, for the peer's leave precheck.)
- EasyManager sets the core's gateway pair with the Wi-Fi Gateway **"Fix"** hook `POST /api/v1/agw/core-twag` (the
  Add-Product job also does it), which calls the core's `PUT /api/v1/ha/cluster/agw {"nodes":[...]}`. Without it the core
  shows the gateway "not known" in the diagram.

## 3. Switchover and upgrade (through EasyManager)

- **Make Active** from any host's diagram: `POST /cluster/switchover {"pair":"agw","node":"a"|"b"}` (EasyManager is the
  hub; the gateway is switchable from any host). Only the new active node runs `easyagw.service` and holds TWAG_IP.
- **Upgrade** one node at a time, **standby first**, through the forwarder:
  `POST /api/v1/agw/{b|a}/api/v1/upgrade {"ref":"main","expected_commit":"<sha>"}`. The node builds the ref and verifies
  `expected_commit`; its management API restarts briefly (a transient `502` while `easyagw-api` comes back) — a
  UI/mgmt-only change does not touch the data plane. **Deploy and upgrade from `main`** (the AGW feature branches are
  merged and deleted). [GAP] a pair-level `/api/v1/agw/upgrade` like the ePDG's is not confirmed; the per-node form above
  is what is proven.

## 4. Sizing and a known trap

- **≥ 3 GB RAM per node.** The GTP kernel interface uses the netlink default hash size (131072), a high-order contiguous
  allocation that hits **ENOMEM on a 1 GB VM** under memory fragmentation; the daemon then dies within tens of ms on
  promotion. 3 GB clears it. (Product-improvement candidate: make the GTP hash size configurable for small VMs.)
  [GAP] the recommended vCPU count.

## 5. Pairing, leave and dissolve (DB-less)

- Pairing: two claimed single nodes become the pair via `POST /cluster/pairs/agw/bootstrap` (an EasyManager job, same
  shape as the ePDG's). A single node is a complete deployment; pair it later without reinstalling.
- **Leave / Dissolve** are wired (`POST /api/v1/agw/{a|b}/api/v1/ha/leave`, and dissolve); destructive, confirm with the
  user. Being DB-less, a leave or dissolve archives only the node's identity and keys (its HA `left` / `dissolved`
  directories), never database data.

## Address plan [GAP]

`scripts/plan.py` does not emit the gateway's addresses yet (the skill's plan is the four-pair cluster). Allocate the
gateway's management, transit, node loopback and floating **TWAG_IP** /32s by hand, following the same per-product /24
scheme, and give the gateway its own service /24. [GAP] the exact `deploy/site.env` keys (TWAG_IP, transit, loopback,
Wi-Fi client subnet, RADIUS secret) — read `deploy/site.env.example` and `deploy/README.md`.

Do each step's check before moving on. If a check fails, stop, show the output, fix the cause (not around it).
