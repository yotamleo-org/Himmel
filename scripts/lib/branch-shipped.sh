#!/usr/bin/env bash
# branch-shipped.sh — shared predicate: has this branch been merged via a PR?
#
# Purpose:
#   Provide branch_has_merged_pr <branch> <primary_worktree_dir>, a
#   fail-open, timeout-bounded predicate consumed by:
# - the PreToolUse merged-PR commit guard
#     - the worktree-create path (skip creating a worktree for a merged branch)
#     - /himmel-doctor (C-series check)
#
# Contract:
#   rc 0 — forge reports >= 1 merged PR for the branch (definitely shipped)
#   rc 1 — forge reports 0 merged PRs, OR branch is main/master/HEAD/empty
#           (short-circuit; no forge call made)
#   rc 2 — uncertainty (fail-OPEN): forge call failed, timed out, or returned
#           a non-numeric payload; caller MUST treat this as "unknown, allow"
#
# Fail-open rationale:
#   This predicate is used as a PRUNE signal.  A false positive (pruning a
#   live worktree) is worse than a false negative (keeping a merged one).
#   On forge outage / offline use, rc 2 lets the caller continue safely.
#
# Seams (test overrides):
#   FORGE=github      bypass origin detection (test + mixed-remote use)
#   GH_CMD=<path>     override the `gh` binary
#   BRANCH_SHIPPED_TIMEOUT=N  timeout in seconds (default 10)
#   Note: FORGE / GH_CMD must be exported to propagate into the
#   timeout-wrapper subprocess (not merely set in shell scope).
#
# DO NOT add set -e / set -euo pipefail at file scope — this is a sourced
# library; that would leak into the sourcing shell.  Guard internally.

# Resolve dir of this file so we can source forge.sh regardless of cwd.
_BS_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=scripts/lib/forge.sh
# shellcheck disable=SC1091
. "$_BS_LIB_DIR/forge.sh"

_bs_timeout_cmd() {
    if command -v timeout >/dev/null 2>&1; then
        printf 'timeout'
    elif command -v gtimeout >/dev/null 2>&1; then
        printf 'gtimeout'
    fi
}

branch_has_merged_pr() {
    local branch="${1:-}"
    local primary="${2:-}"

    case "$branch" in
        ""|main|master|HEAD)
            return 1
            ;;
    esac

    if [ -z "$primary" ]; then
        echo "branch_has_merged_pr: requires <primary_worktree_dir> as second arg" >&2
        return 2
    fi

    local timeout_secs="${BRANCH_SHIPPED_TIMEOUT:-10}"
    local tcmd
    tcmd="$(_bs_timeout_cmd)"

    local wrapper_script
    wrapper_script="$(mktemp)"
    # shellcheck disable=SC2064
    trap "rm -f \"$wrapper_script\"" RETURN
    cat > "$wrapper_script" <<WRAPPER_EOF
#!/usr/bin/env bash
. "$_BS_LIB_DIR/forge.sh"
forge_pr_has_merged "\$1"
WRAPPER_EOF
    chmod +x "$wrapper_script"

    local out rc
    if [ -n "$tcmd" ]; then
        out=$( ( cd "$primary" && "$tcmd" "$timeout_secs" bash "$wrapper_script" "$branch" ) 2>/dev/null )
        rc=$?
    else
        out=$( ( cd "$primary" && bash "$wrapper_script" "$branch" ) 2>/dev/null )
        rc=$?
    fi

    if [ "$rc" -ne 0 ]; then
        return 2
    fi
    out="${out%%[[:space:]]*}"
    if ! printf '%s' "$out" | grep -qE '^[0-9]+$' 2>/dev/null; then
        return 2
    fi

    if [ "$out" -gt 0 ]; then
        return 0
    else
        return 1
    fi
}
