# EasyDNS pair (adopted by the core, then owned by EasyManager)

EasyDNS replaces the core's own BIND as the stack's DNS. Two servers form an active/standby pair, ns1 (node A)
and ns2 (node B). Both always answer on their own loopback; the active node holds the floating authoritative and
recursive /32s. The core claims both servers with owner codes and forms the pair: you do not pair them by hand.
With EasyManager, the core's ownership is transferred to EasyManager at the hand-over (section 7) and the core stays as
EasyManager's delegate, feeding the records. Without EasyManager the core stays the owner.
Sources: EasyDNS `docs/guides/ha-installation.md`, `easyopen5gs-ownership.md`, the core's `/easydns/*` API.

## 1. Install both servers

Hostnames `ns1` and `ns2`. Build the tarball from `main` with `make dist` (there is no release;
`easydns-<version>-linux-amd64.tar.gz`). The same tarball goes to both nodes; install it through the guest agent
(`vms.md`, "Running a command in a VM").

```sh
tar -xzf easydns-*-linux-amd64.tar.gz && cd easydns-*-linux-amd64
sudo ./install.sh --yes --listen <this node's MGMT address>
```

It prints a setup token (`/var/lib/easydns/setup-token`). Create the first administrator on each node
(`scripts/easyapi.sh setup https://<mgmt>:8443/api/v1 admin <token file>`), then the API token.
Do not configure the network, OSPF or the dummies by hand: the core pushes the network (it applies it with
confirm-or-revert and confirms it itself). The transit NIC only has to exist, with the same name on both nodes.

**Unattended.** `sudo ./install.sh --yes --answers /etc/easycore/answers.json` (keys: `listen`, `port`, `hostname`,
`timezone`, `setup_token_sha256`, `owner_preseed`, `release`; flags win). With EasyManager the setup-token hash and the
owner preseed come from `POST /cluster/preseeds` (`{"product":"dns","address":"<mgmt>"}`) and EasyManager claims the node
itself, so section 2's local owner code is not needed. Break-glass: `easydnsctl owner code --json` through the guest
agent. Source: EasyDNS `docs/guides/unattended-install.md`.

## 2. An owner code on each node

`POST /owner/code` on each node (permission `users.manage`; body `{"address": "<mgmt address>"}` only when you reached the
node through a loopback). The answer has `code` (`edns-owner1:...`) and `info`. The code names the node's
management address, port and certificate fingerprint plus a one-time secret: valid 1 hour, one use, burnt after
5 wrong attempts; a new code replaces the open one. Keep both codes in mode-600 files and do not print them.
(The first-sign-in page offers "Managed by EasyOpen5GS" and shows the code; the API call is equivalent.)
409 `owner.already_owned` means a core already owns the node.

Do step 3 within the hour.

## 3. Adopt: one call on the core

The core pair must exist first (`core.md`): for a core pair the claim runs from the active core node with both
core nodes as callers.

```sh
POST /easydns/codes/inspect     {"a":"<code A>","b":"<code B>"}      # parsed only: shows what the codes name
POST /easydns/adopt             {"codes":{"a":"<code A>","b":"<code B>"}}
```

