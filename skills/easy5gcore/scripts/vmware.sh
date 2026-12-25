#!/usr/bin/env bash
# Create an Easy5GCore VM on vCenter or ESXi with govc. UNTESTED: there is no VMware lab yet.
# Never prints the password or the SSH key.
set -euo pipefail

usage() {
	cat <<'EOF'
UNTESTED. Written from the govc and cloud-init (VMware datasource) documentation only.

Usage:
  vmware.sh create --name NAME --mgmt-ip CIDR --gateway IP --ssh-key-file FILE
                   --mgmt-network PORTGROUP --transit-network PORTGROUP
                   [--ova FILE_OR_URL] [--datastore DS] [--folder PATH] [--pool PATH]
                   [--cores 8] [--memory 16384] [--disk 64G] [--user ubuntu] [--dns IP]
                   [--mgmt-nic ens160] [--transit-nic ens192] [--no-start] [--dry-run]

Environment (never pass secrets as arguments):
  GOVC_URL        https://vcenter.example.net/sdk   (or the ESXi host)
  GOVC_USERNAME   login name
  GOVC_PASSWORD   password
  GOVC_INSECURE   1 to accept any certificate (labs only)
  GOVC_DATASTORE, GOVC_RESOURCE_POOL, GOVC_FOLDER  optional defaults for govc

Default OVA: the Ubuntu 26.04 cloud image OVA from cloud-images.ubuntu.com; if it is not
published the script tries 24.04 and warns (the installers then need --force-os, unsupported).

What it does: import the OVA, set CPUs, memory and disk, add the transit NIC (vmxnet3), write
cloud-init metadata (static MGMT address, NIC names) and userdata (user, SSH key) into guestinfo,
power on, wait for the guest address.
NIC names inside the guest depend on the PCI slot (often ens160 and ens192): check 'ip -br link'
and make the plan's transit interface match, or set --mgmt-nic and --transit-nic.
EOF
}

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

DRY=0 START=1
NAME="" MGMT_IP="" GATEWAY="" SSH_KEY="" MGMT_NET="" TRANSIT_NET="" OVA=""
CORES=8 MEM=16384 DISK="64G" CIUSER="ubuntu" DNS="" MGMT_NIC="ens160" TRANSIT_NIC="ens192"
DS="" FOLDER="" POOL=""

case "${1:-}" in -h | --help | help | "") usage; exit 0 ;; create) shift ;; *) usage >&2; exit 2 ;; esac
while [ $# -gt 0 ]; do
	case "$1" in
	--name) NAME=${2:?}; shift 2 ;;
	--mgmt-ip) MGMT_IP=${2:?}; shift 2 ;;
	--gateway) GATEWAY=${2:?}; shift 2 ;;
	--ssh-key-file) SSH_KEY=${2:?}; shift 2 ;;
	--mgmt-network) MGMT_NET=${2:?}; shift 2 ;;
	--transit-network) TRANSIT_NET=${2:?}; shift 2 ;;
	--ova) OVA=${2:?}; shift 2 ;;
	--datastore) DS=${2:?}; shift 2 ;;
	--folder) FOLDER=${2:?}; shift 2 ;;
	--pool) POOL=${2:?}; shift 2 ;;
	--cores) CORES=${2:?}; shift 2 ;;
	--memory) MEM=${2:?}; shift 2 ;;
	--disk) DISK=${2:?}; shift 2 ;;
	--user) CIUSER=${2:?}; shift 2 ;;
	--dns) DNS=${2:?}; shift 2 ;;
	--mgmt-nic) MGMT_NIC=${2:?}; shift 2 ;;
	--transit-nic) TRANSIT_NIC=${2:?}; shift 2 ;;
	--no-start) START=0; shift ;;
	--dry-run) DRY=1; shift ;;
	-h | --help) usage; exit 0 ;;
	*) die "unknown option: $1" ;;
	esac
done

missing=""
for v in NAME MGMT_IP GATEWAY SSH_KEY MGMT_NET TRANSIT_NET; do
	[ -n "${!v}" ] || missing="$missing --$(printf '%s' "$v" | tr 'A-Z_' 'a-z-')"
