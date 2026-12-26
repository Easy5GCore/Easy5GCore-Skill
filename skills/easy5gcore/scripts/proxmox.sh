#!/usr/bin/env bash
# Create an Easy5GCore VM, and run commands in it, through the Proxmox VE API with an API token.
# Runs on the operator's machine. Needs bash, curl, jq. Never prints the token or the password.
set -euo pipefail

usage() {
	cat <<'EOF'
Usage:
  proxmox.sh image  --node NODE [--storage local] [--release 26.04] [--dry-run]
  proxmox.sh create --node NODE --name NAME --mgmt-ip CIDR --gateway IP
                    --ssh-key-file FILE --bridge vmbr0 --transit-vlan VLAN
                    [--vmid ID] [--storage local-lvm] [--image-storage local]
                    [--release 26.04] [--cores 8] [--memory 16384] [--disk 64G]
                    [--user ubuntu] [--dns 192.0.2.53] [--transit-mtu N]
                    [--queues 8] [--no-start] [--wait-ssh] [--dry-run]
  proxmox.sh guest-exec --node NODE --vmid ID [--out FILE] [--stdin-file FILE]
                    [--timeout 900] [--dry-run] -- COMMAND [ARG...]

Environment (never pass secrets as arguments):
  PVE_URL        API base, for example https://pve.example.net:8006
  PVE_API_TOKEN  USER@REALM!TOKENID=SECRET   (sent as: Authorization: PVEAPIToken=...)
  PVE_CACERT     optional CA file for the API; without it use --insecure
  VM_PASSWORD    optional console password for the cloud-init user (leave unset to use SSH keys only)

Options:
  --insecure     accept any API certificate (labs only)
  --dry-run      print every API call (token and password masked) and change nothing

Commands:
  image   download the Ubuntu cloud image into the import storage (needs content type "import" on --storage)
  create  create the VM from that image with cloud-init, a MGMT NIC (net0) and a transit NIC (net1, tagged), start it
  guest-exec  run COMMAND as root inside the VM through the QEMU guest agent (POST .../agent/exec, then
          .../agent/exec-status), no SSH. Needs qemu-guest-agent running in the guest (agent=1 is set by create).
          --out FILE writes the command's standard output to FILE (mode 600) instead of printing it: use it for
          anything secret (an owner code, the ePDG switchover key). --stdin-file FILE sends FILE as the
          command's standard input (for example the ePDG pair key to 'pair.sh keys --pair-key-file -'); it is
          never printed. Exits with the command's exit code.

Image: Ubuntu 26.04 LTS. If that release is not published, the script tries 24.04 and says so:
the products' installers refuse any release but 26.04 unless you pass --force-os (unsupported).
The transit NIC is net1; inside the guest it is usually named ens19.
EOF
}

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing tool: $1"; }

DRY=0 INSECURE=0
NODE="" NAME="" MGMT_IP="" GATEWAY="" SSH_KEY="" BRIDGE="" VLAN="" VMID=""
STORAGE="local-lvm" IMG_STORAGE="local" RELEASE="26.04" CORES=8 MEM=16384 DISK="64G"
CIUSER="ubuntu" DNS="" TMTU="" QUEUES=8 START=1 WAITSSH=0
OUT="" STDIN_FILE="" TIMEOUT=900 GCMD=()

