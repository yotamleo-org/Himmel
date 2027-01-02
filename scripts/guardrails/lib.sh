#!/usr/bin/env bash
# scripts/guardrails/lib.sh - shared git-state predicates.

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
    _branch_set "${1:-.}"
    local rc=$?
    printf '%s' "$_BRANCH_OUT"
    return "$rc"
}

_BRANCH_OUT=""
_BRANCH_MEMO=""
_branch_set() {
    local dir="${1:-.}" memo=0 hit rc
    _BRANCH_OUT=""
    case "$dir" in *$'\n'*|*$'\t'*) ;; *) [ "${GUARD_MEMO:-0}" = "1" ] && memo=1 ;; esac
    if [ "$memo" = 1 ]; then
        case "$_BRANCH_MEMO" in
            *$'\n'"$dir"$'\t'*)
                hit="${_BRANCH_MEMO#*$'\n'"$dir"$'\t'}"
                hit="${hit%%$'\n'*}"
                _BRANCH_OUT="${hit#*$'\t'}"
                return "${hit%%$'\t'*}"
                ;;
        esac
    fi
    rc=0
    _branch_read "$dir" || rc=$?
    if [ "$memo" = 1 ] && [ "$rc" -ne 2 ]; then
        _BRANCH_MEMO="${_BRANCH_MEMO}"$'\n'"$dir"$'\t'"$rc"$'\t'"$_BRANCH_OUT"
    fi
    return "$rc"
}

_branch_read() {
    local dir="$1"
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
            _BRANCH_OUT="${ref#ref: refs/heads/}"
            ;;
        *)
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
    local rc=0
    _branch_set "${1:-.}" || rc=$?
    if [ "$rc" -eq 2 ]; then return 2; fi
    [ "$_BRANCH_OUT" = "main" ] || [ "$_BRANCH_OUT" = "master" ]
}

is_main_ref() {
    [ "${1:-}" = "refs/heads/main" ] || [ "${1:-}" = "refs/heads/master" ]
}

# The names under protectedBranches in one checkout, read the way scripts/precommit-packs/run.sh reads them.
_protected_setting() {
    local rest="" v=""
    if [ -f "$1/.himmel/config.json" ]; then
        rest=$(tr '\n\r' '  ' < "$1/.himmel/config.json" | sed -n -E 's/.*"protectedBranches"[[:space:]]*:[[:space:]]*(.*)/\1/p')
        case "$rest" in
            \[*) v=$(printf '%s' "$rest" | sed -n -E 's/^\[([^]"]*("[^"]*"[^]"]*)*)\].*/\1/p' | tr -d '"') ;;
            \"*) v=$(printf '%s' "$rest" | sed -n -E 's/^"([^"]*)".*/\1/p') ;;
        esac
    fi
    if [ -z "$v" ] && [ -f "$1/.himmel/packs.conf" ]; then
        v=$(sed -n 's/^[[:space:]]*protectedBranches[[:space:]]*=[[:space:]]*//p' "$1/.himmel/packs.conf" | tail -n 1)
    fi
    printf '%s' "$v"
}

# main and master are always protected; the setting adds names. A linked
# worktree also obeys the setting of the primary checkout.
is_protected_branch() {
    local branch="${1:-}" dir="${2:-.}" raw top="" common="" pat
    local -a pats=()
    case "$branch" in "") return 1 ;; main|master) return 0 ;; esac
    raw="${HIMMEL_PROTECTED_BRANCHES:-}"
    if [ -z "$raw" ]; then
        { IFS= read -r top; IFS= read -r common; } <<< "$(git -C "$dir" rev-parse --show-toplevel --git-common-dir 2>/dev/null)"
        [ -n "$top" ] || return 1
        raw=$(_protected_setting "$top")
        case "$common" in
            /*/.git|[A-Za-z]:*/.git)
                [ "${common%/.git}" = "$top" ] || raw="$raw $(_protected_setting "${common%/.git}")" ;;
        esac
    fi
    IFS=$', \t\r\n' read -r -d '' -a pats <<< "$raw" || true
    for pat in ${pats[@]+"${pats[@]}"}; do
        # shellcheck disable=SC2254
        case "$branch" in $pat) return 0 ;; esac
    done
    return 1
}

