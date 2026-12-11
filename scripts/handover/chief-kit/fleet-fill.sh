#!/usr/bin/env bash
# shellcheck disable=SC2034
set -u
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
usage() { echo "usage: fleet-fill.sh --doc <chief doc> --workers-from <fleet manifest> [--parent <station doc>] [--plan-only]" >&2; exit 2; }

VERB=""; DOC=""; MANIFEST=""; PARENT=""; PLAN_ONLY=0; INNER=0
case "${1:-}" in slots|attach|reap) VERB="$1"; shift ;; esac
while [ "$#" -gt 0 ]; do
    case "$1" in
        --inner) INNER=1; shift ;;
        --doc) [ "$#" -ge 2 ] || usage; DOC="$2"; shift 2 ;;
        --workers-from) [ "$#" -ge 2 ] || usage; MANIFEST="$2"; shift 2 ;;
        --parent) [ "$#" -ge 2 ] || usage; PARENT="$2"; shift 2 ;;
        --plan-only) PLAN_ONLY=1; shift ;;
        *) usage ;;
    esac
done
[ -n "$DOC" ] && [ -n "$MANIFEST" ] || usage

BUCKET="${DOC%/*}"
[ "$BUCKET" != "$DOC" ] || BUCKET="."
LOCK="$BUCKET/.fleet-fill.lock"
LEDGER="$BUCKET/fill-ledger.jsonl"

if [ "$INNER" != 1 ]; then
    args=(--doc "$DOC" --workers-from "$MANIFEST")
    [ -z "$PARENT" ] || args+=(--parent "$PARENT")
    [ "$PLAN_ONLY" != 1 ] || args+=(--plan-only)
    flock -n -E 99 -o "$LOCK" "$BASH" "${BASH_SOURCE[0]}" --inner "${args[@]}"  # prim-ok: Linux-only kit, flock serialises the bucket's fills
    rc=$?
    if [ "$rc" = 99 ]; then
        holder=""
        { read -r holder < "$LOCK"; } 2>/dev/null
        echo "fill=busy ${holder:-?}"
        exit 3
    fi
    exit "$rc"
fi

now() {
    local off=0 t
    [ -z "${FLEET_FILL_CLOCK_FILE:-}" ] || { read -r off < "$FLEET_FILL_CLOCK_FILE"; } 2>/dev/null
    case "$off" in ''|*[!0-9]*) off=0 ;; esac
    t="$(date +%s)"
    printf '%s' "$((t + off))"
}

printf '%s\n' "$$" > "$LOCK"
RUN_ID="$(printf '%04x%04x%04x' "$RANDOM" "$RANDOM" "$RANDOM")"
START="$(now)"
jq -cn --arg r "$RUN_ID" --argjson ts "$START" --arg d "$DOC" --argjson pid "$$" '{row:"running", run_id:$r, ts:$ts, run:"plan", doc:$d, pid:$pid}' >> "$LEDGER"
printf '# fill run=plan doc=%s\n' "$DOC"
jq -cn --arg r "$RUN_ID" --argjson ts "$(now)" --arg d "$DOC" '{row:"done", run_id:$r, ts:$ts, run:"plan", doc:$d, state:"plan"}' >> "$LEDGER"
exit 0
