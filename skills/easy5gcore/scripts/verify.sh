#!/usr/bin/env bash
# Read-only verification of an Easy5GCore cluster through the product APIs. Prints PASS / FAIL / WARN / SKIP.
# Tokens come from environment variables, never from arguments, and are never printed.
set -euo pipefail

usage() {
	cat <<'EOF'
Usage: verify.sh [--core-a URL] [--core-b URL] [--ims-a URL] [--ims-b URL] [--dns-a URL] [--dns-b URL]
                 [--epdg-a URL] [--epdg-b URL] [--epdg-api URL] [--lookup NAME@SERVER] [--insecure]

URLs are API roots such as https://192.0.2.11:8443/api/v1 .
--epdg-a / --epdg-b are the ePDG nodes' public role ports, for example http://192.0.2.31:7846 .
--epdg-api is the ePDG's read-only API on its floating address, for example http://10.10.52.30:8080 .
--lookup NAME@SERVER runs one dig, for example --lookup smf.5gc.mnc001.mcc001.3gppnetwork.org@10.10.57.31 .

Environment: EASY_CORE_TOKEN, EASY_IMS_TOKEN, EASY_DNS_TOKEN (API tokens), EASY_CACERT (CA file).
Every call is a GET, except IMS POST /packet-core/checks, which only probes.
Exit status: 0 when nothing failed, 1 otherwise.
EOF
}

CORE_A="" CORE_B="" IMS_A="" IMS_B="" DNS_A="" DNS_B="" EPDG_A="" EPDG_B="" EPDG_API="" LOOKUP="" INSECURE=0
while [ $# -gt 0 ]; do
	case "$1" in
	--core-a) CORE_A=${2:?}; shift 2 ;;
	--core-b) CORE_B=${2:?}; shift 2 ;;
	--ims-a) IMS_A=${2:?}; shift 2 ;;
	--ims-b) IMS_B=${2:?}; shift 2 ;;
	--dns-a) DNS_A=${2:?}; shift 2 ;;
	--dns-b) DNS_B=${2:?}; shift 2 ;;
	--epdg-a) EPDG_A=${2:?}; shift 2 ;;
	--epdg-b) EPDG_B=${2:?}; shift 2 ;;
	--epdg-api) EPDG_API=${2:?}; shift 2 ;;
	--lookup) LOOKUP=${2:?}; shift 2 ;;
	--insecure) INSECURE=1; shift ;;
	-h | --help) usage; exit 0 ;;
	*) printf 'unknown option: %s\n' "$1" >&2; exit 2 ;;
	esac
done
for t in curl jq; do command -v "$t" >/dev/null 2>&1 || { printf 'missing tool: %s\n' "$t" >&2; exit 2; }; done

TLS=()
if [ -n "${EASY_CACERT:-}" ]; then TLS=(--cacert "$EASY_CACERT"); elif [ "$INSECURE" = 1 ]; then TLS=(-k); fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
chmod 700 "$tmp"
FAILS=0
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; FAILS=$((FAILS + 1)); }
warn() { printf 'WARN  %s\n' "$*"; }
ok() { if [ "$1" = true ]; then pass "$2"; else fail "$3"; fi; }
skip() { printf 'SKIP  %s\n' "$*"; }

# get URL TOKEN_VAR_NAME [METHOD]: JSON body on stdout, empty on error.
get() {
	local url=$1 var=$2 method=${3:-GET} h="$tmp/h"
	umask 077
	if [ -n "$var" ] && [ -n "${!var:-}" ]; then
		printf 'header = "Authorization: Bearer %s"\n' "${!var}" >"$h"
	else
		: >"$h"
	fi
	curl -sS --fail-with-body --max-time 20 "${TLS[@]}" -K "$h" -X "$method" "$url" 2>/dev/null || true
}

check_role() { # LABEL URL (public role endpoint)
	local label=$1 url=$2 out
	out=$(get "$url" "")
	if ! printf '%s' "$out" | jq -e . >/dev/null 2>&1; then fail "$label: no answer on $url"; return; fi
	printf '%s' "$out" | jq -r --arg l "$label" '"INFO  \($l): role=\(.role // "?") node=\(.node // "?") paired=\(.paired // "?")"'
	if [ "$(printf '%s' "$out" | jq -r '.paired')" != true ]; then warn "$label: not paired (a single node)"; fi
	ROLES+=("$(printf '%s' "$out" | jq -r '.role')")
	if [ "$(printf '%s' "$out" | jq -r '.peer_lost // false')" = true ]; then fail "$label: peer lost"; fi
	if [ "$(printf '%s' "$out" | jq -r '.healthy // true')" = false ]; then fail "$label: not healthy"; fi
}

pair_roles() { # LABEL: one active and one standby in ROLES
	local label=$1 act=0 stb=0 r
	for r in "${ROLES[@]}"; do
		[ "$r" = active ] && act=$((act + 1))
		[ "$r" = standby ] && stb=$((stb + 1))
	done
	if [ ${#ROLES[@]} -eq 2 ]; then
		if [ "$act" = 1 ] && [ "$stb" = 1 ]; then pass "$label pair: one active, one standby"; else fail "$label pair: roles are ${ROLES[*]}"; fi
	elif [ ${#ROLES[@]} -eq 1 ]; then
		pass "$label: single node answers (${ROLES[0]})"
	fi
}

for name in core ims dns epdg; do
	case "$name" in core) urls="$CORE_A $CORE_B" ;; ims) urls="$IMS_A $IMS_B" ;; dns) urls="$DNS_A $DNS_B" ;; epdg) urls="$EPDG_A $EPDG_B" ;; esac
	ROLES=()
	any=0
	for u in $urls; do
		any=1
		check_role "$name ${u#*//}" "${u%/}/ha/role"
	done
	if [ "$any" = 1 ]; then pair_roles "$name"; else skip "$name role (no URL given)"; fi
