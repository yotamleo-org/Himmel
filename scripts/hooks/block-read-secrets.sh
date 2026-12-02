#!/usr/bin/env bash
# PreToolUse hook for Bash/PowerShell/Read/Grep.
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
#     paren carries no mark), a brace expansion that builds the option
#     (`grep -n '.env' {-,}e TOKEN`), `?e` or `[-]e` reaching a planted file
#     named -e that the hook's own glob cannot see (after a cd, or planted by
#     the same command; one already in the hook's cwd expands to -e and is
#     refused), a shell function or an alias named grep that adds a fixed -e,
#     and GREP_OPTIONS on a grep that honours it.
#     A nested shell body (bash -c, eval) is one quoted word there,
#     and guard_unwrap reads it again from its own words. A quoted string that
#     another program runs or reads is one word too, and nothing reads it
#     again. Main refused some of these only because its plain split cut the
#     string at a `;`, `|` or parenthesis and left a reader beside a secret;
#     they are allowed now, an accepted and ticketed gap: a read after
#     the first command of an ssh, su -c or watch body (`watch 'cat .env'`
#     always was allowed, `watch 'date; cat .env'` was refused), a body piped
#     or fed by a here-string to a shell (`echo 'id; cat .env' | bash`,
#     `bash <<< '...'`), `node -e` and `python3 -c` scripts that shell out,
#     and awk `system()` and `getline` (`getline < file` reads the file), a
#     body held in a variable and run by eval (`C='echo a; cat .env'; eval
#     "$C"`), and a body run by a shell the unwrap does not know (`fish -c`,
#     `rbash -c`, `csh -c`, `tcsh -c`; `bash -c` is refused). The
#     tracing check reads a quoted multi-word argument as data unless a
#     shell word (set, shopt, eval, bash, SHELLOPTS, ...) shares its text
#     (g4_text_traces): a Jira JQL or a chat reply that names the option or
#     holds a `{` no longer reads as tracing turned on.
#   * A QUOTED value to some OTHER tool-specific file-reading long option at
#     position zero — i.e. as the reader's ONLY argument with nothing before
#     it, which no real invocation of such a flag looks like (a file-reading
#     flag always takes a value, so it is never the last/only token) — is
#     structurally unreachable; jq/yq's filter-vs-path ambiguity is a
#     separate, deliberately unfixed gap for the same "unbounded per-tool
#     enumeration" reason above.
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

# bash builtin `read` instead of `$(cat)` drops one spawn, and
# every field this hook might need (tool_name + the three per-tool payload
# fields) is pulled in ONE jq call via `<<<` (no printf fork) instead of up
# to two separate `printf | jq` pipelines.
#
# RETASK R2123A (independent review): the field separator is a raw SOH byte
# ($'\001', bash ANSI-C quoting — plain portable source text, not a literal
# control character sitting in this file), passed to jq as `--arg sep`
# rather than spelled as a unicode escape inside the jq program text itself
# (a literal escape sequence there kept getting silently decoded back into
# a raw embedded control byte by this editing pipeline — passing it as a
# runtime arg sidesteps that entirely).
# NOT `\n`: a newline INSIDE file_path/path (a path component containing a
# literal newline — POSIX-legal, if rare) truncated that field early at the
# split, so is_secret_path never saw the real basename. SOH keeps the split
# exact when a path contains a newline. `command` is still read out LAST
# (the tail past the third separator), so its own legitimate embedded
# "\n"s (a heredoc body) stay intact.
#
# NOTE: each fallback is `// ""` (an empty STRING), not `// empty` (a
# zero-output jq GENERATOR) — a `+`-concatenation is the cross product of
# every operand's output count, so ONE missing field spelled `// empty`
# collapses the WHOLE expression to zero outputs, silently emptying every
# other field too. Caught empirically while writing this: a
# Bash command has neither file_path nor path, so with `// empty` this
# hook's tool/cmd extraction went silently blank for every Bash/PowerShell
# call and the guard stopped firing entirely.
#
# RETASK R2123A (independent review): `|tostring` on every operand. Without
# it, a NON-STRING but present sibling field (e.g. Read with a numeric
# `"path":42` alongside its `file_path`) made jq's `+` a type error — a
# DIFFERENT failure than "field is null", not covered by `// ""` — and the
# `|| true` on the whole call swallowed it, blanking every field (tool
# included) and silently disabling the guard for that call. `tostring` is a
# no-op on an already-string value.
# RETASK R2123A (panel, codex-1): the SOH delimiter is a security hole, not
# just a Windows-CRLF/embedded-newline fix -- a model-influenced Read/Grep
# `file_path`/`path` LEGITIMATELY-TYPED-JSON string CAN contain a literal
# SOH byte (prompt-injected model output is explicitly in this fence's
# threat model), and that desyncs the split exactly like an embedded "\n"
# did: `"file_path":"/tmp/<SOH>/.env"` would parse as file_path="/tmp/" with
# ".env" shifted into `path`, and the real secret path never reaches
# is_secret_path. No real filename ever contains SOH, so rejecting it costs
# nothing legitimate. `command` is deliberately NOT checked: it is the LAST
# field (read out as "everything after the third separator", never split
# further), so an embedded SOH there cannot shift any OTHER field -- it just
# becomes part of $cmd's own text, same as any other stray byte a shell
# command can legally contain.
#
# The check runs INSIDE the jq call, before the fields are joined: any
# collision makes jq `error(...)`, which now (unlike the old bare `|| true`)
# is caught by `if ! result=$(...)` below and fails CLOSED -- the correct
# direction for a secrets fence, matching the "malformed JSON" case
# block-destructive-commands.sh/block-git-stash.sh already fail closed on.
input=""
IFS= read -r -d '' input 2>/dev/null || true
# RETASK R2123A (CodeRabbit App, PR #1912): empty/whitespace-only stdin must
# fail CLOSED -- this is a secrets FENCE (scripts/hooks/CLAUDE.md's
# fail-direction table). `jq <<<""` (or whitespace-only input) emits zero
# values with zero errors, so `if ! result=$(...)` below never fires and
# every field comes back empty -- the case statement then falls through to
# its `*) exit 0` default, a silent ALLOW. Same guard already applied to
# block-destructive-commands.sh/block-git-stash.sh: catch it here, before
# jq ever runs.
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

# _canon_parent DIR: sets _CP_OUT to guard_canon_path DIR, without the fork when
# the answer is DIR itself. A glob over thousands of directories (one name
# under each) hands the classifier thousands of distinct parents, and the
# one-entry parent cache below cannot help: each canonicalisation is a fork
# (1.8 ms here, 5.4 s over 3000 parents). Callers pass the parent of an existing
# file, so DIR is a directory; an absolute DIR with no empty, `.` or `..` part, no
# newline and no part that is a symlink is its own canonical path, so each prefix
# is tested with the `-L` builtin. Anything else (a relative DIR, an odd part, a
# newline, which the command substitution of the forked call strips, a symlinked
# part) takes the fork as before, and a DIR that cannot be canonicalised returns 1.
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
    _CP_OUT="$d"
}

# _fp_plain_file TOKEN: succeeds ONLY when TOKEN is provably not a secret, so the
# caller can skip the full classification; any doubt fails and the full path
# runs unchanged. A glob over thousands of files hands the classifier one
# absolute existing file per name, and the full path pays the 26-step ASCII
# lower-casing three times per name (about 0.28 ms; 10,000 names are
# several seconds on a slow runner). Proof, per name: an absolute token with no
# quote, backslash or trailing slash, naming a regular non-symlink file, whose
# basename holds none of the substrings any secret pattern needs (matched
# case-insensitively, a superset of the ASCII fold the full path applies), under
# a parent that holds none of the directory names the path patterns need and
# whose canonical path holds no config-audit or .himmel part. The parent check
# runs once per distinct parent per hook run, and _canon_parent forks only for a
# parent with a symlinked or odd part.
_fp_plain_file() {
    local t="$1" b d nc=0 hit=0
    case "$t" in
        /*) ;;
        *) return 1 ;;
    esac
    case "$t" in
        *[\'\"\\]*|*/) return 1 ;;
    esac
    [ -f "$t" ] && [ ! -L "$t" ] || return 1
    b="${t##*/}"; d="${t%/*}"; [ -n "$d" ] || d=/
    if [ "${_FP_DIR-}" != "$PWD|$d" ]; then
        _FP_DIR="$PWD|$d"; _FP_OK=0
        local c
        _canon_parent "$d" || return 1
        c="$_CP_OUT"; _FP_CANON="$c"
        if shopt -q nocasematch; then nc=1; fi
        shopt -s nocasematch
        case "$d" in *.ssh*|*config-audit*|*.himmel*|*peer-bridge*|*gcloud*|*legacy_credentials*|*api-credit*) hit=1 ;; esac
        case "$c" in *config-audit*|*.himmel*|*peer-bridge*|*gcloud*|*legacy_credentials*|*api-credit*) hit=1 ;; esac
        [ "$nc" = 1 ] || shopt -u nocasematch
        [ "$hit" = 1 ] || _FP_OK=1
        hit=0; nc=0
    fi
    [ "$_FP_OK" = 1 ] || return 1
    if shopt -q nocasematch; then nc=1; fi
    shopt -s nocasematch
    case "$b" in
        *.env*|*id_rsa*|*id_ed25519*|*credentials*|*secrets*|*.pem*|*.key*|*.p12*|*.pfx*) hit=1 ;;
        *.netrc*|*_netrc*|*.npmrc*|*.pgpass*|*.pypirc*|*terraform.tfstate*) hit=1 ;;
        *.ssh*|*.aws*|*.kube*|*.gnupg*|*config*|*hosts.yml*|*environ*) hit=1 ;;
        *auth.json*|*oauth*|*token*|*adc.json*) hit=1 ;;
    esac
    local g
    for g in ${HARNESS_TOKEN_GLOBS[@]+"${HARNESS_TOKEN_GLOBS[@]}"}; do
        # shellcheck disable=SC2254 # a descriptor token path is a glob
        case "$t" in $g) hit=1 ;; esac
        # shellcheck disable=SC2254
        case "$_FP_CANON/$b" in $g) hit=1 ;; esac
    done
    [ "$nc" = 1 ] || shopt -u nocasematch
    [ "$hit" = 0 ]
}

