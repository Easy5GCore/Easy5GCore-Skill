# Links between the pairs

## 1. Core to EasyIMS: BGP, loopback to loopback

Each core node peers with each EasyIMS node (4 sessions in HA): eBGP multihop 2, BFD, each side's own loopback as
the update source. The core announces only the DNN pools marked `announce:true`; it accepts nothing. EasyIMS
accepts only UE pools from the core (`import:{"preset":"ue-pools"}`). The loopbacks are the plan's `bgp-loopback`
rows. The session cannot come up before both loopbacks are in OSPF (each needs the other's /32).

Order:

1. Core A's `dummy-bgp` loopback is in OSPF (`core.md` section 5). EasyIMS A's loopback is in OSPF (`ims.md`).
2. Core plan: set `bgp.asn` and `ims.bgp` = `{"address":"<IMS A loopback>","remote_asn":65010,"bfd":true,"multihop":2,"update_source":"<core A loopback>"}`.
   `PUT /core/site`, preview, deploy (a core deploy: read the preview's impact and risks to the user first).
3. EasyIMS: neighbours = the core loopbacks, `remote_asn:65030`, multihop 2, `update_source` = its own loopback, BFD,
   import preset `ue-pools`.
4. After core B and IMS B exist: the core needs IMS B's loopback as a second neighbour, and each IMS node needs
   core B's loopback.
   The core plan's `ims.bgp` holds IMS node A's neighbour. IMS node B goes in the core's **network** model, not the
   plan: `GET /network`, add to `model.routing.bgp.neighbors[]`
   `{"address":"<IMS B loopback>","remote_asn":65010,"description":"EasyIMS B loopback: UE pools only","bfd":true,
   "multihop":2,"update_source":"<core A BGP loopback>","import":{"preset":"none"}}`, then apply it with the network
   transaction (preview, apply, confirm within 180 s). The model is replicated; each core node renders it with its
   own addresses (high-availability guide: "every BGP update source ... is always the node's own"), so core B's
   sessions leave from core B's loopback with no extra setting. The EasyDNS adoption adds the EasyDNS nodes to the
   same list. Then check that `GET /ha/cluster` `.bgp` lists 4 IMS sessions and that each session's `from` node
   sources from its own loopback (`vtysh -c 'show bgp summary'` on each core node).
5. Check: `GET /ha/cluster` on the core: every `bgp[]` session `Established`, `prefixes_sent` = the announced pools on the
   active core node; EasyIMS `GET /network/routing/status`: neighbours Established, `accepted` = the pools; BFD up.

## 2. Core to EasyDNS

Done by `POST /easydns/adopt` (`dns.md`). Check `GET /easydns/bgp` shows 4 sessions in an HA cluster.

## 3. Core settings for IMS and VoWiFi (in the core plan)

Already in the plan's `ims` section (`core.md` section 3). Check they are there before the ePDG tests:

- `ims.aaa_peers` makes the HSS (SWx) and the SMF (S6b) connect to the ePDG's AAA (identity + floating AAA /32, port 3868).
  The core's Diameter peers connect **to** the AAA; the AAA listens.
- `ims.epdg` makes the core's DNS (EasyDNS after the handover) answer `epdg.epc.mnc<MNC>.mcc<MCC>.pub.3gppnetwork.org`
  with the floating ePDG /32. Carrier names such as `wo.vzwwo.com` go in `dns.records`.
- `ims.sources` and `ims.networks` include the ePDG and AAA addresses (the firewall).
- Core-side requirements for VoWiFi: the HSS answers SWx for EAP-AKA only; the `ims` APN is IPv4 only; the core build
  (EasyCore-gOpen5GS) accepts an LTE to Wi-Fi handover when `ims` is the phone's only PDN; the ePDG to UPF path MTU is
  at least 1536.
- Wi-Fi phones use the EasyDNS recursive /32 (or the core's DNS /32 after handover) as their DNS: set it in the
  Wi-Fi network's DHCP. This is the user's task; tell them.
- If a Diameter peer connected before OSPF converged it left from the MGMT address: restart that NF at a quiet moment.

## 4. The ePDG switchover key (once per ePDG pair)

With EasyManager the pairing job gives it to the core itself (`POST /cluster/pairs/epdg/bootstrap`, unless `no_core` was
sent), so there is nothing to do. To give it again (after a Rekey, or with `no_core`): `GET /api/v1/ha/switchover-key` on an
ePDG node (owner only, audited; through EasyManager `GET /api/v1/epdg/a/api/v1/ha/switchover-key`) returns `{key, key_id}`.
A secret: put it on the core without printing it:

```sh
KEY=$(scripts/easyapi.sh call GET $EM /epdg/a/api/v1/ha/switchover-key | jq -r .key)   # never echoed
jq -n --arg k "$KEY" '{key:$k}' > key.json
scripts/easyapi.sh call PUT $U /ha/cluster/epdg/switchover-key key.json
shred -u key.json; unset KEY
```

The core keeps it in its secret store (replicated to the standby) and shows only the key ID (`GET /ha/cluster/epdg`).
A new pair key makes a new switchover key. `GET /ha/cluster` then shows `switch.available` for the ePDG pair
(before, `ePDG Switchover Key Not Set`).

## 4a. The Wi-Fi gateway (EasyAGW) and the core

The gateway joins the cluster differently from the ePDG:

- **Cluster-diagram link only.** The core plan never names the gateway; EasyManager sets the core's gateway pair with
  the Wi-Fi Gateway **"Fix"** hook `POST /api/v1/agw/core-twag` (→ core `PUT /ha/cluster/agw {"nodes":[...]}`). Without
  it the core shows the gateway "not known" (`agw.md` section 2, `troubleshooting.md`).
- **No switchover key to the core.** Unlike the ePDG, the core is given no gateway switchover key: **EasyManager**
  switches the gateway pair (`POST /cluster/switchover {"pair":"agw",...}`).
- [GAP] Any further core-side wiring for the gateway (its GTP path to the core, AAA, DNS FQDN) was not confirmed this
  session — read `agw.md` and the gateway's `deploy/README.md` / `site.env.example`.

## 5. SUCI keys (core)

Do this first on a fresh core. The install makes keys 1 and 2; SIMs are personalised against specific keys and
package sample keys are refused. `GET /core/suci` lists them. For the user's own keys (read from their backup into
a mode-700 directory, never printed): for each id, `POST /core/suci/keys/{id}/retire {"acknowledge":true}`,
`DELETE /core/suci/keys/{id}`, then `POST /core/suci/keys/import {"id":N,"scheme":1|2,"label":"..","private_key":".."}`
(scheme 1 = profile A curve25519, 2 = profile B secp256r1). Import refuses ids in use and the last key the UDM
loads cannot be retired: order is retire and delete 1, import 1, retire and delete 2, import 2. Then preview and
deploy so the UDM loads them. Deleting keys is destructive: confirm with the user first. With no existing SIMs,
`POST /core/suci/keys` generates new keys. Never print a private key.

## 6. Subscribers

- **Core:** `POST /subscribers` (`imsi`, `k`, `opc` or `op`, `msisdn[]`, `slices[]` required, sessions, `amf`...; the default
  session and slice shape is `GET /subscribers/session-defaults`) or bulk `POST /subscribers/import` from the user's dump.
  Subscribers that use IMS need an `ims` session on the ims DNN. After APN changes restart MME and AMF
  (`POST /core/restart-mobility {"reason":"..."}`, a quiet moment).
- **EasyIMS:** only subscribers with an MSISDN. Pair EasyIMS with the core (`ims.md` section 6), then
  `GET /packet-core/link/subscribers/preview` (new, skipped, conflicts; no keys fetched) and
  `POST /packet-core/link/subscribers/import` (a job; keys go from the core to the HSS 100 at a time and are never
  logged). New subscribers get the IMS profile (ims APN, default iFC, MMTel). Check `GET /subscribers/{imsi}` on both.
  Manual alternative: `POST /subscribers` on EasyIMS with `{"imsi","msisdn","ki","opc"|"op","enabled":true}`.
- Keys are never in responses you log. The source of the SIM data is the user's; ask where it is.
