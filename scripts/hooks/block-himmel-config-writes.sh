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
# WIRING: listed in EXPECTED_SCRIPT_ORDER in wire-hook-bash.mjs
# (Bash chain and Edit|Write chain, right after block-bank-lift-writes.sh) and
# wired in .claude/settings.json and .codex/hooks.json. `node
# scripts/hooks/wire-hook-bash.mjs --check` proves the three agree.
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
#     rsync, mv or install whose destination (last operand, or -t DIR) is a
#     config directory (~/.himmel, a repo's .himmel, the station directory or
#     its profiles) denies, since it replaces the files in it without naming one.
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
# profiles directory. File-tool and patch paths resolve symlink aliases; Bash
# retains the text-matching ceiling below. No config values are read here.
# ALSO GUARDS ~/.himmel/outside-pr-approvals.jsonl and outside-contributors.json,
# the no-checkout outside-PR review allowlist and approvals, on the
# same Bash, file-tool and apply_patch routes as project.conf. Approvals come from
# the operator's Telegram approve reply and the allowlist is operator-edited, so a
# worker that writes either file could approve its own review.
#
# FAIL MODE: fail-closed only for its one subject. A payload it cannot parse is
# scanned as raw text and denied when it names the file; otherwise allowed
# (failing closed on every unparseable call would lock a session out of every
# tool for a hook bug; scripts/hooks/CLAUDE.md fail-open-vs-closed rule).
#
#
# Hook I/O: JSON on stdin; exit 0 = allow, exit 2 = block (stderr shown).
# Platform guard: bash 3.2-safe (no mapfile, no associative arrays).
set -uo pipefail
# shellcheck disable=SC2154 # rc is assigned inside the trap string
trap 'rc=$?; if [ "$rc" != 0 ] && [ "$rc" != 2 ]; then exit 2; fi' EXIT

# A refused rm or mv of a guarded file leaves a row in the config audit log
# with the file, action, session, never the command text. Best effort:
# the row never changes the refusal.
ATTEMPT="" ATTEMPT_FILE="" SESSION="" REMEDY=""
deny() {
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
            echo "    The API role map (state/api-credit/roles.json) picks which paid account"
            echo "    serves a role; the operator maps roles in the config UI or with"
            echo "    node scripts/lib/api-roles.mjs write at their own prompt."
            echo "    Remedy: use himmelctl config set for its supported settings, or ask"
            echo "    the operator to edit the file at their own prompt. Plain reads and"
            echo "    the Read tool stay allowed. There is no env bypass."
        fi
    } >&2
    exit 2
}

