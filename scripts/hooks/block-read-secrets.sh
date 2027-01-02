#!/usr/bin/env bash
# PreToolUse hook for Bash/Read/Grep.
#
# Blocks tool calls that would read or print the contents of secret files
# (.env, .envrc, *.pem, *.key, id_rsa, id_ed25519, credentials.json,
# secrets.y[a]ml, *.p12, *.pfx). Pattern after block-edit-on-main.sh.
#
# Memory: feedback_secrets_handling.md — "never cat .env or secret files;
# ask user to echo specific values via `!` prefix; narrow grep if file
# must be read." Plugs the friction case where an overly-broad grep on
# .env leaked a Jira API token mid-session.
#
# Detection model:
#   * Read tool   → block when file_path matches a secret pattern
#   * Grep tool   → block when path matches a secret pattern
#   * Bash/PS tool → split the command into clauses at shell separators
#                    (; | & ( ) ` newlines); for each clause the first token
#                    that isn't an env-assignment / wrapper (sudo,doas,env,
#                    xargs) / shell keyword is the COMMAND. Block when that
#                    command is a reader (cat/grep/head/jq/sed/awk/…) AND a
#                    secret-file arg follows, OR on a `< secretfile` redirect.
#                    In-place sed/awk (`-i`) is carved out per-clause. This
#                    command-position model replaced a global
#                    reader-OR-secret scan that false-positived on inline
#                    interpreter bodies (`node -e "…obj.key…file…"`).
#
# Reader command list intentionally narrow: cat/grep/head/jq/sed/awk/etc.
# In-place forms of sed and awk (`sed -i …`, `awk -i inplace …`) are
# carved out below since they rewrite in place without piping content
# to stdout. Interactive editors (`vim`, `nano`, `vi`, `nvim`, `emacs`)
# and the read-only `view` are NOT in the reader list at all — they
# never surface content to Claude as a tool result.
# Write-only ops (echo >, tee, mv, docker -v) are also not blocked. Since
# exfil does not need a reader, so g4_clause also denies: a secret
# handed to an upload or archive tool (curl/wget/nc/tar/zip, `-d @.env`,
# `-F f=@.env`, `--post-file=.env`), a secret as the SOURCE of cp/scp/rsync,
# and env dumps (bare env/printenv/set/declare -p/export -p, `echo $X_TOKEN`,
# `gh auth token`, gcloud print-access-token / print-identity-token /
# config-helper). g4_secret_path adds .netrc,
# .npmrc, ~/.aws, ~/.kube, docker config, gh hosts.yml,
# ~/.claude/.credentials.json, terraform.tfstate, the whole ~/.config/gcloud
# tree, api-credit*/key-*.env and the api-credit state directories,
# ~/.ssh/* (not .pub/known_hosts/config) and /proc/*/environ. `systemctl
# show-environment` (with or without --user), `systemctl show` with no operand
# or a -p / --property list naming Environment, and a busctl/gdbus/dbus-send
# clause on the systemd Manager with Environment, GetAll or introspect are denied
# the same way.
# Another entry adds
# shell tracing that can print the inherited environment (`bash -x`, `-o xtrace`,
# `set -x`, SHELLOPTS=xtrace, BASH_XTRACEFD; denied even under `env -i`). Another entry adds
# a python/node/bun/deno command that prints the whole environment or reads
# /proc/*/environ (interp_env_dump; a single named key still passes).
#
# Known limitations (consciously accepted — gate targets accidental leaks,
# not a determined attacker):
#   * `bash -c 'cat .env'` IS now caught: when the clause command
#     resolves to a shell interpreter (bash/sh/zsh/dash/ksh/ash), the matcher
#     takes the body's first statement from `-c '<body>'` and rescans it (the
#     body is real shell, so this is FP-free — unlike node -e / python -c
#     non-shell bodies). The body is rejoined into its own
#     command text and scanned by a recursive scan_clause call, so it gets
#     every outer rule, including glob expansion under its OWN quoting:
#     `bash -c 'cat .e*'` globs `.e*` against cwd and denies, while
#     `bash -c 'grep -v ".*" f'` keeps its quoted pattern literal. Nested
#     `bash -c "bash -c '...'"` recurses the same way; past SCAN_MAX_DEPTH (4)
#     the clause denies. Interpreter options with a separate value (`-o x`,
#     `+O x`, `--rcfile f`) are stepped over on the way to `-c`. A secret
#     passed as a POSITIONAL into the body (`bash -c 'cat "$1"' _ .env`)
#     reaches the reader via `$1`. That is the variable-indirection gap below,
#     not a literal arg. Scanning stops at the body's closing quote, so a
#     trailing positional after a NON-secret body read is not over-blocked.
#
#     rounds 5-6 checked `prev` against RAW TEXT
#     ("-e"/"--regexp", or the command's own name for position 0). That is
#     spoofable — `-f`/`--file` accepts ANY string as its value, so
#     `grep -f --regexp .env` makes `-f` consume the literal text
#     "--regexp" as its (nonsense) filename, and `.env` — the real target
#     grep -f left over — was wrongly exempted next, because a text
#     comparison cannot tell "a genuine --regexp flag" from "a token that
#     merely SAYS --regexp because it was crafted as -f's value". Position
#     (0 or not) and "was this token just consumed as -f/--file's value"
#     are now tracked as explicit, one-token-at-a-time ARMED STATE
#     (`at_pos0`/`expect_pattern_val`/`expect_file_val`, which a recursed
#     `-c` body gets from its own scan_clause call) instead of being inferred by comparing a
#     token's text — text an adversarial -f/--file value can always be
#     crafted to collide with, state cannot.
#
#     One more narrowing, for grep, egrep and fgrep
#     ONLY: a short-flag cluster made only of letters that take no value
#     (`-n`, `-rn`, `-nE`) leaves the slot armed, so `grep -n '\.env' f` has
#     its pattern exempt like `grep '\.env' f`. A letter that takes a value
#     (A B C D d e f m), a digit, a long option or any other word closes it as
#     before (`grep -m 1 '.env' f`, `grep -ne '.env' f` still scan the quoted
#     word), and rg, sed and awk are unchanged. The slot holds a pattern only
#     while no later option supplies one. GNU grep permutes its arguments, so
#     with a later -e, -f, -eVAL, --regexp or --file (sed's --expression, awk's
#     --source) the quoted word is a file the command reads and is scanned
#     (rs_pattern_from_option), flagless slot included: `grep -n '.env' -e TOKEN`
#     reads .env. A later token that holds an expansion (`$O`, `$(...)`, a
#     backtick body) counts as well, because it may expand to one of those
#     options. A `|`, `;`, `&` or `(` inside a quoted word does not split the
#     clause: a command the tokenizer read is cut at its own segments
#     (rs_segment_clauses), so `grep -nE '\.env|x' f` is one clause,
#     `cat 'a|b' .env` reads .env and `echo 'grep '; cat .env; echo 'b'` is
#     three clauses. A command the tokenizer did not read, one with a
#     heredoc or a comment, and one whose `${...}` guard_unwrap had to rewrite
#     before it could read it, keep the plain split above, which ignores
#     quotes. On that split the short-flag cluster closes the slot as on main
#     (it cuts at a backtick or an ampersand and leaves no mark of it), so
#     `grep -n '.env' ...` there scans the quoted word. A process substitution
#     (`<(`, `>(`) closes the slot like `$(`. Under a bare xargs directly before
#     the reader the quoted word is not exempt, since its arguments can come
#     from a file or a pipe. The wrapper tracking keeps only the LAST wrapper, so
#     that holds for `xargs grep` only. Still allowed, accepted and ticketed
#     gaps (main refused the flagged forms): xargs followed by another wrapper
#     (`xargs nice|sudo|env|timeout 5|command|nohup|time grep -n '.env' < opts`),
#     `/usr/bin/xargs grep ...`, `xargs stdbuf -o0 grep ...` (the child pass
#     does not see xargs), zsh's `grep -n '.env' =(true) -e TOKEN` (a mid-command
#     paren carries no mark), and `?e` or `[-]e` reaching a planted file
#     named -e that the hook's own glob cannot see (after a cd, or by the
#     same command).
#     A nested shell body (bash -c, eval) is one quoted word there,
#     and guard_unwrap reads it again from its own words. rs_body_pass reads
#     the string that ssh, su, runuser, watch, rbash, fish, csh and tcsh run,
#     the text echo or printf pipes into a shell or a here-string feeds it, and
#     the string literals of python, node or awk code that shells out. A body
#     held in a variable and run by eval is not read. `bash -c` is refused. The
#     tracing check reads a quoted multi-word argument as data unless a
#     shell word (set, shopt, eval, bash, SHELLOPTS, ...) shares its text
#     (g4_text_traces): a Jira JQL or a chat reply that names the option or
#     holds a `{` no longer reads as tracing turned on.
#   * A QUOTED value to some OTHER tool-specific file-reading long option at
#     position zero — i.e. as the reader's ONLY argument with nothing before
#     it, which no real invocation of such a flag looks like (a file-reading
#     flag always takes a value, so it is never the last/only token) — is
#     structurally unreachable. The jq program word is exempt only as a
#     quoted program that holds no dollar sign and no backtick; every other
#     form gets the full scan.
#   * A quoted PATTERN containing whitespace (`grep 'foo .env' file.txt`)
#     is split into multiple tokens by this tokenizer's naive IFS word-split
#     BEFORE the quote check ever runs (the header above already says
#     "shell quoting is intentionally NOT parsed") — the trailing fragment
#     (`.env'`) is scanned on its own and can still false-block. This is the
#     SAME class of false positive the pattern exemption exists to fix, just for a
#     multi-word pattern instead of a single-word one; closing it needs a
#     real quote-spanning scan across tokens, which is a materially bigger
#     change than this ticket's ask and its own risk (a fragile parser is
#     itself a source of future bugs). Deliberately left as a documented,
#     accepted false positive rather than attempted here — costs a cycle,
#     never a leak (the bypass hint below names the recovery).
#   * Wrappers {sudo,doas,env,xargs,time,nice,command,nohup,timeout} are
#     stepped over to find the real command: after a wrapper the
#     hunt skips its flags, the separate value of its known value-taking flags
#     (wrapper_flag_takes_value: `nice -n 5`, `sudo -u u`, `timeout -s KILL`)
#     and timeout's one DURATION operand, so `timeout 5 cat .env`,
#     `nice -n5 cat .env` and `sudo -u u cat .env` deny. The command word is
#     matched with its quotes removed, so `'cat' .env` denies too.
#
# Hook input arrives on stdin as JSON. Exit codes:
#   0 — allow (default)
#   2 — block; stderr is shown to Claude and the user
#
# Bypass: set READ_SECRETS_OK=1 in the shell that launched Claude Code
# (Claude cannot inject env vars into hooks). Session-sticky; restart to
# re-enable. Or comment the hook in .claude/settings.json.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../guardrails/lib.sh" ] && . "$SCRIPT_DIR/../guardrails/lib.sh"; } 2>/dev/null; then
    echo "block-read-secrets: cannot source guardrails/lib.sh — refusing to evaluate" >&2
    exit 2
fi

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-read-secrets.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
if ! command -v jq >/dev/null 2>&1; then
    echo "block-read-secrets: jq not on PATH — refusing to evaluate; install jq or comment the hook in .claude/settings.json" >&2
    exit 2
fi

input=""
IFS= read -r -d '' input 2>/dev/null || true
case "$input" in
    *[![:space:]]*) ;;
    *) echo "block-read-secrets: empty/blank stdin - failing closed" >&2; exit 2 ;;
esac
SOH=$'\001'
if ! result=$(jq -r --arg sep "$SOH" '
    def chk: if contains($sep) then error("delimiter-collision") else . end;
    ((.tool_name // "")|tostring|chk) + $sep +
    ((.tool_input.file_path // "")|tostring|chk) + $sep +
    ((.tool_input.path // "")|tostring|chk) + $sep +
    ((.tool_input.glob // "")|tostring|chk) + $sep +
    ((.tool_input.command // "")|tostring)
' <<<"$input" 2>/dev/null); then
    echo "block-read-secrets: unparseable input or field-delimiter collision — failing closed" >&2
    exit 2
fi
tool="${result%%$'\001'*}"
_rd_rest="${result#*$'\001'}"
_rd_fp="${_rd_rest%%$'\001'*}"
_rd_rest="${_rd_rest#*$'\001'}"
_rd_gpath="${_rd_rest%%$'\001'*}"
_rd_rest="${_rd_rest#*$'\001'}"
_rd_glob="${_rd_rest%%$'\001'*}"
_rd_cmd="${_rd_rest#*$'\001'}"

HARNESS_TOKEN_GLOBS=()
_hr_args=()
for _hr_f in "$SCRIPT_DIR/../harnesses"/*.json; do _hr_args+=(--rawfile "${_hr_f##*/}" "$_hr_f"); done
if _hr_out=$(jq -nr "${_hr_args[@]}" --arg out tokens -f "$SCRIPT_DIR/../harnesses/registry.jq" 2>&1) \
    && [ -n "$_hr_out" ]; then
    while IFS= read -r _hr_f; do
        HARNESS_TOKEN_GLOBS[${#HARNESS_TOKEN_GLOBS[@]}]="${_hr_f%$'\r'}"
    done <<<"$_hr_out"
elif [ "${READ_SECRETS_OK:-0}" != "1" ]; then
    printf 'block-read-secrets: the harness registry %s cannot be read, so the token paths are unknown — failing closed\n%s\nFix the descriptor with the Edit tool, or relaunch with READ_SECRETS_OK=1 (operator only).\n' \
        "$SCRIPT_DIR/../harnesses" "$_hr_out" >&2
    exit 2
fi

_canon_parent() {
    local d="$1" cur="" rest comp
    _CP_OUT=""
    case "$d" in
        /) _CP_OUT=/; return 0 ;;
        /*) ;;
        *) _CP_OUT=$(guard_canon_path "$d") || return 1; return 0 ;;
    esac
    case "$d" in
        */|*//*|*/./*|*/../*|*/.|*/..|*$'\n'*) _CP_OUT=$(guard_canon_path "$d") || return 1; return 0 ;;
    esac
    if [ -n "${_CP_REAL-}" ] && [ "${d%/*}" = "$_CP_REAL" ] && [ ! -L "$d" ]; then _CP_OUT="$d"; return 0; fi
    rest="${d#/}"
    while [ -n "$rest" ]; do
        comp="${rest%%/*}"
        case "$rest" in */*) rest="${rest#*/}" ;; *) rest="" ;; esac
        cur="$cur/$comp"
        if [ -L "$cur" ]; then
            _CP_OUT=$(guard_canon_path "$d") || return 1
            return 0
        fi
    done
    _CP_REAL="${d%/*}"
    _CP_OUT="$d"
}

# shellcheck disable=SC2016 # the written forms of $CODEX_HOME, in the lower case the paths are compared in
HARNESS_TOKEN_GLOBS=(${HARNESS_TOKEN_GLOBS[@]+"${HARNESS_TOKEN_GLOBS[@]}"} '/$codex_home/auth.json' '/${codex_home}/auth.json')
if [ -n "${CODEX_HOME:-}" ]; then
    case "$CODEX_HOME" in /*) ;; *) CODEX_HOME=$PWD/$CODEX_HOME ;; esac
    _canon_parent "$CODEX_HOME" || _CP_OUT=$CODEX_HOME
    for _hr_f in "${CODEX_HOME%/}" "${_CP_OUT%/}"; do
        _tolower_ascii "$_hr_f"
        HARNESS_TOKEN_GLOBS[${#HARNESS_TOKEN_GLOBS[@]}]="${_TOLOWER_OUT//[][*?\\]/?}/auth.json"
    done
fi

_fp_token_globs() {
    local g
    _FP_TAILS='|' _FP_ANY=()
    for g in ${HARNESS_TOKEN_GLOBS[@]+"${HARNESS_TOKEN_GLOBS[@]}"}; do
        case "$g:${g##*/}" in
            */*:*[][*?\\]* | [!/]*:"$g") _FP_ANY[${#_FP_ANY[@]}]=$g ;;
            *) _FP_TAILS="$_FP_TAILS${g##*/}|" ;;
        esac
    done
}
_fp_token_globs

_fp_plain_file() {
    local t="$1" b d nc=0 hit=0
    case "$t" in
        /*) ;;
        *) return 1 ;;
    esac
    case "$t" in */) t="${t%/}"; [ -d "$t" ] || return 1 ;; esac
    case "$t" in
        *[\'\"\\]*|*$'\n'*|*/|*/.|*/..|'') return 1 ;;
    esac
    if [ -f "$t" ]; then _FP_DIRECTORY=0; elif [ ! -d "$t" ]; then return 1; fi
    [ ! -L "$t" ] || return 1
    b="${t##*/}"; d="${t%/*}"; [ -n "$d" ] || d=/
    if [ "${_FP_DIR-}" != "$PWD|$d" ]; then
        _FP_DIR="$PWD|$d"; _FP_OK=0
        local c
        _canon_parent "$d" || return 1
        c="$_CP_OUT"; _FP_CANON="$c"
        if shopt -q nocasematch; then nc=1; fi
        shopt -s nocasematch
        case "$d/" in *.ssh*|*config-audit*|*.himmel/secrets/*|*.himmel/cr-floor-key/*|*peer-bridge*|*gcloud*|*legacy_credentials*|*api-credit*) hit=1 ;; esac
        case "$c/" in *.ssh*|*config-audit*|*.himmel/secrets/*|*.himmel/cr-floor-key/*|*peer-bridge*|*gcloud*|*legacy_credentials*|*api-credit*) hit=1 ;; esac
        [ "$nc" = 1 ] || shopt -u nocasematch
        [ "$hit" = 1 ] || _FP_OK=1
        hit=0; nc=0
    fi
    [ "$_FP_OK" = 1 ] || return 1
    if shopt -q nocasematch; then nc=1; fi
    shopt -s nocasematch
    case "$b" in
        *.env*|*id_rsa*|*id_ed25519*|*credentials*|*secrets*|*.pem*|*.key*|*.p12*|*.pfx*) hit=1 ;;
        *.netrc*|*_netrc*|*.npmrc*|*.pgpass*|*.pypirc*|*terraform.tfstate*|*shadow*) hit=1 ;;
        *.ssh*|*.aws*|*.kube*|*.gnupg*|*config*|*hosts.yml*|*environ*) hit=1 ;;
        *auth.json*|*oauth*|*token*|*adc.json*) hit=1 ;;
        *cr-floor-key*|*peer-bridge*|*api-credit*|*gcloud*) hit=1 ;;
    esac
    local g
    local -a globs
    globs=(${_FP_ANY[@]+"${_FP_ANY[@]}"})
    case "$_FP_TAILS" in *"|$b|"*) globs=("${HARNESS_TOKEN_GLOBS[@]}") ;; esac
    for g in ${globs[@]+"${globs[@]}"}; do
        # shellcheck disable=SC2254 # a descriptor token path is a glob
        case "$t" in $g) hit=1 ;; esac
        # shellcheck disable=SC2254
        case "$_FP_CANON/$b" in $g) hit=1 ;; esac
    done
    [ "$nc" = 1 ] || shopt -u nocasematch
    [ "$hit" = 0 ]
}

RS_EDIT_WORD='(^|[^A-Za-z0-9_])(g?sed|ssed|ed|ex|perl|p?rename|n?vim?)([^A-Za-z0-9_]|$)'
is_secret_path() {
    [ -z "${CR_FLOOR_KEY_DIR:-}" ] && _fp_plain_file "$1" && return 1
    local n="$1" by
    case "$n" in
        */ | */. | */[\'\"] | */.[\'\"])
            n="${n//[\'\"]/}"
            while :; do
                case "$n" in */?*/ | ?*/) n="${n%/}" ;; */?*/. | ?*/.) n="${n%/.}" ;; *) break ;; esac
            done
            case "$n" in
                /*) [ -z "${_rd_cmd:-}" ] || [ -d "$n" ] || n="$1" ;;
                [sy]/*/* | [0-9$]*[sy]/*/*)
                    by="${cmdtok:-}"; by="${by//[\'\"\\]/}"; by="${by##*/}"
                    if is_reader_cmd "$by"; then :; else by="${_rd_cmd:-}"; fi
                    if [[ $by =~ $RS_EDIT_WORD ]]; then [ -d "$n" ] || n="$1"; fi ;;
            esac ;;
    esac
    is_secret_basename "$n" && return 0
    g4_secret_path "$1"
}

login_token_path() {
    local b="${1##*/}" g
    for g in ${HARNESS_TOKEN_GLOBS[@]+"${HARNESS_TOKEN_GLOBS[@]}"}; do
        # shellcheck disable=SC2254 # a descriptor token path is a glob
        case "$1" in $g) return 0 ;; esac
    done
    case "$1" in
        */.codex/auth.json|*/.gemini/oauth_creds.json) return 0 ;;
        */.gemini/gemini-credentials.json|*/.gemini/mcp-oauth-tokens*.json) return 0 ;;
        */userdata/providers/?*/?*)
            case "$b" in auth.json|oauth_creds.json|*token*|*oauth*|*credentials*) return 0 ;; esac ;;
    esac
    return 1
}

codex_home() {
    [ -e "$1/auth.json" ] || [ -L "$1/auth.json" ] || return 1
    [ -e "$1/config.toml" ] || [ -e "$1/installation_id" ] || [ -e "$1/auth.json.lock" ] || [ -d "$1/sessions" ]
}

