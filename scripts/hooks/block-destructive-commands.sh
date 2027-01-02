#!/usr/bin/env bash
# PreToolUse hook for Bash.
#
# Deterministic destructive-command floor shared by Claude and Codex lanes.
# Refuses catastrophic, shared-machine and
# irreversible terminal shapes only. Routine git/gh/mv/cp, non-recursive rm,
# curl without remote-exec pipe, and normal git status/commit/push are allowed.
#
# Hook input arrives on stdin as JSON. Exit codes:
#   0 - allow
#   2 - block; stderr is shown to the model/user
#
# Bypass: set DESTRUCTIVE_OK=1 in the shell that launched the agent. Session-
# sticky; restart without it to re-enable the guard.
# Switched off for good: policy.destructive_check "off" in ~/.himmel/config.json.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -euo pipefail

# shellcheck disable=SC2154 # rc is assigned inside the trap string.
trap 'rc=$?; if [ "$rc" != 0 ] && [ "$rc" != 2 ]; then exit 2; fi' EXIT

if [ "${DESTRUCTIVE_OK:-0}" = "1" ]; then
    exit 0
fi

unset GREP_OPTIONS || { echo "block-destructive-commands: GREP_OPTIONS cannot be cleared - failing closed" >&2; exit 2; }

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-destructive-commands.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

if ! command -v jq >/dev/null 2>&1; then
    echo "block-destructive-commands: jq not on PATH - refusing to evaluate; install jq" >&2
    exit 2
fi

_settings="${HOME:-}/.himmel/config.json"
if [ -f "$_settings" ] && [ -r "$_settings" ] && [[ $(<"$_settings") == *'"destructive_check"'* ]] \
   && jq -es 'length == 1 and (.[0] | try .policy.destructive_check catch null) == "off"' "$_settings" >/dev/null 2>&1; then
    exit 0
fi

input=""
IFS= read -r -d '' input 2>/dev/null || true
case "$input" in
    *[![:space:]]*) ;;
    *) echo "block-destructive-commands: empty/blank stdin - failing closed" >&2; exit 2 ;;
esac
if ! result=$(jq -r 'if (. == null or . == false) then error("bad-shape") else ((try (.tool_input | if has("command") and .command != null then .command else .cmd end) catch null) as $c | if ($c != null and ($c|type) != "string") then error("non-string-command") else (((try (.tool_name) catch null) // "" | tostring) + "\n" + ($c // "")) end) end' <<<"$input" 2>/dev/null); then
    echo "block-destructive-commands: malformed/truncated JSON on stdin - failing closed" >&2
    exit 2
fi
tool="${result%%$'\n'*}"
tool="${tool%$'\r'}"
cmd="${result#*$'\n'}"
case "$tool" in
    Bash|"") ;;
    *) exit 0 ;;
esac

[ -z "$cmd" ] && exit 0

_ge_b=$'[ \t]'
_ge_re="^bash${_ge_b}+([A-Za-z0-9_./~-]*/)?scripts/vm/guest-exec\.sh${_ge_b}+[A-Za-z0-9_-]+(${_ge_b}+--sudo|${_ge_b}+--timeout${_ge_b}+[0-9]+)*${_ge_b}+--(${_ge_b}+'[^']*')+${_ge_b}*\$"
if [[ $cmd =~ $_ge_re ]]; then
    _ge_pre=${BASH_REMATCH[1]}
    if [ -z "$_ge_pre" ] || [ "$_ge_pre" = "./" ] \
       || { [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ "$_ge_pre" = "${CLAUDE_PROJECT_DIR%/}/" ]; }; then
        exit 0
    fi
fi

case "${BASH_SOURCE[0]}" in
    */*) _gu_lib=${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh ;;
    *) _gu_lib=lib/guard-unwrap.sh ;;
esac
# shellcheck source=lib/guard-unwrap.sh
if ! { [ -r "$_gu_lib" ] && . "$_gu_lib"; } 2>/dev/null; then
    echo "block-destructive-commands: cannot load $_gu_lib - failing closed" >&2
    exit 2
fi
if [[ $cmd == *[$'\v\f']* ]] && ! printf '%s' "$cmd" | LC_ALL=C tr '\v\f' '  ' | jq -Rsc '{tool_name:"Bash",tool_input:{command:.}}' | "${BASH:-bash}" "${BASH_SOURCE[0]}" >/dev/null; then
    echo "    (denied with its special blanks read as ordinary spaces)" >&2
    exit 2
fi
guard_drop_rtk "$cmd"; cmd=$GU_NO_RTK
_rb_git() { env -i PATH="$PATH" HOME="$HOME" LC_ALL=C git -c core.fsmonitor=false -C "$@" 2>/dev/null; }
_rb_caches=' node_modules bower_components .next .nuxt .svelte-kit .turbo .parcel-cache .cache __pycache__ .pytest_cache .mypy_cache .ruff_cache .tox .nyc_output '
_rb_outputs=' dist build target coverage htmlcov '
_rb_locks=' package-lock.json npm-shrinkwrap.json yarn.lock pnpm-lock.yaml bun.lock bun.lockb '
_rb_mounted() {
    local rc=1
    shopt -s nocasematch
    case "$_rb_mounts" in *" $1"*) rc=0 ;; esac
    shopt -u nocasematch
    return "$rc"
}
_rb_target() {
    local p=$1 rel rest part at kind='' up found typed parts
    case "$p" in */\*) p=${p%/\*} ;; */) p=${p%/} ;; esac
    p=${p#./}
    case "/${p#/}/" in *//*|*/./*|*/../*|*\**) return 1 ;; esac
    typed=$p
    case "$p" in /*) ;; *) p=$_rb_cwd/$p ;; esac
    rel=${p#"$_rb_root"/}
    [ "$rel" != "$p" ] || return 1
    case "$typed" in /*) typed=$rel ;; esac
    IFS=/ read -ra parts <<<"$typed"
    for part in "${parts[@]}"; do
        case "$_rb_caches" in *" $part "*) [ "$kind" = output ] || kind=cache ;; esac
        case "$_rb_outputs" in *" $part "*) kind=output ;; esac
        case "$part" in venv|.venv) kind=${kind:-env} ;; esac
    done
    if [ -z "$kind" ]; then
        case "$1/" in */\*/|*//) return 1 ;; esac
        case "$_rb_locks" in *" ${typed##*/} "*) kind=lock ;; *) return 1 ;; esac
    fi
    _rb_mounts=$(mount) || return 1
    at=$_rb_root up=$_rb_root rest=$rel/
    while [ -n "$rest" ]; do
        part=${rest%%/*} rest=${rest#*/}
        case "$part" in .[gG][iI][tT]) return 1 ;; esac
        [ ! -d "$at" ] || up=$at
        at=$at/$part
        [ ! -L "$at" ] && ! _rb_mounted "$at " || return 1
        if [ "$kind" = env ] && [ -e "$at" ]; then
            case "$part" in venv|.venv) [ -f "$at/pyvenv.cfg" ] && [ ! -L "$at/pyvenv.cfg" ] || return 1 ;; esac
        fi
    done
    [ "$(_rb_git "$up" rev-parse --show-toplevel)" = "$_rb_root" ] || return 1
    if [ "$kind" = lock ]; then [ -f "$at" ] || [ ! -e "$at" ]; return; fi
    found=$(_rb_git "$_rb_root" ls-files -- ":(icase,literal)$rel") && [ -z "$found" ] || return 1
    if [ "$kind" = output ]; then
        found=$(_rb_git "$_rb_root" ls-files --others --exclude-standard -- ":(icase,literal)$rel") && [ -z "$found" ] || return 1
    fi
    [ -e "$at" ] || return 0
    ! _rb_mounted "$at/" || return 1
    found=$(find "$at" \( -iname .git -o -name HEAD \) -print) && [ -z "$found" ]
}
_rb_start() {
    local home
    [ -z "$_rb_root" ] || return 0
    case "${HOME:-}" in /*) ;; *) return 1 ;; esac
    _rb_cwd=$(jq -rs 'if length == 1 and (.[0].cwd | type) == "string" and ((.[0].tool_input | keys) - ["command", "description", "timeout", "run_in_background"]) == [] then .[0].cwd + "." else "" end' <<<"$input" 2>/dev/null) || return 1
    case "$_rb_cwd" in *$'\n'*) return 1 ;; /*) ;; *) return 1 ;; esac
    _rb_cwd=$(cd -P -- "${_rb_cwd%.}" 2>/dev/null && pwd -P && echo .) || return 1
    _rb_cwd=${_rb_cwd%$'\n.'}
    case "$_rb_cwd" in *$'\n'*) return 1 ;; esac
    home=$(cd -P -- "$HOME" 2>/dev/null && pwd -P) || return 1
    _rb_root=$(_rb_git "$_rb_cwd" rev-parse --show-toplevel) || return 1
    case "$_rb_root" in /?*) ;; *) return 1 ;; esac
    case "$_rb_cwd/" in "$_rb_root"/*) ;; *) return 1 ;; esac
    case "$home/" in "$_rb_root"/*) return 1 ;; esac
}
_rm_build_only() {
    local w n=0 end_opts=0 words
    local plain='[-_./0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ]'
    local re="^rm(( +$plain+(/\*)?)+) *(&& *([^&].*))?\$"
    [ "$tool" = Bash ] && [[ $1 =~ $re ]] || return 1
    REPLY=${BASH_REMATCH[5]}
    read -ra words <<<"${BASH_REMATCH[1]}"
    _rb_start || return 1
    for w in "${words[@]}"; do
        if [ "$end_opts" = 0 ]; then
            case "$w" in
                --) end_opts=1; continue ;;
                --recursive|--force|--verbose) continue ;;
                -*) [[ $w =~ ^-[rRfv]+$ ]] || return 1; continue ;;
            esac
        fi
        n=$((n + 1))
        [ "$n" -le 16 ] && _rb_target "$w" || return 1
    done
    [ "$n" -ge 1 ]
}
_find_python_only() {
    local found part name bad
    local cache="-name (__pycache__|\"__pycache__\"|'__pycache__')" files="-name (\"\\*\\.py(c|o|\\[co\\])\"|'\\*\\.py(c|o|\\[co\\])')" rest=' *(&& *([^&].*))?$'
    local re_cache="^find \\./? ($cache -type d|-type d $cache)( -prune)? -exec rm (-rf|-fr|-r) (\\{\\}|'\\{\\}') (\\+|\\\\;|';')$rest"
    local re_files="^find \\./? ($files|$files -type f|-type f $files) -delete$rest"
    [ "$tool" = Bash ] || return 1
    if [[ $1 =~ $re_cache ]]; then
        name=__pycache__ bad=(-path '*/__pycache__/*' ! '(' -type f -name '*.py[co]' ')')
    elif [[ $1 =~ $re_files ]]; then
        name='*.py[co]' bad=(-name '*.py[co]' '(' ! -type f -o -path $'*\n*' ')')
    else
        return 1
    fi
    REPLY=${BASH_REMATCH[${#BASH_REMATCH[@]} - 1]}
    _rb_start || return 1
    for part in "**/$name" "**/$name/**"; do
        found=$(_rb_git "$_rb_cwd" ls-files -- ":(icase,glob)$part") && [ -z "$found" ] || return 1
    done
    _rb_mounts=$(mount) || return 1
    ! _rb_mounted "$_rb_cwd/" || return 1
    found=$(cd -- "$_rb_cwd" && find . -path ./.git -prune -o '(' -iname .git -o -name HEAD -o "${bad[@]}" ')' -print) && [ -z "$found" ] || return 1
    if [ -d "$_rb_cwd/.git" ]; then
        found=$(find "$_rb_cwd/.git/" -name "$name" -print) && [ -z "$found" ] || return 1
    fi
    [ "$name" != __pycache__ ] || return 0
    found=$(cd -- "$_rb_cwd" && find . -name "$name" ! -path '*/__pycache__/*' -print) || return 1
    while IFS= read -r part; do
        [ -z "$part" ] || [ -f "$_rb_cwd/${part%?}" ] || return 1
    done <<<"$found"
}
_rb_root='' _rb_cwd='' _rb_cut=''
while _rm_build_only "$cmd" || _find_python_only "$cmd"; do
    cmd=$REPLY _rb_cut=1
    [ -n "$cmd" ] || exit 0
done

guard_unwrap "${BASH_SOURCE[0]}" "$cmd" || exit 2

_rm_scratch_only() {
    local c=$1 w p pre part rem end_opts=0 nops=0
    local homes="${HOME:-}"
    [ "$tool" = Bash ] || return 1
    [ -n "$homes" ] || return 1
    c="${c%"${c##*[![:space:]]}"}"
    [[ $c =~ ^rm(\ [-A-Za-z0-9_./~]+)+$ ]] || return 1
    for w in ${c#rm }; do
        if [ "$end_opts" = 0 ]; then
            case "$w" in
                --) end_opts=1; continue ;;
                --recursive|--force|--verbose) continue ;;
                -*) [[ $w =~ ^-[rRfvI]+$ ]] || return 1; continue ;;
            esac
        fi
        p=$w
        case "$p" in \~/*) p="${HOME:-}/${p#\~/}" ;; esac
        case "$p" in /*) ;; *) return 1 ;; esac
        p="${p%/}"
        case "$p/" in *//*|*/./*|*/../*) return 1 ;; esac
        local ok=0
        [[ $p =~ ^"$homes"/himmel_tmp/[A-Za-z0-9._-]+(/.*)?$ ]] && ok=1
        [ "$ok" = 1 ] || return 1
        pre=""
        rem=${p#/}
        while [ -n "$rem" ]; do
            part=${rem%%/*}
            pre="$pre/$part"
            [ -L "$pre" ] && return 1
            case "$rem" in */*) rem=${rem#*/} ;; *) rem="" ;; esac
        done
        nops=$((nops + 1))
    done
    [ "$nops" -ge 1 ]
}
if [ -z "$_rb_cut" ] && [ "${GUARD_UNWRAP_DEPTH:-0}" = 0 ] && _rm_scratch_only "$cmd"; then
    exit 0