# is_secret_path: this hook's name for the shared is_secret_basename predicate
# (scripts/guardrails/lib.sh — pattern list + case-fold rationale
# live there; also shared with block-edit-on-main.sh). Kept as a thin wrapper
# so the many call sites below don't need to change name.
is_secret_path() {
    _fp_plain_file "$1" && return 1
    is_secret_basename "$@" && return 0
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

cloud_cred_path() {
    case "$1" in
        */.config/gcloud|*/.config/gcloud/*) return 0 ;;
        */legacy_credentials|*/legacy_credentials/*) return 0 ;;
        */api-credit*/key-*.env) return 0 ;;
        */.himmel/state/api-credit|*/.himmel/state/api-credit-openai|*/.himmel/state/api-credit-gemini) return 0 ;;
    esac
    return 1
}

# g4_secret_path PATH_OR_TOKEN: the secret files the shared
# basename predicate does not know, kept HERE so block-edit-on-main.sh (which
# shares that predicate) is unaffected. Credential dotfiles by basename, a few
# well-known paths (`.aws/credentials`, `.kube/config`, `gh/hosts.yml`,
# `/proc/*/environ`), the credential directories themselves (`tar c ~/.ssh`)
# and everything under `.ssh/` except public keys, known_hosts and config.
g4_secret_path() {
    local p="${1//[\'\"]/}" b
    case "$p" in /*) ;; *) p="/$p" ;; esac
    while :; do
        case "$p" in */?*/) p="${p%/}" ;; *) break ;; esac
    done
    b="${p##*/}"; b="${b##*\\}"
    _tolower_ascii "$b"; b="$_TOLOWER_OUT"
    _tolower_ascii "$p"; p="$_TOLOWER_OUT"   # `.AWS/credentials` is the same file on a case-folding volume
    login_token_path "$p" && return 0
    cloud_cred_path "$p" && return 0
    case "$b" in
        .netrc|_netrc|.npmrc|.pgpass|.pypirc|.git-credentials|.credentials.json) return 0 ;;
        terraform.tfstate|terraform.tfstate.backup|.ssh|.aws|.kube|.gnupg)       return 0 ;;
    esac
    case "$p" in
        */.aws/credentials|*/.aws/config|*/.kube/config|*/.docker/config.json) return 0 ;;
        */gh/hosts.yml|/proc/*/environ)                                         return 0 ;;
        */.ssh/*)
            case "$b" in *.pub|known_hosts|known_hosts.old|config|authorized_keys) return 1 ;; esac
            return 0 ;;
        */config-audit|*/config-audit/backups|*/config-audit/backups/*) return 0 ;;
        */.himmel/secrets|*/.himmel/secrets/*)                          return 0 ;;
        */.himmel/peer-bridge|*/.himmel/peer-bridge/*)                  return 0 ;;
        */.config/himmel/peer-bridge|*/.config/himmel/peer-bridge/*)    return 0 ;;
    esac
    # A config-audit backup holds a copy of the .env, so its tree is matched on the
    # canonical path too: a symlink to it, or through a linked directory, is the same file.
    # A link chain that does not resolve (a loop, or past the hop cap) is refused.
    local raw="${1//[\'\"]/}" c d
    case "$raw" in \~/*) raw="$HOME/${raw#\~/}" ;; esac
    if [ -e "$raw" ] || [ -L "$raw" ]; then
        # A glob over thousands of files hands this one parent
        # directory thousands of times, and each canonicalisation is a fork
        # (1.4 ms, 14 s over 10,000 names). For a regular file that is not a
        # symlink the canonical path is the parent's canonical path plus the
        # basename, so the parent is canonicalised once and reused while the
        # same parent string repeats. The same case patterns then run on the
        # same string; a parent that cannot be canonicalised still denies.
        # Every other shape (a symlink or a missing name) takes the
        # full canonicalisation as before.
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
        _tolower_ascii "$c"; login_token_path "$_TOLOWER_OUT" && return 0
        cloud_cred_path "$_TOLOWER_OUT" && return 0
    fi
    return 1
}

is_reader_cmd() {
    # ONLY commands that exfiltrate file contents to stdout (i.e. would
    # leak the secret into Claude's tool result). Interactive editors
    # (vim, nano, vi, nvim, emacs, view) and write-only ops (echo >,
    # tee, mv, cp) are NOT readers — they don't surface content to
    # Claude. sed/awk ARE readers by default (they print to stdout);
    # the in-place forms are carved out by is_inplace_cmd below.
    case "$1" in
        cat|bat|tac|head|tail|less|more|most)  return 0 ;;
        grep|egrep|fgrep|rg|ripgrep|ag)        return 0 ;;
        sed|awk|gawk|mawk|nawk)                return 0 ;;
        jq|yq)                                 return 0 ;;
        xxd|od|hexdump|strings|base64|file)    return 0 ;;
        # PowerShell readers (Bash matcher may still see these via pwsh -c).
        Get-Content|gc|Select-String|sls|type) return 0 ;;
    esac
    return 1
}

is_interp_cmd() {
    # Shell interpreters whose `-c '<body>'` body IS shell — so re-running the
    # matcher on the body is correct and FP-free. Deliberately
    # EXCLUDES node/python/etc.: their `-e`/`-c` bodies are NOT shell, and
    # scanning them is exactly what caused the false positives.
    case "$1" in
        bash|sh|zsh|dash|ksh|ash) return 0 ;;
    esac
    return 1
}

is_pattern_arg_cmd() {
    # Commands whose first non-flag ARGUMENT is a PATTERN/script the command
    # searches or transforms WITH, not a path it reads: a
    # `grep '.env' file.txt` searches file.txt FOR the literal text ".env" —
    # the pattern is data, and the env-glob arm of is_secret_basename must
    # not fire on it. Scoped to the ticket's named class only (grep-family +
    # sed/awk-family); jq/yq share the same filter-vs-path ambiguity but are
    # a separate, already-documented limitation (see header) and deliberately
    # NOT touched here — narrowing further than the ticket asks risks a
    # false negative this fence cannot afford (fail-closed is non-negotiable).
    case "$1" in
        grep|egrep|fgrep|rg|ripgrep|ag) return 0 ;;
        sed|awk|gawk|mawk|nawk)         return 0 ;;
    esac
    return 1
}

# rs_clause_word K: RS_CW is word K of guard_unwrap's tokenizer as scan_clause reads
# a clause word: bare when no byte of it was quoted, else the whole word in single
# quotes (the quotes the pattern exemption looks for), a newline turned to a space.
# An assignment keeps its name outside the quotes, so `A='x y' cat f` still starts
# with an assignment.
rs_clause_word() {
    # shellcheck disable=SC1003 # a lone backslash, not an escaped quote
    local w=${ST_W[$1]} pre='' sq="'" bs='\'
    RS_CW=$w
    if [ "${ST_Q[$1]}" != 1 ]; then return 0; fi
    if [ "${ST_A[$1]:-0}" = 1 ]; then pre=${w%%=*}=; w=${w#*=}; fi
    w=${w//$'\n'/ }
    RS_CW=$pre"'${w//$sq/$sq$bs$sq$sq}'"
}

# rs_segment_clauses: RS_SEG_CLAUSES is the clause list, one clause per segment of
# the command guard_unwrap's tokenizer read, so a separator inside a quoted word
# stays in that word and a real one cuts: `grep -nE '\.env|x' f` is one clause,
# `echo 'grep '; cat .env; echo 'b'` is three. A redirect keeps its operator spaced
# out and its target after the words, as the plain split gives them. Returns 1, and
# the caller keeps the plain split on ; | & ( ) ` and newline, when the words are
# not the whole command: the tokenizer did not read it; it holds a heredoc, whose
# body is text the words leave out; it holds a comment, which the tokenizer ends the
# words at but bash does not after a closing substitution (`echo $(true)#; cat .env`
# runs the cat); or it read a rewrite of the command (guard_unwrap replaces a `${...}`
# it does not model), whose words leave out what that expansion held
# (`echo ${V:-$(cat ~/.ssh/id_ecdsa)}`). The plain split over-denies a real comment
# and a quoted separator in such a command, as it did before this function. A nested
# shell body (bash -c, eval) is one word here, and guard_unwrap reads it again from
# its own words. A segment the tokenizer ends at a substitution opener ($( or the
# opening backtick) is the command up to that substitution; the clause carries the
# opener as its last word, so rs_pattern_from_option sees that the command goes on
# with an expansion.
rs_segment_clauses() {
    local s k op line out='' nl=$'\n' bt=0
    local -a idx
    [ "${GU_TOKENIZED:-0}" = 1 ] || return 1
    [ "${ST_HEREDOC:-0}" = 0 ] || return 1
    [ "${ST_COMMENT:-0}" = 0 ] || return 1
    [ "${GU_FLATTENED:-0}" = 0 ] || return 1
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        line=''
        read -r -a idx <<<"${GU_SW[s]:-}"
        for k in "${idx[@]+"${idx[@]}"}"; do
            rs_clause_word "$k"
            line=$line${line:+ }$RS_CW
        done
        for k in ${GU_SR[s]:-}; do
            op=${ST_RO[k]}
            op=${op//</ < }
            op=${op//>/ > }
            rs_clause_word "$k"
            line=$line${line:+ }$op$RS_CW
        done
        # shellcheck disable=SC2016 # literal $( and ` bytes
        case "${ST_SEP[s]:-}" in
            '$('|'<('|'>(') line=$line${line:+ }'$(' ;;
            '`') if [ "$bt" = 0 ]; then line=$line${line:+ }'`'; bt=1; else bt=0; fi ;;
        esac
        out=$out$line$nl
        s=$((s + 1))
    done
    RS_SEG_CLAUSES=${out%"$nl"}
}

is_quoted_pattern_tok() {
    # True iff the token is wrapped in a matching pair of quote chars — i.e.
    # it was written as a QUOTED shell argument (`'.env'`, `".env"`), which
    # is exactly the shape the exemption rule asks for ("a token inside a QUOTED
    # argument... is data, not a read target"). Quoting is only HALF the
    # exemption rule — the call sites also require the token be at a
    # specific POSITION (immediately after the bare command, or after
    # -e/--regexp) before this predicate is even consulted; see the header
    # "Known limitations" section for why position matters too.
    case "$1" in
        \'*\') return 0 ;;
        \"*\") return 0 ;;
    esac
    return 1
}

# rs_pattern_from_option: 0 when a token after the current one in scan_clause's
# clause supplies the pattern, script or program by an option (-e, -f, -eVAL, a
# cluster holding either, --regexp, --file, sed's --expression, awk's --source),
# or may supply it: a token that holds an expansion (`$O`, `"$O"`, `$(...)`, a
# backtick body) can expand to such an option, so its text proves nothing.
# The first operand is then a file, not the pattern: GNU grep permutes its
# arguments, so `grep -n '.env' -e TOKEN` reads .env, and so does
# `grep -n '.env' $O TOKEN` with O=-e. Reads scan_clause's toks and ti. A later
# cluster is counted whole, and so is anything after `--` and a `$` inside single
# quotes; all only deny more.
rs_pattern_from_option() {
    local i=$ti t
    while [ "$i" -lt "${#toks[@]}" ]; do
        t=${toks[i]//[\'\"\\]/}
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

is_inplace_token() {
    # True for tokens that indicate sed/awk are operating in-place
    # (rewriting the file without piping content to stdout). Covers:
    #   sed -i        (GNU)
    #   sed -i ''     (BSD — '' is its own token, shell strips quotes
    #                  so we just match the bare `-i`)
    #   sed -i.bak    (BSD — backup-suffix glued to the flag)
    #   sed --in-place
    #   awk -i inplace (gawk extension; `inplace` is its own token)
    #   awk --in-place
    case "$1" in
        -i|--in-place|inplace) return 0 ;;
        -i.*)                  return 0 ;;
    esac
    return 1
}

# rs_tokens CLAUSE: word-split CLAUSE into RS_TOKS. An unquoted word still
# globs against the hook's cwd as a bare `for tok in $clause` did. The
# exception is a word that starts INSIDE a quoted span
# opened by an earlier word, such as the `.*` in `grep -v '^[0-9]*<TAB>.*  ' f.tsv`.
# That word is pattern data and stays literal. Globbed, `.*` expands to `.env`
# in a checkout that has one, and the hook used to deny the grep. The quote
# tracker only decides whether a word globs. It never hides a literal secret
# name. Tracking stops at the first ANSI-C `$'`, whose escapes it does not
# model, so every later word globs as before.
# a glob only matters to this fence when something in the clause
# reads (a reader, an interpreter, xargs, a `<` redirect) or when the command
# word itself is a glob. `echo */*/* …` reads nothing, so it is not expanded:
# expanding it cost seconds in a large tree and timed the hook out.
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

# after `cd`/`pushd`/`env -C` the shell expands a glob in the
# NEW directory, so expanding it here proves nothing. rs_shift_glob_secret is
# 0 when a reader segment (or a `<` redirect) carries an unquoted glob whose
# last path component could match a secret name. Reads the guard-unwrap
# tokens (GU_*, ST_*); with none, any glob beside a reader word counts.
RS_SECRET_PROBES='.env .env.local .envrc id_rsa id_ed25519 credentials.json secrets.yaml secrets.yml x.pem x.key x.p12 x.pfx adc.json application_default_credentials.json credentials.db access_tokens.db'
rs_glob_could_be_secret() {
    local p=${1##*/} n
    case "$p" in *'{'*) return 0 ;; esac
    for n in $RS_SECRET_PROBES key-{a..z}.env key-{A..Z}.env; do
        case "$n" in .*) case "$p" in .*) ;; *) continue ;; esac ;; esac
        # shellcheck disable=SC2053 # $p is the glob pattern on purpose
        if [[ $n == $p ]]; then return 0; fi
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
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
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
        k=0
        while [ "$k" -lt "$ST_N" ]; do
            if [ "${ST_S[k]}" = "$s" ] && [ "${ST_G[k]}" = 1 ] \
                && { { [ "$reader" = 1 ] && [ "$k" -gt "$from" ]; } || [ "${ST_RO[k]}" = '<' ]; } \
                && rs_glob_could_be_secret "${ST_W[k]}"; then
                eval "$nc"
                return 0
            fi
            k=$((k + 1))
        done
        s=$((s + 1))
    done
    eval "$nc"
    return 1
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
if $mode == "same" then (.[0] | rs_norm) == (.[1] | rs_norm)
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
    pos=$(bash_ast_positions "$src" 2>/dev/null) # swallow-ok: the rc is read next and every nonzero keeps the deny
    case $? in
        0) ;;
        2) RS_AST_WHY='shfmt not on PATH (install it; a station install goes to a test VM first)'; return 1 ;;
        *) RS_AST_WHY='the model could not read the command'; return 1 ;;
    esac
    RS_AST_WHY=$(printf '%s' "$pos" | jq -r --arg mode "$2" '
        [.[] | (select($mode == "top" and .body != null) | "a nested shell body in a command that changes the cwd"),
               (select($mode == "top") | .argv[] | select(.t == "lit") | .v | sub(".*/"; "")
                | select(test("^(bash|sh|zsh|dash|ksh|mksh|ash|yash|posh)([.].*)?$") or IN("eval", "env"))
                | "the word " + . + " in a command that changes the cwd, which can start a body this model does not read"),
               (.opaque // empty),
               (.argv[], (.redirs[] | .w // empty) | select(.t != "lit") | "the expansion " + .raw),
               ((.argv[], (.redirs[] | .w // empty)) | select(.t == "lit" and .g)
                | select((.raw | test("^[A-Za-z0-9._/*?+@%,:-]+$") | not) or (.raw | contains("**")))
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
    # bash searches an inherited CDPATH before ./sub, so the cd this proof
    # resolves can land elsewhere than the shell that runs the command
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
        # Jump from one quote or backslash to the next rather than walking
        # every character, so a long plain word costs one match (the linear
        # fold rows in the suite pin this).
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
            RS_TOKS+=("$raw")
            RS_TQ+=("$tqv")
        else
            # a word whose LAST char opens a quote it never
            # closes is the tail of a `-c` body the clause split cut off
            # (`bash -c 'echo; cat .e*'` leaves `.e*'`). That quote is the
            # body's closing one, so glob the word without it. A word that is
            # ONLY the quote char is a body's OPENING quote cut off by leading
            # whitespace (`bash -c ' cat .env'`): keep it, or the token vanishes
            # and scan_clause takes `cat` as a one-word unquoted body.
            if [ "$off" = 0 ] && [ -n "$q" ] && [ "${#raw}" -gt 1 ] \
                && [ "${raw: -1}" = "$q" ]; then
                raw=${raw%?}
            fi
            set +f
            # shellcheck disable=SC2206 # the glob is the point
            g=($raw)
            set -f
            RS_TOKS+=("${g[@]}")
            for c in "${g[@]}"; do RS_TQ+=(''); done
        fi
    done
    set +f
}

rs_jq_from_file_after() {
    local j=$ti t
    while [ "$j" -lt "${#toks[@]}" ] && [ "${tqs[j]:-}" = "'" ]; do j=$((j + 1)); done
    while [ "$j" -lt "${#toks[@]}" ]; do
        t=${toks[j]//[\'\"\\]/}
        case "$t" in
            *'$'* | *'`'* | *[*?[]* | *'{'* | --from-file*) return 0 ;;
            --*) ;;
            -*f*) return 0 ;;
        esac
        j=$((j + 1))
    done
    return 1
}

glued_opt_secret() {
    # True iff the token is a GLUED option whose VALUE half is a
    # secret path: `--opt=<value>` / `-f<value>` (bundled `-rf<value>` too) /
    # PowerShell's `-Param:<value>`. The tokenizer only ever fed WHOLE tokens
    # to is_secret_path, so `grep --file=.env` and `grep -f.env` — both of
    # which make grep genuinely OPEN and read that file as its pattern source
    # — matched no secret glob and were ALLOWED (a false NEGATIVE in a
    # secrets fence). A leading quote left by the quote-naive splitter is
    # stripped first; is_secret_path strips the trailing one itself.
    local v="${1#\"}"; v="${v#\'}"
    case "$v" in
        -*=*)  v="${v#*=}" ;;   # --file=<value>, and any other long opt: split at the FIRST '='
        -*:*)  v="${v#*:}" ;;   # PowerShell -Path:<value>
        --*)   return 1 ;;      # a bare long flag has no glued value (the state machine owns it)
        -*f?*) v="${v#*f}" ;;   # -f<value>, and bundles like -rf<value>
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
    # the quoted-pattern exemption is POSITIONAL (see "Known
    # limitations" in the header) — a flag before an implicit pattern falls
    # back to blocking, so a perfectly innocent `grep -rn '<pat>' dir/` still
    # denies whenever <pat> happens to look like a secret name. That false
    # positive is the ACCEPTED half of a fail-closed tradeoff, but the agent
    # that trips it has no way to know the shape it should have used. Naming
    # the two shapes that DO pass turns a lost cycle into a lost message —
    # the ticket's own sanctioned remedy for the cases we keep blocking.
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

glued_hint() {  # $1 = the glued token that tripped the scan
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

pattern_hint_applies() {  # $1 = the raw command string
    # Only when the command names a pattern-family reader AND some token in it
    # is a QUOTED secret-looking name — i.e. the denial could plausibly BE the
    # positional-pattern false positive the hint describes. Both halves are
    # load-bearing: without the family check the hint is noise on `cat .env`;
    # without the quoted-secret check it also fires on `grep 'x' < .env`, a
    # genuine redirect read where moving the pattern cannot possibly help, and
    # a hint that points at the wrong recovery costs the same cycle it exists
    # to save.
    # Subshell + `set -f`: the word-split below is intentional, but globbing
    # is not — an unquoted `*` in the command must not expand to filenames.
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

wrapper_flag_takes_value() {  # $1 = wrapper, $2 = its (dequoted) flag token
    # the wrapper flags whose VALUE is the next, separate token
    # (`nice -n 5`, `sudo -u user`, `timeout -s KILL 5`). The command hunt
    # skips that value so it cannot pose as the command. A glued value
    # (`-n5`, `--signal=KILL`) is one flag token and needs no entry here.
    # `env -S` is deliberately absent: its quoted operand (`env -S 'cat .env'`)
    # must become the command word, so the hunt classifies it.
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

# g4_envish_name NAME: does a variable NAME look like a credential?
g4_envish_name() {
    case "$1" in
        *[[:lower:]]*) ;;
        PAT|PAT_*|*_PAT_*) return 0 ;;
    esac
    _tolower_ascii "$1"
    case "$_TOLOWER_OUT" in
        *token*|*secret*|*passw*|*apikey*|*api_key*|*credential*|*private*) return 0 ;;
        key|*_key|*_key_*|*_pat|auth|*_auth)                                return 0 ;;
        # Word-bounded, so COMPASS and BYPASS are not names.
        pass|pass_*|*_pass|*_pass_*)                                        return 0 ;;
    esac
    return 1
}

# g4_secret_tok TOKEN: a secret path, also seen through the shapes an upload
# tool glues onto it: `@file`, `-d@file`, `f=@file`, `--post-file=file`,
# `user@host:file`.
g4_secret_tok() {
    local v="${1//[\'\"\\]/}"
    is_secret_path "$v" && return 0
    case "$v" in *@*) v="${v#*@}" ;; esac
    case "$v" in *=*) v="${v#*=}" ;; esac
    v="${v##*:}"
    v="${v##*!}"    # 7z `-i!.env`
    v="${v##* }"    # rsync filter rule `+ .env`
    [ -n "$v" ] && is_secret_path "$v"
}