input=$(cat)
# shellcheck source=lib/resolve-path.sh
{ [ -r "${BASH_SOURCE[0]%/*}/lib/resolve-path.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/resolve-path.sh"; } 2>/dev/null \
    || deny "the portable path resolver (lib/resolve-path.sh) is missing (fail-closed)"
# Station config now chooses credential destinations too. Resolve paths, never
# contents: luna links himmel.conf into its station directory, beside profiles/.
STATION_DIR="${HIMMEL_CONFIG_DIR:-${HOME:-/nonexistent}/.himmel}"
STATION_CONF=$(hook_resolve_m "$STATION_DIR/himmel.conf") || deny "station config path could not be resolved (fail-closed)"
STATION_LOCAL=$(hook_resolve_m "$STATION_DIR/himmel.conf.local") || deny "station local path could not be resolved (fail-closed)"
STATION_PROFILES=$(hook_resolve_m "${STATION_CONF%/*}/profiles") || deny "station profile directory could not be resolved (fail-closed)"
STATION_DIR_R=$(hook_resolve_m "$STATION_DIR") || deny "station directory could not be resolved (fail-closed)"

ROLES_RAW="" ROLES_CFG=""
if [ -n "${HIMMEL_API_CREDIT_CONFIG:-}" ]; then
    case "$HIMMEL_API_CREDIT_CONFIG" in */*) ROLES_RAW="${HIMMEL_API_CREDIT_CONFIG%/*}/roles.json" ;; *) ROLES_RAW="roles.json" ;; esac
    ROLES_CFG=$(hook_resolve_m "$ROLES_RAW") || deny "the API role map path could not be resolved (fail-closed)"
fi
DARWIN=0
case "${OSTYPE:-}" in darwin*) DARWIN=1 ;; esac
if [ -e /System/Library/CoreServices/SystemVersion.plist ]; then DARWIN=1; fi
if [ "${HIMMEL_GUARD_FORCE_DARWIN:-}" = 1 ]; then DARWIN=1; fi
fold_to() {
    FOLDED="$1"
    [ "$DARWIN" = 1 ] || return 0
    local pair u l
    for pair in Aa Bb Cc Dd Ee Ff Gg Hh Ii Jj Kk Ll Mm Nn Oo Pp Qq Rr Ss Tt Uu Vv Ww Xx Yy Zz; do
        u="${pair%?}"; l="${pair#?}"
        case "$FOLDED" in *"$u"*) FOLDED="${FOLDED//$u/$l}" ;; esac
    done
    return 0
}
fold_to "$STATION_DIR"; F_STATION_DIR="$FOLDED"
fold_to "$STATION_CONF"; F_STATION_CONF="$FOLDED"
fold_to "$STATION_LOCAL"; F_STATION_LOCAL="$FOLDED"
fold_to "$STATION_PROFILES"; F_STATION_PROFILES="$FOLDED"
fold_to "$STATION_DIR_R"; F_STATION_DIR_R="$FOLDED"
fold_to "$ROLES_CFG"; F_ROLES_CFG="$FOLDED"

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
                *config.json*|*config.j\**|*config.\**|*conf\**|*project.conf*|*project.c\**|*project.\**|*proj\**|*himmel.conf*|*profiles/*.conf*|*outside-pr-approvals.jsonl*|*outside-contributors.json*|*outside-\**|*outside-pr-approvals.\**|*outside-contributors.\**|*api-credit/roles*) return 0 ;;
            esac ;;
    esac
    if [ -n "$ROLES_CFG" ]; then
        case "$text" in *"$ROLES_CFG"*|*"$ROLES_RAW"*) return 0 ;; esac
    fi
    case "$text" in
        *"$STATION_DIR/himmel.conf"*|*"$STATION_DIR/profiles/"*|*"$STATION_CONF"*|*"$STATION_LOCAL"*|*"$STATION_PROFILES/"*) return 0 ;;
    esac
    return 1
}

CFG_REAL="${HOME:-/nonexistent}/.himmel/config.json"

operand_clean() {
    local w="${1//[\"\']/}" re='^[0-9]*[<>(]+(.*)$'
    if [[ "$w" =~ $re ]]; then w="${BASH_REMATCH[1]}"; fi
    w="${w#--target-directory=}"
    w="${w%%[;&|)]*}"
    case "$w" in
        \~) w="$HOME" ;;
        \~/*) w="$HOME/${w#\~/}" ;;
    esac
    w="${w/#\$\{HOME\}/$HOME}"
    w="${w/#\$HOME/$HOME}"
    OPERAND="$w"
}

names_guarded_physically() {
    local text="$1" cwd="$2" w o res cfgr fcfg r n_slash=0 n_plain=0
    local -a phys
    phys=()
    set -f
    for w in $text; do
        operand_clean "$w"; o="$OPERAND"
        case "$o" in ""|-*) continue ;; esac
        case "$o" in *'$'*|*'`'*|*'*'*|*'?'*|*'['*|*'{'*) continue ;; esac
        case "$o" in
            */*) [ "$n_slash" -lt 100 ] || continue; n_slash=$((n_slash + 1)) ;;
            *) [ "$n_plain" -lt 100 ] || continue; n_plain=$((n_plain + 1)) ;;
        esac
        case "$o" in /*) ;; *) o="$cwd/$o" ;; esac
        phys[${#phys[@]}]="$o"
    done
    set +f
    [ "${#phys[@]}" -gt 0 ] || return 1
    res=$(hook_resolve_m "${phys[@]}") || deny "a path operand could not be resolved (fail-closed)"
    cfgr=$(hook_resolve_m "$CFG_REAL") || deny "the config path could not be resolved (fail-closed)"
    fold_to "$cfgr"; fcfg="$FOLDED"
    while IFS= read -r r; do
        [ -n "$r" ] || continue
        names_guarded_file "$r" && return 0
        station_path "$r" && return 0
        roles_path "$r" && return 0
        fold_to "$r"
        if [ "$DARWIN" = 1 ] && names_guarded_file "$FOLDED"; then return 0; fi
        if [ -n "$fcfg" ] && [ "$FOLDED" = "$fcfg" ]; then return 0; fi
    done <<EOF
$res
EOF
    return 1
}

raw_names_guarded_physically() {
    local tok
    tok=$(printf '%s' "$input" | tr '"{}[]' ' ') || deny "the payload could not be split into words (fail-closed)"
    names_guarded_physically "$input" "$PWD" && return 0
    [ "$tok" != "$input" ] || return 1
    names_guarded_physically "$tok" "$PWD"
}

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-himmel-config-writes.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
if ! command -v jq >/dev/null 2>&1; then
    names_guarded_file "$input" && deny "jq not found and the payload names a guarded .himmel config file (fail-closed)"
    raw_names_guarded_physically && deny "jq not found and a path in the payload resolves to a guarded .himmel config file (fail-closed)"
    exit 0
fi
if ! printf '%s' "$input" | jq -e 'type == "object"' >/dev/null 2>&1; then
    names_guarded_file "$input" && deny "unparseable payload names a guarded .himmel config file (fail-closed)"
    raw_names_guarded_physically && deny "unparseable payload has a path that resolves to a guarded .himmel config file (fail-closed)"
    exit 0
fi

tool=$(printf '%s' "$input" | jq -r '.tool_name // ""' 2>/dev/null) || tool=""
CFG_REAL="${HOME:-/nonexistent}/.himmel/config.json"
MAX_FILE_PATH_BYTES=4096
# Caps on an apply_patch payload; see the apply_patch branch.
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
    station_path "$p" && deny "$t targets station config $p"
    roles_path "$p" && deny "$t targets the API role map $p: only the operator maps roles (config UI, or node scripts/lib/api-roles.mjs write at their own prompt)"
    fold_to "$p"; fp="$FOLDED"
    case "$fp" in
        */.himmel/config.json|.himmel/config.json|*/.himmel/project.conf|.himmel/project.conf) deny "$t targets $p" ;;
        */.himmel/outside-pr-approvals.jsonl|.himmel/outside-pr-approvals.jsonl|*/.himmel/outside-contributors.json|.himmel/outside-contributors.json) deny "$t targets $p: approvals come from the operator's Telegram approve reply and the allowlist is operator-edited; a worker must not write either store" ;;
    esac
    r=$(hook_resolve_m "$p" 2>/dev/null) || deny "$t target $p could not be resolved (fail-closed)"
    station_path "$r" && deny "$t target $p resolves to station config"
    roles_path "$r" && deny "$t target $p resolves to the API role map ($r)"
    cfg_r=$(hook_resolve_m "$CFG_REAL" 2>/dev/null) || deny "$t: the config path could not be resolved (fail-closed)"
    fold_to "$r"; fr="$FOLDED"
    fold_to "$cfg_r"
    if [ -n "$fr" ] && [ "$fr" = "$FOLDED" ]; then
        deny "$t target $p resolves to ~/.himmel/config.json"
    fi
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
        p=$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // ""' 2>/dev/null) || p=""
        check_path "$tool" "$p"
        exit 0
        ;;
    apply_patch)
        # Codex edits only through apply_patch; the paths are the header lines
        # of the patch text (same parse as block-bank-lift-writes.sh).
        patch=$(printf '%s' "$input" | jq -r '(.tool_input.command // .tool_input.patch // .tool_input.input // "") | if type == "array" then join("\n") else tostring end' 2>/dev/null) || patch=""
        pcwd=$(printf '%s' "$input" | jq -r '.cwd // ""' 2>/dev/null) || pcwd=""
        # Whole-patch rule (codex trims Unicode White_Space, so a
        # header-parse match was a second NO-GO; stop mirroring its parser):
        # deny when the patch text ANYWHERE carries `.himmel` and a config
        # name, whatever the headers, whitespace or encoding. The deny is
        # issued after the header checks below, and only the canonical
        # Add-File-only grammar proved there can lift it.
        lp=$(printf '%s' "$patch$input" | LC_ALL=C tr '[:upper:]' '[:lower:]')
        guarded_mention=0
        if names_guarded_file "$patch$input" || names_guarded_file "$lp"; then
            guarded_mention=1
        fi
        # Additional deny: a header path that RESOLVES to the config without
        # naming .himmel (a symlinked directory or alias).
        # codex trims Unicode White_Space, bash's
        # [[:space:]] does not: strip the multi-byte members too, from header
        # lines and from the extracted path, until stable.
        uni_trim() {
            local v="$1" prev="" u passes=0
            while [ "$v" != "$prev" ]; do
                # Each pass costs O(length) x ~40 expansions, so a header padded
                # with alternating space/NBSP runs is quadratic (7.5 KB took 17 s,
                # 15 KB 98 s): a real header needs two passes at most.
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
        # Bounded cost: the Codex PreToolUse budget is 60 s and
        # its behaviour on a hook timeout is undocumented (the docs only say an
        # MCP hook error/timeout "can fail the hook without blocking"), so a
        # padded patch must DENY here instead of running out the clock. The
        # header loop is fork-free (a case glob pre-filters header lines before
        # the pure-bash trim; paths are collected and resolved by ONE
        # hook_resolve_m call afterwards) and the caps bound what is left.
        # Byte length, not ${#patch}: under a multibyte locale that counts characters.
        plen=$(printf '%s' "$patch" | LC_ALL=C wc -c 2>/dev/null) || plen=$((MAX_PATCH_BYTES + 1))
        plen=$((plen + 0))
        if [ "$plen" -gt "$MAX_PATCH_BYTES" ]; then
            deny "apply_patch payload is $plen bytes, over the $MAX_PATCH_BYTES cap (the guard cannot finish inside the hook budget; split the patch)"
        fi
        # Byte semantics for the per-line cap below (${#ln} counts characters
        # under a multibyte locale); uni_trim matches byte sequences anyway.
        LC_ALL=C
        nhdr=0
        cand=()
        # Canonical Add-File-only grammar (the one exception to the whole-patch
        # rule): a single string `command` field with only LF control characters,
        # a null or string `.cwd` without control characters, and no guarded name
        # in any other payload field. The line scan below proves the rest in one
        # forward pass, so an unknown form never earns the exception.
        canonical_add=0 rel_seen=0 hdr_all="" add_state=begin
        hdrs=()
        if printf '%s' "$input" | jq -e '
            (.tool_input | type == "object" and keys == ["command"]) and
            (.tool_input.command | type == "string" and (explode | all(. >= 32 or . == 10))) and
            (.cwd == null or (.cwd | type == "string" and (explode | all(. >= 32))))
        ' >/dev/null 2>&1 && metadata=$(printf '%s' "$input" | jq -c 'del(.tool_input.command)' 2>/dev/null); then # swallow-ok: a failed metadata read leaves canonical_add=0, so guarded mentions deny
            metadata_lc=$(printf '%s' "$metadata" | tr '[:upper:]' '[:lower:]')
            if ! names_guarded_file "$metadata" && ! names_guarded_file "$metadata_lc"; then canonical_add=1; fi
        fi
        while IFS= read -r ln; do
            # Exact outer markers and exact Add File headers; a +-prefixed line is
            # inert body, including any header-looking text after the +. The
            # header path is kept for the case-folded name check after the scan.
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
            # A header, after trimming only OUTER whitespace, starts with
            # `*** <Verb>: `, so the untrimmed line contains it (sound pre-filter).
            case "$ln" in
                *'*** Add File: '*|*'*** Update File: '*|*'*** Delete File: '*|*'*** Move to: '*) ;;
                *) continue ;;
            esac
            # One pass of uni_trim is O(length) x ~40 removals, so a long header
            # line costs about length squared (200 KB: 40 s, 400 KB: 186 s).
            # No real path exceeds PATH_MAX; deny before any per-line work.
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
            # A relative patch path (a `~`-led one included, codex does not
            # expand it) resolves against the payload cwd. The path is checked
            # as written AND Unicode-trimmed (codex trims; a file literally
            # named with a trailing NBSP is the as-written variant).
            uni_trim "$p"
            trimmed="$UNI_TRIMMED"
            for p in "$p" "$trimmed"; do
                case "$p" in
                    /*|"") ;;
                    *) [ -n "$pcwd" ] && p="$pcwd/$p" ;;
                esac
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
            # A failed batch (e.g. one path over the OS argument limit) must
            # DENY: an empty result would read as "nothing resolves to it".
            resolved=$(hook_resolve_m "${cand[@]}" 2>/dev/null) || deny "apply_patch paths could not be resolved (an oversized path?); split the patch"
            fold_to "$cfg_res"; f_cfg_res="$FOLDED"
            while IFS= read -r r; do
                station_path "$r" && deny "an apply_patch target resolves to station config"
                roles_path "$r" && deny "an apply_patch target resolves to the API role map ($r)"
                fold_to "$r"; f_r="$FOLDED"
                [ "$f_r" = "$f_cfg_res" ] && deny "an apply_patch target resolves to ~/.himmel/config.json"
                case "$f_r" in */.himmel/project.conf) deny "an apply_patch target resolves to a project file ($r)" ;; esac
                case "$f_r" in */.himmel/outside-pr-approvals.jsonl|*/.himmel/outside-contributors.json) deny "an apply_patch target resolves to an outside-review store ($r)" ;; esac
                deny_station_env apply_patch "$r" "$r"
            done <<EOF