fi

cmd_lc=$(printf '%s' "$cmd" | LC_ALL=C tr '[:upper:]\n\r' '[:lower:];;')
_bsnl=$'\\\n'
_bscrlf=$'\\\r\n'
cmd_lc_join="$cmd_lc"
if [[ $cmd == *"$_bsnl"* || $cmd == *"$_bscrlf"* ]]; then
    cmd_lc_join=$(printf '%s' "$cmd" | LC_ALL=C tr '[:upper:]' '[:lower:]')
    cmd_lc_join="${cmd_lc_join//"$_bscrlf"/}"
    cmd_lc_join="${cmd_lc_join//"$_bsnl"/}"
    cmd_lc_join="${cmd_lc_join//[$'\r\n']/;}"
fi
# shellcheck disable=SC2016 # a literal `$` in the ERE, not an expansion
_noexp_re='(^[[:space:]]*|[;&|(`][[:space:]]*)(\$(\{[^}]*\}|[a-z_][a-z0-9_]*(:[a-z]|\[[^]]*\])*|[0-9#?*@!$-]))+[[:space:]]*'
_noexp_over=0
_sub_first() {
    local LC_ALL=C pre
    case $1 in *"$2"*) ;; *) REPLY=$1; return 0 ;; esac
    pre=${1%%"$2"*}
    REPLY=$pre$3${1:${#pre}+${#2}}
}
_noexp_strip() {
    local s=$1 n=0
    while [[ $s =~ $_noexp_re ]]; do
        if [ "$n" -ge 256 ]; then _noexp_over=1; break; fi
        _sub_first "$s" "${BASH_REMATCH[0]}" "${BASH_REMATCH[1]}"; s=$REPLY
        n=$((n + 1))
    done
    REPLY=$s
}
cmd_lc_noexp=''
_noexp=0
if [[ $cmd_lc_join == *'$'* ]]; then
    _noexp_strip "$cmd_lc_join"; cmd_lc_noexp=$REPLY
    [ "$cmd_lc_noexp" = "$cmd_lc_join" ] || _noexp=1
fi

contains() {
    local re="$1"
    [[ $cmd_lc =~ $re ]] || [[ $cmd_lc_join =~ $re ]] \
        || { [ "$_noexp" = 1 ] && [[ $cmd_lc_noexp =~ $re ]]; }
}

_c_strip_quotes() {
    local LC_ALL=C
    if [ "${#1}" -le 1000 ]; then REPLY=${1//[\"\'\\]/}; return 0; fi
    REPLY=$(printf '%s.' "$1" | LC_ALL=C tr -d '"\047\134') || deny "tr could not read the command"
    REPLY=${REPLY%.}
}
_c_keep_char() {
    local LC_ALL=C
    if [ "${#1}" -le 1000 ]; then REPLY=${1//[^$2]/}; return 0; fi
    REPLY=$(printf '%s' "$1" | LC_ALL=C tr -cd "$2") || deny "tr could not read the command"
}

deny() {
    echo "block-destructive-commands: destructive command refused ($1). If it is really wanted, ask the user to run it in their own terminal; bypass: DESTRUCTIVE_OK=1 in the launching shell (per run)" >&2
    exit 2
}
[ "$_noexp_over" = 0 ] || deny "more than 256 expansions at command position"


if [ "${HIMMEL_CONSOLE_LEG:-}" = "1" ]; then
    _vp='(222[2-9]|22[3-9][0-9])([^0-9]|$)'
    if contains '(^|[^[:alnum:]_.-])(ssh|scp|sftp)(\.exe)?[[:space:]][^;&|]*(-[[:alnum:]]*p[[:space:]]*|-o[[:space:]]*["'"'"']?port[=[:space:]]+|(ssh|scp|sftp)://[^[:space:]/]*:)'"$_vp"; then
        deny "raw ssh to a test VM port; drive the guest with: bash scripts/vm/guest-exec.sh <vm> -- '<cmd>'"
    fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../guardrails/lib.sh" ] && . "$SCRIPT_DIR/../guardrails/lib.sh"; } 2>/dev/null; then
    echo "block-destructive-commands: cannot source guardrails/lib.sh — refusing to evaluate" >&2
    exit 2
fi
guard_cmdpos_grammar
_rmpos_flag='[[:space:]]-(exec|execdir|ok|okdir|x|-exec|-exec-batch)[[:space:]]+'"${CMDPOS_PFX_X}"
_rmpos_text='^[[:space:]]*(echo|printf|:)([[:space:]][^];&|<>(){}`$\"*?[!#~'"'"']*)?$'
RMPOS="(${CMDPOS})"
RMPOS_FLAG="(${_rmpos_flag})"
if [[ $cmd_lc =~ $_rmpos_text ]]; then
    RMPOS_FLAG=
fi
_rm_at() { [[ $1 =~ $2 ]] || { [ -n "$RMPOS_FLAG" ] && [[ $1 =~ ${RMPOS_FLAG}${2:${#RMPOS}} ]]; }; }
_ere() {
    local rc=0 wr=0
    printf '%s' "$1" | ( set +e; command grep -E -e "$2" ) >/dev/null || wr=${PIPESTATUS[0]} rc=${PIPESTATUS[1]}
    case $rc:$wr in 0:*) return 0 ;; 1:0) return 1 ;; 1:*) deny "the text for grep broke off with code $wr" ;; esac
    deny "grep ended with code $rc while searching"
}
_xwrap='(busybox(\.exe)?|command(\.exe)?([[:space:]]+-[-[:alnum:]]*)*|eval(\.exe)?|xargs\.exe([[:space:]]+(-[adeilnps]'"${CMDVAL}"'|--[admp][a-z-]*'"${CMDVAL}"'|'"${CMDFLG}"'))*|((ba|da|k|mk|z|a)?sh|fish)(\.exe)?([[:space:]]+'"${CMDFLG}"'('"${CMDVAL}"')?)*[[:space:]]+-[[:alnum:]]*c[[:alnum:]]*)[[:space:]]+'
MASS_PFX="${CMDPOS_PFX_X}(${_xwrap}${CMDPOS_PFX_X})*"
MASS_CMDPOS="${CMDPOS}(${_xwrap}${CMDPOS_PFX_X})*"
FIND_VERB_PAT="${MASS_CMDPOS}"'find(\.exe)?[[:space:]]'
_find_delete() {
    local s=$1 pre
    if [[ $s == *[[:space:]]-delete ]]; then
        pre=${s%-delete}
    else
        pre=${s%[[:space:]]-delete[![:alnum:]_-]*}
        [ "${#pre}" -lt "${#s}" ] || return 1
        pre="$pre "
    fi
    _ere "$pre" "$FIND_VERB_PAT"
}
FIND_RM_PAT='[[:space:]]-(exec|execdir|ok|okdir|x|-exec|-exec-batch)[[:space:]]+'"${MASS_PFX}"'rm(\.exe)?([^[:alnum:]_.-]|$)'
_find_rm() {
    case $1 in *-exec*rm*|*-ok*rm*|*-x*rm*) _ere "$1" "$FIND_RM_PAT" ;; *) return 1 ;; esac
}
XARGS_RM_PAT="${MASS_CMDPOS}"'xargs(\.exe)?([[:space:]]+(-[adeilnps]'"${CMDVAL}"'|--[admp][a-z-]*'"${CMDVAL}"'|'"${CMDFLG}"'))*[[:space:]]+'"${MASS_PFX}"'rm(\.exe)?([^[:alnum:]_.-]|$)'
_hd_carried_clean() {
    local s=$1 i=0 n st=N c p=$'\n' o cl d
    s="${s//<<</}"
    s="${s//<@@/}"
    case $s in *'<<'*|*'@@'*|*'`'*) return 1 ;; esac
    [[ $s == *[\'\"\$]* ]] || return 0
    [ -z "$_hd_lone_cr" ] || return 1
    n=${#s}
    while [ "$i" -lt "$n" ]; do
        c=${s:i:1}
        case $st in
            N)
                case $c in
                    \\) [ "${s:i+1:1}" = $'\n' ] && c=$p; i=$((i + 1)) ;;
                    \') [ "$p" = '$' ] && return 1; st=S ;;
                    \") st=D ;;
                    '$')
                        o=${s:i+1:1}
                        case $o in
                            '{'*) cl='}' ;;
                            '['*) cl=']' ;;
                            '('*) [ "${s:i+2:1}" = '(' ] && cl=')' || o= ;;
                            *) o= ;;
                        esac
                        if [ -n "$o" ]; then
                            d=0
                            i=$((i + 1))
                            while [ "$i" -lt "$n" ]; do
                                c=${s:i:1}
                                case $c in
                                    "$o") d=$((d + 1)) ;;
                                    "$cl") d=$((d - 1)); [ "$d" -eq 0 ] && break ;;
                                    [\'\"\\\$\`\#]|$'\n') return 1 ;;
                                esac
                                i=$((i + 1))
                            done
                            [ "$d" -eq 0 ] || return 1
                        fi
                        ;;
                    \#)
                        case $p in
                            [[:space:]]|';'|'&'|'|'|'(') st=C ;;
                            '<'|'>'|')') return 1 ;;
                        esac
                        ;;
                esac
                ;;
            S) [ "$c" = "'" ] && st=N ;;
            D)
                case $c in
                    \\) i=$((i + 1)) ;;
                    \") st=N ;;
                    '$') case ${s:i+1:1} in '('|'{'|'[') return 1 ;; esac ;;
                esac
                ;;
            C) [ "$c" = $'\n' ] && st=N ;;
        esac
        p=$c
        i=$((i + 1))
    done
    [ "$st" = N ]
}
if [[ $cmd_lc != *'<<'* ]]; then
    rm_scrub="$cmd_lc"
