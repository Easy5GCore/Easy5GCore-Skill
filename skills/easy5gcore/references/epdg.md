# ePDG pair (VoWiFi)

The ePDG has no web UI of its own: EasyManager's ePDG pages are its console, over the kit's management API
(`easycore-epdg-api`, HTTPS 8443 on the management address). The EasyCore-ePDG deploy kit (`deploy/`) does the whole host:
`network.sh` (L3 host network and FRR), `install.sh` (the stack: images, configs, certificates), `pair.sh` (keys, the
EasyCore-HA controller built at a pinned tag, the `ha0` pair link, the controller configuration, the node identity) and
`backup.sh` / `install.sh --restore`. It runs the EasyCore-ePDG (a VectorCore ePDG fork) and vectorcore-aaa in Docker
containers with host networking; only the active node runs them, on the floating /32s. Nothing in the kit starts or
enables the controller or the ePDG: each script ends by printing the next step. Sources: EasyCore-ePDG `deploy/README.md`
("Host network (L3)", "HA pair", "Backup and restore"), EasyCore-HA `packaging/epdg/README.md`.

Do the core and EasyIMS first: the ePDG needs the core's SMF /32 and the core must already list the AAA
(`links.md`).

**No product API covers the kit's first install and pairing yet.** Run every command below inside the VM through the
guest agent (`scripts/proxmox.sh guest-exec --node <pve> --vmid <id> -- ...`, `vms.md`), not over SSH; on bare metal
they use SSH (**SSH: unavoidable today**). Once `install.sh` has run, `easycore-epdg-api` serves everything else. Do node A fully (network, kit, controller) before node B: node A's certificate reaches node B by
the file sync, so both nodes present the same one.

## 1. The site file (both nodes)

```sh
git clone https://github.com/Easy5GCore/EasyCore-ePDG.git /usr/local/src/EasyCore-ePDG   # main; note the commit
cd /usr/local/src/EasyCore-ePDG
install -D -m 0644 deploy/site.env.example /etc/epdg/site.env
```

Write the filled site file from the operator's machine with `guest-exec --stdin-file site.env -- sh -c 'cat > /etc/epdg/site.env'`.

Fill in `/etc/epdg/site.env` from the plan (`site.env.example` documents every key; keys marked "per node" differ):

| Key | Value |
|---|---|
| `EPDG_IP`, `AAA_IP` | the pair's two **floating** /32s (same on both nodes) |
| `PGW_GTPC_IP` | the core's SMF/PGW-C /32 (S2b) |
| `MCC`, `MNC` | the PLMN; MNC 2 or 3 digits |
| `XDP_IF`, `XDP_MODE` | the transit NIC; `native` (`generic` if native fails) |
| `NODE_NAME` | per node: the VM name, also the FRR host name |
| `TRANSIT_IF`, `TRANSIT_IP`, `TRANSIT_GW`, `TRANSIT_MTU` | per node `TRANSIT_IP`; MTU 3000 on virtio-net (native XDP refuses more) |
| `OSPF_IMPORT_NETS`, `OSPF_DENY_NETS` | the product /24s whose /32s OSPF may install; the UE pools it must never install |
| `NODE_LOOPBACK` | per node: the node's own /32 (announced; the source of OSPF-learned routes) |
| `WIFI_ROUTES` | the phones' Wi-Fi networks (the controller adds them on the active node with `EPDG_IP` as source) |
| `NODE_ID`, `MGMT_IP`, `LINK_IP`, `UPSTREAM_RID`, `WG_PORT` | per node: a or b, management address, `ha0` /32, the router's OSPF router id, the pair link port (51852) |
| `PEER_*` | the other node's name, management, transit, loopback, `ha0` /32 and WireGuard public key |

## 2. Build the pair (kit README "HA pair", in order; node A first, "both" = each node)

1. Both: `sudo deploy/network.sh --ha --dry-run`, then `sudo deploy/network.sh --ha`. networkd files (dummy `svc0`
   with no address, `dummy-node`, transit with table 200 and policy rules, MTU) and `frr.conf` (OSPF on transit,
   passive `svc0`/`dummy-node`, import filter with the node loopback as `set src`). FRR is restarted, never reloaded,
   and only when its file or the transit file changed.
2. Both: `sudo deploy/install.sh --ha` (installs Docker, builds both images on the host, writes `/opt/epdg`, makes the
   certificates once). Starts nothing.
3. Both: `deploy/pair.sh keys`. Node A makes the pair key (`/etc/epdg/ha/pair.key.pending`) and its WireGuard
   key, and prints only the WireGuard public key. Give node B the same pair key through the guest agent, never on
   screen: on A `guest-exec --out ~/.easy5gcore/epdg.pairkey -- cat /etc/epdg/ha/pair.key.pending`, on B
   `guest-exec --stdin-file ~/.easy5gcore/epdg.pairkey -- /usr/local/src/EasyCore-ePDG/deploy/pair.sh keys --pair-key-file -`,
   then delete the local file. Put each node's public key into the other's site file as `PEER_WG_PUBLIC_KEY`.
