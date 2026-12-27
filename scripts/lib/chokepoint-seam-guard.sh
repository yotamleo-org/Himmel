#!/usr/bin/env bash
# Sourced by registered chokepoints to check seams against the session launch environment.
# A missing or mismatched copy project exits 2 during sourcing. A guard refusal exits 96.

CHECK_PROJECT=""
_csg_lib_dir=${BASH_SOURCE[0]%/*}
[[ ${BASH_SOURCE[0]} == */* ]] || _csg_lib_dir=.
if [ -r "$_csg_lib_dir/check-project.sh" ]; then
    # shellcheck disable=SC1091
    . "$_csg_lib_dir/check-project.sh"
elif [[ $(CDPATH='' builtin cd -P -- "$_csg_lib_dir" && builtin pwd -P) == */.himmel/phase/copies/* ]]; then
    echo "chokepoint-seam-guard.sh: check-project.sh is missing in this copy - refusing" >&2
    exit 2
fi
_csg_check_project=$CHECK_PROJECT

CSG_DENY_RC=96

_csg_bin() {
    local d
    for d in /usr/bin /bin /usr/local/bin; do
        if [ -x "$d/$1" ]; then printf '%s' "$d/$1"; return 0; fi
    done
    printf '%s' "/nonexistent/$1"
    return 1
}

_csg_env_get() {
    local kv
    while IFS= read -r -d '' kv; do
        case "$kv" in
            "$2="*) printf '%s' "${kv#*=}"; return 0 ;;
        esac
    done < "$1"
    return 1
}

_csg_settings_get() {
    local out
    [ -r "$1" ] || return 1
    # shellcheck disable=SC2016 # a jq program, not shell
    out=$("$(_csg_bin jq)" -j --arg n "$2" 'if (.env|type)=="object" and (.env|has($n)) then "1" + (.env[$n]|tostring) else "0" end' "$1" 2>/dev/null; printf x)
    case "$out" in
        1*) out="${out#1}"; printf '%s' "${out%x}"; return 0 ;;
    esac
    return 1
}

_csg_verdict() {
    local base="$1" anchor="$2" root="$3" seams="$4" kv n=0 seam bset bval sf v rc=0
    shift 4
    [ -n "$anchor" ] && [ -n "$root" ] || return 0
    [ "$root" -ef "$anchor" ] || return 0
    [ -r "$base" ] || return 2
    while IFS= read -r -d '' kv; do n=$((n + 1)); done < "$base"
    [ "$n" -gt 0 ] || return 2
    for seam in $seams; do
        case "$seam" in
            [A-Za-z_]*) ;;
            *) printf '%s\n' "$seam"; rc=1; continue ;;
        esac
        case "$seam" in
            *[!A-Za-z0-9_]*) printf '%s\n' "$seam"; rc=1; continue ;;
        esac
        bset=0; bval=""
        if v=$(_csg_env_get "$base" "$seam"; r=$?; printf x; exit "$r"); then
            bset=1; bval="${v%x}"
        else
            for sf in "$@"; do
                if v=$(_csg_settings_get "$sf" "$seam"; r=$?; printf x; exit "$r"); then
                    bset=1; bval="${v%x}"; break
                fi
            done
        fi
        if [ -n "${!seam+x}" ]; then
            if [ "$bset" -eq 0 ] || [ "${!seam}" != "$bval" ]; then
                printf '%s\n' "$seam"; rc=1
            fi
        elif [ "$bset" -eq 1 ]; then
            printf '%s\n' "$seam"; rc=1
        fi
    done
    return "$rc"
}

_csg_is_claude() {
    local exe a0="" a1=""
    exe=$("$(_csg_bin readlink)" "$1/$2/exe" 2>/dev/null) || exe=""
    [ "${exe##*/}" = claude ] && return 0
    case "$exe" in
        */claude/versions/*) return 0 ;;
    esac
    if [ -r "$1/$2/cmdline" ]; then
        { IFS= read -r -d '' a0; IFS= read -r -d '' a1; } < "$1/$2/cmdline" || true
    fi
    [ -n "$a0" ] && [ "${a0##*/}" = claude ] && return 0
    case "${a0##*/}|$a1" in
        node\|*/@anthropic-ai/claude-code/cli.js | node\|*/@anthropic-ai/claude-code/cli.mjs) return 0 ;;
    esac
    return 1
}