is_on_protected() {
    local rc=0
    _branch_set "${1:-.}" || rc=$?
    if [ "$rc" -eq 2 ]; then return 2; fi
    is_protected_branch "$_BRANCH_OUT" "${1:-.}"
}

is_protected_ref() {
    case "${1:-}" in refs/heads/?*) is_protected_branch "${1#refs/heads/}" ;; *) return 1 ;; esac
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
    local wrap='sudo([[:space:]]+'"$flg"'('"$val"')?)*|env([[:space:]]+('"$flg"'('"$val"')?|'"$ASSIGN"'))*|exec([[:space:]]+(-a'"$val"'|'"$flg"'))*|timeout([[:space:]]+'"$flg"'('"$val"')?)*'"$val"'|nohup([[:space:]]+--)?|nice([[:space:]]+(-n'"$val"'|--a[a-z-]*'"$val"'|'"$flg"'))*|time([[:space:]]+(-[of]'"$val"'|--[of][a-z-]*'"$val"'|'"$flg"'))*|xargs([[:space:]]+(-[adeilnps]'"$val"'|--[admp][a-z-]*'"$val"'|'"$flg"'))*|cmd([[:space:]]+/[[:alnum:]]+(:[[:alnum:]]+)?)*[[:space:]]+/c'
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
        _basename_set "$existing" || return 1
        comp="$_BASENAME_OUT"
        tail="$comp/$tail"
        prev="$existing"
        _dirname_set "$existing" && existing="$_DIRNAME_OUT" || existing="$prev"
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
    _repo_root_for_path_set "${1:-}" || return 1
    printf '%s\n' "$_RRFP_OUT"
}

_BASENAME_OUT=""
_basename_set() {
    local x="$1" y
    case "$x" in
        -*|"") _BASENAME_OUT=$(basename "$x") || return 1; return 0 ;;
    esac
    y="${x%"${x##*[!/]}"}"
    if [ -z "$y" ]; then _BASENAME_OUT="/"; else _BASENAME_OUT="${y##*/}"; fi
}

_DIRNAME_OUT=""
_dirname_set() {
    local x="$1" y
    case "$x" in
        -*|"") _DIRNAME_OUT=$(dirname "$x") || return 1; return 0 ;;
    esac
    y="${x%"${x##*[!/]}"}"
    if [ -z "$y" ]; then _DIRNAME_OUT="/"; return 0; fi
    case "$y" in
        */*) y="${y%/*}"; y="${y%"${y##*[!/]}"}"; _DIRNAME_OUT="${y:-/}" ;;
        *) _DIRNAME_OUT="." ;;
    esac
}

_RRFP_OUT=""
_repo_root_for_path_set() {
    local p="${1:-}"
    _RRFP_OUT=""
    [ -n "$p" ] || return 1
    local d
    if [ -d "$p" ]; then
        d="$p"
    else
        _dirname_set "$p" || return 1
        d="$_DIRNAME_OUT"
    fi
    local prev=""
    while [ "$d" != "$prev" ]; do
        if [ -e "$d/.git" ]; then
            _RRFP_OUT="${d%/}"
            return 0
        fi
        prev="$d"
        _dirname_set "$d" && d="$_DIRNAME_OUT" || d="$prev"
    done
    return 1
}

main_checkout_verdict() {
    local rc=0
    main_checkout_verdict_set "${1:-}" || rc=$?
    if [ -n "$_MCV_ROOT" ]; then printf '%s\n' "$_MCV_ROOT"; fi
    return "$rc"
}

_MCV_ROOT=""

_scratch_clone_exempt() {
    local repo="$1" uid base rest seg home_real
    uid=$(id -u 2>/dev/null) || return 1
    [ -d "$repo/.git" ] && [ ! -L "$repo/.git" ] && [ ! -e "$repo/.git/commondir" ] || return 1
    for base in "${TMPDIR:-}" /tmp; do
        base="${base%/}"
        [ -n "$base" ] || continue
        base=$(cd -P -- "$base" 2>/dev/null && pwd -P) || continue
        case "$repo" in
            "$base/claude-$uid/"*) ;;
            *) continue ;;
        esac
        rest="${repo#"$base/claude-$uid/"}"
        seg="${rest%%/*}"; [ -n "$seg" ] || continue; rest="${rest#*/}"
        seg="${rest%%/*}"; [ -n "$seg" ] && [ "$seg" != "$rest" ] || continue; rest="${rest#*/}"
        [ "${rest%%/*}" = scratchpad ] && [ "${rest#*/}" != "$rest" ] && [ -n "${rest#*/}" ] || continue
        _scratch_clone_checks "$repo"
        return $?
    done
    home_real=$(cd -P -- "${HOME:-/nonexistent}" 2>/dev/null && pwd -P) || return 1
    case "$repo" in
        "$home_real/.himmel/scratch/"?*) _scratch_clone_checks "$repo"; return $? ;;
    esac
    return 1
}

