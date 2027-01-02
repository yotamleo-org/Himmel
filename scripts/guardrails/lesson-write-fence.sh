#!/usr/bin/env bash
# scripts/guardrails/lesson-write-fence.sh - structural write-fence over
# enforcement-path files, for the lesson-loop.
# Exit: 0 = allow; 2 = deny (stderr carries the reason; check mode also writes a per-path verdict to stdout).
set -uo pipefail
set -f

deny() {
    echo "lesson-write-fence: DENY $1" >&2
    exit 2
}

# shellcheck disable=SC2329,SC2317 # invoked indirectly via `trap ... EXIT`
_on_exit() {
    local rc=$?
    case "$rc" in
        0|2) exit "$rc" ;;
        *)   echo "lesson-write-fence: DENY abnormal exit (rc=$rc); fail-closed" >&2; exit 2 ;;
    esac
}

_init_paths() {
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    POLICY="${LESSON_FENCE_POLICY:-$SCRIPT_DIR/enforcement-paths.json}"
    # shellcheck source=./lib.sh
    # shellcheck disable=SC1091
    if ! { [ -r "$SCRIPT_DIR/lib.sh" ] && . "$SCRIPT_DIR/lib.sh"; } 2>/dev/null; then
        deny "cannot source guardrails/lib.sh — refusing to evaluate (fail-closed)"
    fi
}

if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "lesson-write-fence.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
_require_jq() {
    command -v jq >/dev/null 2>&1 || deny "jq not found on PATH; cannot evaluate (fail-closed)"
}

_lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

_strip_wrap() {
    local p="$1"
    p="${p%\"}"; p="${p#\"}"
    p="${p%\'}"; p="${p#\'}"
    p="${p%\`}"; p="${p#\`}"
    printf '%s' "$p"
}

_abs() {
    local p; p="$(_strip_wrap "$1")"
    local base="${2:-$PWD}"
    p="${p//\\//}"
    # shellcheck disable=SC2088 # the "~/" is a literal case-pattern, not an expansion
    case "$p" in
        "~")   p="$HOME" ;;
        "~/"*) p="$HOME/${p#\~/}" ;;
    esac
    case "$p" in
        /*)          : ;;
        [A-Za-z]:/*) : ;;
        [A-Za-z]:*)  p="$base/${p#?:}" ;;
        *)           p="$base/$p" ;;
    esac
    printf '%s' "$p"
}

_normalize() {
    local p="$1"
    p="${p//\\//}"
    local prefix=""
    case "$p" in
        [A-Za-z]:/*) prefix="${p%%:*}:"; p="${p#[A-Za-z]:}" ;;
    esac
    local seg result="" oldIFS="$IFS"
    IFS='/'
    # shellcheck disable=SC2086 # intentional split on '/'
    set -- $p
    IFS="$oldIFS"
    for seg in "$@"; do
        case "$seg" in
            ''|.) : ;;
            ..)   result="${result%/*}" ;;
            *)    result="$result/$seg" ;;
        esac
    done
    printf '%s%s' "$prefix" "${result:-/}"
}

_drive_of() {
    local p; p="$(_normalize "$1")"
    case "$p" in
        [A-Za-z]:/*) _lc "${p%%:*}" ;;
        *)           printf '' ;;
    esac
}

_cross_drive_relative() {
    local t tdrive bdrive
    t="$(_strip_wrap "${1:-}")"
    t="${t//\\//}"
    case "$t" in
        [A-Za-z]:/*) return 1 ;;
        [A-Za-z]:*)  : ;;
        *)           return 1 ;;
    esac
    tdrive="$(_lc "${t%%:*}")"
    bdrive="$(_drive_of "${2:-}")"
    [ -n "$bdrive" ] || return 0
    [ "$tdrive" = "$bdrive" ] && return 1
    return 0
}

# shellcheck disable=SC2329,SC2317 # currently unreferenced here; see comment above
is_path_like() {
    local t="$1"
    case "$t" in
        *://*) return 1 ;;
    esac
    case "$t" in
        */*|*\\*)     return 0 ;;
        "."|"..")     return 0 ;;
        [A-Za-z]:*)   return 0 ;;
        *.md|*.markdown|*.json|*.txt|*.py|*.js|*.ts|*.sh|*.html|*.htm|*.csv|*.yaml|*.yml|*.toml|*.rs|*.go|*.java|*.rb|*.c|*.h|*.cpp)
                      return 0 ;;
    esac
    return 1
}

