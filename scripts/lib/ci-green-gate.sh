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
#   Deny ONLY on positive evidence, among NON-CodeRabbit check-runs and statuses:
#   the LATEST run of a check (largest id per name, app, event, workflow and head
#   repo; per suite when the workflow is unknown; alone without id, app or suite;
#   a skipped latest defers to the newest non-skipped run) is green only when
#   completed with success, neutral or skipped; the latest status per context
#   (largest id) is green only when success. Every page is read (100 per page, cap
#   _CIG_PAGE_CAP); more than one status page must match the combined /status.
#   CodeRabbit is EXCLUDED from both: the CR gate owns it, and a hung CodeRabbit
#   review must not false-block here. This repo has NO branch protection, so
#   GitHub will not otherwise block `gh pr merge` over red/pending CI.
#   A read that fails or cannot be parsed on its FIRST page (gh/jq missing, gh pr
#   view failure, API error, parse failure) and a check-less PR with zero
#   check-runs AND zero statuses fail OPEN (rc 0/3) with a "ci-green-gate:
#   degraded (...) - failing open" stderr note. A read that goes wrong after its
#   first page, hits the page cap, or reads fewer check-runs or contexts than the
#   API counts BLOCKS (rc 2). CI_MERGE_GATE_OK=1 skips the gate entirely (rc 0).
#   NOT coupled to CR_PROFILE.
#
# Sourceable from hooks and scripts: uses only `return`, never `exit`;
# does not toggle set -e. bash 3.2-safe. Each `jq` command substitution is
# made set -e-safe with a trailing `|| true` inside the subshell so that a
# caller running `set -e` (pr-merge.sh) does not abort on a jq parse failure.
# Page bodies reach jq on stdin through the printf builtin, never through an
# argument, so a large page cannot hit the exec argument-size limit.
# Mirrors scripts/lib/review-merge-gate.sh in structure + conventions.

_cig_degrade() { echo "ci-green-gate: degraded ($*) - failing open" >&2; }

# shellcheck source=scripts/lib/coderabbit-signal.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/coderabbit-signal.sh"

_CIG_PAGE_CAP=5
_CIG_RUNS_PAGE='if type=="object" and (.check_runs|type)=="array" then "\(.check_runs|length) \(if has("total_count")|not then 0 elif (.total_count|type)=="number" then .total_count else empty end)" else empty end'
_CIG_STATUS_PAGE='if type=="array" then "\(length) 0" else empty end'
_CIG_WF_PAGE='if type=="object" and (.workflow_runs|type)=="array" then "\(.workflow_runs|length) 0" else empty end'
_CIG_KEYED='(.id|type)=="number" and (.check_suite.id|type)=="number" and (.app.id|type)=="number"'

_cig_pages() {
    local label="$1" path="$2" shape="$3" p=1 page meta n tc
    _CIG_PAGES=""; _CIG_TOTAL=0; _CIG_WHY=""; _CIG_NPAGES=1; _CIG_PAUSED=0
    while :; do
        _CIG_NPAGES=$p
        page=$(gh api "$path&page=$p" 2>/dev/null) || { [ $? -ne 75 ] || _CIG_PAUSED=1; _CIG_WHY="$label page $p query failed"; return 1; }
        meta=$(printf '%s' "$page" | jq -r "$shape" 2>/dev/null || true)
        n=${meta%% *}; tc=${meta#* }
        case "$n" in ''|*[!0-9]*) _CIG_WHY="$label page $p parse failed"; return 1 ;; esac
        case "$tc" in ''|*[!0-9]*) _CIG_WHY="$label page $p parse failed"; return 1 ;; esac
        [ "$tc" -gt "$_CIG_TOTAL" ] && _CIG_TOTAL=$tc
        _CIG_PAGES="$_CIG_PAGES$page
"
        [ "$n" -lt 100 ] && return 0
        if [ "$p" -ge "$_CIG_PAGE_CAP" ]; then
            _CIG_NPAGES=$((p + 1)); _CIG_WHY="$label over $((_CIG_PAGE_CAP * 100)) items, page cap $_CIG_PAGE_CAP"; return 1
        fi
        p=$((p + 1))
    done
}