else
rm_scrub_raw=$(printf '%s' "$cmd" | LC_ALL=C tr '\r' '\n' | LC_ALL=C tr '[:upper:]' '[:lower:]')
if [[ $rm_scrub_raw == *'<<'* ]]; then
    _hd_lone_cr=
    _hd_nocrlf="${cmd//$'\r\n'/}"
    [[ $_hd_nocrlf == *$'\r'* ]] && _hd_lone_cr=1
    _hd_find_term() {
        local LC_ALL=C _hd_m _hd_pre
        [[ $_hd_body =~ $_hd_termpat ]] || return 1
        _hd_m="${BASH_REMATCH[0]}"
        _hd_pre="${_hd_body%%"$_hd_m"*}"
        _hd_after="${_hd_body:${#_hd_pre}+${#_hd_m}}"
    }
    _hd_strip() {
    _hd_budget=8
    while [ "$_hd_budget" -gt 0 ] && [[ $rm_scrub_raw == *'<<'* ]]; do
        _hd_budget=$((_hd_budget - 1))
        _hd_qpat="<<(-)?[[:space:]]*'([[:alnum:]_]+)'"
        _hd_dpat='<<(-)?[[:space:]]*"([[:alnum:]_]+)"'
        if [[ $rm_scrub_raw =~ $_hd_qpat ]] || [[ $rm_scrub_raw =~ $_hd_dpat ]]; then
            _hd_dash="${BASH_REMATCH[1]}"
            _hd_word="${BASH_REMATCH[2]}"
            _hd_opener="${BASH_REMATCH[0]}"
        else
            break
        fi
        _hd_prefix="${rm_scrub_raw%%"$_hd_opener"*}"
        if [[ $_hd_prefix == *'<' ]]; then
            rm_scrub_raw="${_hd_prefix}@@${_hd_opener:2}${rm_scrub_raw:${#_hd_prefix}+${#_hd_opener}}"
            continue
        fi
        _hd_line_prefix="${_hd_prefix##*$'\n'}"
        _c_keep_char "$_hd_line_prefix" "'"; _hd_sq=$REPLY
        _c_keep_char "$_hd_line_prefix" '"'; _hd_dq=$REPLY
        _c_keep_char "$_hd_line_prefix" '#'; _hd_hash=$REPLY
        if (( ${#_hd_sq} % 2 == 1 || ${#_hd_dq} % 2 == 1 )) || [[ -n $_hd_hash ]] ||
            { [ -n "$_hd_check_carried" ] && ! _hd_carried_clean "$_hd_prefix" && _hd_carried_hit=1; }; then
            rm_scrub_raw="${_hd_prefix}@@${_hd_opener:2}${rm_scrub_raw:${#_hd_prefix}+${#_hd_opener}}"
            continue
        fi
        _hd_tail="${rm_scrub_raw:${#_hd_prefix}+${#_hd_opener}}"
        while [[ $_hd_tail == *$'\n'* ]]; do
            _hd_l="${_hd_tail%%$'\n'*}"
            _hd_bs="${_hd_l##*[!\\]}"
            (( ${#_hd_bs} % 2 == 1 )) || break
            [[ $_hd_l == *[\#\'\"\`]* ]] && break 2
            [[ $cmd == *$'\\\r'* ]] && break 2
            _hd_rest="${_hd_tail#*$'\n'}"
            _hd_tail="${_hd_l%\\}${_hd_rest}"
        done
        if [[ $_hd_tail != *$'\n'* ]]; then
            break
        fi
        _hd_openerline_rest="${_hd_tail%%$'\n'*}"
        _hd_body="${_hd_tail#*$'\n'}"
        if [[ -n $_hd_dash ]]; then
            _hd_termpat=$'(^|\n)\t*'"$_hd_word"$'($|\n)'
        else
            _hd_termpat=$'(^|\n)'"$_hd_word"$'($|\n)'
        fi
        if _hd_find_term; then
            rm_scrub_raw="${_hd_prefix} ${_hd_openerline_rest}"$'\n'"${_hd_after}"
        else
            break
        fi
    done
    }
    _hd_in="$rm_scrub_raw" _hd_check_carried=1 _hd_carried_hit=
    _hd_strip
    if [ -n "$_hd_carried_hit" ]; then
        _hd_head="$rm_scrub_raw" rm_scrub_raw="$_hd_in" _hd_check_carried=
        _hd_strip
        rm_scrub_raw="${_hd_head}"$'\n;\n'"${rm_scrub_raw}"
    fi
fi
rm_scrub="${rm_scrub_raw//$'\n'/;}"
fi
RM_R_PAT="${RMPOS}"'rm(\.exe)?([^[:alnum:]_.-][^|;&]*)?([[:space:]]|\$\{ifs\})['\''"]?-[[:alnum:]_]*r'
if _rm_at "$rm_scrub" "$RM_R_PAT"; then
    deny "recursive rm"
fi
RM_RECURSIVE_PAT="${RMPOS}"'rm(\.exe)?([^[:alnum:]_.-]|$).*--r[a-z-]*([^[:alnum:]_-]|$)'
_rm_long_hit=0
if _rm_at "$rm_scrub" "$RM_RECURSIVE_PAT"; then
    _rm_long_hit=1
fi
rm_join="$rm_scrub"
if [[ $cmd_lc_join != "$cmd_lc" ]]; then
    if [[ $cmd_lc != *'<<'* ]]; then
        rm_join="$cmd_lc_join"
    else
        rm_join="$rm_scrub_raw"
        [[ $cmd == *"$_bscrlf"* ]] && rm_join="${rm_join//"$_bsnl"$'\n'/}"
        rm_join="${rm_join//"$_bsnl"/}"
        rm_join="${rm_join//$'\n'/;}"
    fi
fi
_rm_srcs=("$rm_scrub")
[[ $rm_join != "$rm_scrub" ]] && _rm_srcs+=("$rm_join")
if [[ $rm_join == *'$'* ]]; then
    _noexp_strip "$rm_join"
    [ "$_noexp_over" = 0 ] || deny "more than 256 expansions at command position"
    [[ $REPLY == "$rm_join" ]] || _rm_srcs+=("$REPLY")
fi
_sq="'"
RM_ANSIC_ESC_PAT="(^|[^[:alnum:]_.-])rm(\\.exe)?([^|;&]*)\\\$${_sq}[^${_sq}]*\\\\"
RM_OPT_DOLLAR_PAT="${RMPOS}"'rm(\.exe)?([^[:alnum:]_.-][^|;&]*)?([[:space:]]|\$\{ifs\})-[^[:space:]|;&]*\$'
for _rm_src in "${_rm_srcs[@]}"; do
if [[ $_rm_src =~ $RM_ANSIC_ESC_PAT ]]; then
    deny "recursive rm (ANSI-C escape in rm argument)"
fi
rm_norm="${_rm_src//\$[\"\']/}"
_c_strip_quotes "$rm_norm"; rm_norm=$REPLY
rm_norm="${rm_norm//$'\t'/ }"
while [[ $rm_norm == *'  '* ]]; do rm_norm="${rm_norm//  / }"; done
_cmd_pat='command( -[-[:alnum:]]*)* rm'
_cmd_n=8
while (( _cmd_n-- > 0 )) && [[ $rm_norm =~ $_cmd_pat ]]; do
    rm_norm="${rm_norm/"${BASH_REMATCH[0]}"/rm}"
done
if _rm_at "$rm_norm" "$RM_R_PAT" || _rm_at "$rm_norm" "$RM_OPT_DOLLAR_PAT"; then
    deny "recursive rm (quote/escape-normalised)"
fi
if _rm_at "$rm_norm" "$RM_RECURSIVE_PAT"; then _rm_long_hit=1; fi
if _find_delete "$rm_norm" || _find_delete "$_rm_src"; then
    deny "recursive delete (find -delete)"
fi
if [[ ! $cmd_lc =~ $_rmpos_text ]] && { _find_rm "$rm_norm" || _find_rm "$_rm_src"; }; then
    deny "mass delete (find/fd running rm)"
fi
if [[ $rm_norm == *xargs*rm* ]] && { _ere "$rm_norm" "$XARGS_RM_PAT" || _ere "$_rm_src" "$XARGS_RM_PAT"; }; then
    deny "mass delete (xargs rm)"
fi
done
RM_CONT_PAT="${RMPOS}"'rm(\.exe)?[[:space:]]*\\[[:space:]]*;+[[:space:]]*-[[:alnum:]_]*r'
for _rm_src in "${_rm_srcs[@]}"; do
if _rm_at "$_rm_src" "$RM_CONT_PAT"; then
    deny "recursive rm (line continuation)"
fi
done
if contains '(^|[^[:alnum:]_.-])(del|erase|rd|rmdir)(\.exe)?([^[:alnum:]_.-]|$)[^|;&]*/s([^[:alnum:]_.-]|$)'; then
    deny "recursive Windows delete"
fi
if contains "${CMDPOS}"'((format|diskpart|bcdedit)(\.exe)?([^[:alnum:]_.-]|$)|mkfs)'; then
    deny "disk/boot mutation"
fi
if contains '(^|[^[:alnum:]_.-])cipher(\.exe)?[[:space:]]+/w'; then
    deny "disk wipe"
fi
if contains "${CMDPOS}"'schtasks(\.exe)?[[:space:]]+(/create|/change|/delete|/end|/run|/config)([^[:alnum:]_.-]|$)'; then
    deny "scheduled-task mutation"
fi
if contains "${CMDPOS}"'(taskkill|pskill)([^[:alnum:]_.-]|$)'; then
    deny "process termination"
fi
if contains '(^|[^[:alnum:]_.-])kill(\.exe)?[[:space:]]+-9'; then
    deny "process termination"
fi
if contains '(^|[^[:alnum:]_.-])kill[[:space:]]+(-(sig)?kill|(-[sn][[:space:]]*|--signal[=[:space:]][[:space:]]*)["'\'']?((sig)?kill|9))([^[:alnum:]_]|$)'; then
    deny "process termination"
fi
if contains "${CMDPOS}"'(shutdown|reboot|logoff)(\.exe)?([^[:alnum:]_.-]|$)'; then
    deny "system shutdown"
fi
if contains '(^|[^[:alnum:]_.-])reg(\.exe)?[[:space:]]+(add|delete)([[:space:]]|$)'; then
    deny "registry mutation"
fi
if contains "${CMDPOS}"'(icacls|takeown)(\.exe)?([^[:alnum:]_.-]|$)'; then
    deny "permission mutation"
fi
git_default_branch() {
    local ref
    ref=$(git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null) || return 1
    printf '%s' "${ref#refs/remotes/origin/}" | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

_gp_w='[^a-z0-9_-]'
_gp_re_fb="${_gp_w}filter-branch${_gp_w}"
_gp_re_reset="${_gp_w}reset${_gp_w}"
_gp_re_hard='[[:space:]=]--h'
_gp_re_clean="${_gp_w}clean${_gp_w}"
_gp_re_cforce='[[:space:]]-[a-z0-9]*f|[[:space:]]--f|requireforce'
_gp_re_push="${_gp_w}push${_gp_w}"
_gp_re_pforce='--force|[[:space:]]-[a-z0-9]*f|[[:space:]:=]\+'
_gp_re_text='(^|[^a-z0-9_.-])(git|gh)(\.exe)?([^a-z0-9_-]|$)'
# shellcheck disable=SC2016 # a literal `$` in the ERE, not an expansion
_gp_re_exp='\$(\{[^}]*\}|[a-z_][a-z0-9_]*|[0-9#?*@!$-])'
_gp_prot=' main master '
_gp_prot_done=0
_gp_top=1

_gp_protected_set() {
    local db
    [ "$_gp_prot_done" = 0 ] || return 0
    _gp_prot_done=1
    if db=$(git_default_branch) && [ -n "$db" ]; then _gp_prot="$_gp_prot$db "; fi
    return 0
}

_gp_unres() {
    local r=" $1 "
    if [[ $r =~ $_gp_re_fb ]]; then deny "git filter-branch"; fi
    if [[ $r =~ $_gp_re_reset ]] && [[ $r =~ $_gp_re_hard ]]; then deny "git reset --hard"; fi
    if [[ $r =~ $_gp_re_clean ]] && [[ $r =~ $_gp_re_cforce ]]; then deny "git clean -f"; fi
    if [[ $r =~ $_gp_re_push ]] && [[ $r =~ $_gp_re_pforce ]]; then deny "force push"; fi
    _gh_unres "$1"
    return 0
}

_gp_text() {
    local t
    _c_strip_quotes "$1"; t=$REPLY
    [[ $t =~ $_gp_re_text ]] || return 0
    _gp_unres "${t#*"${BASH_REMATCH[0]}"}"
}

_gp_noexp_word() {
    local s=$1 n=0
    while [[ $s =~ $_gp_re_exp ]]; do
        [ "$n" -lt 256 ] || deny "more than 256 expansions at command position"
        s=${s/"${BASH_REMATCH[0]}"/}
        n=$((n + 1))
    done
    REPLY=$s
}

_gp_join() {
    local j=$1 r=''
    while [ "$j" -lt "${#_gc_w[@]}" ]; do r="$r ${_gc_w[j]}"; j=$((j + 1)); done
    REPLY=$r
}

_gp_reset() {
    local j=$1 w
    while [ "$j" -lt "${#_gc_w[@]}" ]; do
        w=${_gc_w[j]}
        case "$w" in
            --) return 0 ;;
            --h|--ha|--har|--hard) deny "git reset --hard" ;;
        esac
        case "${_gc_k[j]}:$w" in X:*--h*|G:*--h*) deny "git reset --hard" ;; esac
        j=$((j + 1))
    done
    return 0
}

_gp_clean() {
    local j=$1 w
    [ "$2" = 0 ] || deny "git clean -f"
    while [ "$j" -lt "${#_gc_w[@]}" ]; do
        w=${_gc_w[j]}
        case "$w" in
            --) return 0 ;;
            --f|--fo|--for|--forc|--force) deny "git clean -f" ;;
            --*) ;;
            -*f*) deny "git clean -f" ;;
        esac
        j=$((j + 1))
    done
    return 0
}

_gp_pathlike() {
    [ "$2" != G ] || return 0
    case "$1" in
        .*|/*|*/|*:*|*'?'*|*'*'*|*'['*) return 0 ;;
    esac
    return 1
}