_csg_is_bg_service() {
    local a0="" a1="" a2="" a3=""
    [ -r "$1/$2/cmdline" ] || return 1
    { IFS= read -r -d '' a0; IFS= read -r -d '' a1; IFS= read -r -d '' a2; IFS= read -r -d '' a3; } < "$1/$2/cmdline" || true
    [ "$a1" = daemon ] && [ "$a2" = run ] && return 0 # t13b-ok: matches an existing claude service argv, starts nothing
    [ "${a0##*/}" = node ] && [ "$a2" = daemon ] && [ "$a3" = run ] && return 0 # t13b-ok: matches an existing claude service argv, starts nothing
    return 1
}

_csg_has_marker() {
    local kv
    [ -r "$1" ] || return 1
    while IFS= read -r -d '' kv; do
        case "$kv" in
            CLAUDECODE=?* | CLAUDE_CODE_*=?* | HIMMEL_CONSOLE_LEG=?*) return 0 ;;
        esac
    done < "$1"
    return 1
}

_csg_find_outermost() {
    local proc="$1" pid="$2" found="" stat rest ppid i=0
    case "$pid" in
        '' | *[!0-9]*) return 2 ;;
    esac
    while [ "$pid" -gt 0 ]; do
        i=$((i + 1))
        [ "$i" -le 4096 ] || return 2
        stat=""
        [ -r "$proc/$pid/stat" ] || return 2
        IFS= read -r stat < "$proc/$pid/stat" || [ -n "$stat" ] || return 2
        if _csg_is_claude "$proc" "$pid"; then found="$pid"; fi
        rest="${stat##*) }"
        [ "$rest" != "$stat" ] || return 2
        ppid=""
        read -r _ ppid _ <<EOF
$rest
EOF
        case "$ppid" in
            '' | *[!0-9]*) return 2 ;;
        esac
        [ "$ppid" != "$pid" ] || return 2
        pid="$ppid"
    done
    printf '%s' "$found"
    return 0
}

_csg_registry_seams() {
    # shellcheck disable=SC2016 # a jq program, not shell
    "$(_csg_bin jq)" -er --arg k "$2" '.[$k] | select(. != null) | ((.seam_env_vars // []) - (.internal_seams // [])) | join(" ")' "$1" 2>/dev/null
}

_csg_overlay_files() {
    local home
    if [ "$1" -ef "$2" ]; then
        printf '%s\n' "$1/.claude/settings.local.json" "$1/.claude/settings.json"
    fi
    _csg_env_get "$3" CLAUDE_CONFIG_DIR >/dev/null && return 0
    if home=$(_csg_env_get "$3" HOME); then
        printf '%s\n' "$home/.claude/settings.json"
    fi
    return 0
}

_csg_valid_anchor() {
    case "$1" in
        /*) [ -d "$1" ] && printf '%s' "$1" ;;
    esac
    return 0
}

_csg_primary_of() {
    local common
    common=$("$(_csg_bin env)" -i "$(_csg_bin git)" -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
    case "$common" in
        */.git) printf '%s' "${common%/.git}" ;;
    esac
    return 0
}

_csg_orphan() {
    local primary seams seam set=""
    _csg_has_marker "$1/$2/environ" || return 0
    primary=$(_csg_primary_of "$5")
    [ -n "$primary" ] && [ "$5" -ef "$primary" ] || return 0
    if seams=$(_csg_registry_seams "$5/scripts/chokepoints.json" "$3"); then :; else
        _csg_deny "$4" "cannot read its seams from scripts/chokepoints.json"
    fi
    for seam in $seams; do
        case "$seam" in
            [A-Za-z_]*) ;;
            *) continue ;;
        esac
        case "$seam" in
            *[!A-Za-z0-9_]*) continue ;;
        esac
        [ -n "${!seam+x}" ] && set="$set $seam"
    done
    [ -z "$set" ] && return 0
    _csg_deny "$4" "no Claude Code session ancestor, yet this process carries Claude Code markers and seam(s)${set} are set - a detached or headless (--bg) launch cannot pass seams to chokepoints; use a headed worker"
}

