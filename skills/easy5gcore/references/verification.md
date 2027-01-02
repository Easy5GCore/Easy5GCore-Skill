# Verification

Run `scripts/verify.sh` first; it covers the API-visible checks. Then the router, radio and phone checks. Record
real results. Report PASS, FAIL and "not tested" separately; say which rows you could not run and why.

```sh
export EASY_MANAGER_TOKEN=... EASY_CORE_TOKEN=... EASY_IMS_TOKEN=... EASY_DNS_TOKEN=...   # from the token files; never print
scripts/verify.sh --insecure \
  --manager https://<EasyManager mgmt>:8443/api/v1 \
  --core-a https://<core A mgmt>:8443/api/v1 --core-b https://<core B mgmt>:8443/api/v1 \
  --ims-a https://<IMS A mgmt>:8443/api/v1  --ims-b https://<IMS B mgmt>:8443/api/v1 \
  --dns-a https://<DNS A mgmt>:8443/api/v1  --dns-b https://<DNS B mgmt>:8443/api/v1 \
  --epdg-a http://<ePDG A mgmt>:7846 --epdg-b http://<ePDG B mgmt>:7846 --epdg-api http://<floating ePDG>:8080 \
  --lookup smf.5gc.mnc001.mcc001.3gppnetwork.org@<EasyDNS recursive /32>
```

Run it twice: before the hand-over without `--manager` (every product check), and after it with `--manager`. The
single-node managed cluster: give only the `-a` URLs and add `--single` (it turns the two known single-ePDG gaps
into WARN).

Only the active node of a product serves the signed-in API (a standby answers 503 `ha.standby`); `/ha/role` needs
no sign-in. The script uses the first URL you give per product for signed-in calls: give the active node first
(`GET /ha/role` tells which is active).

## Checks by layer

| # | Layer | Check | Expected |
|---|---|---|---|
| 1 | Router | OSPF neighbours | 9 Full with one EasyManager, 10 with a pair (5 for the single-node managed cluster); every plan /32 learned; the standby's floating /32s absent |
| 2 | Each pair | `GET /ha/role` on both nodes | one `active`, one `standby`; `peer_lost: false` |
| 3 | Cluster | core `GET /ha/cluster` | every pair `state: ok`; `bgp[]` has 4 core to IMS and 4 core to DNS sessions (1 and 1 single), all `Established` |
| 4 | Core | `GET /core/status` | `deployed: true`, every enabled NF `active`; `ospf` neighbour Full |
| 5 | Core | `GET /network/routing/status` | OSPF Full, BFD up where on |
| 6 | DNS | core `GET /easydns` | `adopted: true`, `state: done`; `GET /dns/status` `deployed: true`, `pending: false` on the active EasyDNS node |
| 7 | DNS | `dig` ns1, ns2, floating auth, floating recursive | all answer; the SOA serial of ns1 and ns2 matches; a core name answers with the NF /32 |
| 8 | IMS | `GET /ims/health` | `deployed: true`; `POST /packet-core/checks` `status: "Ready"` (not "Ready, QoS degraded") |
| 9 | IMS | `GET /packet-core/status` | radios, UEs and sessions from the core's metrics (needs `share_metrics`) |
| 10 | ePDG | `curl http://<mgmt>:7846/ha/role` both nodes; `curl http://<floating>:8080/api/v1/status` | healthy, eligible; one active; API answers |
| 11 | ePDG | core `GET /core/status` `diameter` | the AAA peers connected: S6b from the SMF, SWx from the HSS |
| 12 | Switchover | `POST /ha/cluster/switchover` for each pair, once, on a fresh cluster with no phones, before the hand-over, then back | roles swap; addresses, BGP and DNS follow; `switch.available` was true first |
| 13 | NTP (if planned) | from a RAN-side host `chronyc -h <ntp /32> tracking` or `sntp <ntp /32>` | answers |
| 8a | IMS | `GET /ims/mmtel` on EasyManager (`GET /system/mmtel` per node without it); `GET http://<Ut address>/xcap-caps/global/index` | both nodes `installed` with the same tag, commit and schema; the active node `running`, the standby stopped; the Ut address answers (an XCAP reply, not a refusal) |
| 14 | EasyManager | `GET /cluster` on EasyManager (`verify.sh --manager`) | `adopted: true`; `live.ok: true`; `ownership[]` `owned` with `record_ok: true` for core, ims, dns, epdg (and agw if the Wi-Fi gateway is deployed; a single ePDG: `partly_owned`, a known gap); an EasyManager pair: `manager.nodes` one active, one standby |
| 15 | EasyManager | `GET /system/network` on EasyManager | OSPF Full; its service /32 announced |
| 16 | EasyManager | `POST /cluster/switchover` once per pair (core, ims, epdg) after the hand-over, then back | roles swap, as row 12 |

If the optional **Wi-Fi gateway** (`agw.md`) is deployed, add 2 to the OSPF neighbour counts (row 1), check its
`/ha/role` on both nodes (`product: "agw"`, row 2), confirm the core shows the gateway pair in `GET /ha/cluster`
(set by EasyManager, not the core plan), see `agw` owned in EasyManager's `GET /cluster` (row 14), and include it in
the switchover rows (`POST /cluster/switchover {"pair":"agw",...}`). [GAP] `verify.sh` has no `--agw` flag yet; check
the gateway by hand.

## Radio and phone checks (the user's gear; say "not tested" if absent)

| # | Check | Expected |
|---|---|---|
| R1 | Core `GET /core/ran` | the eNB (S1) and gNB (NG) with the expected addresses; `ues[]` after attach with their sessions and addresses from the right pools |
| R2 | EasyIMS `GET /subscribers/{imsi}/registration` with the phone on VoLTE | `available: true`, registered, contact present; `GET /ims/ue-access` counts lte/nr |
| R3 | A call between two phones by MSISDN | two-way audio over 10 seconds; `*998` echo test; EasyIMS call records or the SIP trace show INVITE and 200; on LTE the Rx AAR and a dedicated bearer (QCI 1); on NR N5 rows |
| R4 | VoWiFi: phone on Wi-Fi, Wi-Fi calling on | the ePDG API or log shows an IKE_SA and CHILD_SA (EAP-AKA); `ip xfrm state` shows SAs on the floating ePDG /32; ESP counters in both directions |
| R5 | The ims PDN through the ePDG | the core's SMF shows an S2b session for APN `ims`; the phone gets an address from the ims pool (`GET /core/ue-lookup`); the P-CSCF address is delivered in APCO |
| R6 | IMS registration over Wi-Fi | EasyIMS `GET /ims/ue-access`: the UE counted under `wifi` and `wrong_apn` empty; a Wi-Fi call is recorded as Wi-Fi |

## What each failure usually is

See `troubleshooting.md`. Common first suspects: OSPF not Full (MTU, VLAN, router), a loopback not in OSPF (BGP
stays Active), an unconfirmed network transaction (a deploy reverted), a pair with different interface names or
versions, a standby shown `Image Missing` (ePDG, wait for the image sync).
