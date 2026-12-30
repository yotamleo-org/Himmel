#!/usr/bin/env bash
# block-himmel-config-writes.sh - PreToolUse hook (matchers "Bash" and
# "Edit|Write|MultiEdit|NotebookEdit"). A SPEED BUMP, not a fence.
#
# WHY: graphify.salus_ollama_cloud_ok in ~/.himmel/config.json is the persisted
# opt-in that lets the graphify fence send salus (PHI) corpora to ollama-cloud.
# The matrix reads it from a plain file, so an agent that can
# write the file can grant itself an egress it was never given. Granting that
# opt-in is an OPERATOR call; this hook makes the tool-driven routes cost a
# denial. There is deliberately NO env bypass - a bypass an agent can request is
# the thing this hook exists to remove.
#
# DENIES
#   Bash - the command text names the config file (`.himmel` and `config.json`
#     both present, in any quoting/spelling that keeps the two literals) unless
#     it passes a STRUCTURAL ALLOW-LIST: every
#     character in [A-Za-z0-9 _./~:=,@+-], first word one of cat jq grep head
#     tail wc stat ls diff sha256sum (not less: +v opens an editor), and no
#     option in an output position (-o/-O, --output*, +command arguments,
#     jq --arg*/--rawfile/--slurpfile).
#     So `cat cfg`, `jq .graphify cfg`, `grep -i x cfg`, `wc -c cfg` allow;
#     anything with a quote, redirect, pipe, ;, &, $, backtick, brace, paren,
#     glob or backslash denies. That OVER-DENIES on purpose: `jq '.a | keys'
#     cfg` (quotes), `cat cfg 2>/dev/null` (redirect), `grep x cfg | head`,
#     a CRLF-terminated read and a trailing `# comment` are all denied; the
#     deny message points at the quote-free reads and the Read tool.
#     Two more Bash rules run first. A path operand spelled through a symlinked
#     directory (a Mac's /tmp is /private/tmp) is also judged by where it
#     resolves, so it names a guarded file when its physical form does. A cp,
#     rsync, mv, install or tar -x into (last operand, -t or -C DIR) a config
#     directory (~/.himmel, a repo's, the station's or its profiles), or merging
#     a folder that carries .himmel into home, denies: it names no file.
#   Edit|Write|MultiEdit|NotebookEdit - file_path / notebook_path whose literal
#     name is `.himmel/config.json`, or which resolves (`readlink -m`: `..`
#     segments, symlinked components) to $HOME/.himmel/config.json. The path is
#     checked twice, as given and with `..` folded away textually (the file
#     tools normalise lexically, so `.himmel/L/../config.json` writes the
#     config even when L is a symlink elsewhere), and on Darwin every
#     comparison is case-insensitive (APFS).
#   apply_patch (Codex's only edit tool) - WHOLE-PATCH rule: any patch
#     whose text anywhere contains `.himmel` and a config name (`config.json`,
#     `config.j*`, `config.*`, `conf*`) denies, whatever the headers,
#     whitespace or encoding (a patch that merely mentions the path in its
#     content denies too), with ONE exception: a canonical Add-File-only
#     patch (exact Begin/End markers, a lone string `command` field, plain
#     `[A-Za-z0-9_./-]` target headers whose case-folded text names no guarded
#     file, every body line `+`-prefixed, a string absolute `.cwd` whenever a
#     target is relative) may mention a guarded name in its `+` BODY, since a
#     body line cannot name a target. Any other shape keeps the whole-patch
#     rule. ADDITIONALLY a `*** Add File:` / `Update File:` /
#     `Delete File:` / `Move to:` header path (relative ones joined with the
#     payload `.cwd`) that resolves to the config via `readlink -m` denies
#     (a symlinked directory that never names `.himmel`).
# ALSO GUARDS <repo>/.himmel/project.conf, the per-project override that
# can tighten a repo's gate policy (scripts/lib/load-dotenv.sh):
# a worker must not change its own repo's settings. The same Bash, file-tool and
# apply_patch rules apply with `project.conf` (or `project.c*`, `project.*`,
# `proj*`) as the name; a file-tool or patch path is refused when it is named,
# or resolves to, any `.himmel/project.conf`, in any repo or worktree.
# ALSO GUARDS station himmel.conf, himmel.conf.local and profiles/*.conf,
# including HIMMEL_CONFIG_DIR and the resolved himmel.conf link target's sibling
# profiles directory. File-tool, patch and Bash paths resolve symlink aliases; a
# path built by expansion stays past the Bash ceiling. No config values are read here.
# ALSO GUARDS ~/.himmel/outside-pr-approvals.jsonl and outside-contributors.json,
# the no-checkout outside-PR review allowlist and approvals, on the
# same Bash, file-tool and apply_patch routes as project.conf. Approvals come from
# the operator's Telegram approve reply and the allowlist is operator-edited, so a
# worker that writes either file could approve its own review.
#
# When the hook cannot parse a payload, it checks the raw text against its own
# text rules. Unrelated calls still pass.
#
# Hook I/O: JSON on stdin; exit 0 = allow, exit 2 = block (stderr shown).
# Platform guard: bash 3.2-safe (no mapfile, no associative arrays).
set -uo pipefail
# shellcheck disable=SC2154 # rc is assigned inside the trap string
trap 'rc=$?; if [ "$rc" != 0 ] && [ "$rc" != 2 ]; then exit 2; fi' EXIT

ATTEMPT="" ATTEMPT_FILE="" SESSION="" REMEDY="" RAW_REASON="" RAW_FRAGMENT=0
RAW_WORD_THRESHOLD=512
RAW_BLOCK_BYTES=128
deny() {
    if [ -n "$RAW_REASON" ]; then
        set -- "$RAW_REASON and the payload names a guarded file or command (fail-closed)"
    fi
    if [ -n "$ATTEMPT" ]; then
        { CLAUDE_SESSION_ID="$SESSION" bash "${BASH_SOURCE[0]%/*}/../lib/config-audit.sh" denied "$ATTEMPT_FILE" "denied-$ATTEMPT" \
            --script block-himmel-config-writes.sh --pid "$PPID"; } >/dev/null 2>&1 || true
    fi
    {
        echo "block-himmel-config-writes: refusing - $1."
        echo
        if [ -n "$REMEDY" ]; then
            printf '%s\n' "$REMEDY"
        else
            echo "    ~/.himmel/config.json carries graphify.salus_ollama_cloud_ok, the persisted"
            echo "    opt-in that lets salus (PHI) corpora reach ollama-cloud, and a repo's"
            echo "    .himmel/project.conf sets that repo's settings and gate policy, so"
            echo "    changing them is operator-only. himmel.conf, himmel.conf.local and"
            echo "    station profiles also choose credential destinations (JIRA_BASE_URL)."
            echo "    Only the operator edits state/lane-policy.json at their own prompt."
            echo "    The API role map (state/api-credit/roles.json) picks which paid account"
            echo "    serves a role; the operator maps roles in the config UI or with"
            echo "    node scripts/lib/api-roles.mjs write at their own prompt."
            echo "    Remedy: use himmelctl config set for its supported settings, or ask"
            echo "    the operator to edit the file at their own prompt. Plain reads and"
            echo "    the Read tool stay allowed. There is no env bypass."
        fi
        [ -z "$RAW_REASON" ] || echo "    The guard could read this call only as text. Install jq, or send the call in its usual form."
    } >&2
    exit 2
}

input=$(cat) && [ -n "$input" ] || deny "the payload could not be read (fail-closed)"
# shellcheck source=lib/resolve-path.sh
{ [ -r "${BASH_SOURCE[0]%/*}/lib/resolve-path.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/resolve-path.sh"; } 2>/dev/null \
    || deny "the portable path resolver (lib/resolve-path.sh) is missing (fail-closed)"
STATION_DIR="${HIMMEL_CONFIG_DIR:-${HOME:-/nonexistent}/.himmel}"
STATION_CONF=$(hook_resolve_m "$STATION_DIR/himmel.conf") || deny "station config path could not be resolved (fail-closed)"
STATION_LOCAL=$(hook_resolve_m "$STATION_DIR/himmel.conf.local") || deny "station local path could not be resolved (fail-closed)"
STATION_PROFILES=$(hook_resolve_m "${STATION_CONF%/*}/profiles") || deny "station profile directory could not be resolved (fail-closed)"
STATION_DIR_R=$(hook_resolve_m "$STATION_DIR") || deny "station directory could not be resolved (fail-closed)"
PHASE_DIR_R=$(hook_resolve_m "${HOME:-/nonexistent}/.himmel/phase") || deny "phase directory could not be resolved (fail-closed)"

POLICY_HOME=$(unset HOME; printf '%s' ~)
case "$POLICY_HOME" in /*) ;; *) deny "cannot determine the lane policy home (fail-closed)" ;; esac
ACCOUNT_POLICY=$(hook_resolve_m "$POLICY_HOME/.himmel/state/lane-policy.json") || deny "cannot resolve the account lane policy (fail-closed)"
POLICY_RAW="${HIMMEL_LANE_POLICY_PATH:-${HOME:-/nonexistent}/.himmel/state/lane-policy.json}"
POLICY_CFG=$(hook_resolve_m "$POLICY_RAW") || deny "the lane policy path could not be resolved (fail-closed)"
ROLES_RAW="" ROLES_CFG=""
if [ -n "${HIMMEL_API_CREDIT_CONFIG:-}" ]; then
    case "$HIMMEL_API_CREDIT_CONFIG" in */*) ROLES_RAW="${HIMMEL_API_CREDIT_CONFIG%/*}/roles.json" ;; *) ROLES_RAW="roles.json" ;; esac
    ROLES_CFG=$(hook_resolve_m "$ROLES_RAW") || deny "the API role map path could not be resolved (fail-closed)"
