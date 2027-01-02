# EasyIMS pair

IMS (Kamailio P-/I-/S-CSCF, pyHSS, rtpengine, IMS DNS, SMSC, MMSC, MMTel/Ut, Asterisk PSTN gateway). It is
installed on both nodes, deployed on node A, then node B pairs. Sources: EasyIMS `docs/guides/installation.md`,
`high-availability.md`, `open5gs-integration.md`, `wifi-calling.md`, `api/openapi.json`.

EasyIMS never changes the core. Everything the core needs is set in the core plan (`core.md`, `links.md`). The
"Packet core" page of EasyIMS lists the requirements as numbered items and wins over any guide when they disagree.

## 1. Install both nodes

Tarball `easyims-<version>-linux-amd64.tar.gz` built from `main` with `make dist` (the `v0.1.0` release is too old),
fetched by each VM and checked by SHA-256, installed through the guest agent (`vms.md`).

```sh
tar -xzf easyims-*-linux-amd64.tar.gz && cd easyims-*-linux-amd64
sudo ./install.sh --yes --listen <this node's MGMT address>
```

Kamailio 6.0 (P-CSCF modules are built from source on the host, a few minutes), rtpengine, BIND, Asterisk 22,
MariaDB, Redis, FRR (stopped), pyHSS, SMSC, MMSC, monitoring. IMS services stay stopped until the IMS is deployed.
The MMTel server (`easyims-mmtel`) comes from the public repo github.com/Easy5GCore/EasyCore-MMTel: the installer builds
the tag EasyIMS pins (`packaging/mmtel/source.env`) on the node, so the node needs egress to github.com, go.dev and
proxy.golang.org. Without it, and in a release install (`--offline`), it uses the build bundled in the release. In a pair
the build is on both nodes and the service runs on the active node only. Upgrade it alone: `operate.md` (Upgrade).
Log `/var/log/easyims-install.log`; setup token in `/var/lib/easyims/setup-token`. Then
`scripts/easyapi.sh setup https://<mgmt>:8443/api/v1 admin <token file>`. Node B needs the same.

**Unattended.** `sudo ./install.sh --yes --answers /etc/easycore/answers.json` (keys: `listen`, `port`, `hostname`,
`timezone`, `setup_token_sha256`, `owner_preseed`, `release`, `observability`; flags win). With EasyManager the file's
setup-token hash and owner preseed come from `POST /cluster/preseeds` (`{"product":"ims","address":"<mgmt>"}`); EasyManager
then claims the node by itself (`via:"preseed"`). Break-glass: `easyimsctl owner code --json` through the guest agent.
Source: EasyIMS `docs/guides/unattended-install.md`.

## 2. Network and routing on node A (L3)

Use the product's Network model: `GET /network`, edit, `POST /network/preview`, `POST /network/apply`
(`{"model":..,"acknowledge":true,"timeout_sec":180}`), `scripts/easyapi.sh confirm`.

- The transit NIC gets `<IMS A transit>/24` (MTU as the VLAN). A dummy `svc0` holds the six floating /32s
  (S to S+5). A dummy `dummy-bgp` holds the BGP loopback (S+6), advertised into OSPF.
  `POST /ims/addressing/host-plan {"addresses":[...]}` derives the dummy, addresses and announcements for an L3
  plan (it saves and applies nothing). Send explicit addresses.
- `routing.ospf`: area `0.0.0.0`, `transits:[{interface:<transit>, ospf:{area:"0.0.0.0", network:"broadcast", priority:0, hello:10, dead:40, auth:"none"}}]`;
  `routing.advertise`: every service /32 and the loopback (`via:["ospf"]`); `routing.import`: all with the guard on
  (`preset:"all"`, `reject_ue_pools:true`, so OSPF never installs UE pools).
- `routing.bgp`: `{"asn":65010,"neighbors":[...]}`. In HA each IMS node peers from its own loopback with each core
  node, so list **both core loopbacks** (A and B), each `remote_asn:65030`, `bfd:true`, `multihop:2`,
  `update_source:<IMS loopback>`, `import:{"preset":"ue-pools"}`. The core's own loopbacks must be in OSPF first.
