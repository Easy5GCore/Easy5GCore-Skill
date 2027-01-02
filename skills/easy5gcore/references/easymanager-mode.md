# EasyManager: install first, hand over last, run from it

EasyManager (repository Easy5GCore/EasyManager) is the manager above the cluster, in the spirit of vCenter for the
Easy stack, and the start point of every deployment. It runs as one VM or as an active/standby pair, has its own L3
network, owns every pair by API, and shows every product's pages in one console. It is never in the data path: if
EasyManager is down, the cluster keeps serving traffic and fails over as before.

The canonical order and its reasons: EasyManager's `docs/guides/deployment-workflows.md`. This file is the call
sequence. API base `https://<EasyManager>:8443/api/v1`; the OpenAPI file is `api/openapi.json` in its repository
(the ePDG and Wi-Fi-gateway forwarders `/api/v1/epdg/{a|b}/...` and `/api/v1/agw/{a|b}/...` are outside it).

## What exists and what does not (to 2027-01)

Built:

- Install with its own L3 network (`--l3`), System > Network.
- The pair: `install.sh --join` on node B, `POST /ha/pair` on node A (not yet tested on a second VM in the reference lab).
- Adoption (read-only, through the core).
- Ownership of the core, EasyIMS, EasyDNS (transfer) and each ePDG node. Claim at birth —
  `POST /cluster/preseeds` then `POST /cluster/own {via:"preseed"}` — is documented but **[GAP]**: confirm it is on your
  EasyManager build's OpenAPI before relying on it; otherwise claim with the owner code (`epdg.md`, `sources-and-gaps.md`).
- **The ePDG pairing**: `POST /cluster/pairs/epdg/bootstrap` (a job; `GET` reports readiness), see `epdg.md`.
- **The EasyAGW Wi-Fi gateway** (optional fifth pair): owned and proxied at `/api/v1/agw/{a|b}/...`, paired with
  `POST /cluster/pairs/agw/bootstrap`, and its gateway pair set on the core with `POST /api/v1/agw/core-twag`
  (`agw.md`). [GAP] confirm these paths on your build's OpenAPI.
- Make Active of the core, EasyIMS, the ePDG, EasyDNS and the Wi-Fi gateway (EasyManager switches an EasyDNS and the
  gateway it owns itself).
- **The API forwarders**: `/api/v1/products/{core|ims|dns}[-a|-b]/api/v1/...` (every product setting through EasyManager with
  a service-account token) and `/api/v1/epdg/{a|b}/<node API path>`.
- The unified cluster backup (`POST /api/v1/backups`).
- Live status (cluster every 3 s, the ePDG pages every 2 s), alerts, the single console.

Not built: creating the cluster's VMs (P4, the deploy API) and rolling product upgrades (P5).

## 1. Install (before the cluster)

1. The VM: `EASYMANAGER-<MCC><MNC>`, 4 vCPU, 4 GB, 32 GB, MGMT and transit NICs (`vms.md`).
2. Build the tarball from `main` on the operator's machine (`make dist`; there is no release yet) and run the
   installer in the VM through the guest agent (`vms.md`, "Running a command in a VM"):
   `sudo ./install.sh --yes --l3 --transit-if <nic> --transit <EM transit>/<len> --gateway <router> --service <EM service>/32`
   (optional `--mtu 9000`, `--service-networks`, `--ospf-area`). It prints the web address and the setup token: save the
   output with `--out` (mode 600), never show the token.
   The same install unattended: `sudo ./install.sh --answers /etc/easycore/answers.json` with `listen`, `hostname`,
   `timezone`, `setup_token_sha256` (the node keeps only the hash; the skill creates the first administrator with the clear
   token, `POST /setup/admin`) and an `l3` object with the same values as the flags (`transit_if`, `transit`, `gateway`,
   `service`, `mtu`, `service_networks`, `ospf_area`); `join: true` is `--join`. EasyManager's own seed ISO is the only
   install the skill does itself; after it, everything is by API. Source: EasyManager `docs/guides/unattended-install.md`.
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
   and send the same body with `"fingerprint"`. Check `GET /cluster`: `adopted: true`, 4 pairs (5 with the Wi-Fi gateway).
2. **The core.** On the core: `POST /owner/code {"address":"<EM mgmt>"}`; on EasyManager:
   `POST /cluster/own {"product":"core","code":"eo5gs-owner1:..."}`. A job: follow `GET /jobs/{id}`. The adoption
   token is deleted once the owner token reads the cluster.
3. **EasyIMS.** On EasyIMS: `POST /owner/code`; on EasyManager: `POST /cluster/own {"product":"ims","code":"eims-owner1:..."}`.
4. **EasyDNS.** On EasyManager: `POST /cluster/own/dns/transfer` (the core fetches a one-use transfer code, which stays
   inside EasyManager) answers with the EasyDNS node's fingerprint; check it against EasyDNS's certificate, then
   `POST /cluster/own {"product":"dns","fingerprint":"..."}`. The core becomes EasyDNS's scoped delegate and keeps
   feeding the records.
