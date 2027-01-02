# VMs: sizing, scripts, first boot

## Sizing

| VM | vCPU | RAM | Disk | NICs |
|---|---|---|---|---|
| core A, B | 16 (min 4) | 16 GB (min 8) | 64 GB | net0 MGMT untagged, net1 transit VLAN |
| EasyIMS A, B | 8 | 16 GB | 64 GB | same |
| ePDG A, B | 8 | 16 GB | 64 GB | same; transit MTU 3000 |
| EasyDNS A, B | 4 | 6 GB | 64 GB (40 minimum) | same |
| EasyManager (B optional) | 4 (min 2) | 4 GB | 32 GB (8 GB free minimum) | same |
| EasyAGW A, B (optional Wi-Fi gateway) | [GAP] (≥4) | **≥ 3 GB** | 64 GB | same |

The core's native UPF pins worker threads to CPUs (default workers on CPUs 4 to 7): give the core VM at
least 8 vCPUs for the native backend, else use the socket backend. CPU type `host`.
Set the transit NIC MTU to 9000 on the bridge or VLAN to match the router (the ePDG VM: 3000 in the guest).
Use two NICs per host: a mistake on transit then cannot cut off the web UI.
The optional EasyAGW Wi-Fi gateway (`agw.md`) needs **at least 3 GB RAM**: the GTP interface's default netlink hash
size (131072) is a high-order contiguous allocation that fails with **ENOMEM on a 1 GB VM** under fragmentation, and
the daemon then dies on promotion. [GAP] its exact vCPU recommendation.

## Image

Ubuntu 26.04 LTS cloud image (amd64). The products' installers refuse any other release unless `--force-os`
(unsupported). If 26.04 is not published, the scripts fall back to the newest LTS they can find (24.04), print a
warning, and you must tell the user the installers will need `--force-os`.

## Proxmox (from the operator's machine, not as root on the host)

Create an API token in the Proxmox UI (Datacenter, Permissions, API Tokens). It needs rights to create VMs and use
the storages (for example PVEVMAdmin and PVEDatastoreAdmin on `/` and on the storages). Privilege separation may
be on; give the token the roles itself. The user exports:

```sh
export PVE_URL=https://pve.example.net:8006
export PVE_API_TOKEN='USER@REALM!TOKENID=SECRET'   # sent as: Authorization: PVEAPIToken=...
export PVE_CACERT=/path/to/ca.pem                  # or pass --insecure in a lab
```

```sh
scripts/proxmox.sh image --node pve1 --storage local --dry-run     # prints the API calls
scripts/proxmox.sh image --node pve1 --storage local              # downloads the image into the "import" storage
scripts/proxmox.sh create --node pve1 --name EASYOPEN5GS-00101 --mgmt-ip 192.0.2.11/24 --gateway 192.0.2.1 \
  --ssh-key-file ~/.ssh/id_ed25519.pub --bridge vmbr0 --transit-vlan 253 --storage local-lvm \
  --cores 16 --memory 16384 --disk 64G --dns 192.0.2.53 --wait-ssh
```

