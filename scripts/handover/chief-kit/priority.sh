#!/usr/bin/env bash
# priority.sh — the operator's fill order: one append-only record the dispatcher, the tick and the chief read.
#
#   priority.sh path
#   priority.sh show [--line] [--keys] [--fill-order PATH]
#   priority.sh propose --from CANDIDATE.json
#   priority.sh apply --from CANDIDATE.json --confirm HEX --words-file F --yes-file F --decision N [--doc CHIEF_DOC] [--by SESSION]
#
# `path` is the only code that builds the record's path: <handover root>/<user slug>/himmel/specs/priority/fill-order.jsonl,
# HIMMEL_FILL_ORDER overriding it. A reader takes the path from a chief doc's `fill-order:` line, a flag, or this `path`.
# fill_order.py is the only parser: `propose` prints the read-back and a 12-hex code, writes nothing; `apply` appends the
# revision with the operator's words, his yes and a decision number, then commits the record in its state repo.
# Exit: 0 ok; 1 invalid candidate or ticket snapshot; 2 usage; 3 the code does not match; 4 the line landed but the commit or doc step failed;
# 5 the record is stale or unreadable.
# PLATFORM GUARD: the chief kit is Linux-only.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
# shellcheck source=../../lib/handover-path.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/handover-path.sh"
# shellcheck source=../../lib/user-slug.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/user-slug.sh"

usage() {
    echo 'usage: priority.sh path | show [--line] [--keys] [--fill-order PATH] | export-json [--tickets-json FILE] [--fill-order PATH] | check-tracks --version V [--fill-order PATH] | propose --from FILE | apply --from FILE --confirm HEX --words-file FILE --yes-file FILE --decision N [--doc DOC] [--by SESSION] | shift|state|log|at|import-lines ... (the lines of the order of work)' >&2
    exit 2
}
record_path() {
    local root slug
    if [ -n "${HIMMEL_FILL_ORDER:-}" ]; then printf '%s\n' "$HIMMEL_FILL_ORDER"; return 0; fi
    root=$(handover_root 2>/dev/null) || { echo 'priority: no handover root, so no record path' >&2; return 1; }  # swallow-ok: the message names it
    slug=$(cd "$REPO" && user_slug 2>/dev/null) || { echo 'priority: no user slug, so no record path' >&2; return 1; }  # swallow-ok: the message names it
    printf '%s/%s/himmel/specs/priority/fill-order.jsonl\n' "$root" "$slug"
}

[ "$#" -gt 0 ] || usage
verb="$1"; shift
case "$verb" in
    path)
        [ "$#" -eq 0 ] || usage
        record_path || exit 2
        ;;
    show|export-json|check-tracks)
        rest=(); given=""
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --fill-order) [ "$#" -ge 2 ] && [ -n "$2" ] || usage; given="$2"; shift 2 ;;
                --tickets-json) [ "$#" -ge 2 ] || usage; rest+=("$1" "$2"); shift 2 ;;
                --version) [ "$#" -ge 2 ] && [ -n "$2" ] || usage; rest+=("$1" "$2"); shift 2 ;;
                --line|--keys) rest+=("$1"); shift ;;
                *) usage ;;
            esac
        done
        if [ -n "$given" ]; then path="$given"; else path="$(record_path)" || { [ "$verb" = export-json ] || exit 2; path=""; }; fi
        if [ "$verb" = export-json ] && [ "${#rest[@]}" -eq 0 ] && [ ! -e "$path" ]; then
            echo '{"overlay": null, "placements": {}, "plan": {"buckets": []}, "rev": 0, "state": "absent", "tracks": []}'
            exit 0
        fi
        exec python3 -I "$HERE/fill_order.py" "$verb" --path "$path" ${rest[@]+"${rest[@]}"}
        ;;
    shift|state|log|at|import-lines)
        exec node "$REPO/scripts/state/lines.mjs" "$verb" "$@"
        ;;
    propose|apply)
        path="$(record_path)" || exit 2
        exec python3 -I "$HERE/fill_order.py" "$verb" --path "$path" "$@"
        ;;
    *) usage ;;
esac