_scratch_clone_checks() {
    local repo="$1" proj_dir proj_primary ap aprc=0
    [ ! -e "$repo/.himmel-dev" ] || return 1
    if [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then
        proj_dir=$(cd -P -- "$CLAUDE_PROJECT_DIR" 2>/dev/null && pwd -P) || proj_dir=""
        proj_primary=""
        [ -z "$proj_dir" ] || proj_primary=$(primary_checkout_root "$proj_dir" 2>/dev/null) || proj_primary=""
        { [ "$repo" = "$proj_dir" ] || [ "$repo" = "$proj_primary" ]; } && return 1
    fi
    _scratch_clone_self_contained "$repo" || return 1
    ap="$(cd -P -- "$(dirname "${BASH_SOURCE[0]}")/../handover/chief-kit" 2>/dev/null && pwd -P)/adopted-primary.sh"
    [ -f "$ap" ] || return 1
    bash "$ap" "$repo" >/dev/null 2>&1 || aprc=$?
    [ "$aprc" -eq 1 ] || return 1
    return 0
}

_scratch_clone_self_contained() {
    local repo="$1" out gd gcd wt cw cwrc=0 odd
    out=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
        git -C "$repo" rev-parse --path-format=absolute --git-dir --git-common-dir --show-toplevel 2>/dev/null) || return 1
    { IFS= read -r gd; IFS= read -r gcd; IFS= read -r wt; } <<EOF
$out
EOF
    [ -n "$gd" ] && [ -n "$gcd" ] && [ -n "$wt" ] || return 1
    gd=$(cd -P -- "$gd" 2>/dev/null && pwd -P) || return 1
    gcd=$(cd -P -- "$gcd" 2>/dev/null && pwd -P) || return 1
    wt=$(cd -P -- "$wt" 2>/dev/null && pwd -P) || return 1
    [ "$gd" = "$repo/.git" ] && [ "$gcd" = "$repo/.git" ] && [ "$wt" = "$repo" ] || return 1
    odd=$(find "$repo/.git" \( -type l -o \( -type f -links +1 \) \) -print 2>/dev/null) || return 1
    [ -z "$odd" ] || return 1
    cw=$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
        git -C "$repo" config --get core.worktree 2>/dev/null) || cwrc=$?
    [ "$cwrc" -eq 1 ] && [ -z "$cw" ] || return 1
    return 0
}