$resolved
EOF
        fi
        if [ "$guarded_mention" = 1 ]; then
            # The exception needs the whole grammar proved: closed by End Patch,
            # a string absolute cwd for any relative target, and no header path
            # (joined with the cwd) naming a guarded file in any letter case.
            if [ "$canonical_add" = 1 ]; then
                [ "$add_state" = end ] || canonical_add=0
                if [ "$rel_seen" = 1 ]; then case "$pcwd" in /*) ;; *) canonical_add=0 ;; esac; fi
                if [ "${#hdrs[@]}" -gt 0 ]; then hdr_all=$(printf '\n%s' "${hdrs[@]}"); fi
                hdr_lc=$(printf '%s' "$hdr_all" | tr '[:upper:]' '[:lower:]')
                if names_guarded_file "$hdr_all" || names_guarded_file "$hdr_lc"; then canonical_add=0; fi
            fi
            [ "$canonical_add" = 1 ] || deny "apply_patch payload names a guarded config file outside the canonical Add File grammar (whole-patch rule; a patch that only mentions the path in its content is refused unless it is a plain Add File report whose + body carries the mention)"
        fi
        exit 0
        ;;
    Bash) ;;
    *) exit 0 ;;
esac

cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null) || cmd=""
[ -n "$cmd" ] || exit 0

# CR is stripped ONLY for the substring detection below. The command-word
# allowlist sees the raw text, so a program named `cat<CR>` is not `cat`.
lc=$(printf '%s' "${cmd//$'\r'/}" | tr '[:upper:]' '[:lower:]')
# The restore writes the whole config set and accept silences the watcher; both,
# and a new restore seed, are the operator's (Telegram bridge or their own prompt),
# never a session's. list and check stay allowed. ANSI-C escapes are decoded and
# quotes and backslashes stripped first, so $'\x72estore', 'restore' or acc\ept is
# still the verb; so is the sourced form (config_audit_main, _ca_node, _ca_restore).
# Decoding runs on the case-kept text (\u and \U differ) and must shrink it each
# pass; an escape that does not decode (a shell without \u) is refused.
lcv="${cmd//$'\r'/}"; lcv="${lcv//\$\'/\'}"; lcv="${lcv//\$\"/\"}"
while [[ "$lcv" =~ \\(x[0-9a-fA-F]{1,2}|u[0-9a-fA-F]{1,4}|U[0-9a-fA-F]{1,8}|[0-7]{1,3}) ]]; do
    _e="${BASH_REMATCH[1]}"
    { case "$_e" in [xuU]*) _ch=$(printf %b "\\$_e") ;; *) _ch=$(printf %b "\\0${_e}") ;; esac; } 2>/dev/null
    _n=${#lcv}
    lcv=${lcv/"\\$_e"/"$_ch"}
    [ "${#lcv}" -lt "$_n" ] || deny "the command carries an escape (\\$_e) the guard cannot decode"
done
lcv=$(printf '%s' "$lcv" | tr -d "\"'\\\\" | tr '[:upper:]' '[:lower:]')
# A command naming the audit or restore helper is spelled plainly: the shell
# would otherwise build the verb the guard reads (a variable, $'..', $(..),
# backticks, brace expansion). A $NAME/ path prefix is the one expansion kept.
_ckw='(config-audit|config_audit|config-restore|_ca_(js|node|restore))'
if [[ "$lc" =~ $_ckw ]] || [[ "$lcv" =~ $_ckw ]]; then
    _plain="the config audit or restore helper is named with shell expansion; spell it plainly (a \$NAME/ path prefix is fine), e.g. bash \"\$HIMMEL_REPO/scripts/lib/config-audit.sh\" list"
    _rest=$(printf '%s' "$cmd" | sed -E 's/\$[A-Za-z_][A-Za-z0-9_]*\///g')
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
if [[ "$lcv" =~ api-roles\.mjs[^\|\;\&]*[[:space:]]write([^a-z0-9_-]|$) ]]; then
    deny "a session runs api-roles.mjs write. Only the operator maps API roles (the config UI, or node scripts/lib/api-roles.mjs write at their own prompt); read-only: api-roles.mjs check"
fi

cmd_cwd=$(printf '%s' "$input" | jq -r '.cwd // ""') || deny "the payload cwd could not be read (fail-closed)"
[ -n "$cmd_cwd" ] || cmd_cwd="$PWD"

config_dir_operand() {
    local o="$1" f r
    while :; do
        case "$o" in
            ?*/.|?*/\*) o="${o%/?}" ;;
            ?*/) o="${o%/}" ;;
            *) break ;;
        esac
    done
    fold_to "$o"; f="$FOLDED"
    case "$f" in .himmel|*/.himmel) return 0 ;; esac
    case "$o" in /*) ;; *) o="$cmd_cwd/$o" ;; esac
    r=$(hook_resolve_m "$o") || deny "a destination ($o) could not be resolved (fail-closed)"
    fold_to "$r"; f="$FOLDED"
    case "$f" in */.himmel) return 0 ;; esac
    [ "$f" = "$F_STATION_DIR_R" ] && return 0
    [ "$f" = "${F_STATION_CONF%/*}" ] && return 0
    [ "$f" = "$F_STATION_PROFILES" ] && return 0
    return 1
}