_nearest_toplevel() {
    local p="$1" d prev=""
    d="${p%/*}"
    [ "$d" = "$p" ] && d=""
    while [ -n "$d" ] && [ "$d" != "$prev" ]; do
        if [ -d "$d" ]; then
            git -C "$d" rev-parse --show-toplevel 2>/dev/null
            return
        fi
        prev="$d"
        case "$d" in
            */*) d="${d%/*}" ;;
            *)   d="" ;;
        esac
    done
    printf ''
}

ENTRY_MATCH=(); ENTRY_VALUE=(); ENTRY_VALUE_LC=(); ENTRY_CLASS=(); ENTRY_WHY=(); ENTRY_COUNT=0

_cache_entry_value_lc() {
    ENTRY_VALUE_LC=()
    local i=0
    while [ "$i" -lt "$ENTRY_COUNT" ]; do
        ENTRY_VALUE_LC+=("$(_lc "${ENTRY_VALUE[$i]}")")
        i=$((i+1))
    done
}

load_policy() {
    _require_jq
    if [ ! -f "$POLICY" ] || [ ! -r "$POLICY" ]; then
        deny "enforcement-paths policy not found or unreadable: $POLICY (fail-closed)"
    fi
    if ! jq -e '.entries | type == "array"' "$POLICY" >/dev/null 2>&1; then
        deny "enforcement-paths policy is malformed or missing .entries: $POLICY (fail-closed)"
    fi
    ENTRY_MATCH=(); ENTRY_VALUE=(); ENTRY_CLASS=(); ENTRY_WHY=()
    local m v c w
    while IFS=$'\t' read -r m v c w; do
        ENTRY_MATCH+=("$m"); ENTRY_VALUE+=("$v"); ENTRY_CLASS+=("$c"); ENTRY_WHY+=("$w")
    done < <(jq -r '.entries[] | [.match, .value, .class, .why] | @tsv' "$POLICY" 2>/dev/null)
    ENTRY_COUNT=${#ENTRY_MATCH[@]}
    [ "$ENTRY_COUNT" -gt 0 ] || deny "enforcement-paths policy has zero entries (fail-closed): $POLICY"
    _cache_entry_value_lc
}

_real_place() {
    local p="$1" rest="" target hops=0
    while :; do
        while [[ $p == ?*/ ]]; do p="${p%/}"; done
        if [ -L "$p" ]; then
            hops=$((hops+1))
            [ "$hops" -le 40 ] || return 1
            target="$(readlink "$p" && printf x)" || return 1
            target="${target%$'\n'x}"
            case "$target" in /*) p="$target" ;; *) p="${p%/*}/$target" ;; esac
        elif [ -d "$p" ]; then
            p="$(cd -P -- "$p" && pwd -P)" || return 1
            break
        else
            case "$p" in */*) ;; *) break ;; esac
            rest="/${p##*/}$rest"
            p="${p%/*}"
            [ -n "$p" ] || p=/
        fi
    done
    _normalize "$p$rest"
}

classify_target() {
    local raw="$1" cwd="${2:-$PWD}" full plain real
    if _cross_drive_relative "$raw" "$cwd"; then
        _MATCH_CLASS="cross-drive"
        _MATCH_WHY="drive-relative path resolves against Windows' per-drive current directory, which this fence cannot read; use an absolute path"
        return 0
    fi
    full="$(_abs "$raw" "$cwd")"
    plain="$(_normalize "$full")"
    _classify_place "$plain" && return 0
    if ! real="$(_real_place "$full")"; then
        _MATCH_CLASS="unresolved"
        _MATCH_WHY="the links in this path cannot be followed to a file"
        return 0
    fi
    [ "$real" != "$plain" ] && _classify_place "$real"
}

_classify_place() {
    local ap="$1" ap_lc base_lc i v_lc
    ap_lc="$(_lc "$ap")"
    base_lc="$(_lc "${ap##*/}")"

    i=0
    while [ "$i" -lt "$ENTRY_COUNT" ]; do
        if [ "${ENTRY_MATCH[$i]}" = "basename" ]; then
            v_lc="${ENTRY_VALUE_LC[$i]}"
            if [ "$base_lc" = "$v_lc" ]; then
                _MATCH_CLASS="${ENTRY_CLASS[$i]}"; _MATCH_WHY="${ENTRY_WHY[$i]}"
                return 0
            fi
        fi
        i=$((i+1))
    done

    local toplevel topnorm_lc relpath
    toplevel="$(_nearest_toplevel "$ap")"
    if [ -n "$toplevel" ]; then
        topnorm_lc="$(_lc "$(_normalize "$toplevel")")"
        topnorm_lc="${topnorm_lc%/}"
        case "$ap_lc" in
            "$topnorm_lc"/*)
                relpath="${ap_lc#"$topnorm_lc"/}"
                i=0
                while [ "$i" -lt "$ENTRY_COUNT" ]; do
                    if [ "${ENTRY_MATCH[$i]}" = "prefix" ]; then
                        v_lc="${ENTRY_VALUE_LC[$i]}"
                        case "$v_lc" in
                            */)
                                case "$relpath/" in
                                    "$v_lc"*)
                                        _MATCH_CLASS="${ENTRY_CLASS[$i]}"; _MATCH_WHY="${ENTRY_WHY[$i]}"
                                        return 0 ;;
                                esac
                                ;;
                            *)
                                if [ "$relpath" = "$v_lc" ]; then
                                    _MATCH_CLASS="${ENTRY_CLASS[$i]}"; _MATCH_WHY="${ENTRY_WHY[$i]}"  # fail-open-ok: this *) arm discriminates entry SHAPE (exact path vs the */ dir-prefix alternative), not an unclassified input — the entry table row is the classification and it matched exactly under the = guard above
                                    return 0
                                fi
                                ;;
                        esac
                    fi
                    i=$((i+1))
                done
                ;;
        esac
    fi
    return 1
}