login_add() {
    local d=${1%/*} f
    [ -e "$1" ] || [ -L "$1" ] || return 0
    if ! _canon_parent "${d:-/}"; then LOGINS[${#LOGINS[@]}]='?'; return 0; fi
    f=${_CP_OUT%/}/${1##*/}
    _tolower_ascii "$f"
    if [[ $_TOLOWER_OUT != "$lower"/* ]]; then
        [ "$follow" = 1 ] || return 0
        f=$1
        _tolower_ascii "$f"
        [[ $_TOLOWER_OUT == "$lower"/* ]] || return 0
    fi
    LOGINS[${#LOGINS[@]}]=${f:$((${#dir} + 1))}
}

unset KNOWN_LOGINS RS_HERE
KNOWN_LOOKED=0
known_logins() {
    local home=${HOME:-/} g f noglob=0
    [ "$KNOWN_LOOKED" = 0 ] || return 0
    home=${home%/} KNOWN_LOGINS=() KNOWN_LOOKED=1
    case $- in *f*) noglob=1 ;; esac
    set +f
    for g in ${HARNESS_TOKEN_GLOBS[@]+"${HARNESS_TOKEN_GLOBS[@]}"}; do
        case "$g" in '*/'*) ;; *) continue ;; esac
        for f in "$home"/${g#??}; do
            if [ -e "$f" ] || [ -L "$f" ]; then KNOWN_LOGINS[${#KNOWN_LOGINS[@]}]=$f; fi
        done
    done
    if [ -n "${CODEX_HOME:-}" ]; then KNOWN_LOGINS[${#KNOWN_LOGINS[@]}]=${CODEX_HOME%/}/auth.json; fi
    for f in "$home"/.himmel/codex-profiles/*/auth.json; do
        if codex_home "${f%/*}"; then KNOWN_LOGINS[${#KNOWN_LOGINS[@]}]=$f; fi
    done
    [ "$noglob" = 0 ] || set -f
}

logins_in() {
    local dir=$1 follow=${2:-0} home=${HOME:-/} lower g f d found seen='' noglob=0
    local -a links keep
    LOGINS=()
    [ -d "$dir" ] || return 0
    case "$dir" in . | ./) dir=$PWD ;; /*) ;; *) dir=$PWD/${dir#./} ;; esac
    case "$dir" in /*[!/]/) dir=${dir%/} ;; esac
    _canon_parent "$dir" || return 0
    dir=${_CP_OUT%/} home=${home%/}
    known_logins
    _tolower_ascii "$dir"; lower=$_TOLOWER_OUT
    case $- in *f*) noglob=1 ;; esac
    set +f
    for g in ${HARNESS_TOKEN_GLOBS[@]+"${HARNESS_TOKEN_GLOBS[@]}"}; do
        # shellcheck disable=SC2053 # a descriptor token path is a glob
        if [[ $lower == ${g%/*} ]]; then
            if [ ! -r "$dir" ] || [ ! -x "$dir" ]; then LOGINS[${#LOGINS[@]}]='?'; fi
            for f in "$dir"/${g##*/}; do
                if [ -e "$f" ] || [ -L "$f" ]; then LOGINS[${#LOGINS[@]}]=${f##*/}; fi
            done
        fi
        case "$g" in
            '*/'*) for f in "$dir"/${g#??}; do login_add "$f"; done ;;
        esac
    done
    for f in ${KNOWN_LOGINS[@]+"${KNOWN_LOGINS[@]}"}; do login_add "$f"; done
    for f in "$dir"/auth.json "$dir"/*/auth.json "$dir"/.[!.]*/auth.json; do
        if codex_home "${f%/*}"; then login_add "$f"; fi
    done
    links=()
    if [ "$follow" = 1 ]; then
        for f in "$dir"/* "$dir"/.[!.]*; do
            if [ -L "$f" ] && [ -d "$f" ]; then links[${#links[@]}]=$f; fi
        done
    fi
    [ "$noglob" = 0 ] || set -f
    case "$lower/" in
        */userdata/providers/*) g=$dir ;;
        */userdata/) g=$dir/providers ;;
        *) g=$dir/userdata/providers ;;
    esac
    for d in "$g" "$home/.t3/userdata/providers"; do
        [ -d "$d" ] && _canon_parent "$d" && [ "$_CP_OUT" != "$seen" ] || continue
        case "$_CP_OUT/" in "$dir"/*) ;; *) continue ;; esac
        d=$_CP_OUT seen=$_CP_OUT
        if ! found=$(find "$d" -maxdepth 3 ! -type d \( -iname auth.json -o -iname '*token*' -o -iname '*oauth*' -o -iname '*credentials*' \) 2>/dev/null); then
            LOGINS[${#LOGINS[@]}]='?'
        fi
        while IFS= read -r f; do
            if [ -n "$f" ]; then LOGINS[${#LOGINS[@]}]=${f#"$dir"/}; fi
        done <<<"$found"
    done
    [ "${#links[@]}" -gt 0 ] || return 0
    keep=(${LOGINS[@]+"${LOGINS[@]}"})
    for d in "${links[@]}"; do
        logins_in "$d"
        for f in ${LOGINS[@]+"${LOGINS[@]}"}; do keep[${#keep[@]}]=${d##*/}/$f; done
    done
    LOGINS=(${keep[@]+"${keep[@]}"})
}

login_folder() {
    local f
    logins_in "$1" "${4:-0}"
    for f in ${LOGINS[@]+"${LOGINS[@]}"}; do
        if [ "$f" != '?' ]; then
            if [ "${3:-1}" = 0 ]; then case "$f" in */*) case "/${f%/*}" in */.*) continue ;; esac ;; esac; fi
            _tolower_ascii "$f"
            [ -z "${2:-}" ] || [[ "$2 " == *" ${_TOLOWER_OUT##*.} "* ]] || continue
        fi
        return 0
    done
    return 1
}

misses_logins() {
    [[ $1 =~ ^[A-Za-z0-9_.*/-]*\.(md|mdx|jsonl|toml|sh|py|go|rs|js|mjs|cjs|jsx|ts|tsx|css|html)$ ]]
}

cloud_cred_path() {
    case "$1" in
        */.config/gcloud|*/.config/gcloud/*) return 0 ;;
        */legacy_credentials|*/legacy_credentials/*) return 0 ;;
        */api-credit*/key-*.env) return 0 ;;
        */.himmel/state/api-credit|*/.himmel/state/api-credit-openai|*/.himmel/state/api-credit-gemini) return 0 ;;
    esac
    return 1
}

floor_key_dir_path() {
    local k="${CR_FLOOR_KEY_DIR:-}" kc kk
    [ -n "$k" ] || return 1
    case "$k" in \~/*) k="$HOME/${k#\~/}" ;; esac
    while :; do
        case "$k" in */?*/) k="${k%/}" ;; *) break ;; esac
    done
    if [ ! -e "$k" ] && [ ! -L "$k" ]; then
        _tolower_ascii "$k"; kk="$_TOLOWER_OUT"
        case "$1" in "$kk"|"$kk"/*) return 0 ;; esac
        return 1
    fi
    if [ "${_FKD_KEY-}" != "$k" ]; then
        _FKD_CANON=$(guard_canon_path "$k") || return 0
        _FKD_KEY="$k"
    fi
    kc="$_FKD_CANON"
    for kk in "$k" "$kc"; do
        [ -n "$kk" ] || continue
        _tolower_ascii "$kk"; kk="$_TOLOWER_OUT"
        case "$1" in "$kk"|"$kk"/*) return 0 ;; esac
    done
    return 1
}

g4_secret_path() {
    local p="${1//[\'\"]/}" b
    case "$p" in /*) ;; *) p="/$p" ;; esac
    while :; do
        case "$p" in */?*/) p="${p%/}" ;; *) break ;; esac
    done
    b="${p##*/}"; b="${b##*\\}"
    _tolower_ascii "$b"; b="$_TOLOWER_OUT"
    _tolower_ascii "$p"; p="$_TOLOWER_OUT"
    login_token_path "$p" && return 0
    cloud_cred_path "$p" && return 0
    case "$b" in
        .netrc|_netrc|.npmrc|.pgpass|.pypirc|.git-credentials|.credentials.json) return 0 ;;
        terraform.tfstate|terraform.tfstate.backup|.ssh|.aws|.kube|.gnupg)       return 0 ;;
    esac
    case "$p" in
        */.aws/credentials|*/.aws/config|*/.kube/config|*/.docker/config.json) return 0 ;;
        */gh/hosts.yml|/proc/*/environ)                                         return 0 ;;
        /etc/shadow|/etc/shadow-|/etc/gshadow|/etc/gshadow-)                    return 0 ;;
        */.ssh/*)
            case "$b" in *.pub|known_hosts|known_hosts.old|config|authorized_keys) return 1 ;; esac
            return 0 ;;
        */config-audit|*/config-audit/backups|*/config-audit/backups/*) return 0 ;;
        */.himmel/secrets|*/.himmel/secrets/*)                          return 0 ;;
        */.himmel/peer-bridge|*/.himmel/peer-bridge/*)                  return 0 ;;
        */.himmel/cr-floor-key|*/.himmel/cr-floor-key/*)                return 0 ;;
        */.config/himmel/peer-bridge|*/.config/himmel/peer-bridge/*)    return 0 ;;
    esac
    floor_key_dir_path "$p" && return 0
    [ -z "${2:-}" ] || return 1
    local raw="${1//[\'\"]/}" c d
    case "$raw" in \~/*) raw="$HOME/${raw#\~/}" ;; esac
    if [[ $raw == */*[!/]/ && $raw != *$'\n'* ]]; then raw="${raw%/}"; fi
    if [ -e "$raw" ] || [ -L "$raw" ]; then
        if { [ -f "$raw" ] || { [ -d "$raw" ] && case "${raw##*/}" in ''|.|..) false ;; esac; }; } && [ ! -L "$raw" ]; then
            case "$raw" in */*) d="${raw%/*}"; [ -n "$d" ] || d=/ ;; *) d=. ;; esac
            if [ "${_G4_CANON_DIR-}" != "$PWD|$d" ] || [ -z "${_G4_CANON_REAL-}" ]; then
                _canon_parent "$d" || return 0
                c="$_CP_OUT"
                _G4_CANON_DIR="$PWD|$d"
                _G4_CANON_REAL="$c"
            fi
            case "$_G4_CANON_REAL" in /) c="/${raw##*/}" ;; *) c="$_G4_CANON_REAL/${raw##*/}" ;; esac
        else
            c=$(guard_canon_path "$raw") || return 0
        fi
        case "$c" in */config-audit|*/config-audit/backups|*/config-audit/backups/*|*/.himmel/secrets|*/.himmel/secrets/*) return 0 ;; esac
        case "$c" in */.himmel/peer-bridge|*/.himmel/peer-bridge/*|*/.config/himmel/peer-bridge|*/.config/himmel/peer-bridge/*) return 0 ;; esac
        case "$c" in */.himmel/cr-floor-key|*/.himmel/cr-floor-key/*) return 0 ;; esac
        _tolower_ascii "$c"; floor_key_dir_path "$_TOLOWER_OUT" && return 0
        _tolower_ascii "$c"; login_token_path "$_TOLOWER_OUT" && return 0
        case "$_TOLOWER_OUT" in */auth.json) codex_home "${c%/*}" && return 0 ;; esac
        cloud_cred_path "$_TOLOWER_OUT" && return 0
        d="$raw"
        if [[ $d != /* && ! $_TOLOWER_OUT =~ /(\.ssh|\.aws|\.kube|\.docker|gh|config-audit|\.himmel|\.config/himmel)/|/config-audit$|^/proc/|^/etc/g?shadow-?$ ]]; then
            d="$PWD/${d#./}"
        fi
        if [ "$c" != "$d" ]; then
            is_secret_basename "$c" && return 0
            g4_secret_path "$c" resolved && return 0
        fi
    fi
    return 1
}

is_reader_cmd() {
    case "$1" in
        cat|bat|tac|head|tail|less|more|most)  return 0 ;;
        grep|egrep|fgrep|rg|ripgrep|ag)        return 0 ;;
        sed|awk|gawk|mawk|nawk)                return 0 ;;
        jq|yq)                                 return 0 ;;
        xxd|od|hexdump|strings|base64|file)    return 0 ;;
        cut|uniq|nl|date)                      return 0 ;;
        type) return 0 ;;
    esac
    return 1
}

is_interp_cmd() {
    case "$1" in
        bash|sh|zsh|dash|ksh|ash) return 0 ;;
    esac
    return 1
}

is_pattern_arg_cmd() {
    case "$1" in
        grep|egrep|fgrep|rg|ripgrep|ag) return 0 ;;
        sed|awk|gawk|mawk|nawk)         return 0 ;;
    esac
    return 1
}

rs_clause_word() {
    # shellcheck disable=SC1003 # a lone backslash, not an escaped quote
    local w=${ST_W[$1]} pre='' sq="'" bs='\'
    RS_CW=$w
    if [ "${ST_Q[$1]}" != 1 ]; then return 0; fi
    if [ "${ST_A[$1]:-0}" = 1 ]; then pre=${w%%=*}=; w=${w#*=}; fi
    w=${w//$'\n'/ }
    RS_CW=$pre"'${w//$sq/$sq$bs$sq$sq}'"
}

rs_plain_split() {
    REPLY=$(sed -e 's/[;|&()`]/\
/g' -e 's/</ < /g' -e 's/>/ > /g' <<<"$1")
}

rs_write_target() {
    local s=$1 h=$2 n core
    local -a idx
    case "${ST_RO[h]}" in
        '<>') return 1 ;;
        *'>'*) return 0 ;;
        ?*) return 1 ;;
    esac
    read -r -a idx <<<"${GU_SW[s]:-}"
    n=${#idx[@]} core=${GU_CORE[s]:-0}
    [ "$n" -ge 2 ] && [ "$core" -lt "$n" ] && [ "${idx[n - 1]}" = "$h" ] || return 1
    case "${ST_W[idx[core]]##*/}:${ST_W[idx[n - 2]]}" in
        curl:-o | curl:--output | wget:-O | wget:--output-document) return 0 ;;
    esac
    return 1
}

# shellcheck disable=SC2016 # literal $( and ` bytes
rs_logical_segments() {
    local s=0 sp=0 owner='' head='' h k t sep bq='`'
    local -a idx kind own hd
    RS_LS=() RS_OPEN=() RS_DROP=()
    while [ "$s" -lt "$ST_NSEG" ]; do
        RS_LS[s]=${owner:-$s}
        if [ -n "$owner" ] && [ -n "$head" ]; then
            read -r -a idx <<<"${GU_SW[s]:-}"
            if [ "${#idx[@]}" -gt 0 ]; then
                t=${ST_W[idx[0]]}
                if [ "$head" = '>' ]; then
                    RS_DROP[s]=${idx[0]}
                else
                    case "$t" in
                        '' | /*) ;;
                        *) if [[ $cmd == *")$t"* || $cmd == *"$bq$t"* ]]; then RS_DROP[s]=${idx[0]}; fi ;;
                    esac
                fi
            fi
        fi
        owner='' head='' sep=${ST_SEP[s]:-}
        case "$sep" in
            '$('|'<('|'>('|'`')
                if [ "$sep" = "$bq" ] && [ "$sp" -gt 0 ] && [ "${kind[sp - 1]}" = "$bq" ]; then
                    sp=$((sp - 1)); owner=${own[sp]}; head=${hd[sp]}
                else
                    h=-1
                    for k in ${GU_SW[s]:-} ${GU_SR[s]:-}; do [ "$k" -le "$h" ] || h=$k; done
                    t=''
                    [ "$h" -lt 0 ] || t=${ST_W[h]}
                    if [ -n "$t" ]; then
                        [[ $cmd == *"$t\$("* || $cmd == *"$t$bq"* ]] || t=''
                    elif [ "$h" -ge 0 ] && rs_write_target "$s" "$h"; then
                        t='>'
                    fi
                    kind[sp]=$sep; own[sp]=${RS_LS[s]}; hd[sp]=$t; sp=$((sp + 1))
                    if [ "$sep" = "$bq" ]; then RS_OPEN[s]=$bq; else RS_OPEN[s]='$('; fi
                fi ;;
            '(') kind[sp]=group; own[sp]=''; hd[sp]=''; sp=$((sp + 1)) ;;
            ')')
                if [ "$sp" -gt 0 ]; then
                    sp=$((sp - 1))
                    if [ "${kind[sp]}" != group ]; then owner=${own[sp]}; head=${hd[sp]}; fi
                fi ;;
        esac
        s=$((s + 1))
    done
}

rs_segment_clauses() {
    local s o k op line joined out='' nl=$'\n'
    local -a idx whole more
    [ "${GU_TOKENIZED:-0}" = 1 ] || return 1
    [ "${ST_HEREDOC:-0}" = 0 ] || return 1
    [ "${ST_COMMENT:-0}" = 0 ] || return 1
    [ "${GU_FLATTENED:-0}" = 0 ] || return 1
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        line='' joined=''
        read -r -a idx <<<"${GU_SW[s]:-}"
        for k in "${idx[@]+"${idx[@]}"}"; do
            rs_clause_word "$k"
            line=$line${line:+ }$RS_CW
            [ "$k" = "${RS_DROP[s]:-}" ] || joined=$joined${joined:+ }$RS_CW
        done
        for k in ${GU_SR[s]:-}; do
            op=${ST_RO[k]}
            op=${op//</ < }
            op=${op//>/ > }
            rs_clause_word "$k"
            line=$line${line:+ }$op$RS_CW
            joined=$joined${joined:+ }$op$RS_CW
        done
        if [ -n "${RS_OPEN[s]:-}" ]; then
            line=$line${line:+ }${RS_OPEN[s]}
            joined=$joined${joined:+ }${RS_OPEN[s]}
        fi
        out=$out$line$nl
        o=${RS_LS[s]}
        if [ "$o" = "$s" ]; then
            whole[s]=$line
        else
            whole[o]=${whole[o]}${joined:+ }$joined
            more[o]=1
        fi
        s=$((s + 1))
    done
    for o in ${more[@]+"${!more[@]}"}; do out=$out${whole[o]}$nl; done
    RS_SEG_CLAUSES=${out%"$nl"}
}

is_quoted_pattern_tok() {
    case "$1" in
        \'*\') return 0 ;;
        \"*\") return 0 ;;
    esac
    return 1
}

rs_ast_brace_option() {
    local pos lib
    if [ -z "${RS_BRACE_OPT:-}" ]; then
        RS_BRACE_OPT=0 BASH_AST_SHFMT_INSTALL=''
        case "${BASH_SOURCE[0]}" in
            */*) lib=${BASH_SOURCE[0]%/*}/../lib/bash-ast.sh ;;
            *) lib=../lib/bash-ast.sh ;;
        esac
        # shellcheck source=../lib/bash-ast.sh
        if { [ -r "$lib" ] && . "$lib"; } 2>/dev/null && pos=$(bash_ast_positions "$cmd" 2>/dev/null); then # swallow-ok: every failure closes the slot
            printf '%s' "$pos" | jq -e 'any(.[] | .argv[] | select(.t == "lit" and (.raw | contains("{"))) | .v;
                test("^(--(reg|file($|=)|expression|source)|-([ef]|[^-].*[ef]))")) | not' >/dev/null 2>&1 || RS_BRACE_OPT=1
        else
            RS_BRACE_OPT=1
            command -v shfmt >/dev/null 2>&1 || RS_BRACE_NOTE="shfmt not on PATH, so the braces in this command could not be read. $BASH_AST_SHFMT_INSTALL"
        fi
    fi
    [ "$RS_BRACE_OPT" = 1 ]
}

rs_grep_options() {
    local k=0 s line
    local -a idx
    RS_GREP_OPTS=0 RS_GREP_CLAUSES=''
    [ -z "${GREP_OPTIONS:-}" ] || RS_GREP_OPTS=1
    [ "${GU_TOKENIZED:-0}" = 1 ] || return 0
    while [ "$k" -lt "$ST_N" ]; do
        case "${ST_W[k]}" in *GREP_OPTIONS*) RS_GREP_OPTS=1 ;; esac
        k=$((k + 1))
    done
    [ "$RS_GREP_OPTS" = 1 ] || return 0
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        read -r -a idx <<<"${GU_SW[s]:-}"
        k=${GU_CORE[s]:-0}
        if [ "$k" -lt "${#idx[@]}" ]; then
            case "${ST_W[idx[k]]##*/}" in
                grep | egrep | fgrep)
                    line=''
                    for k in "${idx[@]:k}"; do
                        rs_clause_word "$k"
                        line=$line${line:+ }$RS_CW
                    done
                    RS_GREP_CLAUSES=$RS_GREP_CLAUSES$'\n'$line ;;
            esac
        fi
        s=$((s + 1))
    done
}

rs_pattern_from_option() {
    local i=$ti t
    if [ "$grep_cmd" = 1 ] && [ "${RS_GREP_OPTS:-0}" = 1 ]; then return 0; fi
    while [ "$i" -lt "${#toks[@]}" ]; do
        t=${toks[i]//[\'\"\\]/}
        case "$t" in
            *'{'*) if is_secret_path "$tok" && rs_ast_brace_option; then return 0; fi ;;
        esac
        case "$t" in
            *'$'* | *'`'*) return 0 ;;
            --reg* | --file | --file=* | --expression* | --source*) return 0 ;;
            --*) ;;
            -*[ef]*) return 0 ;;
        esac
        i=$((i + 1))
    done
    return 1
}