config_dir_destination() {
    local t w o seg_verb="" last="" tdir="" expect_t=0 skip_next=0 re_op='^[0-9]*[<>]+$' re_red='^[0-9]*[<>]'
    DEST_VERB=""
    case "$cmd" in *cp*|*mv*|*rsync*|*install*) ;; *) return 1 ;; esac
    t="${cmd//[;&|]/ ; }"; t="${t//$'\n'/ ; }"
    set -f
    for w in $t ";"; do
        if [ "$w" = ";" ]; then
            case "$seg_verb" in
                cp|mv|rsync|install)
                    o="${tdir:-$last}"
                    if [ -n "$o" ] && config_dir_operand "$o"; then DEST_VERB="$seg_verb"; set +f; return 0; fi ;;
            esac
            seg_verb="" last="" tdir="" expect_t=0 skip_next=0
            continue
        fi
        if [ "$skip_next" = 1 ]; then skip_next=0; continue; fi
        if [[ "$w" =~ $re_op ]]; then skip_next=1; continue; fi
        if [[ "$w" =~ $re_red ]]; then continue; fi
        operand_clean "$w"; o="$OPERAND"
        [ -n "$o" ] || continue
        if [ -z "$seg_verb" ]; then
            case "$o" in
                *=*|-*|sudo|env|command|nohup|time|exec|nice|if|then|else|elif|while|until|do|\!|\{) continue ;;
            esac
            seg_verb="${o##*/}"
            continue
        fi
        if [ "$expect_t" = 1 ]; then tdir="$o"; expect_t=0; continue; fi
        if [ "$seg_verb" != rsync ]; then
            case "$w" in
                -t|--target-directory) expect_t=1; continue ;;
                --target-directory=*) tdir="$o"; continue ;;
                -t?*) tdir="${o#-t}"; continue ;;
                -[!-]*t) expect_t=1; continue ;;
            esac
        fi
        case "$w" in -*) continue ;; esac
        last="$o"
    done
    set +f
    return 1
}

