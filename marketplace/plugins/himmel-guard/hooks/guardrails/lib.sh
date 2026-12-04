#!/usr/bin/env bash
# scripts/guardrails/lib.sh - shared git-state predicates.
#
# Sourced by (non-exhaustive - grep for `guardrails/lib.sh` for the full
# consumer set):
#   - scripts/hooks/check-worktree-isolation.sh
#   - scripts/hooks/check-pr-lane-isolation.sh
#   - scripts/hooks/check-merged-branch.sh
#   - scripts/hooks/check-push-target.sh
#   - scripts/hooks/block-edit-on-main.sh
#   - scripts/hooks/block-read-secrets.sh
#   - scripts/guardrails/guard-gh.sh
#
# Contract: each predicate returns one of:
#   0 - true  (predicate holds)
#   1 - false (predicate does not hold)
#   2 - internal error: predicate cannot be evaluated (git missing, repo
#       broken, required ref absent). Callers MUST treat rc=2 as fail-closed.
#
# rc=2 is silent (predicates do NOT print to stderr); the caller is the right
# place to emit a context-specific diagnostic on fail-closed paths. Use the
# `guard_call` helper below in `if` contexts - bare `if predicate; then ...`
# collapses rc=1 and rc=2 into one branch and silently fails-OPEN on errors.
#
# Each predicate accepts an optional first arg DIR (defaults to PWD).
# Exception: `is_main_ref` takes a ref string (not a directory) as its only
# arg; see its docstring.

set -uo pipefail

guard_call() {
    local name="$1"; shift
    "$name" "$@"
    local rc=$?
    if [ "$rc" -eq 2 ]; then
        echo "guardrails: $name returned rc=2 (internal error) - fail-closed" >&2
        exit 2
    fi
    return "$rc"
}

_branch() {
    local dir="${1:-.}"
    local git_dir
    git_dir=$(git -C "$dir" rev-parse --absolute-git-dir 2>/dev/null) || return 2
    local head_file="${git_dir}/HEAD"
    if [ ! -f "$head_file" ]; then
        return 2
    fi
    local ref
    ref=$(cat "$head_file") || return 2
    case "$ref" in
        "ref: refs/heads/"*)
            printf '%s' "${ref#ref: refs/heads/}"
            ;;
        *)
            printf ''
            return 1
            ;;
    esac
}

default_branch() {
    local dir="${1:-.}" ref b
    if ref=$(git -C "$dir" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null); then
        b="${ref#origin/}"
        [ -n "$b" ] && { printf '%s' "$b"; return 0; }
    fi
    local has_main=0 has_master=0
    if git -C "$dir" rev-parse --verify --quiet refs/heads/main   >/dev/null 2>&1; then has_main=1; fi
    if git -C "$dir" rev-parse --verify --quiet refs/heads/master >/dev/null 2>&1; then has_master=1; fi
    if [ "$has_main" = 1 ] && [ "$has_master" = 1 ]; then
        echo "guardrails: default_branch - both local 'main' and 'master' exist and origin/HEAD is unset; defaulting to 'main' (run 'git remote set-head origin -a' to disambiguate)" >&2
        printf 'main'; return 0
    fi
    if [ "$has_main" = 1 ];   then printf 'main';   return 0; fi
    if [ "$has_master" = 1 ]; then printf 'master'; return 0; fi
    b=$(git -C "$dir" config init.defaultBranch 2>/dev/null)
    [ -n "$b" ] && { printf '%s' "$b"; return 0; }
    printf 'main'
}

is_on_main() {
    local b rc
    b=$(_branch "${1:-.}"); rc=$?
    if [ "$rc" -eq 2 ]; then return 2; fi
    [ "$b" = "main" ] || [ "$b" = "master" ]
}

is_main_ref() {
    [ "${1:-}" = "refs/heads/main" ] || [ "${1:-}" = "refs/heads/master" ]
}

is_dirty() {
    local dir="${1:-.}"
    local out
    out=$(git -C "$dir" status --porcelain 2>/dev/null) || {
        echo "is_dirty: git status failed in $dir - treating as dirty" >&2
        return 0
    }
    [ -n "$out" ]
}