rs_edits_in_place() {
    local prog="$1" j w d c rest skip='' k=0
    local -a words=()
    case "$prog" in sed|awk|gawk|mawk|nawk) ;; *) return 1 ;; esac
    case "${cmd:-}" in *POSIXLY_CORRECT*) return 1 ;; esac
    for ((j = ti; j < ${#toks[@]}; j++)); do
        if [ -n "${tqs[j]:-}" ]; then
            [ "$k" -gt 0 ] || return 1
            words[k-1]="${words[k-1]} ${toks[j]}"
        else
            words[k]=${toks[j]}; k=$((k + 1))
        fi
    done
    for ((j = 1; j < k; j++)); do
        case "${words[j]}" in \#*) k=$j; words=("${words[@]:0:k}") ;; esac
    done
    for w in ${words[@]+"${words[@]}"}; do
        case "$prog:${w//[\'\"\\]/}" in sed:--d*|*awk:*inplace::*) return 1 ;; esac
    done
    local found='' quiet='' joined='' first='' explicit='' ended='' bare='' s script q='[[:space:]]*' addr sub one
    local redir='^[0-9&]*[<>]'
    local -a scripts=()
    for ((j = 0; j < k; j++)); do
        w=${words[j]//$'\r'/}
        if [ -n "$found" ] && [[ $w =~ $redir ]]; then
            case "$w" in *\<|*\>) skip=drop ;; esac
            continue
        fi
        if [ -z "$found" ] && ! { [ "${#w}" -ge 2 ] && [ "${w:0:1}" = "'" ] && [ "${w: -1}" = "'" ] \
            && [[ ${w:1:${#w}-2} != *\'* ]]; }; then
            case "$w" in \#*|*\$*|*\`*|*\{*|*\<*|*\>*|*\\) return 1 ;; esac
        fi
        d=${w//[\'\"\\]/}
        s=${w//[\'\"]/}
        case "$skip" in
            value|drop) skip=''; continue ;;
            script) skip=''; scripts[${#scripts[@]}]=$s; continue ;;
            include)
                skip=''
                [ "$d" = inplace ] && break
                continue ;;
        esac
        if [ "$d" = -- ] && [ -z "$ended" ]; then
            [ -n "$found" ] || return 1
            ended=1; continue
        fi
        if [ "$prog" = sed ]; then
            if [ -n "$ended" ]; then
                [ -n "$first" ] || first=$s
                continue
            fi
            case "$w" in
                -i|-i.*|--in-place) ;;
                *) if [[ $d =~ ^-([nErsuzb]*i|-in-place) ]]; then joined=1; fi ;;
            esac
            case "$d" in --quiet|--silent) quiet=1 ;; esac
            case "$d" in
                --in-place|--in-place=*)
                    [ -n "$found" ] || [ -z "$first" ] || return 1
                    case "$d" in *=*) if is_secret_path "${d#*=}"; then return 1; fi ;; esac
                    found=1 ;;
                --expression) skip=script; explicit=1 ;;
                --expression=*) scripts[${#scripts[@]}]=${s#*=}; explicit=1 ;;
                --line-length) skip=value ;;
                --line-length=*) ;;
                --quiet|--silent|--posix|--regexp-extended|--separate|--unbuffered|--null-data|--follow-symlinks|--sandbox) ;;
                --*) return 1 ;;
                -?*)
                    rest=${d#-}
                    while [ -n "$rest" ]; do
                        c=${rest:0:1}; rest=${rest:1}
                        case "$c" in
                            i)
                                [ -n "$found" ] || [ -z "$first" ] || return 1
                                found=1
                                if [ -z "$rest" ]; then bare=$j; else rest=''; fi ;;
                            n) quiet=1 ;;
                            E|r|s|u|z|b) ;;
                            e)
                                explicit=1
                                if [ -n "$rest" ]; then scripts[${#scripts[@]}]=${s#*e}; else skip=script; fi
                                rest='' ;;
                            l) [ -n "$rest" ] || skip=value; rest='' ;;
                            *) return 1 ;;
                        esac
                    done ;;
                *)
                    if [ -z "$s" ]; then continue; fi
                    if [ "$bare" = "$((j - 1))" ] && [[ $d =~ ^\.[A-Za-z0-9_~]+$ ]]; then continue; fi
                    [ -n "$first" ] || first=$s ;;
            esac
            continue
        fi
        case "$d" in
            --in-place|--include=inplace) break ;;
            --lint|--lint=*) ;;
            --include) skip=include ;;
            --include=*) ;;
            --field-separator|--assign|--file|--source|--load) skip=value ;;
            --field-separator=*|--assign=*|--file=*|--source=*|--load=*) ;;
            --*) return 1 ;;
            -?*)
                rest=${d#-}
                while [ -n "$rest" ]; do
                    c=${rest:0:1}; rest=${rest:1}
                    case "$c" in
                        i)
                            if [ -z "$rest" ]; then skip=include
                            elif [ "$rest" = inplace ]; then break 2
                            fi
                            rest='' ;;
                        F|v|f|e|l) [ -n "$rest" ] || skip=value; rest='' ;;
                        d|D|L|o|p) rest='' ;;
                        b|C|g|n|O|r|s|S|t|M|N|I|k) ;;
                        *) return 1 ;;
                    esac
                done ;;
            *) return 1 ;;
        esac
    done
    if [ "$prog" = sed ]; then
        [ -n "$found" ] || return 1
        [ -z "$quiet" ] || [ -z "$joined" ] || return 1
        [ -n "$explicit" ] || [ -z "$first" ] || scripts=("$first")
        addr='([0-9]+|\$|/([^/\]|\\.)*/I?)'
        sub='s(/([^/\]|\\.)*/([^/\]|\\.)*/|[|]([^|\]|\\.)*[|]([^|\]|\\.)*[|]|#([^#\]|\\.)*#([^#\]|\\.)*#|,([^,\]|\\.)*,([^,\]|\\.)*,)[gpiImM0-9]*'
        one="$q($addr(,$addr)?)?$q!?$q($sub|y/([^/\]|\\.)*/([^/\]|\\.)*/|[dpq=]|[aic]\\\\?${q}[^[:space:];/]*)$q"
        one="^$one(;$one)*;?$q\$"
        for script in ${scripts[@]+"${scripts[@]}"}; do
            [[ $script =~ $one ]] || return 1
        done
        return 0
    fi
    [ "$j" -lt "$k" ] && [ "${GU_CWD_UNKNOWN:-0}" = 0 ] || return 1
    for w in "${words[@]}"; do
        d=${w//[\'\"\\]/}
        if [ -e "$d" ] && [ ! -f "$d" ]; then return 1; fi
        if [[ $w =~ $redir ]]; then continue; fi
        case "$d" in *END*|*getline*|*/dev/*|*/proc/*|*system*|*\|*|*\>*|*@*) return 1 ;; esac
        if [ "$skip" = include ] && [ "$d" != inplace ]; then return 1; fi
        skip=''
        if [[ $d =~ ^-[bcCgkIMnNOPrsStV]*i(.*)$ ]]; then
            case "${BASH_REMATCH[1]}" in '') skip=include ;; inplace) ;; *) return 1 ;; esac
        elif [[ $d =~ ^-[bcCgkIMnNOPrsStV]*[fEl] ]]; then
            return 1
        fi
        case "$d" in
            --include) skip=include ;;
            --include=inplace) ;;
            --fil*|--ex*|--lo*|--inc*) return 1 ;;
        esac
    done
    return 0
}

rs_needs_glob() {
    local w d hunting=1
    set -f
    # shellcheck disable=SC2086 # intentional word split
    for w in $1; do
        d=${w//[\'\"\\]/}
        case "$d" in *'<'*) set +f; return 0 ;; esac
        d=${d##*/}
        if is_reader_cmd "$d" || is_interp_cmd "$d"; then set +f; return 0; fi
        case "$d" in xargs) set +f; return 0 ;; esac
        if [ "$hunting" = 1 ]; then
            case "$d" in
                [A-Za-z_]*=*|-*|sudo|doas|env|time|nice|command|nohup|timeout|exec|if|while|until|then|else|elif|'!') ;;
                *[*?[]*) set +f; return 0 ;;
                *) hunting=0 ;;
            esac
        fi
    done
    set +f
    return 1
}

RS_SECRET_PROBES='.env .env.local .envrc id_rsa id_ed25519 credentials.json secrets.yaml secrets.yml x.pem x.key x.p12 x.pfx adc.json application_default_credentials.json credentials.db access_tokens.db'
rs_caseless_glob() {
    local s=$1 t set to re='^\[[!^]?(\[:[a-z]+:\]|[^]])+\]'
    RS_CASELESS=$1
    case "$s" in *'[:upper:]'* | *'[:lower:]'*) ;; *) return 0 ;; esac
    RS_CASELESS=''
    while [ -n "$s" ]; do
        t=${s%%\[*}
        RS_CASELESS+=$t
        s=${s:${#t}}
        [ -n "$s" ] || break
        if [[ $s =~ $re ]]; then
            set=${BASH_REMATCH[0]}
            s=${s:${#set}}
            case "$set" in
                *'[:upper:]'*'[:lower:]'* | *'[:lower:]'*'[:upper:]'*) to='[:alpha:]' ;;
                '[!'* | '[^'*) to='[:cntrl:]' ;;
                *) to='[:alpha:]' ;;
            esac
            set=${set//\[:upper:\]/$to}
            RS_CASELESS+=${set//\[:lower:\]/$to}
        else
            RS_CASELESS+='['
            s=${s:1}
        fi
    done
}
rs_glob_could_be_secret() {
    local p=${1%/} n
    p=${p##*/}
    case "$p" in *'{'*) return 0 ;; esac
    case "$1:$p" in */:*[!*?]*) ;; */:*) return 1 ;; esac
    rs_caseless_glob "$p"
    for n in $RS_SECRET_PROBES key-{a..z}.env key-{A..Z}.env; do
        case "$n" in .*) case "$p" in .*) ;; *) continue ;; esac ;; esac
        # shellcheck disable=SC2053 # $p is the glob pattern on purpose
        if [[ $n == $p || $n == $RS_CASELESS ]]; then return 0; fi
    done
    return 1
}
rs_shift_glob_secret() {
    local s k c core reader nc from i
    local -a idx
    if [ "${GU_TOKENIZED:-0}" != 1 ]; then
        rs_needs_glob "$1" && [[ $1 == *[\*\?\[\{]* ]]
        return
    fi
    nc=$(shopt -p nocasematch)
    shopt -s nocasematch
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        if [ "${ST_G[k]}" = 1 ] && [ "${ST_S[k]}" -lt "$ST_NSEG" ] && rs_glob_could_be_secret "${ST_W[k]}"; then
            if [ "${ST_RO[k]}" = '<' ]; then eval "$nc"; return 0; fi
            s=${ST_S[k]}
            read -r -a idx <<<"${GU_SW[s]:-}"
            reader=0 from=-1
            core=${GU_CORE[s]:-0}
            if [ "${GU_LOOKUP[s]:-0}" = 0 ] && [ "$core" -lt "${#idx[@]}" ]; then
                c=${ST_W[idx[core]]##*/}
                if is_reader_cmd "$c" || [ "$c" = xargs ]; then reader=1; fi
                if [ "$c" = find ]; then
                    i=$((core + 1))
                    while [ "$i" -lt "${#idx[@]}" ]; do
                        case "${ST_W[idx[i]]//[\'\"\\]/}" in -exec|-execdir|-ok|-okdir) reader=1 from=${idx[i]}; break ;; esac
                        i=$((i + 1))
                    done
                fi
            fi
            if [ "$reader" = 1 ] && [ "$k" -gt "$from" ]; then eval "$nc"; return 0; fi
        fi
        k=$((k + 1))
    done
    eval "$nc"
    return 1
}

# shellcheck disable=SC2016 # the written forms of $HOME and $PWD
rs_word_paths() {
    local f=$1
    local -a g
    case "$f" in
        \~ | \~/*) f=$HOME${f#\~} ;;
        '$HOME' | '$HOME/'*) f=$HOME${f#'$HOME'} ;;
        '${HOME}' | '${HOME}/'*) f=$HOME${f#'${HOME}'} ;;
        '$CODEX_HOME' | '$CODEX_HOME/'*) f=${CODEX_HOME:-}${f#'$CODEX_HOME'} ;;
        '${CODEX_HOME}' | '${CODEX_HOME}/'*) f=${CODEX_HOME:-}${f#'${CODEX_HOME}'} ;;
        '$PWD' | '$PWD/'*) f=.${f#'$PWD'} ;;
        '${PWD}' | '${PWD}/'*) f=.${f#'${PWD}'} ;;
    esac
    case "$f" in /* | [~$]*) ;; *) f=${RS_HERE:-}$f ;; esac
    g=("$f")
    if [ "$2" = 1 ]; then
        local IFS=''
        rs_expand "$f"
        IFS=$' \t\n'
    fi
    RS_PATHS=(${g[@]+"${g[@]}"}) RS_PATTERN=$f
}

rs_look_at() { RS_LOOK[${#RS_LOOK[@]}]=$1; }

rs_expand_path() {
    local IFS=''
    rs_expand "$1"
}

rs_near() {
    near=$names
    if ! _canon_parent "${up:-/}"; then near=all; return 0; fi
    up=${_CP_OUT%/}
    case "$up/" in */userdata/providers/*) near=all; return 0 ;; esac
    for k in ${above[@]+"${above[@]}"}; do
        # shellcheck disable=SC2053 # a descriptor token path is a glob
        if [[ $up == $k ]]; then near=all; return 0; fi
    done
    for k in "${known[@]}"; do
        case "$k" in "$up"/*) k=${k:$((${#up} + 1))}; near="$near${k%%/*}|" ;; esac
    done
}

rs_look() {
    local follow=$1 sep='//|//' pattern=${RS_PATTERN%/} names='|.|..|userdata|providers|' heads='|auth.json|userdata|' near='' up='' last='' f k b listed nc=0 dots=0
    local -a g known above
    RS_LOOK=(${RS_PATHS[@]+"${RS_PATHS[@]}"})
    [ "${#RS_PATHS[@]}" -gt 8 ] || return 0
    RS_LOOK=() known=() above=()
    for f in ${HARNESS_TOKEN_GLOBS[@]+"${HARNESS_TOKEN_GLOBS[@]}"}; do
        b=${f%/*}
        case "${b##*/}" in
            *[][*?\\]*) above[${#above[@]}]=${b%/*} ;;
            *) case "$names" in *"|${b##*/}|"*) ;; *) names="$names${b##*/}|" ;; esac ;;
        esac
        case "$f" in
            '*/'*)
                f=${f#??}
                if [ "${f#*/}" = auth.json ]; then continue; fi
                case "$heads" in *"|${f%%/*}|"*) ;; *) heads="$heads${f%%/*}|" ;; esac ;;
        esac
    done
    known_logins
    for f in ${KNOWN_LOGINS[@]+"${KNOWN_LOGINS[@]}"} "${HOME:-}/.t3/userdata/providers/x"; do
        known[${#known[@]}]=$f
        b=${f%/*}
        if _canon_parent "${b:-/}"; then known[${#known[@]}]=$_CP_OUT/${f##*/}; fi
    done
    if shopt -q nocasematch; then nc=1; fi
    shopt -s nocasematch
    heads=${heads#|}
    while [ -n "$heads" ]; do
        rs_expand_path "$pattern/${heads%%|*}"
        heads=${heads#*|}
        for f in ${g[@]+"${g[@]}"}; do if [ -e "$f" ] || [ -L "$f" ]; then rs_look_at "${f%/*}"; fi; done
    done
    listed=$sep$(printf "%s$sep" "${RS_PATHS[@]}")
    if shopt -q dotglob; then dots=1; fi
    shopt -s dotglob
    rs_expand_path "$pattern/*/auth.json"
    [ "$dots" = 1 ] || shopt -u dotglob
    for f in ${g[@]+"${g[@]}"}; do if [ -e "$f" ] || [ -L "$f" ]; then
        f=${f%/*}
        f=${f%/*}
        [[ $listed != *"$sep$f$sep"* && $listed != *"$sep$f/$sep"* ]] || rs_look_at "$f"
    fi; done
    if [ "$follow" = 1 ]; then
        for b in "$pattern/*" "$pattern/.[!.]*"; do
            rs_expand_path "$b"
            for f in ${g[@]+"${g[@]}"}; do if [ -L "$f" ]; then rs_look_at "${f%/*}"; fi; done
        done
    fi
    case "$pattern" in */*) up=${pattern%/*} b=/ ;; *) up=. b=$sep ;; esac
    case "$up" in
        *[][*?\{\\]*) ;;
        *)
            rs_near
            if [ "$near" != all ]; then
                last=one near=${near#|}
                while [ -n "$near" ]; do
                    if [[ $listed == *"$b${near%%|*}$sep"* || $listed == *"$b${near%%|*}/$sep"* ]]; then last=''; break; fi
                    near=${near#*|}
                done
            fi ;;
    esac
    if [ "$last" = one ]; then
        for f in "${RS_PATHS[@]}"; do [ ! -L "${f%/}" ] || rs_look_at "$f"; done
    else
        for f in "${RS_PATHS[@]}"; do
            b=${f%/}
            case "$b" in */*) up=${b%/*} b=${b##*/} ;; *) up=. ;; esac
            if [ "$up" != "$last" ]; then last=$up; rs_near; fi
            case "$near" in all | *"|$b|"*) rs_look_at "$f"; continue ;; esac
            if [ -L "${f%/}" ]; then rs_look_at "$f"; fi
        done
    fi
    [ "$nc" = 1 ] || shopt -u nocasematch
}

rs_few() {
    local -a g
    rs_look "$1"
    [ "${#RS_PATHS[@]}" -gt 8 ] || return 0
    g=("${RS_PATHS[@]}")
    rs_glob_thin_once "$RS_PATTERN"
    RS_LOOK=("${RS_THIN[@]}" ${RS_LOOK[@]+"${RS_LOOK[@]}"})
}

rs_here_folder() {
    local sep
    local -a at
    local re=$'(^|[^A-Za-z0-9_])(cd|chdir|pushd|popd|eval|source|CDPATH)|[;&|({\n][[:space:]]*([.][[:space:]]|["$`])'
    RS_HERE=''
    for sep in ${ST_SEP[@]+"${ST_SEP[@]}"}; do
        case "$sep" in '' | '&&' | '||' | ';' | '|' | '|&' | nl) ;; *) return 0 ;; esac
    done
    read -r -a at <<<"${GU_SW[0]:-}"
    [ "${#at[@]}" = 2 ] && [ "${ST_W[at[0]]}" = cd ] && [ "${ST_SEP[0]:-}" = '&&' ] && [ "${ST_G[at[1]]:-0}" = 0 ] && [ -z "${CDPATH:-}" ] || return 0
    [[ ! ${cmd#*cd} =~ $re ]] || return 0
    case "${ST_W[at[1]]}" in -*) return 0 ;; esac
    rs_word_paths "${ST_W[at[1]]}" 0
    if [ -d "${RS_PATHS[0]}" ] && [ -x "${RS_PATHS[0]}" ]; then RS_HERE=${RS_PATHS[0]%/}/; fi
}

rs_search_word() {
    local f
    rs_word_paths "$1" "$2"
    rs_look "${5:-0}"
    for f in ${RS_LOOK[@]+"${RS_LOOK[@]}"}; do
        if login_folder "$f" "$3" "${4:-1}" "${5:-0}"; then RS_LOGIN=$f; return 0; fi
    done
    return 1
}

rs_takes_files() {
    local w b by='' wrapped=0 rest
    RS_DEEP=0
    for w in ${RS_BODY[@]+"${RS_BODY[@]}"}; do
        b=${w##*/}
        if [ -z "$by" ]; then
            case "$b" in
                env | command | builtin | exec | nohup | setsid | nice | ionice | timeout | time | stdbuf | sudo | doas | xargs) wrapped=1; continue ;;
                -* | *=* | [0-9]*) continue ;;
            esac
            if is_reader_cmd "$b" || is_interp_cmd "$b"; then
                by=$b
            else
                case "$b" in zgrep | ugrep | rgrep | perl | python | python[0-9]* | ruby | node) by=$b ;; *) [ "$wrapped" = 1 ] || return 1 ;; esac
            fi
            continue
        fi
        case "$by:$w" in
            *grep:--rec* | *grep:--deref* | *grep:--d*=rec* | *grep:-d*) RS_DEEP=1 ;;
            *grep:--*) ;;
            *grep:-*[rR]*) RS_DEEP=1 ;;
        esac
    done
    [ -n "$by" ] || return 1
    rest=" ${RS_BODY[*]}"
    case "$by" in rg | ripgrep | ag | rgrep) RS_DEEP=1 ;; esac
    if is_interp_cmd "$by" && [[ $rest =~ [^A-Za-z0-9_-](rg|ag|rgrep)[[:space:]]|grep[[:space:]](.*[[:space:]])?-[A-Za-z]*[rR] ]]; then RS_DEEP=1; fi
    return 0
}

