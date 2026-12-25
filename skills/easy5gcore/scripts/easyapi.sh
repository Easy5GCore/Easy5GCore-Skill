#!/usr/bin/env bash
# Small client for the Easy5GCore product APIs (EasyOpen5GS, EasyIMS, EasyDNS). curl + jq only.
# Secrets come from environment variables or files, never from arguments, and are never printed.
set -euo pipefail

usage() {
	cat <<'EOF'
Usage:
  easyapi.sh setup   BASE_URL USERNAME TOKEN_FILE   first administrator, then an API token saved to TOKEN_FILE
  easyapi.sh login   BASE_URL USERNAME TOKEN_FILE   sign in, then make an API token saved to TOKEN_FILE
  easyapi.sh call    METHOD BASE_URL PATH [BODY_FILE|-]   one API call (prints the response body)
  easyapi.sh job     BASE_URL JOB_ID                wait for a job; prints each new step; exit 1 if it fails
  easyapi.sh confirm BASE_URL [--reach HOST:PORT]    wait for a pending network transaction, check the host
                                                     still answers, then confirm it (the 180 s rule)

BASE_URL is the API root, for example https://192.0.2.11:8443/api/v1 .

Environment:
  EASY_SETUP_TOKEN   the one-time setup token (setup only)
  EASY_PASSWORD      the administrator password (setup, login)
  EASY_TOKEN         API token for call, job, confirm (or EASY_TOKEN_FILE=path to a file holding it)
  EASY_CACERT        CA file to trust; without it the script uses -k only when EASY_INSECURE=1
  EASY_INSECURE      1 = accept any certificate (first contact, labs)
EOF
}

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
for t in curl jq; do command -v "$t" >/dev/null 2>&1 || die "missing tool: $t"; done

TLS=()
if [ -n "${EASY_CACERT:-}" ]; then TLS=(--cacert "$EASY_CACERT"); elif [ "${EASY_INSECURE:-0}" = 1 ]; then TLS=(-k); fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
chmod 700 "$tmp"

token() {
	if [ -n "${EASY_TOKEN:-}" ]; then printf '%s' "$EASY_TOKEN"
	elif [ -n "${EASY_TOKEN_FILE:-}" ]; then tr -d '\n' <"$EASY_TOKEN_FILE"
	else die "set EASY_TOKEN or EASY_TOKEN_FILE"; fi
}

# req METHOD URL [BODYFILE]: uses the bearer token from token(); header goes through a mode-600 file.
req() {
	local m=$1 u=$2 b=${3:-}
	local h="$tmp/h"
	umask 077
	printf 'header = "Authorization: Bearer %s"\n' "$(token)" >"$h"
	if [ -n "$b" ]; then
		curl -sS --fail-with-body "${TLS[@]}" -K "$h" -X "$m" -H 'Content-Type: application/json' --data-binary "@$b" "$u"
	else
		curl -sS --fail-with-body "${TLS[@]}" -K "$h" -X "$m" "$u"
	fi
}

mint() { # BASE TOKEN_FILE JAR CSRF: makes an API token with the signed-in session
	local base=$1 out=$2 jar=$3 csrf=$4
	local body="$tmp/tok.json"
	umask 077
	printf '{"name":"easy5gcore-skill"}' >"$body"
	curl -sS --fail-with-body "${TLS[@]}" -b "$jar" -H "X-CSRF-Token: $csrf" -H 'Content-Type: application/json' \
		--data-binary "@$body" "$base/tokens" >"$tmp/tok.out"
	jq -er '.token // .secret // .value' "$tmp/tok.out" >"$out" || die "the token answer had no token field: check the product's /tokens response"
	chmod 600 "$out"
	printf 'token saved to %s (mode 600)\n' "$out"
}