_gp_named() {
    case "$1" in ''|head|@) return 1 ;; esac
    return 0
}

_gp_checkout() {
    local j=$1 w n=0 src=''
    [ "$_gp_top" = 1 ] || return 0
    while [ "$j" -lt "${#_gc_w[@]}" ]; do
        w=${_gc_w[j]}
        case "$w" in
            --) if [ $((j + 1)) -lt "${#_gc_w[@]}" ] && ! _gp_named "$src"; then
                    deny "git checkout pathspec discard"
                fi
                return 0 ;;
            -b|--orphan|--ours|--theirs|-m|--merge) return 0 ;;
            --pathspec-from-file*) _gp_named "$src" || deny "git checkout pathspec discard" ;;
            -*) ;;
            *) if [ "$n" = 0 ]; then
                   ! _gp_pathlike "$w" "${_gc_k[j]}" || deny "git checkout pathspec discard"
                   src=$w
               else
                   _gp_named "$src" || deny "git checkout pathspec discard"
               fi
               n=$((n + 1)) ;;
        esac
        j=$((j + 1))
    done
    return 0
}

_gp_raw_upper() {
    local t n=0 up=0 toks=()
    read -r -d '' -a toks <<< "$cmd" || true  # swallow-ok: -d '' always ends at EOF with rc 1
    for t in "${toks[@]}"; do
        [ "${#t}" = "${#1}" ] || continue
        [ "$(printf '%s' "$t" | LC_ALL=C tr '[:upper:]' '[:lower:]')" = "$1" ] || continue
        n=$((n + 1))
        case "${t:$2:1}" in [A-Z]) up=$((up + 1)) ;; esac
    done
    [ "$n" -gt 0 ] && [ "$up" = "$n" ]
}

