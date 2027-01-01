#!/usr/bin/env bash
# scripts/handover/drain-owe-spool.sh - drain the station owe spool into one bucket's owed ledger.
#
# Usage: drain-owe-spool.sh --bucket <dir> [--chief <name>] [--spool <file>] [--project <KEY>] [--handover-root <dir>]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USAGE="usage: drain-owe-spool.sh --bucket <dir> [--chief n] [--spool f] [--project K] [--handover-root d]"
BUCKET="" CHIEF="" SPOOL="" PROJECT="" ROOT=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --bucket|--chief|--spool|--project|--handover-root)
            [ "$#" -ge 2 ] || { echo "$USAGE" >&2; exit 2; }
            case "$1" in --bucket) BUCKET="$2" ;; --chief) CHIEF="$2" ;; --spool) SPOOL="$2" ;; --project) PROJECT="$2" ;; --handover-root) ROOT="$2" ;; esac
            shift 2 ;;
        *) echo "$USAGE" >&2; exit 2 ;;
    esac
done
[ -n "$BUCKET" ] || { echo "drain-owe-spool: --bucket is required" >&2; exit 2; }

if [ -z "$SPOOL" ]; then
    # shellcheck source=../lib/ticket-status.sh
    state="$(. "$HERE/../lib/ticket-status.sh" >/dev/null 2>&1 && ts_state_dir)" && [ -n "$state" ] || { echo "drain-owe-spool: cannot resolve the state dir" >&2; exit 2; }
    SPOOL="$state/owe-spool.jsonl"
fi
if [ ! -s "$SPOOL" ]; then printf '{"spool_bad": []}\n'; exit 0; fi
if [ -z "$PROJECT" ]; then
    # shellcheck source=../lib/jira-project.sh
    . "$HERE/../lib/jira-project.sh" || { echo "drain-owe-spool: cannot load jira-project.sh" >&2; exit 2; }
    PROJECT="$(jira_project_key)" && [ -n "$PROJECT" ] || { echo "drain-owe-spool: cannot resolve the project key" >&2; exit 2; }
fi
if [ -z "$ROOT" ]; then
    # shellcheck source=../lib/handover-path.sh
    . "$HERE/../lib/handover-path.sh"
    ROOT="$(handover_root 2>/dev/null)" || ROOT=""  # swallow-ok: an unresolved root becomes /nonexistent, which the python side refuses with exit 2
fi
[ -n "$CHIEF" ] || CHIEF="${BUCKET##*/}"

if [ -f "$HERE/owed-events.py" ]; then
    exec python3 -I "$HERE/owed-events.py" drain --bucket "$BUCKET" --spool "$SPOOL" --project "$PROJECT" \
        --chief "$CHIEF" --handover-root "${ROOT:-/nonexistent}"
fi
exec python3 -I "$HERE/chief-kit/owed-events.py" drain --bucket "$BUCKET" --spool "$SPOOL" --project "$PROJECT" \
    --chief "$CHIEF" --handover-root "${ROOT:-/nonexistent}"
