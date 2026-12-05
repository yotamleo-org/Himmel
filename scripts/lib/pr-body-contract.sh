#!/usr/bin/env bash
# scripts/lib/pr-body-contract.sh - the PR-body contract a worker's body must meet before it reaches the forge.
# Sourced by scripts/lanes/worker-pr-open.sh. It applies ready-check.sh check 7's coverage-section and list-line
# grammar and merge-on-green.sh's partial-merge remainder rule (answered by scripts/lib/pr_remainder.py, the one reader
# both use).
#
# pr_body_contract_check <body> <ticket-key> <partial: yes|no>
#   Prints the exact remediation to stderr and returns 1 when the body breaks the contract; returns 0 otherwise.

pr_body_contract_check() {
    local body="${1//$'\r'/}" key="$2" partial="$3" here section lines ans kind
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    section=$(printf '%s\n' "$body" | awk '
        /^##[ \t]+[Tt]icket [Cc]overage[ \t]*$/ { f = 1; next }
        f && /^#/ { exit }
        f')
    lines=$(printf '%s\n' "$section" | grep -E '^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]' || true) # swallow-ok: no list line is the empty answer
    if [ -z "$lines" ]; then
        echo "ERR pr-body-contract: the body has no '## Ticket coverage' section with list lines. Add one list line per ask:" >&2
        echo "  ## Ticket coverage" >&2
        echo "  - <ask>: done" >&2
        echo "  - <ask>: deferred -> <KEY>" >&2
        return 1
    fi
    [ "$partial" = yes ] && [ -n "$key" ] || return 0
    ans=$(printf '%s' "$body" | python3 -I "$here/pr_remainder.py" "$key" 2>/dev/null) || ans="" # swallow-ok: no answer refuses below
    kind="${ans%%$'\t'*}"
    case "$kind" in
        remaining|owed) return 0 ;;
        handed-off)
            echo "ERR pr-body-contract: every remaining ask is deferred to another ticket, so this merge would complete $key. The brief says this PR is partial: add a 'Remaining: <what stays on $key>' line." >&2
            return 1 ;;
        *)
            echo "ERR pr-body-contract: the brief says this PR is a partial merge of $key but the body records no remainder. Add a 'Remaining: <what stays on $key>' line, or a '- <ask>: deferred -> <KEY>' line under '## Ticket coverage'." >&2
            return 1 ;;
    esac
}