_gp_restore() {
    local j=$1 w k s=0 wt=0 src=''
    [ "$_gp_top" = 1 ] || return 0
    while [ "$j" -lt "${#_gc_w[@]}" ]; do
        w=${_gc_w[j]}
        case "$w" in
            --) break ;;
            --st|--sta|--stag|--stage|--staged) s=1 ;;
            --w|--wo|--wor|--work|--workt|--worktr|--worktre|--worktree) wt=1 ;;
            --so=*|--sou=*|--sour=*|--sourc=*|--source=*) src=${w#*=} ;;
            --so|--sou|--sour|--sourc|--source) j=$((j + 1)); src=${_gc_w[j]:-} ;;
            --*) ;;
            -?*)
                k=1
                while [ "$k" -lt "${#w}" ]; do
                    case "${w:k:1}" in
                        w) wt=1 ;;
                        s)
                            if _gp_raw_upper "$w" "$k"; then
                                s=1
                            else
                                src=${w:k+1}
                                if [ -z "$src" ]; then j=$((j + 1)); src=${_gc_w[j]:-}; fi
                                break
                            fi ;;
                    esac
                    k=$((k + 1))
                done ;;
        esac
        j=$((j + 1))
    done
    if _gp_named "$src"; then return 0; fi
    [ "$s" = 1 ] && [ "$wt" = 0 ] || deny "git restore worktree discard"
    return 0
}

_gp_lease_protected() {
    local i=1 b o
    [ "$np" -ge 2 ] || return 0
    [ "${pw[0]}:${pk[0]}" = origin:W ] || return 0
    _gp_protected_set
    while [ "$i" -lt "$np" ]; do
        case "${pk[i]}" in P|X|G) return 0 ;; esac
        o=${pw[i]##*:}; o=${o#+}; o=${o#refs/heads/}
        b=${pw[i]##*:}; b=${b#+}; b=${b#refs/}; b=${b#heads/}
        case "$b" in ''|head|@*|*'*'*|*'$'*|*'`'*) return 0 ;; esac
        case "$_gp_prot" in *" $b "*|*" $o "*) return 0 ;; esac
        i=$((i + 1))
    done
    return 1
}

_gp_push() {
    local j=$1 off=$2 w k c f=0 l=0 dd=0 i=1 np=0
    local -a pw=() pk=()
    while [ "$j" -lt "${#_gc_w[@]}" ]; do
        w=${_gc_w[j]} k=${_gc_k[j]}
        if [ "$dd" = 1 ]; then
            pw[np]=$w; pk[np]=$k; np=$((np + 1))
        else
            case "$w" in
                --) dd=1 ;;
                --force|--f|--fo|--for|--forc) f=1 ;;
                --force-w*) l=1 ;;
                --rep|--repo) off=1; i=0; j=$((j + 1)) ;;
                --rep=*|--repo=*) off=1; i=0 ;;
                -o|--push-option|--receive-pack|--exec|--recurse-submodules) j=$((j + 1)) ;;
                --*) ;;
                -*) c=${w#-}; c=${c%%o*}; case "$c" in *f*) f=1 ;; esac ;;
                *) pw[np]=$w; pk[np]=$k; np=$((np + 1)) ;;
            esac
            case "$k:$w" in X:*force*|G:*force*) f=1 ;; esac
        fi
        j=$((j + 1))
    done
    while [ "$i" -lt "$np" ]; do
        case "${pk[i]}:${pw[i]}" in *:+*|[PXG]:*+*) f=1 ;; esac
        i=$((i + 1))
    done
    [ "$f" = 0 ] || deny "force push"
    [ "$l" = 1 ] || return 0
    if [ "$off" = 1 ] || [ "$_gp_cd" = 1 ] || [ "${GU_CWD_UNKNOWN:-0}" = 1 ]; then
        deny "force push"
    fi
    if _gp_lease_protected; then deny "force push"; fi
    return 0
}