done

if [ -n "$CORE_A$CORE_B" ]; then
	C=${CORE_A:-$CORE_B}
	C=${C%/}
	out=$(get "$C/ha/cluster" EASY_CORE_TOKEN)
	if printf '%s' "$out" | jq -e .pairs >/dev/null 2>&1; then
		printf '%s' "$out" | jq -r '.pairs[] | "INFO  cluster \(.kind): state=\(.state) active=\(.active // "-") floating=\(.floating|length) switch=\(.switch.available)"'
		bad=$(printf '%s' "$out" | jq -r '[.pairs[] | select(.state != "ok")] | map(.kind + "=" + .state) | join(", ")')
		ok "$([ -z "$bad" ] && echo true || echo false)" "cluster: every pair state ok" "cluster: pairs not ok: $bad"
		n=$(printf '%s' "$out" | jq '.bgp | length')
		nb=$(printf '%s' "$out" | jq '[.bgp[] | select(.state != "Established")] | length')
		if [ "$n" = 0 ]; then fail "cluster: no BGP sessions listed"; elif [ "$nb" = 0 ]; then pass "cluster: all $n BGP sessions Established"; else fail "cluster: $nb of $n BGP sessions not Established"; fi
	else fail "core /ha/cluster did not answer (token set? EASY_CORE_TOKEN)"; fi

	out=$(get "$C/core/status" EASY_CORE_TOKEN)
	if printf '%s' "$out" | jq -e .deployed >/dev/null 2>&1; then
		ok "$(printf '%s' "$out" | jq -r .deployed)" "core: plan deployed" "core: not deployed"
		down=$(printf '%s' "$out" | jq -r '[.nfs[] | select(.enabled and .active_state != "active") | .nf] | join(", ")')
		ok "$([ -z "$down" ] && echo true || echo false)" "core: every enabled NF active" "core: NFs not active: $down"
	else skip "core /core/status (on a standby node the API answers 503: use the active node)"; fi

	out=$(get "$C/easydns" EASY_CORE_TOKEN)
	if printf '%s' "$out" | jq -e .adopted >/dev/null 2>&1; then
		printf '%s' "$out" | jq -r '"INFO  easydns: state=\(.state) adopted=\(.adopted) core_paired=\(.core_paired)"'
		ok "$(printf '%s' "$out" | jq -r .adopted)" "easydns: owned by the core" "easydns: not adopted"
	else skip "core /easydns"; fi
else skip "core checks (no --core-a/--core-b)"; fi

if [ -n "$IMS_A$IMS_B" ]; then
	I=${IMS_A:-$IMS_B}
	I=${I%/}
	out=$(get "$I/ims/health" EASY_IMS_TOKEN)
	if printf '%s' "$out" | jq -e .deployed >/dev/null 2>&1; then
		ok "$(printf '%s' "$out" | jq -r .deployed)" "ims: deployed" "ims: not deployed"
	else skip "ims /ims/health (use the active node and set EASY_IMS_TOKEN)"; fi
	out=$(get "$I/packet-core/checks" EASY_IMS_TOKEN POST)
	if printf '%s' "$out" | jq -e .status >/dev/null 2>&1; then
		st=$(printf '%s' "$out" | jq -r .status)
		case "$st" in Ready) pass "ims packet-core checks: Ready" ;; Ready*) warn "ims packet-core checks: $st" ;; *) fail "ims packet-core checks: $st" ;; esac
	else skip "ims /packet-core/checks"; fi
else skip "ims checks (no --ims-a/--ims-b)"; fi

if [ -n "$DNS_A$DNS_B" ]; then
	D=${DNS_A:-$DNS_B}
	D=${D%/}
	out=$(get "$D/dns/status" EASY_DNS_TOKEN)
	if printf '%s' "$out" | jq -e .deployed >/dev/null 2>&1; then
		ok "$(printf '%s' "$out" | jq -r '.deployed and (.pending | not)')" "dns: deployed, nothing pending" "dns: not deployed or a deploy is pending"
	else skip "dns /dns/status (use the active node and set EASY_DNS_TOKEN)"; fi
else skip "dns checks (no --dns-a/--dns-b)"; fi

if [ -n "$EPDG_API" ]; then
	out=$(get "${EPDG_API%/}/api/v1/status" "")
	if printf '%s' "$out" | jq -e . >/dev/null 2>&1; then pass "epdg: API answers on the floating address"; else fail "epdg: no answer on ${EPDG_API}/api/v1/status"; fi
else skip "epdg API (no --epdg-api)"; fi

if [ -n "$LOOKUP" ]; then
	if command -v dig >/dev/null 2>&1; then
		ans=$(dig +short +time=2 +tries=1 "@${LOOKUP#*@}" "${LOOKUP%@*}" A || true)
		ok "$([ -n "$ans" ] && echo true || echo false)" "dns lookup ${LOOKUP%@*}: $ans" "dns lookup ${LOOKUP%@*}: no answer"
	else skip "dig is not installed"; fi
fi

printf '\n%s check(s) failed\n' "$FAILS"
[ "$FAILS" = 0 ]
