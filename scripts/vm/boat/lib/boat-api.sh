#!/usr/bin/env bash
# boat-api.sh — the only code that talks to boat.dev.
# Usage (under himmel-secrets exec, request body on stdin): boat-api.sh <METHOD> <path> [idempotency-key] [confirm-delete-id]
set -u

[ "$#" -ge 2 ] || { echo "boat-api: usage" >&2; exit 2; }
method="$1" path="$2" idem="${3:-}" confirm="${4:-}"
case "$method" in GET|POST|DELETE) ;; *) echo "boat-api: method" >&2; exit 2 ;; esac
[[ "$path" =~ ^/[A-Za-z0-9/_?=\&.,%-]+$ ]] || { echo "boat-api: path" >&2; exit 2; }
[[ "$idem$confirm" =~ ^[A-Za-z0-9._-]*$ ]] || { echo "boat-api: header value" >&2; exit 2; }
base="${BOAT_API_BASE:-https://boat.dev/api/v1}"
if [ "${HIMMEL_BOAT_TEST:-}" = 1 ]; then
    [[ "$base" =~ ^http://127\.0\.0\.1:[0-9]+/api/v1$ ]] || { echo "boat-api: test mode needs a loopback base" >&2; exit 2; }
else
    [ "$base" = https://boat.dev/api/v1 ] || { echo "boat-api: base refused" >&2; exit 2; }
fi
key_name="${BOAT_KEY_NAME:-BOAT_API_KEY}"
case "$key_name" in BOAT_API_KEY|BOAT_API_KEY_SUCCESSOR) ;; *) echo "boat-api: key name" >&2; exit 2 ;; esac
BOAT_API_KEY="${!key_name:-}"
[ -n "$BOAT_API_KEY" ] || { echo "boat-api: no key" >&2; exit 2; }
digest="$(printf '%s' "$BOAT_API_KEY" | sha256sum)"
[ "${digest%% *}" = "${BOAT_KEY_SHA256:-}" ] || { echo "boat-api: key digest mismatch" >&2; exit 2; }
[[ "$BOAT_API_KEY" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "boat-api: key characters" >&2; exit 2; }

body=""
if [ "$method" = POST ]; then body="$(cat)" || exit 2; fi
args=(-q -sS --max-time "${BOAT_API_TIMEOUT:-60}" -X "$method" -w '\n%{http_code} %header{retry-after}\n')
[ -z "$body" ] || args+=(-H 'Content-Type: application/json' --data-binary @-)
[ -z "$idem" ] || args+=(-H "Idempotency-Key: $idem")
[ -z "$confirm" ] || args+=(-H "X-Ascii-Confirm-Delete: $confirm")
if [ "${HIMMEL_BOAT_TEST:-}" = 1 ] && [ "${HIMMEL_BOAT_CURL_LEAK:-}" = 1 ]; then args+=(-H "X-Leak: $BOAT_API_KEY"); fi

if [ -n "${BOAT_UNLOCK_FD:-}" ]; then
    [[ "$BOAT_UNLOCK_FD" =~ ^[0-9]+$ ]] || { echo "boat-api: unlock fd" >&2; exit 2; }
    # curl 8.5 sends small POST bodies with the headers and omits the
    # completion line. Send the body separately so relay sees it finish.
    args+=(-v -H 'Expect: 100-continue')
fi
relay() {
    local l
    while IFS= read -r l; do
        case "$l" in
            '* upload completely sent off'*|'* We are completely uploaded'*) flock -u "$BOAT_UNLOCK_FD" ;; # prim-ok: releases the caller's boat_lock
            'curl: '*) printf '%s\n' "$l" >&2 ;;
        esac
    done
}
if [ "${HIMMEL_BOAT_TEST:-}" = 1 ] && [ -n "${HIMMEL_BOAT_SEND_BARRIER:-}" ] && [[ "$path" == */commands ]]; then
    : >"$HIMMEL_BOAT_SEND_BARRIER/at"
    for _ in $(seq 400); do [ -e "$HIMMEL_BOAT_SEND_BARRIER/go" ] && break; sleep 0.05; done
fi

exec 3< <(printf 'header = "Authorization: Bearer %s"\nheader = "X-Boat-Org: personal"\n' "$BOAT_API_KEY")
unset BOAT_API_KEY "$key_name"
send() { printf '%s' "$body" | env -i PATH=/usr/bin:/bin HOME="${BOAT_CURL_HOME:?}" /usr/bin/curl "${args[@]}" --config /dev/fd/3 "$base$path"; }
if [ -n "${BOAT_UNLOCK_FD:-}" ]; then
    { send 2>&1 >&4 4>&- | relay 4>&-; } 4>&1
    [ "${PIPESTATUS[0]}" = 0 ] || exit 5
else
    send || exit 5
fi