_deny_enforcement() {
    deny "enforcement-path write refused: class=$_MATCH_CLASS ($_MATCH_WHY). This surface is propose-only: file a ticket or describe the change in a draft-PR body; enforcement-path edits are operator-lane. path=$1"
}

_check_target() {
    local raw="$1" cwd="$2" st
    st="$(_strip_wrap "$raw")"
    [ -n "$st" ] || return 0
    if classify_target "$st" "$cwd"; then
        _deny_enforcement "$st"
    fi
    return 0
}

_redirect_target_in_token() {
    local t="$1"
    case "$t" in
        *'>>'*) printf '%s' "${t#*>>}"; return 0 ;;
        *'>'*)  printf '%s' "${t#*>}";  return 0 ;;
        *'<'*)  printf '%s' "${t#*<}";  return 0 ;;
    esac
    return 1
}

_is_all_digits() {
    local s="$1"
    [ -n "$s" ] || return 1
    case "$s" in *[!0-9]*) return 1 ;; esac
    return 0
}

_is_standalone_fd_redirect() {
    local t="$1" body
    case "$t" in
        *'>>') body="${t%>>}" ;;
        *'>')  body="${t%>}" ;;
        *)     return 1 ;;
    esac
    _is_all_digits "$body"
}

REDIR_SKIP=()
_scan_redirects() {
    local cwd="$1"; shift
    local -a tok=("$@")
    local n=${#tok[@]} i=0 t tgt
    REDIR_SKIP=()
    while [ "$i" -lt "$n" ]; do
        if [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ]; then
            deny "command evaluation exceeded the fail-closed time budget (${MAX_EVAL_SECONDS}s); denying the remainder outright (fail-closed)"
        fi
        t="${tok[$i]}"
        case "$t" in
            '>'|'>>'|'<')
                REDIR_SKIP[i]=1
                i=$((i+1))
                if [ "$i" -lt "$n" ]; then
                    _check_target "${tok[$i]}" "$cwd"
                    REDIR_SKIP[i]=1
                fi
                ;;
            of=*)
                REDIR_SKIP[i]=1
                tgt="${t#of=}"
                [ -n "$tgt" ] && _check_target "$tgt" "$cwd"
                ;;
            *)
                if _is_standalone_fd_redirect "$t"; then
                    REDIR_SKIP[i]=1
                    i=$((i+1))
                    if [ "$i" -lt "$n" ]; then
                        _check_target "${tok[$i]}" "$cwd"
                        REDIR_SKIP[i]=1
                    fi
                elif tgt="$(_redirect_target_in_token "$t")"; then
                    REDIR_SKIP[i]=1
                    [ -n "$tgt" ] && _check_target "$tgt" "$cwd"
                fi
                ;;
        esac
        i=$((i+1))
    done
}