if config_dir_destination; then
    deny "$DEST_VERB onto a config directory replaces the files in it without naming one (the operator's ~/.himmel holds config.json and the station config): copy single named files with the file tools, or ask the operator to do it at their own prompt"
fi

if ! names_guarded_file "$cmd" && ! names_guarded_file "$lc"; then
    names_guarded_physically "$cmd" "$cmd_cwd" || exit 0
fi
# rm/mv/unlink as a command word: every such command denies below, so the row is
# written from deny(). The first word naming a guarded file is the row's path.
if [[ "$lc" =~ (^|[^a-z0-9_.-])(rm|mv|unlink)([[:space:]]|$) ]]; then
    ATTEMPT="${BASH_REMATCH[2]}" ATTEMPT_FILE="$STATION_DIR"
    set -f
    for _w in $(printf '%s' "$cmd" | tr -d "\"'"); do
        names_guarded_file "$_w" || continue
        _w="${_w%%[;&|<>)]*}" # an attached separator is not part of the path
        case "$_w" in \~/*) _w="$HOME/${_w#\~/}" ;; /*) ;; *) _w="$(printf '%s' "$input" | jq -r '.cwd // "."' 2>/dev/null)/$_w" ;; esac # swallow-ok: the audit row's path only; the deny below never reads it
        ATTEMPT_FILE="$_w"; break
    done
    set +f
    SESSION=$(printf '%s' "$input" | jq -r '.session_id // ""' 2>/dev/null) || SESSION="" # swallow-ok: audit-row metadata; the deny never reads it
fi

# The command names the file. Structural allow-list (no shell splitter): ALLOW only when
#   1. every character is in [A-Za-z0-9 _./~:=,@+-] - no quote, $, backtick,
#      brace, paren, ; & | < > * ? [ ] # ! backslash, tab, CR or newline, so
#      there is nothing to parse: no chaining, redirect, substitution, glob;
#   2. the first word is a bare reader name (a path or VAR= prefix is not);
#   3. no option can put a file in an output position (-o/-O in any short
#      cluster, --output*, jq --arg*/--rawfile/--slurpfile) and no +command
#      argument. less is NOT a listed reader: +v launches an editor, -O logs
#      to a file, and interactive less has shell escapes.
# LC_ALL=C keeps the character ranges byte-exact under a UTF-8 locale.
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
    *) deny "the command names a guarded .himmel config file under '$w', not a listed plain reader (cat jq grep head tail wc stat ls diff sha256sum; less is out: +v opens an editor, -O logs to a file). Reads: \`jq .graphify ~/.himmel/config.json\`, \`cat ~/.himmel/config.json\`, or the Read tool" ;;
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