cmd="${1:-}"
case "$cmd" in -h | --help | help | "") usage; exit 0 ;; image | create | guest-exec) shift ;; *) usage >&2; exit 2 ;; esac
while [ $# -gt 0 ]; do
	case "$1" in
	--node) NODE=${2:?}; shift 2 ;;
	--name) NAME=${2:?}; shift 2 ;;
	--mgmt-ip) MGMT_IP=${2:?}; shift 2 ;;
	--gateway) GATEWAY=${2:?}; shift 2 ;;
	--ssh-key-file) SSH_KEY=${2:?}; shift 2 ;;
	--bridge) BRIDGE=${2:?}; shift 2 ;;
	--transit-vlan) VLAN=${2:?}; shift 2 ;;
	--vmid) VMID=${2:?}; shift 2 ;;
	--storage)
		STORAGE=${2:?}
		IMG_STORAGE=${2}
		shift 2
		;;
	--image-storage) IMG_STORAGE=${2:?}; shift 2 ;;
	--release) RELEASE=${2:?}; shift 2 ;;
	--cores) CORES=${2:?}; shift 2 ;;
	--memory) MEM=${2:?}; shift 2 ;;
	--disk) DISK=${2:?}; shift 2 ;;
	--user) CIUSER=${2:?}; shift 2 ;;
	--dns) DNS=${2:?}; shift 2 ;;
	--transit-mtu) TMTU=${2:?}; shift 2 ;;
	--queues) QUEUES=${2:?}; shift 2 ;;
	--no-start) START=0; shift ;;
	--wait-ssh) WAITSSH=1; shift ;;
	--out) OUT=${2:?}; shift 2 ;;
	--stdin-file) STDIN_FILE=${2:?}; shift 2 ;;
	--timeout) TIMEOUT=${2:?}; shift 2 ;;
	--insecure) INSECURE=1; shift ;;
	--dry-run) DRY=1; shift ;;
	--)
		shift
		GCMD=("$@")
		break
		;;
	-h | --help) usage; exit 0 ;;
	*) die "unknown option: $1" ;;
	esac
done

need curl
need jq
[ -n "${PVE_URL:-}" ] || die "PVE_URL is not set"
[ -n "${PVE_API_TOKEN:-}" ] || die "PVE_API_TOKEN is not set"
[ -n "$NODE" ] || die "--node is required"
PVE_URL=${PVE_URL%/}

CURL_TLS=()
if [ "$INSECURE" = 1 ]; then CURL_TLS=(-k); elif [ -n "${PVE_CACERT:-}" ]; then CURL_TLS=(--cacert "$PVE_CACERT"); fi

# api METHOD PATH [curl form args...]: prints the JSON "data" member.
api() {
	local method=$1 path=$2
	shift 2
	if [ "$DRY" = 1 ]; then
		local shown=() a
		for a in "$@"; do
			case "$a" in cipassword=*) shown+=("cipassword=****") ;; input-data=*) shown+=("input-data=****") ;; *) shown+=("$a") ;; esac
		done
		printf 'DRY %s %s/api2/json%s %s\n' "$method" "$PVE_URL" "$path" "${shown[*]:-}" >&2
		if [ "$method" = GET ] && [ "$path" = /cluster/nextid ]; then echo 9999; else echo '"UPID:dry-run"'; fi
		return 0
	fi
	local hdr
	hdr=$(mktemp)
	chmod 600 "$hdr"
	printf 'header = "Authorization: PVEAPIToken=%s"\n' "$PVE_API_TOKEN" >"$hdr"
	local out rc=0
	out=$(curl -sS --fail-with-body "${CURL_TLS[@]}" -K "$hdr" -X "$method" "$PVE_URL/api2/json$path" "$@") || rc=$?
	rm -f "$hdr"
	if [ "$rc" -ne 0 ]; then
		printf 'API %s %s failed (curl %s): %s\n' "$method" "$path" "$rc" "$(printf '%s' "$out" | head -c 300)" >&2
		exit 1
	fi
	printf '%s' "$out" | jq -c '.data'
}