_clause_head_idx() {
    local -a tok=("$@")
    local n=${#tok[@]} i=0 s w
    while [ "$i" -lt "$n" ]; do
        [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ] && break
        s="${LC_TOK[$i]}"
        s="${s%\"}"; s="${s#\"}"; s="${s%\'}"; s="${s#\'}"; s="${s%\`}"; s="${s#\`}"
        case "$s" in
            [A-Za-z_][A-Za-z0-9_]*=*)
                i=$((i+1)); continue ;;
            command|exec|builtin|nohup|time|nice)
                i=$((i+1)); continue ;;
            env)
                i=$((i+1))
                while [ "$i" -lt "$n" ]; do
                    [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ] && break
                    w="${LC_TOK[$i]}"
                    w="${w%\"}"; w="${w#\"}"; w="${w%\'}"; w="${w#\'}"; w="${w%\`}"; w="${w#\`}"
                    case "$w" in
                        -u|-c)                    i=$((i+2)) ;;
                        [A-Za-z_][A-Za-z0-9_]*=*) i=$((i+1)) ;;
                        --*)
                            if guard_is_long_abbrev "unset" "$w" || guard_is_long_abbrev "chdir" "$w" \
                                || guard_is_long_abbrev "argv0" "$w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then i=$((i+1)); else i=$((i+2)); fi
                            else
                                i=$((i+1))
                            fi ;;
                        -*)                       i=$((i+1)) ;;
                        *)                        break ;;
                    esac
                done
                continue ;;
            timeout)
                i=$((i+1))
                while [ "$i" -lt "$n" ]; do
                    [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ] && break
                    w="${LC_TOK[$i]}"
                    w="${w%\"}"; w="${w#\"}"; w="${w%\'}"; w="${w#\'}"; w="${w%\`}"; w="${w#\`}"
                    case "$w" in
                        -k|-s)                    i=$((i+2)) ;;
                        --*)
                            if guard_is_long_abbrev "kill-after" "$w" || guard_is_long_abbrev "signal" "$w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then i=$((i+1)); else i=$((i+2)); fi
                            else
                                i=$((i+1))
                            fi ;;
                        -*)                       i=$((i+1)) ;;
                        *)                        break ;;
                    esac
                done
                [ "$i" -lt "$n" ] && i=$((i+1))
                continue ;;
            sudo)
                i=$((i+1))
                while [ "$i" -lt "$n" ]; do
                    [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ] && break
                    w="${LC_TOK[$i]}"
                    w="${w%\"}"; w="${w#\"}"; w="${w%\'}"; w="${w#\'}"; w="${w%\`}"; w="${w#\`}"
                    case "$w" in
                        -u|-g|-U|-p|-C|-r|-t|-h|-d) i=$((i+2)) ;;
                        --)                       i=$((i+1)); break ;;
                        --*)
                            if guard_is_long_abbrev "user" "$w" || guard_is_long_abbrev "group" "$w" \
                                || guard_is_long_abbrev "other-user" "$w" || guard_is_long_abbrev "prompt" "$w" \
                                || guard_is_long_abbrev "close-from" "$w" || guard_is_long_abbrev "role" "$w" \
                                || guard_is_long_abbrev "type" "$w" || guard_is_long_abbrev "host" "$w" \
                                || guard_is_long_abbrev "chdir" "$w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then i=$((i+1)); else i=$((i+2)); fi
                            else
                                i=$((i+1))
                            fi ;;
                        [A-Za-z_][A-Za-z0-9_]*=*) i=$((i+1)) ;;
                        -*)                       i=$((i+1)) ;;
                        *)                        break ;;
                    esac
                done
                continue ;;
        esac
        break
    done
    printf '%s' "$i"
}

_inline_value() {
    local t="$1" len i c
    len=${#t}
    i=1
    while [ "$i" -lt "$len" ]; do
        c="${t:$i:1}"
        case "$c" in
            =) printf '%s' "${t:$((i+1))}"; return 0 ;;
        esac
        i=$((i+1))
    done
    printf ''
}

_git_is_read_only() {
    local -a tok=("$@")
    local n=${#tok[@]} sub i t_lc
    [ "$n" -ge 2 ] || return 1
    sub="$(_lc "$(_strip_wrap "${tok[1]}")")"
    case "$sub" in
        status|log|diff|show|cat-file|rev-parse|ls-files|blame)
            return 0 ;;
        config)
            i=0
            while [ "$i" -lt "$n" ]; do
                t_lc="$(_lc "$(_strip_wrap "${tok[$i]}")")"
                case "$t_lc" in --get|--get-all) return 0 ;; esac
                i=$((i+1))
            done
            return 1 ;;
    esac
    return 1
}