is_merged_into_main() {
    local dir="${1:-.}"
    local b rc
    b=$(_branch "$dir"); rc=$?
    if [ "$rc" -eq 2 ]; then return 2; fi
    if [ -z "$b" ] || [ "$b" = "main" ] || [ "$b" = "master" ]; then
        return 1
    fi
    local db
    db=$(default_branch "$dir")
    if ! git -C "$dir" rev-parse --verify --quiet "refs/heads/$db" >/dev/null 2>&1; then
        return 2
    fi

    local ahead
    ahead=$(git -C "$dir" rev-list "$db..HEAD" --count 2>/dev/null) || return 2
    if [ "$ahead" = "0" ]; then
        local head_sha first_parents
        head_sha=$(git -C "$dir" rev-parse HEAD 2>/dev/null) || return 2
        first_parents=$(git -C "$dir" rev-list --first-parent "$db" 2>/dev/null) || return 2
        case "$first_parents" in
            "$head_sha"|"$head_sha"$'\n'*|*$'\n'"$head_sha"|*$'\n'"$head_sha"$'\n'*)
                return 1
                ;;
        esac
    fi

    local merged_raw merged
    merged_raw=$(git -C "$dir" branch --merged "$db" 2>/dev/null) || return 2
    merged=$(printf '%s\n' "$merged_raw" | sed 's/^[* ]*//' | grep -Fx -- "$b" || true)
    if [ -n "$merged" ]; then
        return 0
    fi

    local unique_raw unique
    unique_raw=$(git -C "$dir" log --cherry-pick --right-only --no-merges "$db...HEAD" --pretty=format:'%h' 2>/dev/null) || return 2
    unique=$(printf '%s' "$unique_raw" | head -1)
    if [ -z "$unique" ]; then
        return 0
    fi
    return 1
}

is_behind_origin_main() {
    local dir="${1:-.}"
    local db
    db=$(default_branch "$dir")
    if ! git -C "$dir" rev-parse --verify --quiet "refs/remotes/origin/$db" >/dev/null 2>&1; then
        return 1
    fi
    local behind
    behind=$(git -C "$dir" rev-list "HEAD..origin/$db" --count 2>/dev/null) || return 2
    [ "${behind:-0}" -gt 0 ]
}

primary_checkout_root() {
    local d="${1:-.}" bare git_dir common_dir top
    bare=$(git -C "$d" rev-parse --is-bare-repository 2>/dev/null) || return 1
    [ "$bare" = "false" ] || return 1
    git_dir=$(git -C "$d" rev-parse --absolute-git-dir 2>/dev/null) || return 1
    git_dir=$(cd "$git_dir" 2>/dev/null && pwd) || return 1
    common_dir=$(git -C "$d" rev-parse --git-common-dir 2>/dev/null) || return 1
    common_dir=$(cd "$d" 2>/dev/null && cd "$common_dir" 2>/dev/null && pwd) || return 1
    if [ "$git_dir" = "$common_dir" ]; then
        top=$(git -C "$d" rev-parse --show-toplevel 2>/dev/null) || return 1
    else
        top=$(dirname "$common_dir")
    fi
    printf '%s\n' "$top"
}

_himmel_dev_marker_path() {
    local d="${1:-.}" top
    top=$(primary_checkout_root "$d") || return 1
    printf '%s/.himmel-dev' "$top"
}

is_himmel_dev_repo() {
    local d="${1:-.}" m
    m=$(_himmel_dev_marker_path "$d") || return 2
    [ -f "$m" ]
}

warn_doc_guard_off() {
    local d="${1:-.}" m
    m=$(_himmel_dev_marker_path "$d") || m=""
    if [ -n "$m" ] && [ -f "$d/docs/commands-catalog.md" ] && [ -f "$d/.pre-commit-config.yaml" ] && [ ! -f "$m" ]; then
        echo "⚠ doc-guard is OFF: this looks like a himmel-source checkout but .himmel-dev is missing. Run 'touch \"$m\"' (see docs/contributing.md) to enable the catalog-sync gate." >&2
    fi
    return 0
}