4. Both: `sudo deploy/pair.sh controller` builds `easycore-ha` at the tag and commit in `deploy/pair.pin` inside a
   `golang` container and installs the binary and units.
5. Both: `sudo deploy/pair.sh render --dry-run`, then `render`: the `ha0` WireGuard files, `/etc/epdg/ha/epdg.yaml`
   (floating addresses, Wi-Fi routes, listeners, the file sync), `/etc/default/easycore-epdg`, `/opt/epdg/compose.ha.yml`.
6. Both: `sudo deploy/pair.sh init` (wraps `easycore-ha init` with the site values).
7. Check: `sudo deploy/pair.sh status` and `sudo easycore-ha check` on each node; `sudo wg show ha0` has a handshake;
   `vtysh -c 'show ip ospf neighbor'` is Full to the router; `ip -br a show svc0` has no address yet.
8. Start: on node A, then B, `sudo systemctl enable --now easycore-ha.service`. A becomes active; B copies the files
   and the images from A and stays standby.

Allow UDP `WG_PORT` between the transit addresses, and the controller's ports on the pair link: UDP 7843 (heartbeat),
TCP 7845 (file sync), TCP 7847 (image sync); TCP 7846 on management for the hosts that read the role.

A pair set up by hand moves onto the kit with `--adopt` (kit README "Taking over a host set up by hand"): standby
first (`network.sh --ha --adopt`, `pair.sh controller`, restart `easycore-ha`, `pair.sh render --adopt`), make it
active, then the other node. Done this way on the reference cluster on 2026-12-25 with no traffic loss beyond the two
switchovers (about 15 s each).

## 3. Backup and restore

`sudo deploy/backup.sh --passphrase-file F OUT` (or `--recipient AGE_PUBKEY`) writes an age-encrypted file with the site
file, certificates, rendered configs, `/etc/epdg/ha`, `node.yaml` and the WireGuard key, plus a manifest with checksums.
`sudo deploy/install.sh --restore FILE --passphrase-file F [--ha]` checks every checksum, puts the files back (hand-edit rule
kept) and runs the normal install; it refuses another node letter's backup without `--force`.

## 4. Checks and the switchover key

- `easycore-ha status` on both nodes: one Active, one Standby; the standby shows `Files Caught Up: Yes` and
  `Eligible To Take Over: Yes` (it needs the images: "Image Missing" clears within about a minute after the active
  node serves them over the pair link).
- On the active node: listeners UDP 500 and 4500 on the ePDG /32 and TCP 3868 on the AAA /32 (`ss -lunp`, `ss -ltnp`);
  `curl http://<ePDG /32>:8080/api/v1/status` answers; `bpftool net` shows the XDP program on the transit NIC.
- `curl http://<mgmt>:7846/ha/role` on each node (no sign-in) shows `healthy: true`, `eligible: true`.
- The core's `GET /core/status` shows Diameter peers connected: S6b from the SMF, SWx from the HSS (they connect to the AAA).
- Give the core the **switchover key** once, so every product's "Make Active" works for the ePDG pair
  (`links.md`): `guest-exec --out ~/.easy5gcore/epdg.swkey -- easycore-ha switchover-key` on either node (no API
  returns it), then the core's `PUT /ha/cluster/epdg/switchover-key` with the 64-hex value from the file.
- Do not test a failover with phones attached. On a fresh cluster: `easycore-ha switchover` and watch the roles swap
  and the addresses, routes and sockets follow.

## 5. The management API and EasyManager

`install.sh` installs `easycore-epdg-api` (skip with `--no-api`): HTTPS 8443 on `MGMT_IP`, a self-signed certificate,
no users. It answers only its owner, so the API is used through EasyManager once EasyManager owns the node:

1. The owner code, on each node (local-only by design: `POST /api/v1/owner/code` from anywhere else answers
   `403 owner.local`): `guest-exec --out ~/.easy5gcore/epdg-a.code -- easycore-epdg-api owner-code`.
2. On EasyManager: `POST /api/v1/cluster/own {"product":"epdg","node":"a","code":"eepdg-owner1:..."}`, then node `b`
   (`easymanager-mode.md` section 2). Claim only after the pair is built and verified: while an owner exists the kit's
   scripts refuse host changes ("Managed by EasyManager ...") unless run by the API.
3. From then on, through EasyManager's forwarder `/api/v1/epdg/{a|b}/<path>`: `status`, `settings` (the site file),
   `settings/epdg`, `settings/aaa`, `settings/apply` + `confirm` (120 s), `services`, `logs`, `backups/full`,
   `certs`, `upgrade`, `ha/switchover`.

## 6. Upgrading the ePDG

With EasyManager: `POST /api/v1/epdg/{a|b}/upgrade` with `ref` and `expected_commit` (or an uploaded git bundle), the
active node first; the standby gets the files within 30 s and the image over the pair link; then Make Active.
Without EasyManager: on the active node `git pull` and `deploy/install.sh --ha` through the guest agent (`operate.md`).