rs_hands_on() {
    local s=$1 k
    local -a at
    while case "${ST_SEP[s]:-}" in '|' | '|&') true ;; *) false ;; esac; do
        s=$((s + 1))
        [ -n "${GU_XA[s]:-}" ] || continue
        read -r -a at <<<"${GU_SW[s]:-}"
        RS_BODY=()
        k=${GU_CORE[s]:-0}
        while [ "$k" -lt "${#at[@]}" ]; do RS_BODY[${#RS_BODY[@]}]=${ST_W[at[k]]}; k=$((k + 1)); done
        if rs_takes_files; then return 0; fi
    done
    return 1
}

rs_find_names() {
    local not=$1 f b p hit
    shift
    RS_KEPT=()
    for f in "$@"; do
        b=${f##*/} hit=0
        for p in "${RS_ALTS[@]}"; do
            if [ "$not" = 0 ]; then _tolower_ascii "$p"; p=$_TOLOWER_OUT; _tolower_ascii "$b"; b=$_TOLOWER_OUT; fi
            # shellcheck disable=SC2053 # find's pattern
            if [[ $b == $p ]]; then hit=1; fi
        done
        if [ "$f" = '?' ] || [ "$hit" != "$not" ]; then RS_KEPT[${#RS_KEPT[@]}]=$f; fi
    done
}

rs_find_from() {
    local i=$2 w f not=0 named=0 was=0 kind q out='' outdeep=''
    local -a reach left deep
    logins_in "$1" "$follow"
    reach=(${LOGINS[@]+"${LOGINS[@]}"})
    if is_secret_path "$1"; then was=1; named=1; fi
    left=(${reach[@]+"${reach[@]}"}) deep=(${reach[@]+"${reach[@]}"})
    while [ "$i" -lt "$n" ]; do
        w=${ST_W[idx[i]]}
        i=$((i + 1))
        RS_ALTS=() q=$i
        case "$w" in
            -name | -iname)
                if [ "$i" -lt "$n" ]; then RS_ALTS=("$i"); i=$((i + 1)); fi ;;
            '(')
                while [ "$((q + 1))" -lt "$n" ]; do
                    case "${ST_W[idx[q]]}" in -name | -iname) ;; *) break ;; esac
                    RS_ALTS[${#RS_ALTS[@]}]=$((q + 1))
                    q=$((q + 2))
                    case "${ST_W[idx[q]]:-}" in
                        -o | -or) q=$((q + 1)) ;;
                        ')') i=$((q + 1)); break ;;
                        *) break ;;
                    esac
                done
                if [ "$i" != "$((q + 1))" ]; then RS_ALTS=(); fi ;;
            -path | -ipath | -wholename | -iwholename)
                if [ "$i" -lt "$n" ] && [ "$not" = 0 ] && is_secret_path "${ST_W[idx[i]]}"; then named=1; fi
                i=$((i + 1)) ;;
            '!' | -not) not=$((1 - not)); continue ;;
            -a | -and) ;;
            -o | -or | , | ')') left=(${reach[@]+"${reach[@]}"}) deep=(${LOGINS[@]+"${LOGINS[@]}"}) named=$was ;;
            -maxdepth)
                f=${ST_W[idx[i]]:-}
                i=$((i + 1))
                if [[ $f =~ ^[0-9]{1,4}$ ]]; then
                    q=$((10#$f))
                    rs_find_depth "$q" ${reach[@]+"${reach[@]}"}; reach=(${RS_KEPT[@]+"${RS_KEPT[@]}"})
                    rs_find_depth "$q" ${left[@]+"${left[@]}"}; left=(${RS_KEPT[@]+"${RS_KEPT[@]}"})
                fi ;;
            -print | -print0 | -printf | -ls | -fprint | -fprint0 | -fprintf)
                out="$out ${left[0]:-}${RS_NAMED[named]}" outdeep="$outdeep ${deep[0]:-}" ;;
            -exec | -execdir | -ok | -okdir)
                RS_BODY=() q=0 f=''
                while [ "$i" -lt "$n" ]; do
                    w=${ST_W[idx[i]]}
                    i=$((i + 1))
                    case "$w" in ';') break ;; *'{}'*) q=1 ;; +) if [ "$f" = '{}' ]; then break; fi ;; esac
                    RS_BODY[${#RS_BODY[@]}]=$w f=$w
                done
                if [ "$q" = 1 ] && rs_takes_files; then
                    if [ "${#left[@]}" -gt 0 ] || [ "$named" = 1 ]; then return 0; fi
                    if [ "$RS_DEEP" = 1 ] && [ "${#deep[@]}" -gt 0 ]; then return 0; fi
                fi ;;
        esac
        if [ "${#RS_ALTS[@]}" -gt 0 ]; then
            kind=1 q=0
            for f in "${!RS_ALTS[@]}"; do
                w=${ST_W[idx[RS_ALTS[f]]]}
                if [ "$not" = 0 ] && is_secret_path "$w"; then named=1; fi
                if misses_logins "$w"; then :; elif [ "${ST_G[idx[RS_ALTS[f]]]:-0}" = 1 ]; then q=1; else kind=0; fi
                case "$w" in *[\$\`\(\\]*) q=1 ;; esac
                RS_ALTS[f]=$w
            done
            if [ "$q" = 0 ]; then
                rs_find_names "$not" ${left[@]+"${left[@]}"}; left=(${RS_KEPT[@]+"${RS_KEPT[@]}"})
                if [ "$not$kind" = 01 ]; then rs_find_names 0 ${deep[@]+"${deep[@]}"}; deep=(${RS_KEPT[@]+"${RS_KEPT[@]}"}); fi
            fi
        fi
        not=0
    done
    if [ -z "$out" ]; then out="${left[0]:-}${RS_NAMED[named]}" outdeep=${deep[0]:-}; fi
    rs_hands_on "$seg" || return 1
    [ -n "${out// /}" ] || { [ "$RS_DEEP" = 1 ] && [ -n "${outdeep// /}" ]; }
}
RS_NAMED=('' '?')

rs_find_depth() {
    local max=$1 f s
    shift
    RS_KEPT=()
    for f in "$@"; do
        s=${f//[!\/]/}
        if [ "$f" = '?' ] || [ "${#s}" -lt "$max" ]; then RS_KEPT[${#RS_KEPT[@]}]=$f; fi
    done
}

rs_find_pass() {
    local seg=$1 i=$(($2 + 1)) follow=0 k f
    local -a roots=()
    k=$i f=0
    while [ "$k" -lt "$n" ]; do
        case "${ST_W[idx[k]]}" in -follow) follow=1 ;; -exec | -execdir | -ok | -okdir) f=1 ;; esac
        k=$((k + 1))
    done
    [ "$f" = 1 ] || rs_hands_on "$seg" || return 1
    while [ "$i" -lt "$n" ]; do
        case "${ST_W[idx[i]]}" in
            -H | -P | -O* | -E | -X | -x | -s | -d) ;;
            -L) follow=1 ;;
            -D) i=$((i + 1)) ;;
            -f) i=$((i + 1)); roots[${#roots[@]}]=$i ;;
            *) break ;;
        esac
        i=$((i + 1))
    done
    while [ "$i" -lt "$n" ]; do
        case "${ST_W[idx[i]]}" in -* | '(' | '!' | ,) break ;; esac
        roots[${#roots[@]}]=$i
        i=$((i + 1))
    done
    if [ "${#roots[@]}" -eq 0 ]; then
        RS_LOGIN=${RS_HERE:-.}
        rs_find_from "$RS_LOGIN" "$i"
        return
    fi
    for k in "${roots[@]}"; do
        [ "$k" -lt "$n" ] || continue
        rs_word_paths "${ST_W[idx[k]]}" "${ST_G[idx[k]]:-0}"
        rs_few "$follow"
        for f in ${RS_LOOK[@]+"${RS_LOOK[@]}"}; do
            RS_LOGIN=$f
            if rs_find_from "$f" "$i"; then return 0; fi
        done
    done
    return 1
}

rs_named_pass() {
    local i=$2 f w some=0
    rs_hands_on "$1" || return 1
    while i=$((i + 1)); [ "$i" -lt "$n" ]; do
        f=${ST_W[idx[i]]}
        case "$f" in -*) continue ;; esac
        some=1
        rs_word_paths "$f" "${ST_G[idx[i]]:-0}"
        rs_few 0
        for f in ${RS_LOOK[@]+"${RS_LOOK[@]}"}; do
            RS_LOGIN=$f
            if is_secret_path "$f"; then return 0; fi
            if [ "$RS_DEEP" = 1 ]; then
                if login_folder "$f"; then return 0; fi
            elif [ "$prog" = ls ]; then
                logins_in "$f"
                for w in ${LOGINS[@]+"${LOGINS[@]}"}; do case "$w" in */*) ;; *) return 0 ;; esac; done
            fi
        done
    done
    [ "$prog$some" = ls0 ] || return 1
    RS_LOGIN=${RS_HERE:-.}
    logins_in "$RS_LOGIN"
    for f in ${LOGINS[@]+"${LOGINS[@]}"}; do
        case "$RS_DEEP:$f" in 0:*/*) ;; *) return 0 ;; esac
    done
    return 1
}

rs_search_kind() {
    case "$prog:$1" in
        rg:'!'*) ;;
        *) if misses_logins "$1"; then kinds="$kinds ${1##*.}"; else other=1; case "$prog" in rg | ag) hidden=1 ;; esac; fi ;;
    esac
}

RS_SEEKS='grep|rg|ag|find|bfs'
rs_search_pass() {
    local s=0 i n w prog rec take ends named kinds other hidden follow files un from
    local -a idx at
    [[ $cmd =~ $RS_SEEKS ]] || return 1
    if [ "${GU_TOKENIZED:-0}" != 1 ]; then
        [[ $cmd =~ (^|[^A-Za-z0-9_-])(rg|ripgrep|ag|xargs|[a-z]*grep|-exec|-execdir|-ok|-okdir)[[:space:]] ]] || return 1
        set -f
        for w in ${cmd//[\'\"\;\|\&\(\)]/ }; do
            rs_word_paths "$w" 0
            logins_in "${RS_PATHS[0]}"
            for n in ${LOGINS[@]+"${LOGINS[@]}"}; do
                case "$n" in */*) ;; *) RS_LOGIN=${RS_PATHS[0]}; set +f; return 0 ;; esac
            done
        done
        set +f
        return 1
    fi
    rs_here_folder
    while [ "$s" -lt "$ST_NSEG" ]; do
        read -r -a idx <<<"${GU_SW[s]:-}"
        n=${#idx[@]} i=${GU_CORE[s]:-0} rec=0 take='' ends=0 named=0 kinds='' other=0 hidden=1 follow=0 files=0 un=0 from='' at=()
        s=$((s + 1))
        [ "$i" -lt "$n" ] || continue
        prog=${ST_W[idx[i]]##*/}
        case "$prog" in
            grep | egrep | fgrep | zgrep | ugrep) prog="grep" ;;
            rg | ripgrep) prog=rg rec=1 hidden=${RIPGREP_CONFIG_PATH:+1}; hidden=${hidden:-0} ;;
            ag) rec=1 hidden=0 ;;
            rgrep) prog="grep" rec=1 ;;
            git)
                while [ "$i" -lt "$n" ] && [ "${ST_W[idx[i]]}" != grep ]; do
                    if [ "${ST_W[idx[i]]}" = -C ] && [ "$((i + 1))" -lt "$n" ]; then
                        i=$((i + 1))
                        case "${ST_W[idx[i]]}" in [/~\$]*) from=${ST_W[idx[i]]%/}/ ;; *) from=$from${ST_W[idx[i]]%/}/ ;; esac
                    fi
                    i=$((i + 1))
                done ;;
            find | gfind | bfs)
                if rs_find_pass "$((s - 1))" "$i"; then return 0; fi
                continue ;;
            echo | printf | ls)
                if rs_named_pass "$((s - 1))" "$i"; then return 0; fi
                continue ;;
            *) continue ;;
        esac
        while i=$((i + 1)); [ "$i" -lt "$n" ]; do
            w=${ST_W[idx[i]]}
            if [ -n "$take" ]; then
                if [ "$take" = glob ]; then
                    rs_search_kind "$w"
                elif [[ $take:$w == mode:rec* ]]; then
                    rec=1
                elif [ "$take" = hide ] && [ "${ST_G[idx[i]]:-0}" != 1 ]; then
                    case "$w" in '.*' | '.?*' | '.[!.]*') hidden=0 ;; esac
                fi
                take=''
                continue
            fi
            if [ "$ends" = 1 ]; then at[${#at[@]}]=$i; continue; fi
            case "$prog:$w" in
                grep:--exclude-d*) ;;
                grep:--exc*) [ -n "$kinds" ] || other=1 ;;
            esac
            case "$prog:$w" in
                git:--no-ind* | git:--unt*) rec=1 ;;
                grep:--exclude-dir='.*' | grep:--exclude-dir='.?*' | grep:--exclude-dir='.[!.]*') hidden=0 ;;
                grep:--exclude-dir) take=hide; continue ;;
                grep:--deref*) follow=1 ;;
                [ra]g:--hidden) hidden=1 ;;
                [ra]g:--unrestricted) un=$((un + 1)) ;;
                [ra]g:--follow) follow=1 ;;
            esac
            case "$w" in
                --) ends=1 ;;
                --rec* | --deref* | --d*=rec*) if [ "$prog" = grep ]; then rec=1; fi ;;
                --files) files=1 named=1 ;;
                --directories) take=mode ;;
                --include=* | --glob=* | --iglob=*) rs_search_kind "${w#*=}" ;;
                --include | --glob | --iglob) take=glob ;;
                --regexp=* | --file=*) named=1 ;;
                --regexp | --file) named=1 take=skip ;;
                --context | --after-context | --before-context | --max-count | --exclude | --exclude-dir | --exclude-from | --type | --type-not | --max-depth | --threads | --sort | --sortr | --replace | --color | --colors | --encoding | --ignore-file | --pre | --max-columns | --max-filesize)
                    if [ "$w" != --color ] || [ "$prog" = rg ]; then take=skip; fi ;;
                --*) ;;
                -?*)
                    w=${w#-}
                    while [ -n "$w" ]; do
                        case "$prog:${w:0:1}" in
                            grep:R) rec=1 follow=1 ;;
                            grep:r) rec=1 ;;
                            rg:.) hidden=1 ;;
                            [ra]g:u) un=$((un + 1)) ;;
                            rg:L | ag:f) follow=1 ;;
                            grep:d) take=mode ;;
                            *:[ef]) named=1 take=skip ;;
                            rg:g) take=glob ;;
                            *:[ABCm] | grep:D | rg:[tTjMrEd]) take=skip ;;
                        esac
                        w=${w:1}
                        [ -n "$take" ] || continue
                        if [ -n "$w" ]; then
                            if [ "$take" = glob ]; then
                                rs_search_kind "$w"
                            elif [[ $take:$w == mode:rec* ]]; then
                                rec=1
                            fi
                            take='' w=''
                        fi
                    done ;;
                *) at[${#at[@]}]=$i ;;
            esac
        done
        [ "$rec" = 1 ] || continue
        [ "$other" = 0 ] || kinds=''
        case "$prog:$un" in ag:[1-9]* | rg:[2-9]* | rg:1[0-9]*) hidden=1 ;; esac
        if [ "$files" = 1 ] && ! rs_hands_on "$((s - 1))"; then continue; fi
        if [ "$named" = 0 ] && [ "${#at[@]}" -gt 0 ]; then at=("${at[@]:1}"); fi
        if [ "${#at[@]}" -eq 0 ]; then
            if [[ $prog$files == [ra]g0 ]] && [ "$s" -gt 1 ] && [ "${ST_SEP[s - 2]:-}" = '|' ]; then continue; fi
            if rs_search_word "${from:-.}" 0 "$kinds" "$hidden" "$follow"; then return 0; fi
        fi
        for i in ${at[@]+"${at[@]}"}; do
            w=${ST_W[idx[i]]}
            case "$prog:$w" in
                git:*)
                    if [[ $w == :* || $w == *[*?[]* ]] && ! misses_logins "$w"; then w=.; fi
                    case "$w" in [/~\$]*) ;; *) w=$from$w ;; esac ;;
            esac
            if rs_search_word "$w" "${ST_G[idx[i]]:-0}" "$kinds" "$hidden" "$follow"; then return 0; fi
        done
    done
    return 1
}

RS_FOLDER_CAP=32
rs_cd_targets() {
    local s=0 i n w core take text re by
    local -a idx
    RS_CD=() RS_CD_GLOB=()
    if [ "${GU_TOKENIZED:-0}" != 1 ]; then
        text=${1//[\'\"]/}
        re='(^|[^A-Za-z0-9_-])(cd|pushd|-C|--chdir)[[:space:]=]+([^[:space:];&|()]+)(.*)'
        while [[ $text =~ $re ]]; do
            RS_CD[${#RS_CD[@]}]=${BASH_REMATCH[3]} RS_CD_GLOB[${#RS_CD_GLOB[@]}]=0
            text=${BASH_REMATCH[4]}
        done
        return 0
    fi
    while [ "$s" -lt "$ST_NSEG" ]; do
        read -r -a idx <<<"${GU_SW[s]:-}"
        n=${#idx[@]} core=${GU_CORE[s]:-0} i=0 take=0 by=''
        while [ "$i" -lt "$n" ] && [ "$i" -le "$core" ]; do
            w=${ST_W[idx[i]]}
            if [ "$take" = 1 ]; then
                take=0
                rs_cd_add "$w" "${ST_G[idx[i]]:-0}"
            elif [ "$take" = 2 ]; then
                take=0
            elif [ "$i" -lt "$core" ]; then
                case "$w" in
                    --chdir=*) rs_cd_add "${w#*=}" "${ST_G[idx[i]]:-0}" ;;
                    --chdir) take=1 ;;
                    --unset | --argv0 | --split-string | --user | --group | --host | --prompt | --role | --type | --other-user | --chroot | --close-from | --command-timeout) take=2 ;;
                    --*) ;;
                    -?*)
                        w=${w#-}
                        while [ -n "$w" ]; do
                            case "$by:$w" in
                                env:C | sudo:D) take=1 ;;
                                env:C* | sudo:D*) rs_cd_add "${w:1}" "${ST_G[idx[i]]:-0}"; break ;;
                                env:[uSa] | sudo:[ugphrtTURC]) take=2 ;;
                                env:[uSa]* | sudo:[ugphrtTURC]*) break ;;
                            esac
                            w=${w:1}
                        done ;;
                    env | */env) by="env" ;;
                    sudo | */sudo) by="sudo" ;;
                esac
            else
                case "$w" in
                    cd | pushd)
                        i=$((i + 1))
                        while [ "$i" -lt "$n" ]; do
                            case "${ST_W[idx[i]]}" in
                                --) i=$((i + 1)); break ;;
                                -[!-]* | +[0-9]*) i=$((i + 1)) ;;
                                *) break ;;
                            esac
                        done
                        if [ "$i" -lt "$n" ]; then
                            rs_cd_add "${ST_W[idx[i]]}" "${ST_G[idx[i]]:-0}"
                        else
                            rs_cd_add '~' 0
                        fi ;;
                esac
                break
            fi
            i=$((i + 1))
        done
        s=$((s + 1))
    done
}

rs_cd_add() { RS_CD[${#RS_CD[@]}]=$1 RS_CD_GLOB[${#RS_CD_GLOB[@]}]=$2; }

rs_guarded_folder() {
    local g lower
    _tolower_ascii "$1"; lower=$_TOLOWER_OUT
    if [[ $lower/ =~ /(\.ssh|\.aws|\.kube|\.docker|gh|gcloud|legacy_credentials|config-audit|\.himmel|userdata|proc|peer-bridge)/ ]]; then return 0; fi
    for g in ${HARNESS_TOKEN_GLOBS[@]+"${HARNESS_TOKEN_GLOBS[@]}"}; do
        g=${g%/*}
        # shellcheck disable=SC2254 # a descriptor token path is a glob
        case "$lower" in $g | $g/*) return 0 ;; esac
    done
    codex_home "$1" || floor_key_dir_path "$lower"
}

rs_visit() {
    local out logical='' real a rest=$1/
    while [ -n "$rest" ]; do
        a=${rest%%/*} rest=${rest#*/}
        case "$a" in
            '' | .) continue ;;
            ..) logical=${logical%/*}; continue ;;
        esac
        logical=$logical/$a
        if [ -L "$logical" ]; then logical=''; break; fi
        [ -d "$logical" ] && [ -x "$logical" ] || return 0
    done
    if [ -n "$logical" ]; then
        out=$logical$'\001'$logical$'\001'
    else
        out=$(
            exec 2>/dev/null
            unset CDPATH
            if cd -L -- "$1"; then printf '%s\001%s\001' "$PWD" "$(pwd -P)"; fi
            if [[ $1 == *..* ]] && cd -P -- "$1"; then printf '%s\001%s\001' "$PWD" "$PWD"; fi
        ) || return 0
    fi
    while [[ $out == *$'\001'*$'\001'* ]]; do
        logical=${out%%$'\001'*} out=${out#*$'\001'}
        real=${out%%$'\001'*} out=${out#*$'\001'}
        for a in "${RS_AT[@]}"; do [ "$a" != "$logical" ] || continue 2; done
        [ "${#RS_AT[@]}" -lt "$RS_FOLDER_CAP" ] || return 1
        RS_AT[${#RS_AT[@]}]=$logical
        if [ "$2" = 1 ] || rs_guarded_folder "$real" || { [ "$seek" = 1 ] && login_folder "$real"; }; then RS_FOLDERS[${#RS_FOLDERS[@]}]=$logical; fi
    done
}

# shellcheck disable=SC2016 # the written forms of $HOME and $PWD
rs_folders() {
    local i=0 k n t f all=0 seek=0 re
    local -a g
    RS_AT=("$PWD") RS_FOLDERS=()
    rs_cd_targets "$1"
    [ "${#RS_CD[@]}" -gt 0 ] || return 0
    _tolower_ascii "$1"
    re='\.ssh|\.aws|\.kube|\.docker|gcloud|(^|[^a-z])gh/|\.himmel|secrets/|peer-bridge|config-audit|legacy_cred|api-credit|userdata|\.codex|\.gemini|\.cursor|cursor/|\.grok|auth\.json|\.claude/?([^/a-z0-9._-]|$)'
    if [[ $_TOLOWER_OUT =~ $re ]]; then all=1; fi
    re='(^|[^A-Za-z0-9_-])(cd|pushd)[[:space:]]|-C|--chdir'
    if [[ "${GU_V[*]-} ${GU_ST:-} ${GU_RT:-}" =~ $re ]]; then all=1; fi
    if [[ $1 =~ $RS_SEEKS ]]; then seek=1; fi
    while [ "$i" -lt "${#RS_CD[@]}" ]; do
        t=${RS_CD[i]}
        case "$t" in
            \~ | \~/*) t=$HOME${t#\~} ;;
            "~${HOME##*/}" | "~${HOME##*/}/"*) t=$HOME${t#"~${HOME##*/}"} ;;
            '$HOME' | '$HOME/'*) t=$HOME${t#'$HOME'} ;;
            '${HOME}' | '${HOME}/'*) t=$HOME${t#'${HOME}'} ;;
            '$CODEX_HOME' | '$CODEX_HOME/'*) t=${CODEX_HOME:-}${t#'$CODEX_HOME'} ;;
            '${CODEX_HOME}' | '${CODEX_HOME}/'*) t=${CODEX_HOME:-}${t#'${CODEX_HOME}'} ;;
            '$PWD/'*) t=.${t#'$PWD'} ;;
            '${PWD}/'*) t=.${t#'${PWD}'} ;;
        esac
        n=${#RS_AT[@]} k=0
        while [ "$k" -lt "$n" ]; do
            f=$t
            case "$f" in /*) k=$n ;; *) f=${RS_AT[k]}/$f; k=$((k + 1)) ;; esac
            g=("$f")
            if [ "${RS_CD_GLOB[i]}" = 1 ]; then
                local IFS=''
                rs_expand "$f"
                IFS=$' \t\n'
            fi
            for f in "${g[@]}"; do rs_visit "$f" "$all" || return 1; done
        done
        i=$((i + 1))
    done
    return 0
}

rs_follow() {
    local hook=${BASH_SOURCE[0]} child f err
    case "$hook" in /*) ;; *) hook=$PWD/$hook ;; esac
    if ! rs_folders "$1"; then
        echo "⛔ block-read-secrets: refusing a command that can change into more than $RS_FOLDER_CAP folders. Split it into smaller commands." >&2
        return 1
    fi
    [ "${#RS_FOLDERS[@]}" -gt 0 ] || return 0
    child=$(jq -cn --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}') || return 1
    for f in "${RS_FOLDERS[@]}"; do
        if ! err=$(unset CDPATH; cd -- "$f" >/dev/null && RS_UNROLL_DEPTH=1 "${BASH:-bash}" "$hook" --from-folder <<<"$child" 2>&1 >/dev/null); then
            printf '%s\n' "$err" >&2
            echo "    (denied as read from the folder the command changes into)" >&2
            return 1
        fi
    done
}

RS_UNROLL_CAP=16
RS_UNROLL_DENY_CAP=64
RS_UNROLL_PROGS='["cd", "pushd", "ls", "cat", "grep", "head", "tail", "wc", "stat", "file", "echo", "true", ":"]'
# shellcheck disable=SC2016 # the jq program's $names are jq variables
RS_UNROLL_JQ='
def rs_item: (.Parts | length) == 1 and .Parts[0].Type == "Lit"
    and (.Parts[0].Value | test("^[A-Za-z0-9_.][A-Za-z0-9._-]*(/[A-Za-z0-9._-]+)*$") and (split("/") | index("..") == null));
def rs_loop: type == "object" and .Type? == "ForClause" and ((.Select // false) | not) and .Loop.Type == "WordIter"
    and ((.Loop.Items // []) | length) > 0 and all(.Loop.Items[]; rs_item);
def rs_plain: (keys - ["Type", "Pos", "End", "Dollar", "Rbrace", "Short", "Param"]) == [];
def rs_pe($n): type == "object" and .Type? == "ParamExp" and .Param.Value? == $n and rs_plain;
def rs_unroll: walk(if rs_loop then . as $c | $c.Loop.Name.Value as $n
    | {Type: "Block", Stmts: [$c.Loop.Items[] | .Parts[0].Value as $v
        | $c.Do[] | walk(if rs_pe($n) then {Type: "Lit", Value: $v} else . end)]} else . end);
def rs_copies: reduce (.. | select(rs_loop) | .Loop.Items | length) as $k (1; . * $k);
def rs_closed:
    all(.. | objects | select(has("Type")) | .Type;
        IN("File", "CallExpr", "BinaryCmd", "Block", "Subshell", "ForClause", "WordIter",
           "Lit", "SglQuoted", "DblQuoted", "ParamExp"))
    and all(.. | objects | select(.Type? == "SglQuoted" or .Type? == "DblQuoted"); (.Dollar // false) | not)
    and all(.. | objects | select(.Type? == "ParamExp"); rs_plain)
    and all(.. | objects | select(.Type? == "CallExpr");
        ((.Assigns // []) | length) == 0 and ((.Args // []) | length) > 0
        and (.Args[0].Parts | length) == 1 and .Args[0].Parts[0].Type == "Lit"
        and (.Args[0].Parts[0].Value | IN($progs[])))
    and all(.. | objects | .Redirs? // empty | .[]; ((.N.Value? // "") | startswith("{")) | not);
def rs_shaped($n):
    all(.. | objects | select(has("Parts") and any(.Parts[] | ..; rs_pe($n)));
        (any(.Parts[]; .Type == "Lit" and (.Value | test("[{}]"))) | not)
        and ((.Parts[0].Type == "Lit" and (.Parts[0].Value | test("^[~=]"))) | not));
def rs_norm: walk(if type == "object" then with_entries(select((.value | type) != "object" or ((.value | has("Offset")) | not)))
        | if (.Parts | type) == "array" then .Parts |= reduce .[] as $p ([];
            if $p.Type == "Lit" and (.[-1].Type? == "Lit") then .[-1].Value += $p.Value else . + [$p] end) else . end
    else . end);
def rf_plain: (keys - ["Type", "Pos", "End", "Dollar", "Rbrace", "Short", "Param"]) == [];
def rf_alone: ((.Redirs // []) | length) == 0 and ((.Background // false) or (.Negated // false) | not);
def rf_first: if .Type? == "BinaryCmd" and .Op == "&&" and (.X | rf_alone) then .X.Cmd | rf_first else . end;
def rf_text: if .Type == "Lit" or (.Type == "SglQuoted" and (.Dollar // false | not)) then .Value // ""
    elif .Type == "DblQuoted" and (.Dollar // false | not) then [(.Parts // [])[] | rf_text] | if index(null) then null else join("") end
    elif .Type == "ParamExp" and .Param.Value? == "HOME" and rf_plain then $ARGS.named.home
    else null end;
def rf_value: [(.Value.Parts // [])[] | rf_text]
    | if length == 0 or index(null) then null else join("") end
    | if . != null and test("^[A-Za-z0-9_./][A-Za-z0-9_./-]*$") then . else null end;
def rf_tilde: if (.Value.Parts[0]? | .Type? == "Lit" and (.Value | startswith("~/")))
    then .Value.Parts[0].Value |= $ARGS.named.home + .[1:] else . end;
def rf_once: . as $tree
    | [walk(if type == "object" and .Type? == "ParamExp" then del(.Param) else . end) | .. | strings] as $texts
    | [.. | objects | select(.Type? == "ParamExp")] as $uses
    | (if any($texts[]; test("\\bHOME\\b")) then [] else
        [.Stmts[] | select(rf_alone) | .Cmd | rf_first | select(.Type? == "CallExpr" and ((.Args // []) | length) == 0)
         | .Assigns[] | select((.Append // false | not) and .Index? == null and .Array? == null and .Value? != null)
         | rf_tilde | {n: .Name.Value, at: (.Name.Pos.Offset // 0), v: rf_value} | select(.v != null)] end)
    | map(select(. as $a | ($a.n | test("^[A-Za-z][A-Za-z0-9_]*$"))
        and ($a.n | IN("path", "cdpath", "fpath", "manpath", "mailpath", "module_path", "psvar", "fignore", "watch", "dirstack", "argv", "options", "status",
            "PATH", "PWD", "OLDPWD", "CDPATH", "IFS", "RANDOM", "SRANDOM", "SECONDS", "LINENO", "UID", "EUID", "GID", "EGID", "PPID", "SHLVL", "BASHPID", "HISTCMD", "EPOCHSECONDS", "OPTIND") | not)
        and ([$texts[] | select(test("\\b" + $a.n + "\\b"))] | length) == 1
        and all($uses[] | select(.Param.Value? == $a.n); rf_plain and (.Pos.Offset // 0) > $a.at)))
    | map({key: .n, value: .v}) | from_entries as $vals
    | $tree | walk(if type == "object" and .Type? == "ParamExp" and $vals[.Param.Value? // ""] != null then {Type: "Lit", Value: $vals[.Param.Value]} else . end);
if $mode == "same" then (.[0] | rs_norm) == (.[1] | rs_norm)
elif $mode == "fill" then reduce range(4) as $i (.; rf_once)
elif $mode == "deny" then
    if any(..; rs_loop) | not then null
    else [limit(4; recurse(if any(..; rs_loop) and rs_copies <= $cap then rs_unroll else empty end))] | last
        | if any(..; rs_loop) then "over" else . end end
else [.. | select(type == "object" and .Type? == "ForClause")] as $fs
    | if ($fs | length) != 1 or ($fs[0] | rs_loop | not) or (rs_closed | not) then null
      else $fs[0].Loop.Name.Value as $n
        | if ($n | test("^[a-z][a-z0-9_]*$") | not)
             or ($n | IN("path", "cdpath", "fpath", "manpath", "mailpath", "module_path", "psvar", "fignore", "watch", "dirstack", "argv", "options"))
             or (rs_shaped($n) | not) then null
          elif ($fs[0].Loop.Items | length) > $cap then "over"
          else rs_unroll end end end'
rs_unroll() {
    local mode=$1 cap=$RS_UNROLL_CAP max=4096 tb tmo tree out back
    RS_UNROLLED='' RS_UNROLL_WHY=''
    [ "$mode" = prove ] || { cap=$RS_UNROLL_DENY_CAP max=32768; }
    case "$2" in *for*) ;; *) return 1 ;; esac
    command -v shfmt >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || return 1
    case "${BASH_SOURCE[0]}" in
        */*) tb=${BASH_SOURCE[0]%/*}/../lib/timeout-bin.sh ;;
        *) tb=../lib/timeout-bin.sh ;;
    esac
    # shellcheck source=../lib/timeout-bin.sh
    tmo=$( { [ -r "$tb" ] && . "$tb"; } 2>/dev/null && printf '%s' "$_TIMEOUT_BIN") # swallow-ok: no bound means no loop render, so the command is judged as written
    [ -n "$tmo" ] || return 1
    tree=$(printf '%s' "$2" | "$tmo" 5 shfmt -ln bash --to-json 2>/dev/null) || return 1 # swallow-ok: a command shfmt cannot read is judged as written
    out=$(printf '%s' "$tree" | HOME=/dev/null "$tmo" 5 jq -c --arg mode "$mode" --argjson cap "$cap" --argjson progs "$RS_UNROLL_PROGS" "$RS_UNROLL_JQ" 2>/dev/null) || # swallow-ok: the failure sets RS_UNROLL_WHY, which denies
        { RS_UNROLL_WHY='the loop could not be written out per item'; return 1; }
    case "$out" in
        '' | null) return 1 ;;
        '"over"') RS_UNROLL_WHY=over; return 1 ;;
    esac
    RS_UNROLLED=$(printf '%s' "$out" | "$tmo" 5 shfmt -ln bash --from-json 2>/dev/null) || # swallow-ok: the failure sets RS_UNROLL_WHY, which denies
        { RS_UNROLL_WHY='shfmt could not print the loop written out per item (it needs shfmt 3 with --from-json)'; return 1; }
    [ "${#RS_UNROLLED}" -le "$max" ] || { RS_UNROLL_WHY=over; return 1; }
    [ "$mode" = prove ] || return 0
    if ! back=$(printf '%s' "$RS_UNROLLED" | "$tmo" 5 shfmt -ln bash --to-json 2>/dev/null) || # swallow-ok: a failed re-parse sets RS_UNROLL_WHY, which denies
        ! printf '%s\n%s\n' "$out" "$back" | HOME=/dev/null "$tmo" 5 jq -se --arg mode same --argjson cap 0 --argjson progs '[]' "$RS_UNROLL_JQ" >/dev/null 2>&1; then
        RS_UNROLL_WHY='the loop written out per item does not parse back to itself'
        return 1
    fi
}

# A name that gets one written-out path before its first use holds that path.
rs_fill() {
    local tb tmo tree out back filled home=${HOME:-}
    RS_FILLED=$1
    [[ $1 == *=*\$* && ${#1} -le 32768 ]] && command -v shfmt >/dev/null 2>&1 || return 0
    case "${BASH_SOURCE[0]}" in
        */*) tb=${BASH_SOURCE[0]%/*}/../lib/timeout-bin.sh ;;
        *) tb=../lib/timeout-bin.sh ;;
    esac
    # shellcheck source=../lib/timeout-bin.sh
    tmo=$( { [ -r "$tb" ] && . "$tb"; } 2>/dev/null && printf '%s' "$_TIMEOUT_BIN") # swallow-ok: no bound means the command is judged as written
    [ -n "$tmo" ] || return 0
    tree=$(printf '%s' "$1" | "$tmo" 5 shfmt -ln bash --to-json 2>/dev/null) &&
        out=$(printf '%s' "$tree" | HOME=/dev/null "$tmo" 5 jq -c --arg home "$home" --arg mode fill --argjson cap 0 --argjson progs '[]' "$RS_UNROLL_JQ" 2>/dev/null) &&
        filled=$(printf '%s' "$out" | "$tmo" 5 shfmt -ln bash --from-json 2>/dev/null) &&
        back=$(printf '%s' "$filled" | "$tmo" 5 shfmt -ln bash --to-json 2>/dev/null) &&
        printf '%s\n%s\n' "$out" "$back" | HOME=/dev/null "$tmo" 5 jq -se --arg mode same --argjson cap 0 --argjson progs '[]' "$RS_UNROLL_JQ" >/dev/null 2>&1 || # swallow-ok: a command that cannot be filled in is judged as written
        return 0
    RS_FILLED=$filled
}

rs_ast_proves_safe() {
    RS_AST_WHY=''
    if [ "${GUARD_UNWRAP_CWD:-}" = unknown ]; then
        if [ -z "${RS_AST_TOP_CMD:-}" ]; then
            RS_AST_WHY='a nested body runs after a cwd change this pass cannot see'
            return 1
        fi
        rs_ast_prove "$RS_AST_TOP_CMD" top
        return
    fi
    rs_ast_prove "$1" own
}
rs_ast_prove() {
    local lib pos pats dirs chain d pat m ms src=$1
    case "${BASH_SOURCE[0]}" in
        */*) lib=${BASH_SOURCE[0]%/*}/../lib/bash-ast.sh ;;
        *) lib=../lib/bash-ast.sh ;;
    esac
    # shellcheck source=../lib/bash-ast.sh
    if ! { [ -r "$lib" ] && . "$lib"; } 2>/dev/null; then
        RS_AST_WHY="cannot load $lib"
        return 1
    fi
    if rs_unroll prove "$1"; then
        src=$RS_UNROLLED
    elif [ "$RS_UNROLL_WHY" = over ]; then
        RS_AST_WHY="a loop over more than $RS_UNROLL_CAP items"
        return 1
    elif [ -n "$RS_UNROLL_WHY" ]; then
        RS_AST_WHY=$RS_UNROLL_WHY
        return 1
    fi
    rs_fill "$src"; src=$RS_FILLED
    pos=$(bash_ast_positions "$src" 2>/dev/null) # swallow-ok: the rc is read next and every nonzero keeps the deny
    case $? in
        0) ;;
        2) RS_AST_WHY="shfmt not on PATH. $BASH_AST_SHFMT_INSTALL"; return 1 ;;
        *) RS_AST_WHY='the model could not read the command'; return 1 ;;
    esac
    RS_AST_WHY=$(printf '%s' "$pos" | jq -r --arg mode "$2" '
        [.[] | (select($mode == "top" and .body != null) | "a nested shell body in a command that changes the cwd"),
               (select($mode == "top") | .argv[] | select(.t == "lit") | .v | sub(".*/"; "")
                | select(test("^(bash|sh|zsh|dash|ksh|mksh|ash|yash|posh)([.].*)?$") or IN("eval", "env"))
                | "the word " + . + " in a command that changes the cwd, which can start a body this model does not read"),
               (.opaque // empty),
               ((if .prog == "echo" or .prog == "printf" then empty else .argv[] end), (.redirs[] | .w // empty)
                | select(.t != "lit" and (.t != "dyn" or (.raw | gsub("[$]([A-Za-z_][A-Za-z0-9_]*|[0-9?#!$@*-]|[(]…[)])"; "") | test("[*?{\\[]"))))
                | "the expansion " + .raw),
               ((.argv[], (.redirs[] | .w // empty)) | select(.t == "lit" and .g)
                | select(((.raw | test("^(~/|--(include|exclude|exclude-dir)=)?[A-Za-z0-9._/*?+@%,:{}-]+$"))
                    and (.v | test("^(--(include|exclude|exclude-dir)=)?[A-Za-z0-9._/*?+@%,:-]+$")) | not) or (.raw | contains("**")))
                | "the glob " + .raw),
               (select(any(.argv[], (.redirs[] | .w // empty); .t == "lit" and .g))
                | (.cwd + .ecwd)[] | select(. == null or any(.[]; test("\n"))) | "a cd target this hook cannot resolve"),
               (select(any(.argv[], (.redirs[] | .w // empty); .t == "lit" and .g))
                | (.cwd + .ecwd)[] | select(. != null and any(.[]; test("(^|/)\\.\\.(/|$)")))
                | "a .. hop, which cd -P and cd -L resolve differently")]
        | first // ""') || RS_AST_WHY='the model output could not be read'
    [ -z "$RS_AST_WHY" ] || return 1
    pats=$(printf '%s' "$pos" | jq -r '[.[] | (.argv[], (.redirs[] | .w // empty)) | select(.t == "lit" and .g) | .v] | unique | .[]') ||
        { RS_AST_WHY='the model output could not be read'; return 1; }
    [ -n "$pats" ] || return 0
    if [ -n "${CDPATH:-}" ]; then
        RS_AST_WHY='an exported CDPATH can redirect a cd this proof resolves from here'
        return 1
    fi
    dirs=$(printf '%s' "$pos" | jq -c '[.[] | select(any(.argv[], (.redirs[] | .w // empty); .t == "lit" and .g)) | (.cwd + .ecwd)[]] | unique | .[]') ||
        { RS_AST_WHY='the model output could not be read'; return 1; }
    while IFS= read -r chain; do
        ms=$(printf '%s' "$chain" | jq -r '.[]') || { RS_AST_WHY='the model output could not be read'; return 1; }
        d=$(
            unset CDPATH
            while IFS= read -r m; do [ -z "$m" ] || cd -- "$m" 2>/dev/null || exit 1; done <<<"$ms"
            pwd -P
        ) || { RS_AST_WHY='a cd target that does not resolve from here'; return 1; }
        while IFS= read -r pat; do
            ms=$(
                unset GLOBIGNORE
                cd -- "$d" && shopt -s dotglob nocaseglob nullglob && shopt -u failglob || exit 3
                shopt -u globstar 2>/dev/null
                set +f
                # shellcheck disable=SC2086 # the validated glob is expanded on purpose
                for m in $pat; do printf '%s\n' "$m"; done
                shopt -u nullglob
                compgen -G "$pat" || [ "$?" -le 1 ] || exit 3
                exit 0
            ) || { RS_AST_WHY="the glob $pat could not be expanded in $d"; return 1; }
            if m=$(LC_ALL=C sort -u <<<"$ms"); then ms=$m; fi
            while IFS= read -r m; do
                [ -n "$m" ] || continue
                case "$m" in /*) ;; *) m=$d/$m ;; esac
                if is_secret_path "$m"; then
                    RS_AST_WHY="the glob $pat matches $m"
                    return 1
                fi
            done <<<"$ms"
        done <<<"$pats"
    done <<<"$dirs"
    return 0
}

rs_glob_thin() {
    local n run=0 i=0 last=$((${#g[@]} - 1)) kept_folder=0 kept_awk_word=0 keep
    RS_THIN=()
    for n in "${g[@]}"; do
        _FP_DIRECTORY=1 keep=0
        case "$n" in
            [-+]*|*[!A-Za-z0-9_./:@%+,-]*|sudo|doas|env|xargs|time|nice|command|nohup|timeout|if|while|until|then|else|elif|inplace) run=0 ;;
            *[Gg][Cc][Ll][Oo][Uu][Dd]*|*[Pp][Ee][Ee][Rr]-[Bb][Rr][Ii][Dd][Gg][Ee]*) run=0 ;;
            /*) if _fp_plain_file "$n" || ! is_secret_path "$n"; then run=$((run + 1)); else run=0; fi ;;
            *) if _fp_plain_file "$PWD/$n" || ! is_secret_path "$n"; then run=$((run + 1)); else run=0; fi ;;
        esac
        if [ "$run" -gt 4 ]; then
            if [ "$_FP_DIRECTORY" = 1 ] && [ "$kept_folder" = 0 ] && [ -e "$n" ] && [ ! -f "$n" ]; then kept_folder=1 keep=1; fi
            case "$n" in *END*|*getline*|*/dev/*|*/proc/*|*system*|*@*) [ "$kept_awk_word" = 1 ] || { kept_awk_word=1 keep=1; } ;; esac
        fi
        if [ "$run" -le 4 ] || [ "$keep" = 1 ] || [ "$i" = "$last" ]; then RS_THIN[${#RS_THIN[@]}]=$n; fi
        i=$((i + 1))
    done
}

unset _CP_REAL _CP_OUT _FP_DIR _FP_OK _FP_CANON _G4_CANON_DIR _G4_CANON_REAL
if [ "${GUARD_UNWRAP_DEPTH:-0}${GUARD_EXPANSION_DEPTH:-0}${RS_UNROLL_DEPTH:-0}" = 000 ]; then RS_GLOB_MEMO=''; fi
export RS_GLOB_MEMO=${RS_GLOB_MEMO-}
rs_glob_thin_once() {
    local key e n IFS=' '
    key=$(printf '%s' "${g[*]}" | cksum) || { rs_glob_thin; return 0; }
    key=$'\002'"$PWD|$1|$key"$'\003'
    IFS=$'\003'
    case "${RS_GLOB_MEMO-}" in
        *"$key"*)
            e=${RS_GLOB_MEMO#*"$key"}
            # shellcheck disable=SC2206 # split at the separator, globbing is off here
            RS_THIN=(${e%%$'\002'*})
            return 0 ;;
    esac
    IFS=' '
    rs_glob_thin
    case "$1${RS_THIN[*]}" in *[$'\002\003']*) return 0 ;; esac
    e=$key
    for n in "${RS_THIN[@]}"; do
        e=$e$n$'\003'
        [ "$((${#RS_GLOB_MEMO} + ${#e}))" -le 30000 ] || return 0
    done
    RS_GLOB_MEMO=$RS_GLOB_MEMO$e
}

rs_expand() {
    set +f
    # shellcheck disable=SC2206 # the glob is the point
    g=($1)
    set -f
}

rs_memo_fill() {
    local raw line t clause='' q=''
    local -a g
    [ -z "${CR_FLOOR_KEY_DIR:-}" ] || return 0
    case "$1" in *'<<'*) return 0 ;; *[*?[]*) ;; *) return 0 ;; esac
    rs_plain_split "$1"
    while IFS= read -r line; do
        clause="$clause $line" t=$line
        while :; do
            if [ -n "$q" ]; then
                case "$t" in *"$q"*) t=${t#*"$q"} q='' ;; *) break ;; esac
            else
                case "$t" in *[\'\"]*) ;; *) break ;; esac
                q=${t%%[\'\"]*}
                q=${t:${#q}:1}
                t=${t#*[\'\"]}
            fi
        done
        [ -z "$q" ] || continue
        case "$clause" in
            *[*?[]*) if rs_needs_glob "$clause"; then
                set -f
                # shellcheck disable=SC2086 # intentional word split
                for raw in $clause; do
                    raw=${raw#[\'\"]}
                    raw=${raw%[\'\"]}
                    case "$raw" in *[\'\"\\\$]*) continue ;; *[*?[]*) ;; *) continue ;; esac
                    rs_expand "$raw"
                    [ "${#g[@]}" -le 8 ] || rs_glob_thin_once "$raw"
                done
                set +f
            fi ;;
        esac
        clause=''
    done <<<"$REPLY"
}

rs_tokens() {
    local raw q='' tq c pre rest off=0 g glob=1 tqv
    RS_TOKS=()
    RS_TQ=()
    rs_needs_glob "$1" || glob=0
    set -f
    # shellcheck disable=SC2086 # intentional word split for tokenisation
    for raw in $1; do
        tq=$q
        case "$raw" in *"\$'"*) off=1 ;; esac
        rest=$raw
        while [ "$off" = 0 ]; do
            if [ "$q" = "'" ]; then
                case "$rest" in *"'"*) rest=${rest#*"'"} q='' ;; *) break ;; esac
                continue
            fi
            case "$rest" in *[\'\"\\]*) ;; *) break ;; esac
            pre=${rest%%[\'\"\\]*}
            c=${rest:${#pre}:1}
            rest=${rest:${#pre}+1}
            # shellcheck disable=SC1003 # a literal backslash, not an escape
            if [ "$c" = '\' ]; then
                rest=${rest:1}
            elif [ "$q" = '"' ]; then
                [ "$c" != '"' ] || q=''
            else
                q=$c
            fi
        done
        tqv=$tq
        [ "$off" = 0 ] || tqv=''
        if { [ "$off" = 0 ] && [ -n "$tq" ]; } || [ "$glob" = 0 ]; then
            [ -z "$tqv" ] || RS_TQ[${#RS_TOKS[@]}]=$tqv
            RS_TOKS+=("$raw")
        else
            if [ "$off" = 0 ] && [ -n "$q" ] && [ "${#raw}" -gt 1 ] \
                && [ "${raw: -1}" = "$q" ]; then
                raw=${raw%?}
            fi
            rs_expand "$raw"
            if [ "${#g[@]}" -gt 8 ] && [ -z "${CR_FLOOR_KEY_DIR:-}" ]; then
                rs_glob_thin_once "$raw"
                RS_TOKS+=("${RS_THIN[@]}")
            else
                RS_TOKS+=("${g[@]}")
            fi
        fi
    done
    set +f
}

rs_jq_from_file_after() {
    local j=$ti t
    case "${toks[ti-1]}" in *\$*|*\`*) return 0 ;; esac
    while [ "$j" -lt "${#toks[@]}" ] && [ "${tqs[j]:-}" = "'" ]; do
        case "${toks[j]}" in *\$*|*\`*) return 0 ;; esac
        j=$((j + 1))
    done
    while [ "$j" -lt "${#toks[@]}" ]; do
        t=${toks[j]//[\'\"\\]/}
        case "$t" in
            '' | '~'* | -*f*) return 0 ;;
            *[!A-Za-z0-9_./:@%+,=-]*) return 0 ;;
        esac
        j=$((j + 1))
    done
    return 1
}

glued_opt_secret() {
    local v="${1#\"}"; v="${v#\'}"
    case "$v" in
        -*=*)  v="${v#*=}" ;;
        -*:*)  v="${v#*:}" ;;
        --*)   return 1 ;;
        -*f?*) v="${v#*f}" ;;
        *)     return 1 ;;
    esac
    is_secret_path "$v"
}

bypass_hint() {
    cat >&2 <<'EOF'

To bypass intentionally, set READ_SECRETS_OK=1 in the shell that launched
Claude Code (env vars can't be injected per-call). Example:
    READ_SECRETS_OK=1 claude
Session-sticky. Restart Claude without it to re-enable the guard.

Prefer: ask the user to echo the specific value via the `!` prefix in the
prompt, or narrow the read to one key (e.g. `grep '^FOO=' .env | cut -d= -f2-`
under bypass).
EOF
}

jira_hint() {
    case "$1" in *.env*) ;; *) return 0 ;; esac
    if grep -qiE 'JIRA_|jira|atlassian' <<<"$1"; then
        echo "    Jira settings live in ~/.himmel/himmel.conf (or himmel.conf.local): read them with \`node <primary-checkout>/scripts/jira/dist/index.js config\` (jira config), not from .env." >&2
    fi
    return 0
}

pattern_hint() {
    cat >&2 <<'EOF'

If the quoted token above is a grep/sed/awk PATTERN and not a file you meant to
read, note that a quoted pattern is exempt only in two positions: immediately
after the bare command, or as the value of `-e`/`--regexp`. Move it there and
the same search passes, unchanged and un-bypassed:
    grep '.env' -rn scripts/       # pattern first, flags after it
    grep -e '.env' -rn scripts/    # explicit -e, flags anywhere
Or put the command in a script file and run that file instead.
EOF
}

glued_hint() {
    echo "" >&2
    echo "The token \`$1\` glues an option to its value. A glued value is scanned as a" >&2
    echo "real read target UNCONDITIONALLY — including for -e/--regexp, whose" >&2
    echo "separate-token value would be exempt, and for a value that is a glob rather" >&2
    echo "than a file (\`--exclude=*.pem\`). If it was a PATTERN and not a file, that is" >&2
    echo "an ACCEPTED false positive: a glued -f/--file value IS a real file read and no" >&2
    echo "token-shape rule can tell the two apart, so this fence errs toward scanning." >&2
    echo "Split the option from its value and the ordinary rules apply again:" >&2
    echo "    grep -e '<pattern>' file.txt      # instead of --regexp=<pattern>" >&2
    echo "Or put the command in a script file and run that file." >&2
}

pattern_hint_applies() {
    # shellcheck disable=SC2086 # intentional word split for tokenisation
    (
        set -f
        _ph_fam=0
        _ph_quoted_secret=0
        for _ph_w in $1; do
            if is_pattern_arg_cmd "$_ph_w"; then _ph_fam=1; fi
            if is_quoted_pattern_tok "$_ph_w" && is_secret_path "$_ph_w"; then
                _ph_quoted_secret=1
            fi
        done
        if [ "$_ph_fam" = "1" ] && [ "$_ph_quoted_secret" = "1" ]; then exit 0; fi
        exit 1
    )
}

wrapper_flag_takes_value() {
    case "$1:$2" in
        timeout:-s|timeout:-k|timeout:--signal|timeout:--kill-after)    return 0 ;;
        nice:-n|nice:--adjustment)                                      return 0 ;;
        sudo:-u|sudo:-g|sudo:-h|sudo:-p|sudo:-C|sudo:-D|sudo:-r)        return 0 ;;
        sudo:-t|sudo:-U|sudo:-T|sudo:--user|sudo:--group|sudo:--chdir)  return 0 ;;
        doas:-u|doas:-C)                                                return 0 ;;
        xargs:-I|xargs:-n|xargs:-L|xargs:-P|xargs:-s|xargs:-d|xargs:-E) return 0 ;;
        xargs:-a|xargs:--arg-file|xargs:--max-args|xargs:--max-procs)   return 0 ;;
        time:-f|time:-o|time:--format|time:--output)                    return 0 ;;
        env:-u|env:-C|env:--unset|env:--chdir)                          return 0 ;;
    esac
    return 1
}

g4_envish_name() {
    case "$1" in
        *[[:lower:]]*) ;;
        PAT|PAT_*|*_PAT_*) return 0 ;;
    esac
    _tolower_ascii "$1"
    case "$_TOLOWER_OUT" in
        *token*|*secret*|*passw*|*apikey*|*api_key*|*credential*|*private*) return 0 ;;
        key|*_key|*_key_*|*_pat|auth|*_auth)                                return 0 ;;
        pass|pass_*|*_pass|*_pass_*)                                        return 0 ;;
    esac
    return 1
}

g4_secret_tok() {
    local v="${1//[\'\"\\]/}"
    is_secret_path "$v" && return 0
    case "$v" in *@*) v="${v#*@}" ;; esac
    case "$v" in *=*) v="${v#*=}" ;; esac
    v="${v##*:}"
    v="${v##*!}"
    v="${v##* }"
    [ -n "$v" ] && is_secret_path "$v"
}

g4_glob_secret() {
    local v="$1" m
    case "${2:-}" in
        0) return 1 ;;
        1) ;;
        *) case "$v" in *[\'\"\\]*) return 1 ;; esac ;;
    esac
    case "$v" in *[*?[]*) ;; *) return 1 ;; esac
    case "$v" in *@*) v="${v#*@}" ;; esac
    case "$v" in *=*) v="${v#*=}" ;; esac
    v="${v##*:}"
    set +f
    # shellcheck disable=SC2086 # the glob is the point
    for m in $v; do
        case "$m" in /* | '~'*) ;; *) if [ -z "${CR_FLOOR_KEY_DIR:-}" ] && _fp_plain_file "$PWD/$m"; then continue; fi ;; esac
        if is_secret_path "$m"; then set -f; return 0; fi
    done
    set -f
    return 1
}

g4_herestr_cred() {
    local rest="${1//[\'\"\\]/}" re='\$\{?([A-Za-z_][A-Za-z0-9_]*)'
    while [[ $rest =~ $re ]]; do
        if g4_envish_name "${BASH_REMATCH[1]}"; then return 0; fi
        rest="${rest#*"${BASH_REMATCH[0]}"}"
    done
    return 1
}

g4_clause() {
    local -a g4w g4g g4hs raw
    local g4raw=1
    set -f
    # shellcheck disable=SC2206 # intentional word split
    raw=($1)
    set +f
    g4w=("${raw[@]:-}"); g4g=(); g4hs=()
    g4_scan
}

g4_segments() {
    local s=0 k n g4raw=0 g4shadow=0
    local -a idx g4w g4g g4k g4hs hs nw
    hs=() nw=()
    k=0
    while [ "$k" -lt "${ST_N:-0}" ]; do
        nw[ST_S[k]]=1
        case "${ST_RO[k]:-}" in *'<<<') if [ "${ST_X[k]:-0}" = 1 ]; then hs[${#hs[@]}]=$k; fi ;; esac
        if [ "${ST_Q[k]:-1}" = 0 ]; then
            case "${ST_W[k]}" in
                alias | function | eval | . | source)
                    read -r -a idx <<<"${GU_SW[ST_S[k]]:-}"
                    n=${idx[0]:-$k}
                    case "$n:${ST_Q[n]}${ST_W[n]}" in
                        "$k:"*) g4shadow=1 ;;
                        *:0grep | *:0egrep | *:0fgrep | *:0cat | *:0head | *:0tail | *:0wc | *:0ls | *:0nl | *:0cut | *:0tr | *:0sed) ;;
                        *) g4shadow=1 ;;
                    esac ;;
            esac
        fi
        k=$((k + 1))
    done
    k=0
    while [ "$((k + 1))" -lt "${ST_NSEG:-0}" ]; do
        if [ "${ST_SEP[k]}${ST_SEP[k + 1]}" = '()' ] && [ -n "${nw[k]:-}" ] && [ -z "${nw[k + 1]:-}" ]; then
            g4shadow=1
        fi
        k=$((k + 1))
    done
    while [ "$s" -lt "$ST_NSEG" ]; do
        if [ "${GU_LOOKUP[s]:-0}" = 0 ]; then
            read -r -a idx <<<"${GU_SW[s]:-}"
            g4w=(); g4g=(); g4k=(); g4hs=()
            k=0; n=${#idx[@]}
            while [ "$k" -lt "$n" ]; do
                g4w[${#g4w[@]}]="${ST_W[idx[k]]}"
                g4g[${#g4g[@]}]="${ST_G[idx[k]]:-0}"
                g4k[${#g4k[@]}]="${idx[k]}"
                k=$((k + 1))
            done
            k=0; n=${#hs[@]}
            while [ "$k" -lt "$n" ]; do
                if [ "${ST_S[hs[k]]}" = "$s" ]; then g4hs[${#g4hs[@]}]="${ST_W[hs[k]]}"; fi
                k=$((k + 1))
            done
            g4_scan
        fi
        s=$((s + 1))
    done
    local o
    local -a parts
    parts=()
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        o=${RS_LS[s]}
        if [ "$o" -lt "$s" ]; then parts[o]="${parts[o]:-} $s"; fi
        s=$((s + 1))
    done
    for o in ${parts[@]+"${!parts[@]}"}; do
        if [ "${RS_LS[o]}" = "$o" ] && [ "${GU_LOOKUP[o]:-0}" = 0 ]; then
            g4w=(); g4g=(); g4k=(); g4hs=()
            for s in $o ${parts[o]}; do
                for k in ${GU_SW[s]:-}; do
                    [ "$k" != "${RS_DROP[s]:-}" ] || continue
                    g4w[${#g4w[@]}]="${ST_W[k]}"
                    g4g[${#g4g[@]}]="${ST_G[k]:-0}"
                    g4k[${#g4k[@]}]=$k
                done
                k=0
                while [ "$k" -lt "${#hs[@]}" ]; do
                    if [ "${ST_S[hs[k]]}" = "$s" ]; then g4hs[${#g4hs[@]}]="${ST_W[hs[k]]}"; fi
                    k=$((k + 1))
                done
            done
            g4_scan
        fi
    done
}

G4_SD_HINT='Check one setting with: printenv NAME (a non-credential name, e.g. printenv DISPLAY); list the secret names the keyring holds with: himmel-secrets status (names only, no values)'

g4_text_traces() {
    local t="${1//_/}"
    local cont='[xX][tT][rR][aA][cC][eE]'
    local sub='[xX].*[tT].*[rR].*[aA].*[cC].*[eE]'
    local cons='(^|[^[:alnum:]_.-])(set|shopt|setopt|unsetopt|eval|trap|bash|sh|zsh|dash|ksh|ash|mksh|rbash|yash|posh)([^[:alnum:]_-]|$)|SHELLOPTS|BASHOPTS|BASHXTRACEFD'
    case "$t" in
        *'{'*) [[ $t =~ $sub ]] || return 1 ;;
        *)     [[ $t =~ $cont ]] || return 1 ;;
    esac
    [[ $t =~ $cons ]]
}

g4_scan() {
    local w d cmd="" wrap="" wrap_val=0 need_dur=0 redir=0
    local nargs=0 nflags=0 pflag=0 nnames=0 hit=0 note="" cls=""
    local last_secret=0 tdir=0 skip_out=0 skipv=0 a1="" a2="" a3="" showtok=0 rest name
    local herecred=0 zc=0 zsec=0 xt=0 xo=0 xend=0 dsc=0 msgv=0 xskip=0 gmsg=0 gcode=${g4shadow:-0} gsub=0 gskip=0 rdr=0
    local gsc="" kflag=0 fv=0 bx=0 sd1=0 sdenv=0 scprop=0 scpv=0 scenv=0 scv="" gfv=0 gfa=0 gfx="" gfo="" gfp=""
    local re='\$\{?([A-Za-z_][A-Za-z0-9_]*)'
    set -f
    local nw i nx
    nw=${#g4w[@]}
    for ((i = 0; i < nw; i++)); do
        w="${g4w[i]}"
        d="${w//[\'\"\\]/}"
        xskip=$((dsc | rdr))
        bx=$fv; fv=0
        if [ "$msgv" = 1 ]; then msgv=0; xskip=1; fi
        if [ "$cmd" = "git" ] || [ "$cmd" = "gh" ]; then
            if [ "$gskip" = 1 ]; then gskip=0
            else
                case "$d" in
                    -c) gcode=1; gskip=1 ;;
                    -c*|--config-env*) gcode=1 ;;
                    -C|--git-dir|--work-tree|--namespace) gskip=1 ;;
                    -*) ;;
                    *) if [ "$gsub" = 0 ]; then
                           gsub=1; gsc="$d"
                           case "$cmd:$d" in git:commit|git:tag|git:merge|git:notes|git:revert|gh:pr|gh:issue|gh:release) gmsg=1 ;; esac
                       fi ;;
                esac
            fi
        fi
        case "$cmd:$d" in
            git:-m|git:-am|git:--message) if [ "$gmsg" = 1 ] && [ "$gcode" = 0 ]; then msgv=1; fi ;;
            gh:-b|gh:--body|gh:-t|gh:--title) if [ "$gmsg" = 1 ] && [ "$gcode" = 0 ]; then msgv=1; fi ;;
            git:--message=*) if [ "$gmsg" = 1 ] && [ "$gcode" = 0 ]; then xskip=1; fi ;;
            gh:--body=*|gh:--title=*) if [ "$gmsg" = 1 ] && [ "$gcode" = 0 ]; then xskip=1; fi ;;
            gh:-f|gh:-F|gh:--raw-field|gh:--field) if [ "$gsc" = api ] && [ "$gcode" = 0 ]; then fv=1; fi ;;
            gh:-f?*|gh:-F?*|gh:--raw-field=*|gh:--field=*) if [ "$gsc" = api ] && [ "$gcode" = 0 ]; then bx=1; fi ;;
        esac
        gfa=$gfv; gfv=0
        if [ "$cmd" = gh ] && [ "$gsc" = api ]; then
            gfx=""
            if [ "$gfa" = 1 ]; then gfx="$d"
            else
                case "$d" in
                    --field) gfv=1 ;;
                    --field=*) gfx="${d#--field=}"; gfa=1 ;;
                    --*) ;;
                    -?*)
                        gfo="${d#-}"
                        while [ -n "$gfo" ]; do
                            case "$gfo" in
                                F*) gfo="${gfo#F}"
                                    case "$gfo" in =?*) gfo="${gfo#=}" ;; esac
                                    if [ -n "$gfo" ]; then gfx="$gfo"; gfa=1; else gfv=1; fi
                                    break ;;
                                [fHXpqt]*) break ;;
                            esac
                            gfo="${gfo#?}"
                        done ;;
                esac
            fi
            if [ "$gfa" = 1 ]; then
                case "$gfx" in *=*)
                    case "${gfx#*=}" in @?*)
                        gfp="${gfx#*=}"; gfp="${gfp#@}"
                        if is_secret_path "$gfp" || g4_glob_secret "$gfp" "${g4g[i]:-}"; then hit=1; note="gh api -F of a secret file"; fi ;;
                    esac ;;
                esac
            fi
        fi
        if [ "$xskip" = 0 ]; then
        case "$d" in
        *[[:space:]]*)
            if g4_text_traces "$d"; then xt=1; fi ;;
        *)
        case "${d//_/}" in *[xX][tT][rR][aA][cC][eE]*) xt=1 ;; esac
        if [ "$bx" = 0 ]; then
        case "$w" in *'{'*) case "${d//_/}" in *[xX]*[tT]*[rR]*[aA]*[cC]*[eE]*) xt=1 ;; esac ;; esac
        fi ;;
        esac
        fi
        if [ "${g4raw:-0}" = 1 ]; then
            case "$d" in '<'|'>') redir=1; continue ;; esac
            if [ "$redir" = 1 ]; then redir=0; continue; fi
            if [ -n "$d" ] && [ -z "${d//[0-9]/}" ]; then
                nx="${g4w[i+1]:-}"; nx="${nx//[\'\"\\]/}"
                case "$nx" in '<'|'>') continue ;; esac
            fi
        fi
        if [ -z "$cmd" ]; then
            if [ "$wrap_val" = 1 ]; then wrap_val=0; continue; fi
            case "$d" in
                SHELLOPTS=*xtrace*|BASH_XTRACEFD=*) xt=1; continue ;;
                GIT_CONFIG_*=*) gcode=1; continue ;;
                [A-Za-z_]*=*) continue ;;
                -*)
                    if [ -n "$wrap" ] && wrapper_flag_takes_value "$wrap" "$d"; then wrap_val=1; fi
                    continue ;;
                sudo|doas|env|xargs|time|nice|command|nohup|timeout|exec|if|while|until|then|else|elif|do|'{'|'!'|*/sudo|*/doas|*/env|*/xargs|*/nice|*/nohup|*/timeout)
                    wrap="${d##*/}"; need_dur=0
                    if [ "$wrap" = timeout ]; then need_dur=1; fi
                    continue ;;
            esac
            if [ "$need_dur" = 1 ]; then need_dur=0; continue; fi
            cmd="${d##*/}"; cmd="${cmd%.exe}"
            if [ "$g4raw" = 0 ] && [ "${g4shadow:-0}" = 0 ]; then
                case "$w" in
                    grep | egrep | fgrep | cat | head | tail | wc | ls | nl | cut | tr) rdr=1 ;;
                    sed) if st_sed_args "${g4k[i]}" 0; then rdr=1; fi ;;
                esac
            fi
            case "$d" in scripts/handover/queue-lock.sh|*/scripts/handover/queue-lock.sh|scripts/handover/chief-kit/append-results.sh|*/scripts/handover/chief-kit/append-results.sh) dsc=1 ;; esac
            case "$cmd" in
                python|python[23]|python[23].*|node|nodejs|bun|deno) g4_interp=1 ;;
                curl|wget|nc|ncat|netcat|socat|sftp|ftp|tar|zip|7z|7za) cls=any ;;
                cp|scp|rsync|aws) cls=src ;;
                gzip|bzip2|xz|zstd|lz4|lzma|pigz|brotli) cls=zip ;;
            esac
            continue
        fi
        if [ "$skipv" = 1 ]; then skipv=0; continue; fi
        case "$cmd:$d" in
            scp:-[iFoPclSJ]|rsync:-e|rsync:--rsh|rsync:--exclude|rsync:--exclude-from|rsync:--include-from|rsync:--files-from| \
            tar:--exclude|tar:--exclude-from|tar:-X|zip:-x|7z:-x|7za:-x|t3:--log-level|t3:--completions)
                nflags=$((nflags + 1)); skipv=1; continue ;;
            rsync:--rsh=*|rsync:--exclude=*|tar:--exclude=*|tar:--exclude-from=*|7z:-x*|7za:-x*)
                nflags=$((nflags + 1)); continue ;;
        esac
        case "$d" in
            -*) nflags=$((nflags + 1)) ;;
            *)  nargs=$((nargs + 1)); [ -n "$a2" ] && a3="${a3:-$d}"; [ -n "$a1" ] && a2="${a2:-$d}"; a1="${a1:-$d}" ;;
        esac
        case "$cmd:$d" in
            setopt:-*x*|unsetopt:-*x*|unsetopt:+*x*) case "$d" in --*) ;; *) xt=1 ;; esac ;;
        esac
        if [ "$nargs" = 1 ] && [ "$nflags" = 0 ] && [ "$xt" = 0 ] && [ "$d" = "$a1" ]; then
            case "$d" in *[[:space:]\;]*) ;; *)
            case "$cmd:$d" in
                bash:scripts/handover/queue-lock.sh|bash:*/scripts/handover/queue-lock.sh| \
                bash:scripts/handover/chief-kit/append-results.sh|bash:*/scripts/handover/chief-kit/append-results.sh) dsc=1 ;;
            esac ;; esac
        fi
        case "$cmd" in
            bash|sh|zsh|dash|ksh|ash|mksh|rbash|yash|posh|set|setopt|unsetopt)
                if [ "$xo" != 0 ]; then
                    nargs=$((nargs - 1))
                    if [ "$xo" = 1 ]; then
                        case "$d" in [xX]*[tT]*[rR]*[aA]*[cC]*[eE]) xt=1 ;; esac
                    fi
                    xo=0
                elif [ "$xend" = 0 ] && [ "$nargs" = 1 ]; then
                    case "$d" in
                        +O) nargs=0; nflags=$((nflags + 1)); skipv=1 ;;
                        +o) nargs=0; nflags=$((nflags + 1)); xo=2 ;;
                        +*x*) if [ "$cmd" = unsetopt ]; then xt=1; fi; nargs=0; nflags=$((nflags + 1)) ;;
                        +*) nargs=0; nflags=$((nflags + 1)) ;;
                    esac
                elif [ "$xend" = 0 ] && [ "$nargs" = 0 ]; then
                    case "$d" in
                        --) xend=1 ;;
                        --rcfile|--init-file|-O) skipv=1 ;;
                        --[xX]*[tT]*[rR]*[aA]*[cC]*[eE]) xt=1 ;;
                        --*) ;;
                        -*x*) xt=1 ;;
                        -*o) xo=1 ;;
                    esac
                fi ;;
            printenv)
                case "$d" in -*) ;; *) if g4_envish_name "$d"; then hit=1; note="printenv of a credential variable"; fi ;; esac ;;
            declare|typeset|export|readonly)
                case "$d" in
                    -*[fF]*) ;;
                    -*[px]*) pflag=1 ;;
                    -*)   ;;
                    SHELLOPTS=*xtrace*|BASH_XTRACEFD=*) xt=1 ;;
                    *)    nnames=$((nnames + 1))
                          if [ "$pflag" = 1 ] && g4_envish_name "${d%%=*}"; then hit=1; note="$cmd -p of a credential variable"; fi ;;
                esac ;;
            echo|printf)
                rest="$d"
                while [[ $rest =~ $re ]]; do
                    name="${BASH_REMATCH[1]}"
                    if g4_envish_name "$name"; then hit=1; note="$cmd prints a credential variable"; fi
                    rest="${rest#*"${BASH_REMATCH[0]}"}"
                done ;;
            gh)
                case "$d" in --show-token|-t) showtok=1 ;; esac
                if [ "$a1" = gist ] && { g4_secret_tok "$d" || g4_glob_secret "$w" "${g4g[i]:-}"; }; then hit=1; note="gh gist of a secret file"; fi ;;
            git)
                case "$gsc:$d" in
                    show:-*|cat-file:-*) ;;
                    show:*:*|cat-file:*:*) if g4_secret_tok "$d"; then hit=1; note="git $gsc of a committed secret file"; fi ;;
                esac ;;
            security) case "$d" in --*) ;; -*[wg]*) kflag=1 ;; esac ;;
            kwallet-query) case "$d" in -r|--read-password) hit=1; note="kwallet-query -r prints a wallet secret" ;; esac ;;
            busctl|gdbus|dbus-send)
                case "$d" in
                    *GetSecret*) hit=1; note="$cmd GetSecret prints a keyring secret" ;;
                    org.freedesktop.systemd1*|--dest=org.freedesktop.systemd1*) sd1=1 ;;
                    Environment|string:Environment|GetAll|*.GetAll|introspect) sdenv=1 ;;
                esac ;;
            gcloud)
                case "$d" in
                    print-access-token|print-identity-token|config-helper) hit=1; note="gcloud $d prints a credential" ;;
                esac ;;
            systemctl)
                if [ "$scpv" = 1 ]; then
                    scpv=0; scprop=1
                    case ",$d," in *,Environment,*) scenv=1 ;; esac
                else
                    case "$d" in
                        show-environment) hit=1; note="systemctl show-environment prints the whole systemd manager environment, credentials included. $G4_SD_HINT" ;;
                        -p|--property) scpv=1 ;;
                        -p?*|--property=*)
                            scprop=1; scv="${d#--property=}"; scv="${scv#-p}"
                            case ",$scv," in *,Environment,*) scenv=1 ;; esac ;;
                    esac
                fi ;;
            sops|age|rage) case "$d" in -d|--decrypt) kflag=1 ;; esac ;;
        esac
        case "$cls" in
            any)
                if [ "$skip_out" = 1 ]; then skip_out=0
                elif g4_secret_tok "$d" || g4_glob_secret "$w" "${g4g[i]:-}"; then hit=1; note="$cmd of a secret file"; fi
                case "$cmd:$d" in
                    curl:-o|curl:--output|wget:-O|wget:--output-document|wget:-P) skip_out=1 ;;
                esac ;;
            src)
                case "$d" in
                    --target-directory|--target-directory=*) if [ "$cmd" = cp ]; then tdir=1; fi ;;
                    --*=*) if g4_secret_tok "$d"; then last_secret=1; fi ;;
                    --*) ;;
                    -*t*) if [ "$cmd" = cp ]; then tdir=1; fi ;;
                    -*) ;;
                    *)  if [ "$last_secret" = 1 ]; then hit=1; note="$cmd of a secret file"; fi
                        last_secret=0
                        if g4_secret_tok "$d" || g4_glob_secret "$w" "${g4g[i]:-}"; then last_secret=1; fi ;;
                esac ;;
            zip)
                case "$d" in
                    --stdout|--to-stdout) zc=1 ;;
                    --*) ;;
                    -*c*) zc=1 ;;
                    -*) ;;
                    *)  if g4_secret_tok "$d" || g4_glob_secret "$w" "${g4g[i]:-}"; then zsec=1; fi ;;
                esac ;;
        esac
    done
    set +f
    for w in "${g4hs[@]:-}"; do
        if [ -n "$w" ] && g4_herestr_cred "$w"; then herecred=1; fi
    done
    if [ "$tdir" = 1 ] && [ "$last_secret" = 1 ]; then hit=1; note="$cmd of a secret file"; fi
    if [ "$cls" = zip ] && [ "$zc" = 1 ] && [ "$zsec" = 1 ]; then hit=1; note="$cmd -c of a secret file"; fi
    if [ "$cls" = any ] && [ "$herecred" = 1 ]; then hit=1; note="$cmd is fed a credential variable"; fi
    case "$cmd" in
        '') if [ "$wrap" = env ]; then hit=1; note="bare env dumps the environment"; fi ;;
        printenv) if [ "$nargs" = 0 ]; then hit=1; note="bare printenv dumps the environment"; fi ;;
        set)      if [ "$nargs" = 0 ] && [ "$nflags" = 0 ]; then hit=1; note="bare set dumps shell variables"; fi ;;
        declare|typeset|export|readonly)
            if [ "$nargs" = 0 ] && [ "$nflags" = 0 ]; then hit=1; note="bare $cmd dumps variables"; fi
            if [ "$pflag" = 1 ] && [ "$nnames" = 0 ]; then hit=1; note="$cmd -p dumps variables"; fi ;;
        gh) if [ "$a1" = auth ] && { [ "$a2" = token ] || [ "$showtok" = 1 ]; }; then hit=1; note="gh auth token prints a credential"; fi ;;
        t3) case "$a1 $a2 $a3" in pair\ *|"auth session issue"|"auth pairing create") hit=1; note="this t3 command prints a login" ;; esac ;;
        busctl|gdbus|dbus-send)
            if [ "$sd1" = 1 ] && [ "$sdenv" = 1 ]; then
                hit=1; note="$cmd read of the systemd manager environment prints credentials. $G4_SD_HINT"
            fi ;;
        systemctl)
            if [ "$a1" = show ] && { [ "$scenv" = 1 ] || { [ "$nargs" = 1 ] && [ "$scprop" = 0 ]; }; }; then
                hit=1; note="systemctl show reads the systemd manager environment, credentials included. $G4_SD_HINT"
            fi ;;
        secret-tool)
            case "$a1" in lookup|search|store) hit=1; note="secret-tool $a1 reads or writes a keyring secret" ;; esac ;;
        security)
            case "$a1" in
                dump-keychain) hit=1; note="security dump-keychain prints keychain secrets" ;;
                find-generic-password|find-internet-password)
                    if [ "$kflag" = 1 ]; then hit=1; note="security $a1 -w/-g prints a keychain secret"; fi ;;
            esac ;;
        systemd-creds) case "$a1" in decrypt|cat) hit=1; note="systemd-creds $a1 prints a credential" ;; esac ;;
        op) case "$a1" in read|inject|run) hit=1; note="op $a1 hands out a 1Password secret" ;; esac ;;
        sops)
            case "$a1" in decrypt|edit|exec-env|exec-file) kflag=1 ;; esac
            if [ "$kflag" = 1 ]; then hit=1; note="sops decrypts a secret file"; fi ;;
        age|rage) if [ "$kflag" = 1 ]; then hit=1; note="$cmd -d decrypts a secret file"; fi ;;
        himmel-secrets)
            case "$a1" in get|put|import-env|export-env|restore) hit=1; note="himmel-secrets $a1 handles a secret value" ;; esac ;;
        bash|sh|zsh|dash|ksh)
            if [ "${a1##*/}" = himmel-secrets ]; then
                case "$a2" in get|put|import-env|export-env|restore) hit=1; note="himmel-secrets $a2 handles a secret value" ;; esac
            fi ;;
    esac
    if [ "$xt" = 1 ]; then
        hit=1; note="shell tracing prints the inherited environment into the transcript (no env -i exemption)"
    fi
    if [ "$hit" = 1 ]; then block=1; g4_note="$note"; fi
    return 0
}

rs_g4_plain() {
    local line
    rs_plain_split "$1"
    while IFS= read -r line; do
        [ -z "$line" ] || g4_clause "$line"
    done <<<"$REPLY"
}

rs_hash_in_substitution_word() (
    st_tokenize "$1" || exit 0
    unset GU_SW GU_SR
    rs_logical_segments
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        if [ "${ST_Q[k]}" = 0 ] && [[ ${ST_W[k]} == __rs_hash__* ]]; then
            s=${ST_S[k]}
            [ "${RS_LS[s]}" = "$s" ] || exit 0
        fi
        k=$((k + 1))
    done
    exit 1
)

# shellcheck disable=SC2016 # a literal ${GU}
rs_g4_plain_pass() {
    local re='\$\{[^}]*\}' rest=$cmd base='' span pre post closer
    if [ "${GU_FLATTENED:-0}" = 1 ]; then
        while [[ $rest =~ $re ]]; do
            span=${BASH_REMATCH[0]}
            base=$base${rest%%"$span"*}'${GU}'
            rest=${rest#*"$span"}
            span=${span#??}
            rs_g4_plain "${span%\}}"
        done
    fi
    [ "${ST_COMMENT:-0}" = 1 ] || return 0
    rest=$base$rest base=''
    while [[ $rest == *[\)\`]'#'* ]]; do
        pre=${rest%%[\)\`]'#'*}
        closer=${rest:${#pre}:1}
        post=${rest:${#pre} + 2}
        if rs_hash_in_substitution_word "$base$pre${closer}__rs_hash__$post"; then
            rs_g4_plain "#${post%%$'\n'*}"
            base=$base$pre${closer}_
        else
            base=$base$pre$closer'#'
        fi
        rest=$post
    done
}

interp_env_dump() {
    local t="$1" k
    if [[ $t =~ /proc/[^/[:space:]]+/environ ]]; then return 0; fi
    for k in 'environ.get(' 'environ[' 'environb.get(' 'environb[' \
        'process.env[' 'Bun.env[' 'Deno.env.get(' 'Deno.env.has('; do
        t="${t//"$k"/}"
    done
    while [[ $t =~ process\.env\.[A-Za-z_] ]]; do
        t="${t/process.env./}"
    done
    while [[ $t =~ Bun\.env\.[A-Za-z_] ]]; do
        t="${t/Bun.env./}"
    done
    if [[ $t =~ (^|[^A-Za-z0-9_])(environb?|process\.env|Bun\.env|Deno\.env)([^A-Za-z0-9_]|$) ]]; then return 0; fi
    return 1
}

rs_interp_text() {
    local s k c w n o t='' g0 keep
    local -a idx rd
    REPLY=$1
    [ "${GU_TOKENIZED:-0}" = 1 ] || return 0
    # shellcheck disable=SC2016 # literal $( and ` bytes
    case "$1" in *'<<'* | *'$('* | *'`'*) return 0 ;; esac
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        case "${ST_SEP[s]:-}" in '' | ';' | '&&' | '||' | '|' | '&' | nl) ;; *) return 0 ;; esac
        rd[s]=0
        read -r -a idx <<<"${GU_SW[s]:-}"
        c=${GU_CORE[s]:-x}
        if [ "$c" = 0 ] && [ "${#idx[@]}" -gt 0 ] && [ "${ST_Q[idx[0]]}${ST_X[idx[0]]}${ST_G[idx[0]]}" = 000 ]; then
            case "${ST_W[idx[0]]}" in
                grep | egrep | fgrep | cat | head | tail | wc | ls | cut | tr | nl | jq) rd[s]=1 ;;
                sed) if st_sed_args "${idx[0]}" 0; then rd[s]=1; fi ;;
                git) case "${ST_W[idx[1]]:-}" in grep | log | show | diff) rd[s]=1 ;; esac
                    for k in "${idx[@]:1}"; do
                        [ "${ST_X[k]}${ST_G[k]}" = 00 ] || rd[s]=0
                        case "${ST_W[k]}" in
                            -O* | -[!-]*O* | -x) rd[s]=0 ;;
                            --?*) n=${ST_W[k]#--}; n=${n%%=*}
                                for o in open-files-in-pager exec extcmd output ext-diff textconv; do
                                    case "$o" in "$n"*) rd[s]=0 ;; esac
                                done ;;
                        esac
                    done ;;
            esac
        fi
        s=$((s + 1))
    done
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        w=${ST_W[k]}
        if [ "${ST_Q[k]}" = 0 ]; then
            case "$w" in
                '{' | '}' | if | then | else | elif | fi | for | while | until | do | done | case | 'esac' | select | function | coproc) return 0 ;;
            esac
        fi
        case "${ST_RO[k]}" in
            *'>&') case "$w" in *[!0-9-]* | '') rd[ST_S[k]]=0 ;; esac ;;
            *'>'*) [ "$w" = /dev/null ] || rd[ST_S[k]]=0 ;;
        esac
        k=$((k + 1))
    done
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        g0=$s keep=0
        while :; do
            [ "${rd[s]}" = 1 ] || keep=1
            [ "${ST_SEP[s]:-}" = '|' ] && [ "$((s + 1))" -lt "$ST_NSEG" ] || break
            s=$((s + 1))
        done
        if [ "$keep" = 1 ]; then
            k=0
            while [ "$k" -lt "$ST_N" ]; do
                if [ "${ST_S[k]}" -ge "$g0" ] && [ "${ST_S[k]}" -le "$s" ]; then t="$t ${ST_W[k]}"; fi
                k=$((k + 1))
            done
        fi
        s=$((s + 1))
    done
    REPLY=$t
}