fi
DARWIN=0
case "${OSTYPE:-}" in darwin*) DARWIN=1 ;; esac
if [ -e /System/Library/CoreServices/SystemVersion.plist ]; then DARWIN=1; fi
if [ "${HIMMEL_GUARD_FORCE_DARWIN:-}" = 1 ]; then DARWIN=1; fi
FOLDED="" FOLD_SOURCE=""
fold_to() {
    if [ -n "$RAW_REASON" ] && [ "$1" = "$FOLD_SOURCE" ]; then return 0; fi
    FOLD_SOURCE="$1"
    FOLDED="$1"
    [ "$DARWIN" = 1 ] || return 0
    if [ -n "$RAW_REASON" ] && [ "${#1}" -gt "$RAW_WORD_THRESHOLD" ]; then
        FOLDED=$(raw_chunks fold "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]') || deny "the path could not be folded (fail-closed)"
        FOLDED="${FOLDED%.}"
        return 0
    fi
    fold_unicode
    local pair u l
    for pair in Aa Bb Cc Dd Ee Ff Gg Hh Ii Jj Kk Ll Mm Nn Oo Pp Qq Rr Ss Tt Uu Vv Ww Xx Yy Zz; do
        u="${pair%?}"; l="${pair#?}"
        case "$FOLDED" in *"$u"*) FOLDED="${FOLDED//$u/$l}" ;; esac
    done
    return 0
}

fold_unicode() {
    local pair u l
    for pair in $'\xc3\x9f=ss' $'\xe1\xba\x9e=ss' $'\xc5\xbf=s' $'\xe2\x84\xaa=k' $'\xef\xac\x80=ff' $'\xef\xac\x81=fi' $'\xef\xac\x82=fl' $'\xef\xac\x83=ffi' $'\xef\xac\x84=ffl' $'\xef\xac\x85=st' $'\xef\xac\x86=st'; do
        u="${pair%=*}"; l="${pair#*=}"
        case "$FOLDED" in *"$u"*) FOLDED="${FOLDED//$u/$l}" ;; esac
    done
    return 0
}
fold_to "$STATION_DIR"; F_STATION_DIR="$FOLDED"
fold_to "$STATION_CONF"; F_STATION_CONF="$FOLDED"
fold_to "$STATION_LOCAL"; F_STATION_LOCAL="$FOLDED"
fold_to "$STATION_PROFILES"; F_STATION_PROFILES="$FOLDED"
fold_to "$STATION_DIR_R"; F_STATION_DIR_R="$FOLDED"
fold_to "$ACCOUNT_POLICY"; F_ACCOUNT_POLICY="$FOLDED"
fold_to "$POLICY_CFG"; F_POLICY_CFG="$FOLDED"
fold_to "$ROLES_CFG"; F_ROLES_CFG="$FOLDED"
fold_to "$PHASE_DIR_R"; F_PHASE_DIR_R="$FOLDED"

lexnorm() {
    local rest="$1" comp abs=0 out=""
    case "$rest" in /*) abs=1 ;; esac
    while [ -n "$rest" ]; do
        comp="${rest%%/*}"
        case "$rest" in */*) rest="${rest#*/}" ;; *) rest="" ;; esac
        case "$comp" in
            ""|.) ;;
            ..)
                case "$out" in
                    "") [ "$abs" = 1 ] || out=".." ;;
                    ..|*/..) out="$out/.." ;;
                    */*) out="${out%/*}" ;;
                    *) out="" ;;
                esac ;;
            *) out="${out:+$out/}$comp" ;;
        esac
    done
    if [ "$abs" = 1 ]; then LEXNORM="/$out"; else LEXNORM="${out:-.}"; fi
    return 0
}

roles_path() {
    fold_to "$1"
    case "$FOLDED" in
        */.himmel/state/api-credit/roles.json|.himmel/state/api-credit/roles.json) return 0 ;;
    esac
    [ -n "$ROLES_CFG" ] && [ "$FOLDED" = "$F_ROLES_CFG" ] && return 0
    return 1
}

station_path() {
    fold_to "$1"
    case "$FOLDED" in
        */.himmel/state/lane-policy.json|.himmel/state/lane-policy.json|"$F_POLICY_CFG"|"$F_ACCOUNT_POLICY") return 0 ;;
        */.himmel/himmel.conf|.himmel/himmel.conf|*/.himmel/himmel.conf.local|.himmel/himmel.conf.local|*/.himmel/profiles/*.conf|.himmel/profiles/*.conf) return 0 ;;
        "$F_STATION_DIR/himmel.conf"|"$F_STATION_DIR/himmel.conf.local"|"$F_STATION_DIR"/profiles/*.conf|"$F_STATION_DIR_R"/himmel.conf|"$F_STATION_DIR_R"/himmel.conf.local|"$F_STATION_DIR_R"/profiles/*.conf|"$F_STATION_CONF"|"$F_STATION_LOCAL"|"$F_STATION_PROFILES"/*.conf) return 0 ;;
    esac
    return 1
}

names_guarded_file() {
    local text="$1"
    case "$text" in
        *.himmel*)
            case "$text" in
                *config.json*|*config.j\**|*config.\**|*conf\**|*project.conf*|*project.c\**|*project.\**|*proj\**|*himmel.conf*|*profiles/*.conf*|*outside-pr-approvals.jsonl*|*outside-contributors.json*|*outside-\**|*outside-pr-approvals.\**|*outside-contributors.\**|*api-credit/roles*|*lane-policy*) return 0 ;;
            esac ;;
    esac
    case "$text" in *"$ACCOUNT_POLICY"*|*"$POLICY_CFG"*|*"$POLICY_RAW"*) return 0 ;; esac
    if [ -n "$ROLES_CFG" ]; then
        case "$text" in *"$ROLES_CFG"*|*"$ROLES_RAW"*) return 0 ;; esac
    fi
    case "$text" in
        *"$STATION_DIR/himmel.conf"*|*"$STATION_DIR/profiles/"*|*"$STATION_CONF"*|*"$STATION_LOCAL"*|*"$STATION_PROFILES/"*) return 0 ;;
    esac
    return 1
}

glob_matches() {
    local p="$1" got=1
    case "$p" in *'{'*,*'}'*) p="${p//\{/@(}"; p="${p//,/|}"; p="${p//\}/)}" ;; esac
    shopt -s extglob
    # shellcheck disable=SC2053 # The first argument is intentionally a glob.
    [[ "$2" == $p ]] && got=0
    shopt -u extglob
    return "$got"
}
glob_is_phase() {
    case "$1" in *'*'*|*'?'*|*'['*|*'{'*) glob_matches "$1" phase ;; *) return 1 ;; esac
}
names_phase() {
    local rest="$1" part name re='\.himmel/([^/[:space:]]*[*?[{][^/[:space:]]*)/([^/[:space:];&|<>()`]*)'
    case "$rest" in *.himmel/phase|*.himmel/phase[!a-zA-Z0-9_-]*) return 0 ;; esac
    while [[ "$rest" =~ $re ]]; do
        part="${BASH_REMATCH[1]}" name="${BASH_REMATCH[2]}"
        rest="${rest#*"${BASH_REMATCH[0]}"}"
        glob_is_phase "$part" || continue
        case "$part" in
            *[!*?]*) if [[ -n "$name" || "$rest" == [![:space:]]* ]]; then return 0; fi ;;
            *)
                name="${name%%[\"\']*}"
                [[ "$rest" != /* ]] || continue
                if glob_matches "$name" himmel || glob_matches "$name" placed || glob_matches "$name" live; then return 0; fi ;;
        esac
    done
    return 1
}
phase_by_parts() {
    local t w before re1 re2 IFS=$' \t\n' re3='(^|[;&|[:space:]])cd([[:space:]]+-[^;&|[:space:]]*)*[[:space:]]+[^;&|[:space:]]*\.himmel/*([;&|[:space:]]|$)'
    local removes='(^|[^a-z0-9_.-])(rm|mv|unlink)([[:space:]]|$)'
    before='([^a-z0-9_./|-]|([^l]|[^e]l|[^m]el|[^m]mel|[^i]mmel|[^h]immel|[^/]himmel)/)'
    re1='^.*\.himmel(/|.*'"$before"')phase([^a-z0-9_-]|$)'
    re2='(^|^.*'"$before"')phase[^a-z0-9_-].*\.himmel/*([^a-z0-9_/-]|$)'
    for t in "$cfg_text" "$lc"; do
        case "$t" in *.himmel*) ;; *) continue ;; esac
        [[ "$t" =~ $re1 || "$t" =~ $re2 ]] && return 0
        set -f
        IFS=$' \t\n;&|<>()'
        for w in $t; do
            case "$w" in *.himmel/*) w="${w##*.himmel/}"; w="${w%/}"
                case "$w" in */*) ;; *[a-z]*) if glob_is_phase "$w"; then set +f; return 0; fi ;; esac ;;
            esac
        done
        IFS=$' \t\n'
        set +f
        [[ "$t" =~ $re3 ]] || continue
        set -f
        for w in ${t#*.himmel}; do
            w="${w#./}"; w="${w%%[/;&|)]*}"
            case "$w" in *[!*?]*) ;; *) [[ "$lc" =~ $removes ]] || continue ;; esac
            if glob_is_phase "$w"; then set +f; return 0; fi
        done
        set +f
    done
    return 1
}
phase_above_glob() {
    local w part prev IFS=$' \t\n' re='\.[^/[:space:]]*[*?[{][^/[:space:]]*/'
    [[ "$1" =~ $re ]] || return 1
    set -f
    IFS=$' \t\n;&|<>()='
    for w in $1; do
        case "$w" in [~./\$]*) ;; *) continue ;; esac
        prev=""
        IFS=/
        for part in $w; do
            case "$prev" in
                .*'*'*|.*'?'*|.*'['*|.*'{'*)
                    if glob_matches "$prev" .himmel; then
                        case "$part" in *[phase]*|*[*?]*) if glob_matches "$part" phase; then set +f; return 0; fi ;; esac
                    fi ;;
            esac
            prev="$part"
        done
        IFS=$' \t\n'
    done
    set +f
    return 1
}
phase_reads_only() {
    local t u seg nl=$'\n' literal='<<|(^|[[:space:];&|()<>])#'
    case "$1" in *'`'*|*\$\(*|*\<\(*|*\\*) return 1 ;; esac
    case "$1" in *\'*|*\"*) if [[ "$1" =~ $literal ]]; then return 1; fi ;; esac
    t=$(printf '%s' "$1" | tr '\n' ';' | sed -E -e "s/'[^']*'|\"[^\"]*\"/q/g" -e 's@[0-9]*>&[0-9]@@g' -e 's@[0-9&]*> */dev/null@@g' -e "s/[;&|]/\\$nl/g") || return 1
    u=$(printf '%s' "$1" | tr -d "\"'") || return 1
    case "$u" in *--output*|*-delete*|*-exec*|*-ok*|*-fprint*|*-fls*) return 1 ;; esac
    case "$t" in *'>'*) return 1 ;; esac
    set -f
    while IFS= read -r seg; do
        # shellcheck disable=SC2086 # intentional word split, globbing off via set -f
        set -- $seg
        while [[ "${1:-}" == *=* ]]; do shift; done
        case "${1:-}" in
            ""|cat|jq|grep|head|tail|wc|stat|ls|diff|sha256sum|cd|echo|du|file|find|cut|tr|readlink|realpath|test|'[') ;;
            *) set +f; return 1 ;;
        esac
    done <<EOF
