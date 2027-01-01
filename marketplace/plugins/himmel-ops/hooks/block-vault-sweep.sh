#!/usr/bin/env bash
# block-vault-sweep.sh — PreToolUse hook (matcher "Bash|Grep|mcp__.*qmd.*").
set -uo pipefail

[ "${HIMMEL_VAULT_SWEEP_DENY:-0}" = "1" ] || exit 0
[ "${HIMMEL_VAULT_SWEEP_BYPASS:-0}" = "1" ] && exit 0
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-vault-sweep.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
command -v jq >/dev/null 2>&1 || exit 0
input=$(cat 2>/dev/null) || exit 0
[ -n "$input" ] || exit 0

fields=$(printf '%s' "$input" | jq -r '[
    (.session_id // "" | tostring),
    (.tool_name // "" | tostring),
    (.cwd // "" | tostring),
    (.tool_input.path // "" | tostring),
    (.tool_input.pattern // "" | tostring),
    (.tool_input.command // "" | tostring | .[0:4000] | gsub("\n"; "\u0001"))
  ] | join("\u0002")' 2>/dev/null) || exit 0
sid=${fields%%$'\002'*};  fields=${fields#*$'\002'}
tool=${fields%%$'\002'*}; fields=${fields#*$'\002'}
cwd=${fields%%$'\002'*};  fields=${fields#*$'\002'}
gpath=${fields%%$'\002'*}; fields=${fields#*$'\002'}
gpattern=${fields%%$'\002'*}
cmd=${fields#*$'\002'}
cmd=${cmd//$'\001'/$'\n'}
sid=${sid//[!A-Za-z0-9_-]/_}
[ -n "$sid" ] || exit 0

case "$tool" in
    Bash | Grep | mcp__qmd__* | mcp__plugin_qmd_qmd__*) ;;
    *) exit 0 ;;
esac

DIR=${HIMMEL_VAULT_SWEEP_DIR:-${TMPDIR:-/tmp}/himmel-vault-sweep-$(id -u)}
LOG=${HIMMEL_VAULT_SWEEP_LOG:-${HOME:-}/.claude/vault-sweep-deny/log.jsonl}
mkdir -p "$DIR" 2>/dev/null || exit 0
[ -d "$DIR" ] && [ -w "$DIR" ] || exit 0

log_row() {
    local vroot="" r
    for r in "${2:-}" "$cwd"; do
        case "/$r" in
            *"/Documents/luna"*) vroot=luna ;;
            *"/Clippings"*) vroot=clippings ;;
        esac
        [ -n "$vroot" ] && break
    done
    mkdir -p "$(dirname "$LOG")" 2>/dev/null || return 0
    jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg sid "$sid" --arg ev "$1" \
        --arg tool "$tool" --arg root "$vroot" --arg cwd "$cwd" \
        --argjson had "$had_deny" \
        '{ts: $ts, session_id: $sid, event: $ev, tool: $tool, root: $root, cwd: $cwd, had_deny: $had}' \
        >>"$LOG" 2>/dev/null || true
}

lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

ORACLE=$(cd "${BASH_SOURCE[0]%/*}" 2>/dev/null && pwd)/block-agent-native-egress.sh

oracle_rc() {
    local payload rc
    payload=$(jq -cn --arg c "$1" --arg w "higgsfield $2" '{tool_name: "Bash", cwd: $c, tool_input: {command: $w}}' 2>/dev/null) || return 9
    bash "$ORACLE" <<<"$payload" >/dev/null 2>&1
    rc=$?
    return "$rc"
}

salus_marker_walk() {
    local d=$1 parent
    [ -n "$d" ] || return 1
    while :; do
        if [ -e "$d/.salus" ] || [ -e "$d/.salus-profile" ]; then return 0; fi
        parent=${d%/*}
        [ "$parent" = "$d" ] && break
        d=$parent
        [ -n "$d" ] || { [ -e "/.salus" ] || [ -e "/.salus-profile" ]; return; }
    done
    return 1
}

is_salus() {
    local dir canon text="$cmd $gpath $gpattern"
    case "$(lc "$cwd|$cmd|$gpath|$gpattern")" in *salus*) return 0 ;; esac
    [ -f "$ORACLE" ] || return 0
    oracle_rc / "salus"
    [ "$?" = 2 ] || return 0
    for dir in "$cwd" "${CLAUDE_PROJECT_DIR:-}"; do
        [ -n "$dir" ] || continue
        oracle_rc "$dir" "$text" || return 0
        canon=$(cd -P -- "$dir" 2>/dev/null && pwd -P) || canon=""
        salus_marker_walk "$dir" && return 0
        salus_marker_walk "$canon" && return 0
    done
    [ -n "$cwd" ] || return 0
    return 1
}

had_deny=false
[ -e "$DIR/$sid.denied" ] && had_deny=true

is_qmd=0
case "$tool" in
    mcp__qmd__* | mcp__plugin_qmd_qmd__*) is_qmd=1 ;;
    Bash)
        flat=$(printf '%s' "$cmd" | sed -E -e "s/'[^']*qmd-bounded\.sh'/qmd-bounded.sh/g" -e 's/"[^"]*qmd-bounded\.sh"/qmd-bounded.sh/g' -e "s/'[^']*'/Q/g; s/\"([^\"\\\\]|\\\\.)*\"/Q/g" | tr ';|&' '\n')
        while IFS= read -r seg; do
            seg=$(printf '%s' "$seg" | sed -E 's/^[[:space:]]+//; s/^([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)+//; s/^((timeout[[:space:]]+[^[:space:]]+|rtk([[:space:]]+proxy)?|env|command|bash|sh)[[:space:]]+)+//')
            if grep -Eq '^([^[:space:]]*/)?qmd-bounded\.sh([[:space:]]|$)|^qmd[[:space:]]+(-[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+)*(query|search|vsearch|get|multi-get)([[:space:]]|$)' <<<"$seg"; then
                is_qmd=1
                break
            fi
        done <<<"$flat"
        ;;
esac
if [ "$is_qmd" = 1 ]; then
    if [ ! -e "$DIR/$sid.clear" ]; then
        is_salus && exit 0
        : >"$DIR/$sid.clear" 2>/dev/null && log_row qmd_clear ""
    fi
    exit 0
fi
[ -e "$DIR/$sid.clear" ] && exit 0

has_cd=0
[[ "$cmd" =~ (^|[\;\&\|[:space:]])(cd|pushd)[[:space:]] ]] && has_cd=1

is_vault_path() {
    local p="$1"
    # shellcheck disable=SC2016,SC2088  # the literal text ~ and $HOME in a command word
    case "$p" in
        '$HOME'|'$HOME/'*|'${HOME}'|'${HOME}/'*) ;;
        *[\$\`\(\{]*) return 1 ;;
    esac
    # shellcheck disable=SC2016,SC2088
    case "$p" in
        "~"|"~/"*) p="${HOME:-}${p#\~}" ;;
        '$HOME'|'$HOME/'*) p="${HOME:-}${p#\$HOME}" ;;
        '${HOME}'|'${HOME}/'*) p="${HOME:-}${p#\$\{HOME\}}" ;;
        /*) ;;
        *)
            [ -n "$cwd" ] && [ "$has_cd" = 0 ] || return 1
            p="$cwd/$p"
            ;;
    esac
    case "$p" in
        *\** | *\?*) ;;
        *) [[ "${p##*/}" =~ \.[A-Za-z0-9]{1,6}$ ]] && return 1 ;;
    esac
    case "$p" in
        */Documents/luna | */Documents/luna/* | */Clippings | */Clippings/*) return 0 ;;
    esac
    return 1
}

plain_words() { [[ "$1" =~ ^[A-Za-z][A-Za-z\ ]*$ ]]; }

tokenize() {
    local s="$1" cur="" in_tok=0 q="" ch i
    toks=()
    for ((i = 0; i < ${#s}; i++)); do
        ch=${s:i:1}
        if [ -n "$q" ]; then
            if [ "$ch" = "$q" ]; then q=""; else cur+=$ch; fi
        else
            case "$ch" in
                "'" | '"') q=$ch; in_tok=1 ;;
                ' ' | $'\t') if [ "$in_tok" = 1 ]; then toks+=("$cur"); cur=""; in_tok=0; fi ;;
                *) cur+=$ch; in_tok=1 ;;
            esac
        fi
    done
    [ -z "$q" ] || return 1
    if [ "$in_tok" = 1 ]; then toks+=("$cur"); fi
    return 0
}

segment_matches() {
    local seg="$1" first kind="" t skip=0 pattern="" havepat=0 recursive=0 r
    local roots=() redir_op='^[0-9]*[<>]+$'
    seg=$(printf '%s' "$seg" | sed -E 's/^[[:space:]]+//; s/^([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)+//; s/^((timeout[[:space:]]+[^[:space:]]+|rtk([[:space:]]+proxy)?|env|command)[[:space:]]+)+//')
    case "$seg" in *\$\(* | *\`*) return 1 ;; esac
    tokenize "$seg" || return 1
    [ "${#toks[@]}" -ge 3 ] || return 1
    first=${toks[0]}
    case "$first" in
        grep) kind="grep" ;;
        rg) kind=rg; recursive=1 ;;
        *) return 1 ;;
    esac
    for t in "${toks[@]:1}"; do
        if [ "$skip" = 1 ]; then skip=0; continue; fi
        case "$t" in
            [0-9][\<\>]* | [\<\>]* | '&>'*)
                [[ "$t" =~ $redir_op ]] && skip=1
                ;;
            -e | -f | --regexp | --regexp=* | --file | --file=* | -e* | -f*) return 1 ;;
            --recursive | --dereference-recursive) recursive=1 ;;
            -A | -B | -C | -m | -d | --include | --exclude | --exclude-dir | --max-count | --context | --after-context | --before-context | -g | -t | -T | -j | -M | --glob | --iglob | --type | --type-not | --threads | --max-depth | --max-columns | --sort | --sortr) skip=1 ;;
            --color | --colour) [ "$kind" = rg ] && skip=1 ;;
            --*) ;;
            -?*) case "$t" in -*[rR]*) [ "$kind" = grep ] && [[ "$t" =~ ^-[A-Za-z]*[rR][A-Za-z]*$ ]] && recursive=1 ;; esac ;;
            *)
                if [ "$havepat" = 0 ]; then pattern=$t; havepat=1; else roots+=("$t"); fi
                ;;
        esac
    done
    [ "$recursive" = 1 ] && [ "$havepat" = 1 ] || return 1
    plain_words "$pattern" || return 1
    for r in "${roots[@]:-}"; do
        [ -n "$r" ] || continue
        if is_vault_path "$r"; then root=$r; return 0; fi
    done
    return 1
}

root=""
matched=0
case "$tool" in
    Grep)
        if plain_words "$gpattern"; then
            if [ -n "$gpath" ]; then
                is_vault_path "$gpath" && { matched=1; root=$gpath; }
            elif [ -n "$cwd" ] && is_vault_path "$cwd"; then
                matched=1; root=$cwd
            fi
        fi
        ;;
    Bash)
        while IFS= read -r seg; do
            if segment_matches "$seg"; then matched=1; break; fi
        done <<<"$(printf '%s' "$cmd" | tr ';|&' '\n')"
        ;;
esac
[ "$matched" = 1 ] || exit 0

is_salus && exit 0

if [ "$had_deny" = true ]; then
    log_row retry_allowed "$root"
    exit 0
fi

repo=${HIMMEL_REPO:-}
if [ -z "$repo" ] && command -v git >/dev/null 2>&1 && [ -d "$cwd" ]; then
    common=$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
    case "$common" in */.git) repo=${common%/.git} ;; esac
fi
if [ -z "${HIMMEL_REPO:-}" ] && [ ! -f "$repo/scripts/lib/qmd-bounded.sh" ]; then
    repo=${HOME:-}/Documents/github/himmel
fi
case "$repo" in /*) ;; *) exit 0 ;; esac
script="$repo/scripts/lib/qmd-bounded.sh"
[ -f "$script" ] || exit 0
case "$repo" in *[\'\"\$\`\\]*) exit 0 ;; esac
case "$script" in *[!A-Za-z0-9_./+@:-]*) script="'$script'" ;; esac

if ! ( set -C; : >"$DIR/$sid.denied" ) 2>/dev/null; then
    had_deny=true
    [ -e "$DIR/$sid.denied" ] && log_row retry_allowed "$root"
    exit 0
fi
log_row deny "$root"

{
    printf 'vault-sweep POC: the first hand sweep of the notes in a session is refused once.\n\n'
    printf 'Search the notes with qmd, which ranks by meaning and reaches every collection:\n'
    printf '  bash %s query -c luna "<question>"\n\n' "$script"
    printf 'Exactly one retry is allowed: run the same command again and it goes through, and\n'
    printf 'no chief message is needed. An exact ID or marker lookup is still a grep job.\n\n'
    printf 'Bypass: HIMMEL_VAULT_SWEEP_BYPASS=1 in the launching shell (a per-call prefix does not work).\n'
} >&2
exit 2
