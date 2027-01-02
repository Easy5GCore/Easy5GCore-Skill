# Troubleshooting by symptom

| Symptom | Cause and fix |
|---|---|
| Preview error `update_source ... is not an address of this host` | The BGP loopback is not on the host yet. Create `dummy-bgp` and its OSPF advertisement first (`core.md` section 5), or deploy without `ims.bgp`, then add it |
| Multihop neighbour rejected: needs an update source | Set `update_source` to the local loopback (multihop 2 to 255 requires it) |
| BGP stays Active or Connect | The loopbacks are not in OSPF on both sides, an OSPF import filter drops them, or `update_source` is wrong. Check `show ip route <peer loopback>` on both; fix OSPF first, BGP then comes up by itself |
| Deploy job fails at the network step, or the network reverted | The transaction was not confirmed within its window (the job waits 180 s). Poll `GET /network/transactions`, check you still reach the host, confirm (`easyapi.sh confirm`), redeploy |
| `409 core.stale` on deploy | The plan changed since the preview: re-preview and use the new `expect` |
| OSPF stuck in ExStart | MTU mismatch with the router. Make the VLAN MTU equal, or `mtu_ignore` on the host (the ePDG always) |
| Routes in `vtysh` are missing in the kernel | Compare `vtysh -c 'show ip route ospf'` with `ip route show proto ospf`. A FRR **restart** (never reload) restores them: quiet moment |
| FRR dies two minutes after a "reload" | `systemctl reload frr` on Ubuntu 26.04 and FRR 10.5. Restart it. Never reload |
| Pair check refuses: names, version, owner | Both nodes need the same version and interface names; for EasyDNS both nodes need the same owner (claim both first) |
| Join code rejected | Codes live 15 minutes (pairing) or 1 hour (owner codes), work once, burn after 5 wrong attempts. Make a new one |
| Core says certificate mismatch for EasyDNS | The node's HTTPS certificate was renewed. Make a new owner code |
| `easydns.exists` (409) | The core already owns EasyDNS servers. `GET /easydns`; use `POST /easydns/retry` to go on |
| `easydns` state `needs_input` | Give the addresses (`dns.md` section 3), or a new owner code for a node whose last error is `easydns.code_needed` |
| Standby serves 503 `ha.standby` | Expected: use the active node (`GET /ha/role` finds it) |
| Switchover refused | `GET /ha/cluster` `switch.reason`: `Single Node: Nothing To Switch`, `ePDG Switchover Key Not Set`, `Standby Node: Use The Active Node`, or the target is not heard, eligible or caught up |
| ePDG standby `Image Missing` | The standby has not received the image yet. Wait for the image sync (about a minute) over the pair link, TCP 7847 must be open |
| Neither node takes over | Identity differs, a router outside the pair announces a floating /32, or no node is attached to the upstream router. See the products' HA guides, "Troubleshooting" |
| S6b or SWx peer connected from the MGMT address | It connected before OSPF converged. Restart that NF at a quiet moment |
| Wi-Fi: IKE works, no ESP | The route to the Wi-Fi network lacks `src` = the floating ePDG /32 (`epdg.md` section 1, step 4) |
| ePDG exits at start with "create link: invalid argument" | Transit MTU too high for native XDP on virtio-net: use 3000, or `XDP_MODE=generic` |
| S2b Create Session rejected, cause 126 | The SMF refuses an LTE to Wi-Fi handover when `ims` is the phone's only PDN: use the core build from EasyCore-gOpen5GS main, or give phones a second APN |
| Phone registers over Wi-Fi but `wrong_apn` is listed | The ePDG put it on a different APN or pool: `apn.default: ims` and the pool declared on EasyIMS |
| Wi-Fi gateway (EasyAGW): `easyagw` daemon dies on promotion, or on a 1 GB VM | The GTP interface's default netlink hash size (131072) fails with ENOMEM under fragmentation. Give the node **≥ 3 GB RAM** (`agw.md`, `vms.md`) |
| Core diagram shows the Wi-Fi gateway "not known" | The core's gateway pair was never set (the core plan never names it). Run the Wi-Fi Gateway **"Fix"** hook on EasyManager: `POST /api/v1/agw/core-twag` (→ core `PUT /ha/cluster/agw`) (`agw.md`) |
| Wi-Fi gateway management API returns 502 briefly during an upgrade | Expected: `easyagw-api` restarts while it rebuilds; a UI/mgmt-only change does not touch the data plane. Wait for it to return |
| Phones keep an old APN after a subscriber change | `POST /core/restart-mobility` (quiet moment) |
| SUCI import refuses | Key id in use, or the last loaded key: follow the retire, delete, import order (`links.md` section 5) |
| Install stops: not Ubuntu 26.04 | Use 26.04; `--force-os` is unsupported |
| `install.sh` waits on the dpkg lock | unattended-upgrades on a fresh boot: wait (the installer waits up to 900 s) |
| `dig` for a core name fails after the DNS handover | `GET /easydns` verify block, `GET /dns/status` `pending`, ns1 and ns2 SOA serials; the core can roll back with `POST /easydns/handover/rollback` (ask first) |
