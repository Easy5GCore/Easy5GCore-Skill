# EasyManager: install first, hand over last, run from it

EasyManager (repository Easy5GCore/EasyManager) is the manager above the cluster, in the spirit of vCenter for the
Easy stack, and the start point of every deployment. It runs as one VM or as an active/standby pair, has its own L3
network, owns every pair by API, and shows every product's pages in one console. It is never in the data path: if
EasyManager is down, the cluster keeps serving traffic and fails over as before.

The canonical order and its reasons: EasyManager's `docs/guides/deployment-workflows.md`. This file is the call
sequence. API base `https://<EasyManager>:8443/api/v1`; the OpenAPI file is `api/openapi.json` in its repository
(the ePDG forwarder `/api/v1/epdg/{a|b}/...` is outside it).

## What exists and what does not (December 2026)

| Built | Not built |
|---|---|
| Install with its own L3 network (`--l3`), System > Network | Creating the cluster's VMs (P4, the deploy API) |
| The pair: `install.sh --join` on node B, `POST /ha/pair` on node A (not yet tested on a second VM in the reference lab) | A token-authenticated forwarder to the core, EasyIMS and EasyDNS (the console proxy `/p/...` needs a browser session) |
| Adoption (read-only, through the core) | Rolling product upgrades (P5) |
| Ownership of the core, EasyIMS, EasyDNS (transfer) and each ePDG node | Make Active of an EasyDNS pair it owns (the core refuses once EasyManager owns it) |
| Make Active of the core, EasyIMS and the ePDG | The unified cluster backup (being built, not on `main`) |
| The ePDG forwarder `/api/v1/epdg/{a|b}/<node API path>` (tokens: `cluster.read`, `cluster.control` for writes) | |
| Live status (cluster every 3 s, the ePDG pages every 2 s), alerts, the single console | |

## 1. Install (before the cluster)

1. The VM: `EASYMANAGER-<MCC><MNC>`, 4 vCPU, 4 GB, 32 GB, MGMT and transit NICs (`vms.md`).
2. Build the tarball from `main` on the operator's machine (`make dist`; there is no release yet) and run the
   installer in the VM through the guest agent (`vms.md`, "Running a command in a VM"):
   `sudo ./install.sh --yes --l3 --transit-if <nic> --transit <EM transit>/<len> --gateway <router> --service <EM service>/32`
   (optional `--mtu 9000`, `--service-networks`, `--ospf-area`). It prints the web address and the setup token: save the
   output with `--out` (mode 600), never show the token.