$t
EOF
    set +f
    return 0
}
deny_phase() {
    REMEDY="$PHASE_SAYS"
    deny "$1"
}
PHASE_SAYS="    ~/.himmel/phase holds the program hooks ask. Only the operator places or removes
    it, with scripts/himmel/phase-program.sh in their own terminal. Plain reads
    and the Read tool stay allowed. There is no env bypass. Text that only
    mentions the folder or its program is written with the Write tool."
phase_path() {
    fold_to "$1"
    case "$FOLDED" in */.himmel/phase|*/.himmel/phase/*|.himmel/phase|.himmel/phase/*|"$F_PHASE_DIR_R"|"$F_PHASE_DIR_R"/*) return 0 ;; esac
    return 1
}

CFG_REAL="${HOME:-/nonexistent}/.himmel/config.json"

PASSWD_CFG="" PASSWD_DONE=0
passwd_cfg_lookup() {
    [ "$PASSWD_DONE" = 0 ] || return 0
    PASSWD_DONE=1
    local raw
    raw=$(node "${BASH_SOURCE[0]%/*}/../lib/policy-home.cjs" path 2>/dev/null) || raw="" # swallow-ok: an empty result leaves the $HOME comparison, which already ran
    [ -n "$raw" ] || return 0
    raw=$(hook_resolve_m "$raw" 2>/dev/null) || return 0 # swallow-ok: as above; the textual .himmel/config.json rules still deny
    fold_to "$raw"; PASSWD_CFG="$FOLDED"
}
is_passwd_cfg() {
    case "$1" in */.himmel/config.json) ;; *) return 1 ;; esac
    passwd_cfg_lookup
    [ -n "$PASSWD_CFG" ] && [ "$1" = "$PASSWD_CFG" ]
}
deny_passwd_cfg() {
    ATTEMPT=edit ATTEMPT_FILE="$PASSWD_CFG"
    SESSION=$(printf '%s' "$input" | jq -r '.session_id // ""' 2>/dev/null) || SESSION="" # swallow-ok: audit-row metadata; the deny never reads it
    deny "$1"
}

operand_clean() {
    local w="$1" re='^[0-9]*[<>(]+(.*)$'
    if [ -n "$RAW_REASON" ] && [ "${#w}" -gt "$RAW_WORD_THRESHOLD" ]; then
        w=$(printf '%s' "$w" | tr -d "\"'") || deny "the operand could not be read (fail-closed)"
    else
        w="${w//[\"\']/}"
    fi
    if [[ "$w" =~ $re ]]; then w="${BASH_REMATCH[1]}"; fi
    case "$w" in --target-directory=*) w="${w#--target-directory=}" ;; esac
    case "$w" in *[';&|)']*) w="${w%%[;&|)]*}" ;; esac
    case "$w" in
        \~) w="$HOME" ;;
        \~/*) w="$HOME/${w#\~/}" ;;
    esac
    w="${w/#\$\{HOME\}/$HOME}"
    w="${w/#\$HOME/$HOME}"
    OPERAND="$w"
}

resolve_raw_operand() {
    local LC_ALL=C IFS=/ path="$1" mode="$2" dir="" comp pos=0 n=0
    local -a tail
    tail=()
    case "$path" in /*) ;; *) path="$PWD/$path" ;; esac
    path="${path#/}"
    set -f
    for comp in $path; do
        pos=$((pos + ${#comp} + 1))
        case "$comp" in
            ""|.) continue ;;
            ..)
                if [ "$n" -gt 0 ]; then
                    n=$((n - 1))
                    unset 'tail[n]'
                else
                    dir="${dir%/*}"
                fi
                continue ;;
        esac
        if [ "$n" -gt 0 ] || [ "$mode" = lexical ]; then
            tail[n++]="$comp"
        elif [ -L "$dir/$comp" ]; then
            dir=$(hook_resolve_m "/${path:0:pos-1}" && printf .) || return 1
            dir="${dir%$'\n'.}"
            [ "$dir" != / ] || dir=""
        elif [ -d "$dir/$comp" ]; then
            dir="$dir/$comp"
        else
            tail[n++]="$comp"
        fi
    done
    [ "$n" -eq 0 ] || dir="$dir/${tail[*]}"
    if [ "$mode" = lexical ]; then
        LEXNORM="${dir:-/}"
    else
        printf '%s\n' "${dir:-/}"
    fi
}

resolve_operands() {
    local p large="$1"
    shift
    if [ "$large" = 0 ] || readlink -m -- / >/dev/null 2>&1; then
        hook_resolve_m "$@"
        return
    fi
    for p in "$@"; do
        if [ "${#p}" -gt "$RAW_WORD_THRESHOLD" ]; then
            resolve_raw_operand "$p" physical || return 1
        else
            _hrp_walk "$p" || return 1
        fi
    done
}

names_guarded_physically() {
    local text="$1" cwd="$2" w o res cfgr fcfg r n n_slash=0 n_plain=0 long=0 cdir="" cd_next=0 abs alt
    local -a phys whole
    phys=()
    whole=()
    set -f
    local IFS=$' \t\n'
    for w in $text; do
        case "$w" in *[\<\>]*) whole[${#whole[@]}]="$w" ;; esac
    done
    IFS=$' \t\n;&|<>'
    for w in $text; do
        operand_clean "$w"
        case "$OPERAND" in of=*|--output=*) whole[${#whole[@]}]="${OPERAND#*=}" ;; esac
    done
    for w in $text ${whole[@]+"${whole[@]}"}; do
        operand_clean "$w"; o="$OPERAND"
        case "$o" in ""|-*) continue ;; esac
        case "$o" in *'$'*|*'`'*|*'*'*|*'?'*|*'['*|*'{'*) cd_next=0; continue ;; esac
        case "$o" in /*) abs="$o"; alt="" ;; *) abs="$cwd/$o"; alt="${cdir:+$cdir/$o}" ;; esac
        case "$o" in
            */*) n_slash=$((n_slash + 1)); n="$n_slash" ;;
            *) n_plain=$((n_plain + 1)); n="$n_plain" ;;
        esac
        if [ "$o" = cd ]; then cd_next=1
        elif [ "$cd_next" = 1 ]; then cd_next=0; cdir="${alt:-$abs}"; fi
        if [ "$n" -gt 100 ] && [ ! -e "$abs" ] && [ ! -L "$abs" ]; then
            if [ -z "$alt" ]; then continue; fi
            if [ ! -e "$alt" ] && [ ! -L "$alt" ]; then continue; fi
        fi
        for o in "$abs" ${alt:+"$alt"}; do
            phys[${#phys[@]}]="$o"
            [ -n "$RAW_REASON" ] || continue
            [ "${#o}" -le "$RAW_WORD_THRESHOLD" ] || long=1
            case "$o" in
                */../*)
                    if [ "${#o}" -gt "$RAW_WORD_THRESHOLD" ] && [[ "$o" == /* ]]; then
                        resolve_raw_operand "$o" lexical || deny "a path operand could not be normalized (fail-closed)"
                    else
                        lexnorm "$o"
                    fi
                    phys[${#phys[@]}]="$LEXNORM" ;;
            esac
        done
    done
    IFS=$' \t\n'
    set +f
    [ "${#phys[@]}" -gt 0 ] || return 1
    res=$(resolve_operands "$long" "${phys[@]}") || deny "a path operand could not be resolved (fail-closed)"
    cfgr=$(hook_resolve_m "$CFG_REAL") || deny "the config path could not be resolved (fail-closed)"
    fold_to "$cfgr"; fcfg="$FOLDED"
    while IFS= read -r r; do
        [ -n "$r" ] || continue
        names_guarded_file "$r" && return 0
        phase_path "$r" && return 0
        station_path "$r" && return 0
        roles_path "$r" && return 0
        [ -z "$RAW_REASON" ] || deny_station_env "the payload" "$r" "$r"
        fold_to "$r"
        if [ "$DARWIN" = 1 ] && names_guarded_file "$FOLDED"; then return 0; fi
        if [ -n "$fcfg" ] && [ "$FOLDED" = "$fcfg" ]; then return 0; fi
    done <<EOF
$res
EOF
    return 1
}

keep_redirects() {
    local r
    KEPT="$1"
    for r in '>&' '&>' '>|'; do KEPT="${KEPT//"$r"/>}"; done
    r='<&'
    KEPT="${KEPT//"$r"/<}"
}

raw_chunks() {
    local LC_ALL=C mode="$1" data="$2" pair="\\\\" quoted='\"' slash='\/' chunk carry="" i n width
    if [ "$mode" = fold ] && [[ "$data" != *[$'\x80'-$'\xff']* ]]; then
        printf '%s.' "$data"
        return
    fi
    n=${#data}
    for ((i=0; i<n; i+=width)); do
        width=$RAW_BLOCK_BYTES
        if [ "$mode" = fold ]; then
            while [ "$width" -lt $((RAW_BLOCK_BYTES + 3)) ] && [[ "${data:i+width:1}" == [$'\x80'-$'\xbf'] ]]; do
                width=$((width + 1))
            done
        fi
        chunk="$carry${data:i:width}"
        if [ "$mode" = decode ]; then chunk="${chunk//"$pair"/$'\002'}"; fi
        case "$chunk" in *\\) carry=\\; chunk="${chunk%\\}" ;; *) carry="" ;; esac
        case "$mode" in
            decode)
                chunk="${chunk//"$quoted"/\'}"
                chunk="${chunk//"$slash"/\/}"
                chunk="${chunk//\\n/$'\n'}"
                chunk="${chunk//\\t/$'\t'}"
                chunk="${chunk//\\r/}"
                chunk="${chunk//$'\002'/\\}" ;;
            join) chunk="${chunk//"$_bsnl"/}" ;;
            segments) keep_redirects "$chunk"; chunk="${KEPT//[;&|]/ ; }"; chunk="${chunk//$'\n'/ ; }" ;;
            fold) FOLDED="$chunk"; fold_unicode; chunk="$FOLDED" ;;
            *) return 1 ;;
        esac
        printf '%s' "$chunk" || return 1
    done
    printf '%s.' "$carry"
}

raw_payload() {
    local text tok part cwd_re='"cwd"[[:space:]]*:[[:space:]]*"([^"]+)'
    local path_re='"(file_path|notebook_path)"[[:space:]]*:[[:space:]]*"([^"]+)'
    RAW_REASON="$1"
    tool=Bash
    names_guarded_file "$input" && deny "a guarded config file"
    names_phase "$input" && deny_phase "the phase directory"
    tok=$(printf '%s' "$input" | tr '"{}[]' ' ') || deny "the payload could not be split into words (fail-closed)"
    names_guarded_physically "$input" "$PWD" && deny "a guarded path"
    if [ "$tok" != "$input" ]; then
        names_guarded_physically "$tok" "$PWD" && deny "a guarded path"
    fi

    text=$(raw_chunks decode "$input") || deny "the payload could not be decoded (fail-closed)"
    text="${text%.}"
    cmd_cwd="$PWD"
    if [[ "$text" =~ $cwd_re ]]; then cmd_cwd="${BASH_REMATCH[1]}"; fi
    if [[ "$text" =~ $path_re ]]; then check_path "the payload" "${BASH_REMATCH[2]}"; fi
    if [[ "$text" =~ \"[[:space:]]*: ]]; then
        text=$(printf '%s' "$text" | tr '"' '\n') || deny "the payload could not be split into lines (fail-closed)"
    else
        RAW_FRAGMENT=1
    fi
    cmd=""
    while IFS= read -r part; do
        case "$part" in *[[:alnum:]/._-]*) cmd+="$part"$'\n' ;; esac
    done <<EOF
$text
EOF
    case "$cmd" in
        *'*** '*': '*) tool=apply_patch; patch="$cmd"; pcwd="$cmd_cwd" ;;
    esac
}

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-himmel-config-writes.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
MAX_FILE_PATH_BYTES=4096
MAX_PATCH_BYTES=524288
MAX_PATCH_HEADERS=1000
MAX_HEADER_LINE_BYTES=4096

station_env_resolved() {
    local f="${HIMMEL_CONFIG_AUDIT_ENV_FILE:-}" lib="${BASH_SOURCE[0]%/*}/../lib/load-dotenv.sh"
    # shellcheck source=../lib/load-dotenv.sh
    if [ -z "$f" ] && [ -r "$lib" ]; then { f=$(. "$lib"; _load_dotenv_envfile ""); } 2>/dev/null || f=""; fi
    [ -n "$f" ] || return 1
    hook_resolve_m "$f" 2>/dev/null
}
deny_station_env() {
    local tool="$1" given="$2" resolved="$3" env_r f_resolved
    fold_to "$resolved"; f_resolved="$FOLDED"
    case "$f_resolved" in */.env) ;; *) return 0 ;; esac
    env_r=$(station_env_resolved) || deny "$tool targets $given, a .env file, and the station .env could not be resolved to compare it with (fail-closed)"
    fold_to "$env_r"
    [ "$f_resolved" = "$FOLDED" ] || return 0
    # shellcheck disable=SC2016 # the remedy shows $id literally
    REMEDY='    The station .env is changed through the config audit, so a deliberate edit
    leaves a row and the watcher can tell it from damage. Audited route:
        id=$(bash scripts/lib/config-audit.sh pre <the .env>)
        ...make the change...
        bash scripts/lib/config-audit.sh post "$id" <the .env> write --script <name>
    A key renamed with its value unchanged is then reported as a rename, not a
    loss. Plain reads and the Read tool stay allowed. There is no env bypass.'
    deny "$tool targets the station .env ($given): write it between config-audit.sh pre and config-audit.sh post"
}

