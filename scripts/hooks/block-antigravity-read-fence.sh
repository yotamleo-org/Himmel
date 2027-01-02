#!/usr/bin/env bash
set -u

unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE \
    GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX \
    GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE \
    GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG \
    GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

deny() {
    printf 'block-antigravity-read-fence: %s\n' "$1" >&2
    exit 2
}

LOW=""
lower_str() {
    if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
        local LC_ALL=C
        LOW="${1,,}"
        while [ "${LOW%$'\n'}" != "$LOW" ]; do LOW="${LOW%$'\n'}"; done
    else
        LOW="$(printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
    fi
}

CANON=""
canon_path() {
    local p="$1" out=""
    CANON=""
    [ -n "$p" ] || return 1
    if out=$(realpath -m -- "$p" 2>/dev/null) && [ -n "$out" ]; then
        CANON="${out%/}"
        return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        if out=$(python3 -I -c 'import sys,pathlib;print(pathlib.Path(sys.argv[1]).resolve(strict=False).as_posix())' "$p" 2>/dev/null) && [ -n "$out" ]; then
            CANON="${out%/}"
            return 0
        fi
    fi
    return 1
}

is_under_dir() {
    local target="$1" root="$2"
    [ -n "$root" ] || return 1
    case "$target" in
        "$root"|"$root"/*) return 0 ;;
        *) return 1 ;;
    esac
}

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-antigravity-read-fence.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
command -v jq >/dev/null 2>&1 || deny "jq not on PATH — fail closed"

INPUT="$(cat)"
jq -e 'type == "object"' <<<"$INPUT" >/dev/null 2>&1 || deny "malformed hook stdin JSON — fail closed"

case "${BASH_SOURCE[0]}" in */*) SCRIPT_DIR="${BASH_SOURCE[0]%/*}" ;; *) SCRIPT_DIR=. ;; esac
SCRIPT_DIR="$(cd "${SCRIPT_DIR:-/}" && pwd -P)"
CLASSIFY="$SCRIPT_DIR/../guardrails/graphify-classify.sh"