_gp_inv() {
    local j=$1 off=$2 un=$3 cf=0 w v
    while [ "$un" = 0 ] && [ "$j" -lt "${#_gc_w[@]}" ]; do
        w=${_gc_w[j]}
        case "${_gc_k[j]}" in P|X|G) un=1; break ;; esac
        case "$w" in
            -c|-C|--git-dir|--work-tree|--namespace|--super-prefix|--config-env|--attr-source|--shallow-file)
                [ "$w" = -c ] || off=1
                case "$cmd" in *-C*) off=1 ;; esac
                [ $((j + 1)) -lt "${#_gc_w[@]}" ] || return 0
                v=${_gc_w[j + 1]}
                case "${_gc_k[j + 1]}" in P|X|G) un=1; break ;; esac
                case "$w:$v" in
                    *:) un=1; break ;;
                    -c:alias.*) un=1; break ;;
                    --config-env:alias.*) deny "git --config-env alias" ;;
                    -c:clean.requireforce|-c:clean.requireforce=true|-c:clean.requireforce=1|-c:clean.requireforce=yes|-c:clean.requireforce=on) ;;
                    -c:clean.requireforce*|--config-env:clean.requireforce*) cf=1 ;;
                    -c:remote.*|-c:url.*|-c:push.*|-c:branch.*|-c:include*|-c:core.worktree*|-c:core.bare*) off=1 ;;
                esac
                [[ $v =~ ^[a-z0-9-]+\.[^=/]+= ]] || off=1
                j=$((j + 2)) ;;
            --config-env=alias.*) deny "git --config-env alias" ;;
            --config-env=clean.requireforce*) off=1; cf=1; j=$((j + 1)) ;;
            --git-dir=*|--work-tree=*|--namespace=*|--super-prefix=*|--config-env=*|--attr-source=*|--shallow-file=*|--bare)
                off=1; j=$((j + 1)) ;;
            -p|-P|--paginate|--no-pager|--no-replace-objects|--literal-pathspecs|--glob-pathspecs|--noglob-pathspecs|--icase-pathspecs|--no-optional-locks|--no-advice|--no-lazy-fetch|--exec-path|--exec-path=*|--list-cmds=*|--html-path|--man-path|--info-path|-h|--help|-v|--version)
                j=$((j + 1)) ;;
            ''|-*) un=1; break ;;
            *) break ;;
        esac
    done
    if [ "$un" = 1 ]; then
        _gp_join "$j"; _gp_unres "$REPLY"; return 0
    fi
    [ "$j" -lt "${#_gc_w[@]}" ] || return 0
    case "${_gc_w[j]}" in
        reset) _gp_reset $((j + 1)) ;;
        clean) _gp_clean $((j + 1)) "$cf" ;;
        checkout) _gp_checkout $((j + 1)) ;;
        restore) _gp_restore $((j + 1)) ;;
        filter-branch) deny "git filter-branch" ;;
        push) _gp_push $((j + 1)) "$off" ;;
    esac
    return 0
}

_gh_re_unres='[^a-z0-9_-](secret|variable)[[:space:]]+(set|delete|remove)[^a-z0-9_-]|[^a-z0-9_-]workflow[[:space:]]+(disable|enable)[^a-z0-9_-]|[^a-z0-9_-]repo[[:space:]]+(delete|archive|unarchive|rename|transfer|edit)[^a-z0-9_-]|[^a-z0-9_-]release[[:space:]]+(delete|delete-asset)[^a-z0-9_-]|[^a-z0-9_-](ssh|gpg)-key[[:space:]]+(add|delete)[^a-z0-9_-]|[^a-z0-9_-]auth[[:space:]]+(logout|token)[^a-z0-9_-]|[^a-z0-9_-]pr[[:space:]]+merge[[:space:]].*--admin'
_gh_re_unres_api_m='[^a-z0-9_-]api[[:space:]].*(-x[[:space:]]*|--method[[:space:]=]+)(delete|put|patch|post)'
_gh_re_unres_api_p='protection|rulesets|secrets|variables|/disable|/enable|/hooks|/keys|/transfer|/environments|repos/[^[:space:]/]+/[^[:space:]/]+([[:space:]]|/?$)'

_gh_unres() {
    local r=" $1 "
    if [[ $r =~ $_gh_re_unres ]]; then deny "gh destructive verb"; fi
    if [[ $r =~ $_gh_re_unres_api_m ]] && [[ $r =~ $_gh_re_unres_api_p ]]; then
        deny "gh api write on a settings path"
    fi
    return 0
}

_gh_ep_settings() {
    local ep=$1 r rest sub
    ep=${ep#https://api.github.com}
    ep=${ep#/}; ep=${ep%%\?*}; ep=${ep%/}
    case "$ep" in
        user/keys|user/keys/*|user/gpg_keys|user/gpg_keys/*|user/ssh_signing_keys|user/ssh_signing_keys/*) return 0 ;;
        orgs/*/rulesets|orgs/*/rulesets/*|orgs/*/actions/secrets|orgs/*/actions/secrets/*) return 0 ;;
        orgs/*/actions/variables|orgs/*/actions/variables/*|orgs/*/hooks|orgs/*/hooks/*) return 0 ;;
        repos/*/*) ;;
        *) return 1 ;;
    esac
    r=${ep#repos/}
    rest=${r#*/}
    case "$rest" in
        */*) sub=${rest#*/} ;;
        *) sub='' ;;
    esac
    case "$sub" in
        ''|rulesets|rulesets/*|hooks|hooks/*|keys|keys/*|collaborators|collaborators/*) return 0 ;;
        branches/*/protection|branches/*/protection/*) return 0 ;;
        actions/secrets|actions/secrets/*|actions/variables|actions/variables/*) return 0 ;;
        actions/workflows/*/disable|actions/workflows/*/enable|actions/permissions|actions/permissions/*) return 0 ;;
        dependabot/secrets|dependabot/secrets/*|codespaces/secrets|codespaces/secrets/*) return 0 ;;
        environments|environments/*|transfer|pages|pages/*|vulnerability-alerts|automated-security-fixes) return 0 ;;
    esac
    return 1
}

_gh_api() {
    local j=$1 n=${#_gc_w[@]} m='' body=0 ep='' epk='' w k s o c=0
    while [ "$j" -lt "$n" ]; do
        w=${_gc_w[j]} k=${_gc_k[j]}
        case "$w" in
            -x|--method)
                j=$((j + 1))
                m=unres
                if [ "$j" -lt "$n" ] && [ "${_gc_k[j]}" = W ]; then m=${_gc_w[j]}; fi ;;
            --method=*) m=${w#--method=}; [ "$k" = W ] || m=unres ;;
            -x?*) m=${w#-x}; [ "$k" = W ] || m=unres ;;
            -f|--field|--raw-field|--input) body=1; j=$((j + 1)) ;;
            --field=*|--raw-field=*|--input=*|-f?*) body=1 ;;
            -h|--header|-q|--jq|-t|--template|--cache|--hostname|-p|--preview) j=$((j + 1)) ;;
            -[a-z]?*)
                s=${w#-}
                while [ -n "$s" ]; do
                    case "${s:0:1}" in
                        x)
                            o=${s:1}
                            if [ -n "$o" ]; then
                                m=$o; [ "$k" = W ] || m=unres
                            else
                                j=$((j + 1)); m=unres
                                if [ "$j" -lt "$n" ] && [ "${_gc_k[j]}" = W ]; then m=${_gc_w[j]}; fi
                            fi
                            break ;;
                        f) body=1; [ -n "${s:1}" ] || j=$((j + 1)); break ;;
                        h|q|t|p) [ -n "${s:1}" ] || j=$((j + 1)); break ;;
                    esac
                    s=${s:1}
                done ;;
            -*) ;;
            *) if [ -z "$ep" ]; then ep=$w; epk=$k; fi ;;
        esac
        j=$((j + 1))
    done
    if [ -z "$m" ]; then
        if [ "$body" = 1 ]; then m=post; else m='get'; fi
    fi
    case "$m" in delete|put|patch|post|unres) ;; *) return 0 ;; esac
    [ -n "$ep" ] || return 0
    s=${ep%%://*}
    case "$s" in
        "$ep"|*/*|'') ;;
        *) ep=${ep#*://}; case "$ep" in */*) ep=/${ep#*/} ;; esac ;;
    esac
    ep=${ep#/api/v3}
    if [ "$epk" != W ]; then
        case "$ep" in
            '$'*) deny "gh api $m on a computed endpoint" ;;
        esac
        [ "$epk" = G ] && deny "gh api $m on a globbed endpoint"
        s=$ep
        while [[ $s =~ $_gp_re_exp ]]; do
            [ "$c" -lt 256 ] || deny "more than 256 expansions at command position"
            s=${s/"${BASH_REMATCH[0]}"/x}
            c=$((c + 1))
        done
        if [ "$c" -gt 0 ]; then
            o=${ep#/}; o=${o#repos/}
            case "$o" in
                */*/*)
                    o=${o#*/}; o=${o#*/}
                    case "${o%%/*}" in
                        *'$'*|*'`'*) deny "gh api $m on a computed repository subpath" ;;
                        actions|dependabot|codespaces|environments|branches|rulesets|hooks|keys)
                            case "$o" in *'$'*|*'`'*) deny "gh api $m on a computed repository subpath" ;; esac ;;
                    esac ;;
            esac
        fi
        ep=$s
    fi
    if _gh_ep_settings "$ep"; then deny "gh api $m on a repository settings path"; fi
    return 0
}