_tolower_ascii() {
    _TOLOWER_OUT="$1"
    case "$_TOLOWER_OUT" in
        *[ABCDEFGHIJKLMNOPQRSTUVWXYZ]*) ;;
        *) return 0 ;;
    esac
    local b="$_TOLOWER_OUT"
    if [ "${#b}" -gt 256 ]; then
        b=$(printf '%sx' "$b" | LC_ALL=C tr '[:upper:]' '[:lower:]')
        _TOLOWER_OUT="${b%x}"
        return 0
    fi
    b="${b//A/a}"; b="${b//B/b}"; b="${b//C/c}"; b="${b//D/d}"
    b="${b//E/e}"; b="${b//F/f}"; b="${b//G/g}"; b="${b//H/h}"
    b="${b//I/i}"; b="${b//J/j}"; b="${b//K/k}"; b="${b//L/l}"
    b="${b//M/m}"; b="${b//N/n}"; b="${b//O/o}"; b="${b//P/p}"
    b="${b//Q/q}"; b="${b//R/r}"; b="${b//S/s}"; b="${b//T/t}"
    b="${b//U/u}"; b="${b//V/v}"; b="${b//W/w}"; b="${b//X/x}"
    b="${b//Y/y}"; b="${b//Z/z}"
    _TOLOWER_OUT="$b"
}

guard_cmdpos_grammar() {
    EXEPFX='["'\'']?([a-z]:)?(([^[:space:]|;&(`"'\'')]|[)][^({[:space:]])*[)]?[/\\])?'
    EXEPFX_X='["'\'']?([a-z]:)?([^[:space:]|;&`"'\'']*[/\\])?'
    ASSIGN='[[:alnum:]_]+=('\''[^'\'']*'\''|"[^"]*"|[^[:space:]|;&]*)'
    local kw='(do|then|else|elif|if|while|until|function[[:space:]]+[^[:space:]]+|[!]|[{])'
    local qa=\''[^'\'']*'\' qd='"([^"\\]|\\.)*"' qe='\\.'
    local qc='\$'\''([^'\''\\]|\\.)*'\' bare='[^[:space:]'\''"\\$]'
    local seg='('"$qa"'|'"$qd"'|'"$qe"'|'"$bare"'|\$*'"$qc"'|\$+('"$qd"'|'"$qe"'|'"$bare"'))'
    local seg1='('"$qa"'|'"$qd"'|'"$qe"'|[^-[:space:]'\''"\\$]|\$*'"$qc"'|\$+('"$qd"'|'"$qe"'|'"$bare"'))'
    CMDVAL='[[:space:]]+('"$seg1$seg"'*\$*|'"$qa"'|"[^"]*"|[^-[:space:]][^[:space:]]*)'
    CMDFLG='-('"$seg"'+\$*|[^[:space:]]+)'
    local val="$CMDVAL" flg="$CMDFLG"
    local wrap='sudo([[:space:]]+'"$flg"'('"$val"')?)*|env([[:space:]]+('"$flg"'('"$val"')?|'"$ASSIGN"'))*|exec([[:space:]]+(-a'"$val"'|'"$flg"'))*|timeout([[:space:]]+'"$flg"'('"$val"')?)*'"$val"'|nohup([[:space:]]+--)?|nice([[:space:]]+(-n'"$val"'|--a[a-z-]*'"$val"'|'"$flg"'))*|time([[:space:]]+(-[of]'"$val"'|--[of][a-z-]*'"$val"'|'"$flg"'))*|xargs([[:space:]]+(-[adeilnps]'"$val"'|--[admp][a-z-]*'"$val"'|'"$flg"'))*|cmd(\.exe)?([[:space:]]+/[[:alnum:]]+(:[[:alnum:]]+)?)*[[:space:]]+/c|(powershell|pwsh)(\.exe)?([[:space:]]+-[^[:space:]]+)*[[:space:]]+-c[[:alnum:]]*'
    CMDPOS_PFX='(('"$ASSIGN"'|'"$kw"'|'"$EXEPFX"'('"$wrap"'))[[:space:]]+)*'"$EXEPFX"
    # shellcheck disable=SC2034 # consumed by the CALLER after sourcing
    CMDPOS_PFX_X='(('"$ASSIGN"'|'"$kw"'|'"$EXEPFX_X"'('"$wrap"'))[[:space:]]+)*'"$EXEPFX_X"
    # shellcheck disable=SC2034 # consumed by the CALLER after sourcing, not in this file
    CMDPOS='(^|[|;&(`]|[)][[:space:]]*[{])[[:space:]]*'"$CMDPOS_PFX"
}

guard_long_opt_name() {
    local tok="$1" rest
    rest="${tok#--}"
    # shellcheck disable=SC2034 # GUARD_LOPT_VAL/GUARD_LOPT_HAS_EQ consumed by callers after sourcing, not in this file
    case "$rest" in
        *=*) GUARD_LOPT_NAME="${rest%%=*}"; GUARD_LOPT_VAL="${rest#*=}"; GUARD_LOPT_HAS_EQ=1 ;;
        *)   GUARD_LOPT_NAME="$rest"; GUARD_LOPT_VAL=""; GUARD_LOPT_HAS_EQ=0 ;;
    esac
}

