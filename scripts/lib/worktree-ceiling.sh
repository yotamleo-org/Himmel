#!/usr/bin/env bash
WTC_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/load-dotenv.sh
. "$WTC_HERE/load-dotenv.sh"
if [ -r "$WTC_HERE/workflow-guards.sh" ]; then
    # shellcheck source=scripts/lib/workflow-guards.sh
    . "$WTC_HERE/workflow-guards.sh"
fi

WTC_DEFAULT_CEILING=100
WTC_DEFAULT_ALARM=70

_wtc_uint() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    printf '%s' "$((10#$1))"
}

_wtc_config_value() {
    local file out line
    file="$(_himmel_config_dir)/config.json"
    [ -f "$file" ] || [ -L "$file" ] || return 1
    out=$([ -e "$file" ] && _himmel_policy_json "$file" "$1") || {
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

wtc_prune_allowed() {
    local file out
    [ "${DOCTORCAD_WORKTREE_PRUNE:-on}" != off ] || return 1
    file="$(_himmel_config_dir)/config.json"
    [ -f "$file" ] || [ -L "$file" ] || return 0
    out=$([ -e "$file" ] && _himmel_policy_json "$file" DOCTORCAD_WORKTREE_PRUNE) || {
        printf 'worktree-ceiling: %s cannot be read; no worktree clean-up\n' "$file" >&2
        return 1
    }
    [ "$out" != DOCTORCAD_WORKTREE_PRUNE=off ]
}

wtc_live_count() {
    local list t3 t3p
    list=$(set -o pipefail; git -C "${1:-.}" worktree list --porcelain -z | tr '\0' '\n') || return 1
    t3="$HOME/.t3/worktrees"
    t3p=$(cd "$t3" 2>/dev/null && pwd -P) || t3p="$t3"
    printf '%s\n' "$list" | awk -v a="/.claude/worktrees/" -v b="$t3/" -v c="$t3p/" '
        index($0, "worktree ") == 1 {
            if (++seen == 1) next
            p = substr($0, 10)
            if (index(p, a) > 0 || index(p, b) == 1 || index(p, c) == 1) n++
        }
        END { print n + 0 }'
}

wtc_check() {
    local primary="${1:-}" label="${2:-worktree}" live ceiling
    if command -v workflow_guard_enabled >/dev/null 2>&1; then
        workflow_guard_enabled worktree_ceiling || return 0
    fi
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
        prune-allowed) wtc_prune_allowed ;;
        enabled)
            if command -v workflow_guard_enabled >/dev/null 2>&1 && ! workflow_guard_enabled worktree_ceiling; then
                echo disabled
            else
                echo enabled
            fi
            ;;
        *) echo "usage: worktree-ceiling.sh ceiling|alarm|count|check|prune-allowed|enabled [--primary DIR] [--label NAME]" >&2; return 2 ;;
    esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    _wtc_main "$@"
fi