_csg_deny() {
    echo "$1: $2 - refusing" >&2
    exit "$CSG_DENY_RC"
}

chokepoint_seam_guard() {
    if [ -r /proc/self/stat ] && [ "$("$(_csg_bin uname)" -s 2>/dev/null)" = Linux ]; then
        _csg_procfs /proc || _csg_deny "${1##*/}" "/proc is not a procfs mount on a Linux host"
    fi
    _csg_gate /proc "$$" "$1"
}

_csg_procfs() {
    [ "$("$(_csg_bin stat)" -f -c %T "$1" 2>/dev/null)" = proc ]
}

_csg_gate() {
    local proc="$1" start="$2" key="$3" name="${3##*/}" os="${4:-}" pid env cwd anchor="" root seams bad files f home bgsvc=0
    if [ ! -r "$proc/self/stat" ]; then
        [ -n "$os" ] || os=$("$(_csg_bin uname)" -s 2>/dev/null) || os=Linux
        [ "$os" != Linux ] || _csg_deny "$name" "no readable /proc on a Linux host"
        return 0
    fi
    if pid=$(_csg_find_outermost "$proc" "$start"); then :; else
        _csg_deny "$name" "cannot walk this process's ancestry in /proc"
    fi
    root=$("$(_csg_bin readlink)" -f "${_csg_check_project:-$_csg_lib_dir/../..}" 2>/dev/null) || root=""
    [ -n "$root" ] || _csg_deny "$name" "cannot resolve this copy's tree"
    if [ -z "$pid" ]; then
        _csg_orphan "$proc" "$start" "$key" "$name" "$root"
        return 0
    fi
    _csg_is_bg_service "$proc" "$pid" && bgsvc=1
    env="$proc/$pid/environ"
    cwd=$("$(_csg_bin readlink)" "$proc/$pid/cwd" 2>/dev/null) || _csg_deny "$name" "cannot read the claude session's cwd (pid $pid)"
    [ -r "$env" ] || _csg_deny "$name" "cannot read the claude session's launch environment (pid $pid)"
    if anchor=$(_csg_env_get "$env" HIMMEL_REPO); then :; else
        anchor=""
    fi
    anchor=$(_csg_valid_anchor "$anchor")
    if [ -z "$anchor" ] && ! _csg_env_get "$env" CLAUDE_CONFIG_DIR >/dev/null && home=$(_csg_env_get "$env" HOME); then
        if anchor=$(_csg_settings_get "$home/.claude/settings.json" HIMMEL_REPO); then :; else
            anchor=""
        fi
        anchor=$(_csg_valid_anchor "$anchor")
    fi
    if [ -z "$anchor" ] && [ "$bgsvc" -eq 1 ]; then
        anchor=$(_csg_primary_of "$root")
    fi
    [ -n "$anchor" ] || anchor=$(_csg_primary_of "$cwd")
    [ -n "$anchor" ] || return 0
    [ "$root" -ef "$anchor" ] || return 0
    if seams=$(_csg_registry_seams "$root/scripts/chokepoints.json" "$key"); then :; else
        _csg_deny "$name" "cannot read its seams from scripts/chokepoints.json"
    fi
    files=$(_csg_overlay_files "$cwd" "$anchor" "$env")
    set --
    while IFS= read -r f; do
        if [ -n "$f" ]; then set -- "$@" "$f"; fi
    done <<EOF
$files
EOF
    if bad=$(_csg_verdict "$env" "$anchor" "$root" "$seams" "$@"); then
        return 0
    else
        case "$?" in
            2) _csg_deny "$name" "the claude session's launch environment (pid $pid) is unreadable or empty" ;;
        esac
    fi
    bad=${bad//$'\n'/ }
    if [ "$bgsvc" -eq 1 ]; then
        _csg_deny "$name" "seam(s) ${bad% } differ from the claude background service's environment - headless (--bg) workers cannot pass seams to chokepoints; use a headed worker"
    fi
    _csg_deny "$name" "seam(s) ${bad% } differ from this session's launch environment. A chokepoint seam must come from the launching shell, not a per-call prefix, export or unset - set it in the launching shell (e.g. SEAM=1 claude)"
}