check_one() {
    local t="$1" p="$2" r cfg_r fp fr
    [ -n "$p" ] || return 0
    phase_path "$p" && deny_phase "$t targets $p"
    station_path "$p" && deny "$t targets station config $p"
    roles_path "$p" && deny "$t targets the API role map $p: only the operator maps roles (config UI, or node scripts/lib/api-roles.mjs write at their own prompt)"
    fold_to "$p"; fp="$FOLDED"
    case "$fp" in
        */.himmel/config.json|.himmel/config.json|*/.himmel/project.conf|.himmel/project.conf) deny "$t targets $p" ;;
        */.himmel/outside-pr-approvals.jsonl|.himmel/outside-pr-approvals.jsonl|*/.himmel/outside-contributors.json|.himmel/outside-contributors.json) deny "$t targets $p: approvals come from the operator's Telegram approve reply and the allowlist is operator-edited; a worker must not write either store" ;;
    esac
    r=$(hook_resolve_m "$p" 2>/dev/null) || deny "$t target $p could not be resolved (fail-closed)"
    phase_path "$r" && deny_phase "$t target $p resolves into ~/.himmel/phase ($r)"
    station_path "$r" && deny "$t target $p resolves to station config"
    roles_path "$r" && deny "$t target $p resolves to the API role map ($r)"
    cfg_r=$(hook_resolve_m "$CFG_REAL" 2>/dev/null) || deny "$t: the config path could not be resolved (fail-closed)"
    fold_to "$r"; fr="$FOLDED"
    fold_to "$cfg_r"
    if [ -n "$fr" ] && [ "$fr" = "$FOLDED" ]; then
        deny "$t target $p resolves to ~/.himmel/config.json"
    fi
    is_passwd_cfg "$fr" && deny_passwd_cfg "$t target $p resolves to the passwd-home config.json"
    case "$fr" in */.himmel/project.conf) deny "$t target $p resolves to a project file ($r)" ;; esac
    case "$fr" in */.himmel/outside-pr-approvals.jsonl|*/.himmel/outside-contributors.json) deny "$t target $p resolves to an outside-review store ($r)" ;; esac
    deny_station_env "$t" "$p" "$r"
    return 0
}

check_path() {
    local t="$1" p="$2"
    [ -n "$p" ] || return 0
    check_one "$t" "$p"
    lexnorm "$p"
    [ "$LEXNORM" = "$p" ] || check_one "$t" "$LEXNORM"
    return 0
}

read_payload() {
    printf '%s' "$input" | jq -e 'type == "object"' 2>/dev/null | { read -r typed && [[ "$typed" == true* ]]; } || return 1
    tool=$(printf '%s' "$input" | jq -r '.tool_name // ""' 2>/dev/null) || return 1
    case "$tool" in
    Write|Edit|MultiEdit|NotebookEdit)
        plen=$(printf '%s' "$input" | jq -r '(.tool_input.file_path // .tool_input.notebook_path // "") | if type == "string" then utf8bytelength else 0 end') \
            || deny "$tool: the file path length could not be read (fail-closed)"
        case "$plen" in '' | *[!0-9]*) deny "$tool: the file path length could not be read (fail-closed)" ;; esac
        if [ "$plen" -gt "$MAX_FILE_PATH_BYTES" ]; then
            REMEDY="    Claude Code hands a hook a file path over $MAX_FILE_PATH_BYTES bytes unexpanded, so this
    guard cannot check the path the tool would write. Use a shorter path."
            deny "$tool file path is $plen bytes, over the $MAX_FILE_PATH_BYTES-byte limit"
        fi
        p=$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // ""' 2>/dev/null) || return 1
        check_path "$tool" "$p"
        exit 0
        ;;
    apply_patch)
        patch=$(printf '%s' "$input" | jq -r '(.tool_input.command // .tool_input.patch // .tool_input.input // "") | if type == "array" then join("\n") else tostring end' 2>/dev/null) || return 1
        pcwd=$(printf '%s' "$input" | jq -r '.cwd // ""' 2>/dev/null) || return 1 ;;
    Bash) cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null) || return 1 ;;
    *) exit 0 ;;
    esac
}

if ! command -v jq >/dev/null 2>&1; then
    raw_payload "jq not found"
elif ! read_payload; then
    raw_payload "jq could not read the input"
fi