cmd=${1:-}
case "$cmd" in
-h | --help | help | "") usage; exit 0 ;;
setup)
	base=${2:?}; user=${3:?}; out=${4:?}
	: "${EASY_SETUP_TOKEN:?EASY_SETUP_TOKEN is not set}" "${EASY_PASSWORD:?EASY_PASSWORD is not set}"
	jq -n --arg t "$EASY_SETUP_TOKEN" --arg u "$user" --arg p "$EASY_PASSWORD" \
		'{setup_token: $t, username: $u, password: $p}' >"$tmp/body.json"
	curl -sS --fail-with-body "${TLS[@]}" -c "$tmp/jar" -H 'Content-Type: application/json' \
		--data-binary "@$tmp/body.json" "$base/setup/admin" >"$tmp/resp.json"
	csrf=$(curl -sS "${TLS[@]}" -b "$tmp/jar" "$base/auth/me" | jq -r '.csrf_token // .me.csrf_token // empty')
	mint "$base" "$out" "$tmp/jar" "$csrf"
	;;
login)
	base=${2:?}; user=${3:?}; out=${4:?}
	: "${EASY_PASSWORD:?EASY_PASSWORD is not set}"
	jq -n --arg u "$user" --arg p "$EASY_PASSWORD" '{username: $u, password: $p}' >"$tmp/body.json"
	curl -sS --fail-with-body "${TLS[@]}" -c "$tmp/jar" -H 'Content-Type: application/json' \
		--data-binary "@$tmp/body.json" "$base/auth/login" >"$tmp/resp.json"
	[ "$(jq -r .status "$tmp/resp.json")" = signed_in ] || die "login did not finish (MFA step? use the product's /auth/login/totp)"
	csrf=$(jq -r '.me.csrf_token' "$tmp/resp.json")
	mint "$base" "$out" "$tmp/jar" "$csrf"
	;;
call)
	m=${2:?}; base=${3:?}; path=${4:?}; body=${5:-}
	if [ "$body" = "-" ]; then cat >"$tmp/stdin.json"; body="$tmp/stdin.json"; fi
	req "$m" "$base$path" "$body"
	;;
job)
	base=${2:?}; id=${3:?}
	seen=0
	for _ in $(seq 1 1800); do
		req GET "$base/jobs/$id" >"$tmp/job.json"
		n=$(jq '.steps | length' "$tmp/job.json")
		if [ "$n" -gt "$seen" ]; then
			jq -r --argjson s "$seen" '.steps[$s:][] | "\(.status // "") | \(.name // .title // "")"' "$tmp/job.json"
			seen=$n
		fi
		st=$(jq -r .status "$tmp/job.json")
		case "$st" in
		running | queued | pending) sleep 2 ;;
		succeeded | success | done) printf 'job %s: %s\n' "$id" "$st"; exit 0 ;;
		*) printf 'job %s: %s: %s\n' "$id" "$st" "$(jq -r '.error // ""' "$tmp/job.json")" >&2; exit 1 ;;
		esac
	done
	die "job $id still running after an hour"
	;;
confirm)
	base=${2:?}; reach=""
	[ "${3:-}" = "--reach" ] && reach=${4:?}
	for _ in $(seq 1 120); do
		req GET "$base/network/transactions" >"$tmp/tx.json" || true
		id=$(jq -r '(if type == "array" then . else (.transactions // .items // []) end)
			| map(select(.status == "pending")) | .[0].id // empty' "$tmp/tx.json" 2>/dev/null || true)
		if [ -n "$id" ]; then
			if [ -n "$reach" ]; then
				host=${reach%:*}; port=${reach##*:}
				(exec 3<>"/dev/tcp/$host/$port") 2>/dev/null || die "cannot reach $reach: not confirming, the change will revert"
			fi
			printf '{}' >"$tmp/empty.json"
			req POST "$base/network/transactions/$id/confirm" "$tmp/empty.json" >/dev/null
			printf 'confirmed network transaction %s\n' "$id"
			exit 0
		fi
		sleep 1
	done
	die "no pending network transaction appeared"
	;;
*) usage >&2; exit 2 ;;
esac