SCAN_MAX_DEPTH=4
scan_clause() {
    local clause="$1" depth="$2"
    local cmdtok="" reader=0 secret_after=0 inplace=0 prev=""
    local pattern_cmd=0
    local grep_cmd=0
    local at_pos0=0
    local expect_pattern_val=0
    local expect_file_val=0
    local wrap="" wrap_val=0 need_dur=0 xargs_file=0 jq_pre
    local interp=0
    local found_c=0
    local interp_val=0
    local body_state=0
    local body="" bodyq=""
    local tok dtok this_at_pos0 t ti=0 rest_lt=0 ipc
    local find_cmd=0 find_in=0 find_body="" fi_k
    local jq_prog=0 jq_skip=0 tq_k
    local -a toks tqs find_bodies
    if [ "$depth" -gt "$SCAN_MAX_DEPTH" ]; then block=1; return 0; fi
    if [ "${GU_TOKENIZED:-0}" != 1 ]; then g4_clause "$clause"; fi
    rs_tokens "$clause"
    [ "${#RS_TOKS[@]}" -gt 0 ] || return 0
    toks=("${RS_TOKS[@]}")
    for tq_k in ${RS_TQ[@]+"${!RS_TQ[@]}"}; do tqs[tq_k]=${RS_TQ[tq_k]}; done
    for tok in "${toks[@]}"; do
        tok="${tok//$'\r'/}"
        ti=$((ti + 1))
        if [ "$prev" = "<" ] && is_secret_path "$tok"; then
            block=1
        fi
        if [ -z "$cmdtok" ]; then
            dtok="${tok//[\'\"\\]/}"
            if [ "$wrap_val" = "1" ]; then
                wrap_val=0
                if [ "$xargs_file" = 1 ] && is_secret_path "$dtok"; then block=1; fi
                xargs_file=0
                prev="$tok"; continue
            fi
            case "$tok" in
                "<"|">")                            prev="$tok"; continue ;;
                [A-Za-z_]*=*)                       prev="$tok"; continue ;;
            esac
            if [ -n "$wrap" ]; then
                case "$dtok" in
                    -*)
                        if [ "$wrap" = command ]; then
                            case "$dtok" in --*) ;; -*[vV]*) return 0 ;; esac
                        fi
                        if wrapper_flag_takes_value "$wrap" "$dtok"; then wrap_val=1; fi
                        if [ "$wrap" = xargs ]; then
                            case "$dtok" in
                                -a|--a|--ar|--arg|--arg-|--arg-f|--arg-fi|--arg-fil|--arg-file)
                                    xargs_file=1; wrap_val=1 ;;
                                --a*=*)
                                    if is_secret_path "${dtok#*=}"; then block=1; fi ;;
                                -a?*)
                                    if is_secret_path "${dtok#-a}"; then block=1; fi ;;
                            esac
                        fi
                        prev="$tok"; continue ;;
                esac
                if [ "$need_dur" = "1" ]; then need_dur=0; prev="$tok"; continue; fi
            fi
            case "$dtok" in
                sudo|doas|env|xargs|time|nice|command|nohup|timeout)
                    wrap="$dtok"; need_dur=0
                    if [ "$wrap" = "timeout" ]; then need_dur=1; fi
                    prev="$tok"; continue ;;
                if|while|until|then|else|elif|"!")  prev="$tok"; continue ;;
            esac
            cmdtok="$tok"
            if is_reader_cmd "${dtok##*/}"; then reader=1; fi
            if is_interp_cmd "$dtok"; then interp=1; fi
            if is_pattern_arg_cmd "${dtok##*/}"; then pattern_cmd=1; fi
            case "${dtok##*/}" in grep|egrep|fgrep) grep_cmd=1 ;; find) find_cmd=1 ;; jq) jq_prog=${RS_JQ_PROG_SAFE:-0}; for ((jq_pre = 0; jq_pre < ti - 1; jq_pre++)); do case "${toks[jq_pre]}" in [A-Za-z_]*=*) ;; *) jq_prog=0 ;; esac; done ;; esac
            at_pos0=1
            ipc="${cmdtok//[\'\"\\]/}"
            if rs_edits_in_place "${ipc##*/}"; then inplace=1; fi
            prev="$tok"
            continue
        fi
        if [ "$find_cmd" = 1 ]; then
            dtok="${tok//[\'\"\\]/}"
            if [ "$find_in" = 0 ]; then
                case "$dtok" in -exec|-execdir|-ok|-okdir) find_in=1 find_bodies=("") ;; esac
            elif case "$dtok" in -exec|-execdir|-ok|-okdir) true ;; *) false ;; esac; then
                if [ "${#find_bodies[@]}" -ge 8 ]; then block=1; return 0; fi
                fi_k=0
                while [ "$fi_k" -lt "${#find_bodies[@]}" ]; do
                    find_bodies[fi_k]="${find_bodies[fi_k]} $tok"
                    fi_k=$((fi_k + 1))
                done
                find_bodies[${#find_bodies[@]}]=""
            elif [ "$dtok" = ';' ] || { [ "$dtok" = + ] && [ "$prev" = '{}' ]; }; then
                find_in=0
                for find_body in "${find_bodies[@]}"; do scan_clause "$find_body" $((depth + 1)); done
            else
                fi_k=0
                while [ "$fi_k" -lt "${#find_bodies[@]}" ]; do
                    find_bodies[fi_k]="${find_bodies[fi_k]} $tok"
                    fi_k=$((fi_k + 1))
                done
            fi
            prev="$tok"; continue
        fi
        if [ "$reader" = 0 ] && [ "$interp" = 0 ]; then
            if [ "$rest_lt" = 0 ]; then
                case "${toks[*]:ti-1}" in *'<'*) rest_lt=1 ;; *) break ;; esac
            fi
            prev="$tok"; continue
        fi
        this_at_pos0="$at_pos0"; at_pos0=0
        if [ "$grep_cmd" = "1" ] && [ "$this_at_pos0" = "1" ] && [ "${RS_SEG_USED:-0}" = 1 ]; then
            case "$tok" in
                -*[!a-zA-Z]*|-|-*[ABCDdefm]*) ;;
                -?*) at_pos0=1 ;;
            esac
        fi
        jq_skip=0
        if [ "$jq_prog" = 2 ]; then
            if [ "${tqs[ti-1]:-}" = "'" ]; then jq_skip=1; else jq_prog=0; fi
        fi
        if [ "$jq_prog" = 1 ]; then
            case "$tok" in
                --compact-output|--raw-output|--join-output|--ascii-output|--slurp|--null-input|--exit-status|--sort-keys|--tab|--raw-input|--color-output|--monochrome-output) ;;
                -*[!crjasneSCMRhV]*|--*) jq_prog=0 ;;
                -?*) ;;
                \'-*) jq_prog=0 ;;
                \'*) case "$tok" in *\$*|*\`*) is_secret_path "${tok%%[\$\`]*}" && secret_after=1 ;; esac
                     if rs_jq_from_file_after; then jq_prog=0; else jq_prog=2; jq_skip=1; fi ;;
                *) jq_prog=0 ;;
            esac
        fi
        if [ "$expect_pattern_val" != "1" ] && [ "$expect_file_val" != "1" ] \
            && glued_opt_secret "$tok"; then
            secret_after=1; glued_tok="$tok"
        fi
        if [ "$expect_pattern_val" = "1" ]; then
            expect_pattern_val=0
            if [ "${RS_SHADOW_CMD:-0}" = 1 ] && is_secret_path "$tok"; then secret_after=1; fi
        elif [ "$expect_file_val" = "1" ]; then
            expect_file_val=0
            is_secret_path "$tok" && secret_after=1
        elif [ "$pattern_cmd" = "1" ] && { [ "$tok" = "-e" ] || [ "$tok" = "--regexp" ]; }; then
            expect_pattern_val=1
            is_secret_path "$tok" && secret_after=1
        elif [ "$tok" = "-f" ] || [ "$tok" = "--file" ]; then
            expect_file_val=1
            is_secret_path "$tok" && secret_after=1
        elif [ "$pattern_cmd" = "1" ] && [ "$this_at_pos0" = "1" ] && [ "$wrap" != xargs ] \
            && [ "${RS_SHADOW_CMD:-0}" = 0 ] && is_quoted_pattern_tok "$tok" && ! rs_pattern_from_option; then
            :
        elif [ "$jq_skip" = 1 ]; then
            :
        elif is_secret_path "$tok"; then
            secret_after=1
        fi

        if [ "$interp" = "1" ]; then
            if [ "$found_c" = "0" ]; then
                if [ "$interp_val" = "1" ]; then
                    interp_val=0
                    case "${tok//[\'\"\\]/}" in -c|-*c) found_c=1 ;; esac
                else
                    case "${tok//[\'\"\\]/}" in
                        --rcfile|--init-file)   interp_val=1 ;;
                        --*)                    : ;;
                        -*c*)                   found_c=1 ;;
                        -*o|-*O|+*o|+*O)        interp_val=1 ;;
                        -*|+*)                  : ;;
                        *)      interp=0 ;;
                    esac
                fi
            elif [ "$body_state" = "0" ]; then
                case "$tok" in
                    -*) : ;;
                    *)
                        bodyq="" t="$tok"
                        case "$tok" in
                            \'*)    bodyq="'"; t="${tok#\'}" ;;
                            \"*)    bodyq='"'; t="${tok#\"}" ;;
                            \$\'*)  bodyq="'"; t="${tok#\$\'}" ;;
                        esac
                        body="$t"; body_state=1
                        if [ -z "$bodyq" ]; then body_state=2; fi
                        ;;
                esac
            elif [ "$body_state" = "1" ]; then
                t="$tok"
                body="$body $t"
            fi
            if [ "$body_state" = "1" ] && [ -n "$bodyq" ]; then
                case "$bodyq:$t" in
                    "'":*\')             body_state=2 ;;
                    '"':*\\\")           : ;;
                    '"':*\")             body_state=2 ;;
                esac
            fi
            if [ "$body_state" = "2" ]; then interp=0; fi
        fi
        prev="$tok"
    done
    if [ "$find_in" = 1 ]; then
        for find_body in "${find_bodies[@]}"; do scan_clause "$find_body" $((depth + 1)); done
    fi
    if [ "$reader" = "1" ] && [ "$secret_after" = "1" ] && [ "$inplace" = "0" ]; then
        block=1
    fi
    if [ "$body_state" != "0" ]; then
        if [ "$body_state" = "2" ] && [ -n "$bodyq" ]; then body="${body%?}"; fi
        if [ "$bodyq" = '"' ]; then
            body="${body//\\\"/\"}"
            body="${body//\\\\/\\}"
        fi
        scan_clause "$body" $((depth + 1))
    fi
    return 0
}

RS_SSH_VALUE_OPTS='BbcDEeFIiJLlmOoPpQRSWw'
RS_T_PY='os.system os.popen os.exec os.spawn subprocess pty.spawn commands.'
RS_T_JS='child_process execSync exec( execFile spawn'
RS_T_AWK='system getline |'

rs_shadow_cmd() {
    local s=0 k
    local -a idx nx
    RS_SHADOW_CMD=0
    [ "${GU_TOKENIZED:-0}" = 1 ] || return 0
    while [ "$s" -lt "$ST_NSEG" ]; do
        read -r -a idx <<<"${GU_SW[s]:-}"
        k=${GU_CORE[s]:-0}
        if [ "${GU_LOOKUP[s]:-0}" = 0 ] && [ "$k" -lt "${#idx[@]}" ]; then
            case "${ST_W[idx[k]]}" in
                alias | eval | source | . | function) RS_SHADOW_CMD=1 ;;
            esac
        fi
        if [ "${ST_SEP[s]:-}" = '(' ] && [ "${ST_SEP[s + 1]:-}" = ')' ] && [ "${#idx[@]}" -gt 0 ]; then
            read -r -a nx <<<"${GU_SW[s + 1]:-}"
            [ "${#nx[@]}" -gt 0 ] || RS_SHADOW_CMD=1
        fi
        s=$((s + 1))
    done
}