case "$tool" in
    apply_patch)
        lp=$(printf '%s' "$patch$input" | LC_ALL=C tr '[:upper:]' '[:lower:]')
        guarded_mention=0
        if names_guarded_file "$patch$input" || names_guarded_file "$lp"; then
            guarded_mention=1
        fi
        uni_trim() {
            local v="$1" prev="" u passes=0
            while [ "$v" != "$prev" ]; do
                passes=$((passes + 1))
                if [ "$passes" -gt 8 ]; then
                    deny "apply_patch header is padded with alternating whitespace runs (the guard cannot trim it inside the hook budget); remove the padding"
                fi
                prev="$v"
                v="${v#"${v%%[![:space:]]*}"}"
                v="${v%"${v##*[![:space:]]}"}"
                for u in $'\xc2\xa0' $'\xc2\x85' $'\xe1\x9a\x80' $'\xe2\x80\x80' $'\xe2\x80\x81' $'\xe2\x80\x82' $'\xe2\x80\x83' $'\xe2\x80\x84' $'\xe2\x80\x85' $'\xe2\x80\x86' $'\xe2\x80\x87' $'\xe2\x80\x88' $'\xe2\x80\x89' $'\xe2\x80\x8a' $'\xe2\x80\xa8' $'\xe2\x80\xa9' $'\xe2\x80\xaf' $'\xe2\x81\x9f' $'\xe3\x80\x80'; do
                    v="${v#"$u"}"
                    v="${v%"$u"}"
                done
            done
            UNI_TRIMMED="$v"
        }
        if [ -z "$RAW_REASON" ]; then
            plen=$(printf '%s' "$patch" | LC_ALL=C wc -c 2>/dev/null) || plen=$((MAX_PATCH_BYTES + 1))
            plen=$((plen + 0))
            if [ "$plen" -gt "$MAX_PATCH_BYTES" ]; then
                deny "apply_patch payload is $plen bytes, over the $MAX_PATCH_BYTES cap (the guard cannot finish inside the hook budget; split the patch)"
            fi
        fi
        LC_ALL=C
        nhdr=0
        cand=()
        canonical_add=0 rel_seen=0 hdr_all="" add_state=begin
        hdrs=()
        if [ -z "$RAW_REASON" ] && printf '%s' "$input" | jq -e '
            (.tool_input | type == "object" and keys == ["command"]) and
            (.tool_input.command | type == "string" and (explode | all(. >= 32 or . == 10))) and
            (.cwd == null or (.cwd | type == "string" and (explode | all(. >= 32))))
        ' >/dev/null 2>&1 && metadata=$(printf '%s' "$input" | jq -c 'del(.tool_input.command)' 2>/dev/null); then # swallow-ok: a failed metadata read leaves canonical_add=0, so guarded mentions deny
            metadata_lc=$(printf '%s' "$metadata" | tr '[:upper:]' '[:lower:]')
            if ! names_guarded_file "$metadata" && ! names_guarded_file "$metadata_lc"; then canonical_add=1; fi
        fi
        while IFS= read -r ln; do
            case "$add_state" in
                begin)
                    if [ "$ln" = '*** Begin Patch' ]; then add_state=header; else canonical_add=0; fi ;;
                header|body)
                    case "$ln" in
                        '*** Add File: '*)
                            hdr_path="${ln#\*\*\* Add File: }"
                            case "$hdr_path" in
                                ''|*[!a-zA-Z0-9_./-]*) canonical_add=0 ;;
                                /*) hdrs[${#hdrs[@]}]="$hdr_path" ;;
                                *) rel_seen=1; hdrs[${#hdrs[@]}]="$pcwd/$hdr_path" ;;
                            esac
                            add_state=body ;;
                        '*** End Patch')
                            [ "$add_state" = body ] || canonical_add=0
                            add_state=end ;;
                        +*) [ "$add_state" = body ] || canonical_add=0 ;;
                        *) canonical_add=0 ;;
                    esac ;;
                end) [ -z "$ln" ] || canonical_add=0 ;;
                *) canonical_add=0 ;;
            esac
            case "$ln" in
                *'*** Add File: '*|*'*** Update File: '*|*'*** Delete File: '*|*'*** Move to: '*) ;;
                *) continue ;;
            esac
            if [ "${#ln}" -gt "$MAX_HEADER_LINE_BYTES" ]; then
                deny "apply_patch header line is ${#ln} bytes, over the $MAX_HEADER_LINE_BYTES cap (the guard cannot trim it inside the hook budget)"
            fi
            uni_trim "$ln"
            ln="$UNI_TRIMMED"
            case "$ln" in
                '*** Add File: '*) p="${ln#\*\*\* Add File: }" ;;
                '*** Update File: '*) p="${ln#\*\*\* Update File: }" ;;
                '*** Delete File: '*) p="${ln#\*\*\* Delete File: }" ;;
                '*** Move to: '*) p="${ln#\*\*\* Move to: }" ;;
                *) continue ;;
            esac
            nhdr=$((nhdr + 1))
            if [ "$nhdr" -gt "$MAX_PATCH_HEADERS" ]; then
                deny "apply_patch carries more than $MAX_PATCH_HEADERS file headers (the guard cannot finish inside the hook budget; split the patch)"
            fi
            uni_trim "$p"
            trimmed="$UNI_TRIMMED"
            for p in "$p" "$trimmed"; do
                case "$p" in
                    /*|"") ;;
                    *) [ -n "$pcwd" ] && p="$pcwd/$p" ;;
                esac
                phase_path "$p" && deny_phase "apply_patch targets $p in ~/.himmel/phase"
                station_path "$p" && deny "apply_patch targets station config $p"
                roles_path "$p" && deny "apply_patch targets the API role map $p"
                case "$p" in
                    */.himmel/config.json|.himmel/config.json|*/.himmel/project.conf|.himmel/project.conf) deny "apply_patch targets $p" ;;
                esac
                [ -n "$p" ] && cand[${#cand[@]}]="$p"
            done
        done <<EOF
$patch
EOF
        if [ "${#cand[@]}" -gt 0 ]; then
            cfg_res=$(hook_resolve_m "$CFG_REAL" 2>/dev/null) || deny "the config path could not be resolved (fail-closed)"
            resolved=$(hook_resolve_m "${cand[@]}" 2>/dev/null) || deny "apply_patch paths could not be resolved (an oversized path?); split the patch"
            fold_to "$cfg_res"; f_cfg_res="$FOLDED"
            while IFS= read -r r; do
                phase_path "$r" && deny_phase "an apply_patch target resolves into ~/.himmel/phase ($r)"
                station_path "$r" && deny "an apply_patch target resolves to station config"
                roles_path "$r" && deny "an apply_patch target resolves to the API role map ($r)"
                fold_to "$r"; f_r="$FOLDED"
                [ "$f_r" = "$f_cfg_res" ] && deny "an apply_patch target resolves to ~/.himmel/config.json"
                is_passwd_cfg "$f_r" && deny_passwd_cfg "an apply_patch target resolves to the passwd-home config.json"
                case "$f_r" in */.himmel/project.conf) deny "an apply_patch target resolves to a project file ($r)" ;; esac
                case "$f_r" in */.himmel/outside-pr-approvals.jsonl|*/.himmel/outside-contributors.json) deny "an apply_patch target resolves to an outside-review store ($r)" ;; esac
                deny_station_env apply_patch "$r" "$r"
            done <<EOF
