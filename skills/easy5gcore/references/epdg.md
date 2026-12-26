# ePDG pair (VoWiFi)

The ePDG has no web UI of its own: EasyManager's ePDG pages are its console, over the kit's management API
(`easycore-epdg-api`, HTTPS 8443 on the management address). The EasyCore-ePDG deploy kit (`deploy/`) does the whole host:
`network.sh` (L3 host network and FRR), `install.sh` (the stack: images, configs, certificates, the management API),
`pair.sh` (pair keys, the EasyCore-HA controller built at a pinned tag, the `ha0` pair link, the node identity) and
`backup.sh` / `install.sh --restore`. It runs the EasyCore-ePDG (a VectorCore ePDG fork) and vectorcore-aaa in Docker
containers with host networking; on a pair only the active node runs them, on the floating /32s. Sources: EasyManager
`docs/guides/deployment-workflows.md` (section 6, the top source of truth), EasyCore-ePDG `deploy/README.md` ("Host
network (L3)", "HA pair", "Pairing by API", "Management API"), EasyCore-HA `packaging/epdg/README.md`.

Do the core and EasyIMS first: the ePDG needs the core's SMF /32 and the core must already list the AAA
(`links.md`).

**Only the first install needs a shell.** No node runs before `install.sh`, so there is no API to call: run the kit's
`network.sh` and `install.sh` inside each VM through the guest agent (`scripts/proxmox.sh guest-exec --node <pve> --vmid
<id> -- ...`, `vms.md`), not over SSH; on bare metal that is SSH (**SSH: unavoidable today**). `install.sh` installs
`easycore-epdg-api`, and from then on everything is an API call: the claim, the pairing, the switchover key, the
settings, services, upgrades. Install each node **single** (no `--ha`, no `pair.sh`): EasyManager's pairing job turns two
single nodes into the pair.

## 1. Install each node single (guest agent, both nodes)

```sh
git clone https://github.com/Easy5GCore/EasyCore-ePDG.git /usr/local/src/EasyCore-ePDG   # main; note the commit
cd /usr/local/src/EasyCore-ePDG
install -D -m 0644 deploy/site.env.example /etc/epdg/site.env
```

Write the filled site file from the operator's machine with `guest-exec --stdin-file site.env -- sh -c 'cat > /etc/epdg/site.env'`
(the tarball or clone also reaches the VM by the HTTPS fetch of `vms.md`, since the agent cannot copy files).

Fill in `/etc/epdg/site.env` from the plan (`site.env.example` documents every key; keys marked "per node" differ). Give
both nodes the same stack keys; leave the pair keys (`NODE_ID`, `NODE_LOOPBACK`, `LINK_IP`, `UPSTREAM_RID`, `WG_PORT`,
`PEER_*`) out: the pairing job writes them.

| Key | Value |
|---|---|
| `EPDG_IP`, `AAA_IP` | the pair's two **floating** /32s (same on both nodes) |
| `PGW_GTPC_IP` | the core's SMF/PGW-C /32 (S2b) |
| `MCC`, `MNC` | the PLMN; MNC 2 or 3 digits |
| `XDP_IF`, `XDP_MODE` | the transit NIC; `native` (`generic` if native fails) |
| `NODE_NAME`, `MGMT_IP` | per node: the VM name (also the FRR host name) and the management address |
| `TRANSIT_IF`, `TRANSIT_IP`, `TRANSIT_GW`, `TRANSIT_MTU` | per node `TRANSIT_IP`; MTU 3000 on virtio-net (native XDP refuses more) |
| `OSPF_IMPORT_NETS`, `OSPF_DENY_NETS` | the product /24s whose /32s OSPF may install; the UE pools it must never install |
| `WIFI_ROUTES` | the phones' Wi-Fi networks (the controller adds them on the active node with `EPDG_IP` as source) |

Then on each node:

```sh
sudo deploy/network.sh                       # the L3 host network and FRR (restarted, never reloaded)
sudo deploy/install.sh --owner-preseed FILE  # the stack, easycore-epdg-api, the claim at birth (below)
```

**Claim at birth, not by code.** With EasyManager running, make the node's preseed first:
`POST /api/v1/cluster/preseeds {"product":"epdg","node":"a","address":"<ePDG A mgmt>"}` (and `"b"`), put the returned
owner preseed in a mode-600 file on the node (`guest-exec --stdin-file`), and pass it to `install.sh --owner-preseed FILE`
(the node shreds it). EasyManager then claims the node by itself, or on request: `POST /api/v1/cluster/own
{"product":"epdg","node":"a","via":"preseed"}`. No code is ever read out. [GAP] `/cluster/preseeds` is not on EasyManager
`main` yet: until your build has it, install without `--owner-preseed` and claim with the owner code (section 3).

Check each node: `GET /cluster` on EasyManager shows it owned; `curl http://<mgmt>:7846/ha/role` shows one node `a`, role
`single`; the stack answers on `http://<ePDG /32>:8080/api/v1/status`.
A single ePDG is a complete deployment (single-node managed cluster); pair it later without reinstalling.

## 2. Pair the nodes: one EasyManager job

Both nodes must be claimed (section 1 or 3) and have the same stack settings. Check readiness, then start the job:

```sh
scripts/easyapi.sh call GET  $EM /cluster/pairs/epdg/bootstrap          # {can, why, nodes[], running_job}
scripts/easyapi.sh call POST $EM /cluster/pairs/epdg/bootstrap body.json  # 202 {job_id}
scripts/easyapi.sh job $EM <job_id>                                      # follow it
```

`body.json` (permission `cluster.control`; `confirm` must be true because the single-node stacks stop and the ePDG serves
nothing until the pair starts, so do it before phones are attached):

```json
{"a":{"loopback":"<A node /32>","link_ip":"<A ha0 /32>","upstream_rid":"<router id>","wg_port":51852},
 "b":{"loopback":"<B node /32>","link_ip":"<B ha0 /32>","upstream_rid":"<router id>","wg_port":51852},
 "no_core":false,"confirm":true}
```

The addresses come from `plan.py` (`address-plan.md`: node loopback and `ha0`). `wg_port` left out is the kit's 51820;
the plan uses 51852. The job runs the kit's order through the nodes' management APIs: the HA controller built on both;
node B makes a one-use age recipient and node A gives it the pair key encrypted (EasyManager carries ciphertext only);
each site file gets its pair settings and the peer's WireGuard public key; the single-node stack stops; apply and
confirm the network (`network.sh --ha`, `install.sh --ha`, `pair.sh render`); `pair.sh init`; the HA check;
`easycore-ha` is enabled and started on A, then B; B becomes a standby that can take over; last, the pair's switchover
key goes to the core (`PUT /ha/cluster/epdg/switchover-key`, section 4). It stops at the first failed step and says
why: fix the cause and start it again, it picks up where the nodes are. One bootstrap runs at a time (409). Needs the
core reachable for the last step, or send `"no_core":true` and give the key later.

Allow UDP `WG_PORT` between the transit addresses, and the controller's ports on the pair link: UDP 7843 (heartbeat),
TCP 7845 (file sync), TCP 7847 (image sync); TCP 7846 on management for the hosts that read the role.

### Manual, no EasyManager

The node's management API answers only its owner, and the owner is a manager that claimed it (the owner token is not
stored on the node). So without EasyManager no API route is usable and the kit's own scripts are the only path: through the
guest agent (SSH on bare metal), on each node, in the order of the kit README ("HA pair"): `network.sh --ha`,
`install.sh --ha`, `pair.sh keys` (node B takes node A's key with `pair.sh recipient`, `export-key --recipient`,
`import-key`, never on screen), `pair.sh controller`, `pair.sh render`, `pair.sh init`, `pair.sh status`, then
`systemctl enable --now easycore-ha.service` on A, then B. [GAP] A node-API pairing without a manager. Prefer an
EasyManager, even a single one. The same node API routes exist by hand for an owned node and are what the job calls:
`GET /ha/pair/recipient`, `POST /ha/pair/keys {"recipient"}`, `POST /ha/pair/key {"bundle"}`, `POST /ha/controller`,
`POST /ha/init`, `POST /services/{name}/enable|start|stop|disable`; `wg_public_key` is in `GET /ha`.