rs_body_add() {
    [ -n "$1" ] || return 0
    RS_B[${#RS_B[@]}]=$1
    RS_BR[${#RS_BR[@]}]=${2:-0}
}

rs_join_from() {
    local i=$1
    REPLY=''
    while [ "$i" -lt "${#RS_A[@]}" ]; do
        REPLY=$REPLY${REPLY:+ }${RS_A[i]}
        i=$((i + 1))
    done
}

rs_ssh_options() {
    local a j c
    while [ "$RS_I" -lt "${#RS_A[@]}" ]; do
        a=${RS_A[RS_I]}
        case "$a" in
            --) RS_I=$((RS_I + 1)); RS_DD=1; return 0 ;;
            -?*) ;;
            *) return 0 ;;
        esac
        j=1
        while [ "$j" -lt "${#a}" ]; do
            c=${a:j:1}
            case "$RS_SSH_VALUE_OPTS" in
                *"$c"*)
                    [ "$((j + 1))" -lt "${#a}" ] || RS_I=$((RS_I + 1))
                    break ;;
            esac
            j=$((j + 1))
        done
        RS_I=$((RS_I + 1))
    done
}

rs_body_ssh() {
    RS_I=1 RS_DD=0
    rs_ssh_options
    RS_I=$((RS_I + 1))
    [ "$RS_DD" = 1 ] || rs_ssh_options
    rs_join_from "$RS_I"
    rs_body_add "$REPLY" 1
}

