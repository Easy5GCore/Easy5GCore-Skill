# ePDG pair (VoWiFi)

The ePDG pair is the one product with no web appliance: you build the host network yourself, install the deploy
kit with `--ha`, install the EasyCore-HA controller, and pair the two nodes with `easycore-ha init`. It runs the
EasyCore-ePDG (a VectorCore ePDG fork) and vectorcore-aaa in Docker containers with host networking; only the
active node runs them, on the floating /32s. Sources: EasyCore-ePDG `deploy/README.md` and `deploy/install.sh`,
EasyCore-HA `packaging/epdg/README.md`, the EasyOpen5GS reference lab guide (section 9), `ha/` of EasyCore-HA.

Do the core and EasyIMS first: the ePDG needs the core's SMF /32 and the core must already list the AAA
(`links.md`). Do node A fully (network, kit, controller) before node B: node A's certificate reaches node B by
the file sync, so both nodes present the same one.

## 1. Host network (both nodes, as root)

Each node has MGMT (net0) and transit (net1, name `<nic>`, usually `ens19`). Values come from the plan JSON.
The pair has two floating /32s (ePDG, AAA) that only the active node holds, and each node has its own node
loopback /32 and its ha0 link address.

1. **Floating dummy `svc0` with no addresses.** networkd `10-svc0.netdev` (`Kind=dummy`) and `10-svc0.network`
   (`ConfigureWithoutCarrier=yes`, **no** `Address=` lines). The controller adds the floating addresses at run time with a
   drop-in under `/run/systemd/network`. Never put the floating /32s into a persistent file.
2. **Node loopback.** A second dummy (for example `dummy-node`) with the node's own /32, passive in OSPF, always
   announced. **[GAP]** the guides name the "node loopback" but give no networkd file for it on the ePDG; this is the
   equivalent of the other products' loopback.
3. **Transit `20-<nic>.network`.** The node's transit address, `LinkLocalAddressing=no`, `IPv6AcceptRA=no`, MTU 3000
   in a drop-in (native XDP refuses larger MTUs on virtio-net). Table 200 with a default route via the router.
   Policy rules: `To=` each product /24 -> `Table=main` priority 90 (and the transit /24 priority 91);
   `From=` each floating /32 -> `Table=200` priority 100. `networkd.conf.d/10-keep-foreign.conf` with
   `ManageForeignRoutes=no` and `ManageForeignRoutingPolicyRules=no`.
4. **The Wi-Fi route is not in networkd on a pair.** The ESP security associations are built on the source address
   of the route to the phone, which must be the floating ePDG /32. The controller's `routes:` entry in
   `/etc/epdg/ha/epdg.yaml` adds it right after the addresses and removes it before them
   (`{to: <Wi-Fi CIDR>, via: <router>, dev: <nic>, src: <floating ePDG /32>}`). Without it IKE works and no ESP matches.
5. **FRR** (`apt install frr`, `ospfd=yes`): OSPF area 0 on the transit NIC (`ip ospf network broadcast`,
   `priority 0`, `mtu-ignore`), `svc0` and the node loopback `ip ospf passive`, an import route-map that denies the
   UE pool prefixes and accepts only /32s of the service subnets. `ip ospf cost` on `svc0` is set by the controller
   (it edits the one line in `frr.conf`; it never reloads FRR). Restart FRR, never reload.
   **[GAP]** The single-host lab config puts `set src <ePDG /32>` on every imported route. On a pair the floating /32
   is not on the standby, so do not set it there; the Wi-Fi route in step 4 carries the source. The guides do not
   say whether other imported routes need it; check `ip route get <phone IP>` shows `src <floating ePDG /32>` on the active node.
6. Sysctls (`ip_forward=1`, `rp_filter=0`) are written by the kit's `install.sh`. Docker needs the systemd cgroup
   driver (cgroup v2, the default); `install.sh --ha` says when it is not.
