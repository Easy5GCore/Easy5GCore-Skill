# VMs: sizing, scripts, first boot

## Sizing

| VM | vCPU | RAM | Disk | NICs |
|---|---|---|---|---|
| core A, B | 16 (min 4) | 16 GB (min 8) | 64 GB | net0 MGMT untagged, net1 transit VLAN |
| EasyIMS A, B | 8 | 16 GB | 64 GB | same |
| ePDG A, B | 8 | 16 GB | 64 GB | same; transit MTU 3000 |
| EasyDNS A, B | 4 | 6 GB | 64 GB (40 minimum) | same |

The core's native UPF pins worker threads to CPUs (default workers on CPUs 4 to 7): give the core VM at
least 8 vCPUs for the native backend, else use the socket backend. CPU type `host`.
Set the transit NIC MTU to 9000 on the bridge or VLAN to match the router (the ePDG VM: 3000 in the guest).
Use two NICs per host: a mistake on transit then cannot cut off the web UI.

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

Create all 8 VMs in a loop from the plan JSON (`hosts[]`: vm_name, management, transit). Create them one after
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

## First boot, every VM

```sh
sudo apt-get update && sudo apt-get install -y qemu-guest-agent && sudo systemctl enable --now qemu-guest-agent
ip -br link        # note the transit NIC name; it must be the same on both nodes of a pair
hostnamectl        # the hostname should match the VM name in lower case where the product asks
```

Both nodes of a pair must have the same interface names (management and transit), the same product version,
and clocks in sync (chrony).