rs_body_su() {
    local i=1 a j c
    while [ "$i" -lt "${#RS_A[@]}" ]; do
        a=${RS_A[i]}
        case "$a" in
            -c | --command | --session-command) i=$((i + 1)); rs_body_add "${RS_A[i]:-}" ;;
            --command=* | --session-command=*) rs_body_add "${a#*=}" ;;
            --*) ;;
            -?*)
                j=1
                while [ "$j" -lt "${#a}" ]; do
                    c=${a:j:1}
                    case "$c" in
                        c)
                            if [ "$((j + 1))" -lt "${#a}" ]; then rs_body_add "${a:j + 1}"
                            else i=$((i + 1)); rs_body_add "${RS_A[i]:-}"; fi
                            break ;;
                        s | g | G | w)
                            [ "$((j + 1))" -lt "${#a}" ] || i=$((i + 1))
                            break ;;
                    esac
                    j=$((j + 1))
                done ;;
        esac
        i=$((i + 1))
    done
}

rs_body_watch() {
    local i=1 a j c
    while [ "$i" -lt "${#RS_A[@]}" ]; do
        a=${RS_A[i]}
        case "$a" in
            --) i=$((i + 1)); break ;;
            --exec) return 0 ;;
            --interval | --equexit | --shotsdir) i=$((i + 1)) ;;
            --*) ;;
            -?*)
                j=1
                while [ "$j" -lt "${#a}" ]; do
                    c=${a:j:1}
                    case "$c" in
                        x) return 0 ;;
                        n | q | s)
                            [ "$((j + 1))" -lt "${#a}" ] || i=$((i + 1))
                            break ;;
                    esac
                    j=$((j + 1))
                done ;;
            *) break ;;
        esac
        i=$((i + 1))
    done
    rs_join_from "$i"
    rs_body_add "$REPLY"
}

