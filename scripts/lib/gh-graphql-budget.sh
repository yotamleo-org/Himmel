#!/usr/bin/env bash
# gh-graphql-budget.sh — shared GitHub GraphQL budget preflight (gh-quota.sh).
#
# Sourced, never executed. bash 3.2-safe.
#
# WHY: the GraphQL budget (5000 points/hour, shared by every worker on the box)
# ran out fleet-wide twice in three hours because ~7 workers each held a
# `gh pr checks --watch` (~30 calls/min each). `gh api rate_limit` MISREPORTS
# it (REST core bucket) — the truth is the X-Ratelimit-* headers of a real
# `gh api -i graphql` call, which is what this reads. The probe query is
# `{rateLimit{remaining}}`: it answers `cost: 1`, so count it as 1 point.
#
#   ghb_read [main|read]
#     One bounded probe (GHQ_PROBE_TIMEOUT, default 10 s, `timeout
#     --foreground`). `main` and `read` name the token and never go through
#     the router, so a refused read token is never reported under main's
#     number; with no argument the probe rides gh-read.sh when the caller has
#     sourced it, run by script path so the bound holds. Sets GHB_REMAINING,
#     GHB_RESET (epoch; a Retry-After wins), GHB_LIMIT and GHB_STATE: ok,
#     refused, timed-out, unreadable, or none (no read token).
#
#   ghb_reset_sane <epoch>   rc 1 when not a number or more than 3700 s away:
#     no GitHub reset is that far, so the caller treats it as absent.
#
#   ghb_wait_for_budget <max_wait_s> [sleep_cmd]
#     Reads the headers ONCE. Healthy (remaining >= floor) -> return 0 at
#     once. Exhausted -> sleep until X-Ratelimit-Reset (+ a small skew and a
#     per-process jitter, both through <sleep_cmd>, so hermetic suites inject
#     `:` and every worker does not wake in the same second) and return 0 with
#     GHB_WAITED=1. If the reset is further away than <max_wait_s> (0 =
#     unbounded) -> print why and return 1 without sleeping. Callers map rc 1
#     onto their own "cannot evaluate" code; no exit code changes meaning.
#
#   Call it ONCE at start and after a rate-limit error — never per poll round:
#   the preflight is itself a request.
#
# Env (all optional):
#   GH_BUDGET_FLOOR        remaining below this counts as exhausted (see ghq_floor)
#   GH_BUDGET_JITTER_MAX   max wake-up jitter seconds (default 15; 0 = none)
#   GH_BUDGET_PREFLIGHT=0  skip the call entirely (test harnesses that count gh calls)
#

ghb_read() { ghq_probe_graphql "${1:-}"; }
ghb_reset_sane() { ghq_reset_sane "$@"; }
ghb_is_rate_limited() { ghq_is_rate_limited "$@"; }
ghb_wait_for_budget() { ghq_wait_graphql "$@"; }

_GHB_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if ! declare -F ghq_wait_graphql >/dev/null 2>&1; then
    # shellcheck source=scripts/lib/gh-quota.sh
    . "$_GHB_HERE/gh-quota.sh" || {
        echo "gh-graphql-budget: cannot load $_GHB_HERE/gh-quota.sh" >&2
        unset -f ghb_read ghb_reset_sane ghb_is_rate_limited ghb_wait_for_budget
        return 1
    }
fi
