#!/usr/bin/env bash
# ci-green-gate.sh — shared predicate for the CI-green merge gate.
#
# ci_green_gate <pr-selector> [<owner/repo>]
#   rc 0 = allow; rc 2 = block, one-line reason on stdout.
#   rc 3 = allow, but the SELECTOR did not resolve to a PR (gh pr view failed)
#          — callers that extracted the selector heuristically (the PreToolUse
#          hook) should retry once with a better-anchored selector (the cwd
#          branch) so quoted/mis-tokenized selectors cannot dodge the gate
# (same re-anchor contract as cr_merge_gate). Top-level
#          consumers treat any non-2 rc as allow.
#   Deny ONLY on positive evidence: a NON-GREEN CI state on the PR's head SHA
#   among NON-CodeRabbit check-runs — either a check-run with a RED conclusion
#   (failure, timed_out, cancelled, action_required, startup_failure, stale), a
#   check-run still PENDING (status != completed) — or a NON-CodeRabbit commit
#   status (newest per context) of failure/error/pending. CodeRabbit is EXCLUDED
# from BOTH (the CR gate owns CodeRabbit; this
#   gate owns the tests/lint/build CI the repo otherwise has no guard for — see
#   brief WHY "a red or still-running non-CodeRabbit check", and it keeps a hung
# CodeRabbit review from false-blocking here — which, before the CR gate took it over, it did
#   NOT: the exclusion was written against check-runs CodeRabbit never posts,
#   while its real commit STATUS rode the combined aggregate straight into the
#   pending block). This repo has NO branch
#   protection, so GitHub will not otherwise block `gh pr merge` over red/pending
# CI. EVERYTHING else (gh/jq missing, gh pr view failure, API
#   error, parse failure, a check-less PR with zero check-runs AND zero statuses)
#   fails OPEN (rc 0/3) with a "ci-green-gate: degraded (...) - failing open"
#   stderr note. CI_MERGE_GATE_OK=1 skips the gate entirely (rc 0). NOT coupled
#   to CR_PROFILE (the CI gate is independent of the CodeRabbit gate).
#
# Sourceable from hooks and scripts: uses only `return`, never `exit`;
# does not toggle set -e. bash 3.2-safe. Each `jq` command substitution is
# made set -e-safe with a trailing `|| true` inside the subshell so that a
# caller running `set -e` (pr-merge.sh) does not abort on a jq parse failure
# (a parse failure is a normal fail-open input here, not a hard error).
# Mirrors scripts/lib/review-merge-gate.sh in structure + conventions.

_cig_degrade() { echo "ci-green-gate: degraded ($*) - failing open" >&2; }

# shellcheck source=scripts/lib/coderabbit-signal.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/coderabbit-signal.sh"