done
[ -z "$missing" ] || die "missing:$missing"
[ -r "$SSH_KEY" ] || die "cannot read $SSH_KEY"
command -v base64 >/dev/null || die "missing tool: base64"
if [ "$DRY" != 1 ]; then
	command -v govc >/dev/null || die "missing tool: govc"
	: "${GOVC_URL:?GOVC_URL is not set}" "${GOVC_USERNAME:?GOVC_USERNAME is not set}" "${GOVC_PASSWORD:?GOVC_PASSWORD is not set}"
fi

if [ -z "$OVA" ]; then
	rel=26.04
	if ! curl -sfI "https://cloud-images.ubuntu.com/releases/$rel/release/ubuntu-$rel-server-cloudimg-amd64.ova" >/dev/null 2>&1; then
		printf 'warning: Ubuntu 26.04 is not published; using 24.04. The installers need --force-os (unsupported).\n' >&2
		rel=24.04
	fi
	OVA="https://cloud-images.ubuntu.com/releases/$rel/release/ubuntu-$rel-server-cloudimg-amd64.ova"
fi

run() {
	if [ "$DRY" = 1 ]; then printf 'DRY govc %s\n' "$*" >&2; else govc "$@"; fi
}

gopts=()
[ -n "$DS" ] && gopts+=(-ds "$DS")
[ -n "$FOLDER" ] && gopts+=(-folder "$FOLDER")
[ -n "$POOL" ] && gopts+=(-pool "$POOL")

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT
case "$OVA" in
http://* | https://*)
	if [ "$DRY" = 1 ]; then printf 'DRY curl -fLo ova %s\n' "$OVA" >&2; else curl -fL -o "$workdir/image.ova" "$OVA"; fi
	OVA_FILE="$workdir/image.ova"
	;;
*) OVA_FILE=$OVA ;;
esac

# Network mapping for the single NIC of the OVA goes to the MGMT port group.
opts="$workdir/options.json"
if [ "$DRY" = 1 ]; then
	printf 'DRY govc import.spec %s > options.json (set Name and NetworkMapping to %s)\n' "$OVA_FILE" "$MGMT_NET" >&2
else
	govc import.spec "$OVA_FILE" | jq --arg n "$NAME" --arg net "$MGMT_NET" \
		'.Name = $n | (.NetworkMapping[0].Network) = $net | .PowerOn = false | .MarkAsTemplate = false' >"$opts"
fi
run import.ova ${gopts[@]+"${gopts[@]}"} -options="$opts" "$OVA_FILE"
run vm.change -vm "$NAME" -c "$CORES" -m "$MEM"
run vm.disk.change -vm "$NAME" -size "$DISK"
run vm.network.add -vm "$NAME" -net "$TRANSIT_NET" -net.adapter vmxnet3

dns_line=""
[ -n "$DNS" ] && dns_line="
      nameservers:
        addresses: [$DNS]"
metadata=$(
	cat <<EOF
instance-id: $NAME
local-hostname: $NAME
network:
  version: 2
  ethernets:
    $MGMT_NIC:
      addresses: [$MGMT_IP]
      routes:
        - to: default
          via: $GATEWAY$dns_line
    $TRANSIT_NIC:
      dhcp4: false
EOF
)
userdata=$(
	cat <<EOF
#cloud-config
users:
  - name: $CIUSER
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - $(head -n 1 "$SSH_KEY")
package_update: false
EOF
)
b64() { printf '%s' "$1" | base64 -w0; }
run vm.change -vm "$NAME" \
	-e "guestinfo.metadata=$(b64 "$metadata")" -e "guestinfo.metadata.encoding=base64" \
	-e "guestinfo.userdata=$(b64 "$userdata")" -e "guestinfo.userdata.encoding=base64"
if [ "$START" = 1 ]; then
	run vm.power -on "$NAME"
	[ "$DRY" = 1 ] || govc vm.ip -wait 10m "$NAME" >/dev/null
fi
printf 'VM %s created (UNTESTED path)\n' "$NAME"