# wait_task UPID: poll the task until it stops.
wait_task() {
	local upid=${1//\"/} st
	[ "$DRY" = 1 ] && return 0
	for _ in $(seq 1 360); do
		st=$(api GET "/nodes/$NODE/tasks/$(printf '%s' "$upid" | jq -sRr @uri)/status")
		if [ "$(printf '%s' "$st" | jq -r .status)" = stopped ]; then
			[ "$(printf '%s' "$st" | jq -r .exitstatus)" = OK ] || die "task failed: $(printf '%s' "$st" | jq -r .exitstatus)"
			return 0
		fi
		sleep 5
	done
	die "task timed out: $upid"
}

# pick_release: print "release" and the image file name, falling back to 24.04.
pick_release() {
	local r
	for r in "$RELEASE" 24.04; do
		if curl -sfI "https://cloud-images.ubuntu.com/releases/$r/release/ubuntu-$r-server-cloudimg-amd64.img" >/dev/null 2>&1; then
			[ "$r" = "$RELEASE" ] || printf 'warning: Ubuntu %s is not published; using %s. The installers need --force-os (unsupported).\n' "$RELEASE" "$r" >&2
			printf '%s' "$r"
			return 0
		fi
	done
	[ "$DRY" = 1 ] && { printf '%s' "$RELEASE"; return 0; }
	die "no Ubuntu cloud image found for $RELEASE or 24.04"
}

do_image() {
	local r file url sums sum
	r=$(pick_release)
	file="ubuntu-$r-server-cloudimg-amd64"
	url="https://cloud-images.ubuntu.com/releases/$r/release/$file.img"
	sum=""
	if [ "$DRY" != 1 ]; then
		sums=$(curl -sf "https://cloud-images.ubuntu.com/releases/$r/release/SHA256SUMS" || true)
		sum=$(printf '%s\n' "$sums" | awk -v f="*$file.img" '$2 == f {print $1}')
	fi
	# Proxmox import content accepts qcow2, so the .img (a qcow2 file) is stored as .qcow2.
	local args=(--data-urlencode "content=import" --data-urlencode "filename=$file.qcow2" --data-urlencode "url=$url")
	[ -n "$sum" ] && args+=(--data-urlencode "checksum=$sum" --data-urlencode "checksum-algorithm=sha256")
	local upid
	upid=$(api POST "/nodes/$NODE/storage/$IMG_STORAGE/download-url" "${args[@]}")
	wait_task "$upid"
	printf '%s:import/%s.qcow2\n' "$IMG_STORAGE" "$file"
}

do_create() {
	local missing=""
	[ -n "$NAME" ] || missing="$missing --name"
	[ -n "$MGMT_IP" ] || missing="$missing --mgmt-ip"
	[ -n "$GATEWAY" ] || missing="$missing --gateway"
	[ -n "$SSH_KEY" ] || missing="$missing --ssh-key-file"
	[ -n "$BRIDGE" ] || missing="$missing --bridge"
	[ -n "$VLAN" ] || missing="$missing --transit-vlan"
	[ -z "$missing" ] || die "missing:$missing"
	[ -r "$SSH_KEY" ] || die "cannot read $SSH_KEY"
	case "$MGMT_IP" in */*) ;; *) die "--mgmt-ip needs a prefix length, for example 192.0.2.11/24" ;; esac
	local r volid
	r=$(pick_release)
	volid="$IMG_STORAGE:import/ubuntu-$r-server-cloudimg-amd64.qcow2"
	if [ "$DRY" != 1 ] && ! api GET "/nodes/$NODE/storage/$IMG_STORAGE/content?content=import" | jq -e --arg v "$volid" '.[] | select(.volid == $v)' >/dev/null; then
		die "image $volid is not in the storage: run 'proxmox.sh image' first"
	fi
	if [ -z "$VMID" ]; then VMID=$(api GET /cluster/nextid | tr -d '"'); fi
	# The sshkeys field is URL-encoded once by Proxmox's own rule, then by curl.
	local keyenc
	keyenc=$(jq -sRr @uri <"$SSH_KEY")
	local net1="virtio,bridge=$BRIDGE,tag=$VLAN,queues=$QUEUES"
	[ -n "$TMTU" ] && net1="$net1,mtu=$TMTU"
	local args=(
		--data-urlencode "vmid=$VMID" --data-urlencode "name=$NAME" --data-urlencode "ostype=l26"
		--data-urlencode "cpu=host" --data-urlencode "cores=$CORES" --data-urlencode "memory=$MEM"
		--data-urlencode "scsihw=virtio-scsi-single"
		--data-urlencode "net0=virtio,bridge=$BRIDGE" --data-urlencode "net1=$net1"
		--data-urlencode "serial0=socket" --data-urlencode "vga=serial0" --data-urlencode "agent=1" --data-urlencode "onboot=1"
		--data-urlencode "scsi0=$STORAGE:0,import-from=$volid,discard=on,iothread=1"
		--data-urlencode "ide2=$STORAGE:cloudinit" --data-urlencode "boot=order=scsi0"
		--data-urlencode "ciuser=$CIUSER" --data-urlencode "sshkeys=$keyenc"
		--data-urlencode "ipconfig0=ip=$MGMT_IP,gw=$GATEWAY" --data-urlencode "ciupgrade=0"
	)
	[ -n "$DNS" ] && args+=(--data-urlencode "nameserver=$DNS")
	[ -n "${VM_PASSWORD:-}" ] && args+=(--data-urlencode "cipassword=$VM_PASSWORD")
	local upid
	upid=$(api POST "/nodes/$NODE/qemu" "${args[@]}")
	wait_task "$upid"
	upid=$(api PUT "/nodes/$NODE/qemu/$VMID/resize" --data-urlencode "disk=scsi0" --data-urlencode "size=$DISK")
	[ "$DRY" = 1 ] || { [ "$upid" = null ] || wait_task "$upid"; }
	if [ "$START" = 1 ]; then
		upid=$(api POST "/nodes/$NODE/qemu/$VMID/status/start")
		wait_task "$upid"
	fi
	printf 'VM %s (%s) created on %s\n' "$VMID" "$NAME" "$NODE"
	if [ "$WAITSSH" = 1 ] && [ "$START" = 1 ] && [ "$DRY" != 1 ]; then
		local host=${MGMT_IP%%/*}
		for _ in $(seq 1 60); do
			if (exec 3<>"/dev/tcp/$host/22") 2>/dev/null; then printf 'SSH answers on %s\n' "$host"; return 0; fi
			sleep 5
		done
		die "SSH did not answer on $host within 5 minutes"
	fi
}

# do_guest_exec: run GCMD in the guest through the agent; stdout to OUT (mode 600) or the terminal.
do_guest_exec() {
	[ -n "$VMID" ] || die "--vmid is required"
	[ "${#GCMD[@]}" -gt 0 ] || die "give the command after --"
	local args=() a
	for a in "${GCMD[@]}"; do args+=(--data-urlencode "command=$a"); done
	if [ -n "$STDIN_FILE" ]; then
		[ -r "$STDIN_FILE" ] || die "cannot read $STDIN_FILE"
		args+=(--data-urlencode "input-data@$STDIN_FILE")
	fi
	local res pid
	res=$(api POST "/nodes/$NODE/qemu/$VMID/agent/exec" "${args[@]}")
	[ "$DRY" = 1 ] && { printf 'DRY then GET /nodes/%s/qemu/%s/agent/exec-status?pid=PID until exited\n' "$NODE" "$VMID" >&2; return 0; }
	pid=$(printf '%s' "$res" | jq -r '.pid // empty')
	[ -n "$pid" ] || die "the guest agent did not start the command (is qemu-guest-agent running in the VM?)"
	local st end=$((SECONDS + TIMEOUT))
	while :; do
		st=$(api GET "/nodes/$NODE/qemu/$VMID/agent/exec-status?pid=$pid")
		[ "$(printf '%s' "$st" | jq -r '.exited // 0')" = 1 ] && break
		[ "$SECONDS" -lt "$end" ] || die "the command did not finish within $TIMEOUT s (pid $pid)"
		sleep 2
	done
	local code
	code=$(printf '%s' "$st" | jq -r '.exitcode // 1')
	if [ -n "$OUT" ]; then
		(umask 077 && printf '%s' "$st" | jq -j '."out-data" // ""' >"$OUT")
		printf 'exit %s; standard output saved to %s (mode 600, %s bytes)\n' "$code" "$OUT" "$(wc -c <"$OUT" | tr -d ' ')" >&2
	else
		printf '%s' "$st" | jq -j '."out-data" // ""'
	fi
	printf '%s' "$st" | jq -j '."err-data" // ""' >&2
	[ "$(printf '%s' "$st" | jq -r '."out-truncated" // 0')" = 1 ] && printf 'warning: the output was truncated by the guest agent\n' >&2
	return "$code"
}

case "$cmd" in
image) do_image ;;
create) do_create ;;
guest-exec) do_guest_exec ;;
esac