- One route per UE pool (`routes[]`: `purpose:"ue_pool"`, `destination:<pool>`, `source:"learned-with-fallback"`)
  with the fallback through the core's floating UPF address and "Resolve the gateway through routing" on, so it
  follows the active core node. `GET /packet-core/pool-routes` and `/packet-core/core-routing` propose them.
  The switch is the route's `recursive: true` (UE pool fallbacks only: the gateway is reached through a learned
  route, the core's floating UPF /32, so FRR holds the fallback and it follows the active core node).
- Firewall: `firewall.ue_pools` = the pools, `firewall.core_peers` = the core's /32s.
- The session cannot come up before both loopbacks are in OSPF on both sides.

## 3. IMS site and deploy (node A)

1. `GET /ims/site` -> `{site, effective, prerequisites, problems, ...}`. Edit `site`: PLMN `mcc`/`mnc`; domain names
   derived from the PLMN; `pcscf.ip` = P-CSCF /32; `pcscf.core_ip` = the Rx/N5 /32; `rx.peer_ip`/`rx.peer_fqdn`/
   `rx.realm`/`rx.port 3871` = the core's PCRF /32 (`pcrf.epc...`); `n5.scp_ip` = the SCP /32 (port 7777);
   `media.ip`, `mmtel.ip`/Ut, `pstn.ip`/`media_ip`; `dns.mode` BIND with `dns.serve_ips` including the IMS DNS /32
   (the core forwards the IMS zone there); `wifi.qos`. Check names with `POST /ims/site/names`.
2. `PUT /ims/site`, `POST /ims/site/preview` (diff), `POST /ims/deploy` with the site body; poll the job
   (`scripts/easyapi.sh job`). Check `GET /ims/health`: `deployed: true`.
3. `PUT /packet-core/profile {"core":"open5gs","version":"2.8","volte":true,"vonr":true,"vowifi":true,"epdg":"vectorcore","acks":[...]}`
   `GET /packet-core` lists the manual items to confirm (MME/AMF advertise IMS voice, RAN QCI 1 / 5QI 1, SIM
   keys match, UE VoLTE on with the ims APN). Add to `acks` only what the user confirmed.
4. Wi-Fi: `PUT /wifi {"qos":"cellular","epdg_probe":{"enabled":true,"address":"<ePDG /32>","resolver":"<EasyDNS recursive /32>"}}`
   then `POST /wifi/deploy`.
5. `POST /packet-core/checks` -> `status: "Ready"` (not "Ready, QoS degraded") once the core side is done.

## 4. Pair node B

Requirements: L3 plan deployed; node B freshly installed with the same interface names and version; the
four addresses per node (management, transit, loopback /32, pair link /32) and the upstream router ID. The same
pairing flow as the core (`core.md` section 6): on B `POST /ha/pairing/offer`; on A `POST /ha/pairing/session`
(`mode: "pair"`, `peer_address`, `fingerprint`, `code`, `upstream_rid`, `own`, `peer`), review the checked plan,
`POST /ha/pairing/session/confirm`, follow `GET /ha/pairing`. The adopt refuses an L2 plan and a floating /32
announced over BGP. After the join, `GET /ha/role` says `active` / `standby`.
CLI alternative: `easyims-agent ha keygen|adopt|bundle|join|status` (as root, `--dry-run` first).
What does not move on a failover: the BGP sessions (both IMS nodes keep theirs up in both roles).

## 5. Node B's BGP

After the join, IMS node B must peer from its own loopback with both core nodes, and the core needs IMS B's
loopback as a neighbour (`links.md`). Check that `GET /ha/cluster` on the core shows 4 IMS sessions Established.

## 6. Core link for subscribers

On the core: `POST /link/pairing-codes {"peer_kind":"easyims"}` returns an `eo5glink://...` text (code shown once).
On EasyIMS: `POST /packet-core/link/pair {"pairing_link":"<text>"}`. The link only syncs subscribers; no IMS settings
are sent, so the core's IMS section stays editable. The link follows the active core node. Details in `links.md`.

## 7. Later features (not part of the cluster deploy)

PSTN trunks and routing rules, voicemail, MMS, SMS sending, charging (Ro to an external OCS), call records, test
phone, backups and scheduled backups are EasyIMS's own pages and guides (`docs/guides/`); configure them only when asked.

## 8. Day two

Switchover, an EasyIMS or MMTel-server upgrade, backup/restore and configuration changes are in `operate.md`
(through `easymanager-mode.md` once EasyManager owns EasyIMS); checks in `verification.md`.