5. **The ePDG, node by node.** Normally already done: the nodes are claimed at birth (preseed) or by owner code before
   the pairing job, because that job needs them owned (`epdg.md` sections 1 to 2). If not, on EasyManager
   `POST /cluster/own {"product":"epdg","node":"a","via":"preseed"}` for a node installed with `--owner-preseed`; else the
   break-glass code, local-only by design: `scripts/proxmox.sh guest-exec ... --out ~/.easy5gcore/epdg-a.code --
   easycore-epdg-api owner-code --json`, then `POST /cluster/own {"product":"epdg","node":"a","code":"eepdg-owner1:..."}`.
   Then node `b`. A single ePDG is node `a`.
6. **Check** `GET /cluster`: `ownership[]` has `state: "owned"` for core, ims, dns and epdg (and agw if the Wi-Fi
   gateway is deployed), `record_ok: true`, and `live.ok: true`. `scripts/verify.sh --manager https://<EM>:8443/api/v1` checks this.

A single (unpaired) ePDG with its node owned reads `owned`.

## 3. Day two through EasyManager

| Task | Call |
|---|---|
| Cluster state, ownership, live model | `GET /cluster` |
| Make Active (core, ims, epdg, dns, agw) | `POST /cluster/switchover {"pair":"ims","node":"b"}`; at a quiet moment |
| The ePDG | `/api/v1/epdg/a/...`, `/api/v1/epdg/b/...`: `GET status`, `GET`/`PUT settings/{epdg,aaa}`, `PUT settings` (site file), `POST settings/apply` then `/confirm` within 120 s, `GET services`, `POST services/{name}/start|stop|enable|disable|restart`, `GET logs`, `POST backups/full`, `GET ha`, `POST ha/reseed|rekey|leave`. The pair: `POST /cluster/pairs/epdg/bootstrap`; its upgrade: `POST /epdg/upgrade` |
| The Wi-Fi gateway | `/api/v1/agw/a/api/v1/...`, `/api/v1/agw/b/api/v1/...` (node UI + API: status, settings, services, logs, `ha`). The pair: `POST /cluster/pairs/agw/bootstrap`; the core link: `POST /api/v1/agw/core-twag`; its upgrade per node: `POST /api/v1/agw/{node}/api/v1/upgrade` (`agw.md`) |
| EasyManager's own network and pair | `GET /system/network`, `POST /system/network/apply` then `/confirm` within 120 s; `GET /ha/status`, `POST /ha/switchover` |
| Alerts | `GET /cluster/alerts` |
| Release a product | `DELETE /cluster/own/{product}` (the product keeps every setting) |

### Configure any product through EasyManager (after the hand-over)

An owned product refuses writes from its own tokens, so after the hand-over every product call goes through
EasyManager's **API forwarder** (EasyManager guide `docs/guides/api-forwarder.md`):

```text
https://<EM>:8443/api/v1/products/{core|ims|dns}[-a|-b]/api/v1/<the product's own API path>
```

- It takes an **EasyManager** service-account token (the one from section 1; or make a narrower one:
  `POST /service-accounts` then `POST /service-accounts/{id}/tokens` on EasyManager). Reads need `cluster.read`, writes
  `cluster.control` or `products.write`; reads of backups, secrets, service accounts, users and tokens count as writes.
- `-a` or `-b` names a node; without it the pair's active node is used. The path is the product's own: what you called on
  the product before the hand-over, the same path now, behind the prefix above (the leading `api/v1/` is optional).
- EasyManager calls the product with its owner token and audits every write as `product.call`. Product answers pass on
  with their status and body; a rotated or released owner token shows as `502 cluster.product_token`, a product it
  does not own as `409 cluster.product_not_owned`. The product's owner endpoints (`/owner...`) and anything outside its
  `/api/v1` are refused (`404 cluster.product_path`). Bodies stream, so full backups and uploads work.
- With `scripts/easyapi.sh`, the base URL is the forwarder prefix, the path is the product's:
  `scripts/easyapi.sh call POST https://<EM>:8443/api/v1/products/core/api/v1 /subscribers body.json` (with
  `EASY_TOKEN_FILE=~/.easy5gcore/em.token`). A job a product returns is followed the same way:
  `scripts/easyapi.sh job https://<EM>:8443/api/v1/products/core/api/v1 <id>`.
- The ePDG and the Wi-Fi gateway keep their own forwarders: `/api/v1/epdg/{a|b}/...` and `/api/v1/agw/{a|b}/...`.
- Before the hand-over, call the products directly as in `core.md`, `dns.md` and `ims.md`: it is the order the skill
  deploys in. After it, the same calls go through the forwarder. Nothing needs the product's own token any more.

Still not an API through EasyManager: upgrades of the core, EasyIMS, EasyDNS and EasyManager (guest agent: `operate.md`; the ePDG has one) and first installs (guest agent; claim at birth removes the owner-code step).
Say so to the user when they ask for one of these.

## 4. P4 (not built): what changes when it ships

The skill will create only the EasyManager VM(s), then call EasyManager's deploy API with the provider, the address
plan and the cluster plan; EasyManager creates the VMs, installs each product without SSH (cloud-init seed, tarballs
served by EasyManager), claims each product right after its first setup and does every later step with the owner
token. Until then use the sequence above. Read EasyManager's `api/openapi.json` before using any new endpoint; never
invent one.