_normalize_scan_text() {
    local t="$1" before after seg out
    t="${t//\'/}"; t="${t//\"/}"; t="${t//\`/}"; t="${t//\\/}"
    while case "$t" in *//*) true ;; *) false ;; esac; do
        t=${t//\/\//\/}
    done
    while case "$t" in *"/./"*) true ;; *) false ;; esac; do
        t=${t//\/.\//\/}
    done
    out=''
    while case "$t" in */../*) true ;; *) false ;; esac; do
        before="${t%%/../*}"
        after="${t#*/../}"
        case "$before" in
            */*) seg="${before##*/}" ;;
            *)   seg="$before" ;;
        esac
        case "$seg" in
            ..|'')
                out="$out$before/../"
                t="$after"
                continue
                ;;
        esac
        case "$before" in
            */*) before="${before%/*}" ;;
            *)   before="" ;;
        esac
        if [ -n "$before" ]; then
            t="$before/$after"
        else
            t="$after"
        fi
    done
    printf '%s' "$out$t"
}
_interpreter_is_read_only() {
    local verb="$1"; shift
    local -a tok=("$@")
    local n=${#tok[@]} i=1 t_lc script=0
    while [ "$i" -lt "$n" ]; do
        t_lc="$(_lc "${tok[$i]}")"
        case "$verb" in
            node|bun|deno)
                case "$t_lc" in -e|--eval) return 1 ;; esac ;;
            python|python3)
                case "$t_lc" in -c) return 1 ;; esac ;;
            bash|sh)
                case "$t_lc" in -c) return 1 ;; '<<'*) [ "$script" = 1 ] || return 1 ;; esac
                case "$t_lc" in
                    --rcfile|--init-file) i=$((i+1)) ;;
                    --*) ;;
                    -*c*) [ "$script" = 1 ] || return 1 ;;
                    -*s*) [ "$script" = 1 ] || script=2; case "$t_lc" in *o) i=$((i+1)) ;; esac ;;
                    -*o|+*o) i=$((i+1)) ;;
                    -*|+*) ;;
                    *'>'|*'<') i=$((i+1)) ;;
                    *'>'*|*'<'*) ;;
                    *) [ "$script" = 2 ] || script=1 ;;
                esac ;;
        esac
        i=$((i+1))
    done
    return 0
}

MAX_NORMALIZE_LEN=4096
_clause_has_enforcement_signal() {
    local raw="$1" raw_lc norm_lc
    raw_lc="$(_lc "$raw")"
    local i v_lc
    i=0
    while [ "$i" -lt "$ENTRY_COUNT" ]; do
        v_lc="${ENTRY_VALUE_LC[$i]}"
        case "$raw_lc" in
            *"$v_lc"*) return 0 ;;
        esac
        i=$((i+1))
    done
    if [ "${#raw}" -gt "$MAX_NORMALIZE_LEN" ]; then
        return 0
    fi
    norm_lc="$(_lc "$(_normalize_scan_text "$raw")")"
    i=0
    while [ "$i" -lt "$ENTRY_COUNT" ]; do
        v_lc="${ENTRY_VALUE_LC[$i]}"
        case "$norm_lc" in
            *"$v_lc"*) return 0 ;;
        esac
        i=$((i+1))
    done
    return 1
}

_deny_inline_eval() {
    deny "interpreter inline-eval write refused: the clause names an enforcement-path signal (guardrails/hooks/settings/pre-commit/gitleaks/codex/backends/lessons/CLAUDE.md/AGENTS.md/hooks.json/parity_guard.py/glm-guard.ts/phi-egress-guard.ts). This surface is propose-only: file a ticket or describe the change in a draft-PR body; enforcement-path edits are operator-lane. clause=$1"
}

_clause_has_procsub() {
    local t
    for t in "$@"; do
        case "$t" in
            *'>('*|*'<('*) return 0 ;;
        esac
    done
    return 1
}

_deny_procsub() {
    deny "process-substitution write refused: the clause names an enforcement-path signal (guardrails/hooks/settings/pre-commit/gitleaks/codex/backends/lessons/CLAUDE.md/AGENTS.md/hooks.json/parity_guard.py/glm-guard.ts/phi-egress-guard.ts). This surface is propose-only: file a ticket or describe the change in a draft-PR body; enforcement-path edits are operator-lane. clause=$1"
}

_deny_env_split_string() {
    deny "env -S/--split-string write refused: env's split-string value hides the real command from the lesson-write fence - it is a shell-like command line env parses and executes itself, not a plain operand this fence can classify. Run the wrapped command directly instead of through env -S/--split-string. clause=$1"
}

_lc_all() {
    LC_TOK=()
    [ "$#" -gt 0 ] || return 0
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        LC_TOK+=("$line")
    done <<< "$(printf '%s\n' "$@" | tr '[:upper:]' '[:lower:]')"
}

_env_split_string_used() {
    local -a t=("$@")
    local n=${#t[@]} i=0 s w seen_env=0
    while [ "$i" -lt "$n" ]; do
        s="${t[$i]}"
        s="${s%\"}"; s="${s#\"}"; s="${s%\'}"; s="${s#\'}"; s="${s%\`}"; s="${s#\`}"
        w="${LC_TOK[$i]}"
        w="${w%\"}"; w="${w#\"}"; w="${w%\'}"; w="${w#\'}"; w="${w%\`}"; w="${w#\`}"
        if [ "$seen_env" = 1 ]; then
            case "$s" in
                -*S*) return 0 ;;
            esac
            case "$w" in
                --split-string|--split-string=*) return 0 ;;
                --*) guard_is_long_abbrev "split-string" "$w" && return 0 ;;
            esac
        fi
        case "$w" in
            env|*/env) seen_env=1 ;;
        esac
        if [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ]; then
            deny "command evaluation exceeded the fail-closed time budget (${MAX_EVAL_SECONDS}s); denying the remainder outright (fail-closed)"
        fi
        i=$((i+1))
    done
    return 1
}