_SCRATCHPAD_ROOT=""
_SCRATCHPAD_BASE=""
_in_uid_scratchpad_set() {
    local file="$1" uid base rest proj sess
    _SCRATCHPAD_ROOT=""
    _SCRATCHPAD_BASE=""
    uid=$(id -u 2>/dev/null) || return 1
    for base in "${TMPDIR:-}" /tmp; do
        base="${base%/}"
        [ -n "$base" ] || continue
        base=$(cd -P -- "$base" 2>/dev/null && pwd -P) || continue
        case "$file" in
            "$base/claude-$uid/"*) ;;
            *) continue ;;
        esac
        rest="${file#"$base/claude-$uid/"}"
        proj="${rest%%/*}"; [ -n "$proj" ] && [ "$proj" != "$rest" ] || continue; rest="${rest#*/}"
        sess="${rest%%/*}"; [ -n "$sess" ] && [ "$sess" != "$rest" ] || continue; rest="${rest#*/}"
        case "$rest" in
            scratchpad|scratchpad/*)
                _SCRATCHPAD_ROOT="$base/claude-$uid/$proj/$sess/scratchpad"
                _SCRATCHPAD_BASE="$base"
                return 0
                ;;
        esac
    done
    return 1
}

_stray_git_above_scratchpad() {
    local file="$1" repo="$2"
    _in_uid_scratchpad_set "$file" || return 1
    [ "$repo" != "$_SCRATCHPAD_ROOT" ] || return 1
    case "$_SCRATCHPAD_ROOT/" in "$repo/"*) ;; *) return 1 ;; esac
    case "$repo/" in "$_SCRATCHPAD_BASE/"*) ;; *) return 1 ;; esac
    [ -d "$repo/.git" ] && [ ! -L "$repo/.git" ] || return 1
    local entry parent
    for entry in HEAD commondir gitdir; do
        [ ! -e "$repo/.git/$entry" ] && [ ! -L "$repo/.git/$entry" ] || return 1
    done
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 && return 1
    parent="${repo%/*}"
    [ -n "$parent" ] || parent="/"
    ! _repo_root_for_path_set "$parent"
}

main_checkout_verdict_set() {
    local file_real="${1:-}"
    local repo_real=""
    _MCV_ROOT=""
    _repo_root_for_path_set "$file_real" && repo_real="$_RRFP_OUT" || repo_real=""
    [ -n "$repo_real" ] || return 0
    repo_real="${repo_real%/}"

    case "$file_real" in
        "$repo_real"/handovers/*)
            _MCV_ROOT="$repo_real"
            return 0
            ;;
    esac

    if _scratch_clone_exempt "$repo_real"; then
        _MCV_ROOT="$repo_real"
        return 0
    fi

    local branch_rc=0
    is_on_protected "$repo_real" || branch_rc=$?

    local block_reason=""
    if [ "$branch_rc" -eq 1 ]; then
        if [ ! -d "$repo_real/.git" ]; then
            _MCV_ROOT="$repo_real"
            return 0
        fi
        block_reason="primary-feature"
    elif [ "$branch_rc" -eq 0 ]; then
        block_reason="main"
    else
        if _stray_git_above_scratchpad "$file_real" "$repo_real"; then
            _MCV_ROOT="$repo_real"
            return 0
        fi
        _MCV_ROOT="$repo_real"
        return 3
    fi

    local base="${file_real##*/}"
    if ! is_secret_basename "$file_real" && [ "$base" != ".single-writer" ]; then
        local ls_rc=0
        git -C "$repo_real" ls-files --error-unmatch -- "$file_real" >/dev/null 2>&1 || ls_rc=$?
        if [ "$ls_rc" -eq 1 ] && git -C "$repo_real" check-ignore -q -- "$file_real" >/dev/null 2>&1; then
            _MCV_ROOT="$repo_real"
            return 0
        fi
    fi

    if [ "${EDIT_ON_MAIN_OK:-0}" = "1" ]; then
        _MCV_ROOT="$repo_real"
        return 0
    fi

    if [ -f "$repo_real/.single-writer" ]; then
        _MCV_ROOT="$repo_real"
        return 0
    fi

    _MCV_ROOT="$repo_real"
    if [ "$block_reason" = "primary-feature" ]; then
        return 2
    fi
    return 1
}
