# Operating a running cluster

Every action here follows the safety rules in `SKILL.md`: confirm destructive steps, act at a quiet moment, never
print secrets, never reload FRR, never blanket-overwrite hand edits.

**With EasyManager owning the cluster, go through EasyManager first** (`easymanager-mode.md` section 3): `GET /cluster`,
`POST /cluster/switchover`, the ePDG through `/api/v1/epdg/{a|b}/...`. An owned product refuses configuration writes
from its own tokens (`409 managed_by_easymanager`); reads, subscribers, alerts and diagnostics stay open. Configuration
of an owned core, EasyIMS or EasyDNS goes through EasyManager's API forwarder with an EasyManager token:
`/api/v1/products/{core|ims|dns}[-a|-b]/api/v1/<the product's API path>` (`easymanager-mode.md` section 3). Use the same
paths as below; only the base URL changes. Never release a product just to change a setting.

## Reading state

- `GET /ha/cluster` on the core (or any product that can see it): every pair's `state` (ok, degraded, down,
  unknown, absent), nodes, floating addresses, `switch.available` and `switch.reason`, and all BGP sessions.
  `GET /ha/diagram`, `/ha/cluster-report` and `/ha/node-report` are the diagram's data.
- `GET /ha/role` (no sign-in) on any node; `GET /ha/status` for health, term, OSPF reading, alerts.
- A standby node serves no signed-in API; always find the active node first.

## Switch a pair (any product's diagram, "Make Active")

With EasyManager: `POST /api/v1/cluster/switchover {"pair":"core"|"ims"|"epdg"|"agw","node":"a"|"b"}` on EasyManager (an
owned ePDG node switches through its own management API; EasyManager switches an EasyDNS pair and the Wi-Fi gateway
(`agw`) pair itself).
Without EasyManager, or from a product:
`POST /ha/cluster/switchover {"pair":"core"|"ims"|"epdg"|"dns","node":"a"|"b"}` (permission `ha.write`). Name the node
that becomes active. The pair's active node checks the target is its standby, heard, eligible and caught up and
refuses with the reason otherwise; the node already active answers 200 with `accepted: false` and `already active`.
The core switches the core itself, EasyDNS with its owner token (not once EasyManager owns EasyDNS), EasyIMS through
the link, the ePDG with the signed switchover key. A planned switchover drops calls and data sessions (every UE re-attaches and
re-registers; about 15 s for the core). Do it at a quiet moment. After it, sign in at the new active node's own
address; there is no shared management address and no automatic failback.

## Maintenance mode

`POST /ha/maintenance {"on":true,"reason":"..."}` stops automatic failover decisions on both nodes; a planned
switchover still works. The installers turn it on during an upgrade and lift it. Do not leave it on for hours (a
warning alert after an hour). ePDG pair: `easycore-ha maintenance on|off -reason TEXT`.

## Upgrade

1. Back up first (each product's `POST /backups/full`; the ePDG's `POST /api/v1/epdg/{a|b}/api/v1/backups/full` through
   EasyManager; keep the file and passphrase off the host). Build the new tarball from `main` and note its SHA-256.
2. One node at a time: **standby first**, then switch over, then the other node. With EasyManager this is one API
   call per product. Upload the release: `POST /api/v1/releases?product=core|ims|dns|manager` with the tarball as the body
   (`Content-Type: application/octet-stream`) and its SHA-256 in `X-Release-SHA256` (`{id}` back). `GET /api/v1/cluster/upgrade`
   shows each pair's live load and the warning. Then `POST /api/v1/cluster/upgrade {"product":"ims","release":"<id>","confirm":true}`
   (`202 {job_id}`, followed on `GET /api/v1/jobs/{id}`): it turns maintenance on, upgrades the standby, Make Active,
   waits for the sessions to come back, upgrades the other node, checks both and lifts maintenance (about 4 minutes
   for an IMS pair). `max_sessions`/`max_calls` refuse it above a load. EasyManager itself: `POST /api/v1/system/upgrade
   {"release":"<id>","confirm":true}` (product `manager`). Without EasyManager: on each node the VM fetches the new
   tarball, checks its SHA-256 and reruns the installer through the guest agent (`vms.md`; bare metal: SSH):
   `./install.sh --yes`. It keeps config, database, key and the deployed plan; on a pair node it puts the pair in
   maintenance mode and lifts it. Do not switch over while the nodes run different versions.
3. What it restarts: an application-only release restarts only the API and agent (the NFs and phones are
   untouched; the GUI and API are down for a few seconds). If the release changes the core pin
   (`packaging/open5gs/source.env`), every NF restarts once: phones lose attachment and may need an airplane-mode
   toggle. Check the release notes or compare the pin; warn the user and pick a window. EasyIMS upgrades restart pyHSS
   and SMSC briefly.