# shellcheck disable=SC2016
META="$(jq -r '
    def s: if . == null then "" elif type == "string" then . else error("type") end;
    [
        ((.tool_name // .toolCall.name) | s),
        (.cwd | s),
        (.artifactDirectoryPath | s),
        ((.tool_input.file_path // .toolCall.args.Path) | s),
        ((.tool_input.command // .toolCall.args.CommandLine) | s),
        ((.tool_input.Uri // .toolCall.args.Uri) | s)
    ] as $v
    | @sh "TOOL_NAME=\($v[0]) AGENT_CWD=\($v[1]) PAYLOAD_ART=\($v[2]) FILE_PATH=\($v[3]) CMD_LINE=\($v[4]) RES_URI=\($v[5])"
' 2>/dev/null <<<"$INPUT")" || deny "malformed tool metadata — fail closed"

TOOL_NAME="" AGENT_CWD="" PAYLOAD_ART="" FILE_PATH="" CMD_LINE="" RES_URI=""
eval "$META"
TOOL_NAME="${TOOL_NAME//$'\r'/}"
AGENT_CWD="${AGENT_CWD//$'\r'/}"
PAYLOAD_ART="${PAYLOAD_ART//$'\r'/}"
FILE_PATH="${FILE_PATH//$'\r'/}"
CMD_LINE="${CMD_LINE//$'\r'/}"
RES_URI="${RES_URI//$'\r'/}"

HOME_REAL=""
if [ -n "${HOME:-}" ]; then
    canon_path "$HOME" || :
    HOME_REAL="$CANON"
fi

T3_HOME_1=""
[ -n "$HOME_REAL" ] && T3_HOME_1="$HOME_REAL/.t3"
T3_HOME_2=""
if [ -n "${T3CODE_HOME:-}" ]; then
    canon_path "$T3CODE_HOME" || :
    T3_HOME_2="$CANON"
fi

TMPDIR_REAL=""
if [ -n "${TMPDIR:-}" ]; then
    canon_path "$TMPDIR" || :
    TMPDIR_REAL="$CANON"
fi

RAW_ART="${HIMMEL_ANTIGRAVITY_ARTIFACT_DIR:-$PAYLOAD_ART}"
ARTIFACT_REAL=""
if [ -n "$RAW_ART" ]; then
    if canon_path "$RAW_ART"; then
        case "$CANON" in
            */userdata/providers/antigravity/*/antigravity-acp/brain/*)
                ARTIFACT_REAL="$CANON"
                ;;
        esac
    fi
fi

OWN_MCP_REAL=""
if [ -n "$ARTIFACT_REAL" ]; then
    _acp="${ARTIFACT_REAL%/brain/*}"
    _conv="${ARTIFACT_REAL#"$_acp/brain/"}"
    _home="${_acp%/antigravity-acp}"
    if [ "$_acp" = "$_home/antigravity-acp" ]; then
        case "$_conv" in
            ''|*/*) ;;
            *)
                for _t3h in "$T3_HOME_1" "$T3_HOME_2"; do
                    [ -n "$_t3h" ] || continue
                    canon_path "$_t3h/userdata/providers/antigravity" || continue
                    _prov="$CANON"
                    [ "${_home%/*}" != "$_prov" ] || OWN_MCP_REAL="$_acp/mcp"
                done
                ;;
        esac
    fi
    unset _acp _conv _home _t3h _prov
fi

OWN_WT_REAL=""
_envart="${HIMMEL_ANTIGRAVITY_ARTIFACT_DIR:-}"
if [ -n "$OWN_MCP_REAL" ] && [ "${_envart%/}" = "$ARTIFACT_REAL" ]; then
    _hex="${OWN_MCP_REAL%/antigravity-acp/mcp}"
    _hex="${_hex##*/}"
    case "$_hex" in
        *[!0-9a-f]*) ;;
        *) [ "${#_hex}" -ne 64 ] || OWN_WT_REAL="${OWN_MCP_REAL%/mcp}/worktrees" ;;
    esac
    unset _hex
fi
unset _envart

is_wt_cid() {
    local re='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    [[ "$1" =~ $re ]]
}

in_own_worktree() {
    local real_lc="$1" raw="${2:-}" own_lc="" cid=""
    [ -n "$OWN_WT_REAL" ] || return 1
    case "$raw/" in */../*) return 1 ;; esac
    lower_str "$OWN_WT_REAL"; own_lc="$LOW"
    case "$real_lc" in
        "$own_lc"/*) ;;
        *) return 1 ;;
    esac
    cid="${real_lc#"$own_lc"/}"
    cid="${cid%%/*}"
    is_wt_cid "$cid"
}

STRIPPED=""
strip_own_worktrees() {
    local rest="$1" out="" pfx="" cid="" nxt="" tok=""
    STRIPPED="$rest"
    [ -n "$OWN_WT_REAL" ] || return 0
    lower_str "$OWN_WT_REAL"; pfx="$LOW/"
    while :; do
        case "$rest" in *"$pfx"*) ;; *) break ;; esac
        out="$out${rest%%"$pfx"*}"
        rest="${rest#*"$pfx"}"
        cid="${rest:0:36}"
        nxt="${rest:36:1}"
        if is_wt_cid "$cid"; then
            tok="${rest:36}"
            tok="${tok%%[[:space:];|&<>()]*}"
            case "$tok/" in
                */../*) ;;
                *)
                    case "$nxt" in
                        ''|/|' '|$'\t'|';'|'|'|'&'|'<'|'>'|'('|')')
                            out="${out}__own_worktree__"
                            rest="${rest:36}"
                            continue
                            ;;
                    esac
                    ;;
            esac
        fi
        out="$out$pfx"
    done
    STRIPPED="$out$rest"
}

deny_own_mcp_symlink() {
    [ -n "$OWN_MCP_REAL" ] || return 0
    local rest="$1" cur="" part="" parent="" inside=0
    while [ -n "$rest" ]; do
        part="${rest%%/*}"
        if [ "$part" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
        case "$part" in ''|.) continue ;; esac
        if [ "$inside" -eq 0 ] && [ "$part" = mcp ]; then
            canon_path "${cur:-/}" || deny "cannot canonicalize an mcp/ parent — fail closed"
            parent="$CANON"
            [ "$parent/mcp" != "$OWN_MCP_REAL" ] || inside=1
        fi
        cur="$cur/$part"
        if [ "$inside" -eq 1 ] && [ -L "$cur" ]; then
            deny "denies a symlink at or below the own mcp/ schema dir ($cur)"
        fi
    done
    return 0
}

is_own_mcp_schema_read() {
    local raw="$1" real="$2" rel=""
    case "$TOOL_NAME" in
        Read|read_file) ;;
        *) return 1 ;;
    esac
    [ -n "$raw" ] && [ -n "$OWN_MCP_REAL" ] || return 1
    case "$raw/" in */../*) return 1 ;; esac
    case "$real" in
        "$OWN_MCP_REAL"/*) rel="${real#"$OWN_MCP_REAL"/}" ;;
        *) return 1 ;;
    esac
    case "$rel" in
        */*/*) return 1 ;;
        ?*/?*.json) ;;
        *) return 1 ;;
    esac
    case "$raw" in
        */mcp/"$rel") ;;
        *) return 1 ;;
    esac
    canon_path "${raw%/mcp/"$rel"}" || :
    [ "$CANON/mcp" = "$OWN_MCP_REAL" ] && [ -f "$real" ]
}