_cig_fail() {
    if [ "${_CIG_PAUSED:-0}" = 1 ]; then
        echo "BLOCK: PR #$2 head $3: GitHub reads are paused to save quota ($4) — nothing was judged. Retry after the reset, or bypass: CI_MERGE_GATE_OK=1."
        _CIG_RC=2
    elif [ "$1" -gt 1 ]; then
        echo "BLOCK: PR #$2 head $3: CI read incomplete ($4) — cannot certify CI green. Retry, or bypass: CI_MERGE_GATE_OK=1."
        _CIG_RC=2
    else
        _cig_degrade "$4"
        _CIG_RC=0
    fi
}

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

    local runs runs_count runs_total rp need ev latest red red_names pending
    if ! _cig_pages check-runs "repos/$owner/$name/commits/$head/check-runs?filter=all&per_page=100" "$_CIG_RUNS_PAGE"; then
        _cig_fail "$_CIG_NPAGES" "$num" "$head" "$_CIG_WHY"; return "$_CIG_RC"
    fi
    runs=$_CIG_PAGES; runs_total=$_CIG_TOTAL; rp=$_CIG_NPAGES
    runs_count=$(printf '%s' "$runs" | jq -s -r \
        '[.[].check_runs[]] | ([.[] | select(.id|type=="number")] | unique_by(.id) | length) + ([.[] | select(.id|type!="number")] | length)' \
        2>/dev/null || true)
    if [ -z "$runs_count" ]; then _cig_fail "$rp" "$num" "$head" "check-runs parse failed"; return "$_CIG_RC"; fi
    if [ "$runs_count" -lt "$runs_total" ] 2>/dev/null; then
        echo "BLOCK: PR #$num head $head: CI read incomplete (read $runs_count of $runs_total check-runs) — cannot certify CI green. Retry, or bypass: CI_MERGE_GATE_OK=1."
        return 2
    fi
    ev='{}'
    need=$(printf '%s' "$runs" | jq -s -r \
        "[.[].check_runs[] | select($_CIG_KEYED)] | group_by([.name, .app.id]) | map(select(([.[].check_suite.id] | unique | length) > 1)) | length" \
        2>/dev/null || true)
    if [ -n "$need" ] && [ "$need" != "0" ]; then
        _cig_pages workflow-runs "repos/$owner/$name/actions/runs?head_sha=$head&per_page=100" "$_CIG_WF_PAGE" \
            || echo "ci-green-gate: note: $_CIG_WHY; a check is judged per check suite where its workflow is unknown" >&2
        ev=$(printf '%s' "$_CIG_PAGES" | jq -s -c \
            '[.[].workflow_runs[]? | select((.workflow_id|type)=="number" and (.event|type)=="string" and (.check_suite_id|type)=="number" and (.head_repository.id|type)=="number") | {key: (.check_suite_id|tostring), value: "\(.event)/\(.workflow_id)/\(.head_repository.id)"}] | from_entries' \
            2>/dev/null || true)
        [ -n "$ev" ] || ev='{}'
    fi
    latest=$(printf '%s\n%s' "$ev" "$runs" | jq -s -c \
        '.[0] as $ev
         | [.[1:][].check_runs[] | select(.name!="CodeRabbit")] as $r
         | ([$r[] | select('"$_CIG_KEYED"')] | unique_by(.id)
            | group_by([.name, .app.id, ($ev[.check_suite.id|tostring] // "suite-\(.check_suite.id)")])
            | map(max_by(.id) as $l
                  | if $l.status=="completed" and $l.conclusion=="skipped"
                    then ([.[] | select((.status=="completed" and .conclusion=="skipped") | not)] | if length > 0 then max_by(.id) else $l end)
                    else $l end))
           + [$r[] | select(('"$_CIG_KEYED"') | not)]' \
        2>/dev/null || true)
    if [ -z "$latest" ]; then _cig_fail "$rp" "$num" "$head" "check-runs parse failed (latest)"; return "$_CIG_RC"; fi
    red=$(printf '%s' "$latest" | jq -r \
        '[.[] | select(.status=="completed" and ((.conclusion=="success" or .conclusion=="neutral" or .conclusion=="skipped") | not))] | length' \
        2>/dev/null || true)
    if [ -z "$red" ]; then _cig_fail "$rp" "$num" "$head" "check-runs parse failed (red)"; return "$_CIG_RC"; fi
    if [ "$red" -gt 0 ] 2>/dev/null; then
        red_names=$(printf '%s' "$latest" | jq -r \
            '[.[] | select(.status=="completed" and ((.conclusion=="success" or .conclusion=="neutral" or .conclusion=="skipped") | not)) | .name // "?"] | join(", ")' \
            2>/dev/null || true)
        echo "BLOCK: PR #$num head $head has failing checks [${red_names:-?}] — CI not green. Bypass: CI_MERGE_GATE_OK=1."
        return 2
    fi
    pending=$(printf '%s' "$latest" | jq -r \
        '[.[] | select(.status!="completed")] | length' \
        2>/dev/null || true)
    if [ -z "$pending" ]; then _cig_fail "$rp" "$num" "$head" "check-runs parse failed (pending)"; return "$_CIG_RC"; fi
    if [ "$pending" -gt 0 ] 2>/dev/null; then
        echo "BLOCK: PR #$num head $head has $pending check(s) still running — wait for green. Bypass: CI_MERGE_GATE_OK=1."
        return 2
    fi

    local statuses total sp red_ctx pending_ctx uid ctx combined ctotal nctx
    uid=$(cr_signal_bot_id)
    ctx=$(cr_signal_context)
    if ! _cig_pages statuses "repos/$owner/$name/commits/$head/statuses?per_page=100" "$_CIG_STATUS_PAGE"; then
        _cig_fail "$_CIG_NPAGES" "$num" "$head" "$_CIG_WHY"; return "$_CIG_RC"
    fi
    statuses=$_CIG_PAGES; sp=$_CIG_NPAGES
    total=$(printf '%s' "$statuses" | jq -s -r \
        '[.[][]] | ([.[] | select(.id|type=="number")] | unique_by(.id) | length) + ([.[] | select(.id|type!="number")] | length)' \
        2>/dev/null || true)
    if [ -z "$total" ]; then _cig_fail "$sp" "$num" "$head" "status parse failed"; return "$_CIG_RC"; fi
    if [ "$sp" -gt 1 ]; then
        combined=$(gh api "repos/$owner/$name/commits/$head/status?per_page=1" 2>/dev/null || true)
        ctotal=$(printf '%s' "$combined" | jq -r 'if type=="object" and (.total_count|type)=="number" then .total_count else empty end' 2>/dev/null || true)
        nctx=$(printf '%s' "$statuses" | jq -s -r '[.[][] | .context | strings] | unique | length' 2>/dev/null || true)
        if [ -z "$ctotal" ] || [ -z "$nctx" ] || [ "$nctx" -lt "$ctotal" ]; then
            echo "BLOCK: PR #$num head $head: CI read incomplete (read ${nctx:-?} of ${ctotal:-?} status contexts) — cannot certify CI green. Retry, or bypass: CI_MERGE_GATE_OK=1."
            return 2
        fi
    fi
    latest=$(printf '%s' "$statuses" | jq -s -c --arg ctx "$ctx" --argjson uid "$uid" \
        '[.[][] | select((.creator.id == $uid and .context == $ctx) | not)] as $rest
         | ([$rest[] | select(.id|type=="number")] | unique_by(.id) | group_by(.context) | map(max_by(.id)))
           + [$rest[] | select(.id|type!="number")]' \
        2>/dev/null || true)
    if [ -z "$latest" ]; then _cig_fail "$sp" "$num" "$head" "status aggregate parse failed"; return "$_CIG_RC"; fi
    red_ctx=$(printf '%s' "$latest" | jq -r \
        '[.[] | select(.state!="success" and .state!="pending") | .context // "?"] | "\(length)|\(join(", "))"' \
        2>/dev/null || true)
    if [ -z "$red_ctx" ]; then _cig_fail "$sp" "$num" "$head" "status parse failed (red)"; return "$_CIG_RC"; fi
    if [ "${red_ctx%%|*}" != "0" ]; then
        red_ctx=${red_ctx#*|}
        echo "BLOCK: PR #$num head $head has failing commit status(es) [$red_ctx] — CI not green. Bypass: CI_MERGE_GATE_OK=1."
        return 2
    fi
    pending_ctx=$(printf '%s' "$latest" | jq -r \
        '[.[] | select(.state=="pending") | .context // "?"] | "\(length)|\(join(", "))"' \
        2>/dev/null || true)
    if [ -z "$pending_ctx" ]; then _cig_fail "$sp" "$num" "$head" "status parse failed (pending)"; return "$_CIG_RC"; fi
    if [ "${pending_ctx%%|*}" != "0" ]; then
        pending_ctx=${pending_ctx#*|}
        echo "BLOCK: PR #$num head $head has pending commit status(es) [$pending_ctx] — wait for green. Bypass: CI_MERGE_GATE_OK=1."
        return 2
    fi

    if [ "$runs_count" -eq 0 ] 2>/dev/null && [ "$total" -eq 0 ] 2>/dev/null; then
        _cig_degrade "no check-runs and no commit statuses on head $head (checkless PR?)"
        return 0
    fi
    return 0
}