# g4_glob_secret WORD [GLOBFLAG]: a word with an UNQUOTED glob
# char that expands, against cwd, to a secret file (`tar czf o.tgz .en*`,
# `curl -d @.en* url`). g4_scan runs with globbing off, so the expansion is
# done here. WORD is dequoted, so GLOBFLAG (the tokenizer's ST_G) says whether
# the glob char was quoted; a quoted `'.en*'` stays literal. Without a flag
# (the raw fallback split keeps its quotes) a quote char in WORD does the job.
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
        if is_secret_path "$m"; then set -f; return 0; fi
    done
    set -f
    return 1
}

# g4_herestr_cred WORD: a here-string body that names a credential variable.
g4_herestr_cred() {
    local rest="${1//[\'\"\\]/}" re='\$\{?([A-Za-z_][A-Za-z0-9_]*)'
    while [[ $rest =~ $re ]]; do
        if g4_envish_name "${BASH_REMATCH[1]}"; then return 0; fi
        rest="${rest#*"${BASH_REMATCH[0]}"}"
    done
    return 1
}

# g4_clause CLAUSE: exfil and env-dump verbs in ONE clause. Sets
# `block` and `g4_note`. Redirects and their targets are dropped first, so
# `env > out.txt` is still a bare `env`. Words are matched on a dequoted copy.
#   * upload / archive tools (curl wget nc tar zip ...): a secret anywhere
#   * cp scp rsync: a secret as any argument but the LAST (the source), so
#     `cp .env.example .env` stays green
#   * bare env / printenv / set / declare -p / export -p, a credential-named
#     printenv or `declare -p` operand, `echo $X_TOKEN`, `gh auth token`
#
# The clause comes from guard_unwrap's quote-aware segments (g4_segments) when
# the command tokenized, so a quoted `env` in a commit message is one word of an
# argument, not a clause. g4_clause (the raw whitespace split) is only the
# fallback for a command the tokenizer would not read.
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
    # here-string targets (`<<< "$TOKEN"`) are redirect targets, so
    # guard_unwrap's segment words leave them out; collect the live-`$` ones.
    # A command that defines a function or alias (or evals or sources text
    # that may) can give a reader's name to code, so no reader's operands are
    # data (g4shadow). The same word as a reader's own operand defines nothing.
    # `name()` tokenizes as a segment ending `(` then an empty one ending `)`,
    # whatever body follows.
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
            # Here-string bodies travel in their OWN array: ST_W is dequoted,
            # so a user word `'<<<'` in the word stream could fake one.
            k=0; n=${#hs[@]}
            while [ "$k" -lt "$n" ]; do
                if [ "${ST_S[hs[k]]}" = "$s" ]; then g4hs[${#g4hs[@]}]="${ST_W[hs[k]]}"; fi
                k=$((k + 1))
            done
            g4_scan
        fi
        s=$((s + 1))
    done
}

# g4_scan: scan the words in g4w (set by the caller) for ONE clause.
# The replacement named when the systemd manager's environment is read.
# status lists the keyring's item names (names only) when the keyring is unlocked.
G4_SD_HINT='Check one setting with: printenv NAME (a non-credential name, e.g. printenv DISPLAY); list the secret names the keyring holds with: himmel-secrets status (names only, no values)'

# g4_text_traces TEXT: does one quoted multi-word argument turn tracing on? It
# must name the option (a brace may split it, `x{,}trace`) AND hold a word that
# can consume it: set/shopt/setopt/unsetopt/eval/trap, a shell, SHELLOPTS,
# BASHOPTS or BASH_XTRACEFD. `text ~ "xtrace"` in a JQL string holds none.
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
    local last_secret=0 tdir=0 skip_out=0 skipv=0 a1="" a2="" showtok=0 rest name
    local herecred=0 zc=0 zsec=0 xt=0 xo=0 xend=0 dsc=0 msgv=0 xskip=0 gmsg=0 gcode=${g4shadow:-0} gsub=0 gskip=0 rdr=0
    local gsc="" kflag=0 fv=0 bx=0 sd1=0 sdenv=0 scprop=0 scpv=0 scenv=0 scv="" gfv=0 gfa=0 gfx="" gfo="" gfp=""
    local re='\$\{?([A-Za-z_][A-Za-z0-9_]*)'
    set -f
    local nw i nx
    nw=${#g4w[@]}
    for ((i = 0; i < nw; i++)); do
        w="${g4w[i]}"
        d="${w//[\'\"\\]/}"
        # any word naming the xtrace option, in any
        # command (`shopt -os xtrace`, `setopt XTRACE`, `set -o xtrace`); zsh
        # ignores case and underscores in option names.
        # Not in a data position: an operand of the repo's
        # queue-lock / append-results scripts (a doc name carries the word), or
        # the value of a git/gh message flag. `-m`-style flags are marked here,
        # for the NEXT word.
        # Nor any operand of a reader that runs no program (grep, cat, ls, an
        # inert sed, ...): its pattern or file name is data, not a shell option.
        xskip=$((dsc | rdr))
        bx=$fv; fv=0
        if [ "$msgv" = 1 ]; then msgv=0; xskip=1; fi
        # git/gh message flags are data only for the positional subcommand (the
        # first non-option word, past the values of -C/--git-dir/--work-tree/
        # --namespace) and only when no config override could define an alias
        # that runs the flag's value as code (-c, --config-env, GIT_CONFIG_*).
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
        # `gh api -F k=@path` uploads the file at path: gh splits the field at
        # its first `=`. A short-option group (`-iF`) reaches F past boolean
        # letters; gh's f, H, X, p, q and t take a value, so F after one is data.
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
            # A quoted multi-word argument (a JQL string, a chat reply) names the
            # option as data; it turns tracing on only with a shell word beside it.
            if g4_text_traces "$d"; then xt=1; fi ;;
        *)
        case "${d//_/}" in *[xX][tT][rR][aA][cC][eE]*) xt=1 ;; esac
        # brace expansion splits the word (`shopt -os x{,}trace`), so a
        # word with an unquoted `{` matches xtrace as an in-order subsequence.
        # Only the value of a `gh api` field flag (`-f query=mutation{...}`) is
        # exempt: gh takes it as data, never as shell code.
        if [ "$bx" = 0 ]; then
        case "$w" in *'{'*) case "${d//_/}" in *[xX]*[tT]*[rR]*[aA]*[cC]*[eE]*) xt=1 ;; esac ;; esac
        fi ;;
        esac
        fi
        # Redirect and fd skips run on the RAW split only. Tokenized, a real
        # redirect is already out of the words (GU_SR), so a `>` word there is
        # a user-quoted argument (`'>'`, `\>`, `$'>'`) and must not hide the next.
        if [ "${g4raw:-0}" = 1 ]; then
            case "$d" in '<'|'>') redir=1; continue ;; esac
            if [ "$redir" = 1 ]; then redir=0; continue; fi
            if [ -n "$d" ] && [ -z "${d//[0-9]/}" ]; then   # an fd number only when a redirect follows (`2>/dev/null`)
                nx="${g4w[i+1]:-}"; nx="${nx//[\'\"\\]/}"
                case "$nx" in '<'|'>') continue ;; esac
            fi
        fi
        if [ -z "$cmd" ]; then
            if [ "$wrap_val" = 1 ]; then wrap_val=0; continue; fi
            case "$d" in
                # an inherited trace switch (SHELLOPTS=xtrace,
                # BASH_XTRACEFD) makes the next shell print its environment.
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
            # Tokenized only: a raw clause can hold a pipe into a shell.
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
        # An option's VALUE is never a source or an upload: `scp -i KEY`,
        # `rsync -e 'ssh -i KEY'`, `tar --exclude=.env`, `zip -x .env`.
        if [ "$skipv" = 1 ]; then skipv=0; continue; fi
        case "$cmd:$d" in
            scp:-[iFoPclSJ]|rsync:-e|rsync:--rsh|rsync:--exclude|rsync:--exclude-from|rsync:--include-from|rsync:--files-from| \
            tar:--exclude|tar:--exclude-from|tar:-X|zip:-x|7z:-x|7za:-x)
                nflags=$((nflags + 1)); skipv=1; continue ;;
            rsync:--rsh=*|rsync:--exclude=*|tar:--exclude=*|tar:--exclude-from=*|7z:-x*|7za:-x*)
                nflags=$((nflags + 1)); continue ;;
        esac
        # a here-string credential handed to an upload tool.
        case "$d" in
            -*) nflags=$((nflags + 1)) ;;
            *)  nargs=$((nargs + 1)); [ -n "$a1" ] && a2="${a2:-$d}"; a1="${a1:-$d}" ;;
        esac
        # setopt/unsetopt take option names AND flags in any order
        # (`setopt extendedglob -x`): scan every word, not only the first.
        case "$cmd:$d" in
            setopt:-*x*|unsetopt:-*x*|unsetopt:+*x*) case "$d" in --*) ;; *) xt=1 ;; esac ;;
        esac
        # `bash <data script> ...`: the first operand, with no trace
        # flag before it, names the script whose operands are data.
        if [ "$nargs" = 1 ] && [ "$nflags" = 0 ] && [ "$xt" = 0 ] && [ "$d" = "$a1" ]; then
            case "$d" in *[[:space:]\;]*) ;; *)
            case "$cmd:$d" in
                bash:scripts/handover/queue-lock.sh|bash:*/scripts/handover/queue-lock.sh| \
                bash:scripts/handover/chief-kit/append-results.sh|bash:*/scripts/handover/chief-kit/append-results.sh) dsc=1 ;;
            esac ;; esac
        fi
        case "$cmd" in
            # `bash -x`, `-xe`, `-o xtrace`, `set -x`. Only the
            # flags before the first operand count (`bash s.sh -x` is the
            # script's own flag); `-O`/`--rcfile` values are skipped.
            bash|sh|zsh|dash|ksh|ash|mksh|rbash|yash|posh|set|setopt|unsetopt)
                if [ "$xo" != 0 ]; then
                    # The `-o` value is not an operand (`bash -o errexit -x s.sh`);
                    # zsh matches option names case- and underscore-insensitively.
                    # (`+o NAME` only consumes the value: `set +o xtrace` is off.)
                    nargs=$((nargs - 1))
                    if [ "$xo" = 1 ]; then
                        case "$d" in [xX]*[tT]*[rR]*[aA]*[cC]*[eE]) xt=1 ;; esac
                    fi
                    xo=0
                elif [ "$xend" = 0 ] && [ "$nargs" = 1 ]; then
                    # A `+e` / `+o X` / `+O X` flag was just counted as the
                    # first operand: count it as a flag (bare `set` dumps the
                    # environment, `set +x` does not) and keep scanning for -x.
                    case "$d" in
                        +O) nargs=0; nflags=$((nflags + 1)); skipv=1 ;;
                        +o) nargs=0; nflags=$((nflags + 1)); xo=2 ;;
                        +*x*) if [ "$cmd" = unsetopt ]; then xt=1; fi; nargs=0; nflags=$((nflags + 1)) ;;
                        +*) nargs=0; nflags=$((nflags + 1)) ;;
                    esac
                elif [ "$xend" = 0 ] && [ "$nargs" = 0 ]; then
                    case "$d" in
                        --) xend=1 ;;     # `set -- -x`: the rest are positionals
                        --rcfile|--init-file|-O) skipv=1 ;;
                        --[xX]*[tT]*[rR]*[aA]*[cC]*[eE]) xt=1 ;;   # zsh --xtrace
                        --*) ;;
                        -*x*) xt=1 ;;
                        -*o) xo=1 ;;
                    esac
                fi ;;
            printenv)
                case "$d" in -*) ;; *) if g4_envish_name "$d"; then hit=1; note="printenv of a credential variable"; fi ;; esac ;;
            declare|typeset|export|readonly)
                case "$d" in
                    -*[fF]*) ;;     # function mode, not variables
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
            # Secret stores: a lookup prints the secret into the transcript.
            git)
                # `git show REV:.env` / `git cat-file -p REV:.env` print a
                # committed secret file.
                case "$gsc:$d" in
                    show:-*|cat-file:-*) ;;
                    show:*:*|cat-file:*:*) if g4_secret_tok "$d"; then hit=1; note="git $gsc of a committed secret file"; fi ;;
                esac ;;
            security) case "$d" in --*) ;; -*[wg]*) kflag=1 ;; esac ;;
            kwallet-query) case "$d" in -r|--read-password) hit=1; note="kwallet-query -r prints a wallet secret" ;; esac ;;
            busctl|gdbus|dbus-send)
                case "$d" in
                    *GetSecret*) hit=1; note="$cmd GetSecret prints a keyring secret" ;;
                    # judged after the loop: the systemd Manager named, and its Environment read
                    org.freedesktop.systemd1*|--dest=org.freedesktop.systemd1*) sd1=1 ;;
                    Environment|string:Environment|GetAll|*.GetAll|introspect) sdenv=1 ;;
                esac ;;
            gcloud)
                case "$d" in
                    print-access-token|print-identity-token|config-helper) hit=1; note="gcloud $d prints a credential" ;;
                esac ;;
            systemctl)
                # -p / --property takes a property list; show-environment is itself a dump.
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
                    # cp -t DIR / --target-directory=DIR: the destination is the
                    # option's value, so the last operand is a source too.
                    --target-directory|--target-directory=*) if [ "$cmd" = cp ]; then tdir=1; fi ;;
                    # a glued `--include=.env` selects a secret too.
                    --*=*) if g4_secret_tok "$d"; then last_secret=1; fi ;;
                    --*) ;;
                    -*t*) if [ "$cmd" = cp ]; then tdir=1; fi ;;
                    -*) ;;
                    *)  if [ "$last_secret" = 1 ]; then hit=1; note="$cmd of a secret file"; fi
                        last_secret=0
                        if g4_secret_tok "$d" || g4_glob_secret "$w" "${g4g[i]:-}"; then last_secret=1; fi ;;
                esac ;;
            zip)
                # gzip -c / xz --stdout of a secret copies it to stdout.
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
        # The resolver itself: get|put|import-env|export-env are denied below;
        # status, exec, same-value (exit code only) and names (names only) keep
        # values out of the transcript and pass. Run as a command or as
        # `bash <path>/himmel-secrets VERB`.
        himmel-secrets)
            case "$a1" in get|put|import-env|export-env) hit=1; note="himmel-secrets $a1 handles a secret value" ;; esac ;;
        bash|sh|zsh|dash|ksh)
            if [ "${a1##*/}" = himmel-secrets ]; then
                case "$a2" in get|put|import-env|export-env) hit=1; note="himmel-secrets $a2 handles a secret value" ;; esac
            fi ;;
    esac
    if [ "$xt" = 1 ]; then
        hit=1; note="shell tracing prints the inherited environment into the transcript (no env -i exemption)"
    fi
    if [ "$hit" = 1 ]; then block=1; g4_note="$note"; fi
    return 0
}