check_forbidden_homes() {
    local real="$1" raw="${2:-}" real_lc=""
    lower_str "$real"; real_lc="$LOW"

    case "$real_lc" in
        *antigravity-oauth-token*)
            deny "denies reading antigravity-oauth-token ($real)"
            ;;
    esac

    if [ -n "$HOME_REAL" ]; then
        local home_lc
        lower_str "$HOME_REAL"; home_lc="$LOW"
        if is_under_dir "$real_lc" "$home_lc/.gemini/config" || [ "$real_lc" = "$home_lc/.gemini/settings.json" ]; then
            deny "denies reading ~/.gemini/config ($real)"
        fi
    fi

    case "$real_lc" in
        */.gemini/config|*/.gemini/config/*|*/.gemini/settings.json)
            deny "denies reading ~/.gemini/config ($real)"
            ;;
    esac

    is_own_mcp_schema_read "$raw" "$real" && return 0

    local art_lc="" t3h t3_lc
    [ -n "$ARTIFACT_REAL" ] && { lower_str "$ARTIFACT_REAL"; art_lc="$LOW"; }
    for t3h in "$T3_HOME_1" "$T3_HOME_2"; do
        [ -n "$t3h" ] || continue
        lower_str "$t3h"; t3_lc="$LOW/userdata/providers/antigravity"
        if is_under_dir "$real_lc" "$t3_lc"; then
            if [ -n "$art_lc" ] && is_under_dir "$real_lc" "$art_lc"; then
                return 0
            fi
            in_own_worktree "$real_lc" "$raw" && return 0
            deny "denies reading T3 Antigravity provider home outside artifactDirectoryPath ($real)"
        fi
    done

    case "$real_lc" in
        */userdata/providers/antigravity|*/userdata/providers/antigravity/*)
            if [ -n "$art_lc" ] && is_under_dir "$real_lc" "$art_lc"; then
                return 0
            fi
            in_own_worktree "$real_lc" "$raw" && return 0
            deny "denies reading T3 Antigravity provider home outside artifactDirectoryPath ($real)"
            ;;
    esac

    return 0
}

check_read_path() {
    local raw="$1" full="$1" real="" real_lc=""
    [ -n "$raw" ] || deny "empty read path — fail closed"
    case "$raw" in
        /*) full="$raw" ;;
        \~/*)
            [ -n "${HOME:-}" ] || deny "cannot expand '~' without HOME — fail closed"
            full="$HOME/${raw#\~/}"
            ;;
        *)
            [ -n "$AGENT_CWD" ] || deny "relative path '$raw' with empty cwd — fail closed"
            full="$AGENT_CWD/$raw"
            ;;
    esac
    canon_path "$full" || deny "cannot canonicalize path '$raw' — fail closed"
    real="$CANON"

    deny_own_mcp_symlink "$full"
    check_forbidden_homes "$real" "$full"

    lower_str "$real"; real_lc="$LOW"
    if is_under_dir "$real_lc" "/tmp" || is_under_dir "$real_lc" "/private/tmp"; then
        return 0
    fi
    if [ -n "$TMPDIR_REAL" ] && { lower_str "$TMPDIR_REAL"; is_under_dir "$real_lc" "$LOW"; }; then
        return 0
    fi
    local t3h
    for t3h in "$T3_HOME_1" "$T3_HOME_2"; do
        [ -n "$t3h" ] || continue
        lower_str "$t3h"
        if is_under_dir "$real_lc" "$LOW/userdata/antigravity-tmp"; then
            return 0
        fi
    done
    if [ -n "$ARTIFACT_REAL" ] && { lower_str "$ARTIFACT_REAL"; is_under_dir "$real_lc" "$LOW"; }; then
        return 0
    fi
    in_own_worktree "$real_lc" "$full" && return 0

    [ -f "$CLASSIFY" ] || deny "graphify-classify.sh missing at $CLASSIFY — fail closed"
    local cls="" crc=0
    cls="$(bash "$CLASSIFY" "$real" 2>/dev/null)" || crc=$? # swallow-ok: crc checked immediately below
    if [ "$crc" -ne 0 ]; then
        deny "graphify-classify failed (rc=$crc) for $real — fail closed"
    fi
    case "$cls" in
        ""|himmel-code|handover-state|luna-personal|luna-clippings|salus)
            return 0
            ;;
        *)
            deny "corpus '$cls' is not allowlisted for Antigravity reads ($real)"
            ;;
    esac
}

TOK_FULL=""
expand_cmd_token() {
    local tk="$1" base="$2"
    case "$tk" in
        \~) TOK_FULL="${HOME:-}" ;;
        \~/*) TOK_FULL="${HOME:-}/${tk#\~/}" ;;
        \$HOME|\$\{HOME\}) TOK_FULL="${HOME:-}" ;;
        \$HOME/*) TOK_FULL="${HOME:-}/${tk#\$HOME/}" ;;
        \$\{HOME\}/*) TOK_FULL="${HOME:-}/${tk#\$\{HOME\}/}" ;;
        /*) TOK_FULL="$tk" ;;
        *) TOK_FULL="$base/$tk" ;;
    esac
}

check_own_worktree_cmd_tokens() {
    local cwd_real="$1" toks="" tk="" real="" b="" known="" want_dir=0 i=0 n=0
    local -a bases=()
    lower_str "$cwd_real"
    in_own_worktree "$LOW" "" || return 0
    bases[0]="$cwd_real"
    local scan="" dir_re="" unsafe_re=""
    scan="${CMD_LINE//[\"\'\\]/}"
    dir_re='(^|[^[:alnum:]_.-])((cd|pushd|chdir|--directory|--chdir|--work-tree|--cwd)([^[:alnum:]_.-]|$)|-C)'
    unsafe_re=$'[^[:alnum:]_./~=:,+@% \t\n;&|<>()-]|~[+-]'
    if [[ "$scan" =~ $dir_re ]] && [[ "$CMD_LINE" =~ $unsafe_re ]]; then
        deny "a directory change with quoting, space, glob, escape or expansion from an own worktree cannot be resolved — fail closed"
    fi
    toks="${CMD_LINE//[;&|<>=()]/ }"
    toks="${toks//\`/ }"
    set -f
    for tk in $toks; do
        tk="${tk//[\"\']/}"
        [ -n "$tk" ] || continue
        case "$tk" in
            -C?*) tk="${tk#-C}"; want_dir=1 ;;
        esac
        if [ "$want_dir" -eq 1 ]; then
            case "$tk" in
                --|-P|-L|-e|-@) continue ;;
            esac
            want_dir=0
            n="${#bases[@]}"
            [ "$tk" != "-" ] || { set +f; deny "cd - from an own worktree has no known target — fail closed"; }
            i=0
            while [ "$i" -lt "$n" ]; do
                expand_cmd_token "$tk" "${bases[$i]}"
                case "$TOK_FULL" in
                    *\$*) set +f; deny "cannot resolve the directory change '$tk' from an own worktree — fail closed" ;;
                esac
                if ! canon_path "$TOK_FULL"; then
                    set +f
                    deny "cannot canonicalize a directory change '$tk' — fail closed"
                fi
                real="$CANON"
                known=0
                for b in "${bases[@]}"; do
                    [ "$b" = "$real" ] && known=1
                done
                if [ "$known" -eq 0 ]; then
                    [ "${#bases[@]}" -lt 32 ] || { set +f; deny "too many directory changes from an own worktree — fail closed"; }
                    bases[${#bases[@]}]="$real"
                fi
                i=$((i + 1))
            done
        fi
        case "$tk" in
            cd|pushd|chdir)
                want_dir=1
                known=0
                for b in "${bases[@]}"; do
                    [ "$b" = "${HOME:-}" ] && known=1
                done
                [ "$known" -eq 1 ] || [ -z "${HOME:-}" ] || bases[${#bases[@]}]="${HOME}"
                ;;
            -C|--directory|--chdir|--work-tree|--cwd) want_dir=1 ;;
        esac
        for b in "${bases[@]}"; do
            expand_cmd_token "$tk" "$b"
            if ! canon_path "$TOK_FULL"; then
                set +f
                deny "cannot canonicalize a command token '$tk' — fail closed"
            fi
            real="$CANON"
            check_forbidden_homes "$real" "$TOK_FULL"
        done
    done
    set +f
    return 0
}

NORM_TEXT=""
normalize_cmd_paths() {
    local s="$1" prev="" guard=0
    local dotdot_mid='([^/[:space:];|&<>()=.][^/[:space:];|&<>()=]*|\.[^./[:space:];|&<>()=][^/[:space:];|&<>()=]*|\.\.[^/[:space:];|&<>()=]+)/\.\./'
    local dotdot_end='([^/[:space:];|&<>()=.][^/[:space:];|&<>()=]*|\.[^./[:space:];|&<>()=][^/[:space:];|&<>()=]*|\.\.[^/[:space:];|&<>()=]+)/\.\.([[:space:];|&<>()]|$)'
    while [ "$guard" -lt 32 ]; do
        prev="$s"
        while [[ "$s" == *"//"* ]]; do
            s=${s//\/\//\/}
        done
        while [[ "$s" == *"/./"* ]]; do
            s=${s//\/.\//\/}
        done
        if [[ "$s" =~ $dotdot_mid ]]; then
            s="${s/"${BASH_REMATCH[0]}"/}"
        elif [[ "$s" =~ $dotdot_end ]]; then
            s=${s/"${BASH_REMATCH[0]}"/"${BASH_REMATCH[2]}"}
        fi
        [ "$s" = "$prev" ] && break
        guard=$((guard + 1))
    done
    if [ "$guard" -ge 32 ]; then
        deny "excessive path normalization depth — fail closed"
    fi
    NORM_TEXT="$s"
}

check_read_text_one() {
    local text="$1"
    local cd_gemini_re='(^|[[:space:];|&])cd[[:space:]]+[^;|&]*\.gemini([/[:space:];|&]|$)'
    if [[ "$text" =~ $cd_gemini_re ]]; then
        deny "denies accessing ~/.gemini/config"
    fi

    case "$text" in
        *antigravity-oauth-token*)
            deny "denies accessing antigravity-oauth-token"
            ;;
        *.gemini/config*|*.gemini/settings.json*)
            deny "denies accessing ~/.gemini/config"
            ;;
        *providers/antigravity*)
            if [ -n "$ARTIFACT_REAL" ]; then
                local art_lc art_dir rest sep
                lower_str "$ARTIFACT_REAL"; art_lc="$LOW"
                art_dir="$art_lc/"
                rest="${text//"$art_dir"/__artifact_dir__/}"
                for sep in ' ' $'\t' ';' '|' '&' '<' '>' '(' ')'; do
                    rest="${rest//"$art_lc$sep"/__artifact_dir__$sep}"
                done
                case "$rest" in
                    *"$art_lc") rest="${rest%"$art_lc"}__artifact_dir__" ;;
                esac
                strip_own_worktrees "$rest"
                rest="$STRIPPED"
                case "$rest" in
                    *providers/antigravity*)
                        deny "denies accessing T3 Antigravity provider home outside artifactDirectoryPath"
                        ;;
                esac
            else
                deny "denies accessing T3 Antigravity provider home outside artifactDirectoryPath"
            fi
            ;;
    esac
    return 0
}

check_read_text() {
    local raw_text="$1" stripped="" lc=""
    stripped="${raw_text//[\"\'\\]/}"
    lower_str "$stripped"; lc="$LOW"
    check_read_text_one "$lc"
    normalize_cmd_paths "$lc"
    if [ "$NORM_TEXT" != "$lc" ]; then
        check_read_text_one "$NORM_TEXT"
    fi
    return 0
}

case "$TOOL_NAME" in
    Read|read_file)
        check_read_path "$FILE_PATH"
        exit 0
        ;;
    Bash|run_command)
        if [ -n "$AGENT_CWD" ]; then
            canon_path "$AGENT_CWD" || deny "cannot resolve the command's working folder — fail closed"
            _cwd_real="$CANON"
            check_forbidden_homes "$_cwd_real"
            check_own_worktree_cmd_tokens "$_cwd_real"
            unset _cwd_real
        fi
        check_read_text "$CMD_LINE"
        exit 0
        ;;
    list_resources|read_resource)
        if [ -n "$RES_URI" ]; then
            case "$RES_URI" in
                file://*)
                    check_read_path "${RES_URI#file://}"
                    ;;
                /*|\~/*)
                    check_read_path "$RES_URI"
                    ;;
                *)
                    check_read_text "$RES_URI"
                    ;;
            esac
        fi
        if ! RAW_ARGS="$(jq -c '.tool_input // .toolCall.args // {}' <<<"$INPUT")"; then
            deny "malformed resource args — fail closed"
        fi
        check_read_text "$RAW_ARGS"
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