3. First administrator and a token, the same way as the products: with `EASY_SETUP_TOKEN` and `EASY_PASSWORD` in
   the environment, `scripts/easyapi.sh setup https://<EM mgmt>:8443/api/v1 admin ~/.easy5gcore/em.token`
   (`POST /setup/admin {setup_token, username, password}`, then `POST /tokens {name}`: without `permissions` the
   token has all of the administrator's, which the hand-over and Make Active need).
4. Check: `GET /system/network` shows OSPF Full to the router and the service /32 announced. This is the first proof
   that the transit VLAN, the router's OSPF and the MTU work.
5. Optional, the pair (do it now, before any claim, so every product gets the pair's owner record):
   - node B: VM `EASYMANAGER-<MCC><MNC>-B`, `sudo ./install.sh --yes --join` (guest agent; save the output: it holds
     the join code). A new code: `POST /ha/join/code` on node B.
   - node A: `POST /ha/pair {peer_address, code, own_loopback, peer_transit, peer_loopback, upstream_rid}` (optional
     `own_link` 169.254.59.1, `peer_link` 169.254.59.2). Follow `GET /ha/status` until node B is standby and caught up.
   - The pair needs node A's L3 network first and has no fencing: the routers' OSPF view decides.

## 2. Hand over (after the cluster is deployed and verified)

Order matters: claim only when every product's configuration is done. An owned product answers
`409 managed_by_easymanager` to configuration writes from its own admins and tokens.

1. **Adopt.** On the core (active node): `POST /service-accounts {"name":"easymanager","roles":["automation-readonly"]}`,
   then `POST /service-accounts/{id}/tokens {"name":"easymanager-adopt","allowed_sources":["<EM mgmt>/32"],"permissions":["ha.read"],"expires_at":...}`
   (write the token to a mode-600 file). On EasyManager: `POST /cluster/adopt {"core_url":"https://<core mgmt>:8443","token":"..."}`
   answers with the core's certificate; compare its SHA-256 fingerprint with the core's (`GET /system/tls` on the core)
   and send the same body with `"fingerprint"`. Check `GET /cluster`: `adopted: true`, 4 pairs.
2. **The core.** On the core: `POST /owner/code {"address":"<EM mgmt>"}`; on EasyManager:
   `POST /cluster/own {"product":"core","code":"eo5gs-owner1:..."}`. A job: follow `GET /jobs/{id}`. The adoption
   token is deleted once the owner token reads the cluster.
3. **EasyIMS.** On EasyIMS: `POST /owner/code`; on EasyManager: `POST /cluster/own {"product":"ims","code":"eims-owner1:..."}`.
4. **EasyDNS.** On EasyManager: `POST /cluster/own/dns/transfer` (the core fetches a one-use transfer code, which stays
   inside EasyManager) answers with the EasyDNS node's fingerprint; check it against EasyDNS's certificate, then
   `POST /cluster/own {"product":"dns","fingerprint":"..."}`. The core becomes EasyDNS's scoped delegate and keeps
   feeding the records.
5. **The ePDG, node by node.** On each node:
   `scripts/proxmox.sh guest-exec --node <pve> --vmid <ePDG A> --out ~/.easy5gcore/epdg-a.code -- easycore-epdg-api owner-code`
   (the code is local-only by design; bare metal: SSH). On EasyManager:
   `POST /cluster/own {"product":"epdg","node":"a","code":"<the eepdg-owner1: line of the file>"}`, then node `b`.
   A single ePDG is node `a`.
6. **Check** `GET /cluster`: `ownership[]` has `state: "owned"` for core, ims, dns and epdg, `record_ok: true`, and
   `live.ok: true`. `scripts/verify.sh --manager https://<EM>:8443/api/v1` checks this.

Known gap: a single (unpaired) ePDG with its node owned reads `partly_owned`, not `owned`. Report it as the gap,
not a failure.

## 3. Day two through EasyManager

| Task | Call |
|---|---|
| Cluster state, ownership, live model | `GET /cluster` |
| Make Active (core, ims, epdg) | `POST /cluster/switchover {"pair":"ims","node":"b"}`; at a quiet moment |
| The ePDG | `/api/v1/epdg/a/...`, `/api/v1/epdg/b/...`: `GET status`, `GET`/`PUT settings/{epdg,aaa}`, `PUT settings` (site file), `POST settings/apply` then `/confirm` within 120 s, `GET services`, `POST services/{name}/restart`, `GET logs`, `POST backups/full`, `POST upgrade` |
| EasyManager's own network and pair | `GET /system/network`, `POST /system/network/apply` then `/confirm` within 120 s; `GET /ha/status`, `POST /ha/switchover` |
| Alerts | `GET /cluster/alerts` |
| Release a product | `DELETE /cluster/own/{product}` (the product keeps every setting) |

What still has no token API through EasyManager: configuration of the core, EasyIMS and EasyDNS once they are owned
(the console proxy needs a browser session), product upgrades (guest agent: `operate.md`), and Make Active of an owned
EasyDNS pair (EasyDNS's own High Availability page in the console). Say so to the user when they ask for one of these.

## 4. P4 (not built): what changes when it ships

The skill will create only the EasyManager VM(s), then call EasyManager's deploy API with the provider, the address
plan and the cluster plan; EasyManager creates the VMs, installs each product without SSH (cloud-init seed, tarballs
served by EasyManager), claims each product right after its first setup and does every later step with the owner
token. Until then use the sequence above. Read EasyManager's `api/openapi.json` before using any new endpoint; never
invent one.