_deny_wrapper_enforcement_signal() {
    deny "env/sudo-wrapped write refused: the clause names an enforcement-path signal (guardrails/hooks/settings/pre-commit/gitleaks/codex/backends/lessons/CLAUDE.md/AGENTS.md/hooks.json/parity_guard.py/glm-guard.ts/phi-egress-guard.ts). This surface is propose-only: file a ticket or describe the change in a draft-PR body; enforcement-path edits are operator-lane. clause=$1"
}

_wrapper_is_env_or_sudo() {
    local head_idx="$1"; shift
    local -a t=("$@")
    local n=${#t[@]} i=0 w
    [ "$head_idx" -le "$n" ] || head_idx="$n"
    while [ "$i" -lt "$head_idx" ]; do
        w="${LC_TOK[$i]}"
        w="${w%\"}"; w="${w#\"}"; w="${w%\'}"; w="${w#\'}"; w="${w%\`}"; w="${w#\`}"
        case "$w" in
            env|sudo) return 0 ;;
        esac
        if [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ]; then
            deny "command evaluation exceeded the fail-closed time budget (${MAX_EVAL_SECONDS}s); denying the remainder outright (fail-closed)"
        fi
        i=$((i+1))
    done
    return 1
}

_verb_is_read_only() {
    local verb="$1"; shift
    local -a tok=("$@")
    local n=${#tok[@]} i t_lc

    case "$verb" in
        cat|bat|tac|nl|less|more|head|tail|grep|egrep|fgrep|rg|ripgrep|ag|ls|dir|tree|wc|diff|cmp|comm|stat|file|md5sum|sha1sum|sha256sum|shasum|cksum|cut|od|xxd|hexdump|column|jq|echo|printf|true|:|test|\[|type)
            return 0 ;;
        sort)
            for t_lc in "${tok[@]:1}"; do
                case "$t_lc" in --o*) return 1 ;; --*) ;; -*o*) return 1 ;; esac
            done
            return 0 ;;
        awk)
            for t_lc in "${tok[@]:1}"; do
                case "$t_lc" in -i*|--inc*) return 1 ;; esac
            done
            return 0 ;;
        yq)
            for t_lc in "${tok[@]:1}"; do
                t_lc="${t_lc%%=*}"
                case "$t_lc" in --inplace*|--in-place*) return 1 ;; --*) ;; -*i*) return 1 ;; esac
            done
            return 0 ;;
        uniq)
            i=1
            local operands=0
            while [ "$i" -lt "$n" ]; do
                case "${tok[$i]}" in
                    -f|-s|-w|--skip-fields|--skip-chars|--check-chars|*'>'|*'<') i=$((i+1)) ;;
                    -?*|*'>'*|*'<'*) ;;
                    *) operands=$((operands+1)) ;;
                esac
                i=$((i+1))
            done
            [ "$operands" -lt 2 ] ;;
        sed)
            i=0
            while [ "$i" -lt "$n" ]; do
                case "${tok[$i]}" in -i|-i.*|-i[a-zA-Z0-9]*) return 1 ;; esac
                i=$((i+1))
            done
            return 0 ;;
        find)
            i=0
            while [ "$i" -lt "$n" ]; do
                t_lc="$(_lc "${tok[$i]}")"
                case "$t_lc" in -delete|-exec|-execdir) return 1 ;; esac
                i=$((i+1))
            done
            return 0 ;;
        git)
            _git_is_read_only "${tok[@]}" && return 0
            return 1 ;;
        *)
            return 1 ;;
    esac
}

_operand_targets() {
    local start="$1" cwd="$2"; shift 2
    local -a tok=("$@")
    local n=${#tok[@]} i="$start" t val
    while [ "$i" -lt "$n" ]; do
        if [ -z "${REDIR_SKIP[$i]:-}" ]; then
            t="${tok[$i]}"
            case "$t" in
                -t[!=]*)
                    _check_target "${t#-t}" "$cwd" ;;
                -*)
                    val="$(_inline_value "$t")"
                    [ -n "$val" ] && _check_target "$val" "$cwd" ;;
                *)
                    _check_target "$t" "$cwd" ;;
            esac
        fi
        i=$((i+1))
    done
}