rs_body_unlisted_shell() {
    local i=1
    while [ "$i" -lt "${#RS_A[@]}" ]; do
        case "${RS_A[i]}" in
            --command=*) rs_body_add "${RS_A[i]#*=}" ;;
            --command) rs_body_add "${RS_A[i + 1]:-}" ;;
            --*) ;;
            -*c*) rs_body_add "${RS_A[i + 1]:-}" ;;
        esac
        i=$((i + 1))
    done
}

rs_reads_stdin() {
    local i=1 a l nval has_s=0
    while [ "$i" -lt "${#RS_A[@]}" ]; do
        a=${RS_A[i]}
        case "$a" in
            -- | -) i=$((i + 1)); break ;;
            --rcfile | --init-file) i=$((i + 2)) ;;
            --*) i=$((i + 1)) ;;
            [-+]?*)
                l=${a:1}
                case "$l" in *c*) return 1 ;; esac
                case "$a" in -*s*) has_s=1 ;; esac
                nval=${l//[!oO]/}
                i=$((i + 1 + ${#nval})) ;;
            *) break ;;
        esac
    done
    [ "$has_s" = 1 ] || [ "$i" -ge "${#RS_A[@]}" ]
}

rs_body_piped() {
    local s=$1 p t=0 k i=0 out=''
    local -a w idx
    w=()
    [ "$s" -gt 0 ] || return 0
    case "${ST_SEP[s - 1]:-}" in '|' | '|&') ;; *) return 0 ;; esac
    p=${RS_LS[s - 1]}
    while [ "$t" -lt "$s" ]; do
        if [ "${RS_LS[t]}" = "$p" ]; then
            read -r -a idx <<<"${GU_SW[t]:-}"
            k=0
            [ "$t" != "$p" ] || k=${GU_CORE[p]:-0}
            while [ "$k" -lt "${#idx[@]}" ]; do
                w[${#w[@]}]=${ST_W[idx[k]]}
                k=$((k + 1))
            done
        fi
        t=$((t + 1))
    done
    [ "${#w[@]}" -gt 0 ] || return 0
    case "${w[0]##*/}" in
        echo)
            i=1
            while [ "$i" -lt "${#w[@]}" ]; do
                case "${w[i]}" in -n | -e | -E) i=$((i + 1)) ;; *) break ;; esac
            done
            while [ "$i" -lt "${#w[@]}" ]; do
                out=$out${out:+ }${w[i]}
                i=$((i + 1))
            done ;;
        printf)
            i=1
            case "${w[1]:-}" in -v*) return 0 ;; --) i=2 ;; esac
            while [ "$i" -lt "${#w[@]}" ]; do
                out=$out${out:+$'\n'}${w[i]}
                i=$((i + 1))
            done ;;
    esac
    rs_body_add "$out"
}

rs_body_shell() {
    local s=$1 k
    rs_reads_stdin || return 0
    rs_body_piped "$s"
    for k in ${GU_SR[s]:-}; do
        case "${ST_RO[k]}" in '<<<' | '0<<<') rs_body_add "${ST_W[k]}" ;; esac
    done
}

rs_code_word() {
    local lang=$1 i=1 a file=0 found=0
    RS_CODE=()
    while [ "$i" -lt "${#RS_A[@]}" ]; do
        a=${RS_A[i]}
        case "$lang:$a" in
            py:--*) ;;
            py:-m* | py:-) return 0 ;;
            py:-[WX]) i=$((i + 1)) ;;
            py:-*c*)
                a=${a#*c}
                if [ -z "$a" ]; then i=$((i + 1)); a=${RS_A[i]:-}; fi
                RS_CODE[0]=$a; return 0 ;;
            js:--eval=* | js:--print=*) RS_CODE[${#RS_CODE[@]}]=${a#*=} ;;
            js:--eval | js:--print | js:-e | js:-p | js:-pe) i=$((i + 1)); RS_CODE[${#RS_CODE[@]}]=${RS_A[i]:-} ;;
            awk:-e | awk:--source) i=$((i + 1)); RS_CODE[${#RS_CODE[@]}]=${RS_A[i]:-}; found=1 ;;
            awk:--source=*) RS_CODE[${#RS_CODE[@]}]=${a#*=}; found=1 ;;
            awk:-f | awk:--file) file=1; i=$((i + 1)) ;;
            awk:-f?* | awk:--file=*) file=1 ;;
            awk:-[FvW]) i=$((i + 1)) ;;
            *:-*) ;;
            awk:*)
                [ "$found" = 1 ] || [ "$file" = 1 ] || RS_CODE[0]=$a
                return 0 ;;
            *) return 0 ;;
        esac
        i=$((i + 1))
    done
}

# shellcheck disable=SC1003 # literal quote and backslash bytes
rs_literals() {
    local lang=$1 rest=$2 quotes pre q lit chunk c all='' n=0 i j
    local -a lits
    case "$lang" in
        py) quotes=\'\" ;;
        js) quotes=\'\"\` ;;
        *) quotes=\" ;;
    esac
    while [[ $rest == *["$quotes"]* ]]; do
        pre=${rest%%["$quotes"]*}
        q=${rest:${#pre}:1}
        rest=${rest:${#pre} + 1}
        lit=''
        while :; do
            chunk=${rest%%["$q"\\]*}
            lit=$lit$chunk
            c=${rest:${#chunk}:1}
            rest=${rest:${#chunk} + 1}
            [ "$c" = '\' ] || break
            c=${rest:0:1}
            rest=${rest:1}
            case "$c" in n) c=$'\n' ;; t) c=$'\t' ;; esac
            lit=$lit$c
        done
        pre=${pre%"${pre##*[![:space:]]}"}
        if [ "$lang" = awk ] && [[ $pre == *'<' ]] && [[ $RS_CODE_NOW == *getline* ]] && is_secret_path "$lit"; then
            block=1
        fi
        lits[n]=$lit
        n=$((n + 1))
        all=$all${all:+ }$lit
        case "$lit" in
            set | export | declare | typeset | readonly) ;;
            env) [[ $pre == *'(' || $pre == *'([' ]] && rs_body_add "$lit" ;;
            *) rs_body_add "$lit" ;;
        esac
    done
    [ "$n" -gt 1 ] || return 0
    rs_body_add "$all"
    i=1
    while [ "$i" -lt "$((n - 1))" ]; do
        if is_reader_cmd "${lits[i]##*/}"; then
            all=${lits[i]} j=$((i + 1))
            while [ "$j" -lt "$n" ]; do
                all="$all ${lits[j]}"
                j=$((j + 1))
            done
            rs_body_add "$all"
        fi
        i=$((i + 1))
    done
}

rs_body_code() {
    local lang=$1 words code t hit
    local -a RS_CODE list
    case "$lang" in py) words=$RS_T_PY ;; js) words=$RS_T_JS ;; *) words=$RS_T_AWK ;; esac
    read -r -a list <<<"$words"
    rs_code_word "$lang"
    for code in ${RS_CODE[@]+"${RS_CODE[@]}"}; do
        hit=0
        for t in "${list[@]}"; do
            case "$code" in *"$t"*) hit=1 ;; esac
        done
        [ "$hit" = 1 ] || continue
        RS_CODE_NOW=$code
        rs_literals "$lang" "$code"
    done
}

rs_body_glob() {
    local w reader=0 nc
    set -f
    # shellcheck disable=SC2086 # intentional word split
    for w in $1; do
        if [ "$reader" = 0 ]; then
            case "$w" in
                [A-Za-z_]*=* | -* | sudo | doas | env | time | nice | command | nohup | timeout | [0-9]*) continue ;;
            esac
            is_reader_cmd "${w##*/}" || break
            reader=1
            continue
        fi
        case "$w" in
            *[\'\"\{]* | '*' | */'*') continue ;;
            *[*?[]*) ;;
            *) continue ;;
        esac
        nc=$(shopt -p nocasematch || true) # swallow-ok: shopt -p exits 1 when the option is off and still prints it
        shopt -s nocasematch
        if rs_glob_could_be_secret "$w"; then block=1; fi
        eval "$nc"
    done
    set +f
}

rs_body_pass() {
    local s=0 k i b line used=${RS_SEG_USED:-0}
    local -a idx RS_A RS_B RS_BR
    RS_A=() RS_B=() RS_BR=()
    [ "${GU_TOKENIZED:-0}" = 1 ] || return 0
    while [ "$s" -lt "$ST_NSEG" ]; do
        read -r -a idx <<<"${GU_SW[s]:-}"
        k=${GU_CORE[s]:-0}
        if [ "${GU_LOOKUP[s]:-0}" = 0 ] && [ "$k" -lt "${#idx[@]}" ]; then
            RS_A=()
            while [ "$k" -lt "${#idx[@]}" ]; do
                RS_A[${#RS_A[@]}]=${ST_W[idx[k]]}
                k=$((k + 1))
            done
            b=${RS_A[0]##*/}
            case "$b" in
                ssh) rs_body_ssh ;;
                su | runuser) rs_body_su ;;
                watch) rs_body_watch ;;
                rbash | fish | csh | tcsh) rs_body_unlisted_shell ;;
                python | python[23] | python3.*) rs_body_code py ;;
                node | nodejs) rs_body_code js ;;
                awk | gawk | mawk | nawk) rs_body_code awk ;;
                *) case "$GU_SHELLS" in *" $b "*) rs_body_shell "$s" ;; esac ;;
            esac
        fi
        s=$((s + 1))
    done
    i=0
    while [ "$i" -lt "${#RS_B[@]}" ]; do
        rs_plain_split "${RS_B[i]}"
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            RS_SEG_USED=0
            scan_clause "$line" 1
            g4_clause "$line"
            if [ "${RS_BR[i]}" = 1 ] || [ "${GU_CWD_UNKNOWN:-0}" = 1 ]; then rs_body_glob "$line"; fi
        done <<<"$REPLY"
        i=$((i + 1))
    done
    RS_SEG_USED=$used
}

case "$tool" in
    Read)
        fp="$_rd_fp"
        [ -z "$fp" ] && exit 0
        if is_secret_path "$fp"; then
            [ "${READ_SECRETS_OK:-0}" = "1" ] && exit 0
            echo "⛔ block-read-secrets: refusing Read of secret file: $fp" >&2
            jira_hint "$fp"
            bypass_hint
            exit 2
        fi
        ;;

    Grep)
        gpath="$_rd_gpath"
        case "$gpath" in \~ | \~/*) _rd_folder=$HOME${gpath#\~} ;; *) _rd_folder=${gpath:-.} ;; esac
        _rd_kind=''
        if misses_logins "$_rd_glob"; then _rd_kind=" ${_rd_glob##*.}"; fi
        if [ "${READ_SECRETS_OK:-0}" != 1 ] && login_folder "$_rd_folder" "$_rd_kind"; then
            echo "⛔ block-read-secrets: refusing a search that reads a login token: $_rd_folder" >&2
            echo "    The token lies in this folder or below it. Search one of its subfolders or files, or set glob to one kind of file, such as *.md." >&2
            bypass_hint
            exit 2
        fi
        [ -z "$gpath" ] && exit 0
        if is_secret_path "$gpath"; then
            [ "${READ_SECRETS_OK:-0}" = "1" ] && exit 0
            echo "⛔ block-read-secrets: refusing Grep on secret path: $gpath" >&2
            jira_hint "$gpath"
            bypass_hint
            exit 2
        fi
        ;;

    Bash)
        cmd="$_rd_cmd"
        [ -z "$cmd" ] && exit 0
        if [[ $cmd == *[$'\v\f']* ]] && ! printf '%s' "$cmd" | LC_ALL=C tr '\v\f' '  ' | jq -Rsc '{tool_name:"Bash",tool_input:{command:.}}' | "${BASH:-bash}" "${BASH_SOURCE[0]}" >/dev/null; then
            echo "    (denied with its special blanks read as ordinary spaces)" >&2
            exit 2
        fi
        if [ "$tool" = Bash ] && [[ $cmd == *rtk* || $cmd == *'<<'* ]]; then
            case "${BASH_SOURCE[0]}" in
                */*) _gu_lib=${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh ;;
                *) _gu_lib=lib/guard-unwrap.sh ;;
            esac
            # shellcheck source=lib/guard-unwrap.sh
            . "$_gu_lib" 2>/dev/null || { echo "block-read-secrets: cannot load $_gu_lib - failing closed" >&2; exit 2; }
            guard_drop_rtk "$cmd"; cmd=$GU_NO_RTK
            if [ "${GUARD_UNWRAP_DEPTH:-0}${GUARD_EXPANSION_DEPTH:-0}${RS_UNROLL_DEPTH:-0}" = 000 ]; then
                guard_drop_text "$cmd" file; cmd=$GU_NO_TEXT
            fi
        fi
        rs_in=${RS_SKIP_CLAUSES:-}
        unset RS_SKIP_CLAUSES

        if [ "$tool" = Bash ] && [ "${GUARD_UNWRAP_DEPTH:-0}" = 0 ] && [ "${GUARD_EXPANSION_DEPTH:-0}" = 0 ] \
            && [ "${RS_UNROLL_DEPTH:-0}" = 0 ]; then
            if [ -n "${RS_AST_TOP_CMD+x}" ]; then
                echo "⛔ block-read-secrets: refusing a call whose environment already sets RS_AST_TOP_CMD, which only this hook sets for its own child renders." >&2
                exit 2
            fi
            export RS_AST_TOP_CMD="$cmd"
        fi
        rs_memo_fill "$cmd"
        if [ "$tool" = Bash ] && [ "${READ_SECRETS_OK:-0}" != 1 ]; then
            if rs_unroll deny "$cmd"; then
                _rs_child=$(jq -cn --arg c "$RS_UNROLLED" '{tool_name:"Bash",tool_input:{command:$c}}') || exit 2
                if ! _rs_err=$(RS_UNROLL_DEPTH=1 "${BASH:-bash}" "${BASH_SOURCE[0]}" <<<"$_rs_child" 2>&1 >/dev/null); then
                    printf '%s\n' "$_rs_err" >&2
                    echo "    (denied in the form the loop runs: each item written in for the loop variable)" >&2
                    exit 2
                fi
            elif [ "$RS_UNROLL_WHY" = over ]; then
                echo "⛔ block-read-secrets: refusing a loop over more than $RS_UNROLL_DENY_CAP literal items, which this hook cannot write out per item. Split it into smaller loops." >&2
                bypass_hint
                exit 2
            elif [ -n "$RS_UNROLL_WHY" ]; then
                echo "⛔ block-read-secrets: refusing a loop over literal items: $RS_UNROLL_WHY." >&2
                bypass_hint
                exit 2
            fi
        fi

        case "${BASH_SOURCE[0]}" in
            */*) _gee_lib=${BASH_SOURCE[0]%/*}/../lib/guard-empty-expansion.sh ;;
            *) _gee_lib=../lib/guard-empty-expansion.sh ;;
        esac
        # shellcheck source=../lib/guard-empty-expansion.sh
        if ! { [ -r "$_gee_lib" ] && . "$_gee_lib"; } 2>/dev/null; then
            echo "block-read-secrets: cannot load $_gee_lib - failing closed" >&2
            exit 2
        fi
        if [ "$tool" = Bash ]; then
            case "${BASH_SOURCE[0]}" in
                */*) _gu_lib=${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh ;;
                *) _gu_lib=lib/guard-unwrap.sh ;;
            esac
            # shellcheck source=lib/guard-unwrap.sh
            if ! { [ -r "$_gu_lib" ] && . "$_gu_lib"; } 2>/dev/null; then
                echo "block-read-secrets: cannot load $_gu_lib - failing closed" >&2
                exit 2
            fi
            GU_QUOTE_ARGS=1 guard_unwrap "${BASH_SOURCE[0]}" "$cmd" || exit 2
            rs_here=0
            if [ "${1:-}" = --from-folder ]; then rs_here=1; fi
            if [ "$GU_CWD_UNKNOWN" = 1 ] && [ "$rs_here" = 0 ] && rs_shift_glob_secret "$cmd" && ! rs_ast_proves_safe "$cmd"; then
                echo "⛔ block-read-secrets: refusing a secret-shaped glob read after a cwd change (cd/pushd/env -C):" >&2
                echo "    $cmd" >&2
                echo "    Accepted: no cd, and the full path in front of the pattern: grep -n word /full/path/*.sh" >&2
                echo "    The shfmt command model could not prove it safe: $RS_AST_WHY" >&2
                bypass_hint
                exit 2
            fi
            if [ "$GU_CWD_UNKNOWN$rs_here${GUARD_EXPANSION_DEPTH:-0}" = 100 ] && [ "${READ_SECRETS_OK:-0}" != 1 ] && ! rs_follow "$cmd"; then exit 2; fi
        fi

        RS_SEG_USED=0
        if [ "${GU_TOKENIZED:-0}" = 1 ]; then rs_logical_segments; fi
        if rs_segment_clauses; then
            RS_SEG_USED=1
            normalized=$RS_SEG_CLAUSES
        else
            rs_plain_split "$cmd"
            normalized=$REPLY
        fi
        block=0
        RS_BRACE_OPT='' RS_BRACE_NOTE=''
        RS_JQ_PROG_SAFE=1
        rs_jq_re='(^|[^A-Za-z0-9_.-])(xargs|parallel|find)($|[^A-Za-z0-9_.-])'
        if [ "${GUARD_UNWRAP_DEPTH:-0}" != 0 ] || [[ $cmd =~ $rs_jq_re ]]; then RS_JQ_PROG_SAFE=0; fi
        glued_tok=""
        g4_note=""
        g4_interp=0
        if [ "${GU_TOKENIZED:-0}" = 1 ]; then g4_segments; rs_g4_plain_pass; fi
        rs_grep_options
        normalized=$normalized$RS_GREP_CLAUSES
        rs_shadow_cmd
        rs_base=() rs_skip_on=0 rs_ci=0
        if [ -n "$rs_in" ] && [ "${GUARD_EXPANSION_DEPTH:-0}" != 0 ] \
            && { [ "${rs_in:0:1}" != 1 ] || [ "${GU_TOKENIZED:-0}" = 1 ]; }; then
            rs_skip_on=1
            if [ "${rs_in:2:1}" = 1 ]; then g4_interp=1; fi
            while IFS= read -r clause; do rs_base[${#rs_base[@]}]=$clause; done <<<"${rs_in#*$'\n'}"
        fi
        while IFS= read -r clause; do
            rs_ci=$((rs_ci + 1))
            if [ -z "$clause" ]; then continue; fi
            if [ "$rs_skip_on" = 1 ] && [ "${rs_base[rs_ci - 1]-}" = "$clause" ]; then continue; fi
            scan_clause "$clause" 0
        done <<EOF
$normalized
EOF
        rs_body_pass
        if [ "$g4_interp" = 1 ] && rs_interp_text "$cmd" && interp_env_dump "$REPLY"; then
            block=1; g4_note="an interpreter prints the whole environment or reads /proc/*/environ"
        fi

        if [ "$block" != 1 ] && rs_search_pass; then
            block=1; g4_note="it reads a login token or another secret in or below $RS_LOGIN; take a subfolder or a file, or one kind of file: --include='*.md' (rg: -g '*.md', find: -name '*.md'); grep --exclude-dir='.*' leaves hidden folders out"
        fi

        if [ "$block" != 1 ]; then
            _rs_skip=
            if [ "${#normalized}" -le 30000 ]; then _rs_skip="${GU_TOKENIZED:-0} $g4_interp"$'\n'$normalized; fi
            _rs_gee=$cmd
            if [ "$tool" = Bash ] && rs_unroll prove "$cmd"; then _rs_gee=$RS_UNROLLED; fi
            if [ "${GU_CWD_UNKNOWN:-0}" = 1 ]; then rs_fill "$_rs_gee"; _rs_gee=$RS_FILLED; fi
            if [ "$tool" = Bash ] && [ "${GUARD_UNWRAP_DEPTH:-0}${GUARD_EXPANSION_DEPTH:-0}" = 00 ]; then guard_drop_text "$_rs_gee" all; _rs_gee=$GU_NO_TEXT; fi
            RS_SKIP_CLAUSES=$_rs_skip guard_expansion_recheck "${BASH_SOURCE[0]}" "$input" "$_rs_gee" '\.env|\.pem|\.key|\.p12|\.pfx|id_rsa|id_ed25519|credentials|secrets\.ya?ml|\.netrc|\.npmrc|\.aws|\.kube|hosts\.yml|tfstate|/etc/g?shadow|auth token|docker/config|gcloud|print-access-token|print-identity-token|config-helper|api-credit|access_tokens|adc\.json' || exit 2
        fi

        if [ "$block" = "1" ]; then
            [ "${READ_SECRETS_OK:-0}" = "1" ] && exit 0
            echo "⛔ block-read-secrets: refusing $tool command that reads a secret file:" >&2
            echo "    $cmd" >&2
            if [ -n "$g4_note" ]; then echo "    ($g4_note)" >&2; fi
            if [ -n "$RS_BRACE_NOTE" ]; then echo "    $RS_BRACE_NOTE" >&2; fi
            jira_hint "$cmd"
            bypass_hint
            if [ -n "$glued_tok" ]; then glued_hint "$glued_tok"; fi
            if pattern_hint_applies "$cmd"; then pattern_hint; fi
            exit 2
        fi
        ;;

    *)
        exit 0
        ;;
esac

exit 0