$resolved
EOF
        fi
        if [ "$guarded_mention" = 1 ]; then
            if [ "$canonical_add" = 1 ]; then
                [ "$add_state" = end ] || canonical_add=0
                if [ "$rel_seen" = 1 ]; then case "$pcwd" in /*) ;; *) canonical_add=0 ;; esac; fi
                if [ "${#hdrs[@]}" -gt 0 ]; then hdr_all=$(printf '\n%s' "${hdrs[@]}"); fi
                hdr_lc=$(printf '%s' "$hdr_all" | tr '[:upper:]' '[:lower:]')
                if names_guarded_file "$hdr_all" || names_guarded_file "$hdr_lc"; then canonical_add=0; fi
            fi
            [ "$canonical_add" = 1 ] || deny "apply_patch payload names a guarded config file outside the canonical Add File grammar (whole-patch rule; a patch that only mentions the path in its content is refused unless it is a plain Add File report whose + body carries the mention)"
        fi
        [ -n "$RAW_REASON" ] || exit 0
        ;;
    Bash) ;;
    *) exit 0 ;;
esac

[ -n "$cmd" ] || exit 0

lc=$(printf '%s' "${cmd//$'\r'/}" | tr '[:upper:]' '[:lower:]') && [ -n "$lc" ] || deny "the command could not be read in lower case (fail-closed)"
lcv="${cmd//$'\r'/}"; lcv="${lcv//\$\'/\'}"; lcv="${lcv//\$\"/\"}"
_unicode_only='^([^\\]|\\u[0-9a-fA-F]{4})+$'
_nul_lf_backslash_or_surrogate='\\u(000[0aA]|005[cC]|[dD][89a-fA-F])'
if [ -n "$RAW_REASON" ] && [ "${#lcv}" -gt "$RAW_WORD_THRESHOLD" ] &&
    [[ "$lcv" == *'\u'* && "$lcv" =~ $_unicode_only && ! "$lcv" =~ $_nul_lf_backslash_or_surrogate ]]; then
    if printf -v _unicode '%b' "$lcv" 2>/dev/null; then
        if [ "$_unicode" = "$lcv" ]; then
            lcv=$(printf '%s.' "$lcv" | tr -d "\\\\") || deny "the payload could not be normalized (fail-closed)"
            lcv="${lcv%.}"
        elif [[ "$_unicode" != *\\* ]]; then
            lcv="$_unicode"
        fi
    fi
fi
while [[ "$lcv" =~ \\(x[0-9a-fA-F]{1,2}|u[0-9a-fA-F]{1,4}|U[0-9a-fA-F]{1,8}|[0-7]{1,3}) ]]; do
    _e="${BASH_REMATCH[1]}"
    { case "$_e" in [xuU]*) _ch=$(printf %b "\\$_e") ;; *) _ch=$(printf %b "\\0${_e}") ;; esac; } 2>/dev/null
    _n=${#lcv}
    lcv=${lcv/"\\$_e"/"$_ch"}
    if [ "${#lcv}" -ge "$_n" ]; then
        [ -n "$RAW_REASON" ] || deny "the command carries an escape (\\$_e) the guard cannot decode"
        lcv="${lcv/"\\$_e"/"$_e"}"
    fi
done
_bsnl=$'\\\n'
if [ -n "$RAW_REASON" ] && [[ "$lcv" == *"$_bsnl"* ]]; then
    _joined=$(raw_chunks join "$lcv") || deny "the payload could not be joined (fail-closed)"
    _joined="${_joined%.}"
else
    _joined="${lcv//"$_bsnl"/}"
fi
_decoded="$lcv"
lcv=$(printf '%s' "$lcv" | tr -d "\"'\\\\" | tr '[:upper:]' '[:lower:]')
cfg_text="$lcv"
[ "$_joined" = "$_decoded" ] || cfg_text=$(printf '%s' "$_joined" | tr -d "\"'\\\\" | tr '[:upper:]' '[:lower:]')
if [ -n "$RAW_REASON" ]; then
    cmd=$(printf '%s' "$_joined" | tr -d "\"'\\\\") || deny "the payload could not be normalized (fail-closed)"
    if names_guarded_file "$cmd" || names_guarded_file "$lc" || names_guarded_file "$cfg_text"; then deny "a guarded config file"; fi
    if names_phase "$lc" || names_phase "$cfg_text" || phase_by_parts; then deny_phase "the phase directory"; fi
    names_guarded_physically "$cmd" "$cmd_cwd" && deny "a guarded path"
fi
_ckw='(config-audit|config_audit|config-restore|_ca_(js|node|restore))'
if [[ "$lc" =~ $_ckw ]] || [[ "$lcv" =~ $_ckw ]]; then
    _plain="the config audit or restore helper is named with shell expansion; spell it plainly (a \$NAME/ path prefix is fine), e.g. bash \"\$HIMMEL_REPO/scripts/lib/config-audit.sh\" list"
    _rest="$cmd"
    if command -v sed >/dev/null 2>&1; then _rest=$(printf '%s' "$cmd" | sed -E 's/\$[A-Za-z_][A-Za-z0-9_]*\///g') || _rest="$cmd"; fi
    case "$_rest" in *'$'*) deny "$_plain (it carries a \$ expansion)" ;; esac
    case "$cmd" in *'`'*) deny "$_plain (it carries a backtick)" ;; esac
    if [[ "$cmd" =~ \{[^}]*(,|\.\.)[^}]*\} ]]; then deny "$_plain (it carries a brace expansion)"; fi
fi
_verb=""
if [[ "$lcv" =~ (config-audit|config_audit_main|_ca_node)[^\|\;\&]*[[:space:]](restore|accept)([^a-z0-9_-]|$) ]]; then
    _verb="${BASH_REMATCH[2]}"
elif [[ "$lcv" =~ config-restore[^\|\;\&]*[[:space:]](restore|enroll)([^a-z0-9_-]|$) ]]; then
    _verb="${BASH_REMATCH[1]}"
elif [[ "$lcv" =~ (^|[^a-z0-9_])_ca_restore([^a-z0-9_]|$) ]]; then
    _verb=restore
fi
[ -z "$_verb" ] || deny "a session runs the config $_verb verb. Only the operator restores (from Telegram: /config restore <id> <code>) or accepts a config change at their own prompt; read-only: config-audit.sh list"
if [[ "$lcv" =~ (^|[^a-z0-9_])himmel_lane_policy_path[+]?= ]]; then
    deny "only the operator selects the lane policy file"
fi
if [[ "$lcv" =~ api-roles\.mjs[^\|\;\&]*[[:space:]]write([^a-z0-9_-]|$) ]]; then
    deny "a session runs api-roles.mjs write. Only the operator maps API roles (the config UI, or node scripts/lib/api-roles.mjs write at their own prompt); read-only: api-roles.mjs check"
fi

deny_cli() {
    [ -z "$RAW_REASON" ] || deny "$1"
    ATTEMPT=config-cli ATTEMPT_FILE="$STATION_DIR/config.json"
    SESSION=$(printf '%s' "$input" | jq -r '.session_id // ""' 2>/dev/null) || SESSION="" # swallow-ok: audit-row metadata; the deny never reads it
    REMEDY="    Run it in your own terminal, not through a session or a ! prefix.
    himmelctl config list and get stay allowed. Text that only mentions such a
    command is passed from a file (a commit -F or --body-file)."
    deny "$1"
}

OPEN_PATHS="" OPEN_LOADED=0
open_paths_load() {
    [ "$OPEN_LOADED" = 0 ] || return 0
    OPEN_LOADED=1
    OPEN_PATHS=$(jq -r 'if (.sections | type) == "array" and (.sections | length) > 0 then .sections[] | select(.protected == false) | .path | ascii_downcase else error("no sections") end' \
        "${BASH_SOURCE[0]%/*}/../himmelctl/lib/config-keys.json" 2>/dev/null) || OPEN_PATHS=""
}
config_path_open() {
    local path="$1" entry
    case "$path" in critics|critics.*) path="overlays.$path" ;; esac
    for entry in $OPEN_PATHS; do
        case "$path" in "$entry"|"$entry".*) return 0 ;; esac
    done
    return 1
}

check_config_segment() {
    local seg="$1" w base seg_cut=0 first=1 position=1 previous="" invoker=0 seen=0 verb="" path="" dry=0 yes=0
    case "$seg" in *$'\001'*) seg_cut=1; seg="${seg//$'\001'/}" ;; esac
    for w in $seg; do
        if [ "$seen" = 0 ]; then
            if [ "$first" = 1 ]; then
                while :; do case "$w" in "("*|"{"*) w="${w#?}" ;; *) break ;; esac; done
                [ -n "$w" ] || continue
                first=0
            fi
            if [ "$invoker" = 1 ]; then
                [ "$w" != config ] || seen=1
                continue
            fi
            base="${w##*/}"
            case "$base" in
                himmelctl|himmelctl.js|bin.js|standalone.js) invoker=1 ;;
                himmel) if [ "$position" = 1 ] || [ "$RAW_FRAGMENT" = 1 ]; then invoker=1; fi ;;
            esac
            case "$w" in
                exec|command|env) position=1 ;;
                -*c) case "${previous##*/}${2:-}" in bash|sh) [ "$w" != -c ] || position=1 ;; bash+|sh+|zsh+|dash+|ksh+) position=1 ;; *) [ "$w" != -c ] || position=0 ;; esac ;;
                *=*) ;;
                -*) ;;
                *) position=0 ;;
            esac
            case "$w" in -*) ;; *) previous="$w" ;; esac
            continue
        fi
        case "$w" in
            --dry-run) dry=1 ;;
            --yes) yes=1 ;;
            -*) ;;
            *) if [ -z "$verb" ]; then verb="$w"; elif [ -z "$path" ]; then path="$w"; fi ;;
        esac
    done
    [ "$seen" = 1 ] || return 0
    case "$verb" in list|get) return 0 ;; esac
    if [ -z "$RAW_REASON" ]; then
        open_paths_load
        [ -n "$OPEN_PATHS" ] || deny_cli "config-keys.json has no readable sections, so only himmelctl config list and get are allowed (fail-closed)"
    fi
    case "$verb" in
        "") [ "$seg_cut" = 0 ] || deny_cli "a himmelctl config verb built by a command substitution"; return 0 ;;
        migrate) { [ "$dry" = 1 ] && [ "$yes" = 0 ]; } || deny_cli "himmelctl config migrate without --dry-run alone"; return 0 ;;
        *'$'*|*'*'*|*'?'*|*'['*|*'{'*|*'('*) deny_cli "a himmelctl config verb that the guard cannot read" ;;
        set|reset) [ -n "$path" ] || deny_cli "himmelctl config $verb with no readable path" ;;
    esac
    [ -n "$path" ] || return 0
    case "$path" in *'$'*|*'*'*|*'?'*|*'['*|*'{'*|*'('*) deny_cli "a himmelctl config path that the guard cannot read" ;; esac
    config_path_open "$path" || deny_cli "himmelctl config $verb on a protected path ($path)"
}

check_config_cli() {
    # shellcheck disable=SC2016
    local t="$cfg_text" seg redirect nl=$'\n' cut=$'\001\n' sub='$(' tick='`'
    case "$t" in *config*) ;; *) return 0 ;; esac
    for redirect in '>&' '&>' '>|'; do t="${t//"$redirect"/>}"; done
    t="${t//"$sub"/$cut}"
    t="${t//"$tick"/$cut}"
    t="${t//[;&|)]/$nl}"
    set -f
    while IFS= read -r seg; do
        check_config_segment "$seg"
        [ -z "$RAW_REASON" ] || check_config_segment "$seg" +
    done <<EOF
$t
EOF
    set +f
}
check_config_cli

phase_home_made_up() {
    local got r
    case "$1" in /*) ;; *) return 1 ;; esac
    case "$1" in *'$'*|*'`'*|*'*'*|*'?'*|*'['*|*'{'*) return 1 ;; esac
    got=$(hook_resolve_m "$1/.himmel/phase") || return 1
    fold_to "$got"; got="$FOLDED"
    for r in "$POLICY_HOME" "${HOME:-/nonexistent}"; do
        r=$(hook_resolve_m "$r/.himmel/phase") || return 1
        fold_to "$r"
        [ "$got" != "$FOLDED" ] || return 1
    done
    return 0
}

phase_program_fed() {
    local t="$1" seg rest shell='(^|[[:space:]/])(bash|sh|zsh|dash|ksh)([[:space:]]+[-+][^[:space:]<]*)*'
    local redirected="$shell"'([[:space:]]+(state|count))?[[:space:]]*([^<]*[[:space:]])?<[[:space:]]*[^<([:space:]]*phase-program\.sh'
    local piped='phase-program\.sh([^;&]*[^;&|])?\|[[:space:]]*(sudo[[:space:]]+)?(bash|sh|zsh|dash|ksh)([[:space:]]+-[abd-mo-z]*)*[[:space:]]*($|[;&|<>)]|-s[[:space:]]|--[[:space:]])'
    local script="$shell"'[[:space:]]+[^-+<>0-9[:space:]]' other='[[:space:]]-[a-z]*c([[:space:]]|$)' nl=$'\n'
    t="${t//'>&'/>}"
    t="${t//'&>'/>}"
    while IFS= read -r seg; do
        if [[ "$seg" =~ $piped ]]; then deny_phase "a pipe feeds phase-program.sh to a shell"; fi
        rest="${seg//[;&|()]/$nl}"
        while IFS= read -r rest; do
            [[ "$rest" =~ $redirected ]] || continue
            [ -z "${BASH_REMATCH[5]}" ] || continue
            [[ "$rest" =~ $other ]] && continue
            [[ "$rest" =~ $script && ! "$rest" =~ [[:space:]]-[a-z]*s([[:space:]]|$) ]] && continue
            [[ "$rest" =~ [[:space:]]-n([[:space:]]|$) && ! "$rest" =~ [[:space:]](\+n|-i)([[:space:]]|$) ]] && continue
            deny_phase "a shell reads phase-program.sh on its input"
        done <<EOF2
$rest
EOF2
    done <<EOF
$t
EOF
}

check_phase_program() {
    check_phase_program_read 1
    case "$_joined" in *[\<\>]*) check_phase_program_read 0 ;; esac
}
check_phase_program_read() {
    local cut="$1"
    # shellcheck disable=SC2016
    local t u seg w made seen verb opt prev was shl csh syn chk far whole nl=$'\n' sub='$(' tick='`'
    local names=" " rest v re='(^|^.*[^A-Za-z0-9_])([A-Za-z_][A-Za-z0-9_]*)(=|[[:space:]]+in[[:space:]]+)([^[:space:];&|()]*/)?phase-program\.sh([^A-Za-z0-9_.-]|$)'
    case "$cfg_text" in *phase-program.sh*) ;; *) return 0 ;; esac
    t=$(printf '%s' "$_joined" | tr -d "\"'\\\\")
    whole=$(printf '%s' "$_joined" | sed -e 's#"[/~$.][^";&|]*/phase-program\.sh"#phase-program.sh#g' \
        -e "s#'[/~\$.][^';&|]*/phase-program\\.sh'#phase-program.sh#g" -e 's#\\ #_#g' | tr -d "\"'\\\\")
    [ "$whole" = "$t" ] || t="$t$nl$whole"
    t="${t//"$sub"/$nl}"
    t="${t//"$tick"/$nl}"
    t="${t//[;&|()]/$nl}"
    rest="$t"
    while [[ "$rest" =~ $re ]]; do names="$names${BASH_REMATCH[2]} "; rest="${BASH_REMATCH[1]}"; done
    u=$(printf '%s' "$_joined" | sed -e 's#"[/~$.][^";&|]*/phase-program\.sh"#phase-program.sh#g' \
        -e "s#'[/~\$.][^';&|]*/phase-program\\.sh'#phase-program.sh#g" -e 's#\\.#_#g' \
        | awk 'BEGIN { RS = "\001" }
            { s = $0; o = ""
              while (match(s, /["\047]/)) {
                  q = substr(s, RSTART, 1); o = o substr(s, 1, RSTART - 1); s = substr(s, RSTART + 1)
                  e = index(s, q); if (!e) break
                  b = substr(s, 1, e - 1); if (b !~ /[ \t\n]/) o = o b
                  s = substr(s, e + 1)
              }
              printf "%s", o s }')
    phase_program_fed "$u"
    u="${u//"$sub"/$nl}"
    u="${u//"$tick"/$nl}"
    u="${u//[;&|()]/$nl}"
    set -f
    for far in 0 1; do
    while IFS= read -r seg; do
        made="" seen=0 verb="" opt=0 prev="" shl=0 csh=0 syn=0
        for w in $seg; do
            if [ "$seen" = 1 ]; then verb="$w"; break; fi
            was="$prev" prev="$w" chk="$syn" syn=0
            case "$w" in
                '$'*)
                    v="${w#\$}"; v="${v#\{}"; v="${v%\}}"
                    case "$names" in *" $v "*) w=phase-program.sh ;; esac ;;
            esac
            case "$w" in
                HOME=*)
                    if [ "$shl" = 0 ]; then
                        case "$was" in
                            ''|-|--|-i|--ignore-environment|[!-]*) made="${w#HOME=}" ;;
                            -*c) [ "$csh" = 0 ] || made="${w#HOME=}" ;;
                        esac
                    fi
                    continue ;;
                -*c) csh="$shl" opt=0 shl=0; continue ;;
                *=*|[0-9]*|-|--|+) opt=0; continue ;;
                +*/*) ;;
                '<') [ "$chk" = 0 ] || { syn=1; continue; } ;;
                -n) case "${was##*/}" in bash|sh|zsh|dash|ksh) syn=1 ;; esac; opt=1; continue ;;
                -*|+*) opt=1; continue ;;
            esac
            [ "$cut" = 0 ] || case "$w" in [!\<\>]*[\<\>]*) w="${w%%[<>]*}" ;; esac
            fold_to "${w##*/}"
            case "$FOLDED" in
                phase-program.sh) [ "$chk" = 0 ] || break; seen=1 ;;
                bash|sh|zsh|dash|ksh) shl=1 ;;
                source|.|eval|exec|command|env|nohup|setsid|time|sudo|nice|ionice|timeout|stdbuf|xargs|rtk|proxy|bypass|run|then|else|do|if|while|elif|until|chrt|taskset|trap|coproc|builtin|doas|'!'|'{') ;;
                *) [ "$RAW_FRAGMENT" = 1 ] || [ "$opt" = 1 ] || [ "$far" = 1 ] || break ;;
            esac
            opt=0
        done
        [ "$seen" = 1 ] || continue
        case "$verb" in count|state) continue ;; esac
        [ "$far" = 0 ] || case "${verb%%[<>]*}" in on|off) ;; *) continue ;; esac
        phase_home_made_up "$made" || deny_phase "a session runs phase-program.sh ${verb:-with no word} on the real home (a test puts HOME=<its own absolute folder> in front)"
    done <<EOF
