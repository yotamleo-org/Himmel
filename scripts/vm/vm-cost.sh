#!/usr/bin/env bash
# billed-exempt: reads a local ledger file, starts no claude session
# vm-cost.sh - what the VM test runs have cost, per ticket and per account, read from the launch-guest.sh ledger.
# Usage: vm-cost.sh [--path|--today]. Exit: 0 report, 1 no ledger or no jq, 2 usage. Platform: POSIX bash 3.2+ and jq.
set -u -o pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

ledger_path() {
    if [ -n "${LAUNCH_GUEST_COST_LEDGER:-}" ]; then printf '%s\n' "$LAUNCH_GUEST_COST_LEDGER"; return 0; fi
    # shellcheck disable=SC1091
    if . "$HERE/../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
    # shellcheck source=scripts/lib/handover-path.sh
    . "$HERE/../lib/handover-path.sh" || return 1
    local root
    root="$(handover_root)" || return 1
    printf '%s/.ledger/vm-cost.jsonl\n' "$root"
}

MODE=report
if [ "$#" -gt 0 ]; then
    case "${1:-}:$#" in
        --path:1) ledger_path; exit $? ;;
        --today:1) MODE=today ;;
        *) echo "usage: vm-cost.sh [--path|--today]" >&2; exit 2 ;;
    esac
fi
command -v jq >/dev/null 2>&1 || { echo "vm-cost: jq is required" >&2; exit 1; }
LEDGER="$(ledger_path)" || exit 1
[ -r "$LEDGER" ] || { echo "vm-cost: no ledger at $LEDGER" >&2; exit 1; }

if [ "$MODE" = today ]; then
    jq -R 'fromjson? | select(type == "object")' "$LEDGER" \
        | jq -rs --arg today "$(date -u +%Y-%m-%d)" '
            def usd2: (. * 100 | round) as $c
                | "\($c / 100 | floor).\($c % 100 | tostring | if length < 2 then "0" + . else . end)";
            [.[] | select((.ts | type) == "string" and (.ts | startswith($today)))]
            | if length == 0 then empty else
                group_by(.account // "unknown")
                | map("\(.[0].account // "unknown" | tostring | gsub("[^A-Za-z0-9._-]"; "_")):\(map(if (.usd | type) == "number" then .usd else 0 end) | add | usd2)usd\(if any(.[]; (.usd | type) != "number") then "?" else "" end)/\(length)runs")
                | join(",")
              end'
    exit $?
fi

jq -R 'fromjson? | select(type == "object")' "$LEDGER" \
    | jq -rs '
        def sum(by; kind):
            group_by(.[by])[]
            | [kind, (.[0][by] // "unknown"), length,
               (map(.seconds // 0) | add),
               ((map(if (.usd | type) == "number" then .usd else 0 end) | add) * 100 | round / 100),
               (map(select((.usd | type) != "number")) | length)]
            | @tsv;
        sum("ticket"; "ticket"), sum("account"; "account")'
