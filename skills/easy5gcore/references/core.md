# Core pair (EasyOpen5GS)

The core builds the NFs from EasyCore-gOpen5GS, adopts and feeds the EasyDNS pair, and reads every pair's state.
Deploy it first after EasyManager. Without EasyManager it is the hub (it owns EasyDNS and switches every pair); with
EasyManager, EasyManager claims it last (`easymanager-mode.md`), so finish every core setting before the hand-over. Source: EasyOpen5GS `docs/guides/*` and `api/openapi.json`.
API base: `https://<mgmt>:8443/api/v1`. Use `scripts/easyapi.sh` for every call.

## 1. Install (both nodes)

Build the tarball from `main` with `make dist` on the operator's machine (Go 1.27+, Node 22+). The `v0.1.0`
release predates the HA pairs, EasyDNS and ownership: do not use it. Each VM fetches the tarball over HTTP and checks
its SHA-256, through the guest agent (`vms.md`, "Running a command in a VM"):

```sh
echo "<sha256>  easyopen5gs-<version>-linux-amd64.tar.gz" | sha256sum -c      # must say OK; else stop
tar -xzf easyopen5gs-<version>-linux-amd64.tar.gz && cd easyopen5gs-<version>-linux-amd64
./install.sh --yes --listen <this node's MGMT address>
```

It builds Open5GS on the host (long; the NFs stay stopped until the core is deployed), installs MongoDB, MariaDB,
chrony, nftables, FRR, monitoring, the API and agent, and prints the web URL and a one-time setup token
(file `/var/lib/easyopen5gs/setup-token`; never print it in logs). Log: `/var/log/easyopen5gs-install.log`.
Run both installs in parallel. Check: `GET /setup/status` answers `needs_setup: true`.

**Unattended (answer file, from the cloud-init seed).** `./install.sh --yes --answers /etc/easycore/answers.json` reads a
JSON file instead of flags (flags win): `listen`, `port`, `hostname`, `timezone`, `setup_token_sha256` (the SHA-256 of a
setup token the skill keeps: the node stores only the hash, so `setup` below works with the clear token and nothing
readable is left on the node), `owner_preseed` (claim at birth, below) and `release {path, sha256}`. A bad file stops the
install before anything changes. With EasyManager the whole file comes from `POST /cluster/preseeds`
(`{"product":"core","address":"<mgmt>"}`): put its `answers.setup_token_sha256` and `answers.owner_preseed` in the file.
Source: EasyOpen5GS `docs/guides/unattended-install.md`.

## 2. First administrator and API token (both nodes)

```sh
EASY_INSECURE=1 EASY_SETUP_TOKEN=... EASY_PASSWORD=... \
  scripts/easyapi.sh setup https://<mgmt>:8443/api/v1 admin ~/.easy5gcore/core-a.token
```

The password needs 12 or more characters. The token file is mode 600; use `EASY_TOKEN_FILE=...` afterwards.
Trust the appliance CA (`GET /system/tls/ca.pem`, save it, set `EASY_CACERT`) instead of `-k` after this.
Check: `GET /auth/me`; `GET /setup/status` says `needs_setup: false`.
Node B only needs this much now (an admin to make a join code); its own core plan is replicated from A.

**Claim at birth.** A node installed with `owner_preseed` needs no owner code: once it answers, EasyManager claims it
(`POST /cluster/own {"product":"core","via":"preseed"}`, or its poller does within seconds), pinning the certificate
fingerprint the node's authenticated hello reply carries. The first administrator can be created before or after:
`POST /setup/admin` with the clear setup token. Break-glass (no preseed, an adopted node): `easyopen5gsctl owner code --json`
through the guest agent returns `{code, address, fingerprint, expires}`; claim with it as any owner code.

## 3. Core plan on node A

Never invent fields. `GET /core/site` returns `{site, defaults, applied, deployed, problems}`; edit a copy of
`site`. Reference shape (from the verified deploy; confirm every name against your `GET /core/site` answer):

