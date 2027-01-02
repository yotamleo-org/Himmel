#!/usr/bin/env bash
# branch-shipped.sh — shared predicate: has this branch been merged via a PR?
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
    if ! grep -qE '^[0-9]+$' 2>/dev/null < <(printf '%s' "$out"); then
        return 2
    fi

    if [ "$out" -gt 0 ]; then
        return 0
    else
        return 1
    fi
}