A pair set up by hand moves onto the kit with `--adopt` (kit README "Taking over a host set up by hand"): standby
first (`network.sh --ha --adopt`, `pair.sh controller`, restart `easycore-ha`, `pair.sh render --adopt`), make it
active, then the other node. Done this way on the reference cluster on 2026-12-25 with no traffic loss beyond the two
switchovers (about 15 s each).

## 3. Backup and restore

With EasyManager: `POST /api/v1/backups` includes each ePDG node's full backup; one node alone: `POST
/api/v1/epdg/{a|b}/api/v1/backups/full` (a passphrase in the request). Restore: `POST /api/v1/backups/{id}/restore`, or the
node's `POST /restore`. On the host (break-glass), `sudo deploy/backup.sh --passphrase-file F OUT` (or `--recipient
AGE_PUBKEY`) writes an age-encrypted file with the site file, certificates, rendered configs, `/etc/epdg/ha`,
`node.yaml` and the WireGuard key, plus a manifest with checksums. `sudo deploy/install.sh --restore FILE
--passphrase-file F [--ha]` checks every checksum, puts the files back (hand-edit rule kept) and runs the normal install;
it refuses another node letter's backup without `--force`. A restore keeps the owner.

## 4. Checks and the switchover key

- Pair state: `GET /api/v1/epdg/{a|b}/api/v1/ha` (`check.ok`, `wg_public_key`), or `GET /cluster/pairs/epdg/bootstrap`;
  `curl http://<mgmt>:7846/ha/role` on each node (no sign-in) shows one active, one standby, `healthy: true`,
  `eligible: true` (the standby needs the images: "Image Missing" clears within about a minute after the active node
  serves them over the pair link).