- `core_type: "both"`; `identity`: mcc, mnc, `tacs:[1]`, network_full/short, mme_gid/code, amf_region/set/pointer,
  `slices`.
- `network`: `{"mode":"l3","nat_interface":"eth0","l3":{"transit_interface":"<nic>","transit_address":"<core A transit>/24",
  "area":"0.0.0.0","block":"<core /24 or a covering block>","nf_addresses":{"mme":"<S>",...,"bsf":"<S+16>"},
  "dns_address":"<S+9>","ospf_priority":0,"hello":10,"dead":40,"mtu_ignore":false,"auth":"none","source_nf":"scp"}}`.
  `block` must contain every /32, the DNS /32 and the optional `ntp_address`. Send `nf_addresses` explicitly;
  do not press "Re-assign" or call `POST /core/allocate` without `keep` (they fill from the block's start).
- `dnns`: `[{"name","subnet","gateway","dns":["<DNS /32>"],"mtu":1380,"nat":bool,"announce":true,"purpose":""|"ims"|"ut"}]`.
- `bgp`: `{"asn":65030,"neighbors":[]}` (65030 is the product default) first. The EasyIMS neighbour goes in `ims.bgp` (`links.md`).
- `ims`: `{"enabled":true,"dnn":"ims","pcscf":["<P-CSCF /32>"],"pcscf_identity":"pcscf.ims.mnc<MNC>.mcc<MCC>.3gppnetwork.org",
  "pcscf_address":"<IMS Rx/N5 /32>","pcscf_port":3871,"n5":true,"xcap":true,"sms_over_ims":"sip:smsc.ims.mnc<MNC>.mcc<MCC>.3gppnetwork.org:7090;transport=tcp",
  "aaa_peers":[{"identity":"aaa.epc.mnc<MNC>.mcc<MCC>.3gppnetwork.org","address":"<AAA /32>","port":3868}],
  "share_metrics":true,"sources":[every IMS and ePDG/AAA address that talks to the core],
  "networks":["<IMS /24s>","<ePDG /24s>"],"dns":"<IMS DNS /32>","epdg":"<ePDG /32>"}`. Leave `ims.bgp` off until the
  BGP loopback exists (step 5): a multihop neighbour needs an `update_source` that is an address of the host.
- `dns`: `{"clients":[Wi-Fi, MGMT, transit and product CIDRs],"records":[{"name":"wo.vzwwo.com","address":"<ePDG /32>"}]}`.
  After the EasyDNS handover EasyDNS answers; keep this for the handover.
- `upf`: native with workers and `cpu_affinity` when the VM has the CPUs, else `{"backend":"socket"}`.
- Keep `suci.keys` as returned (do not null it).

```
PUT  /core/site      body = the full site         saves the draft; read "problems"
POST /core/preview   {}                           files, units, network risks, "problems", "expect"
```

`problems` must have no `severity:"error"`. Show the preview's network risks and the addresses to the user.

## 4. Deploy (a job with a network transaction)

```sh
scripts/easyapi.sh call POST $U /core/preview - <<< '{}' > preview.json
# body: {"expect": <preview.expect>, "acknowledge_risks": [<every network risk id>]}   (the user saw the risks in the plan)
scripts/easyapi.sh call POST $U /core/deploy body.json        # {"job_id": N}; 409 core.stale = re-preview
scripts/easyapi.sh confirm $U --reach <core A mgmt>:8443 &    # confirm the network change within the 180 s window
scripts/easyapi.sh job $U N
```

Start `confirm` before or right after the deploy: it waits for a pending transaction, checks the host still
answers, then confirms. If it times out the network reverts and the job fails: fix the cause and redeploy.
Never send `overwrite` unless the preview showed a conflicting hand edit and the user chose to replace it.
Checks: job succeeded; `GET /core/status` has `deployed: true`, NFs active; `ip -br a` shows the `dummy-*`
/32s; `GET /network/routing/status` shows OSPF Full with the router. Wait for the router's OSPF before moving on.

## 5. The BGP loopback (core side)

On the core's Network model: `GET /network`, add an interface `dummy-bgp` (kind dummy) with `<core A BGP loopback>/32`,
advertise it into OSPF (`routing.advertise` entry `{"kind":"service-address","interface":"dummy-bgp","prefix":"<ip>/32","via":["ospf"]}`),
then `POST /network/preview` (the model), `POST /network/apply {"model":...,"acknowledge":true,"timeout_sec":180}`,
confirm the transaction. Copy field names from your `GET /network` answer. Admin-owned interfaces survive core
deploys. Check `ip -br a show dummy-bgp` and that the router (or `GET /network/routing/ospf/routes`) shows it.
The plan from `plan.py` shows that address as `bgp-loopback` (node a). Do this before node B pairs, because
`adopt` reads the loopback you give it.

## 6. Pair node B (the core pair)

Needs: L3 plan deployed on node A; node B freshly installed with the same interface names and version; the nodes
reach each other on transit (WireGuard UDP 51844) and management (heartbeat UDP 7843, web UI port 8443).
Upstream router ID = the router's OSPF router ID (its address on the transit).

1. Node B, as admin: `POST /ha/pairing/offer` (no body). Returns the one-time `code` (15 minutes, once),
   `fingerprint`, `wireguard_public_key`, `hostname`, `management`. Keep it in a mode-600 file.
2. Node A: `POST /ha/pairing/session`:
   ```json
   {"mode":"pair","peer_address":"<node B mgmt>","fingerprint":"<from the offer>","code":"<from the offer>",
    "upstream_rid":"<router id>",
    "own": {"management":"..","transit":"..","loopback":"<A BGP loopback>","link":"<A ha0>"},
    "peer":{"management":"..","transit":"..","loopback":"<B BGP loopback>","link":"<B ha0>"}}
   ```
   The answer is the checked session (`phase: checked`, `checks[]`, `plan`). Nothing changed yet. Show the plan
   and any failed check; a failed non-warning check blocks the next step.
3. Node A: `POST /ha/pairing/session/confirm` (no body). Node A keeps serving. `GET /ha/pairing` shows
   `session.phase` (`done` or `failed`; `POST /ha/pairing/session/retry` continues from the failed stage).
   Node B's web UI restarts into the standby page. A network change with risks waits for Keep: confirm it.
4. Check: `GET /ha/role` (no sign-in) says `active` on A and `standby` on B; `GET /ha/status` on A shows paired and
   the peer as standby; `GET /ha/cluster` has the core pair `state: ok`.
   Afterwards the standby serves no signed-in API (503); always use the active node.

`HA node-unique /32s` (loopback and ha0) come from each node's own /24 (`address-plan.md`). The pair refuses an L2
plan and a floating /32 announced over BGP.

CLI alternative, only when the API path cannot be used (root, through the guest agent; every command takes `--dry-run`, safe to rerun): `easyopen5gs-agent ha keygen` (B),
`ha adopt ...` (A), `ha bundle --out FILE`, move it with `guest-exec --out` on A and `--stdin-file` on B, `ha join --bundle FILE` (B), `ha status`.
Delete every copy of the bundle afterwards.

## 7. After the pair

- Write the core API token of the active node into the environment (`EASY_CORE_TOKEN`) for `verify.sh`.
- `POST /core/restart-mobility {"reason":"..."}` is needed only after APN changes with phones attached: ask first.
- The core also owns EasyDNS (`dns.md`) and drives the cluster diagram (`GET /ha/cluster`, `/ha/diagram`), which
  includes the ePDG, EasyDNS and the optional Wi-Fi gateway; the gateway's pair is set on the core by EasyManager
  (`PUT /ha/cluster/agw`), never by the core plan (`agw.md`, `links.md` section 4a).
- **Day two** — switchover, upgrade, backup/restore and configuration changes for the core are in `operate.md`
  (through `easymanager-mode.md` once EasyManager owns it); checks in `verification.md`.
