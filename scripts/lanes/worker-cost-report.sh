#!/usr/bin/env bash
# scripts/lanes/worker-cost-report.sh - worker cost per group, from the ledger only
# Platform guard: the ledger writer is Linux-only; this report needs bash 3.2+ and jq.
set -u -o pipefail

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
worker-cost-report.sh - what workers cost, by class, model or ticket.

usage: worker-cost-report.sh [--since YYYY-MM-DD] [--by class|model|ticket]      default: class

Tab-separated: group, number of workers, median, 80th percentile, highest, total (in cost-eq).
Lines of the ledger that cannot be parsed are skipped.

env:  WORKER_SESSION_COST_LEDGER  the ledger (default: leg-cost.jsonl in the handover root's .ledger)
exit: 0 ok; 1 no ledger or no jq; 2 usage
HELP
        exit 0 ;;
esac

HERE="$(cd "$(dirname "$0")" && pwd)"
SINCE=""
BY=class
while [ "$#" -gt 0 ]; do
    case "$1" in
        --since) [ "$#" -ge 2 ] || { echo "usage: worker-cost-report.sh [--since DATE] [--by class|model|ticket]" >&2; exit 2; }
                 SINCE="$2"; shift 2 ;;
        --by)    [ "$#" -ge 2 ] || { echo "usage: worker-cost-report.sh [--since DATE] [--by class|model|ticket]" >&2; exit 2; }
                 BY="$2"; shift 2 ;;
        *) echo "usage: worker-cost-report.sh [--since DATE] [--by class|model|ticket]" >&2; exit 2 ;;
    esac
done
case "$BY" in class|model|ticket) ;; *) echo "worker-cost-report: --by must be class, model or ticket" >&2; exit 2 ;; esac
case "$SINCE" in ''|[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) echo "worker-cost-report: --since must be YYYY-MM-DD" >&2; exit 2 ;; esac
command -v jq >/dev/null 2>&1 || { echo "worker-cost-report: jq is required" >&2; exit 1; }

# shellcheck source=scripts/lanes/lib/worker-cost-row.sh
. "$HERE/lib/worker-cost-row.sh" || exit 1
LEDGER=$(worker_cost_ledger_path "") || exit 1
[ -r "$LEDGER" ] || { echo "worker-cost-report: no ledger at $LEDGER" >&2; exit 1; }

jq -R 'fromjson? | select(type == "object" and (.cost_eq | type) == "number")' "$LEDGER" \
    | jq -rs --arg by "$BY" --arg since "$SINCE" '
        def pct(p): (length) as $n | .[((p * $n) | ceil) - 1];
        def med: (length) as $n | if $n % 2 == 1 then .[($n - 1) / 2] else (.[$n / 2 - 1] + .[$n / 2]) / 2 end;
        [ .[] | select($since == "" or ((.date // "") >= $since)) ]
        | group_by(.[$by])[]
        | (map(.cost_eq) | sort) as $c
        | [(.[0][$by] // "unknown"), ($c | length), ($c | med | round), ($c | pct(0.8) | round), ($c | max | round), ($c | add | round)]
        | @tsv'