ci_green_gate() {
    [ "${CI_MERGE_GATE_OK:-0}" = "1" ] && return 0

    local sel="${1:-}" repo="${2:-}"
    if [ -z "$sel" ]; then _cig_degrade "no PR selector"; return 0; fi
    command -v gh >/dev/null 2>&1 || { _cig_degrade "gh not on PATH"; return 0; }
    command -v jq >/dev/null 2>&1 || { _cig_degrade "jq not on PATH"; return 0; }

    local meta url num head owner name
    if [ -n "$repo" ]; then
        meta=$(gh pr view "$sel" --repo "$repo" --json number,headRefOid,url 2>/dev/null) || { _cig_degrade "gh pr view failed (selector '$sel' unresolvable)"; return 3; }
    else
        meta=$(gh pr view "$sel" --json number,headRefOid,url 2>/dev/null) || { _cig_degrade "gh pr view failed (selector '$sel' unresolvable)"; return 3; }
    fi
    num=$(printf '%s' "$meta" | jq -r '.number // empty' 2>/dev/null || true)
    head=$(printf '%s' "$meta" | jq -r '.headRefOid // empty' 2>/dev/null || true)
    url=$(printf '%s' "$meta" | jq -r '.url // empty' 2>/dev/null || true)
    if [ -z "$num" ] || [ -z "$head" ] || [ -z "$url" ]; then _cig_degrade "pr metadata incomplete"; return 0; fi
    # url shape: https://github.com/OWNER/NAME/pull/N
    owner=$(printf '%s' "$url" | sed -n 's|^https://[^/]*/\([^/]*\)/.*|\1|p')
    name=$(printf '%s' "$url"  | sed -n 's|^https://[^/]*/[^/]*/\([^/]*\)/.*|\1|p')
    if [ -z "$owner" ] || [ -z "$name" ]; then _cig_degrade "cannot parse owner/name from $url"; return 0; fi

    local runs runs_count red red_names pending
    runs=$(gh api "repos/$owner/$name/commits/$head/check-runs?per_page=100" 2>/dev/null) || { _cig_degrade "check-runs query failed"; return 0; }
    runs_count=$(printf '%s' "$runs" | jq -r '.check_runs | length' 2>/dev/null || true)
    if [ -z "$runs_count" ]; then _cig_degrade "check-runs parse failed"; return 0; fi
    runs_total=$(printf '%s' "$runs" | jq -r '.total_count // 0' 2>/dev/null || true)
    if [ -z "$runs_total" ]; then _cig_degrade "check-runs total_count parse failed"; return 0; fi
    if [ "${runs_total:-0}" -gt "${runs_count:-0}" ] 2>/dev/null; then
        echo "BLOCK: PR #$num head $head has $runs_total check-runs (> one page of $runs_count) — cannot certify CI green from a single page. Bypass: CI_MERGE_GATE_OK=1."
        return 2
    fi
    red=$(printf '%s' "$runs" | jq -r \
        '[.check_runs[]? | select(.name!="CodeRabbit") | select(.conclusion=="failure" or .conclusion=="timed_out" or .conclusion=="cancelled" or .conclusion=="action_required" or .conclusion=="startup_failure" or .conclusion=="stale")] | length' \
        2>/dev/null || true)
    if [ -z "$red" ]; then _cig_degrade "check-runs parse failed (red)"; return 0; fi
    if [ "$red" -gt 0 ] 2>/dev/null; then
        red_names=$(printf '%s' "$runs" | jq -r \
            '[.check_runs[]? | select(.name!="CodeRabbit") | select(.conclusion=="failure" or .conclusion=="timed_out" or .conclusion=="cancelled" or .conclusion=="action_required" or .conclusion=="startup_failure" or .conclusion=="stale") | .name // "?"] | join(", ")' \
            2>/dev/null || true)
        echo "BLOCK: PR #$num head $head has failing checks [${red_names:-?}] — CI not green. Bypass: CI_MERGE_GATE_OK=1."
        return 2
    fi
    pending=$(printf '%s' "$runs" | jq -r \
        '[.check_runs[]? | select(.name!="CodeRabbit") | select(.status!="completed")] | length' \
        2>/dev/null || true)
    if [ -z "$pending" ]; then _cig_degrade "check-runs parse failed (pending)"; return 0; fi
    if [ "$pending" -gt 0 ] 2>/dev/null; then
        echo "BLOCK: PR #$num head $head has $pending check(s) still running — wait for green. Bypass: CI_MERGE_GATE_OK=1."
        return 2
    fi

    local statuses kind total latest red_ctx pending_ctx uid ctx
    uid=$(cr_signal_bot_id)
    ctx=$(cr_signal_context)
    statuses=$(gh api "repos/$owner/$name/commits/$head/statuses?per_page=100" 2>/dev/null) || { _cig_degrade "status query failed"; return 0; }
    kind=$(printf '%s' "$statuses" | jq -r 'if type=="array" then "array" else empty end' 2>/dev/null || true)
    if [ "$kind" != "array" ]; then _cig_degrade "status parse failed"; return 0; fi
    total=$(printf '%s' "$statuses" | jq -r 'length' 2>/dev/null || true)
    if [ -z "$total" ]; then _cig_degrade "status length parse failed"; return 0; fi
    if [ "${total:-0}" -ge 100 ] 2>/dev/null; then
        echo "BLOCK: PR #$num head $head has $total commit statuses (at or over the single page limit of 100) — cannot certify CI green from a single page. Bypass: CI_MERGE_GATE_OK=1."
        return 2
    fi
    latest=$(printf '%s' "$statuses" | jq -c --arg ctx "$ctx" --argjson uid "$uid" \
        '[ .[]? | select((.creator.id == $uid and .context == $ctx) | not) ] as $rest
         | [ $rest[].context ] | unique
         | map(. as $c | first($rest[] | select(.context == $c)))' 2>/dev/null || true)
    if [ -z "$latest" ]; then _cig_degrade "status aggregate parse failed"; return 0; fi
    red_ctx=$(printf '%s' "$latest" | jq -r \
        '[.[] | select(.state=="failure" or .state=="error") | .context // "?"] | join(", ")' \
        2>/dev/null || true)
    if [ -n "$red_ctx" ]; then
        echo "BLOCK: PR #$num head $head has failing commit status(es) [$red_ctx] — CI not green. Bypass: CI_MERGE_GATE_OK=1."
        return 2
    fi
    pending_ctx=$(printf '%s' "$latest" | jq -r \
        '[.[] | select(.state=="pending") | .context // "?"] | join(", ")' \
        2>/dev/null || true)
    if [ -n "$pending_ctx" ]; then
        echo "BLOCK: PR #$num head $head has pending commit status(es) [$pending_ctx] — wait for green. Bypass: CI_MERGE_GATE_OK=1."
        return 2
    fi

    if [ "$runs_count" -eq 0 ] 2>/dev/null && [ "$total" -eq 0 ] 2>/dev/null; then
        _cig_degrade "no check-runs and no commit statuses on head $head (checkless PR?)"
        return 0
    fi
    return 0
}