$t
EOF
    t="$u"
    done
    set +f
}
check_phase_program

if [ -z "$RAW_REASON" ]; then
    cmd_cwd=$(printf '%s' "$input" | jq -r '.cwd // ""') || deny "the payload cwd could not be read (fail-closed)"
    [ -n "$cmd_cwd" ] || cmd_cwd="$PWD"
fi

himmel_config_dir() {
    case "$1" in .himmel|*/.himmel|.himmel/phase|*/.himmel/phase|.himmel/profiles|*/.himmel/profiles) return 0 ;; esac
    case "${1%/*}" in
        .himmel|*/.himmel)
            # shellcheck disable=SC2053 # The final component is intentionally a glob.
            [[ state == ${1##*/} ]] && return 0
            glob_is_phase "${1##*/}" && return 0 ;;
    esac
    case "${1##*/}" in .*[himel]*[*?[\{]*|.*[*?[\{]*[himel]*) glob_matches "${1##*/}" .himmel && return 0 ;; esac
    return 1
}

config_dir_operand() {
    local o="$1" mode="${2:-dest}" f r home_r
    while :; do
        case "$o" in
            ?*/.|?*/\*) o="${o%/?}" ;;
            ?*/) o="${o%/}" ;;
            *) break ;;
        esac
    done
    fold_to "$o"; f="$FOLDED"
    himmel_config_dir "$f" && return 0
    case "$o" in /*) ;; *) o="$cmd_cwd/$o" ;; esac
    r=$(hook_resolve_m "$o") || deny "a destination ($o) could not be resolved (fail-closed)"
    fold_to "$r"; f="$FOLDED"
    himmel_config_dir "$f" && return 0
    [ "$f" = "${F_POLICY_CFG%/*}" ] && return 0
    [ "$f" = "${F_ACCOUNT_POLICY%/*}" ] && return 0
    [ "$f" = "$F_STATION_DIR_R" ] && return 0
    [ "$f" = "${F_STATION_CONF%/*}" ] && return 0
    [ "$f" = "$F_STATION_PROFILES" ] && return 0
    [ "$f" = "$F_STATION_DIR_R/profiles" ] && return 0
    if [ "$mode" = remove ] && [ "$f" != / ]; then
        home_r=$(hook_resolve_m "${HOME:-/nonexistent}") || deny "the home directory could not be resolved (fail-closed)"
        fold_to "$home_r"
        if [ "$f" != "$FOLDED" ]; then
            case "$F_POLICY_CFG" in "${f%/}"/*) return 0 ;; esac
            case "$F_ACCOUNT_POLICY" in "${f%/}"/*) return 0 ;; esac
        fi
    fi
    return 1
}

config_dir_at() {
    config_dir_operand "$1" "$2" && return 0
    case "$1" in /*) return 1 ;; esac
    [ -n "$cd_dir" ] && config_dir_operand "$cd_dir/$1" "$2"
}

abs_operand() {
    case "$1" in /*) ABS="$1" ;; *) ABS="${cd_dir:-$cmd_cwd}/$1" ;; esac
}

payload_merge() {
    local dest="$1" merge="$2" r home_r s b n=0 count="${#mv_args[@]}"
    [ -n "$tdir" ] || count=$((count - 1))
    [ "$count" -gt 0 ] || return 1
    abs_operand "$dest"
    r=$(hook_resolve_m "$ABS") || deny "a destination ($dest) could not be resolved (fail-closed)"
    if [ ! -d "$r/.himmel" ]; then
        home_r=$(hook_resolve_m "${HOME:-/nonexistent}") || deny "the home directory could not be resolved (fail-closed)"
        [ "$r" = "$home_r" ] || return 1
    fi
    while [ "$n" -lt "$count" ]; do
        s="${mv_args[$n]}"; n=$((n + 1))
        abs_operand "$s"
        if [ "$seg_verb" != rsync ]; then
            b="$s"
            while [[ "$b" == */ ]]; do b="${b%/}"; done
            case "$b" in .himmel|*/.himmel) return 0 ;; esac
        fi
        case "$s" in
            */|*/.|.) [ ! -e "$ABS/.himmel" ] || return 0 ;;
            .himmel|*/.himmel) return 0 ;;
            *) [ "$merge" = 0 ] || [ ! -e "$ABS/.himmel" ] || return 0 ;;
        esac
    done
    return 1
}

config_dir_mutation() {
    config_dir_mutation_read 1 && return 0
    case "$cmd" in *[\<\>]*) config_dir_mutation_read 0 ;; *) return 1 ;; esac
}