guard_is_long_abbrev() {
    local full="$1" tok="$2"
    guard_long_opt_name "$tok"
    [ -n "$GUARD_LOPT_NAME" ] || return 1
    case "$full" in
        "$GUARD_LOPT_NAME"*) return 0 ;;
        *) return 1 ;;
    esac
}

is_secret_basename() {
    local p="${1#\"}"; p="${p#\'}"
    p="${p%\"}"; p="${p%\'}"
    local base="${p##*/}"
    base="${base##*\\}"
    _tolower_ascii "$base"
    base="$_TOLOWER_OUT"
    while :; do
        case "$base" in
            *" "|*.) base="${base%?}" ;;
            *)       break ;;
        esac
    done
    case "$base" in
        .env.example|.env.sample|.env.template|.env.dist) return 1 ;;
        .env|.env.*|.envrc|id_rsa|id_ed25519|credentials.json|secrets.yaml|secrets.yml)
            return 0 ;;
        key-[a-z].env|adc.json|application_default_credentials.json|credentials.db|access_tokens.db)
            return 0 ;;
        *.pem|*.key|*.p12|*.pfx)
            return 0 ;;
    esac
    return 1
}

_guard_is_drive_root() {
    case "$1" in
        [A-Za-z]:|[A-Za-z]:/|[A-Za-z]:\\) return 0 ;;
        *) return 1 ;;
    esac
}

_guard_collapse_dotdot() {
    local base="$1" tail="$2" comp
    while [ -n "$tail" ]; do
        comp="${tail%%/*}"
        case "$tail" in
            */*) tail="${tail#*/}" ;;
            *)   tail="" ;;
        esac
        case "$comp" in
            ""|".") : ;;
            "..")
                case "$base" in
                    /) : ;;
                    *) base="${base%/*}"; [ -n "$base" ] || base="/" ;;
                esac
                ;;
            *)
                case "$base" in
                    /) base="/$comp" ;;
                    *) base="$base/$comp" ;;
                esac
                ;;
        esac
    done
    printf '%s' "$base"
}

_guard_resolve_existing_prefix() {
    local existing="${1:-}" tail="${2:-}" comp prev=""
    [ -n "$existing" ] || return 1
    while [ ! -d "$existing" ] && [ "$existing" != "$prev" ] && [ "$existing" != "/" ] \
          && ! _guard_is_drive_root "$existing"; do
        comp=$(basename "$existing")
        tail="$comp/$tail"
        prev="$existing"
        existing=$(dirname "$existing") || existing="$prev"
    done

    local resolved
    if _guard_is_drive_root "$existing" && [ ! -d "$existing" ]; then
        resolved="$existing"
    else
        resolved=$(cd "$existing" 2>/dev/null && pwd -P) || return 1
    fi
    [ -n "$resolved" ] || return 1

    _guard_collapse_dotdot "$resolved" "$tail"
}