It calls, in order (Proxmox API, all under `/api2/json`): `POST /nodes/{node}/storage/{storage}/download-url`
(content `import`, checksum from the release's SHA256SUMS), `GET /cluster/nextid`, `POST /nodes/{node}/qemu`
(name, cores, memory, `net0`, `net1` with `tag`, `scsi0=<storage>:0,import-from=<storage>:import/<image>`,
`ide2=<storage>:cloudinit`, `ciuser`, `sshkeys`, `ipconfig0`, `agent=1`, `serial0=socket`), `PUT .../resize`
(disk), `POST .../status/start`; it polls each task (`GET /nodes/{node}/tasks/{upid}/status`).
Set a console password only if the user wants one: `VM_PASSWORD` (cloud-init `cipassword`; it is stored in the VM
config, so prefer SSH keys). The script was checked with `--dry-run` and shellcheck; it has not been run against
a live Proxmox by the skill's author. Report any API error verbatim and fix the script, not the VM by hand.

Create the VMs in a loop from the plan JSON (`hosts[]`: vm_name, management, transit): EasyManager's first, then the
pairs (9 for the HA cluster, 10 with an EasyManager pair, 5 for the single-node managed cluster). Create them one after
another; the downloads and imports are heavy. Node A and node B should not run on the same hypervisor host in
production. Ask the user if they have more than one node.

Notes: `import-from` and `download-url` need a recent Proxmox VE (8.x). The `sshkeys` value is URL-encoded as the
API requires. The second NIC is `ens19` inside the guest on a q35 or i440fx machine with virtio; check with
`ip -br link` because the products' plans name the transit interface (`transit_interface`).

## VMware (UNTESTED)

```sh
export GOVC_URL=https://vcenter.example.net/sdk GOVC_USERNAME=... GOVC_PASSWORD=...   # in the environment only
scripts/vmware.sh create --name EASYOPEN5GS-00101 --mgmt-ip 192.0.2.11/24 --gateway 192.0.2.1 \
  --ssh-key-file ~/.ssh/id_ed25519.pub --mgmt-network MGMT-PG --transit-network TRANSIT-PG --dry-run
```

It imports the OVA, sets CPU, memory and disk, adds a vmxnet3 NIC on the transit port group, writes cloud-init
metadata and userdata into `guestinfo.*` (base64), powers on and waits for the guest address. NIC names are
usually `ens160` and `ens192`: check and set `--mgmt-nic` and `--transit-nic`. Tell the user this path has not been
tested on a VMware lab.

## Bare metal or any other hypervisor

Same shape: Ubuntu 26.04, two NICs (MGMT; transit on the VLAN tagged to the router), static MGMT address with
netplan or cloud-init, SSH key login, `apt install qemu-guest-agent` where virtualised. Do not configure the
transit address, OSPF, dummies or FRR by hand on the core, EasyIMS or EasyDNS: their Network pages and plans own
them. On those hosts the transit NIC only has to exist and be up. The ePDG host is the exception (`epdg.md`).

## First boot, every VM: the guest agent

Everything after the first boot runs through APIs; on-host steps that no product API covers yet run through the
hypervisor's guest agent API (next section). The guest agent itself has to be installed first:

- **Proxmox: SSH: unavoidable today**, one command per VM. Proxmox's built-in cloud-init installs no package and the
  Ubuntu cloud image has no `qemu-guest-agent`:
  `ssh ubuntu@<mgmt> 'sudo apt-get update && sudo apt-get install -y qemu-guest-agent && sudo systemctl enable --now qemu-guest-agent'`.
  [GAP] The API-only path, a NoCloud seed ISO (`user-data` with `packages: [qemu-guest-agent]`) uploaded with
  `POST /nodes/{node}/storage/{storage}/upload` (content `iso`) and attached instead of the `cloudinit` drive, is not
  in `proxmox.sh` yet.
- **VMware**: guest operations use `open-vm-tools`, not the QEMU agent. If the image lacks it, add
  `packages: [open-vm-tools]` to the cloud-init user data `vmware.sh` writes to `guestinfo` (no SSH needed). [GAP]
  `vmware.sh` does not add it yet.
- **Bare metal**: no guest agent; every on-host step uses SSH.

Then, through the agent: `ip -br link` (the transit NIC name; the same on both nodes of a pair), `nproc`, `hostnamectl`.
Both nodes of a pair must have the same interface names (management and transit), the same product version,
and clocks in sync (chrony).

## Running a command in a VM (no SSH)

```sh
scripts/proxmox.sh guest-exec --node pve1 --vmid <vmid> -- ip -br link
scripts/proxmox.sh guest-exec --node pve1 --vmid <vmid> --out ~/.easy5gcore/em-install.out -- \
  sh -c 'cd /root && curl -fsSLO http://<operator mgmt>:8000/easymanager-<ver>-linux-amd64.tar.gz && \
         echo "<sha256>  easymanager-<ver>-linux-amd64.tar.gz" | sha256sum -c && \
         tar -xzf easymanager-*-linux-amd64.tar.gz && cd easymanager-*-linux-amd64 && ./install.sh --yes --l3 ...'
```

`guest-exec` posts `POST /nodes/{node}/qemu/{vmid}/agent/exec` and polls `.../agent/exec-status`; the command runs as
root. `--out FILE` saves the standard output to a mode-600 file instead of printing it: use it for anything that
prints a secret (an installer's setup token, a break-glass owner code). `--stdin-file FILE` feeds a file as standard input (an ePDG site
file or owner preseed). The ePDG pair key and switchover key never need it: they move by API.
The agent cannot copy large files into the guest, so the VM fetches each
tarball over HTTP: serve the `make dist` output from the operator's machine on the management network
(`python3 -m http.server 8000 --bind <operator mgmt> --directory dist/`, only while installing) and always check the
SHA-256 in the guest. VMware: `govc guest.run` does the same with the guest's credentials. [GAP] Checked with
`--dry-run` and shellcheck only, not yet against a live Proxmox.
