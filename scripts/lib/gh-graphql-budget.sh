#!/usr/bin/env bash
# gh-graphql-budget.sh — shared GitHub GraphQL budget preflight (gh-quota.sh).

ghb_read() { ghq_probe_graphql "${1:-}"; }
ghb_reset_sane() { ghq_reset_sane "$@"; }
ghb_is_rate_limited() { ghq_is_rate_limited "$@"; }
ghb_wait_for_budget() { ghq_wait_graphql "$@"; }

if ! declare -F ghq_wait_graphql >/dev/null 2>&1; then
    _GHB_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    # shellcheck source=scripts/lib/gh-quota.sh
    . "$_GHB_HERE/gh-quota.sh" || {
        echo "gh-graphql-budget: cannot load $_GHB_HERE/gh-quota.sh" >&2
        unset -f ghb_read ghb_reset_sane ghb_is_rate_limited ghb_wait_for_budget
        return 1
    }
fi
