#!/usr/bin/env bash
# fleet-fill.sh --doc <chief doc> --workers-from <fleet manifest> [--parent <station doc>] [--plan-only]
# fleet-fill.sh slots --doc <station doc> --workers-from <fleet manifest>
# Plans (S2c) what to launch into the idle slots; attach, reap and prepare are S3. One flock per bucket; this file is the only writer of fill-ledger.jsonl.
set -u
KIT="$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)"
# shellcheck source=../../lib/git-clean.sh
. "$KIT/../../lib/git-clean.sh"
git_env_scrub
usage() { echo "usage: fleet-fill.sh --doc <chief doc> --workers-from <fleet manifest> [--parent <station doc>] [--plan-only] | slots --doc D --workers-from M" >&2; exit 2; }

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
case "${FLEET_FILL_ATTACH_TTL:-720}" in ''|*[!0-9]*) usage ;; esac
[ "${FLEET_FILL_ATTACH_TTL:-720}" -lt 900 ] || { echo "fleet-fill: FLEET_FILL_ATTACH_TTL must stay below the 900 s hold grace" >&2; exit 2; }

BUCKET="${DOC%/*}"
[ "$BUCKET" != "$DOC" ] || BUCKET="."
LOCK="$BUCKET/.fleet-fill.lock"
LEDGER="$BUCKET/fill-ledger.jsonl"

PLAN_CMD=(python3 -I "$KIT/fill_plan.py")
[ -z "${FLEET_FILL_PLAN_CMD:-}" ] || read -r -a PLAN_CMD <<< "$FLEET_FILL_PLAN_CMD"
PRIMARY="$(git -C "$KIT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"  # swallow-ok: an empty primary is refused by fill_plan.py's usage check (exit 2)
PRIMARY="${PRIMARY%/*}"
MIRROR_DIR="${NEXT_DISPATCH_MIRROR:-${HIMMEL_JIRA_MIRROR:-${HOME:-}/.himmel/state/jira-mirror/${JIRA_PROJECT_KEY:-HIMMEL}}}"
COMMON=(--doc "$DOC" --manifest "$MANIFEST" --bucket "$BUCKET" --primary "$PRIMARY" --kit "$KIT")

if [ "$VERB" = slots ]; then
    "${PLAN_CMD[@]}" slots "${COMMON[@]}"
    exit $?
fi
case "$VERB" in attach|reap) echo "fleet-fill: $VERB not built (S3)" >&2; exit 2 ;; esac
[ "$PLAN_ONLY" = 1 ] || { echo "fleet-fill: prepare not built (S3); run with --plan-only" >&2; exit 2; }

if [ "$INNER" != 1 ]; then
    args=(--doc "$DOC" --workers-from "$MANIFEST" --plan-only)
    [ -z "$PARENT" ] || args+=(--parent "$PARENT")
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
    printf '%s' "$((t + 10#$off))"
}

printf '%s\n' "$$" > "$LOCK"
RUN_ID="$(printf '%04x%04x%04x' "$RANDOM" "$RANDOM" "$RANDOM")"
START="$(now)"
jq -cn --arg r "$RUN_ID" --argjson ts "$START" --arg d "$DOC" --argjson pid "$$" '{row:"running", run_id:$r, ts:$ts, run:"plan", doc:$d, pid:$pid}' >> "$LEDGER" || { echo "STOP ledger-unwritable"; exit 3; }

manifests=()
for f in "$BUCKET"/*.fleet.json; do
    [ -f "$f" ] && manifests+=("$f")
done
run_args=("${COMMON[@]}" --ledger "$LEDGER" --chains "$BUCKET/focus-chains.json" --mirror-dir "$MIRROR_DIR" --run-id "$RUN_ID" --start "$START")
[ -z "$PARENT" ] || run_args+=(--parent "$PARENT")
[ "${#manifests[@]}" -eq 0 ] || run_args+=(--manifests "${manifests[@]}")

RESULT=""
while IFS= read -r line; do
    case "$line" in
        "RESULT "*) RESULT="${line#RESULT }" ;;
        *) printf '%s\n' "$line" ;;
    esac
done < <("${PLAN_CMD[@]}" run "${run_args[@]}")
[ -n "$RESULT" ] || RESULT='{"state":"stopped:plan-failed","exit":3}'
code="$(jq -r '.exit // 3' <<< "$RESULT")"
jq -cn --arg r "$RUN_ID" --argjson ts "$(now)" --arg d "$DOC" --argjson res "$RESULT" '{row:"done", run_id:$r, ts:$ts, run:"plan", doc:$d} + ($res | del(.exit))' >> "$LEDGER" || { echo "STOP ledger-unwritable"; exit 3; }
exit "$code"
