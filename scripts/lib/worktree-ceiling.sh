#!/usr/bin/env bash
WTC_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/load-dotenv.sh
. "$WTC_HERE/load-dotenv.sh"

WTC_DEFAULT_CEILING=100
WTC_DEFAULT_ALARM=70

_wtc_uint() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    printf '%s' "$((10#$1))"
}

_wtc_config_value() {
    local file out line
    file="$(_himmel_config_dir)/config.json"
    [ -f "$file" ] || return 1
    out=$(_himmel_policy_json "$file" "$1") || {
        printf 'worktree-ceiling: %s cannot be read; using the environment or the default\n' "$file" >&2
        return 1
    }
    while IFS= read -r line; do
        case "$line" in "$1="*) _wtc_uint "${line#*=}"; return ;; esac
    done <<EOF
$out
EOF
    return 1
}

_wtc_value() {
    local key="$1" default="$2" v
    if v=$(_wtc_config_value "$key"); then printf '%s' "$v"; return 0; fi
    if v=$(_wtc_uint "${!key:-}"); then printf '%s' "$v"; return 0; fi
    printf '%s' "$default"
}

wtc_ceiling() { _wtc_value HIMMEL_WORKTREE_CEILING "$WTC_DEFAULT_CEILING"; }
wtc_alarm() { _wtc_value HIMMEL_WORKTREE_ALARM "$WTC_DEFAULT_ALARM"; }

_wtc_root() {
    local common gitdir cand tracked
    common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
    gitdir=$(git -C "$1" rev-parse --path-format=absolute --git-dir 2>/dev/null) || return 1
    if [ "$gitdir" = "$common" ]; then
        git -C "$1" rev-parse --show-toplevel 2>/dev/null && return
        return 1
    fi
    [ "${common##*/}" = .git ] || return 1
    cand=$(cd "$common/.." 2>/dev/null && pwd -P) || return 1
    [ "$(git -C "$cand" rev-parse --path-format=absolute --git-dir 2>/dev/null)" = "$common" ] || return 1
    [ "$(git -C "$cand" rev-parse --show-toplevel 2>/dev/null)" = "$cand" ] || return 1
    tracked=$(git -C "$cand" ls-files 2>/dev/null | sed -n 1p)
    [ -n "$tracked" ] && [ -e "$cand/$tracked" ] || return 1
    printf '%s\n' "$cand"
}

wtc_primary() { _wtc_root .; }

wtc_live_count() {
    local primary="${1:-}" list t3 t3p
    [ -n "$primary" ] || primary=$(wtc_primary) || return 1
    primary=$(_wtc_root "$primary") || return 1
    list=$(set -o pipefail; git -C "$primary" worktree list --porcelain -z | tr '\0' '\n') || return 1
    t3="$HOME/.t3/worktrees"
    t3p=$(cd "$t3" 2>/dev/null && pwd -P) || t3p="$t3"
    printf '%s\n' "$list" | awk -v a="$primary/.claude/worktrees/" -v b="$t3/" -v c="$t3p/" '
        { for (i = 1; i <= 3; i++) { r = (i == 1 ? a : i == 2 ? b : c); if (index($0, "worktree " r) == 1) { n++; break } } }
        END { print n + 0 }'
}

wtc_check() {
    local primary="${1:-}" label="${2:-worktree}" live ceiling
    ceiling=$(wtc_ceiling)
    if ! live=$(wtc_live_count "$primary"); then
        echo "ERR $label: cannot read worktree list — refusing to create (cannot verify the ceiling)" >&2
        return 1
    fi
    if [ "$live" -ge "$ceiling" ]; then
        echo "ERR $label: worktree ceiling reached ($live live >= $ceiling) — reclaim with /clean, or raise .policy.HIMMEL_WORKTREE_CEILING in the himmel config.json" >&2
        return 1
    fi
}

_wtc_main() {
    local verb="${1:-}" primary="" label=worktree
    [ "$#" -eq 0 ] || shift
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --primary) primary="${2:-}"; shift 2 || return 2 ;;
            --label) label="${2:-}"; shift 2 || return 2 ;;
            *) echo "worktree-ceiling: unknown argument $1" >&2; return 2 ;;
        esac
    done
    case "$verb" in
        ceiling) wtc_ceiling; echo ;;
        alarm) wtc_alarm; echo ;;
        count) wtc_live_count "$primary" ;;
        check) wtc_check "$primary" "$label" ;;
        *) echo "usage: worktree-ceiling.sh ceiling|alarm|count|check [--primary DIR] [--label NAME]" >&2; return 2 ;;
    esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    _wtc_main "$@"
fi
