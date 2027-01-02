#!/usr/bin/env bash
# review-high-risk-diff.sh — classify whether a PR diff touches a review gate or
# permission-bearing surface that must not be panel-carried silently
#
# WHY THIS EXISTS. A clean exact-head critic panel may carry a stale CodeRabbit
# review anchor for ordinary diffs, but the same availability shortcut is too
# quiet for hooks, guardrails, cadence emitters, and the merge/CR gate itself.
# This reader asks GitHub for the PR file list and fails CLOSED when that list
# cannot be certified complete. `gh pr view --json files` returns at most 100
# files with no pagination, which would silently hide a protected path beyond
# the first page on a >100-file PR — so the file list comes from the paginated
# REST endpoint (`gh api --paginate .../pulls/<n>/files`) instead, and the
# flattened count is compared against `changedFiles` (read via a separate
# `pr view` call, itself an unpaginated scalar) before any ordinary verdict is
# trusted.
#
# cr_diff_is_high_risk <owner> <repo> <pr-number>
#   rc 0 = HIGH RISK; stdout is the matched paths (comma-joined, length-capped)
#   rc 1 = ordinary diff; stdout is empty
#   rc 2 = cannot determine; stdout is a short machine reason
#
# Env:
#   GH_CMD  gh override (test seam, same shape as coderabbit-signal.sh)
#
# Sourceable from check-ci.sh: uses only `return`, never `exit`; does not toggle
# set -e. bash 3.2-safe.

_crhd_gh() { "${GH_CMD:-gh}" "$@"; }

cr_diff_is_high_risk() {
    local owner="${1:-}" repo="${2:-}" num="${3:-}"
    if [ -z "$owner" ] || [ -z "$repo" ]; then
        printf 'invalid-args\n'; return 2
    fi
    case "$num" in ''|*[!0-9]*) printf 'invalid-args\n'; return 2 ;; esac
    command -v jq >/dev/null 2>&1 || { printf 'no-jq\n'; return 2; }

    local pv_json total raw_pages files_json shape received paths path base matched=""
    pv_json=$(_crhd_gh pr view "$num" --repo "$owner/$repo" --json changedFiles 2>/dev/null) || {
        printf 'query-failed\n'; return 2
    }
    total=$(printf '%s' "$pv_json" | jq -r '
        if (.changedFiles | type) == "number"
           and (.changedFiles >= 0)
           and (.changedFiles | floor) == .changedFiles
        then (.changedFiles | floor) else empty end
    ' 2>/dev/null || true)
    case "$total" in ''|*[!0-9]*) printf 'malformed-response\n'; return 2 ;; esac

    raw_pages=$(_crhd_gh api --paginate "repos/$owner/$repo/pulls/$num/files" 2>/dev/null) || {
        printf 'query-failed\n'; return 2
    }
    files_json=$(printf '%s' "$raw_pages" | jq -s 'add' 2>/dev/null || true)
    if [ -z "$files_json" ] || [ "$files_json" = "null" ]; then
        printf 'malformed-response\n'; return 2
    fi

    shape=$(printf '%s' "$files_json" | jq -r '
        if (type) == "array"
           and ([.[]? | (.filename | type)] | all(. == "string"))
           and ([.[]? | (.status | type)] | all(. == "string"))
           and ([.[]? | select(.status == "renamed") | (.previous_filename | type)] | all(. == "string"))
        then "ok" else empty end
    ' 2>/dev/null || true)
    if [ "$shape" != "ok" ]; then
        printf 'malformed-response\n'; return 2
    fi

    received=$(printf '%s' "$files_json" | jq -r 'length' 2>/dev/null || true)
    case "$received" in ''|*[!0-9]*) printf 'malformed-response\n'; return 2 ;; esac
    if [ "$received" -ne "$total" ]; then
        printf 'truncated-files:%s/%s\n' "$received" "$total"; return 2
    fi

    local renamed
    renamed=$(printf '%s' "$files_json" | jq -r '
        [.[]? | select(.status == "renamed") | .filename] | join(",")
    ' 2>/dev/null || true)
    if [ -n "$renamed" ]; then
        if [ "${#renamed}" -gt 200 ]; then renamed="${renamed:0:197}..."; fi
        printf 'renamed-file:%s\n' "$renamed"; return 2
    fi

    paths=$(printf '%s' "$files_json" | jq -r '.[].filename' 2>/dev/null || true)
    printf '%s\n' "$paths" | cr_paths_are_high_risk
}

cr_paths_are_high_risk() {
    local path base matched=""
    while IFS= read -r path; do
        path=${path%$'\r'}
        [ -n "$path" ] || continue
        base=${path##*/}
        case "$path" in
            scripts/hooks/*|.claude/settings.json|.claude/settings.local.json|.codex/hooks.json|.codex/hook-chains.conf|scripts/guardrails/*|scripts/luna/pipeline-cadence.sh|scripts/check-ci.sh|scripts/cr/*|scripts/handover/cr-scores.sh|scripts/handover/cr-tune.sh|scripts/handover/coderabbit-count.mjs|scripts/handover/standards-cadence.sh|scripts/handover/known-findings.sh|scripts/handover/known-findings.json|scripts/handover/critics.json|scripts/handover/perspectives/evidence-claim.md|scripts/handover/perspectives/outside-security.md|scripts/handover/install-cr-gate.sh|scripts/handover/set-impl-family.sh|scripts/handover/blast-scope.cjs|scripts/handover/critic-pair.cjs|scripts/handover/single-family.sh|scripts/handover/claude-floor.mjs|scripts/lib/cr-*.sh|scripts/lib/coderabbit-*.sh|scripts/lib/review-*.sh|.claude/commands/pr-check.md|.agents/skills/pr-check/SKILL.md|.pre-commit-config.yaml|marketplace/plugins/*/hooks/hooks.json|.codex/run-hook.cmd|.codex/run-hook.sh|.codex/codex-hook-adapter.sh|.codex/verify-hooks.js|scripts/handover/merge-on-green.sh)
                if [ -n "$matched" ]; then matched="$matched,$path"; else matched="$path"; fi ;;
            *)
                case "$base" in
                    *cadence*)
                        if [ -n "$matched" ]; then matched="$matched,$path"; else matched="$path"; fi ;;
                esac ;;
        esac
    done

    [ -n "$matched" ] || return 1
    if [ "${#matched}" -gt 500 ]; then matched="${matched:0:497}..."; fi
    printf '%s\n' "$matched"
    return 0
}