process_clause_for_write() {
    local cwd="$1" clause_raw="$2"; shift 2
    local -a tok=("$@")
    local n=${#tok[@]}
    [ "$n" -gt 0 ] || return 0

    _scan_redirects "$cwd" "${tok[@]}"

    if _clause_has_procsub "${tok[@]}"; then
        _clause_has_enforcement_signal "$clause_raw" && _deny_procsub "$clause_raw"
        return 0
    fi

    _lc_all "${tok[@]}"

    local head_idx; head_idx="$(_clause_head_idx "${tok[@]}")"

    if _wrapper_is_env_or_sudo "$head_idx" "${tok[@]}"; then
        _clause_has_enforcement_signal "$clause_raw" && _deny_wrapper_enforcement_signal "$clause_raw"
    fi

    if _env_split_string_used "${tok[@]}"; then
        _deny_env_split_string "$clause_raw"
    fi

    [ "$head_idx" -lt "$n" ] || return 0

    local -a vtok=()
    local i="$head_idx"
    while [ "$i" -lt "$n" ]; do
        vtok+=("${tok[$i]}")
        i=$((i+1))
    done
    local verb_lc; verb_lc="$(_lc "$(_strip_wrap "${vtok[0]}")")"

    case "$verb_lc" in
        node|bun|deno|python|python3|bash|sh)
            _interpreter_is_read_only "$verb_lc" "${vtok[@]}" && return 0
            _clause_has_enforcement_signal "$clause_raw" && _deny_inline_eval "$clause_raw"
            return 0
            ;;
    esac

    _verb_is_read_only "$verb_lc" "${vtok[@]}" && return 0

    _operand_targets $((head_idx+1)) "$cwd" "${tok[@]}"
    return 0
}

_check_git_hook_routing() {
    local clause="$1"
    local -a tok
    # shellcheck disable=SC2086 # intentional word split for tokenisation
    set -- $clause
    tok=("$@")
    local n=${#tok[@]}
    [ "$n" -gt 0 ] || return 0

    _lc_all "${tok[@]}"
    local head_idx; head_idx="$(_clause_head_idx "${tok[@]}")"
    if [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ]; then
        deny "command evaluation exceeded the fail-closed time budget (${MAX_EVAL_SECONDS}s); denying the remainder outright (fail-closed)"
    fi
    [ "$head_idx" -lt "$n" ] || return 0

    case "$(_lc "$(_strip_wrap "${tok[$head_idx]}")")" in
        git|git.exe|*/git|*/git.exe) : ;;
        *) return 0 ;;
    esac

    local i="$head_idx" t_lc has_routing=0 has_get=0
    while [ "$i" -lt "$n" ]; do
        if [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ]; then
            deny "command evaluation exceeded the fail-closed time budget (${MAX_EVAL_SECONDS}s); denying the remainder outright (fail-closed)"
        fi
        t_lc="${LC_TOK[$i]}"
        t_lc="${t_lc%\"}"; t_lc="${t_lc#\"}"; t_lc="${t_lc%\'}"; t_lc="${t_lc#\'}"; t_lc="${t_lc%\`}"; t_lc="${t_lc#\`}"
        case "$t_lc" in
            core.hookspath|core.hookspath=*) has_routing=1 ;;
            include.path|include.path=*)     has_routing=1 ;;
            includeif|includeif.*)           has_routing=1 ;;
            --get|--get-all)                 has_get=1 ;;
        esac
        i=$((i+1))
    done
    [ "$has_routing" = 1 ] || return 0
    [ "$has_get" = 1 ] && return 0

    deny "git hook-routing config (core.hooksPath/include.path/includeif) can disable or reroute every pre-commit/pre-push gate (fail-closed): $clause"
}

_pipes_into_shell() {
    local src="$1" rest="" seg word quoted flags
    case "$src" in *'|'*) ;; *) return 1 ;; esac
    local re="^([^\"'\\\\]*)(\\\\.|'[^']*'|\"(\\\\.|[^\"\\\\])*\")(.*)\$"
    # shellcheck disable=SC2016
    case "$src" in *'$('*|*'`'*) re="^([^'\\\\]*)(\\\\.|'[^']*')(.*)\$" ;; esac
    while [[ "$src" =~ $re ]]; do
        quoted="${BASH_REMATCH[2]}"
        rest="$rest${BASH_REMATCH[1]}${quoted//|/_}"
        src="${BASH_REMATCH[${#BASH_REMATCH[@]}-1]}"
    done
    rest="$rest$src"
    rest="${rest//||/;}"
    case "$rest" in *'|'*) ;; *) return 1 ;; esac
    rest="${rest#*|}|"
    while [ -n "$rest" ]; do
        seg="${rest%%|*}"
        rest="${rest#*|}"
        seg="${seg#&}"
        seg="${seg#"${seg%%[![:space:]]*}"}"
        seg="${seg%%[;&\)\`$'\n']*}"
        # shellcheck disable=SC2086 # intentional word split for tokenisation
        set -- $seg
        case "${1:-}" in bash|sh|*/bash|*/sh) shift ;; *) continue ;; esac
        word=""
        flags=""
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --rcfile|--init-file) shift ;;
                --*) ;;
                -*|+*)
                    case "$1" in -*) flags="$flags$1" ;; esac
                    case "$1" in *[oO]) shift ;; esac ;;
                *'>'*|*'<'*) break ;;
                *) word="$1"; break ;;
            esac
            shift || break
        done
        case "$flags" in
            *n*) case "$flags" in *i*) return 0 ;; esac; continue ;;
            *s*) return 0 ;;
        esac
        [ -n "$word" ] || return 0
    done
    return 1
}