- On the active node: listeners UDP 500 and 4500 on the ePDG /32 and TCP 3868 on the AAA /32; `curl
  http://<ePDG /32>:8080/api/v1/status` answers (the ePDG's read-only API is also `GET /api/v1/epdg/{a|b}/api/v1/epdg/status`
  through EasyManager); `GET .../stats/bpf` shows the XDP program. Units: `GET .../services`.
- The core's `GET /core/status` shows Diameter peers connected: S6b from the SMF, SWx from the HSS (they connect to the AAA).
- The **switchover key** goes to the core once, so every product's "Make Active" works for the ePDG pair (`links.md`).
  The bootstrap job does it. By hand, with owner tokens: `GET /api/v1/epdg/a/api/v1/ha/switchover-key` on EasyManager
  (`{key, key_id}`, audited, a secret: pipe it, never print it), then the core's `PUT /ha/cluster/epdg/switchover-key`.
  A rekey changes it; give it again.
- Do not test a failover with phones attached. On a fresh cluster: `POST /cluster/switchover {"pair":"epdg","node":"b"}`
  and watch the roles swap and the addresses, routes and sockets follow.

## 5. Day two through the node API

Through EasyManager's forwarder `/api/v1/epdg/{a|b}/api/v1/<path>`: `status`, `settings` (the site file),
`settings/epdg`, `settings/aaa`, `settings/apply` + `confirm` (120 s) / `revert`, `services` and
`services/{name}/start|stop|enable|disable|restart`, `logs`, `backups/full`, `certs`, `ha/switchover`,
`ha/maintenance`. A pair's own jobs: **Reseed** `POST /ha/reseed`; **Rekey** (new pair key: on the active node
`POST /ha/pair/keys {"recipient","rotate":true}` to the standby's recipient, `POST /ha/pair/key {"bundle","rotate":true}` on
the standby, then `POST /ha/rekey {"restart":true}` on each node, standby first; give the core the new switchover key);
**Leave** `POST /ha/leave {"acknowledge":true}` (409 `ha.peer_heard` while the peer's controller is heard: stop that
first; destructive, confirm with the user). Claim only after the pair is built and verified; while an owner exists the
kit's scripts refuse host changes ("Managed by EasyManager ...") unless run by the API.

## 6. Owner code (break-glass, or no preseed)

By design the code is made on the node only (`POST /api/v1/owner/code` from anywhere else answers `403 owner.local`):
`scripts/proxmox.sh guest-exec --node <pve> --vmid <id> --out ~/.easy5gcore/epdg-a.code -- easycore-epdg-api owner-code --json`
(`{code, address, fingerprint, expires}`, valid 1 hour, one use; compare the fingerprint with the one EasyManager shows),
then `POST /api/v1/cluster/own {"product":"epdg","node":"a","code":"eepdg-owner1:..."}` and node `b`. Delete the file
afterwards. A single ePDG is node `a`.

## 7. Upgrading the ePDG

With EasyManager, one job for the whole pair: `GET /api/v1/epdg/upgrade` (kit commits, the newest commit of main, the
connected clients), then `POST /api/v1/epdg/upgrade {"ref":"main","expected_commit":"<sha>","confirm":true}`. It upgrades
the active node, waits for the standby's files and image, checks the pair, Make Active on the standby, upgrades the other
node; the switchover drops the Wi-Fi Calling tunnels, which reconnect (a single node upgrades in place and Wi-Fi Calling
is down during it). This is the one product upgrade with an API. Without EasyManager (no node API without an owner), on the
active node `git pull` and `deploy/install.sh --ha` through the guest agent (`operate.md`), the standby after.

Do each step's check before moving on. If a check fails, stop, show the output, fix the cause (not around it).