_gh_cigcp() {
    local j=$1 n=${#_gc_w[@]} w pos='' body='' repo='' nb=0 nr=0 raw LC_ALL=C
    [ "$j" = 1 ] || return 1
    [[ $cmd == *[!A-Za-z0-9_./=\ $'\t'-]* ]] && return 1
    read -rd '' -a raw <<<"$cmd" || true # swallow-ok: read -d '' always ends at EOF with status 1
    for w in ${raw[@]+"${raw[@]}"}; do
        case "$w" in
            -r*) return 1 ;;
            *[A-Z]*)
                case "$w" in
                    -R|CI_GCP|yotamleo/Himmel|yotamleo-org/Himmel|--repo=yotamleo/Himmel|--repo=yotamleo-org/Himmel) ;;  # env-literal-ok: the one repo the kill switch may name
                    *) return 1 ;;
                esac ;;
        esac
    done
    while [ "$j" -lt "$n" ]; do
        [ "${_gc_k[j]}" = W ] || return 1
        w=${_gc_w[j]}
        case "$w" in
            -r|--repo) [ "$nr" = 0 ] || return 1; nr=1; j=$((j + 1)); [ "$j" -lt "$n" ] || return 1; [ "${_gc_k[j]}" = W ] || return 1; repo=${_gc_w[j]} ;;
            --repo=*) [ "$nr" = 0 ] || return 1; nr=1; repo=${w#--repo=} ;;
            -b|--body) [ "$nb" = 0 ] || return 1; nb=1; j=$((j + 1)); [ "$j" -lt "$n" ] || return 1; [ "${_gc_k[j]}" = W ] || return 1; body=${_gc_w[j]} ;;
            --body=*) [ "$nb" = 0 ] || return 1; nb=1; body=${w#--body=} ;;
            -*) return 1 ;;
            *) pos="$pos $w" ;;
        esac
        j=$((j + 1))
    done
    [ "$pos" = " variable set ci_gcp" ] || return 1
    case "$body" in on|off) ;; *) return 1 ;; esac
    case "$repo" in yotamleo/himmel|yotamleo-org/himmel) ;; *) return 1 ;; esac  # env-literal-ok: the one repo the kill switch may name
    return 0
}

_gh_inv() {
    local j=$1 n=${#_gc_w[@]} w p1='' p2='' np=0 ai=0 e
    while [ "$j" -lt "$n" ]; do
        w=${_gc_w[j]}
        case "${_gc_k[j]}" in
            P|X|G)
                if [ "$p1" = api ]; then break; fi
                _gp_join "$1"; _gh_unres "$REPLY"; return 0 ;;
        esac
        case "$w" in
            -r|--repo|--hostname) j=$((j + 2)); continue ;;
            -*) ;;
            *)
                if [ "$np" = 0 ]; then p1=$w; np=1; ai=$((j + 1))
                else p2=$w; break; fi ;;
        esac
        j=$((j + 1))
    done
    case "$p1" in
        api) _gh_api "$ai" ;;
        secret|variable)
            case "$p2" in
                set|delete|remove)
                    [ "$p1" = variable ] && [ "$p2" = set ] && _gh_cigcp "$1" && return 0
                    deny "gh $p1 $p2" ;;
            esac ;;
        workflow) case "$p2" in disable|enable) deny "gh workflow $p2" ;; esac ;;
        repo) case "$p2" in delete|archive|unarchive|rename|transfer|edit) deny "gh repo $p2" ;; esac ;;
        release) case "$p2" in delete|delete-asset) deny "gh release $p2" ;; esac ;;
        ssh-key|gpg-key) case "$p2" in add|delete) deny "gh $p1 $p2" ;; esac ;;
        auth) case "$p2" in logout|token) deny "gh auth $p2" ;; esac ;;
        alias) case "$p2" in set|import) deny "gh alias $p2" ;; esac ;;
        pr)
            [ "$p2" = merge ] || return 0
            e=$ai
            while [ "$e" -lt "$n" ]; do
                case "${_gc_w[e]}" in
                    --admin|--admin=*) deny "gh pr merge --admin" ;;
                esac
                case "${_gc_k[e]}:${_gc_w[e]}" in [PXG]:*admin*) deny "gh pr merge --admin" ;; esac
                e=$((e + 1))
            done ;;
    esac
    return 0
}

_rm_inv() {
    local j=$1
    while [ "$j" -lt "${#_gc_w[@]}" ]; do
        case "${_gc_k[j]}:${_gc_w[j]}" in
            W:--) return 0 ;;
            ?:--r*) _rm_flag=1; return 0 ;;
        esac
        j=$((j + 1))
    done
    return 0
}

_gp_cmd() {
    local e i=0 n w b cp=-1 sa=0
    _gc_w=() _gc_k=()
    for e in $1; do
        if [ "$e" = P ]; then
            _gc_w[i]='$'; _gc_k[i]=P
        else
            _gc_w[i]=${ST_W[e]}
            if [ "${ST_A[e]}" = 1 ]; then _gc_k[i]=A
            elif [ "${ST_X[e]}" = 1 ]; then _gc_k[i]=X
            elif [ "${ST_G[e]}" = 1 ]; then _gc_k[i]=G
            else _gc_k[i]=W
            fi
        fi
        i=$((i + 1))
    done
    n=$i
    i=0
    while [ "$i" -lt "$n" ]; do
        w=${_gc_w[i]}
        case "$w" in *[[:space:]]*rm*|*rm*[[:space:]]*) _rm_blind=1 ;; esac
        if [ "${_gc_k[i]}" = A ]; then sa=1; i=$((i + 1)); continue; fi
        if [ "$cp" -lt 0 ]; then
            cp=$i
            b=''
            case "${_gc_k[i]}" in
                P|G) b=- ;;
                X) _gp_noexp_word "$w"; b=${REPLY##*/}; b=${b##*\\}; [ -n "$b" ] || b=- ;;
            esac
            case "$b" in
                -) _gp_inv $((i + 1)) "$sa" 1 ;;
                git|git.exe) _gp_inv $((i + 1)) "$sa" 0 ;;
                gh|gh.exe) _gh_inv $((i + 1)) ;;
                rm|rm.exe) _rm_inv $((i + 1)) ;;
            esac
            if [ -n "$b" ]; then i=$((i + 1)); continue; fi
        fi
        if [ "${_gc_k[i]}" != P ]; then
            b=${w##*/}; b=${b##*\\}
            case "$b" in
                git|git.exe) _gp_inv $((i + 1)) "$sa" 0 ;;
                gh|gh.exe) _gh_inv $((i + 1)) ;;
                rm|rm.exe) _rm_inv $((i + 1)) ;;
            esac
        fi
        i=$((i + 1))
    done
    return 0
}

_gp_rec_word() {
    local v=$1
    v=${v#"${v%%[![:space:]]*}"}; v=${v#!}
    case "$v" in *git*[[:space:]]*|*[[:space:]]*git*) rec+=("$v") ;; esac
    return 0
}

_gp_pass() {
    local d=$1 hd=$ST_HEREDOC k s top=0 e top0=$_gp_top
    local -a segw=() ft=(T) fc=('') rec=()
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        if [ -z "${ST_RO[k]}" ]; then
            s=${ST_S[k]}
            segw[s]="${segw[s]:-} $k"
        fi
        if [ "$d" -lt 2 ]; then
            e=${ST_W[k]}
            [ "${ST_A[k]}" != 1 ] || e=${e#*=}
            _gp_rec_word "$e"
            case "$e" in *=*) _gp_rec_word "${e#*=}" ;; esac
        fi
        k=$((k + 1))
    done
    s=0
    [ "$d" = 0 ] || _gp_top=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        fc[top]="${fc[top]}${segw[s]:-}"
        # shellcheck disable=SC2016 # separator tokens, not expansions
        case "${ST_SEP[s]}" in
            '$('|'<('|'>(')
                fc[top]="${fc[top]} P"; top=$((top + 1)); ft[top]=P; fc[top]='' ;;
            '`')
                if [ "${ft[top]}" = B ]; then
                    _gp_cmd "${fc[top]}"; top=$((top - 1))
                else
                    fc[top]="${fc[top]} P"; top=$((top + 1)); ft[top]=B; fc[top]=''
                fi ;;
            '(') top=$((top + 1)); ft[top]=S; fc[top]='' ;;
            ')')
                _gp_cmd "${fc[top]}"
                if [ "$top" -gt 0 ]; then top=$((top - 1)); else fc[0]=''; fi ;;
            *) _gp_cmd "${fc[top]}"; fc[top]='' ;;
        esac
        s=$((s + 1))
    done
    while [ "$top" -ge 0 ]; do _gp_cmd "${fc[top]}"; top=$((top - 1)); done
    for e in ${rec[@]+"${rec[@]}"}; do _gp_scan "$e" $((d + 1)); done
    if [ "$hd" = 1 ] && [ -n "$2" ]; then _gp_top=0; _gp_lines "$2" "$d"; fi
    _gp_top=$top0
    return 0
}