4. ePDG pair: with EasyManager, the one upgrade API: `POST /api/v1/epdg/upgrade {"ref","expected_commit","confirm":true}`
   upgrades the active node, waits for the standby's files and image (it shows `Image Missing` meanwhile and cannot take
   over), Make Active, then the other node (`epdg.md` section 7). Without it, on the active node `git pull` in the
   EasyCore-ePDG checkout and `deploy/install.sh --ha` through the guest agent, then "Make Active" for the other node.
   Single host: the same with `deploy/install.sh`.
   **Wi-Fi gateway (EasyAGW)**: upgrades per node, standby first, through EasyManager's forwarder:
   `POST /api/v1/agw/{b|a}/api/v1/upgrade {"ref":"main","expected_commit":"<sha>"}` (the node builds the ref and verifies
   the commit; its management API restarts briefly, the data plane is untouched by a UI/mgmt-only change). `agw.md`.
   **MMTel server alone** (a new tag of github.com/Easy5GCore/EasyCore-MMTel, same schema; no EasyIMS release): with
   EasyManager, `GET /api/v1/ims/mmtel` lists both nodes' builds and the tags (`compatible: true` only for the same
   schema; the schema is the tag's minor, `v0.N.x` reads schema N). Pick a compatible tag and its 40-hex commit, then
   `POST /api/v1/ims/mmtel/upgrade {"ref":"v0.1.1","expected_commit":"<40 hex>","confirm":true}` (`202 {job_id}`), followed on
   `GET /api/v1/jobs/{id}`. It checks both nodes and the tag, upgrades the standby, then the active node in place (about 1 s
   of MMTel restart, no Make Active, no switchover), then checks again; a standby failure leaves the active node untouched.
   Each node builds the tag (about 30 s) and needs egress to github.com, go.dev and proxy.golang.org. Roll back with
   `POST /api/v1/ims/mmtel/rollback {"confirm":true}` (about 10 s). Without EasyManager, the same on each node, standby first:
   `POST /api/v1/system/mmtel/upgrade` and `/rollback` (same bodies; `GET /system/mmtel/tags` lists the tags), followed on
   `GET /api/v1/jobs/{id}`, which a standby serves with the owner token. A tag of another schema needs an EasyIMS release.
5. Roll back: install the old tarball, and restore the pre-upgrade backup if migrations ran (they only go forward).
   That is destructive: confirm with the user.

## Configuration changes

Edit through the product: `GET` the site or plan, change a copy, `PUT`, preview, deploy with the preview's `expect`
(`409 core.stale` means the plan changed: re-preview). A deployment on the active node reaches the standby within
minutes (render timer). Hand edits on a node are kept and merged; where an edit and a change touch the same line
the edit stays and the log names the file. Make a hand edit on the active node too, since a standby's edit stays
only on that node. Some files are always a node's own (`/etc/hosts`, monitoring, the product yaml, the web
certificate). OSPF cost lines in `frr.conf` belong to the controller.

## Replace a failed node

Power it off. Install the product on the replacement with the failed node's management and transit addresses and the
same interface names. On the replacement make a join code (`POST /ha/pairing/offer`; or `ha keygen`). On the active
node use the pairing session with `"mode":"replace"` (or `ha replace --peer-wireguard-key KEY` and `ha bundle`, copy
the bundle through the guest agent's standard input, `ha join --bundle FILE` there). The check refuses unless the peer is really gone (silent on
both heartbeat paths for 10 s). ePDG pair: on the new host (first install through the guest agent) restore the failed node's kit backup
(`install.sh --restore FILE --ha`, which brings back its site file, keys and identity, and keeps the owner), then claim
the node again (preseed or owner code, `epdg.md`) and check `GET /api/v1/epdg/{a|b}/api/v1/ha`. A node built fresh is
paired again by the API instead: `POST /api/v1/ha/leave` on the survivor, install both single, claim both, run the
pairing job (`epdg.md` section 2); that interrupts the ePDG, so confirm with the user.

## Dissolve, leave, rekey

- `easyopen5gs-agent ha dissolve` (or the product's equivalent) on the node that stays, with the peer powered off;
  `ha leave` on the node that goes (refuses on an active node). Both set the identity aside, delete nothing.
  Destructive for the pair: confirm first.
- `POST /ha/rekey` rotates the WireGuard keys of `ha0` on a healthy pair (down 2 to 5 s; the management heartbeat
  keeps the pair up).
- `POST /ha/reseed` rebuilds the standby's data from the active node.
- `POST /ha/force` (typed confirmation `release node <id>`) is for the exceptional case only.

## Day-two items from the guides

- OS updates: unattended security updates stay on; the products set needrestart to list-only and no automatic reboots.
  Restart units and reboot only at a quiet moment. HA nodes keep unattended-upgrades away from FRR, Docker and the
  pair's own packages.
- Core NF restarts after APN changes: `POST /core/restart-mobility` (a quiet moment).
- Backups: every product has `POST /backups/full` (download with `GET /backups/full/{name}/download`) and scheduled backups (`/backup/*`); the ePDG's through EasyManager (`/api/v1/epdg/{a|b}/api/v1/backups/full`). With EasyManager one call backs up everything: `POST /api/v1/backups` (every product's full backup, the ePDG per node, EasyManager's database; restore with `POST /api/v1/backups/{id}/restore`). Keep keys and passphrases off the hosts.