(The core's own UI: IMS & Voice, "Pair with EasyDNS", boxes "EasyDNS A" and "EasyDNS B".) It starts a job. The
codes are never stored or logged. The run, in order: claims each node; reads their networks; with the addresses
confirmed, gives node A its L3 network (transit interface, OSPF area 0 priority 0, the node loopback on
`dummy-loopback` announced into OSPF, the floating authoritative and recursive /32s on their dummies); forms the
EasyDNS HA pair; registers the core as an EasyDNS source; sets the DNS plan's listeners, name servers and recursion;
deploys and verifies on both nodes.

Without every address the run stops after the claim with `state: needs_input`. Then:
`GET /easydns` shows `addresses` (what the run read) and `missing`; confirm them against the plan and send all of them:

```json
POST /easydns/retry {"addresses":{"zone":"<as proposed by GET /easydns>","upstream_rid":"<router id>",
  "auth":"<EasyDNS authoritative /32>","recursive":"<EasyDNS recursive /32>",
  "nodes":[{"node":"a","management":"..","transit_interface":"<nic>","transit":"..","loopback":"<ns1 /32>","link":"<A ha0>"},
           {"node":"b","management":"..","transit_interface":"<nic>","transit":"..","loopback":"<ns2 /32>","link":"<B ha0>"}]}}
```

`zone` is the zone the pair's name servers (ns1, ns2) are named in: the core's first zone, normally the EPC realm
(`mnc001.mcc001.3gppnetwork.org` for PLMN 001/01). `GET /easydns` proposes it (`EasyDNSPrefill.zone`); keep it.
Follow with `scripts/easyapi.sh job $U <job_id>` (the answer of `/easydns/adopt` or `GET /easydns` has `job_id`).
`easydns.exists` (409) means the core already owns servers. `easydns.busy` and `last_error` (for example
`easydns.code_needed`: give a fresh code for that node with `retry` and `codes`) tell what to do.
While a core owns the nodes, the HA, network and appliance pages on EasyDNS are read-only: change them in the core.

Done when `GET /easydns` shows `state: done`, `adopted: true`, `pair` healthy, `source` linked, `verify` ok.

## 4. Handover from the core's BIND

`GET /easydns/handover` previews it (read-only): the DNS mode the core plan moves to, the name servers, what changes
(resolver drop-in, each data network's UE DNS, the SMF's DNS slots, the DNS /32 EasyDNS takes over, the core
nodes' BIND becoming a forward-only cache), the lookups it will run. Show the user, then
`POST /easydns/handover/apply {"confirm": true}` (a job with automatic rollback;
`POST /easydns/handover/rollback` undoes it). On L3 the phones keep their DNS address: the core's DNS /32
(plan row S+9) is withdrawn from the core in OSPF and EasyDNS takes it over as its floating address, so the SMF's file
does not change and nothing restarts. The core pair must be healthy and the EasyDNS deploy verified on both nodes.

## 5. BGP to EasyDNS

The adoption sets the core's `dns.bgp` neighbours (the EasyDNS node loopbacks, ns1 and ns2) and EasyDNS's own BGP:
each core node peers with each EasyDNS node, loopback to loopback, multihop 2, BFD; the core announces the UE pools
and accepts nothing. `GET /easydns/bgp` shows the sessions; there should be 4 (HA core and HA DNS). EasyDNS's AS number
is set by the adoption: EasyDNS keeps its own AS if its network already runs BGP, otherwise it gets the default
65020. Read it from `GET /easydns/bgp` (`easydns.core.peers[].asn`).

## 6. Checks

- `GET /ha/role` on each EasyDNS node (no sign-in): one `active`, one `standby`.
- `dig +short @<ns1 loopback> <a core name>` and `@<ns2 loopback>`, `@<auth floating>`, `@<recursive floating>`:
  all answer, and the SOA serial matches between ns1 and ns2. A core name, for example
  `smf.5gc.mnc<MNC>.mcc<MCC>.3gppnetwork.org`, answers with the SMF's address.
- `GET /dns/status` on the active EasyDNS node: `deployed: true`, `pending: false`.
- `POST /ha/cluster/switchover {"pair":"dns","node":"b"}` from the core, then back, once, on a fresh cluster, before
  the hand-over to EasyManager (afterwards the core no longer switches EasyDNS). The node addresses keep answering;
  the floating addresses go quiet for about 20 seconds.

## 7. Hand-over to EasyManager (transfer)

After the core, EasyIMS and the core's adoption of EasyDNS are done and the core itself is owned by EasyManager:

1. EasyManager `POST /api/v1/cluster/own/dns/transfer`: the core asks EasyDNS for a one-use transfer code (it never
   leaves EasyManager) and EasyManager answers with the EasyDNS node's certificate fingerprint.
2. Check the fingerprint against EasyDNS's own (`GET /system/tls` on the active EasyDNS node), then
   `POST /api/v1/cluster/own {"product":"dns","fingerprint":"<sha256>"}`.
3. Check: EasyManager `GET /cluster` shows `dns` `owned`; EasyDNS's owner is EasyManager and the core is listed as its
   `core-delegate` (it can still feed records and run the handover, nothing else).

Make Active of an EasyDNS pair owned by EasyManager: from EasyDNS's own High Availability page in EasyManager's
console. The core refuses it (`EasyDNS Managed By EasyManager`) and EasyManager has no call for it yet [GAP].

## 8. Day two

EasyDNS upgrade, backup/restore and configuration changes are in `operate.md` (product `dns`; through
`easymanager-mode.md` once EasyManager owns EasyDNS). A switchover is the one-time test in section 6 before the
hand-over; afterwards use EasyManager's console. Checks in `verification.md`.