_gp_lines() {
    local t=$1 line
    t=${t//"$_bsnl"/}
    while IFS= read -r line; do
        if st_tokenize "$line"; then _gp_pass "$2" ''; else _gp_text "$line"; fi
    done <<<"$t"
    return 0
}

_gp_body_line() {
    local l=$1 g='(^|[^[:alnum:]_.-])git(\.exe)?[[:space:]]+'
    if [[ $l =~ ${g}reset[[:space:]]+--hard([^[:alnum:]_-]|$) ]]; then deny "git reset --hard"; fi
    if [[ $l =~ ${g}clean[[:space:]]+-[[:alnum:]_]*f ]]; then deny "git clean -f"; fi
    if [[ $l =~ ${g}filter-branch([^[:alnum:]_-]|$) ]]; then deny "git filter-branch"; fi
    if [[ $l =~ ${g}push([^[:alnum:]_.-].*)?$ ]]; then
        l=${BASH_REMATCH[3]}
        if [[ $l =~ $_gp_re_pforce ]] || [[ $l =~ [[:space:]]\+[^[:space:]] ]]; then deny "force push"; fi
    fi
    return 0
}

_gp_body() {
    local line t d rest re='(^|[^<])<<(-?)[[:space:]]*([^[:space:]<>|&;()]+)'
    local -a pend=()
    t=${1//"$_bsnl"/}
    while IFS= read -r line || [ -n "$line" ]; do
        if [ "${#pend[@]}" -gt 0 ]; then
            d=$line
            case "${pend[0]}" in -*) d=${d#"${d%%[!$'\t']*}"} ;; esac
            if [ "$d" = "${pend[0]#-}" ]; then pend=("${pend[@]:1}"); else _gp_body_line "$line"; fi
            continue
        fi
        rest=$line
        while [[ $rest =~ $re ]]; do
            _c_strip_quotes "${BASH_REMATCH[3]}"; d=$REPLY
            [ -z "${BASH_REMATCH[2]}" ] || d=-$d
            pend[${#pend[@]}]=$d
            rest=${rest#*"${BASH_REMATCH[0]}"}
        done
    done <<<"$t"
    return 0
}

_gp_scan() {
    local t=$1
    case "$t" in *'<<'*) _gp_body "$t" ;; esac
    if st_tokenize "$t"; then
        if [ "$ST_HEREDOC" = 1 ] || [ "$ST_ANSIC" = 1 ]; then _rm_blind=1; fi
        _gp_pass "$2" "$t"; return 0
    fi
    _rm_blind=1
    _gu_flatten_params "$t"
    if [ "$GU_FLAT" != "$t" ] && st_tokenize "$GU_FLAT"; then _gp_pass "$2" "$t"; return 0; fi
    _gu_strip_heredocs "$GU_FLAT"
    if [ "$GU_NOHD" != "$GU_FLAT" ] && st_tokenize "$GU_NOHD"; then
        _gp_pass "$2" ''
    fi
    _gp_lines "$t" "$2"
}

_rm_flag=0 _rm_blind=0
case "$_rm_long_hit:$cmd_lc" in
    1:*|*git*|*gh*|*reset*|*clean*|*push*|*filter-branch*)
        _gp_cd=0
        if contains '(^|[^[:alnum:]_.-])cd([^[:alnum:]_.-]|$)'; then _gp_cd=1; fi
        _gp_lc=$(printf '%s' "$cmd" | LC_ALL=C tr '[:upper:]' '[:lower:]')
        _gp_lc=${_gp_lc//"$_bscrlf"/"$_bsnl"}
        _gp_lc=${_gp_lc//$'\r'/$'\n'}
        _gp_scan "$_gp_lc" 0
        ;;
esac
if [ "$_rm_long_hit" = 1 ] && { [ "$_rm_flag" = 1 ] || [ "$_rm_blind" = 1 ]; }; then
    deny "recursive rm"
fi
_gg='git(\.exe)?[[:space:]]+([^;&|]*[[:space:]])?'
if contains "${CMDPOS}${_gg}"'tag[[:space:]]+([^;&|]*[[:space:]])?(-[a-z]*d[a-z]*|--delete)([^[:alnum:]_.-]|$)'; then
    deny "git tag -d"
fi
if contains "${CMDPOS}${_gg}"'branch[[:space:]]+([^;&|]*[[:space:]])?-[a-z]*d' \
   && [[ $cmd =~ [[:space:]]-[A-Za-z]*D ]]; then
    deny "git branch -D"
fi
if contains "${CMDPOS}${_gg}"'update-ref[[:space:]]+([^;&|]*[[:space:]])?-d([^[:alnum:]_.-]|$)'; then
    deny "git update-ref -d"
fi
if contains "${CMDPOS}${_gg}"'reflog[[:space:]]+expire([^[:alnum:]_.-]|$)'; then
    deny "git reflog expire"
fi
if contains "${CMDPOS}${_gg}"'gc[[:space:]]+([^;&|]*[[:space:]])?--prune=now'; then
    deny "git gc --prune=now"
fi
if contains "${CMDPOS}${_gg}"'filter-repo([^[:alnum:]_.-]|$)'; then
    deny "git filter-repo"
fi
if contains "${CMDPOS}${_gg}"'[^;&|]*--no-verify([^[:alnum:]_.-]|$)'; then
    deny "git --no-verify"
fi
if contains "${CMDPOS}${_gg}"'-c[[:space:]]*core\.hookspath='; then
    deny "git core.hooksPath override"
fi
if contains "${CMDPOS}"'chmod[[:space:]]+([^;&|]*[[:space:]])?[augo]*-x[^;&|]*\.git/hooks'; then
    deny "chmod -x on .git/hooks"
fi
if contains "${CMDPOS}"'pre-commit[[:space:]]+uninstall([^[:alnum:]_.-]|$)'; then
    deny "pre-commit uninstall"
fi
if contains "${CMDPOS}"'export[[:space:]]+destructive_ok='; then
    deny "export DESTRUCTIVE_OK"
fi
_re_asg='[a-z_][a-z0-9_]*=[^[:space:]]*[[:space:]]+'
_re_pre='\|[[:space:]]*((sudo|env)[[:space:]]+((-[^[:space:]]+|'"$_re_asg"')[[:space:]]*)*)*('"$_re_asg"')*'
_re_shell='(ba|z|da|k|c|tc)?sh(\.exe)?([^[:alnum:]_.-]|$)'
_re_bare='(python[0-9.]*|nodejs|node|perl|ruby|php|deno|bun)(\.exe)?([[:space:]]+-[a-z]?)*[[:space:]]*($|[;&|)<>]|[0-9]+>)'
_re_sink="($_re_shell|$_re_bare)"
_re_dl='(^|[^[:alnum:]_.-])(curl|wget)(\.exe)?'
if contains "$_re_dl"'[^|;&]*'"$_re_pre$_re_sink" \
   || contains "$_re_dl"'[^|;&]*\|[[:space:]]*tee[^|;&]*'"$_re_pre$_re_sink"; then
    deny "remote exec pipe"
fi
if contains '(^|[^[:alnum:]_.-])(source|\.|eval|(ba|z|da|k)?sh|python[0-9.]*|nodejs|node|perl|ruby)(\.exe)?[[:space:]][^;&|]*(<\(|\$\(|`)[[:space:]]*(curl|wget)(\.exe)?([^[:alnum:]_.-]|$)'; then
    deny "remote exec substitution"
fi
if contains '(^|[^[:alnum:]_.-])(curl|wget)[^|;&]*\|[[:space:]]*iex([^[:alnum:]_.-]|$)'; then
    deny "remote exec iex"
fi
_remote_dl_run() {
    local s re run1 run2 x xr rest t i c q='["'"'"']?'
    re="$_re_dl"'[[:space:]]([^;&|]*[[:space:]])?(-[a-z]*o|--output|--output-document)[[:space:]=]*(["'"'"']([^"'"'"']+)["'"'"']|([[:alnum:]_./~-]+))'
    for s in "$cmd_lc" "$cmd_lc_join"; do
        while [[ $s =~ $re ]]; do
            x=${BASH_REMATCH[7]:-${BASH_REMATCH[8]}}
            t=${BASH_REMATCH[5]}
            if [[ $t != --* && ${BASH_REMATCH[0]} == *"$t$x" ]]; then x=${t#*o}$x; fi
            rest=${s#*"${BASH_REMATCH[0]}"}
            xr=
            for ((i = 0; i < ${#x}; i++)); do
                c=${x:i:1}
                case $c in
                [[:alnum:]_/~-]) xr+=$c ;;
                ' ') xr+='[[:space:]]' ;;
                '^') xr+='\^' ;;
                \\) xr+=\\\\ ;;
                *) xr+="[$c]" ;;
                esac
            done
            run1='(^|[^[:alnum:]_.-])(source|\.|(ba|z|da|k)?sh|python[0-9.]*|nodejs|node|perl|ruby)(\.exe)?[[:space:]]+(-[^[:space:]]+[[:space:]]+)*'"$q"'(\./)?'"$xr"'([^[:alnum:]_./~-]|$)'
            run2='(^|[;&|])[[:space:]]*'"$q"'(\./)?'"$xr"'([^[:alnum:]_./~-]|$)'
            if [[ $rest =~ $run1 ]] || [[ $rest =~ $run2 ]]; then return 0; fi
            s=$rest
        done
    done
    return 1
}
if _remote_dl_run; then
    deny "remote exec download-then-run"
fi

exit 0