# interp_env_dump TEXT: does a python/node command print the
# WHOLE environment, or read /proc/*/environ? TEXT is the raw command, so a
# `-c`/`-e` body and a `python3 - <<'EOF'` heredoc body are both in it. Single
# named keys are removed first (`os.environ.get(`, `os.environ[`,
# `process.env.HOME`, `process.env[`); any `environ` / `process.env` left over is
# the whole mapping (`dict(os.environ)`, `JSON.stringify(process.env)`).
# Called only when a clause command is an interpreter (g4_interp), so a commit
# message naming os.environ is not a dump.
# Bun and Deno: `Bun.env` and `Deno.env.toObject()` are the whole mapping;
# `Bun.env.HOME`, `Bun.env[`, `Deno.env.get(` / `Deno.env.has(` are single keys.
# Python's bytes twin `os.environb` counts the same as `os.environ`.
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
    # Whole words only, so a script named check_environment.py is not a dump.
    if [[ $t =~ (^|[^A-Za-z0-9_])(environb?|process\.env|Bun\.env|Deno\.env)([^A-Za-z0-9_]|$) ]]; then return 0; fi
    return 1
}

# rs_interp_text CMD: the text interp_env_dump reads, in REPLY. A pipeline of
# plain readers (grep, cat, head, tail, wc, ls, cut, tr, nl, jq, an inert
# sed, git grep/log/show/diff with only literal words and no pager, exec or
# output option, long, abbreviated or in a short cluster) that writes no file is
# neither code an interpreter runs nor a file it can run later, so its words
# are left out (`git grep -n 'os.environ' | head; python3 -c ...`). CMD itself
# when the tokenizer did not read it, or it holds a heredoc, a substitution, a
# group, a subshell or a compound word, where a reader's output can still
# reach an interpreter.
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