7. **ha0, the pair link.** WireGuard interface `ha0` between the two nodes' transit addresses, UDP **51852** for the
   ePDG pair, each side's link /32 as its address, AllowedIPs = the peer's link /32, MTU low enough for the transit
   path. EasyCore-HA documents it as "the deployer's": its README says only that it must exist, and `easycore-ha init`
   takes the link addresses. **[GAP]** there is no recipe in the guides. Build it as networkd `.netdev` and
   `.network` files (kind `wireguard`, private key in a root:systemd-network mode 0640 file, peer public key,
   endpoint = the peer's transit address) the way the products' agents do for their own pairs, allow UDP 51852
   between the transits, then check that each node's link address answers over `ha0`. Tell the user this step is
   assembled from the description, not a tested recipe.

Check on each node: `vtysh -c 'show ip ospf neighbor'` is Full to the router; the node loopback is learned by the
router; `ip -br a show svc0` has **no** addresses on the standby.

## 2. The deploy kit (`--ha`, both nodes, node A first)

```sh
git clone https://github.com/Easy5GCore/EasyCore-ePDG.git && cd EasyCore-ePDG     # note the commit you used
sudo install -D -m 0644 deploy/site.env.example /etc/epdg/site.env
```

Edit `/etc/epdg/site.env` (the same file on both nodes; `EPDG_IP` and `AAA_IP` are the pair's **floating** addresses):

| Key | Value |
|---|---|
| `EPDG_IP` | floating ePDG /32 |
| `AAA_IP` | floating AAA /32 |
| `PGW_GTPC_IP` | the core's SMF/PGW-C /32 (S2b) |
| `MCC`, `MNC` | the PLMN; MNC 2 or 3 digits (the 3GPP names pad it to `mnc001`) |
| `XDP_IF` | the transit NIC |
| `XDP_MODE` | `native` (driver XDP); `generic` if native fails |

```sh
sudo deploy/install.sh --ha --dry-run      # shows what would change
sudo deploy/install.sh --ha
```

It installs Docker, builds both images on the host (a few minutes), writes `/opt/epdg/compose.yml`, `epdg/epdg.yaml`,
`aaa/aaa.config`, makes the certificates once (`/opt/epdg/certs`), writes `/etc/default/easycore-epdg`, and starts and
enables **nothing**: only `easycore-ha` starts the containers. A hand-edited file is never overwritten (the new
version lands next to it as `<file>.new`).

## 3. The controller (EasyCore-HA)

Build the binary from Easy5GCore/EasyCore-HA (`make epdg-dist` gives `easycore-ha`; a Go toolchain on a build machine).
**[GAP]** no release tarball is documented. Install on both nodes, from `packaging/epdg/`:

| File | Install as |
|---|---|
| `easycore-ha` | `/usr/local/bin/easycore-ha` |
| `easycore-ha.service`, `epdg-ha-active.target`, `epdgha.slice`, `epdg-aaa.service`, `epdg-main.service` | `/etc/systemd/system/` |
| `compose.ha.yml` | `/opt/epdg/compose.ha.yml` |
| `epdg.yaml.example` | `/etc/epdg/ha/epdg.yaml` (edit, the same on both nodes) |

Edit `/etc/epdg/ha/epdg.yaml` with the plan's values: `floating.link: svc0`, `floating.addresses` (ePDG and AAA /32s),
the `routes:` entry for the Wi-Fi network, `ospf_interface: svc0`, units `epdg-aaa.service` (listen `tcp <AAA>:3868`) and
`epdg-main.service` (listen `udp <ePDG>:500`, `:4500`, `:2123`, `:2152`, `tcp <ePDG>:8080`; `xdp: [<nic>]`, `tcx: [vc-xfrm0]`),
`status_url: http://<ePDG>:8080/api/v1/status`, and the file sync that carries the stack:

```yaml
sync:
  paths: [/etc/default/easycore-epdg, /opt/epdg/compose.yml, /opt/epdg/compose.ha.yml]
  trees: [/opt/epdg/epdg, /opt/epdg/aaa, /opt/epdg/certs]
```

(The kit's README gives these sync lists; the controller's own example file lists `/opt/epdg/config`. Use the kit's:
it names the directories `install.sh` actually writes.) The ePDG's `gtp.restart_counter_file` must be the path in
`restart_counter`. The ePDG's own compose service that starts the containers at boot must stay disabled on both nodes.

Pair them:

```sh
openssl rand -hex 32 > pair.key.hex      # once; the same key on both nodes; delete the file afterwards
easycore-ha init -node a -hostname epdg-a -management <A mgmt> -transit <A transit> -loopback <A node loopback> \
  -link <A ha0> -upstream-rid <router id> -peer-hostname epdg-b -peer-management <B mgmt> -peer-transit <B transit> \
  -peer-loopback <B node loopback> -peer-link <B ha0> < pair.key.hex
# node B: the same with the values swapped and -node b
easycore-ha check                         # validates epdg.yaml and node.yaml on each node
sudo systemctl enable --now easycore-ha   # on both nodes; enable nothing else
```

The pair key travels only over SSH to the other node. `init` refuses to overwrite `node.yaml` without `-force`.
Allow on the pair link: UDP 7843 (heartbeat), TCP 7845 (file sync), TCP 7847 (image sync). Allow TCP 7846 on
management from the hosts that read the role (the core, EasyIMS, EasyDNS).

## 4. Checks and the switchover key

- `easycore-ha status` on both nodes: one Active, one Standby; the standby shows `Files Caught Up: Yes` and
  `Eligible To Take Over: Yes` (it needs the images: "Image Missing" clears within about a minute after the active
  node serves them over the pair link).
- On the active node: listeners UDP 500 and 4500 on the ePDG /32 and TCP 3868 on the AAA /32 (`ss -lunp`, `ss -ltnp`);
  `curl http://<ePDG /32>:8080/api/v1/status` answers; `bpftool net` shows the XDP program on the transit NIC.
- `curl http://<mgmt>:7846/ha/role` on each node (no sign-in) shows `healthy: true`, `eligible: true`.
- The core's `GET /core/status` shows Diameter peers connected: S6b from the SMF, SWx from the HSS (they connect to the AAA).
- Give the core the **switchover key** once, so every product's "Make Active" works for the ePDG pair
  (`links.md`).
- Do not test a failover with phones attached. On a fresh cluster: `easycore-ha switchover` and watch the roles swap
  and the addresses, routes and sockets follow.

## 5. Upgrading the ePDG

Single and HA upgrade steps: `operate.md`. In short: on the active node `git pull` and `sudo deploy/install.sh --ha`;
the standby gets the files within 30 s and the image over the pair link, then use "Make Active" from any diagram.