MAX_EVAL_SECONDS=8
evaluate_command() {
    local cmd="$1" cwd="$2" tmp clause
    SECONDS=0
    if _pipes_into_shell "$cmd" && _clause_has_enforcement_signal "$cmd"; then
        _deny_inline_eval "$cmd"
    fi
    tmp="$cmd"
    tmp="${tmp//>|/> }"
    tmp="${tmp//>&/> }"
    tmp="${tmp//;/$'\n'}"
    tmp="${tmp//|/$'\n'}"
    tmp="${tmp//&/$'\n'}"
    while IFS= read -r clause || [ -n "$clause" ]; do
        [ -n "$clause" ] || continue
        if [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ]; then
            deny "command evaluation exceeded the fail-closed time budget (${MAX_EVAL_SECONDS}s); denying the remainder outright (fail-closed)"
        fi
        _check_git_hook_routing "$clause"
        # shellcheck disable=SC2086 # intentional word split for tokenisation
        set -- $clause
        [ "$#" -gt 0 ] || continue
        process_clause_for_write "$cwd" "$clause" "$@"
    done <<< "$tmp"
}

if [ "${1:-}" = "check" ]; then
    trap _on_exit EXIT
    _init_paths
    shift
    [ "$#" -gt 0 ] || deny "check mode requires at least one path argument"
    load_policy
    any_deny=0
    for p in "$@"; do
        if classify_target "$p" "$PWD"; then
            printf 'deny\t%s\t%s\n' "$_MATCH_CLASS" "$p"
            any_deny=1
        else
            printf 'allow\t-\t%s\n' "$p"
        fi
    done
    if [ "$any_deny" = 1 ]; then exit 2; fi
    exit 0
fi

if [ "${HIMMEL_LESSON_LOOP:-0}" != "1" ]; then
    exit 0
fi

trap _on_exit EXIT
_init_paths
_require_jq

input="$(cat)"
if ! printf '%s' "$input" | jq -e . >/dev/null 2>&1; then
    deny "malformed JSON payload on stdin (fail-closed)"
fi

tool_name="$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null)"

case "$tool_name" in
    Edit|Write|NotebookEdit|MultiEdit)
        load_policy
        cwd="$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null)"
        [ -n "$cwd" ] || cwd="$PWD"
        fp="$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty' 2>/dev/null)"
        np="$(printf '%s' "$input" | jq -r '.tool_input.notebook_path // empty' 2>/dev/null)"
        for p in "$fp" "$np"; do
            [ -n "$p" ] || continue
            if classify_target "$p" "$cwd"; then
                _deny_enforcement "$p"
            fi
        done
        exit 0
        ;;
    apply_patch)
        load_policy
        cwd="$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null)"
        [ -n "$cwd" ] || cwd="$PWD"
        cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)"
        targets=""
        _ap_prev=""
        while IFS= read -r ap_line || [ -n "$ap_line" ]; do
            ap_line="${ap_line%$'\r'}"
            case "$ap_line" in
                '*** Add File: '*)    targets="${targets}${ap_line#'*** Add File: '}"$'\n'; _ap_prev="" ;;
                '*** Update File: '*) targets="${targets}${ap_line#'*** Update File: '}"$'\n'; _ap_prev="update" ;;
                '*** Delete File: '*) targets="${targets}${ap_line#'*** Delete File: '}"$'\n'; _ap_prev="" ;;
                '*** Move to: '*)
                    [ "$_ap_prev" = "update" ] || \
                        deny "apply_patch Move-to line not immediately preceded by an Update File line (malformed patch text; fail-closed)"
                    targets="${targets}${ap_line#'*** Move to: '}"$'\n'
                    _ap_prev="" ;;
                *) _ap_prev="" ;;
            esac
        done <<< "$cmd"
        [ -n "$(printf '%s' "$targets" | tr -d '[:space:]')" ] || \
            deny "apply_patch command carries no Add/Update/Delete File target (malformed/unparseable patch text; fail-closed)"
        while IFS= read -r p || [ -n "$p" ]; do
            [ -n "$p" ] || continue
            if classify_target "$p" "$cwd"; then
                _deny_enforcement "$p"
            fi
        done <<< "$targets"
        exit 0
        ;;
    Bash)
        load_policy
        cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)"
        [ -n "$cmd" ] || exit 0
        cwd="$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null)"
        [ -n "$cwd" ] || cwd="$PWD"
        evaluate_command "$cmd" "$cwd"
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