# scan_clause CLAUSE DEPTH: scan ONE clause and set the global
# `block` (plus `glued_tok`, named in the denial) when it reads a secret. A
# shell interpreter's `-c` body is rejoined into its own command text and
# scanned by a recursive call, so the body gets every rule below for free:
# glob expansion against cwd under its OWN quote tracking (rs_tokens), wrappers,
# quoted command words, the pattern exemptions, glued
# options, `<` redirects, the in-place carve-out and a further nested `bash -c`.
# This replaced a mirrored `rec_*` state machine that saw the body
# only through the OUTER clause's tokens: there a body word such as `.e*'`
# starts inside the outer quote, so rs_tokens kept it literal and
# `bash -c 'cat .e*'` was allowed. A nest deeper than SCAN_MAX_DEPTH denies:
# a body this hook will not read counts as a read (fail closed). Every state
# variable is `local` so a recursive call cannot clobber its caller's scan.
SCAN_MAX_DEPTH=4
scan_clause() {
    local clause="$1" depth="$2"
    local cmdtok="" reader=0 secret_after=0 inplace=0 prev=""
    local pattern_cmd=0
    local grep_cmd=0        # cmdtok is grep/egrep/fgrep: boolean flags keep the pattern slot
    local at_pos0=0             # the NEXT token is the one right after cmdtok
    local expect_pattern_val=0  # the NEXT token is -e/--regexp's value (always data)
    local expect_file_val=0     # the NEXT token is -f/--file's value (always a real file)
    # command hunt: the last wrapper seen, whether the next token
    # is a wrapper flag's VALUE, and whether `timeout` still owes its DURATION.
    local wrap="" wrap_val=0 need_dur=0 xargs_file=0 jq_pre
    # interpreter `-c` body:
    local interp=0          # cmdtok resolved to a shell interpreter
    local found_c=0         # a -c / -*c flag has been seen
    local interp_val=0      # the NEXT token is an interpreter option's value (-o x)
    local body_state=0      # 0 = no body yet, 1 = collecting, 2 = closed
    local body="" bodyq=""  # the body's text, and its outer quote char (' or ")
    local tok dtok this_at_pos0 t ti=0 rest_lt=0 ipc ipdd=0
    local find_cmd=0 find_in=0 find_body="" fi_k
    local jq_prog=0 jq_skip=0
    local -a toks tqs find_bodies
    if [ "$depth" -gt "$SCAN_MAX_DEPTH" ]; then block=1; return 0; fi
    if [ "${GU_TOKENIZED:-0}" != 1 ]; then g4_clause "$clause"; fi
    rs_tokens "$clause"
    [ "${#RS_TOKS[@]}" -gt 0 ] || return 0
    toks=("${RS_TOKS[@]}")  # copy: a recursive call reassigns RS_TOKS
    tqs=("${RS_TQ[@]+"${RS_TQ[@]}"}")
    for tok in "${toks[@]}"; do
        # bash's default $IFS (space/tab/newline) does
        # NOT include CR (0x0D), so a CR glued onto this token —
        # trailing (`cat .env<CR>`, the tail of a Windows CRLF
        # one-liner) or embedded MID-token (`.en<CR>v`) — survives
        # this word-split attached to $tok, unchanged, and every
        # comparison below (is_reader_cmd/is_interp_cmd/
        # is_pattern_arg_cmd on cmdtok; is_secret_path/
        # glued_opt_secret/is_quoted_pattern_tok/is_inplace_token on
        # an argument; the -c body text, which is built
        # from this same $tok) then compares against
        # the WRONG string and MISSES — a false ALLOW in a secrets
        # fence. Strip every CR from $tok HERE, once, before ANY of
        # those comparisons run this iteration: one match-site strip
        # covers every call site below because they all read this
        # one variable. Deliberately scoped to $tok alone — $cmd,
        # $normalized and $clause are never touched, so a CR that is
        # legitimate DATA inside a heredoc body (its own $clause,
        # untouched by this loop; see the SOH-tail comment in the
        # header) is never mutated, and the raw command this hook
        # echoes back on denial stays byte-for-byte what was received
        # (test-crlf-boundary.sh's heredoc positive control pins
        # this). A blanket `tr -d '\r'` on $cmd/$normalized would
        # "fix" the same three bypass rows but corrupt exactly that
        # heredoc content — the WRONG fix, ruled out by design, not
        # by oversight.
        #
        # Stated behaviour for a token-INTERNAL CR: stripping ALL
        # CRs (not just a trailing one) means `.en<CR>v` normalises
        # to `.env` and is DENIED. Deliberate: no legitimate filename
        # argument the model would ever emit contains a literal CR,
        # so collapsing it to the clean name costs nothing real and
        # keeps this fence fail-closed. A CR that is its OWN token
        # (real whitespace on both sides, e.g. `cat <CR> .env`) is
        # the discriminator this strip must NOT change the verdict
        # of: `.env` there was already clean before this line ever
        # ran, so it denies before and after — proving this fix is
        # the narrow per-token strip the ticket asks for, not a
        # blanket strip that would happen to pass the same probe.
        tok="${tok//$'\r'/}"
        ti=$((ti + 1))
        # Redirect-from-secret: authoritative for `<`-redirects and
        # independent of command position (e.g. `done <.env`).
        if [ "$prev" = "<" ] && is_secret_path "$tok"; then
            block=1
        fi
        if [ -z "$cmdtok" ]; then
            # Still hunting the command token: skip leading redirect tokens,
            # env-assignments (VAR=val), reader-wrapping commands with their
            # flags, and shell keywords. Words are matched on a
            # dequoted copy: the shell strips the quotes, so
            # `'cat' .env` and `"bash" -c '...'` run cat and bash.
            dtok="${tok//[\'\"\\]/}"
            if [ "$wrap_val" = "1" ]; then
                wrap_val=0
                # `xargs -a FILE` reads FILE.
                if [ "$xargs_file" = 1 ] && is_secret_path "$dtok"; then block=1; fi
                xargs_file=0
                prev="$tok"; continue
            fi
            case "$tok" in
                "<"|">")                            prev="$tok"; continue ;;
                [A-Za-z_]*=*)                       prev="$tok"; continue ;;
            esac
            # After a wrapper: skip its flags and the separate value of a
            # value-taking flag (`nice -n 5`, `sudo -u u`), then timeout's one
            # DURATION operand (`timeout 5`). Flags are only skipped once a
            # wrapper was seen, so a bare `-x` command word is still classified.
            if [ -n "$wrap" ]; then
                case "$dtok" in
                    -*)
                        # `command -v/-V` looks a name up and
                        # runs nothing, so nothing after it is read.
                        if [ "$wrap" = command ]; then
                            case "$dtok" in --*) ;; -*[vV]*) return 0 ;; esac
                        fi
                        if wrapper_flag_takes_value "$wrap" "$dtok"; then wrap_val=1; fi
                        # xargs reads its -a/--arg-file operand,
                        # separate, glued or as a --arg-file prefix.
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
        # Nonreader arguments cannot affect the reader verdict or a shell
        # body. Keep the redirect check above, but do not reclassify thousands
        # of glob matches in e.g. `rtk proxy grep version *.md` as reader args.
        # Exfil/env checks already ran in g4_clause/g4_segments.
        if [ "$reader" = 0 ] && [ "$interp" = 0 ]; then
            # Neither flag comes back on, so only the redirect check is left,
            # and it needs a `<` among this token and the rest. With none,
            # stop: one pass per glob match cost seconds on bash 3.2.
            if [ "$rest_lt" = 0 ]; then
                case "${toks[*]:ti-1}" in *'<'*) rest_lt=1 ;; *) break ;; esac
            fi
            prev="$tok"; continue
        fi
        # Past the command token: scan its arguments.
        this_at_pos0="$at_pos0"; at_pos0=0
        # For grep, egrep and fgrep a short-flag cluster made only
        # of letters that take no value (`-n`, `-rn`, `-nE`) leaves the pattern
        # slot armed. A letter that takes a value (A B C D d e f m), a digit, a
        # long option or any other token closes it, as before.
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
                \'*) if rs_jq_from_file_after; then jq_prog=0; else jq_prog=2; jq_skip=1; fi ;;
                *) jq_prog=0 ;;
            esac
        fi
        if [ "$tok" = -- ]; then ipdd=1; fi
        if [ "$ipdd" = 0 ] && is_inplace_token "$tok"; then
            ipc="${cmdtok//[\'\"\\]/}"
            case "${ipc##*/}:$tok:$prev" in
                sed:-i:*|sed:--in-place:*|sed:-i.*:*) inplace=1 ;;
                awk:--in-place:*|gawk:--in-place:*|mawk:--in-place:*|nawk:--in-place:*) inplace=1 ;;
                awk:inplace:-i|gawk:inplace:-i|mawk:inplace:-i|nawk:inplace:-i) inplace=1 ;;
                awk:inplace:--include|gawk:inplace:--include|mawk:inplace:--include|nawk:inplace:--include) inplace=1 ;;
            esac
        fi
        # scan INSIDE a glued option token. Independent of the
        # exemption chain below (a glued value is never exempt — see header).
        # Gated on expect_pattern_val/expect_file_val (still holding the
        # PREVIOUS token's armed state here, before the chain below updates
        # them): a token already consumed as -f/-e's own value is an opaque
        # string to the target command, not itself parsed for a nested
        # flag=value — `grep -f --file=.env` must open a file literally
        # named `--file=.env`, not treat it as a second glued -f/--file.
        if [ "$expect_pattern_val" != "1" ] && [ "$expect_file_val" != "1" ] \
            && glued_opt_secret "$tok"; then
            secret_after=1; glued_tok="$tok"
        fi
        # Every
        # earlier cut tried to recognise "the flag before this token
        # doesn't consume a value" — -m/-A/-B/-C take a separate
        # numeric value, -f/-e take a separate file/pattern value,
        # and every other reader's own flags have their own arity —
        # and each attempt to special-case one more flag (-f, -e)
        # either left a still-unhandled flag free to leak a real
        # secret (`rg --ignore-file .env ...`, `rg --ignore-file
        # '.env' ...`) or wrongly treated a boring flag VALUE (`-m`'s
        # count) as though it were the pattern, stealing the
        # exemption before the real pattern arrived. There is no
        # bounded flag-arity table across grep/egrep/fgrep/rg/
        # ripgrep/ag/sed/awk/gawk/mawk/nawk that closes this for
        # good, so this cut stops trying: the exemption now applies
        # ONLY to the token immediately following the reader command
        # itself, with ZERO flags in between — a `<reader> '<pat>'
        # ...` shape has no room for "which flag consumes what" to
        # go wrong, because there is no flag to reason about. Any
        # flag before an otherwise-implicit pattern (`-rn '.env'`,
        # `-m 1 '.env'`) now falls back to the ordinary scan and may
        # false-block — the documented, ACCEPTED tradeoff (a false
        # positive costs a cycle; every false negative this design
        # ever had leaked). `-e`/`--regexp` is the one narrow,
        # unambiguous exception kept: by definition ITS VALUE is
        # ALWAYS a pattern, at whatever position it appears, so
        # exempting the token immediately after it (not just after
        # the bare command) is still fail-closed-safe — but ONLY for
        # a grep/sed/awk-family command (`pattern_cmd`): `-e` means
        # something else entirely (or nothing) for other readers —
        # `cat -e .env` (GNU cat's -e = -vE, display non-printing
        # chars) genuinely reads .env, and an earlier cut of this
        # gate applied the -e exemption unconditionally, false-
        # ALLOWing it.
        #
        # the round-5/6 cuts checked `prev`
        # against RAW TEXT ("-e"/"--regexp", or cmdtok's own name for
        # position 0). That is spoofable: `grep -f --regexp .env` —
        # `-f` consumes "--regexp" as ITS (nonsense) filename value,
        # but the text comparison couldn't tell that from a REAL
        # `--regexp` flag, so `.env` (the actual file grep -f left
        # over as a target) got wrongly exempted next. Position and
        # "was this token consumed as -f's value" are now tracked as
        # explicit STATE (at_pos0/expect_pattern_val/expect_file_val,
        # armed and consumed one token at a time) instead of being
        # inferred from a token's text — text an adversarial -f/-e
        # value can always be crafted to match, state cannot.
        if [ "$expect_pattern_val" = "1" ]; then
            expect_pattern_val=0  # -e/--regexp's own value is always a pattern — data, never scanned.
        elif [ "$expect_file_val" = "1" ]; then
            expect_file_val=0
            is_secret_path "$tok" && secret_after=1  # -f/--file's own value is always a real read target.
        elif [ "$pattern_cmd" = "1" ] && { [ "$tok" = "-e" ] || [ "$tok" = "--regexp" ]; }; then
            expect_pattern_val=1
            is_secret_path "$tok" && secret_after=1  # "-e"/"--regexp" itself never matches a secret glob; harmless.
        elif [ "$tok" = "-f" ] || [ "$tok" = "--file" ]; then
            expect_file_val=1
            is_secret_path "$tok" && secret_after=1  # "-f"/"--file" itself never matches a secret glob; harmless.
        elif [ "$pattern_cmd" = "1" ] && [ "$this_at_pos0" = "1" ] && [ "$wrap" != xargs ] \
            && is_quoted_pattern_tok "$tok" && ! rs_pattern_from_option; then
            :  # the token right after the bare command, if quoted, is the implicit inline pattern, unless a later option supplies it.
        elif [ "$jq_skip" = 1 ]; then
            :
        elif is_secret_path "$tok"; then
            secret_after=1
        fi

        # when the command is a shell interpreter, collect its
        # `-c '<body>'` for the recursive scan after this loop. The body is
        # real shell, so rescanning it is correct (and FP-free, unlike
        # node -e / python -c non-shell bodies). Only the FIRST statement of
        # the body arrives here: any `;`/`|`/`&`-separated later statement is
        # already its own clause.
        if [ "$interp" = "1" ]; then
            if [ "$found_c" = "0" ]; then
                # Hunt for -c: skip interpreter flags and the value of a
                # value-taking one (`-o errexit`, `-euo pipefail`, `--rcfile f`);
                # a -c or a short bundle holding c (-lc, -xc,
                # -ce) arms the next operand as the body. A non-flag operand
                # BEFORE any -c (`bash run.sh`) means this isn't a -c
                # invocation → no body.
                # A `-c` flag where an option VALUE was due (`bash -o -c '...'`)
                # still arms the body: the shell refuses that line, so reading
                # it as a -c costs nothing and keeps base's deny.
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
                # -c seen; the first non-flag operand opens the body. Note its
                # outer quote char and strip it (`'cat` → `cat`; an ANSI-C
                # `$'cat` too, whose escapes are not modelled). An unquoted
                # body is that one word (`bash -c cat .env` runs `cat`; the
                # rest are $0/$1… positionals the body does not read).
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
            # A token bearing the body's closing quote ends the body; later
            # tokens are positionals (`bash -c 'cat x' .env` — the `.env` is
            # $0, never read). Quote-naive: matches the outer quote only (an
            # escaped `\"` does not close a double-quoted body; other nested
            # quoting is an accepted gap).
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
    # A clause leaks only when its COMMAND is a reader and a secret follows as
    # an arg. In-place sed/awk rewrites (carved per-clause, so a global `-i`
    # can't mask a separate read clause) don't leak.
    if [ "$reader" = "1" ] && [ "$secret_after" = "1" ] && [ "$inplace" = "0" ]; then
        block=1
    fi
    # scan the interpreter `-c` body as its own
    # command text. Strip its closing quote; a double-quoted body also drops
    # the outer shell's `\"`/`\\` escapes. A body never closed in this clause
    # (cut by a `;`) is scanned as far as it got.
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
        [ -z "$gpath" ] && exit 0
        if is_secret_path "$gpath"; then
            [ "${READ_SECRETS_OK:-0}" = "1" ] && exit 0
            echo "⛔ block-read-secrets: refusing Grep on secret path: $gpath" >&2
            jira_hint "$gpath"
            bypass_hint
            exit 2
        fi
        ;;

    Bash|PowerShell)
        cmd="$_rd_cmd"
        [ -z "$cmd" ] && exit 0
        # The first pass's clause list, taken off the environment before any
        # child hook (guard_unwrap's) can inherit it.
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

        # re-read the command with its variable expansions
        # removed, so a `${V:-}cat .env` is judged as the `cat .env` the shell
        # runs when V is empty. A must-run dependency: if it cannot be
        # sourced, deny.
        case "${BASH_SOURCE[0]}" in
            */*) _gee_lib=${BASH_SOURCE[0]%/*}/../lib/guard-empty-expansion.sh ;;
            *) _gee_lib=../lib/guard-empty-expansion.sh ;;
        esac
        # shellcheck source=../lib/guard-empty-expansion.sh
        if ! { [ -r "$_gee_lib" ] && . "$_gee_lib"; } 2>/dev/null; then
            echo "block-read-secrets: cannot load $_gee_lib - failing closed" >&2
            exit 2
        fi
        # re-read the forms the shell actually runs (quotes
        # removed, wrappers stripped, `bash -c`/`eval` bodies) through this
        # same hook. The lib is a must-run dependency: if it cannot be
        # sourced, deny.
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
            if [ "$GU_CWD_UNKNOWN" = 1 ] && rs_shift_glob_secret "$cmd" && ! rs_ast_proves_safe "$cmd"; then
                echo "⛔ block-read-secrets: refusing a secret-shaped glob read after a cwd change (cd/pushd/env -C):" >&2
                echo "    $cmd" >&2
                echo "    The glob expands in the new directory, which this hook cannot see. Name the file." >&2
                echo "    The shfmt command model could not prove it safe: $RS_AST_WHY" >&2
                bypass_hint
                exit 2
            fi
        fi

        # Split the command into CLAUSES at shell separators so a reader and a
        # secret in UNRELATED parts of the command don't cross-trip (the old
        # global-OR did — it blocked any reader-named token anywhere plus any
        # secret-glob token anywhere, which false-positived on inline
        # interpreter bodies like `node -e "…cfg.key…file…"`). A command the
        # tokenizer read is cut at its own segments (rs_segment_clauses), so a
        # separator inside a quoted word stays in that word. Any other command
        # falls back to the plain split: separators ; | & ( ) ` and newlines
        # each become a clause boundary — a literal newline via a POSIX
        # backslash-newline sed replacement (works on BSD and GNU sed; do NOT
        # use GNU-only `\n` in the replacement). `<`/`>` are spaced into their
        # own tokens so a `< secretfile` redirect stays detectable. That split
        # ignores quotes (see header). sed reads via `<<<` (no `printf` fork
        # feeding it).
        RS_SEG_USED=0
        if rs_segment_clauses; then
            RS_SEG_USED=1
            normalized=$RS_SEG_CLAUSES
        else
            normalized=$(sed -e 's/[;|&()`]/\
/g' -e 's/</ < /g' -e 's/>/ > /g' <<<"$cmd")
        fi
        block=0
        RS_JQ_PROG_SAFE=1
        rs_jq_re='(^|[^A-Za-z0-9_.-])(xargs|parallel|find)($|[^A-Za-z0-9_.-])'
        if [ "${GUARD_UNWRAP_DEPTH:-0}" != 0 ] || [[ $cmd =~ $rs_jq_re ]]; then RS_JQ_PROG_SAFE=0; fi
        # the glued token that tripped glued_opt_secret, named in
        # the denial via glued_hint. Declared once (not per-clause) so it
        # survives to the denial block below — the loop is fed by a <<EOF
        # heredoc, not a pipe, so it runs in the current shell and this
        # assignment persists.
        glued_tok=""
        g4_note=""
        g4_interp=0
        # the exfil / env-dump verbs run on guard_unwrap's
        # quote-aware segments, so a quoted `env` in a commit message is not a
        # clause. A command the tokenizer would not read falls back to the raw
        # clause split (scan_clause calls g4_clause when GU_TOKENIZED != 1).
        if [ "${GU_TOKENIZED:-0}" = 1 ]; then g4_segments; fi
        # Iterate clause-by-clause. bash 3.2-safe: a while-read heredoc, NOT
        # mapfile (bash 4) and NOT a for-loop over unquoted $normalized (which
        # would re-split on spaces and destroy clause boundaries).
        # A re-run of this hook on an expansion-stripped form (the recheck above
        # sets the depth and the list) skips a clause that equals the first
        # pass's clause at the same index: scan_clause reads only the clause
        # text and GU_TOKENIZED, and the first pass runs every check this one
        # does, so it denies the clause if it would. A clause the expansion
        # changed differs from its first-pass twin and is scanned, and so is
        # every clause after a line the expansion merged (the indexes shift).
        # Not skipped at all: a re-run that did not tokenize while the first
        # pass did, since it adds g4_clause, which that pass did not run.
        # scan_clause also sets g4_interp, which the whole-command check after
        # the loop reads, so a skipping re-run starts from the first pass's.
        # The list's first line is "<first GU_TOKENIZED> <first g4_interp>".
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
        if [ "$g4_interp" = 1 ] && rs_interp_text "$cmd" && interp_env_dump "$REPLY"; then
            block=1; g4_note="an interpreter prints the whole environment or reads /proc/*/environ"
        fi

        # Run last, once this pass's own verdict is in: a denial here is final,
        # and the list carries what a re-run needs from this pass.
        if [ "$block" != 1 ]; then
            _rs_skip=
            if [ "${#normalized}" -le 30000 ]; then _rs_skip="${GU_TOKENIZED:-0} $g4_interp"$'\n'$normalized; fi
            _rs_gee=$cmd
            if [ "$tool" = Bash ] && rs_unroll prove "$cmd"; then _rs_gee=$RS_UNROLLED; fi
            RS_SKIP_CLAUSES=$_rs_skip guard_expansion_recheck "${BASH_SOURCE[0]}" "$input" "$_rs_gee" '\.env|\.pem|\.key|\.p12|\.pfx|id_rsa|id_ed25519|credentials|secrets\.ya?ml|\.netrc|\.npmrc|\.aws|\.kube|hosts\.yml|tfstate|auth token|docker/config|gcloud|print-access-token|print-identity-token|config-helper|api-credit|access_tokens|adc\.json' || exit 2
        fi

        if [ "$block" = "1" ]; then
            [ "${READ_SECRETS_OK:-0}" = "1" ] && exit 0
            echo "⛔ block-read-secrets: refusing $tool command that reads a secret file:" >&2
            echo "    $cmd" >&2
            if [ -n "$g4_note" ]; then echo "    ($g4_note)" >&2; fi
            jira_hint "$cmd"
            bypass_hint
            if [ -n "$glued_tok" ]; then glued_hint "$glued_tok"; fi
            # `if`, not `&& pattern_hint`: under `set -e` a top-level `a && b`
            # whose left side fails takes the whole list's non-zero status and
            # would exit 1 here, turning a deny (2) into a wrong rc.
            if pattern_hint_applies "$cmd"; then pattern_hint; fi
            exit 2
        fi
        ;;

    *)
        exit 0
        ;;
esac

exit 0