config_dir_mutation_read() {
    local cut="$1" t w o v seg_verb="" last="" tdir="" expect_t=0 skip_next=0 end_opts=0 wrap_cmd="" wrap_pos=0 mv_i mv_n
    local cd_dir="" merge=0 tar_x=0 tar_c=0 tar_hit=0 tar_at="" tar_n=0
    local re_op='^[0-9]*[<>]+$' re_red='^[0-9]*[<>]'
    local -a mv_args
    mv_args=()
    DEST_VERB=""
    case "$cmd" in *cp*|*mv*|*rsync*|*install*|*ln*|*rm*|*unlink*|*tar*) ;; *) return 1 ;; esac
    if [ -n "$RAW_REASON" ]; then
        t=$(raw_chunks segments "$cmd") || deny "the payload could not be split into commands (fail-closed)"
        t="${t%.}"
    else
        keep_redirects "$cmd"
        t="${KEPT//[;&|]/ ; }"; t="${t//$'\n'/ ; }"
    fi
    set -f
    for w in $t ";"; do
        if [ "$w" = ";" ]; then
            case "$seg_verb" in
                cp|rsync|install|mv)
                    o="${tdir:-$last}"
                    if [ -n "$o" ] && payload_merge "$o" "$merge"; then DEST_VERB="$seg_verb"; set +f; return 0; fi ;;
                tar)
                    if [ "$tar_x" = 1 ]; then
                        [ -n "$tar_at" ] || { config_dir_at . dest && tar_hit=1; }
                        if [ "$tar_hit" = 1 ]; then DEST_VERB="$seg_verb"; set +f; return 0; fi
                    fi ;;
            esac
            case "$seg_verb" in
                cp|rsync|install|ln)
                    o="${tdir:-$last}"
                    if [ -n "$o" ] && config_dir_at "$o" dest; then DEST_VERB="$seg_verb"; set +f; return 0; fi ;;
                mv)
                    if [ -n "$tdir" ]; then
                        if config_dir_at "$tdir" dest; then DEST_VERB="$seg_verb"; set +f; return 0; fi
                        mv_i=0
                        while [ "$mv_i" -lt "${#mv_args[@]}" ]; do
                            if config_dir_at "${mv_args[$mv_i]}" remove; then DEST_VERB="$seg_verb"; set +f; return 0; fi
                            mv_i=$((mv_i + 1))
                        done
                    elif [ "${#mv_args[@]}" -eq 1 ]; then
                        if config_dir_at "${mv_args[0]}" remove; then DEST_VERB="$seg_verb"; set +f; return 0; fi
                    elif [ "${#mv_args[@]}" -gt 1 ]; then
                        mv_n=$((${#mv_args[@]} - 1))
                        mv_i=0
                        while [ "$mv_i" -lt "$mv_n" ]; do
                            if config_dir_at "${mv_args[$mv_i]}" remove; then DEST_VERB="$seg_verb"; set +f; return 0; fi
                            mv_i=$((mv_i + 1))
                        done
                        if config_dir_at "${mv_args[$mv_n]}" dest; then DEST_VERB="$seg_verb"; set +f; return 0; fi
                    fi ;;
            esac
            seg_verb="" last="" tdir="" expect_t=0 skip_next=0 end_opts=0 wrap_cmd="" wrap_pos=0
            merge=0 tar_x=0 tar_c=0 tar_hit=0 tar_at="" tar_n=0
            mv_args=()
            continue
        fi
        if [ "$skip_next" = 1 ]; then skip_next=0; continue; fi
        if [[ "$w" =~ $re_op ]]; then skip_next=1; continue; fi
        if [[ "$w" =~ $re_red ]]; then continue; fi
        if [ "$cut" = 1 ]; then
            case "$w" in
                *[\<\>]) skip_next=1; w="${w%%[<>]*}" ;;
                *[\<\>]*) w="${w%%[<>]*}" ;;
            esac
        fi
        operand_clean "$w"; o="$OPERAND"
        [ -n "$o" ] && [ "$o" != \\ ] || continue
        if [ -z "$seg_verb" ]; then
            case "$o" in
                *=*) continue ;;
                -*)
                    case "$wrap_cmd:$o" in
                        sudo:-u|sudo:-g|sudo:-C|sudo:-h|sudo:-p|sudo:-r|sudo:-t|sudo:-T|sudo:-U|\
                        env:-u|env:-C|env:-S|\
                        nice:-n|\
                        ionice:-c|ionice:-n|ionice:-p|\
                        stdbuf:-i|stdbuf:-o|stdbuf:-e|\
                        timeout:-k|timeout:-s|timeout:--kill-after|timeout:--signal|\
                        xargs:-I|xargs:-n|xargs:-P|xargs:-L|xargs:-d|xargs:-a|xargs:-E|xargs:-s|\
                        sh:-o)
                            skip_next=1 ;;
                        taskset:-c|taskset:--cpu-list)
                            skip_next=1; wrap_pos=0 ;;
                        taskset:-c?*|taskset:--cpu-list=*)
                            wrap_pos=0 ;;
                    esac
                    continue ;;
            esac
            if [ "$wrap_pos" -gt 0 ]; then
                wrap_pos=$((wrap_pos - 1))
                [ "$wrap_pos" = 0 ] && wrap_cmd=""
                continue
            fi
            v="${o##*/}"; v="${v//\\/}"
            case "$v" in
                if|then|else|elif|while|until|do|\!|\{)
                    wrap_cmd=""; continue ;;
                sudo|env|command|nohup|time|exec|nice|ionice|stdbuf|setsid|xargs)
                    wrap_cmd="$v"; continue ;;
                timeout|chrt|taskset)
                    wrap_cmd="$v"; wrap_pos=1; continue ;;
                bash|sh|zsh|dash|ksh|eval)
                    wrap_cmd="sh"; continue ;;
                cp|rsync|install|ln|mv|rm|rmdir|unlink) ;;
                *) [ "$RAW_FRAGMENT" = 0 ] || continue ;;
            esac
            seg_verb="$v"
            wrap_cmd=""
            continue
        fi
        case "$seg_verb" in
            cd|pushd)
                case "$o" in
                    -*) ;;
                    *) abs_operand "$o"; cd_dir="$ABS"; seg_verb=cd-done ;;
                esac
                continue ;;
            find)
                case "$o" in
                    -exec|-execdir|-ok|-okdir) seg_verb="" last="" tdir="" end_opts=0; mv_args=(); continue ;;
                esac ;;
            tar)
                tar_n=$((tar_n + 1))
                if [ "$tar_c" = 1 ]; then
                    tar_c=0 tar_at="$o"
                    if config_dir_at "$o" dest; then tar_hit=1; fi
                    continue
                fi
                case "$o" in
                    --extract|--get) tar_x=1 ;;
                    --directory) tar_c=1 ;;
                    --directory=*|-C?*)
                        v="${o#--directory=}"; operand_clean "${v#-C}"; tar_at="$OPERAND"
                        if config_dir_at "$tar_at" dest; then tar_hit=1; fi ;;
                    --*) ;;
                    -*)
                        v="${o%%C*}"
                        if [[ "$o" == -*C?* && "$v" != *[fbgKTXLNHVI]* ]]; then
                            operand_clean "${o#*C}"; tar_at="$OPERAND"
                            if config_dir_at "$tar_at" dest; then tar_hit=1; fi
                        else
                            v="$o"
                        fi
                        case "$v" in *x*) tar_x=1 ;; esac
                        case "$o" in *C) tar_c=1 ;; esac ;;
                    *x*) [ "$tar_n" != 1 ] || tar_x=1 ;;
                esac
                continue ;;
        esac
        if [ "$expect_t" = 1 ]; then tdir="$o"; expect_t=0; continue; fi
        if [ "$end_opts" = 0 ]; then
            if [ "$seg_verb" != rsync ]; then
                case "${w//[\"\']/}" in
                    --target-directory=*) tdir="$o"; continue ;;
                esac
                case "$o" in
                    --no-target-directory|-[!-]*T*|-T*) merge=1 ;;
                esac
                case "$o" in
                    -t|--target-directory) expect_t=1; continue ;;
                    -t?*) operand_clean "${o#-t}"; tdir="$OPERAND"; continue ;;
                    -[!-]*t) expect_t=1; continue ;;
                esac
            fi
            case "$o" in
                --) end_opts=1; continue ;;
                -*) continue ;;
            esac
        fi
        case "$seg_verb" in
            cp|rsync|install|ln|mv) mv_args[${#mv_args[@]}]="$o" ;;
            rm|rmdir|unlink)
                if config_dir_at "$o" remove;then DEST_VERB="$seg_verb"; set +f; return 0; fi ;;
        esac
        last="$o"
    done
    set +f
    return 1
}

if phase_above_glob "$cfg_text" && { [ -n "$RAW_REASON" ] || ! phase_reads_only "$lc"; }; then
    deny_phase "the command names the phase folder through a wildcard"
fi
phase_named=0
if names_phase "$cmd" || names_phase "$lc" || names_phase "$cfg_text" || { phase_by_parts && ! phase_reads_only "$lc"; }; then
    phase_named=1
    names_guarded_file "$lc" || REMEDY="$PHASE_SAYS"
fi
if config_dir_mutation; then
    [ "$REMEDY" != "$PHASE_SAYS" ] || deny "$DEST_VERB can replace or remove the phase folder or a folder that holds it"
    deny "$DEST_VERB can replace or remove a config directory containing protected files: copy single named files with the file tools, or ask the operator to do it at their own prompt"
fi
[ -z "$RAW_REASON" ] || exit 0

if [ "$phase_named" = 0 ] && ! names_guarded_file "$cmd" && ! names_guarded_file "$lc" \
    && ! names_guarded_physically "$cmd" "$cmd_cwd"; then
    if [[ "$cfg_text" =~ (^|[^a-z0-9_.-])himmel[[:space:]]+([^\|\;\&]*[[:space:]])?config([[:space:]]|$) ]]; then
        # shellcheck source=lib/guard-unwrap.sh
        { [ -r "${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh"; } 2>/dev/null \
            || deny "the shared command reader (lib/guard-unwrap.sh) is missing (fail-closed)"
        case "${BASH_SOURCE[0]}" in /*) _self="${BASH_SOURCE[0]}" ;; *) _self="$PWD/${BASH_SOURCE[0]}" ;; esac
        (export LC_ALL=C; [ ! -d "$cmd_cwd" ] || cd "$cmd_cwd"; guard_unwrap "$_self" "$cmd") || exit 2
    fi
    exit 0
fi
if [[ "$lc" =~ (^|[^a-z0-9_.-])(rm|mv|unlink)([[:space:]]|$) ]]; then
    ATTEMPT="${BASH_REMATCH[2]}" ATTEMPT_FILE="$STATION_DIR"
    set -f
    for _w in $(printf '%s' "$cmd" | tr -d "\"'"); do
        names_guarded_file "$_w" || continue
        _w="${_w%%[;&|<>)]*}"
        case "$_w" in \~/*) _w="$HOME/${_w#\~/}" ;; /*) ;; *) _w="$(printf '%s' "$input" | jq -r '.cwd // "."' 2>/dev/null)/$_w" ;; esac # swallow-ok: the audit row's path only; the deny below never reads it
        ATTEMPT_FILE="$_w"; break
    done
    set +f
    SESSION=$(printf '%s' "$input" | jq -r '.session_id // ""' 2>/dev/null) || SESSION="" # swallow-ok: audit-row metadata; the deny never reads it
fi

LC_ALL=C
export LC_ALL
case "$cmd" in
    *[!a-zA-Z0-9\ _./~:=,@+-]*)
        deny "the command names a guarded .himmel config file and uses a character outside [A-Za-z0-9 _./~:=,@+-] (quotes, redirects, chaining, substitution, globs and braces are all refused). Quote-free reads stay allowed: \`jq .graphify ~/.himmel/config.json\`, \`cat ~/.himmel/config.json\`, or the Read tool" ;;
esac
set -f
# shellcheck disable=SC2086 # intentional word split, globbing off via set -f
set -- $cmd
set +f
[ "$#" -gt 0 ] || exit 0
w="$1"
case "$w" in
    cat|jq|grep|head|tail|wc|stat|ls|diff|sha256sum) ;;
    *) [ "$REMEDY" != "$PHASE_SAYS" ] || deny "the command names the phase folder under '$w', not a plain reader (cat jq grep head tail wc stat ls diff sha256sum)"
        deny "the command names a guarded .himmel config file under '$w', not a listed plain reader (cat jq grep head tail wc stat ls diff sha256sum; less is out: +v opens an editor, -O logs to a file). Reads: \`jq .graphify ~/.himmel/config.json\`, \`cat ~/.himmel/config.json\`, or the Read tool" ;;
esac
shift
for a in "$@"; do
    case "$a" in
        -[oO]*|-[!-]*[oO]*|--output*|--arg*|--rawfile|--slurpfile)
            deny "the option '$a' can put a file in an output position" ;;
        +*) deny "the option '$a' is a +command argument" ;;
    esac
done
exit 0