_guard_canon_path_impl() {
    local path="${1:-}" follow="${2:-1}"
    [ -n "$path" ] || return 1
    case "$path" in
        /*|[A-Za-z]:/*|[A-Za-z]:\\*) : ;;
        *) path="$PWD/$path" ;;
    esac

    local existing="$path" tail="" comp

    if [ "$follow" = "0" ] && [ -L "$existing" ]; then
        comp=$(basename "$existing")
        tail="$comp/"
        existing=$(dirname "$existing") || existing="$path"
    fi

    local resolved
    resolved=$(_guard_resolve_existing_prefix "$existing" "$tail") || return 1

    if [ "$follow" = "1" ]; then
        local _guard_symlink_max_hops=40
        local _guard_symlink_depth=0 _guard_link_target _guard_link_dir _guard_link_realdir
        while [ "$_guard_symlink_depth" -lt "$_guard_symlink_max_hops" ] && [ -L "$resolved" ]; do
            _guard_link_target=$(readlink "$resolved" 2>/dev/null) || break
            [ -n "$_guard_link_target" ] || break
            case "$_guard_link_target" in
                /*|[A-Za-z]:/*|[A-Za-z]:\\*)
                    resolved="$_guard_link_target"
                    ;;
                *)
                    _guard_link_dir="${resolved%/*}"
                    [ -n "$_guard_link_dir" ] || _guard_link_dir="/"
                    resolved=$(_guard_collapse_dotdot "$_guard_link_dir" "$_guard_link_target")
                    ;;
            esac
            _guard_link_realdir=$(_guard_resolve_existing_prefix "$resolved")
            if [ -n "$_guard_link_realdir" ]; then
                resolved="$_guard_link_realdir"
            fi
            _guard_symlink_depth=$((_guard_symlink_depth+1))
        done

        if [ "$_guard_symlink_depth" -ge "$_guard_symlink_max_hops" ] && [ -L "$resolved" ]; then
            return 1
        fi
    fi

    printf '%s\n' "$resolved"
}

guard_canon_path() {
    _guard_canon_path_impl "${1:-}" 1
}

guard_canon_path_nofollow() {
    _guard_canon_path_impl "${1:-}" 0
}

repo_root_for_path() {
    local p="${1:-}"
    [ -n "$p" ] || return 1
    local d
    if [ -d "$p" ]; then
        d="$p"
    else
        d=$(dirname "$p") || return 1
    fi
    local prev=""
    while [ "$d" != "$prev" ]; do
        if [ -e "$d/.git" ]; then
            printf '%s\n' "${d%/}"
            return 0
        fi
        prev="$d"
        d=$(dirname "$d") || d="$prev"
    done
    return 1
}

main_checkout_verdict() {
    local file_real="${1:-}"
    local repo_real=""
    repo_real=$(repo_root_for_path "$file_real") || repo_real=""
    [ -n "$repo_real" ] || return 0
    repo_real="${repo_real%/}"

    case "$file_real" in
        "$repo_real"/handovers/*)
            printf '%s\n' "$repo_real"
            return 0
            ;;
    esac

    local branch_rc=0
    is_on_main "$repo_real" || branch_rc=$?

    local block_reason=""
    if [ "$branch_rc" -eq 1 ]; then
        if [ ! -d "$repo_real/.git" ]; then
            printf '%s\n' "$repo_real"
            return 0
        fi
        block_reason="primary-feature"
    elif [ "$branch_rc" -eq 0 ]; then
        block_reason="main"
    else
        printf '%s\n' "$repo_real"
        return 3
    fi

    local base="${file_real##*/}"
    if ! is_secret_basename "$file_real" && [ "$base" != ".single-writer" ]; then
        local ls_rc=0
        git -C "$repo_real" ls-files --error-unmatch -- "$file_real" >/dev/null 2>&1 || ls_rc=$?
        if [ "$ls_rc" -eq 1 ] && git -C "$repo_real" check-ignore -q -- "$file_real" >/dev/null 2>&1; then
            printf '%s\n' "$repo_real"
            return 0
        fi
    fi

    if [ "${EDIT_ON_MAIN_OK:-0}" = "1" ]; then
        printf '%s\n' "$repo_real"
        return 0
    fi

    if [ -f "$repo_real/.single-writer" ]; then
        printf '%s\n' "$repo_real"
        return 0
    fi

    printf '%s\n' "$repo_real"
    if [ "$block_reason" = "primary-feature" ]; then
        return 2
    fi
    return 1
}
