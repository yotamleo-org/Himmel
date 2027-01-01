#!/usr/bin/env bash
# Shared DESTINATION-based write fence for Bash/PowerShell-mediated writes into
# a PRIMARY checkout.
#
# WHY: block-edit-on-main.sh is wired ONLY on the Edit|Write|MultiEdit|
# NotebookEdit matcher, so a Bash-mediated write (`cat >`, `sed -i`, `tee`, a
# python heredoc, `cp`/`mv`/`rm`/`touch`, `git commit`) bypasses it entirely —
# a dispatched subagent wrote four files into the PRIMARY checkout while it
# was on main this way, and the fence never saw them (18 minutes invisible).
# This script closes that gap by resolving the TARGET PATH a Bash/PowerShell
# command would write to and refusing it when that path lands inside a
# protected checkout (main/master, or the PRIMARY checkout on a feature
# branch) — regardless of which tool carried the write.
#
# Platform guard: any POSIX bash 3.2+. This script is invoked BY bash (`bash
# <this>` from run-hook-with-bash.js, or sourced from
# block-terminal-write-fence.sh, both of which already resolve a bash
# interpreter).
#
# Two entry modes — BOTH are real and BOTH are tested:
#   1. SOURCED by block-terminal-write-fence.sh (the codex lane). The parent
#      has already drained stdin into $input, extracted $cmd (case-preserved)
#      and $cmd_lc, sourced guardrails/lib.sh, and set `set -euo pipefail` +
#      the errexit->exit-2 clamp trap — all of which stay in effect here
#      (shell options and traps are process-wide, not per-sourced-file). A
#      DENY here is `exit 2`, which ends the parent (the correct DENY for the
#      codex adapter). Every ALLOW path returns (falls through) rather than
#      `exit 0`, which would end the parent early and skip its own trailing
#      logic.
#   2. DIRECT-EXEC by the Claude Bash PreToolUse chain. The launcher runs
#      `bash <this>` with the raw JSON hook payload on stdin (see
#      marketplace/plugins/himmel-ops/hooks/run-hook-with-bash.js:
#      `spawnSync(bash, [member], {input, ...})`). This mode reads stdin
#      itself and sets its OWN $input/$cmd, jq/git capability checks, and
#      errexit clamp. THIS BRANCH IS THE WHOLE POINT: without it, the
#      Claude wiring would run with an empty $cmd and allow every call — a
#      silent fail-OPEN on the exact incident lane this ticket exists to
#      close.
#
# CODEX-LANE PARITY (RETASK, no behaviour change in this PR): the git-commit
# and PowerShell-writer (Set-Content/Out-File/Add-Content) arms have NO
# extractable destination — they are a CWD predicate, not a target. The
# codex/sourced lane's contract for that predicate is the
# `is_on_main` (byte-identical port of block-terminal-write-fence.sh's old
# inline class-(b) block: deny only when the cwd's repo is on main/master,
# fail OPEN on a feature branch OR an unreadable branch, honouring a
# `.single-writer` repo-root marker). Tightening that to the destination-based
# main+primary-feature rule is a SEPARATE, deliberate change the design owner
# ruled out of this PR — so the direct-exec/Claude lane uses
# `main_checkout_verdict` on the cwd (the tighter rule, matching every other
# arm in this script) while the sourced/codex lane keeps `is_on_main` exactly
# as before. Every OTHER arm (redirect/tee/sed -i/cp/mv/rm/touch/ln) is
# DESTINATION-based in BOTH modes — that dual contract is the actual point of
# and is unaffected by the codex-parity carve-out above.
#
# Fail-open / fail-closed posture:
#   - Destination resolution (guard_canon_path failure, main_checkout_verdict
#     rc=3 "cannot evaluate") fails CLOSED — this is a security fence.
#   - A DYNAMIC target (still contains $ or a backtick after expansion) fails
#     OPEN on THAT candidate only — scanning continues on every other
#     candidate in the same command. A GLOB target does NOT simply fail open:
#     its longest glob-free directory prefix is checked instead
#     so `rm <worktree>/dirlink/*` cannot hide a write that
#     traverses a link into the primary.
#   - The codex-lane cwd predicate (git commit / PS writers) fails OPEN on a
#     feature branch or an unreadable branch, matching is_on_main exactly
#     (see CODEX-LANE PARITY above).
#   - Capability checks (jq, git, guardrails/lib.sh) fail CLOSED in
#     direct-exec mode.
#
# Token classes. Every walk in this file — the heredoc-opener
# walk, the clause splitter, the redirect pre-pass, the tokenizer — now
# agrees on what a token IS, and NO loop may consume a token outside its own
# class:
#   redirect-op  `[fd]>`/`>>` with the optional clobber `|` — recognised by
#                _bwimc_redirect_op_of and handled ONLY by the redirect walk.
#                Every operand loop (tee, rm, touch, ln, sed -i, cp/mv) tests
#                for it BEFORE treating a token as a filename and hands it on.
#   static-path  resolves cleanly — checked, INDEPENDENTLY of whether any
#                sibling operand resolved (see the cp/mv arm's INDEPENDENCE
#                note; this is the invariant three earlier hoist-fixes left
#                unstated).
#   glob         still carries `*`/`?`/`[` after expansion — its longest
#                glob-free directory prefix is checked with FOLLOW semantics
#                in WRITE roles; it never suppresses a sibling's check.
#   dynamic      still carries `$`/backtick — fails OPEN on ITSELF ALONE.
#   heredoc-op   an unquoted, non-comment `<<`/`<<-` that is not part of `<<<`.
# Path resolution is chosen by the OPERATION, not by the path: see the MODE
# note on _bwimc_check_abs and the operand-shape override in
# _bwimc_mode_for_operand.
#
# Known limitations:
#   - Arm (g) (git subcommands that rewrite a protected
#     checkout — see its own header for the allowlist + the pull/fetch
#     carve-out) targets the repo a git command is AIMED at, which for a
#     write run from a LINKED worktree's own cwd (no -C) is the worktree's
#     OWN root — a legitimate feature checkout that allows, even though
#     `config`/`remote` writes, `branch -u|--unset-upstream|-M|-C|-f`,
#     `checkout -B`/`switch -C` onto main|master, and `update-ref`/
#     `symbolic-ref` on refs/heads/main|master land in the primary's SHARED
#     $GIT_COMMON_DIR. This is closed for exactly those shapes by
#     also checking the target's owning primary checkout
#     (_bwimc_git_check_common_owner) — narrowed to exempt config/remote
#     shapes that do NOT touch the shared repo config at all
#     (--global/--system/--worktree, an -f/--file path outside any repo,
#     remote update/prune/show). Still unmodelled: `tag`/`reflog
#     expire|delete` writes and any other branch create/delete/rename from a
#     linked worktree's own cwd, and a remote repoint made by an earlier,
#     separate command (see the arm's own header, below).
#   - Command-text scanning, not a shell parser. A verb displaced from
#     command position (env-prefix, sudo/xargs/timeout wrappers) is missed,
#     same residual as block-terminal-write-fence.sh's class (a). The `tee`
#     arm is the one exception — it carries a CLOSED prefix-skip list (see
#     codex-2 below).
#   - Quote AND escape state are modelled, by ONE shared scanner
#     (_bwimc_scan_init/_bwimc_scan_step) that all four quote-aware passes
#     call — see its own header. `\` escapes the next character when
#     UNQUOTED and inside a DOUBLE-quoted span; inside a SINGLE-quoted span
#     a backslash is LITERAL and does not prevent the closing quote, because
#     bash has no escape there. That asymmetry is deliberate and is pinned by
#     the suite's MIRROR rows. Not modelled: `$'...'` ANSI-C quoting.
#   - Command substitutions (this bullet used to claim their
#     bodies were scanned as ordinary text, which was false inside a
#     double-quoted span — the scanner treats the whole span as inert, so
#     `x="$(echo hi > P/f)"` wrote into the primary unseen). Now
#     `_bwimc_subst_split` extracts every `$(...)`/backtick body (nested ones
#     by recursion; single-quoted text excluded) and the REDIRECT/tee arm (a)
#     scans each as its own command, right after its clause and from that
#     clause's cwd. Not covered: the verb arms (cp/mv/rm/
#     touch/sed/ln/git) still do not look inside a substitution body, and
#     `$((...))` is treated as arithmetic, never a substitution.
#   - Interpreter bodies: heredoc payloads and `python3 -c '...'` (or any
#     other non-shell `-c`) are NOT parsed for writes — heredoc bodies are
#     blanked before scanning specifically so a `>` inside one (`if a > b:`)
#     cannot produce a phantom target; the PostToolUse dirty-checkout
#     detector (W3) covers what an interpreter body actually
#     wrote. `eval "..."` and `bash -c`/`sh -c`/`zsh -c "..."` bodies ARE now
#     scanned (`_bwimc_check_interp_body`) — coarsely: the body
#     is word-split, not clause-parsed, and every non-flag token is run
#     through the same destination check as every other arm, so a dynamic
#     ($VAR, `cmd`) token inside one is the same unresolved-token residual
#     _bwimc_check_target already accepts everywhere else.
#   where bash and zsh read a command differently, the hook
#     fails closed instead of picking one reading. (1) A comment (`#` at a
#     word start) can hide a quote from one reading and not the other, so
#     every phase runs twice: once on the text as written and once with its
#     comments stripped (`_bwimc_strip_comments`). It denies if EITHER
#     reading writes into the primary. (2) A `$'…'` span bash and zsh decode
#     differently is denied outright as `shell-ambiguous`: `$$'…\…'` (zsh
#     reads ANSI-C after the second `$`, bash does not), `\x{H}` (bash 5.3
#     decodes it, older bash and zsh do not), and a NUL escape that ends a
#     name before the word does (`_bwimc_ambig_check`). (3) A shell or eval
#     behind a wrapper (`nice`, `timeout 5`, `env FOO=1`, `command eval`,
#     `flock L -c`, ...) has its body scanned like a plain `bash -c` (the
#     `wrap` kind of `_bwimc_check_interp_body`). Known residuals:
#     `script -c` and `env -S` bodies; a `case` item `)` inside `$(…)`.
#     extra readings (mode 1) carry a newline inside a
#     quoted span as \006, so it does not split a clause, on text whose
#     heredoc bodies inside a dq-quoted `$(…)` are blanked too. The raw
#     readings (mode 0) still run: their line split resyncs the quote scan
#     after a body the blanker cannot parse, so the extra readings only ADD
#     denials. Leading assignment words are skipped before the
#     verb arms read the command word. So are a leading `{`,
#     `!`, reserved word, `time` and wrapper command (`nice -n 5 touch`,
#     `sudo -u u touch`; `_bwimc_strip_prefix`).
#   - `-T`/`--no-target-directory` IS modelled now (RETASK correction,
#     the opposite of what one might expect):
#     for `mv` it forces the destination to plain ENTRY resolution instead
#     of directory-follow (`_bwimc_nodrf`, bundled forms like `-fT`
#     included), and for `ln` the same flag — alongside `-n`/
#     `--no-dereference` — does the same (`_bwimc_ln_nodrf`). For `cp`
#     specifically it is deliberately NOT applied: real `cp -T` against a
#     directory-shaped destination REFUSES (rc=1) and writes nothing, so
#     treating it as a mode-flip would be a pure false positive — pinned by
#     the suite's own control rows (55f/55g). What remains genuinely out of
#     scope is the one-operand `ln -s <target>` form (which links into the
#     CWD under basename(target)) — a cwd-predicate shape, the line this
#     script deliberately does not cross.
#   - A `cp` SOURCE is a READ role and is never checked; only `mv` SOURCES
#     (rename(2) removes the entry) are.
#   - `is_temp_or_devnull` exempts only the real temp roots (/tmp, /var/tmp,
#     and on macOS /var/folders plus the /private forms), by a boundary-safe
#     prefix test on the lexical path and again on the resolved path; a
#     repo-internal `tmp/` or `temp/` directory is guarded like any other
#     path (the copy is shared with block-terminal-write-fence.sh).
#   - A `cd`/`pushd` earlier in the command DOES move the resolution base for
#     arms (a) (redirect/tee) and (b)/(e) (sed/cp/mv/rm/touch/ln/git-commit/
#     install/rsync/dd/eval-bash-c) now (corrects the bullet this
#     used to be: `_bwimc_ecwd_track` re-tracks it per clause, and
#     `_bwimc_cd_guard` denies a RELATIVE write candidate outright once a
#     `cd`/`pushd` target could not be resolved statically or a `popd` left it
#     unknown). `_bwimc_ecwd_track` has NO model of a nonexistent cd/pushd
#     target, `||`/`&&` short-circuiting, a subshell, a pipeline, a background
#     `&`, an if/while body that never runs, or a `$(...)` command
#     substitution — every one of those can leave the tracked cwd pointing
#     somewhere the cd never actually took the shell.
#     Rather than model each shape, `_bwimc_cd_guard` closes
#     the gap structurally: whenever the tracked cwd has diverged from the
#     real payload cwd at all, the write candidate is ALSO checked against the
#     real payload cwd, and denied if THAT resolves inside the primary — so
#     cd tracking can only ADD denies relative to a payload-cwd-only check,
#     never remove one, regardless of how wrong its own clause-connective
#     modelling turns out to be, bar the narrow scratch relaxation below
#     (the "strict superset rule"; one documented,
#     deliberate exception: a genuine, unconditional `cd <worktree> &&
#     <relative write>` issued from a primary cwd also denies under this rule,
#     even though it is runtime-safe — the rule does not distinguish "safe"
#     divergence from "unsafe" divergence). One narrow relaxation:
#     when the cd is a plain, unpiped cd/pushd that is the FIRST command of the
#     line, its word proven plain by _bwimc_plain_word (a `~`, brace, quote inside the
#     word, backslash, edge space or `..` cd word gets main's verdict), onto an existing directory that, symlinks resolved, lies in no git
#     repo at all (a scratch folder), `_bwimc_ecwd_sure` is set and the fallback
#     is skipped for the redirect/verb candidates that call `_bwimc_cd_guard`
#     (a worktree, the primary or any other checkout keeps the re-check; the
#     cp/mv/ln destination-type union below is untouched). The flag survives only
#     while every later clause's command word is a literal echo, printf, cat, tee,
#     touch, sed or grep; any other word (rm, eval, `.`, a variable or brace-expanded word, a
#     wrapper, a group) clears it. While it holds, a candidate proven plain by
#     _bwimc_plain_word (only letters, digits and . _ - / + , @ :, optionally in one
#     whole-word quote pair, no `..` component) is checked against the cd target and its
#     symlink-resolved form; every other word keeps the payload-cwd re-check and so gets
#     main's verdict (a harmless mid-word quote, backslash, brace or glob write in the
#     scratch folder is refused too). The flag is never set when the payload command, as
#     given, holds a `$`, a backtick or a byte outside printable ASCII, tab and newline anywhere (`_bwimc_orig_dynamic`, tested once before any
#     reading is flattened) or a heredoc (`<<`), so `cd scratch && echo "$x" > out.txt` and
#     `cd scratch && cat > f <<EOF` are refused as on main. The cd word must also be absolute and
#     plain, spelled with a leading `/` (a relative word may resolve through a CDPATH this hook cannot
#     see, and a drive spelling is relative here), and the cd or pushd carries no option (-P, -L, -e, -@, --).
#     A candidate holding `$` is not checked at all, as before (e.g. `$OLDPWD`). Exposure left: after a `;` a cd
#     that fails at runtime leaves the cwd unchanged although the write is allowed,
#     and a directory made a repo by a `.git` created after the check is not seen.
#     The fallback re-checks only the
#     raw operand, so the cp/mv/ln destination-TYPE decisions (dest is a dir
#     vs an entry, entry vs follow) and the `<dest>/<basename(src)>` child
#     check (incl. `-t`) get the same rule separately: each destination block
#     runs against the tracked cwd and, when it diverged, again against the
#     real cwd, denying if either pass denies (closing the
#     regression). Arm (g) (git subcommands) keeps
#     its own separate, pre-existing `_bwimc_git_clause` tracking, unaffected
#     by this. Not modelled: an absolute or dynamic write candidate is checked
#     against the tracked cwd exactly like before, and a `cd` performed by an
#     EARLIER, separate command (a prior Bash call in the same session) is
#     still invisible — this hook only ever sees one command at a time.
#     Documented bypass: EDIT_ON_MAIN_OK=1 in the LAUNCHING shell.
#
# Exit codes: 0/return allow (see mode note above); 2 block. Bash 3.2-safe.

[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
if [ "${BASH_SOURCE[0]}" != "$0" ]; then
    _bwimc_sourced=1
else
    _bwimc_sourced=0
fi

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-write-into-main-checkout.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
if [ "$_bwimc_sourced" = 0 ]; then
    set -euo pipefail
    # shellcheck disable=SC2154
    trap 'rc=$?; if [ "$rc" != 0 ] && [ "$rc" != 2 ]; then exit 2; fi' EXIT

    _bwimc_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

    if ! command -v jq >/dev/null 2>&1; then
        echo "block-write-into-main-checkout: jq not on PATH — refusing to evaluate; install jq" >&2
        exit 2
    fi
    if ! command -v git >/dev/null 2>&1; then
        echo "block-write-into-main-checkout: git not on PATH — refusing to evaluate; install git" >&2
        exit 2
    fi
    # shellcheck source=../guardrails/lib.sh
    # shellcheck disable=SC1091
    if ! { [ -r "$_bwimc_dir/../guardrails/lib.sh" ] && . "$_bwimc_dir/../guardrails/lib.sh"; } 2>/dev/null; then
        echo "block-write-into-main-checkout: cannot source guardrails/lib.sh — refusing to evaluate" >&2
        exit 2
    fi
    # shellcheck disable=SC2034 # read by the sourced lib.sh
    GUARD_MEMO=1

    input=$(cat)
    if ! tool=$(printf '%s' "$input" | jq -er 'if type == "object" then (.tool_name // "") | strings else error end' 2>/dev/null) \
        || [ -z "$tool" ]; then
        echo "block-write-into-main-checkout: malformed hook input (not a JSON object with a tool_name) — refusing" >&2
        exit 2
    fi
    case "$tool" in
        Bash|PowerShell) ;;
        *) exit 0 ;;
    esac
    cmd=$(printf '%s' "$input" | jq -r '(.tool_input.command // empty) | strings' 2>/dev/null || true)
    if [ -z "$cmd" ]; then
        echo "block-write-into-main-checkout: $tool input carries no tool_input.command — refusing" >&2
        exit 2
    fi
fi

if ! declare -f is_temp_or_devnull >/dev/null 2>&1; then
is_temp_or_devnull() {
    # shellcheck disable=SC2016
    case "$1" in
        /dev/null|/dev/null/*) return 0 ;;
        /tmp|/tmp/*|/var/tmp|/var/tmp/*) return 0 ;;
        /private/tmp|/private/tmp/*|/private/var/tmp|/private/var/tmp/*) return 0 ;;
        /var/folders|/var/folders/*|/private/var/folders|/private/var/folders/*) return 0 ;;
        *appdata/local/temp*) return 0 ;;
        '$tmp'*|'$temp'*|'%temp%'*|'%tmp%'*) return 0 ;;
        *) return 1 ;;
    esac
}
fi

_BWIMC_NL=$'\n'
_BWIMC_NLENC=0

_bwimc_scan_init() {
    _BWIMC_Q=""
    _BWIMC_ESC=0
    _BWIMC_ACT=0
    _BWIMC_DL=0
}

_bwimc_scan_step() {
    local c="$1" dl="$_BWIMC_DL"
    _BWIMC_DL=0
    if [ "$_BWIMC_ESC" = 1 ]; then
        _BWIMC_ESC=0
        _BWIMC_ACT=0
        return 0
    fi
    if [ -n "$_BWIMC_Q" ]; then
        if [ "$_BWIMC_Q" != "'" ] && [ "$c" = "\\" ]; then
            _BWIMC_ESC=1
        elif [ "$_BWIMC_Q" = A ]; then
            [ "$c" != "'" ] || _BWIMC_Q=""
        elif [ "$c" = "$_BWIMC_Q" ]; then
            _BWIMC_Q=""
        fi
        _BWIMC_ACT=0
        return 0
    fi
    case "$c" in
        \\) _BWIMC_ESC=1; _BWIMC_ACT=0 ;;
        "'") if [ "$dl" = 1 ]; then _BWIMC_Q=A; else _BWIMC_Q="'"; fi; _BWIMC_ACT=0 ;;
        '"') _BWIMC_Q="$c"; _BWIMC_ACT=0 ;;
        '$') _BWIMC_ACT=1; [ "$dl" = 1 ] || _BWIMC_DL=1 ;;
        *) _BWIMC_ACT=1 ;;
    esac
    return 0
}

_bwimc_quote_run() {
    local rest="${1:$2:4096}"
    case "$_BWIMC_Q" in
        "'") rest="${rest%%\'*}" ;;
        A) rest="${rest%%[\'\\]*}" ;;
        *)
            if [ -n "${3:-}" ]; then rest="${rest%%[\"\\\$\`]*}"; else rest="${rest%%[\"\\]*}"; fi
            ;;
    esac
    _BWIMC_RUN=${#rest}
}

_bwimc_plain_run() {
    local rest tail full="" w=48
    if [ "$2" -ge "$_we" ] || [ "$2" -lt "$_wb" ]; then _wb=$2; _ww="${!1:$2:264}"; _we=$(($2+256)); fi
    rest="${_ww:$(($2-_wb)):48}"
    [ "${#rest}" -lt 48 ] && rest="${!1:$2:48}"
    while :; do
        if [ -n "${3:-}" ]; then
            full="${rest%%[!A-Za-z0-9_./:,+@%-]*}"
        else
            full="${rest%%[!A-Za-z0-9_./:,+@%$' \t'-]*}"
        fi
        if [ "${#full}" -lt "$w" ] || [ "$w" -ge 4096 ]; then break; fi
        w=$((w*8)); [ "$w" -gt 4096 ] && w=4096
        rest="${!1:$2:$w}"
    done
    rest="$full"
    _BWIMC_RUN=${#rest}
    _BWIMC_RUNTXT="$rest"
    tail="${rest##*[!$' \t']}"
    _BWIMC_RUNLAST=""
    [ "${#tail}" -lt "$_BWIMC_RUN" ] && _BWIMC_RUNLAST="${rest:$((_BWIMC_RUN-${#tail}-1)):1}"
    return 0
}

_bwimc_blank_heredocs() {
    local _ww="" _wb=0 _we=0
    local text="$1" nest="${2:-}"
    local _bsnl0=$'\\\n'
    case "${text//"$_bsnl0"/}" in
        *'<<'*) ;;
        *) printf '%s\n' "$text"; return 0 ;;
    esac
    local nl=0 unsure=0 ncode="" nopen=0 allq=1 allgit=1
    local -a pd=()
    local out="" line
    local active=0 dashmode=0 term="" pend_term="" pend_dash=0
    local i len c prev rest check tab run
    local arith_pfx arith_open arith_close arith_scan
    tab=$(printf '\t')
    local gitmsg_re='(^|[;&|(][[:space:]]*)git[[:space:]]+commit[[:space:]]([^;&|<>$`]*[[:space:]])?(-[a-zA-Z]*m|--message)[=[:space:]]*"[$][(]cat[[:space:]]*$'
    _bwimc_scan_init
    while IFS= read -r line || [ -n "$line" ]; do
        if [ "$active" = 1 ]; then
            check="$line"
            if [ "$dashmode" = 1 ]; then
                while [ "${check:0:1}" = "$tab" ]; do check="${check#?}"; done
            fi
            if [ "$check" = "$term" ]; then
                active=0
                out+="${line}"$'\n'
            else
                out+=""$'\n'
            fi
            continue
        fi
        i=0; len=${#line}; prev=""; _wb=0; _we=0
        while [ "$i" -lt "$len" ]; do
            if [ -n "$_BWIMC_Q" ] && [ "$_BWIMC_ESC" = 0 ]; then
                _bwimc_quote_run "$line" "$i" dq
                if [ "$_BWIMC_RUN" -gt 0 ]; then
                    run="${line:$i:$_BWIMC_RUN}"
                    [ "$nl" -eq 0 ] || ncode+="${run}"
                    prev="${run: -1}"; _BWIMC_ACT=0; _BWIMC_DL=0
                    i=$((i+_BWIMC_RUN)); continue
                fi
            fi
            if [ "$i" -ge "$_we" ] || [ "$i" -lt "$_wb" ]; then _wb=$i; _ww="${line:$i:264}"; _we=$((i+256)); fi
            c="${_ww:$((i-_wb)):1}"
            if [ -n "$nest" ] && [ "$_BWIMC_Q" = '"' ] && [ "$_BWIMC_ESC" = 0 ] && [ "$c" = '$' ] \
               && [ "${_ww:$((i-_wb+1)):1}" = '(' ] && [ "${_ww:$((i-_wb+2)):1}" != '(' ]; then
                nl=$((nl+1)); pd[nl]=1; _BWIMC_Q=""; _BWIMC_DL=0
                prev='('; i=$((i+2)); continue
            fi
            _bwimc_scan_step "$c"
            [ "$nl" -eq 0 ] || ncode+="${c}"
            if [ "$nl" -gt 0 ] && [ "$_BWIMC_ACT" = 1 ]; then
                case "$c" in
                    '#'|'`') unsure=1 ;;
                    '(') pd[nl]=$((pd[nl]+1)) ;;
                    ')')
                        pd[nl]=$((pd[nl]-1))
                        if [ "${pd[nl]}" -eq 0 ]; then
                            nl=$((nl-1)); _BWIMC_Q='"'; prev="$c"; i=$((i+1)); continue
                        fi ;;
                esac
            fi
            if [ "$_BWIMC_ACT" = 1 ]; then
                case "$c" in
                    '#')
                        case "$prev" in
                            ''|' '|"$tab"|';'|'&'|'|'|'('|')') break ;;
                        esac
                        ;;
                    '<')
                        if [ "$active" = 0 ] && [ -z "$pend_term" ] && [ "$prev" != '<' ] \
                           && [ "${_ww:$((i-_wb+1)):1}" = '<' ] && [ "${_ww:$((i-_wb+2)):1}" != '<' ]; then
                            arith_pfx="${line:0:$i}"
                            arith_open=0; arith_scan="$arith_pfx"
                            while [[ "$arith_scan" == *'(('* ]]; do
                                arith_scan="${arith_scan#*((}"
                                arith_open=$((arith_open+1))
                            done
                            arith_close=0; arith_scan="$arith_pfx"
                            while [[ "$arith_scan" == *'))'* ]]; do
                                arith_scan="${arith_scan#*))}"
                                arith_close=$((arith_close+1))
                            done
                            if [ "$arith_open" -gt "$arith_close" ]; then
                                :
                            else
                            rest="${line:$((i+2))}"
                            if [[ "$rest" =~ ^(-)?[[:space:]]*(\"([A-Za-z_][A-Za-z0-9_]*)\"|\'([A-Za-z_][A-Za-z0-9_]*)\'|\\([A-Za-z_][A-Za-z0-9_]*)|([A-Za-z_][A-Za-z0-9_]*)) ]]; then
                                term="${BASH_REMATCH[3]}${BASH_REMATCH[4]}${BASH_REMATCH[5]}${BASH_REMATCH[6]}"
                                nopen=$((nopen+1)); [ -z "${BASH_REMATCH[6]}" ] || allq=0
                                if [ -n "${BASH_REMATCH[1]}" ]; then dashmode=1; else dashmode=0; fi
                                active=1
                                [[ "${line:0:$i}" =~ $gitmsg_re ]] || allgit=0
                            else
                                allgit=0
                            fi
                            fi
                        fi
                        ;;
                esac
            fi
            prev="$c"
            i=$((i+1))
        done
        if [ "$active" = 1 ] && [ "$_BWIMC_ESC" = 1 ]; then
            pend_term="$term"
            pend_dash="$dashmode"
            active=0
        elif [ -n "$pend_term" ] && [ "$_BWIMC_ESC" != 1 ]; then
            active=1
            term="$pend_term"
            dashmode="$pend_dash"
            pend_term=""
        fi
        [ "$active" = 1 ] || _bwimc_scan_step "$_BWIMC_NL"
        [ "$nl" -eq 0 ] || ncode+=""$'\n'
        out+="${line}"$'\n'
    done <<< "$text"
    if [ -n "$nest" ]; then
        # shellcheck disable=SC2016  # literal `${` is the glob pattern
        case "$ncode" in *'${'*) unsure=1 ;; esac
        [[ ! "$ncode" =~ (^|[^A-Za-z0-9_])(case|esac)([^A-Za-z0-9_]|$) ]] || unsure=1
        if [ "$unsure" = 1 ] || [ "$nl" -ne 0 ] || [ "$active" = 1 ] || [ -n "$pend_term" ]; then
            _bwimc_blank_heredocs "$text"
            return
        fi
    fi
    if [ "$active" = 1 ] || [ -n "$pend_term" ]; then
        _bwimc_deny "unresolved-heredoc" "<<${term:-$pend_term} (terminator not found)" "" ""
    fi
    printf '%s' "$out"
    if [ -n "$nest" ] && [ "$nopen" -gt 0 ] && [ "$allq" -ne 0 ] && [ "$allgit" -ne 0 ] && [ -z "$_BWIMC_Q" ]; then
        local _bsnl=$'\\\n' _joined _flat
        _joined="${text//"$_bsnl"/}"
        _flat="${_joined//<</}"
        [ $(( (${#_joined} - ${#_flat}) / 2 )) -ne "$nopen" ] || return 7
    fi
    return 0
}

_BWIMC_PIPE=$'\002'
_bwimc_sp_pipe=0
_bwimc_simple() {
    local LC_ALL=C
    case "$1" in
        *[\'\"\\$'\r\v\f']*|*[$'\200'-$'\377']*) return 1 ;;
    esac
    return 0
}
_BWIMC_KW_RE='(^|[[:space:];|])(!|time|coproc|if|then|elif|else|fi|while|until|for|select|case|esac|do|done|function|\{|\}|\[\[|\]\])([[:space:];|]|$)'
_bwimc_text_untrusted() {
    local _ww="" _wb=0 _we=0
    local text="$1" i=0 c w="" wq=0 prevact="" nx act
    local len=${#text}
    if _bwimc_simple "$text"; then
        case "$text" in
            *[\(\)\&]*) ;;
            *) [[ $text =~ $_BWIMC_KW_RE ]] && return 0; return 1 ;;
        esac
    fi
    _bwimc_scan_init
    while [ "$i" -lt "$len" ]; do
        if [ -n "$_BWIMC_Q" ] && [ "$_BWIMC_ESC" = 0 ]; then
            _bwimc_quote_run "$text" "$i"
            if [ "$_BWIMC_RUN" -gt 0 ]; then
                wq=1; prevact=""; _BWIMC_ACT=0; _BWIMC_DL=0
                i=$((i+_BWIMC_RUN)); continue
            fi
        fi
        if [ -z "$_BWIMC_Q" ] && [ "$_BWIMC_ESC" = 0 ]; then
            _bwimc_plain_run text "$i" nb
            if [ "$_BWIMC_RUN" -gt 0 ]; then
                w+="${_BWIMC_RUNTXT}"; prevact="${_BWIMC_RUNTXT: -1}"
                _BWIMC_ACT=1; _BWIMC_DL=0; i=$((i+_BWIMC_RUN)); continue
            fi
        fi
        if [ "$i" -ge "$_we" ] || [ "$i" -lt "$_wb" ]; then _wb=$i; _ww="${text:$i:264}"; _we=$((i+256)); fi
        c="${_ww:$((i-_wb)):1}"
        _bwimc_scan_step "$c"
        act="$_BWIMC_ACT"
        if [ "$act" = 1 ]; then
            case "$c" in
                '('|')') return 0 ;;
                '&')
                    nx="${_ww:$((i-_wb+1)):1}"
                    case "$prevact$nx" in
                        '>'*|'<'*|*'>'|'&'*|*'&') ;;
                        *) return 0 ;;
                    esac
                    ;;
            esac
            case "$c" in
                [[:space:]]|';'|'&'|'|'|"$_BWIMC_NL")
                    if [ "$wq" = 0 ]; then
                        case "$w" in
                            '!'|time|coproc|if|then|elif|else|"fi"|while|until|for|select|"case"|"esac"|do|"done"|function|'{'|'}'|'[['|']]') return 0 ;;
                        esac
                    fi
                    w=""; wq=0
                    ;;
                *) w+="${c}" ;;
            esac
            prevact="$c"
        else
            wq=1; prevact=""
        fi
        i=$((i+1))
    done
    if [ "$wq" = 0 ]; then
        case "$w" in
            '!'|time|coproc|if|then|elif|else|"fi"|while|until|for|select|"case"|"esac"|do|"done"|function|'{'|'}'|'[['|']]') return 0 ;;
        esac
    fi
    return 1
}
_bwimc_drop_quotes() {
    local LC_ALL=C
    _bwimc_dq=${1//\"/}
    _bwimc_dq=${_bwimc_dq//\'/}
    _bwimc_dq=${_bwimc_dq//\`/}
}
_bwimc_nonblank() {
    local LC_ALL=C
    [[ $1 == *[![:space:]]* ]]
}
_bwimc_count_stubs() {
    _BWIMC_CNT=0
    case "$1" in *$'\001'*) ;; *) return 0 ;; esac
    local _cs_t="$1" _cs_n=${#1} _cs_i=0 _cs_w
    while [ "$_cs_i" -lt "$_cs_n" ]; do
        _cs_w="${_cs_t:$_cs_i:128}"
        _cs_w="${_cs_w//[!$'\001']/}"
        _BWIMC_CNT=$((_BWIMC_CNT+${#_cs_w}))
        _cs_i=$((_cs_i+128))
    done
}
_bwimc_split_emit() {
    if [ "$_bwimc_sp_pipe" = 1 ] && [[ $1 == *[![:space:]]* ]]; then
        printf '%s%s\n' "$_BWIMC_PIPE" "$1"
    else
        printf '%s\n' "$1"
    fi
}
_bwimc_is_colon() {
    local v="${1#"$_BWIMC_PIPE"}"
    [[ $v =~ ^[[:space:]]*:[[:space:]]*$ ]]
}
_bwimc_clause_unpipe() {
    local _v="${!1}"
    case "$_v" in
        "$_BWIMC_PIPE"*) _bwimc_clause_piped=1; printf -v "$1" '%s' "${_v#"$_BWIMC_PIPE"}" ;;
        *) _bwimc_clause_piped=0 ;;
    esac
}
_bwimc_arith_end() {
    local t="$1" j=$(($2 + 2)) d=2 n=${#1} ch
    while [ "$j" -lt "$n" ]; do
        ch="${t:$j:1}"
        case "$ch" in
            '(') [ "${t:$((j-1)):1}" != '$' ] || return 1; d=$((d+1)) ;;
            ')')
                d=$((d-1))
                if [ "$d" -eq 1 ]; then
                    [ "${t:$((j+1)):1}" = ')' ] || return 1
                    _BWIMC_AE=$((j+1)); return 0
                fi ;;
            "'"|'"'|\\|'`'|';'|'&'|'|'|$'\001'|$'\005'|$'\n') return 1 ;;
        esac
        j=$((j+1))
    done
    return 1
}
_bwimc_strip_assign() {
    local t="$1" n=${#1} i=0 j c d bt st pd
    _BWIMC_SA="$t"
    while :; do
        while [ "$i" -lt "$n" ] && { [ "${t:$i:1}" = ' ' ] || [ "${t:$i:1}" = $'\t' ]; }; do i=$((i+1)); done
        j=$i
        case "${t:$j:1}" in [A-Za-z_]) ;; *) return 0 ;; esac
        while [ "$j" -lt "$n" ]; do case "${t:$j:1}" in [A-Za-z0-9_]) j=$((j+1)) ;; *) break ;; esac; done
        if [ "${t:$j:1}" = '[' ]; then
            d=0
            while [ "$j" -lt "$n" ]; do
                c="${t:$j:1}"
                case "$c" in '[') d=$((d+1)) ;; ']') d=$((d-1)) ;; "'"|'"'|\\|'`'|$'\n') return 0 ;; esac
                j=$((j+1))
                [ "$d" -gt 0 ] || break
            done
            [ "$d" -eq 0 ] || return 0
        fi
        [ "${t:$j:1}" != '+' ] || j=$((j+1))
        [ "${t:$j:1}" = '=' ] || return 0
        j=$((j+1)); st=""; bt=0; pd=0
        _bwimc_scan_init
        while [ "$j" -lt "$n" ]; do
            c="${t:$j:1}"
            _bwimc_scan_step "$c"
            if [ "$_BWIMC_ACT" = 1 ]; then
                case "$c" in
                    ' '|$'\t') [ -n "$st" ] || [ "$bt" = 1 ] || break ;;
                    '(') st=")$st" ;;
                    '{') [ "$pd" = 0 ] || st="}$st" ;;
                    ')'|'}') [ "${st:0:1}" != "$c" ] || st="${st:1}" ;;
                    '`') bt=$((1 - bt)) ;;
                esac
                if [ "$c" = '$' ] && [ "$pd" = 0 ]; then pd=1; else pd=0; fi
            else
                pd=0
            fi
            j=$((j+1))
        done
        if [ -n "$_BWIMC_Q" ] || [ -n "$st" ] || [ "$bt" = 1 ]; then return 0; fi
        i=$j
        _BWIMC_SA="${t:$i}"
    done
}
_BWIMC_BSNL=$'\\\n'
_bwimc_brace_end() {
    local text="$1" j="$2" len=${#1} op="$3" cl=']' d=1 ch sq se sa
    [ "$op" != '{' ] || cl='}'
    _bwimc_scan_init
    while [ "$j" -lt "$len" ]; do
        ch="${text:$j:1}"
        if [ "$ch" = '$' ] && [ "${text:$((j+1)):1}" = '(' ] && [ "$_BWIMC_ESC" != 1 ] \
           && [ "$_BWIMC_Q" != "'" ] && [ "$_BWIMC_Q" != A ]; then
            sq="$_BWIMC_Q"; se="$_BWIMC_ESC"; sa="$_BWIMC_ACT"
            _bwimc_subst_paren_end "$text" $((j+2))
            _BWIMC_Q="$sq"; _BWIMC_ESC="$se"; _BWIMC_ACT="$sa"; _BWIMC_DL=0
            j=$((_BWIMC_PEND+1)); continue
        fi
        _bwimc_scan_step "$ch"
        if [ "$_BWIMC_ACT" = 1 ]; then
            case "$ch" in
                "$cl") d=$((d-1)); [ "$d" -gt 0 ] || break ;;
                '[') [ "$op" != '[' ] || d=$((d+1)) ;;
                '$')
                    if [ "$op" = '{' ] && [ "$_BWIMC_DL" = 1 ] && [ "${text:$((j+1)):1}" = '{' ]; then
                        _bwimc_scan_step '{'; d=$((d+1)); j=$((j+2)); continue
                    fi ;;
            esac
        fi
        j=$((j+1))
    done
    _BWIMC_PEND=$j
}
_bwimc_assign_flat() {
    local t="$1" n=${#1} i=0 c o="" sq se sa st
    _BWIMC_AF="$t"; _BWIMC_AF_CLEAN=1
    # shellcheck disable=SC2016  # literal `$((` is the glob pattern
    case "$t" in *'$(('*|*'=('*|*'${'*|*'$['*|*"$_BWIMC_BSNL"*) ;; *) return 0 ;; esac
    _bwimc_scan_init
    while [ "$i" -lt "$n" ]; do
        if [ -n "$_BWIMC_Q" ] && [ "$_BWIMC_ESC" = 0 ]; then
            _bwimc_quote_run "$t" "$i" dq
            if [ "$_BWIMC_RUN" -gt 0 ]; then
                o+="${t:$i:$_BWIMC_RUN}"; _BWIMC_ACT=0; _BWIMC_DL=0
                i=$((i+_BWIMC_RUN)); continue
            fi
        fi
        c="${t:$i:1}"
        if [ "$_BWIMC_ESC" != 1 ] && [ "$_BWIMC_Q" != "'" ] && [ "$_BWIMC_Q" != A ]; then
            if [ "$c" = "\\" ] && [ "${t:$((i+1)):1}" = "$_BWIMC_NL" ]; then
                _BWIMC_AF_CLEAN=0; i=$((i+2)); continue
            fi
            st=-1
            if [ "$c" = '$' ] && [ "${t:$((i+1)):2}" = '((' ]; then
                st=$((i+2))
            elif [ "$c" = '(' ] && [ -z "$_BWIMC_Q" ] && [ "${o:$((${#o}-1))}" = '=' ] \
                 && [[ "${o:$((${#o} > 64 ? ${#o} - 64 : 0))}" =~ (^|[^A-Za-z0-9_])[A-Za-z_][A-Za-z0-9_]*\+?=$ ]]; then
                st=$((i+1))
            fi
            if [ "$st" -ge 0 ]; then
                sq="$_BWIMC_Q"; se="$_BWIMC_ESC"; sa="$_BWIMC_ACT"
                _bwimc_subst_paren_end "$t" "$st"
                _BWIMC_Q="$sq"; _BWIMC_ESC="$se"; _BWIMC_ACT="$sa"; _BWIMC_DL=0
                [ "$_BWIMC_PEND" -lt "$n" ] || return 0
                _BWIMC_AF_CLEAN=0; o+="0"; i=$((_BWIMC_PEND+1)); continue
            fi
            if [ "$c" = '$' ] && [ "$_BWIMC_DL" != 1 ] && { [ "${t:$((i+1)):1}" = '{' ] || [ "${t:$((i+1)):1}" = '[' ]; }; then
                sq="$_BWIMC_Q"; se="$_BWIMC_ESC"; sa="$_BWIMC_ACT"
                _bwimc_brace_end "$t" $((i+2)) "${t:$((i+1)):1}"
                _BWIMC_Q="$sq"; _BWIMC_ESC="$se"; _BWIMC_ACT="$sa"; _BWIMC_DL=0
                if [ "$_BWIMC_PEND" -lt "$n" ] && [ "$sq" = '"' ] \
                   && case "${t:$i:$((_BWIMC_PEND - i + 1))}" in *[\'\"\`]*) true ;; *) false ;; esac; then
                    _BWIMC_AF_CLEAN=0
                elif [ "$_BWIMC_PEND" -lt "$n" ]; then
                    # shellcheck disable=SC2016
                    case "${t:$i:3}" in
                        '${ '|'${'$'\t'|'${'"$_BWIMC_NL"|'${|')
                            st=$((i+2)); [ "${t:$st:1}" != '|' ] || st=$((st+1))
                            _BWIMC_AF_CLEAN=0
                            o+="\$(${t:$st:$((_BWIMC_PEND - st))})"; i=$((_BWIMC_PEND+1)); continue ;;
                    esac
                    case "${t:$i:$((_BWIMC_PEND - i + 1))}" in
                        *[\|\;\&\(\)\<\>]*|*"$_BWIMC_NL"*)
                            case "${t:$i:$((_BWIMC_PEND - i + 1))}" in
                                *[\'\"\\\(\)\#\`]*|*"$_BWIMC_NL"*) _BWIMC_AF_CLEAN=0 ;;
                            esac
                            o+="\$_"; i=$((_BWIMC_PEND+1)); continue ;;
                    esac
                else
                    _BWIMC_AF_CLEAN=0
                    case "${t:$i}" in
                        *[\|\;\&\(\)\<\>]*|*"$_BWIMC_NL"*)
                            _bwimc_strip_comments "$t"
                            [ "$_BWIMC_NC" != "$t" ] || _bwimc_deny "unclosed-expansion" "${t:$i:40}" "" ""
                            _BWIMC_Q="$sq"; _BWIMC_ESC="$se"; _BWIMC_ACT="$sa"; _BWIMC_DL=0 ;;
                    esac
                fi
            fi
        fi
        _bwimc_scan_step "$c"
        o+="$c"; i=$((i+1))
    done
    _BWIMC_AF="$o"
}
_BWIMC_FM_RE='^[[:space:]]*[A-Za-z0-9_./:,+@%-]+([[:space:]]+[A-Za-z0-9_./:,+@%-]+)*[[:space:]]*$'
_BWIMC_FM_RW=' if then else elif fi do done case esac while until for select function in coproc export unset declare typeset readonly local alias unalias set shopt source . eval exec builtin enable hash trap '
_BWIMC_FM_GITRO=' log status diff show rev-parse ls-files describe blame shortlog cat-file rev-list '
_bwimc_flat_mask() {
    local _ww="" _wb=0 _we=0
    local t="$_BWIMC_AF" n=${#_BWIMC_AF} i=0 c o="" seg="" prev="" w sl keep g
    [ "$_BWIMC_AF_CLEAN" = 1 ] || return 0
    _tolower_ascii "$1"
    # shellcheck disable=SC2016
    case "$_TOLOWER_OUT" in *'#'*|*'<<'*|*'`'*|*cd*|*pushd*|*popd*) return 0 ;; esac
    _bwimc_scan_init
    while [ "$i" -le "$n" ]; do
        if [ "$i" -ge "$_we" ] || [ "$i" -lt "$_wb" ]; then _wb=$i; _ww="${t:$i:264}"; _we=$((i+256)); fi
        c="${_ww:$((i-_wb)):1}"
        if [ "$i" -lt "$n" ]; then
            _bwimc_scan_step "$c"
            if [ "$_BWIMC_ACT" != 1 ] || [ -n "$_BWIMC_Q" ]; then
                seg+="$c"; i=$((i+1)); continue
            fi
            case "$c$prev" in
                ';'*|'&'[!\<\>]|'&'|'|'[!\>]|'|'|"$_BWIMC_NL"*) ;;
                *)
                    [[ "$c" =~ [[:space:]] ]] || prev="$c"; seg+="$c"; i=$((i+1))
                    _bwimc_plain_run t "$i"
                    if [ "$_BWIMC_RUN" -gt 0 ]; then
                        seg+="${_BWIMC_RUNTXT}"; i=$((i+_BWIMC_RUN)); _BWIMC_DL=0; _BWIMC_ACT=1
                        [ -z "$_BWIMC_RUNLAST" ] || prev="$_BWIMC_RUNLAST"
                    fi
                    continue ;;
            esac
        fi
        keep=1
        if [[ "$seg" =~ $_BWIMC_FM_RE ]]; then
            _tolower_ascii "$seg"; sl="$_TOLOWER_OUT"; keep=0
            g=0
            case "$sl" in *git*) g=1 ;; esac
            for w in $sl; do
                case "$_BWIMC_FM_RW" in *" $w "*) keep=1 ;; esac
            done
            if [ "$g" = 1 ]; then
                for w in $seg; do
                    case "$g" in
                        1) _tolower_ascii "$w"; [ "$_TOLOWER_OUT" = git ] && g=2 || keep=1 ;;
                        2) case "$w" in
                               -C) g=3 ;;
                               --no-pager|-P|-p) ;;
                               *) case "$_BWIMC_FM_GITRO" in *" $w "*) g=4 ;; *) keep=1 ;; esac ;;
                           esac ;;
                        3) g=2 ;;
                    esac
                done
            fi
            [ "$g" = 0 ] || [ "$g" = 4 ] || keep=1
        fi
        if [ "$keep" = 1 ]; then o+="$seg"; else o="$o :"; fi
        o+="$c"; seg=""; prev="$c"; i=$((i+1))
    done
    _BWIMC_AF="$o"
}
_BWIMC_ARMVERB_RE='^([^[:space:]]*/)?(sed|eval|bash|sh|zsh|dash|ksh|install|rsync|dd|cp|mv|rm|touch|truncate|tar|gtar|bsdtar|ln|git)(\.exe)?$'
_BWIMC_ARMVERB_RE="$_BWIMC_ARMVERB_RE|^([^[:space:]]*/)?(cpio|bsdcpio|unzip)\$"
_bwimc_sp_word() {
    _BWIMC_SPT="${_BWIMC_SPT#"${_BWIMC_SPT%%[![:space:]]*}"}"
    _BWIMC_SPW="${_BWIMC_SPT%%[[:space:]]*}"
    _BWIMC_SPU="$_BWIMC_SPW"
    case "$_BWIMC_SPW" in *[\'\"\\]*) ;; *) return 0 ;; esac
    local t="$_BWIMC_SPT" n=${#_BWIMC_SPT} i=0 j c u="" q
    while [ "$i" -lt "$n" ]; do
        c="${t:$i:1}"
        case "$c" in
            [[:space:]]) break ;;
            \\) u="$u${t:$((i+1)):1}"; i=$((i+2)); continue ;;
            \')
                q="${t:$((i+1))}"
                case "$q" in *\'*) ;; *) _BWIMC_SPBAD=1; i=$n; break ;; esac
                q="${q%%\'*}"; u+="$q"; i=$((i+2+${#q})); continue ;;
            \"|\$)
                if [ "$c" = '$' ]; then
                    [ "${t:$((i+1)):1}" = "'" ] || { u+="$c"; i=$((i+1)); continue; }
                    i=$((i+1)); q="'"
                else
                    q='"'
                fi
                j=$((i+1))
                while [ "$j" -lt "$n" ]; do
                    c="${t:$j:1}"
                    if [ "$c" = "\\" ]; then
                        if [ "$q" = "'" ]; then u="$u\$"; else u="$u${t:$((j+1)):1}"; fi
                        j=$((j+2)); continue
                    fi
                    [ "$c" != "$q" ] || break
                    u+="$c"; j=$((j+1))
                done
                if [ "$j" -ge "$n" ]; then _BWIMC_SPBAD=1; i=$n; break; fi
                i=$((j+1)); continue ;;
        esac
        u+="$c"; i=$((i+1))
    done
    _BWIMC_SPW="${t:0:$i}"; _BWIMC_SPU="$u"
}
_bwimc_sp_dir() {
    if [ -z "$_BWIMC_SPDIR" ]; then _BWIMC_SPDIR="$1"; else _BWIMC_SPDIR='$'; fi
}
_bwimc_sp_root() {
    if [ -z "$_BWIMC_SPROOT" ]; then _BWIMC_SPROOT="$1"; else _BWIMC_SPROOT='$'; fi
}
_bwimc_sp_opts() {
    local w wr nm k ch
    while :; do
        _bwimc_sp_word; w="$_BWIMC_SPU"; wr="$_BWIMC_SPW"
        case "$w" in
            --) _BWIMC_SPT="${_BWIMC_SPT:${#wr}}"; return 0 ;;
            --*)
                nm="${w#--}"; nm="${nm%%=*}"
                case " $6 " in *" $nm "*) return 1 ;; esac
                case " $5 " in
                    *" $nm "*)
                        [ "$nm" != "${10:-}" ] || _bwimc_sp_dir '$'
                        _BWIMC_SPT="${_BWIMC_SPT:${#wr}}"; continue ;;
                esac
                case " $4 " in *" $nm "*) ;; *) return 2 ;; esac
                _BWIMC_SPT="${_BWIMC_SPT:${#wr}}"
                case "$w" in
                    *=*) [ "$nm" != "${8:-}" ] || _bwimc_sp_dir "${w#*=}"
                         [ "$nm" != "${12:-}" ] || _bwimc_sp_root "${w#*=}" ;;
                    *) _bwimc_sp_word; _BWIMC_SPT="${_BWIMC_SPT:${#_BWIMC_SPW}}"
                       [ "$nm" != "${8:-}" ] || _bwimc_sp_dir "$_BWIMC_SPU"
                       [ "$nm" != "${12:-}" ] || _bwimc_sp_root "$_BWIMC_SPU" ;;
                esac
                ;;
            -?*)
                k=1
                while [ "$k" -lt "${#w}" ]; do
                    ch="${w:$k:1}"
                    case "$3" in *"$ch"*) return 1 ;; esac
                    case "$1" in
                        *"$ch"*)
                            if [ "$((k+1))" -eq "${#w}" ]; then
                                _BWIMC_SPT="${_BWIMC_SPT:${#wr}}"; _bwimc_sp_word; wr="$_BWIMC_SPW"
                                [ "$ch" != "${7:-}" ] || _bwimc_sp_dir "$_BWIMC_SPU"
                                [ "$ch" != "${11:-}" ] || _bwimc_sp_root "$_BWIMC_SPU"
                            else
                                [ "$ch" != "${7:-}" ] || _bwimc_sp_dir "${w:$((k+1))}"
                                [ "$ch" != "${11:-}" ] || _bwimc_sp_root "${w:$((k+1))}"
                            fi
                            break ;;
                    esac
                    case "$2" in *"$ch"*) ;; *) return 2 ;; esac
                    [ "$ch" != "${9:-}" ] || _bwimc_sp_dir '$'
                    k=$((k+1))
                done
                _BWIMC_SPT="${_BWIMC_SPT:${#wr}}"
                ;;
            *) return 0 ;;
        esac
    done
}
_bwimc_strip_prefix() {
    local n=${#1} w wl r
    _bwimc_strip_assign "$1"
    _BWIMC_SPT="$_BWIMC_SA"; _BWIMC_SP0="$_BWIMC_SA"; _BWIMC_SPDIR=''; _BWIMC_SPROOT=''; _BWIMC_SPBAD=0
    while :; do
        _bwimc_sp_word; w="$_BWIMC_SPW"
        _tolower_ascii "${_BWIMC_SPU##*/}"; wl="${_TOLOWER_OUT%.exe}"
        r=0
        case "$w" in
            '{'|'!'|if|then|elif|else|while|until|do)
                _BWIMC_SPT="${_BWIMC_SPT:${#w}}"
                _bwimc_strip_assign "$_BWIMC_SPT"; _BWIMC_SPT="$_BWIMC_SA"; continue ;;
            time)
                _BWIMC_SPT="${_BWIMC_SPT:4}"; _bwimc_sp_word
                case "$_BWIMC_SPW" in -p) _BWIMC_SPT="${_BWIMC_SPT:2}"; _bwimc_sp_word ;; esac
                case "$_BWIMC_SPW" in --) _BWIMC_SPT="${_BWIMC_SPT:2}" ;; esac
                _bwimc_strip_assign "$_BWIMC_SPT"; _BWIMC_SPT="$_BWIMC_SA"; continue ;;
        esac
        case "$wl" in
            command) _BWIMC_SPT="${_BWIMC_SPT:${#w}}"; _bwimc_sp_opts '' p vV '' '' '' || r=$? ;;
            exec) _BWIMC_SPT="${_BWIMC_SPT:${#w}}"; _bwimc_sp_opts a cl '' '' '' '' || r=$? ;;
            nohup) _BWIMC_SPT="${_BWIMC_SPT:${#w}}"; _bwimc_sp_opts '' '' '' '' '' 'help version' || r=$? ;;
            chrt|taskset|ionice) _BWIMC_SPT="${_BWIMC_SPT:${#w}}"; r=2 ;;
            nice)
                _BWIMC_SPT="${_BWIMC_SPT:${#w}}"; _bwimc_sp_word
                case "$_BWIMC_SPW" in -[0-9]*|--[0-9]*) _BWIMC_SPT="${_BWIMC_SPT:${#_BWIMC_SPW}}" ;; esac
                _bwimc_sp_opts n '' '' adjustment '' 'help version' || r=$? ;;
            timeout)
                _BWIMC_SPT="${_BWIMC_SPT:${#w}}"
                _bwimc_sp_opts ks fpv '' 'kill-after signal' 'foreground preserve-status verbose' 'help version' || r=$?
                if [ "$r" = 0 ]; then _bwimc_sp_word; _BWIMC_SPT="${_BWIMC_SPT:${#_BWIMC_SPW}}"; fi ;;
            stdbuf) _BWIMC_SPT="${_BWIMC_SPT:${#w}}"; _bwimc_sp_opts ioe '' '' 'input output error' '' 'help version' || r=$? ;;
            env|sudo)
                _BWIMC_SPT="${_BWIMC_SPT:${#w}}"
                while :; do
                    if [ "$wl" = env ]; then
                        _bwimc_sp_opts uCa i0v S 'unset chdir argv0' 'ignore-environment null debug block-signal default-signal ignore-signal list-signal-handling' 'split-string help version' C chdir || r=$?
                    else
                        _bwimc_sp_opts ugpChDrRtTU AbEHiKknPSsB lVve 'user group host prompt close-from chdir role type command-timeout other-user chroot' 'askpass background preserve-env set-home login non-interactive preserve-groups stdin shell reset-timestamp bell' 'list version validate remove-timestamp edit help' D chdir i login R chroot || r=$?
                    fi
                    [ "$r" = 0 ] || break
                    _bwimc_sp_word
                    case "$_BWIMC_SPU" in
                        -) _BWIMC_SPT="${_BWIMC_SPT:${#_BWIMC_SPW}}" ;;
                        [A-Za-z_]*=*) _BWIMC_SPT="${_BWIMC_SPT:${#_BWIMC_SPW}}" ;;
                        *) break ;;
                    esac
                done ;;
            chroot)
                _BWIMC_SPT="${_BWIMC_SPT:${#w}}"
                _bwimc_sp_opts '' '' '' 'groups userspec' 'skip-chdir' 'help version' '' '' '' skip-chdir || r=$?
                if [ "$r" = 0 ]; then
                    _bwimc_sp_word; _BWIMC_SPT="${_BWIMC_SPT:${#_BWIMC_SPW}}"
                    _bwimc_sp_root "$_BWIMC_SPU"; _bwimc_sp_dir /
                fi ;;
            *) break ;;
        esac
        if [ "$_BWIMC_SPBAD" = 1 ]; then
            break
        elif [ "$r" = 1 ]; then
            break
        elif [ "$r" = 2 ]; then
            case "$wl" in env|sudo|chroot) _bwimc_sp_dir '$' ;; esac
            case "$wl" in sudo|chroot) _bwimc_sp_root '$' ;; esac
            w="$_BWIMC_SPT"
            while _bwimc_sp_word; [ -n "$_BWIMC_SPW" ]; do
                _tolower_ascii "$_BWIMC_SPU"
                [[ "$_TOLOWER_OUT" =~ $_BWIMC_ARMVERB_RE ]] && break
                _BWIMC_SPT="${_BWIMC_SPT:${#_BWIMC_SPW}}"
            done
            [ -n "$_BWIMC_SPW" ] || _BWIMC_SPT="$w"
            break
        fi
    done
    if [ "$_BWIMC_SPBAD" = 1 ]; then
        _BWIMC_SPT="$_BWIMC_SP0"
        while :; do
            _BWIMC_SPT="${_BWIMC_SPT#"${_BWIMC_SPT%%[![:space:]]*}"}"
            w="${_BWIMC_SPT%%[[:space:]]*}"
            [ -n "$w" ] || { _BWIMC_SPT="$_BWIMC_SP0"; break; }
            wl="${w//[\'\"\\]/}"; wl="${wl#\$}"
            _tolower_ascii "$wl"
            [[ "$_TOLOWER_OUT" =~ $_BWIMC_ARMVERB_RE ]] && break
            _BWIMC_SPT="${_BWIMC_SPT:${#w}}"
        done
    fi
    _BWIMC_SP="${1:$((n - ${#_BWIMC_SPT}))}"
}
_bwimc_split_clauses() {
    local _ww="" _wb=0 _we=0
    local text="$1" skel="${2:-}"
    local i=0 len=${#text} c clause="" prevact="" run pend=() np=0 k
    _bwimc_sp_pipe=0
    ! _bwimc_text_untrusted "$text" || _bwimc_sp_pipe=1
    if _bwimc_simple "$text"; then
        case "$text" in
            *[\|\&\(\)]*) ;;
            *)
                local _sep=$';\n'
                while :; do
                    case "$text" in
                        *["$_sep"]*) _bwimc_split_emit "${text%%["$_sep"]*}"; text="${text#*["$_sep"]}" ;;
                        *) _bwimc_split_emit "$text"; return 0 ;;
                    esac
                done ;;
        esac
    fi
    _bwimc_scan_init
    while [ "$i" -lt "$len" ]; do
        if [ -n "$_BWIMC_Q" ] && [ "$_BWIMC_ESC" = 0 ]; then
            _bwimc_quote_run "$text" "$i"
            if [ "$_BWIMC_RUN" -gt 0 ]; then
                run="${text:$i:$_BWIMC_RUN}"
                if [ "$_BWIMC_NLENC" = 1 ]; then run="${run//"$_BWIMC_NL"/$'\006'}"; fi
                clause+="${run}"
                prevact=""; _BWIMC_ACT=0; _BWIMC_DL=0
                i=$((i+_BWIMC_RUN)); continue
            fi
        fi
        if [ -z "$_BWIMC_Q" ] && [ "$_BWIMC_ESC" = 0 ]; then
            _bwimc_plain_run text "$i"
            if [ "$_BWIMC_RUN" -gt 0 ]; then
                clause+="${_BWIMC_RUNTXT}"; prevact="${_BWIMC_RUNTXT: -1}"
                _BWIMC_ACT=1; _BWIMC_DL=0; i=$((i+_BWIMC_RUN)); continue
            fi
        fi
        if [ "$i" -ge "$_we" ] || [ "$i" -lt "$_wb" ]; then _wb=$i; _ww="${text:$i:264}"; _we=$((i+256)); fi
        c="${_ww:$((i-_wb)):1}"
        _bwimc_scan_step "$c"
        if [ "$_BWIMC_ACT" = 1 ]; then
            case "$c" in
                '|')
                    if [ "$prevact" = '>' ]; then
                        clause+="${c}"
                    else
                        pend[np]="$clause"; np=$((np+1)); clause=""
                        [ "$prevact" = '|' ] || [ "${_ww:$((i-_wb+1)):1}" = '|' ] || _bwimc_sp_pipe=1
                        for ((k=0; k<np; k++)); do _bwimc_split_emit "${pend[k]}"; done
                        pend=(); np=0; _bwimc_sp_pipe=1
                    fi
                    ;;
                '&')
                    pend[np]="$clause"; np=$((np+1)); clause=""
                    if [ "$prevact" != '>' ] && [ "$prevact" != '<' ] && [ "${_ww:$((i-_wb+1)):1}" != '>' ]; then
                        for ((k=0; k<np; k++)); do _bwimc_split_emit "${pend[k]}"; done
                        pend=(); np=0
                    fi
                    ;;
                ';'|"$_BWIMC_NL")
                    pend[np]="$clause"; np=$((np+1)); clause=""
                    for ((k=0; k<np; k++)); do _bwimc_split_emit "${pend[k]}"; done
                    pend=(); np=0
                    ;;
                '(')
                    if [ -n "$skel" ] && [ "$prevact" = '$' ] && { [ "${_ww:$((i-_wb+1)):1}" = $'\001' ] || [ "${_ww:$((i-_wb+1)):1}" = $'\005' ]; }; then
                        clause+="${c}"
                    elif [ "$prevact" = '$' ] && [ "${_ww:$((i-_wb+1)):1}" = '(' ] && _bwimc_arith_end "$text" "$i"; then
                        clause+="${text:$i:$((_BWIMC_AE - i + 1))}"
                        i=$((_BWIMC_AE + 1)); prevact=')'; continue
                    else
                        pend[np]="$clause"; np=$((np+1)); clause=""
                    fi
                    ;;
                *) clause+="${c}" ;;
            esac
        elif [ "$c" = "$_BWIMC_NL" ] && [ -n "$_BWIMC_Q" ] && [ "$_BWIMC_NLENC" = 1 ]; then
            clause+=""$'\006'
        else
            clause+="${c}"
        fi
        if [ "$_BWIMC_ACT" = 1 ]; then prevact="$c"; else prevact=""; fi
        i=$((i+1))
    done
    pend[np]="$clause"; np=$((np+1))
    for ((k=0; k<np; k++)); do _bwimc_split_emit "${pend[k]}"; done
}

_bwimc_tokenize() {
    local _ww="" _wb=0 _we=0
    local text="$1"
    local i=0 len=${#text} c tok="" have=0
    if _bwimc_simple "$text"; then
        local -a _tk=()
        local IFS=$' \t\n\r\v\f'
        read -r -d '' -a _tk <<< "$text" || true # swallow-ok: read -d '' returns 1 at end of input
        [ "${#_tk[@]}" -eq 0 ] || printf '%s\n' "${_tk[@]}"
        return 0
    fi
    _bwimc_scan_init
    while [ "$i" -lt "$len" ]; do
        if [ -n "$_BWIMC_Q" ] && [ "$_BWIMC_ESC" = 0 ]; then
            _bwimc_quote_run "$text" "$i"
            if [ "$_BWIMC_RUN" -gt 0 ]; then
                tok+="${text:$i:$_BWIMC_RUN}"; have=1
                _BWIMC_ACT=0; _BWIMC_DL=0
                i=$((i+_BWIMC_RUN)); continue
            fi
        fi
        if [ -z "$_BWIMC_Q" ] && [ "$_BWIMC_ESC" = 0 ]; then
            _bwimc_plain_run text "$i" nb
            if [ "$_BWIMC_RUN" -gt 0 ]; then
                tok+="${_BWIMC_RUNTXT}"; have=1
                _BWIMC_ACT=1; _BWIMC_DL=0; i=$((i+_BWIMC_RUN)); continue
            fi
        fi
        if [ "$i" -ge "$_we" ] || [ "$i" -lt "$_wb" ]; then _wb=$i; _ww="${text:$i:264}"; _we=$((i+256)); fi
        c="${_ww:$((i-_wb)):1}"
        _bwimc_scan_step "$c"
        if [ "$_BWIMC_ACT" = 1 ]; then
            case "$c" in
                [[:space:]])
                    if [ "$have" = 1 ]; then printf '%s\n' "$tok"; tok=""; have=0; fi
                    ;;
                *) tok+="${c}"; have=1 ;;
            esac
        else
            tok+="${c}"; have=1
        fi
        i=$((i+1))
    done
    [ "$have" = 1 ] && printf '%s\n' "$tok"
    return 0
}

_bwimc_space_before_redirects() {
    local _ww="" _wb=0 _we=0
    local text="$1"
    local out="" i=0 len=${#text} c prev="" prevact="" boundary=0 run _pr_tr
    local _bwimc_word_alldigit=1
    case "$text" in
        *[\<\>]*) ;;
        *) printf '%s' "$text"; return 0 ;;
    esac
    _bwimc_scan_init
    while [ "$i" -lt "$len" ]; do
        if [ -n "$_BWIMC_Q" ] && [ "$_BWIMC_ESC" = 0 ]; then
            _bwimc_quote_run "$text" "$i"
            if [ "$_BWIMC_RUN" -gt 0 ]; then
                run="${text:$i:$_BWIMC_RUN}"
                out+="${run}"; prev="${run: -1}"; prevact=""
                _bwimc_word_alldigit=0; _BWIMC_ACT=0; _BWIMC_DL=0
                i=$((i+_BWIMC_RUN)); continue
            fi
        fi
        if [ -z "$_BWIMC_Q" ] && [ "$_BWIMC_ESC" = 0 ]; then
            _bwimc_plain_run text "$i"
            if [ "$_BWIMC_RUN" -gt 0 ]; then
                run="${_BWIMC_RUNTXT}"; out+="${run}"; prev="${run: -1}"; prevact="$prev"
                _pr_tr="${run##*[!0-9]}"
                if [ "${#_pr_tr}" -lt "${#run}" ]; then
                    case "${run:$((${#run}-${#_pr_tr}-1)):1}" in
                        [[:space:]]) _bwimc_word_alldigit=1 ;;
                        *) _bwimc_word_alldigit=0 ;;
                    esac
                fi
                _BWIMC_ACT=1; _BWIMC_DL=0; i=$((i+_BWIMC_RUN)); continue
            fi
        fi
        if [ "$i" -ge "$_we" ] || [ "$i" -lt "$_wb" ]; then _wb=$i; _ww="${text:$i:264}"; _we=$((i+256)); fi
        c="${_ww:$((i-_wb)):1}"
        _bwimc_scan_step "$c"
        if [ "$_BWIMC_ACT" = 1 ] && [ "$c" = '>' ] && [ "$prevact" = '<' ]; then
            out+="${c}"
        elif [ "$_BWIMC_ACT" = 1 ] && { [ "$c" = '>' ] || [ "$c" = '<' ]; } \
             && [ "$prevact" = "$c" ]; then
            out+="${c}"
        elif [ "$_BWIMC_ACT" = 1 ] && { [ "$c" = '>' ] || [ "$c" = '<' ]; }; then
            boundary=0
            case "$prev" in '') boundary=1 ;; esac
            case "$prevact" in [[:space:]]) boundary=1 ;; esac
            if [ "$boundary" = 1 ] || [ "$_bwimc_word_alldigit" = 1 ]; then
                out+="${c}"
            else
                out+=" ${c}"
            fi
        else
            out+="${c}"
        fi
        if [ "$_BWIMC_ACT" = 1 ]; then
            case "$c" in
                [[:space:]]) _bwimc_word_alldigit=1 ;;
                [0-9]) : ;;
                *) _bwimc_word_alldigit=0 ;;
            esac
        else
            _bwimc_word_alldigit=0
        fi
        prev="$c"
        if [ "$_BWIMC_ACT" = 1 ]; then prevact="$c"; else prevact=""; fi
        i=$((i+1))
    done
    printf '%s' "$out"
}

_bwimc_expand_token_raw() {
    _bwimc_expand_token_raw_set "$1" || return 1
    printf '%s' "$_BWIMC_ETR"
}

_BWIMC_ETR=""
_bwimc_expand_token_raw_set() {
    _BWIMC_ETR=""
    local t="${1//$'\006'/$'\n'}"
    local Q="\"'"
    case "$t" in
        *"\$'"*) t=$(_bwimc_ansic_spans "$t") ;;
        *$'\016'*) t="${t//$'\016'/$'\016\016'}" ;;
    esac
    case "$t" in
        *[\"\']*) t=$(printf '%s' "$t" | sed -E "s/^[$Q]+//; s/[$Q]+\$//; s#/[$Q]+#/#g; s#[$Q]+/#/#g") ;;
    esac
    t="${t#"${t%%[![:space:]]*}"}"
    t="${t%"${t##*[![:space:]]}"}"
    [ -n "$t" ] || return 1
    # shellcheck disable=SC2088,SC2016
    [ "${_bwimc_home_taint:-0}" = 1 ] && case "$t" in
        '~'|'~/'*|'$HOME'|'$HOME/'*|'${HOME}'|'${HOME}/'*) return 1 ;;
    esac
    # shellcheck disable=SC2088,SC2016
    case "$t" in
        '~') t="${HOME:-}" ;;
        '~/'*) t="${HOME:-}/${t:2}" ;;
        '$HOME') t="${HOME:-}" ;;
        '$HOME/'*) t="${HOME:-}/${t:6}" ;;
        '${HOME}') t="${HOME:-}" ;;
        '${HOME}/'*) t="${HOME:-}/${t:8}" ;;
    esac
    [ -n "$t" ] || return 1
    _BWIMC_ETR="$t"
}

_bwimc_expand_token() {
    _bwimc_expand_token_set "$1" || return 1
    printf '%s' "$_BWIMC_ET"
}

_BWIMC_ET=""
_bwimc_expand_token_set() {
    _BWIMC_ET=""
    _bwimc_expand_token_raw_set "$1" || return 1
    case "$_BWIMC_ETR" in
        *'$'*|*'`'*|*'*'*|*'?'*|*'['*) return 1 ;;
    esac
    _bwimc_unsent_set "$_BWIMC_ETR"
    _BWIMC_ET="$_BWIMC_UNS"
}

_bwimc_unsent() {
    _bwimc_unsent_set "$1"
    printf '%s' "$_BWIMC_UNS"
}

_BWIMC_UNS=""
_bwimc_unsent_set() {
    local t="$1" o="" k=0 c
    case "$t" in *$'\016'*) : ;; *) _BWIMC_UNS="$t"; return 0 ;; esac
    while [ "$k" -lt "${#t}" ]; do
        c="${t:$k:1}"
        if [ "$c" = $'\016' ]; then
            k=$((k+1))
            case "${t:$k:1}" in
                d) c='$' ;; b) c='`' ;; q) c='"' ;; a) c="'" ;;
                e) c="\\" ;; s) c='*' ;; m) c='?' ;; l) c='[' ;;
                $'\016') c=$'\016' ;;
                *) c=$'\016'"${t:$k:1}" ;;
            esac
        fi
        o+="$c"; k=$((k+1))
    done
    _BWIMC_UNS="$o"
}

_bwimc_glob_prefix() {
    local t head
    t=$(_bwimc_expand_token_raw "$1") || return 1
    case "$t" in
        *'$'*|*'`'*) return 1 ;;
    esac
    case "$t" in
        *'*'*|*'?'*|*'['*) : ;;
        *) return 1 ;;
    esac
    head="${t%%[*?[]*}"
    case "$head" in
        */*) head="${head%/*}/" ;;
        *) head="./" ;;
    esac
    _bwimc_unsent "$head"
}

_bwimc_resolve_abs() {
    _bwimc_resolve_abs_set "$1" "$2" || return 1
    printf '%s' "$_BWIMC_ABS"
}

_BWIMC_ABS=""
_bwimc_resolve_abs_set() {
    local raw="$1" cwd="$2"
    _BWIMC_ABS=""
    _bwimc_expand_token_set "$raw" || return 1
    case "$_BWIMC_ET" in
        /*|[A-Za-z]:/*|[A-Za-z]:\\*) _BWIMC_ABS="$_BWIMC_ET" ;;
        *) _BWIMC_ABS="${cwd%/}/$_BWIMC_ET" ;;
    esac
}

_bwimc_long_opt_name() {
    local tok="$1" rest
    rest="${tok#--}"
    case "$rest" in
        *=*) _BWIMC_LOPT_NAME="${rest%%=*}"; _BWIMC_LOPT_VAL="${rest#*=}" ;;
        *)   _BWIMC_LOPT_NAME="$rest"; _BWIMC_LOPT_VAL="" ;;
    esac
}

_bwimc_is_long_abbrev() {
    local full="$1" tok="$2"
    _bwimc_long_opt_name "$tok"
    [ -n "$_BWIMC_LOPT_NAME" ] || return 1
    case "$full" in
        "$_BWIMC_LOPT_NAME"*) return 0 ;;
        *) return 1 ;;
    esac
}

_bwimc_opt_scan() {
    local tok="$1" fl fc
    _BWIMC_OPT_TDIR=""
    _BWIMC_OPT_TWANT=0
    _BWIMC_OPT_BIGT=0
    _BWIMC_OPT_SMALLN=0
    _BWIMC_OPT_RMDEST=0
    _BWIMC_OPT_FORCE=0
    case "$tok" in
        --*)
            if _bwimc_is_long_abbrev "no-target-directory" "$tok"; then
                _BWIMC_OPT_BIGT=1
            elif _bwimc_is_long_abbrev "no-dereference" "$tok"; then
                _BWIMC_OPT_SMALLN=1
            elif _bwimc_is_long_abbrev "remove-destination" "$tok"; then
                _BWIMC_OPT_RMDEST=1
            elif _bwimc_is_long_abbrev "force" "$tok"; then
                _BWIMC_OPT_FORCE=1
            elif _bwimc_is_long_abbrev "target-directory" "$tok"; then
                if [ -n "$_BWIMC_LOPT_VAL" ]; then
                    _BWIMC_OPT_TDIR="$_BWIMC_LOPT_VAL"
                else
                    _BWIMC_OPT_TWANT=1
                fi
            fi
            return 0
            ;;
        -?*) : ;;
        *) return 0 ;;
    esac
    fl="${tok#-}"
    while [ -n "$fl" ]; do
        fc="${fl:0:1}"
        fl="${fl:1}"
        case "$fc" in
            T) _BWIMC_OPT_BIGT=1 ;;
            n) _BWIMC_OPT_SMALLN=1 ;;
            f) _BWIMC_OPT_FORCE=1 ;;
            t)
                if [ -n "$fl" ]; then _BWIMC_OPT_TDIR="$fl"; else _BWIMC_OPT_TWANT=1; fi
                fl=""
                ;;
        esac
    done
    return 0
}

_bwimc_mode_for_operand() {
    _bwimc_mode_for_operand_set "$1" "$2"
    printf '%s' "$_BWIMC_MODE"
}

_BWIMC_MODE=""
_bwimc_mode_for_operand_set() {
    local raw="$1" mode="$2" t
    if [ "$mode" = entry ]; then
        t="${raw%\"}"; t="${t%\'}"
        case "$t" in
            */|*/.|*/..|.|..) mode="follow" ;;
        esac
    fi
    _BWIMC_MODE="$mode"
}

_bwimc_worker_session() {
    local LC_ALL=C
    [ "${HIMMEL_CONSOLE_LEG:-0}" = "1" ] || return 1
    [ -n "${HIMMEL_HOLD_KEY:-}" ] && [ -n "${HIMMEL_HOLD_DOC:-}" ] || return 1
    case "$HIMMEL_HOLD_DOC" in /*) ;; *) return 1 ;; esac
    [[ "$HIMMEL_HOLD_KEY" =~ ^[A-Za-z][A-Za-z0-9]*-[0-9]+$ ]]
}

_bwimc_deny() {
    local kind="$1" raw="$2" resolved="$3" repo_root="$4"
    local why="" worker=0
    _bwimc_worker_session && worker=1
    case "$kind" in
        main) why="its repo is on main/master" ;;
        primary-feature) why="its repo is the PRIMARY checkout on a feature branch" ;;
        unreadable) why="its repo's branch state could not be read (failing closed)" ;;
        cannot-canonicalise) why="the target path could not be canonicalised (failing closed)" ;;
        unresolved-git-target) why="a git -C/--git-dir/--work-tree/GIT_* env or cd target could not be resolved (failing closed)" ;;
        repointed-remote) why="it runs a remote operation in a command that repoints a remote (a -c remote/url/protocol/core.sshCommand key, a GIT_CONFIG_COUNT/PARAMETERS/KEY_* env, or git remote add|set-url), which can reach the primary under an innocent name (failing closed)" ;;
        unresolved-heredoc) why="a heredoc opener's terminator was never found in the command (failing closed — text after it cannot be safely classified)" ;;
        home-reassigned) why="the command assigns HOME itself, so this ~ / \$HOME target cannot be resolved (failing closed)" ;;
        unresolved-cd) why="a cd/pushd target in this command could not be resolved (failing closed — a later relative write cannot be classified against an unknown cwd)" ;;
        marker-byte) why="the command carries a raw control byte (0x01-0x06 or 0x0e) the scanner uses as an internal marker, so its targets cannot be classified (failing closed; spell the byte as \$'\\xNN' instead)" ;;
        shell-ambiguous) why="bash and zsh (or bash versions) read a \$'…' span in it differently, so its target cannot be classified (failing closed)" ;;
        unclosed-expansion) why="a \${…} or \$[…] span never closes and a separator follows it, so the command after it cannot be read (failing closed)" ;;
        unresolved-chroot) why="it runs behind a chroot (chroot DIR, sudo -R/--chroot) whose new root could not be resolved, so its targets cannot be classified (failing closed)" ;;
        chroot-git) why="it runs a git write behind a chroot (chroot DIR, sudo -R/--chroot) other than /: its -C, --git-dir, --work-tree and GIT_* paths are not mapped into the new root, so its repo cannot be classified (failing closed)" ;;
        unsafe-interp-body) why="an eval/bash -c/sh -c/zsh -c argument contains a write-shaped token whose target cannot be proven to stay outside the primary (failing closed)" ;;
        ast-unresolved) why="the AST engine could not read the command (shfmt missing, a parse error, an unknown node kind or a control byte in a target), so its targets cannot be classified (failing closed)" ;;
        worker-marker) why="it writes the repo-root .single-writer marker from a worker session, and that marker switches the single-writer barrier and this fence off for the whole repo" ;;
    esac
    {
        echo "⛔ block-write-into-main-checkout: refusing a write-shaped command — $why."
        echo "    (command: $cmd)"
        echo "    (target token: $raw)"
        echo "    (resolved target: $resolved)"
        [ -n "$repo_root" ] && echo "    (repo: $repo_root)"
        if [ -n "${_BWIMC_GIT_SUB:-}" ]; then
            echo "    (git subcommand: $_BWIMC_GIT_SUB — rewrites a protected checkout's tree, index, HEAD,"
            echo "     refs or config. Allowed there: read-only git, fetch <remote>,"
            echo "     pull --ff-only [<remote> [main|master]].)"
        fi
        echo ""
        echo "    Feature work belongs in a worktree per CLAUDE.md, not a write into the"
        echo "    PRIMARY checkout from a Bash/PowerShell-mediated command —"
        echo "    the destination-based twin of block-edit-on-main.sh, covering the"
        echo "    redirect/tee/sed -i/cp/mv/rm/touch/ln/git-commit surface that guard,"
        echo "    wired only on Edit|Write|MultiEdit|NotebookEdit, cannot see."
        echo "      - run the command from a type/slug worktree, or"
        if [ "$worker" = 1 ]; then
            echo "      - ask your chief by SendMessage if this repo should commit to main by design"
            echo "        (a worker session cannot create the .single-writer marker), or"
        elif [ -n "$repo_root" ]; then
            echo "      - touch \"$repo_root/.single-writer\" if this repo commits to main by design, or"
        fi
        echo "      - set EDIT_ON_MAIN_OK=1 in the LAUNCHING shell (a per-call prefix cannot"
        echo "        reach a hook process)."
        case "$kind" in
            unresolved-cd|unresolved-heredoc|marker-byte|shell-ambiguous|unclosed-expansion|unresolved-git-target|ast-unresolved)
                echo "    Retry (shape, not destination): one write per Bash call, an absolute"
                echo "    worktree path as the target, no cd/heredoc/\$(…)/\$VAR — body via a file."
                case "${_BWIMC_GIT_SUB:-}" in *'(xargs '*)
                    echo "    xargs words land among git's arguments and may be options (--output=, -O):"
                    echo "    feed a target instead (xargs -I{} git -C {} log -1) or a cat-file object"
                    echo "    (xargs -I{} git cat-file -p {}), or loop over the words in a script file." ;;
                esac ;;
        esac
    } >&2
    exit 2
}

_bwimc_in_luna() {
    local c="$1"
    if [ -z "${_bwimc_luna_root+x}" ]; then
        _bwimc_luna_root=""
        if [ -n "${HOME:-}" ] && [ -d "${HOME%/}/Documents/luna" ] && [ ! -L "${HOME%/}/Documents/luna" ]; then
            _bwimc_luna_root=$(guard_canon_path "${HOME%/}/Documents/luna") || _bwimc_luna_root=""
            [ "$_bwimc_luna_root" = "${HOME%/}/Documents/luna" ] || _bwimc_luna_root=""
        fi
    fi
    [ -n "$_bwimc_luna_root" ] || return 1
    case "$c" in "$_bwimc_luna_root"|"$_bwimc_luna_root"/*) return 0 ;; esac
    return 1
}

_bwimc_check_canon() {
    local canon="$1" raw="$2" abs="$3"
    if [ -z "$canon" ]; then
        _bwimc_deny "cannot-canonicalise" "$raw" "$abs" ""
    fi
    local repo_root vrc
    _bwimc_in_luna "$canon" && return 0
    vrc=0
    main_checkout_verdict_set "$canon" 2>/dev/null || vrc=$?
    repo_root="$_MCV_ROOT"
    case "$vrc" in
        0) return 0 ;;
        1|2)
            if [ -n "$repo_root" ] && [ "$canon" = "$repo_root/.single-writer" ]; then
                _bwimc_worker_session || return 0
                _bwimc_deny "worker-marker" "$raw" "$canon" "$repo_root"
            fi
            if [ "$vrc" = 1 ]; then
                _bwimc_deny "main" "$raw" "$canon" "$repo_root"
            else
                _bwimc_deny "primary-feature" "$raw" "$canon" "$repo_root"
            fi
            ;;
        *) _bwimc_deny "unreadable" "$raw" "$canon" "$repo_root" ;;
    esac
}

_bwimc_check_abs() {
    local abs="$1" raw="$2" mode="${3:-follow}"
    local lc canon root="${_bwimc_chroot:-}" jc
    if [ -n "$root" ]; then
        [ "$root" != '$' ] || _bwimc_deny "unresolved-chroot" "$raw" "$abs" ""
        case "$abs" in
            /*) _bwimc_chroot=""
                _bwimc_check_abs "$root" "$raw" follow
                _bwimc_check_abs "${root%/}$abs" "$raw" "$mode"
                jc=$(_bwimc_jail_canon "${root%/}" "$abs") || _bwimc_deny "unresolved-chroot" "$raw" "$abs" ""
                _bwimc_check_abs "${root%/}$jc" "$raw" "$mode"
                _bwimc_chroot="$root" ;;
        esac
    fi
    _tolower_ascii "$abs"
    lc="$_TOLOWER_OUT"
    if is_temp_or_devnull "$lc"; then
        case "$abs" in /dev/null|/dev/null/*) return 0 ;; esac
        if [ "$mode" = entry ]; then
            canon=$(guard_canon_path_nofollow "$abs" 2>/dev/null) || return 0
        else
            canon=$(guard_canon_path "$abs" 2>/dev/null) || return 0
        fi
        _tolower_ascii "$canon"
        is_temp_or_devnull "$_TOLOWER_OUT" && return 0
    fi
    case "$mode" in
        entry|both)
            canon=$(guard_canon_path_nofollow "$abs" 2>/dev/null) || canon=""
            _bwimc_check_canon "$canon" "$raw" "$abs"
            ;;
    esac
    case "$mode" in
        follow|both)
            canon=$(guard_canon_path "$abs" 2>/dev/null) || canon=""
            _bwimc_check_canon "$canon" "$raw" "$abs"
            ;;
    esac
    return 0
}

_bwimc_check_glob_operand() {
    local raw="$1" cwd="$2" pfx abs
    case "$raw" in *$'\005'*|*$'\001'*) _bwimc_check_target "$raw" "$cwd"; return 0 ;; esac
    pfx=$(_bwimc_glob_prefix "$raw") || return 0
    case "$pfx" in
        /*|[A-Za-z]:/*|[A-Za-z]:\\*) abs="$pfx" ;;
        *) abs="${cwd%/}/$pfx" ;;
    esac
    _bwimc_check_abs "$abs" "$raw" follow
}

_bwimc_check_target() {
    local raw="$1" cwd="$2" mode="${3:-follow}" abs eff pfx h lq="" rest
    case "$raw" in
        *$'\005'*|*$'\001'*)
            case "$raw" in '"'*) lq='"'; rest="${raw#\"}" ;; *) rest="$raw" ;; esac
            # shellcheck disable=SC2016  # literal `$(`, not an expansion
            case "$rest" in
                '$('$'\005'')'*) rest="${rest#'$('$'\005'')'}" ;;
                '`'$'\005''`'*) rest="${rest#'`'$'\005''`'}" ;;
                *) rest=$'\001' ;;
            esac
            case "$rest" in
                ''|/*|'"'|'"/'*) raw="$lq.$rest" ;;
            esac
            case "$raw" in
                *$'\005'*|*$'\001'*)
                    # shellcheck disable=SC2016
                    h="${raw%%'$('[$'\001'$'\005']*}"
                    h="${h%%'`'[$'\001'$'\005']*}"
                    pfx=$(_bwimc_expand_token_raw "$h") || return 0
                    case "$pfx" in *'$'*|*'`'*) return 0 ;; esac
                    case "$pfx" in
                        */*) pfx="${pfx%/*}/" ;;
                        *) pfx="./" ;;
                    esac
                    pfx=$(_bwimc_unsent "$pfx")
                    _bwimc_cd_guard "$pfx"
                    case "$pfx" in
                        /*|[A-Za-z]:/*|[A-Za-z]:\\*) abs="$pfx" ;;
                        *) abs="${cwd%/}/$pfx" ;;
                    esac
                    _bwimc_check_abs "$abs" "$raw" follow
                    return 0
                    ;;
            esac
            _bwimc_cd_guard "$raw" "$mode"
            ;;
    esac
    if ! _bwimc_resolve_abs_set "$raw" "$cwd"; then
        _bwimc_check_glob_operand "$raw" "$cwd"
        return 0
    fi
    abs="$_BWIMC_ABS"
    _bwimc_mode_for_operand_set "$raw" "$mode"
    eff="$_BWIMC_MODE"
    _bwimc_check_abs "$abs" "$raw" "$eff"
}

_bwimc_ansic() {
    local s="$1" o="" c k=0 h v m
    while [ "$k" -lt "${#s}" ]; do
        c="${s:$k}"; c="${c%%\\*}"
        if [ -n "$c" ]; then o+="$c"; k=$((k+${#c})); continue; fi
        k=$((k+1))
        c="${s:$k:1}"; k=$((k+1))
        case "$c" in
            a) v=7 ;; b) v=8 ;; e|E) v=27 ;; f) v=12 ;; n) v=10 ;;
            r) v=13 ;; t) v=9 ;; v) v=11 ;;
            x|u|U)
                case "$c" in x) m=2 ;; u) m=4 ;; *) m=8 ;; esac
                h=""
                while [ "${#h}" -lt "$m" ]; do
                    case "${s:$k:1}" in
                        [0-9A-Fa-f]) h="$h${s:$k:1}"; k=$((k+1)) ;;
                        *) break ;;
                    esac
                done
                if [ -z "$h" ]; then o+="$c"; continue; fi
                v=$((16#$h)) ;;
            [0-7])
                h="$c"
                while [ "${#h}" -lt 3 ]; do
                    case "${s:$k:1}" in
                        [0-7]) h="$h${s:$k:1}"; k=$((k+1)) ;;
                        *) break ;;
                    esac
                done
                v=$((8#$h)) ;;
            c) k=$((k+1)); o="$o?"; continue ;;
            *) o+="$c"; continue ;;
        esac
        if [ "$v" -eq 0 ] || [ "$v" -ge 128 ]; then o="$o?"; continue; fi
        # shellcheck disable=SC2059  # the format IS the octal escape
        o="$o$(printf "\\$(printf '%03o' "$v")")"
    done
    printf '%s' "$o"
}

_bwimc_ansic_spans() {
    local t="$1" o="" c k=0 q s="" n
    while [ "$k" -lt "${#t}" ]; do
        c="${t:$k:1}"
        [ "$c" = $'\016' ] && c=$'\016\016'
        if [ "$s" = "'" ]; then
            [ "$c" = "'" ] && s=""
            o+="$c"; k=$((k+1)); continue
        fi
        if [ "$c" = "\\" ]; then
            n="${t:$((k+1)):1}"
            [ "$n" = $'\016' ] && n=$'\016\016'
            o="$o$c$n"; k=$((k+2)); continue
        fi
        if [ "$c" = '"' ]; then
            if [ "$s" = '"' ]; then s=""; else s='"'; fi
            o+="$c"; k=$((k+1)); continue
        fi
        if [ -z "$s" ] && [ "$c" = "'" ]; then
            s="'"; o+="$c"; k=$((k+1)); continue
        fi
        if [ -z "$s" ] && [ "$c" = '$' ] && [ "${t:$((k+1)):1}" = '$' ]; then
            o="$o\$\$"; k=$((k+2)); continue
        fi
        if [ -z "$s" ] && [ "$c" = '$' ] && [ "${t:$((k+1)):1}" = "'" ]; then
            k=$((k+2)); q=""
            while [ "$k" -lt "${#t}" ] && [ "${t:$k:1}" != "'" ]; do
                if [ "${t:$k:1}" = "\\" ]; then q="$q\\"; k=$((k+1)); fi
                q="$q${t:$k:1}"; k=$((k+1))
            done
            k=$((k+1))
            q=$(_bwimc_ansic "$q")
            q="${q//$'\016'/$'\016\016'}"
            q="${q//'$'/$'\016'd}"; q="${q//'`'/$'\016'b}"
            q="${q//'"'/$'\016'q}"; q="${q//\'/$'\016'a}"
            q="${q//\\/$'\016'e}"; q="${q//'*'/$'\016's}"
            q="${q//'?'/$'\016'm}"; q="${q//'['/$'\016'l}"
            o+="$q"
            continue
        fi
        o+="$c"; k=$((k+1))
    done
    printf '%s' "$o"
}

_bwimc_unqv() {
    local t="$1" o="" c k=0 q
    case "$t" in
        *[\'\"\\\$\`$'\006']*) ;;
        *) _BWIMC_UNQ=$t; return 0 ;;
    esac
    t="${t//$'\006'/$'\n'}"
    case "$t" in
        *\$\'*|*\$\"*)
            while [ "$k" -lt "${#t}" ]; do
                c="${t:$k}"; c="${c%%\$*}"
                if [ -n "$c" ]; then o+="$c"; k=$((k+${#c})); continue; fi
                c="${t:$k:1}"
                if [ "$c" = '$' ] && [ "${t:$((k+1)):1}" = "'" ]; then
                    k=$((k+2)); q=""
                    while [ "$k" -lt "${#t}" ] && [ "${t:$k:1}" != "'" ]; do
                        c="${t:$k}"; c="${c%%[\'\\]*}"
                        if [ -n "$c" ]; then q+="$c"; k=$((k+${#c})); continue; fi
                        if [ "${t:$k:1}" = "\\" ]; then q="$q\\"; k=$((k+1)); fi
                        q="$q${t:$k:1}"; k=$((k+1))
                    done
                    k=$((k+1))
                    o="$o$(_bwimc_ansic "$q")"
                    continue
                fi
                if [ "$c" = '$' ] && [ "${t:$((k+1)):1}" = '"' ]; then k=$((k+1)); continue; fi
                o+="$c"; k=$((k+1))
            done
            t="$o"; o=""; k=0 ;;
    esac
    _bwimc_drop_quotes "$t"
    t=$_bwimc_dq
    case "$t" in
        *\\*)
            t="${t//\\$'\n'/}"
            while [[ "$t" == *\\* ]]; do
                c="${t%%\\*}"; o+="$c"
                t="${t:$((${#c}+1))}"
                o="$o${t:0:1}"; t="${t:1}"
            done
            t="$o$t" ;;
    esac
    _BWIMC_UNQ=$t
}

_bwimc_unq() {
    _bwimc_unqv "$1"
    printf '%s' "$_BWIMC_UNQ"
}

_bwimc_gm() {
    _bwimc_m=""
    case "$_bwimc_clause_lc" in
        *$'\n'*)
            _bwimc_m=$(printf '%s' "$_bwimc_clause_lc" | grep -E "$1") && [ -n "$_bwimc_m" ]
            return ;;
    esac
    if [[ "$_bwimc_clause_lc" =~ $1 ]]; then _bwimc_m=$_bwimc_clause_lc; [ -n "$_bwimc_m" ]; else return 1; fi
}

_bwimc_unq_eq() {
    _bwimc_unqv "$1"
    [ "$_BWIMC_UNQ" = "$2" ]
}

_bwimc_chdir_model() {
    local raw="$1" carg r q="${1//[!\"]/}" a="${1//[!\']/}"
    _bwimc_ecwd_sure=0
    case "$raw" in
        ''|*'$'*|*'`'*|*[*?[]*|*\\*) _bwimc_ecwd_unres=1; return 0 ;;
    esac
    if [ $(( ${#q} % 2 )) = 1 ] || [ $(( ${#a} % 2 )) = 1 ]; then _bwimc_ecwd_unres=1; return 0; fi
    _bwimc_unqv "$raw"; carg=$_BWIMC_UNQ
    case "$carg" in
        /*|[A-Za-z]:/*|[A-Za-z]:\\*) ;;
        *) if [ "$_bwimc_ecwd_unres" = 1 ] || [ "$_bwimc_ecwd" != "$_bwimc_cwd" ]; then
               _bwimc_ecwd_unres=1; return 0
           fi ;;
    esac
    if r=$(_bwimc_resolve_abs "$carg" "$_bwimc_ecwd"); then
        _bwimc_ecwd="$r"; _bwimc_ecwd_unres=0
    else
        _bwimc_ecwd_unres=1
    fi
}
_bwimc_root_model() {
    local raw="$1" r
    _bwimc_chroot='$'
    case "$raw" in *'$'*|*'`'*|*[*?[]*|*\\*) return 0 ;; esac
    case "$raw" in
        /*) ;;
        *) [ "$_bwimc_ecwd_unres" = 0 ] && { [ -z "$_BWIMC_SPDIR" ] || [ "$_BWIMC_SPDIR" = / ]; } || return 0 ;;
    esac
    r=$(_bwimc_resolve_abs "$raw" "$_bwimc_ecwd") || return 0
    r=$(guard_canon_path "$r" 2>/dev/null) || return 0
    case "$r" in
        /) _bwimc_chroot="" ;;
        /*) _bwimc_chroot="$r" ;;
    esac
}
_bwimc_jail_canon() {
    local root="$1" rest="$2" cur="" comp l hops=0
    while [ -n "$rest" ]; do
        case "$rest" in
            */*) comp="${rest%%/*}"; rest="${rest#*/}" ;;
            *) comp="$rest"; rest="" ;;
        esac
        case "$comp" in
            ''|.) continue ;;
            ..) cur="${cur%/*}"; continue ;;
        esac
        if [ -L "$root$cur/$comp" ]; then
            hops=$((hops+1)); [ "$hops" -le 40 ] || return 1
            l=$(readlink "$root$cur/$comp") || return 1
            case "$l" in /*) cur="" ;; esac
            rest="$l/$rest"
        else
            cur="$cur/$comp"
        fi
    done
    printf '%s\n' "${cur:-/}"
}
_bwimc_cd_would_fail() {
    local cabs="$1" carg="$2" base="$3" x r a
    _BWIMC_CDW_MISSING=0
    shift 3
    for x in "$@"; do
        case "$x" in
            [0-2][\<\>]/dev/null|[0-2]\>\>/dev/null|\>/dev/null|\>\>/dev/null|\&\>/dev/null|\</dev/null) ;;
            *) return 0 ;;
        esac
    done
    if [ "$cabs" = 0 ] && [ "${_bwimc_cdpath_taint:-0}" = 1 ]; then
        case "$carg" in
            .|..|./*|../*) ;;
            *) return 0 ;;
        esac
    fi
    r=$(_bwimc_resolve_abs "$carg" "$base") || return 1
    [ -d "$r" ] && [ -x "$r" ] && return 1
    case "/$carg/" in */../*|*/./*) return 0 ;; esac
    a="$r"
    while [ -n "$a" ] && [ ! -e "$a" ] && [ ! -L "$a" ]; do
        case "$a" in */*) a="${a%/*}" ;; *) return 0 ;; esac
    done
    [ "$a" != "$r" ] && [ -d "${a:-/}" ] && _BWIMC_CDW_MISSING=1
    return 0
}
_bwimc_fsmut_note() {
    local t u b verb=0 fnd=0 r c dd=0
    for t in "$@"; do
        _bwimc_unqv "$t"; u=$_BWIMC_UNQ; b="${u##*/}"
        if [ "$verb" = 1 ]; then
            if [ "$dd" = 0 ] && [ "$u" = -- ]; then dd=1; continue; fi
            case "$u" in '') continue ;; -*) [ "$dd" = 1 ] || continue ;; esac
            case "$t" in *'$'*|*'`'*|*[*?[]*|*\\*) _bwimc_fsmut='*'; continue ;; esac
            if [ "$_bwimc_ecwd_unres" = 1 ] && case "$u" in /*) false ;; *) true ;; esac; then
                _bwimc_fsmut='*'
            elif r=$(_bwimc_resolve_abs "$u" "$_bwimc_ecwd"); then
                c=$(guard_canon_path "$r" 2>/dev/null) || c="$r"
                _bwimc_fsmut="${_bwimc_fsmut:-}"$'\n'"${r%/}"$'\n'"${c%/}"
            else
                _bwimc_fsmut='*'
            fi
            continue
        fi
        case "$b" in
            rm|rmdir|mv|chmod|unlink|rename|chown|chgrp|setfacl) verb=1 ;;
            xargs) _bwimc_fsmut='*' ;;
            find) fnd=1 ;;
            -delete|-exec|-execdir|-ok|-okdir) [ "$fnd" = 1 ] && _bwimc_fsmut='*' ;;
            *)
                case "$u" in
                    *[[:space:]]*) [[ "$u" =~ (^|[[:space:];\&\|\(])(rm|rmdir|mv|chmod|unlink|find|xargs)([[:space:];\&\|\)]|$) ]] && _bwimc_fsmut='*' ;;
                esac
                ;;
        esac
    done
    return 0
}
_bwimc_fsmut_hit() {
    local c t
    [ -n "${_bwimc_fsmut:-}" ] || return 1
    c=$(guard_canon_path "$1" 2>/dev/null) || c="$1"
    while IFS= read -r t; do
        [ -n "$t" ] || continue
        [ "$t" = '*' ] && return 0
        case "$1/" in "$t"/*) return 0 ;; esac
        case "$c/" in "$t"/*) return 0 ;; esac
    done <<< "$_bwimc_fsmut"
    return 1
}
_BWIMC_KEEP_CMDS='echo printf cat tee touch rm mkdir rmdir cp mv ln install sed awk grep head tail sort uniq wc cut tr paste diff cmp comm find xargs tar gzip gunzip zip unzip make python3 node git ls stat test [ true false read sleep chmod basename dirname date jq sha256sum md5sum od hexdump base64 seq expr for done fi esac } )'
_bwimc_ecwd_track() {
    local toks=() t tu i n r carg cabs craw piped="${2:-0}" j cmdi cdphys=0 cs cdkeep=0 first="${_bwimc_ecwd_first:-0}"
    _bwimc_ecwd_first=0
    while IFS= read -r t; do toks+=("$t"); done < <(_bwimc_tokenize "$1")
    n=${#toks[@]}
    i=0
    while [ "$i" -lt "$n" ]; do
        _bwimc_unqv "${toks[$i]}"; case "$_BWIMC_UNQ" in
            "{"|"!"|"("|""|if|then|else|elif|do|while|until|builtin) i=$((i+1)) ;;
            *) break ;;
        esac
    done
    [ "$i" -lt "$n" ] || return 0
    _bwimc_unqv "${toks[$i]}"; tu=$_BWIMC_UNQ
    cmdi=$i
    if [ "${_bwimc_ecwd_kept:-0}" = 1 ]; then
        j=$cmdi
        while [ "$j" -lt "$n" ] && [[ ${toks[$j]} =~ ^[A-Za-z_][A-Za-z0-9_]*\+?= ]]; do j=$((j+1)); done
        if [ "$j" -lt "$n" ]; then
            case " $_BWIMC_KEEP_CMDS " in
                *" ${toks[$j]} "*) ;;
                *) _bwimc_ecwd_unres=1 ;;
            esac
        fi
    fi
    case "$tu" in
        echo|printf|cat|tee|touch|sed|grep) ;;
        *) _bwimc_ecwd_sure=0 ;;
    esac
    case "$tu" in
        cd|pushd)
            i=$((i+1))
            while [ "$i" -lt "$n" ]; do
                _bwimc_unqv "${toks[$i]}"; case "$_BWIMC_UNQ" in
                    -P) cdphys=1; i=$((i+1)) ;;
                    -L|-e|-@) i=$((i+1)) ;;
                    --) i=$((i+1)); break ;;
                    *) break ;;
                esac
            done
            if [ "$i" -ge "$n" ]; then
                if [ "$tu" = cd ]; then
                    [ -n "${HOME:-}" ] && [ "${_bwimc_home_taint:-0}" = 0 ] && { _bwimc_ecwd="$HOME"; _bwimc_ecwd_unres=0; } || _bwimc_ecwd_unres=1
                elif [ "$_bwimc_ecwd_pushn" -ge 1 ]; then
                    _bwimc_ecwd_unres=1
                fi
            elif _bwimc_unq_eq "${toks[$i]}" "-"; then
                _bwimc_ecwd_unres=1
            else
                craw="${toks[$i]}"
                # shellcheck disable=SC2016
                case "$craw" in
                    *'`'*|*'$('*)
                        [ "$tu" = pushd ] && _bwimc_ecwd_pushn=$((_bwimc_ecwd_pushn+1))
                        _bwimc_ecwd_unres=1
                        ;;
                    +[0-9]*|-[0-9]*)
                        _bwimc_ecwd_unres=1
                        ;;
                    *)
                        _bwimc_unqv "$craw"; carg=$_BWIMC_UNQ
                        case "$carg" in
                            /*|[A-Za-z]:/*|[A-Za-z]:\\*) cabs=1 ;;
                            *) cabs=0 ;;
                        esac
                        [ "$tu" = pushd ] && _bwimc_ecwd_pushn=$((_bwimc_ecwd_pushn+1))
                        if [ "$cabs" = 0 ] && [ "$_bwimc_ecwd_unres" = 1 ]; then
                            :
                        elif _bwimc_cd_would_fail "$cabs" "$carg" "$_bwimc_ecwd" "${toks[@]:$((i+1))}"; then
                            if [ "$_BWIMC_CDW_MISSING" = 1 ] && [ "${_bwimc_ecwd_pure:-0}" = 1 ] \
                               && [ "$_bwimc_ecwd_unres" = 0 ] && [ "$_bwimc_ecwd" = "$_bwimc_cwd" ] \
                               && r=$(_bwimc_resolve_abs "$carg" "$_bwimc_ecwd") && ! _bwimc_fsmut_hit "$r"; then
                                _bwimc_ecwd="$r"
                            else
                                _bwimc_ecwd_unres=1
                            fi
                        elif [ "$cdphys" = 1 ] && case "/$carg/" in */../*) true ;; *) false ;; esac; then
                            _bwimc_ecwd_unres=1
                        elif r=$(_bwimc_resolve_abs "$carg" "$_bwimc_ecwd") && ! _bwimc_fsmut_hit "$r"; then
                            _bwimc_ecwd="$r"; _bwimc_ecwd_unres=0
                            [ "$first" = 1 ] && [ "$cmdi" = 0 ] && [ "$piped" = 0 ] \
                                && [ "${_bwimc_orig_dynamic:-1}" = 0 ] \
                                && [ "$i" = 1 ] && case "$carg" in /*) true ;; *) false ;; esac \
                                && _bwimc_plain_word "$craw" \
                                && cs=$(guard_canon_path "$r" 2>/dev/null) && [ -n "$cs" ] \
                                && { _bwimc_in_luna "$cs" || { main_checkout_verdict_set "$cs" && [ -z "$_MCV_ROOT" ]; }; } \
                                && _bwimc_ecwd_sure=1 && _bwimc_ecwd_cs="$cs"
                            if [ "$first" = 1 ] && [ "$cmdi" = 0 ] && [ "$piped" = 1 ] \
                                && [ "${_bwimc_orig_onecd:-0}" = 1 ] \
                                && [ "$i" = 1 ] && case "$carg" in /*) true ;; *) false ;; esac \
                                && _bwimc_plain_word "$craw"; then
                                cs=$(guard_canon_path "$r") && [ -n "$cs" ] \
                                    && main_checkout_verdict_set "$cs" && [ -z "$_MCV_ROOT" ] \
                                    && cdkeep=1 && _bwimc_ecwd_kept=1
                            fi
                        else
                            _bwimc_ecwd_unres=1
                        fi
                        ;;
                esac
            fi
            ;;
        popd) _bwimc_ecwd_unres=1 ;;
    esac
    case "$tu" in mkdir) ;; *) _bwimc_ecwd_pure=0 ;; esac
    _bwimc_fsmut_note "${toks[@]}"
    case "$tu" in
        cd|pushd|popd) [ "$piped" = 1 ] && [ "$cdkeep" = 0 ] && _bwimc_ecwd_unres=1 ;;
    esac
    for ((j = 0; j < n; j++)); do
        [ "$j" = "$cmdi" ] && continue
        _bwimc_unqv "${toks[$j]}"; case "$_BWIMC_UNQ" in
            cd|pushd|popd) _bwimc_ecwd_unres=1 ;;
        esac
    done
    return 0
}

_bwimc_cd_guard() {
    # shellcheck disable=SC2088,SC2016
    [ "${_bwimc_home_taint:-0}" = 1 ] && case "${1#[\"\']}" in
        '~'|'~/'*|'$HOME'|'$HOME'[!A-Za-z0-9_]*|'${HOME}'*)
            _bwimc_deny "home-reassigned" "$1" "" "" ;;
    esac
    # shellcheck disable=SC2088
    case "$1" in
        /*|[A-Za-z]:/*|[A-Za-z]:\\*|*'$'*|*'`'*) return 0 ;;
        '~'|'~/'*) case "${HOME:-}" in
            /*|[A-Za-z]:/*|[A-Za-z]:\\*) return 0 ;;
        esac ;;
    esac
    [ "$_bwimc_ecwd_unres" = 1 ] && _bwimc_deny "unresolved-cd" "$1" "" ""
    if [ "${_bwimc_ecwd_sure:-0}" = 1 ]; then
        if ! _bwimc_plain_word "$1"; then
            [ "$_bwimc_ecwd" != "$_bwimc_cwd" ] && _bwimc_check_target "$1" "$_bwimc_cwd" "${2:-follow}"
        fi
        [ "${_bwimc_ecwd_cs:-}" != "$_bwimc_ecwd" ] && _bwimc_check_target "$1" "${_bwimc_ecwd_cs:-$_bwimc_cwd}" "${2:-follow}"
    elif [ "$_bwimc_ecwd" != "$_bwimc_cwd" ]; then
        _bwimc_check_target "$1" "$_bwimc_cwd" "${2:-follow}"
    fi
    return 0
}

_bwimc_check_extract_cwd() {
    local dest="${1:-.}"
    _bwimc_ecwd_sure="$_bwimc_sure_before_clause"
    _bwimc_cd_guard "$dest"
    _bwimc_ecwd_sure=0
    _bwimc_check_target "$dest" "$_bwimc_ecwd"
}

_bwimc_long_opt() {
    local g="$1" e n m
    shift
    _BWIMC_LONG=""
    [ -n "$g" ] || return 0
    for e in "$@"; do
        n=${e%%:*}; m=${e#*:}; m=${m%%:*}
        case "$n" in
            "$g"*) if [ "${#g}" -ge "$m" ]; then _BWIMC_LONG=${e##*:}; return 0; fi ;;
        esac
    done
    return 0
}

_bwimc_read_opts() {
    local prog="$1" dialect="${2:-}" n=${#_bwimc_toks[@]} i=1 t c k rest name val has end=0 hold=0 idx=0 neg ro=""
    _bwimc_x=0; _bwimc_out=0; _bwimc_pass=0; _bwimc_dirs=(); _bwimc_files=(); _bwimc_index=(); _bwimc_early=0; _bwimc_top="";_bwimc_dest=""; _bwimc_opnds=0; _bwimc_names=()
    while [ "$i" -lt "$n" ]; do
        t="${_bwimc_toks[$i]}"
        if _bwimc_redirect_op_of "$t"; then
            i=$(_bwimc_skip_redirect_at "$i")
            continue
        fi
        if [ "$((end | hold))" = 1 ]; then
            hold=0
            [ "$end" = 0 ] || _bwimc_names+=("$t")
            if [ "$end" = 1 ] && [ "${#_bwimc_dirs[@]}" = 0 ]; then _bwimc_early=1; fi
            [ "$idx" = 0 ] || _bwimc_index+=("$t"); idx=0
            i=$((i+1)); continue
        fi
        if [ "$t" = "--" ] && [ "$prog" != unzip ]; then
            end=1; i=$((i+1)); continue
        fi
        case "$prog:$t" in
            unzip:--*|unzip:-?*)
                k=1; neg=0
                while [ "$k" -lt "${#t}" ]; do
                    c="${t:$k:1}"; k=$((k+1))
                    case "$c" in
                        -) neg=1; continue ;;
                        e|x) continue ;;
                        [lvtpczZh])
                            if [ "$_bwimc_opnds" = 0 ]; then
                                if [ "$neg" = 1 ]; then ro=""; else ro="$ro$c"; fi
                            fi ;;
                        d|P|I|O)
                            [ "$neg" = 0 ] || break
                            [ "$c" = d ] || [ "$_bwimc_opnds" = 0 ] || continue
                            rest="${t:$k}"
                            if [ -z "$rest" ]; then i=$((i+1)); rest="${_bwimc_toks[$i]:-}"; fi
                            if [ "$c" = d ]; then
                                case "$_bwimc_opnds:$t" in
                                    0:*|*:-d*) _bwimc_dest="$rest" ;;
                                    *) _bwimc_dirs+=("$rest") ;;
                                esac
                            fi
                            break ;;
                    esac
                    neg=0
                done ;;
            tar:--?*|cpio:--?*)
                name="${t#--}"; has=0; val=""
                case "$name" in *=*) has=1; val="${name#*=}"; name="${name%%=*}" ;; esac
                case "$prog" in
                    tar) _bwimc_long_opt "$name" extract:3:x get:2:x to-stdout:4:ro to-command:4:val \
                            directory:3:dir directory:2:val one-top-level:5:top file:4:file files-from:5:list \
                            exclude:7:val exclude-from:9:val transform:2:val xform:2:val label:2:val owner:2:val \
                            group:2:val mode:4:val modification-time:17:flag modification-time:2:gval mtime:2:val newer:5:val \
                            newer-mtime:7:val after-date:2:val suffix:2:val starting-file:3:val \
                            use-compress-program:2:val format:2:val strip-components:3:val \
                            exclude-ignore:9:val exclude-ignore-recursive:15:val exclude-tag:9:val \
                            exclude-tag-all:13:val exclude-tag-under:13:val add-file:2:val blocking-factor:6:val \
                            checkpoint-action:11:val group-map:6:val hole-detection:2:val index-file:3:index \
                            info-script:3:val new-volume-script:4:val level:2:val listed-incremental:5:val \
                            no-quote-chars:4:val owner-map:6:val pax-option:2:val quote-chars:5:val \
                            quoting-style:5:val record-size:4:val rmt-command:2:val rsh-command:2:val \
                            set-mtime-command:11:val set-mtime-format:11:val sort:2:val sparse-version:7:val \
                            tape-length:2:val volno-file:2:val warning:2:val xattrs-exclude:7:val \
                            xattrs-include:7:val cd:2:dir block-number:12:flag block-number:6:bval block-size:5:val gid:2:val \
                            uid:2:val gname:2:val uname:2:val incremental:11:flag incremental:3:bval include:3:val options:2:val \
                            passphrase:3:val older:4:val older-mtime:7:val older-than:7:val \
                            older-mtime-than:12:val newer-than:7:val newer-mtime-than:12:val ;;
                    cpio) _bwimc_long_opt "$name" extract:1:x pass-through:3:pass create:1:out list:3:ro \
                            to-stdout:2:ro only-verify-crc:2:ro directory:2:dir file:2:file pattern-file:3:val \
                            format:2:val owner:2:val block-size:1:gval rename-batch-file:7:val io-size:2:val message:2:val \
                            rsh-command:2:val warning:1:val passphrase:5:val ;;
                esac
                case "$_BWIMC_LONG" in
                    x) _bwimc_x=1 ;;
                    pass) _bwimc_pass=1 ;;
                    out) _bwimc_out=1 ;;
                    ro) ro=1 ;;
                    val) [ "$has" = 1 ] || hold=1 ;;
                    list) [ "$has" = 1 ] || hold=1; [ "${#_bwimc_dirs[@]}" != 0 ] || _bwimc_early=1 ;;
                    index) if [ "$has" = 0 ]; then hold=1; idx=1; elif [ -n "$val" ]; then _bwimc_index+=("$val"); fi ;;
                    gval) [ "$has" = 1 ] || [ "$dialect" != gnu ] || hold=1 ;;
                    bval) [ "$has" = 1 ] || [ "$dialect" != bsd ] || hold=1 ;;
                    top) _bwimc_top="$val" ;;
                    dir|file)
                        if [ "$has" = 0 ]; then i=$((i+1)); val="${_bwimc_toks[$i]:-}"; fi
                        if [ -n "$val" ]; then
                            if [ "$_BWIMC_LONG" = file ]; then _bwimc_files+=("$val")
                            else _bwimc_dirs+=("$val"); _bwimc_dest="$val"; fi
                        fi
                        if [ "$prog:$_BWIMC_LONG" = tar:dir ] && [ "$name" != directory ]; then _bwimc_early=1; fi ;;
                esac ;;
            tar:--*|cpio:--*) : ;;
            tar:-?*|cpio:-?*)
                k=1
                while [ "$k" -lt "${#t}" ]; do
                    c="${t:$k:1}"; k=$((k+1))
                    case "$prog:$c" in
                        tar:x|cpio:i) _bwimc_x=1 ;;
                        tar:O|cpio:t) ro=1 ;;
                        tar:s) if [ "$dialect" = bsd ]; then [ "$k" -lt "${#t}" ] || hold=1; break; fi ;;
                        cpio:o) _bwimc_out=1 ;;
                        cpio:p) _bwimc_pass=1 ;;
                        cpio:f) if [ "$dialect" = bsd ]; then [ "$k" -lt "${#t}" ] || hold=1; break; fi ;;
                        tar:[fCbLNTXFHIKVg]|cpio:[DFIOEHCMRW])
                            rest="${t:$k}"
                            if [ -z "$rest" ]; then i=$((i+1)); rest="${_bwimc_toks[$i]:-}"; fi
                            case "$prog:$c" in
                                tar:T) [ "${#_bwimc_dirs[@]}" != 0 ] || _bwimc_early=1 ;;
                                tar:C|cpio:D) if [ -n "$rest" ]; then _bwimc_dirs+=("$rest"); _bwimc_dest="$rest"; fi ;;
                                cpio:F|cpio:O) [ -z "$rest" ] || _bwimc_files+=("$rest") ;;
                            esac
                            break ;;
                    esac
                done ;;
            *)
                _bwimc_opnds=$((_bwimc_opnds+1)); _bwimc_names+=("$t")
                if [ "$prog" = tar ] && [ "$i" = 1 ] && [[ $t != *[!a-zA-Z]* ]]; then
                    k=0
                    while [ "$k" -lt "${#t}" ]; do
                        c="${t:$k:1}"; k=$((k+1))
                        case "$c" in
                            x) _bwimc_x=1 ;;
                            O) ro=1 ;;
                            [fCbLNTXFHIKVg])
                                i=$((i+1))
                                if [ "$c" = T ] && [ "${#_bwimc_dirs[@]}" = 0 ]; then _bwimc_early=1; fi
                                if [ "$c" = C ] && [ "$i" -lt "$n" ]; then _bwimc_dirs+=("${_bwimc_toks[$i]}"); fi ;;
                        esac
                    done
                elif [ "${#_bwimc_dirs[@]}" = 0 ]; then
                    _bwimc_early=1
                fi ;;
        esac
        i=$((i+1))
    done
    _bwimc_so=0
    [ -z "$ro" ] || _bwimc_so=1
}

_bwimc_plain_word() {
    local w="$1"
    case "$w" in
        '"'?*'"'|"'"?*"'")
            w=${w#?}; w=${w%?}
            case "$w" in
                ' '*|*' '|*' /'*|*'/ '*) return 1 ;;
                *[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._/+,@:\ -]*) return 1 ;;
            esac ;;
        *) case "$w" in
            ''|*[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._/+,@:-]*) return 1 ;;
        esac ;;
    esac
    case "$w" in ..|../*|*/../*|*/..) return 1 ;; esac
    return 0
}

_bwimc_git_commit_target() {
    local clause_sp="$1" cwd="$2"
    local toks=() t tl v r i n dir="$cwd" gitdir_raw=""
    _BWIMC_GIT_TARGET_UNRESOLVED=0
    while IFS= read -r t; do toks+=("$t"); done < <(_bwimc_tokenize "$clause_sp")
    n=${#toks[@]}
    i=1
    while [ "$i" -lt "$n" ]; do
        t="${toks[$i]}"
        _tolower_ascii "$t"
        tl="$_TOLOWER_OUT"
        [ "$tl" = "commit" ] && break
        if [ "$t" = "-C" ]; then
            i=$((i+1)); v="${toks[$i]:-}"
            r=$(_bwimc_resolve_abs "$v" "$dir") && dir="$r" || _BWIMC_GIT_TARGET_UNRESOLVED=1
        elif [ "$t" = "--work-tree" ]; then
            i=$((i+1))
        fi
        i=$((i+1))
    done
    i=1
    while [ "$i" -lt "$n" ]; do
        t="${toks[$i]}"
        _tolower_ascii "$t"
        tl="$_TOLOWER_OUT"
        [ "$tl" = "commit" ] && break
        case "$t" in
            -C) i=$((i+1)) ;;
            --work-tree) i=$((i+1)) ;;
            --git-dir=*) gitdir_raw="${t#--git-dir=}" ;;
            --git-dir) i=$((i+1)); gitdir_raw="${toks[$i]:-}" ;;
        esac
        i=$((i+1))
    done
    if [ -n "$gitdir_raw" ]; then
        r=$(_bwimc_resolve_abs "$gitdir_raw" "$dir") && case "$r" in
            */.git) dir="${r%/.git}" ;;
            *) dir="$r" ;;
        esac || _BWIMC_GIT_TARGET_UNRESOLVED=1
    fi
    [ "$_BWIMC_GIT_TARGET_UNRESOLVED" = 1 ] && dir="$cwd"
    _BWIMC_GIT_TARGET_DIR="$dir"
}

_bwimc_cwd_check_sourced() {
    local cwd="$1"
    command -v git >/dev/null 2>&1 || return 0
    local branch_rc=0
    is_on_main "$cwd" || branch_rc=$?
    if [ "$branch_rc" -eq 0 ]; then
        local repo_root
        repo_root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || true)
        if [ -z "$repo_root" ] || [ ! -f "$repo_root/.single-writer" ]; then
            {
                echo "⛔ block-terminal-write-fence: refusing a write-shaped terminal command —"
                echo "    the effective repo is checked out on its default branch (main/master)."
                echo "    (command: $cmd)"
                echo "    (cwd: $cwd)"
                echo ""
                echo "    Feature work belongs in a worktree per CLAUDE.md, not on the primary"
                echo "    main checkout (write-on-main class). To proceed:"
                echo "      - run the command from a type/slug worktree, or"
                echo "      - touch \"$repo_root/.single-writer\" if this repo commits to main by design."
            } >&2
            exit 2
        fi
    fi
}

_bwimc_cwd_check_direct() {
    _bwimc_check_abs "$1" "cwd:$1 (git commit)"
}

_bwimc_ansic_ambig() {
    local s="$1" nx="$2" k=0 d h nul
    while [ "$k" -lt "${#s}" ]; do
        if [ "${s:$k:1}" != "\\" ]; then k=$((k+1)); continue; fi
        d="${s:$((k+1)):1}"; k=$((k+2)); nul=0
        case "$d" in
            x)
                if [ "${s:$k:1}" = '{' ]; then
                    case "${s:$((k+1)):1}" in
                        [0-9A-Fa-f]) _bwimc_deny "shell-ambiguous" "\$'$s'" "(\\x{…} decodes three ways)" "" ;;
                    esac
                    nul=1
                else
                    h=""
                    while [ "${#h}" -lt 2 ]; do
                        case "${s:$k:1}" in [0-9A-Fa-f]) h="$h${s:$k:1}"; k=$((k+1)) ;; *) break ;; esac
                    done
                    case "$h" in ''|0|00) nul=1 ;; esac
                fi ;;
            u|U)
                h=""
                while [ "${#h}" -lt "$([ "$d" = u ] && echo 4 || echo 8)" ]; do
                    case "${s:$k:1}" in [0-9A-Fa-f]) h="$h${s:$k:1}"; k=$((k+1)) ;; *) break ;; esac
                done
                case "$h" in ''|*[!0]*) [ -n "$h" ] || nul=1 ;; *) nul=1 ;; esac ;;
            [0-7])
                h="$d"
                while [ "${#h}" -lt 3 ]; do
                    case "${s:$k:1}" in [0-7]) h="$h${s:$k:1}"; k=$((k+1)) ;; *) break ;; esac
                done
                [ $((8#$h & 255)) = 0 ] && nul=1 ;;
            c) case "${s:$k:1}" in '@'|'`'|' ') nul=1 ;; esac; k=$((k+1)) ;;
        esac
        [ "$nul" = 1 ] || continue
        if [ "$k" -lt "${#s}" ]; then
            _bwimc_deny "shell-ambiguous" "\$'$s'" "(a NUL escape inside the span ends the name early)" ""
        fi
        case "$nx" in
            ''|' '|$'\t'|$'\n'|';'|'&'|'|'|'('|')'|'<'|'>') : ;;
            *) _bwimc_deny "shell-ambiguous" "\$'$s'$nx" "(a NUL escape ends the name before the word does)" "" ;;
        esac
    done
}

_bwimc_ambig_check() {
    local t="$1" k=0 n c run=0 j s _BWIMC_Q _BWIMC_ESC _BWIMC_ACT _BWIMC_DL
    case "$t" in *"\$'"*) : ;; *) return 0 ;; esac
    n=${#t}
    _bwimc_scan_init
    while [ "$k" -lt "$n" ]; do
        c="${t:$k:1}"
        if [ "$c" = "'" ] && [ "$run" -gt 0 ] && [ -z "$_BWIMC_Q" ] && [ "$_BWIMC_ESC" = 0 ]; then
            j=$((k+1)); s=""
            while [ "$j" -lt "$n" ] && [ "${t:$j:1}" != "'" ]; do
                if [ "${t:$j:1}" = "\\" ]; then s="$s${t:$j:2}"; j=$((j+2)); else s="$s${t:$j:1}"; j=$((j+1)); fi
            done
            if [ $((run % 2)) = 0 ]; then
                case "$s" in
                    *\\*) _bwimc_deny "shell-ambiguous" "\$\$'$s'" "(\$\$' is a plain quote to bash, ANSI-C to zsh)" "" ;;
                esac
            else
                _bwimc_ansic_ambig "$s" "${t:$((j+1)):1}"
            fi
        fi
        _bwimc_scan_step "$c"
        if [ "$c" = '$' ] && [ "$_BWIMC_ACT" = 1 ]; then run=$((run+1)); else run=0; fi
        k=$((k+1))
    done
}

_bwimc_flatten_pe() {
    local t="$1" o="" k=0 n=${#1} c d j q=0
    _BWIMC_PE="$t"
    # shellcheck disable=SC2016  # literal `${` is the glob pattern
    case "$t" in *'${'*) ;; *) return 0 ;; esac
    case "$t" in *[\"\']*) ;; *) return 0 ;; esac
    while [ "$k" -lt "$n" ]; do
        c="${t:$k:1}"
        if [ "$c" = "\\" ]; then o="$o${t:$k:2}"; k=$((k+2)); continue; fi
        if [ "$c" = '$' ] && [ "${t:$((k+1)):1}" = '{' ]; then
            d=1; j=$((k+2))
            while [ "$j" -lt "$n" ] && [ "$d" -gt 0 ]; do
                case "${t:$j:1}" in
                    "\\") j=$((j+1)) ;;
                    '"'|"'") q=1 ;;
                    '{') d=$((d+1)) ;;
                    '}') d=$((d-1)) ;;
                esac
                j=$((j+1))
            done
            if [ "$d" -eq 0 ]; then o="$o\${p}"; k=$j; continue; fi
            o="$o${t:$k}"; [ "$q" = 1 ] && _BWIMC_PE="$o"; return 0
        fi
        o+="$c"; k=$((k+1))
    done
    [ "$q" = 1 ] && _BWIMC_PE="$o"
    return 0
}
_bwimc_strip_comments() {
    local t="$1" o="" k=0 n c nx st="C" top prev="" run=0
    local hdok=1 hd=() hdd=() hdk=() hi j w q1 q2 dash body line chk found
    local hdre="^(\"[A-Za-z_][A-Za-z0-9_]*\"|'[A-Za-z_][A-Za-z0-9_]*'|[A-Za-z_][A-Za-z0-9_]*)\$"
    _BWIMC_NC="$t"
    case "$t" in
        \#*|*[[:space:]\;\&\|\(\)\<\>\`]\#*) : ;;
        *) return 0 ;;
    esac
    # shellcheck disable=SC2016  # literal `$[` is the glob pattern
    if [[ "$t" =~ (^|[^$])\(\( ]]; then hdok=0; fi
    case "$t" in *'$['*) hdok=0 ;; esac
    n=${#t}
    while [ "$k" -lt "$n" ]; do
        c="${t:$k:1}"; top="${st:$((${#st}-1)):1}"
        case "$top" in
            S) o+="$c"; k=$((k+1)); [ "$c" = "'" ] && st="${st%?}"; prev=w; continue ;;
            A)
                if [ "$c" = "\\" ]; then o="$o${t:$k:2}"; k=$((k+2)); continue; fi
                o+="$c"; k=$((k+1)); [ "$c" = "'" ] && st="${st%?}"; prev=w; continue ;;
        esac
        if [ "$c" = "\\" ]; then o="$o${t:$k:2}"; k=$((k+2)); prev=w; run=0; continue; fi
        if [ "$top" = D ]; then
            case "$c" in '"'|'$'|'`') : ;; *) o+="$c"; k=$((k+1)); continue ;; esac
        fi
        nx="${t:$((k+1)):1}"
        case "$c" in
            '$')
                if [ "$nx" = '(' ] && [ "${t:$((k+2)):1}" = '(' ]; then
                    st+="RR"; o="$o\$(("; k=$((k+3)); prev=w; run=0; continue
                elif [ "$nx" = '(' ]; then
                    st+="c"; o="$o\$("; k=$((k+2)); prev='('; run=0; continue
                elif [ "$nx" = '{' ]; then
                    st+="P"; o="$o\${"; k=$((k+2)); prev=w; run=0; continue
                fi
                o+="$c"; k=$((k+1)); prev=w; run=$((run+1)); continue ;;
            '`')
                if [ "$top" = B ]; then st="${st%?}"; prev=w; else st+="B"; prev=''; fi
                o+="$c"; k=$((k+1)); run=0; continue ;;
            '"')
                if [ "$top" = D ]; then st="${st%?}"; else st+="D"; fi
                o+="$c"; k=$((k+1)); prev=w; run=0; continue ;;
            "'")
                if [ $((run % 2)) = 1 ]; then st+="A"; else st+="S"; fi
                o+="$c"; k=$((k+1)); prev=w; run=0; continue ;;
        esac
        run=0
        case "$top" in
            P)
                case "$c" in '{') st+="P" ;; '}') st="${st%?}" ;; esac
                o+="$c"; k=$((k+1)); prev=w; continue ;;
            R)
                case "$c" in '(') st+="R" ;; ')') st="${st%?}" ;; esac
                o+="$c"; k=$((k+1)); prev=w; continue ;;
        esac
        case "$c" in
            '#')
                case "$prev" in
                    ''|' '|$'\t'|$'\n'|';'|'&'|'|'|'('|')'|'<'|'>')
                        while [ "$k" -lt "$n" ] && [ "${t:$k:1}" != $'\n' ]; do k=$((k+1)); done
                        continue ;;
                esac
                prev=w ;;
            '(') st+="p"; prev='(' ;;
            ')')
                case "$top" in
                    c) st="${st%?}"; prev=w ;;
                    p) st="${st%?}"; prev=')' ;;
                    *) prev=')' ;;
                esac ;;
            '<')
                if [ "$hdok" = 1 ] && [ "$nx" = '<' ] && [ "${t:$((k+2)):1}" != '<' ] && [ "${t:$((k-1)):1}" != '<' ]; then
                    j=$((k+2)); dash=0
                    [ "${t:$j:1}" = '-' ] && { dash=1; j=$((j+1)); }
                    while [ "${t:$j:1}" = ' ' ] || [ "${t:$j:1}" = $'\t' ]; do j=$((j+1)); done
                    w=""
                    while [ "$j" -lt "$n" ]; do
                        case "${t:$j:1}" in [[:space:]]|';'|'&'|'|'|'('|')'|'<'|'>') break ;; esac
                        w="$w${t:$j:1}"; j=$((j+1))
                    done
                    q1="${w//[!\']/}"; q2="${w//[!\"]/}"
                    if [ $(( ${#q1} % 2 )) = 0 ] && [ $(( ${#q2} % 2 )) = 0 ] && [ -n "${w//[\'\"\\]/}" ]; then
                        hd+=("${w//[\'\"\\]/}"); hdd+=("$dash")
                        if [[ "$w" =~ $hdre ]]; then hdk+=(1); else hdk+=(0); fi
                        o="$o${t:$k:$((j-k))}"; k=$j; prev=w; continue
                    fi
                fi
                prev="$c" ;;
            $'\n')
                prev="$c"
                if [ "${#hd[@]}" -gt 0 ]; then
                    j=$((k+1)); body=""; found=1
                    for hi in "${!hd[@]}"; do
                        found=0
                        while [ "$j" -lt "$n" ]; do
                            line="${t:$j}"; line="${line%%$'\n'*}"
                            j=$((j+${#line}+1))
                            chk="$line"
                            if [ "${hdd[$hi]}" = 1 ]; then while [ "${chk:0:1}" = $'\t' ]; do chk="${chk#?}"; done; fi
                            [ "$chk" = "${hd[$hi]}" ] && { body+="$line"$'\n'; found=1; break; }
                            [ "${hdk[$hi]}" = 1 ] && body+="$line"$'\n'
                        done
                        [ "$found" = 1 ] || break
                    done
                    hd=(); hdd=(); hdk=()
                    if [ "$found" = 1 ]; then
                        [ "$j" -le "$n" ] || { body="${body%?}"; j=$n; }
                        o="$o$c$body"; k=$j; continue
                    fi
                fi ;;
            ' '|$'\t'|';'|'&'|'|'|'>') prev="$c" ;;
            *) prev=w ;;
        esac
        o+="$c"; k=$((k+1))
    done
    _BWIMC_NC="$o"
}

_bwimc_cwd=$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null || true)
[ -n "$_bwimc_cwd" ] || _bwimc_cwd="$PWD"

case "$cmd" in
    *[$'\001'$'\002'$'\003'$'\004'$'\005'$'\006'$'\016']*)
        _bwimc_deny "marker-byte" "(raw control byte in command)" "" "" ;;
esac

_bwimc_home_taint=0
_bwimc_home_re='(^|[^A-Za-z0-9_$])HOME[+]?='
if [[ "$cmd" =~ $_bwimc_home_re ]]; then
    _bwimc_home_taint=1
else
    case "$cmd" in
        *OME*|*"\$'"*) [[ "$(_bwimc_unq "$cmd")" =~ $_bwimc_home_re ]] && _bwimc_home_taint=1 ;;
    esac
    # shellcheck disable=SC2016  # literal ERE
    _bwimc_sub='(\$\([^)]*\)|`[^`]*`)*'
    _bwimc_home_split_re="(^|[^A-Za-z0-9_\$])H${_bwimc_sub}O${_bwimc_sub}M${_bwimc_sub}E${_bwimc_sub}[+]?="
    [[ "$cmd" =~ $_bwimc_home_split_re ]] && _bwimc_home_taint=1
fi

_bwimc_cdpath_taint=0
if [ -n "${CDPATH:-}" ]; then
    _bwimc_cdpath_taint=1
else
    case "$cmd" in
        *CDPATH*) _bwimc_cdpath_taint=1 ;;
        *\"*|*\'*|*\\*) _bwimc_unqv "$cmd"; case "$_BWIMC_UNQ" in *CDPATH*) _bwimc_cdpath_taint=1 ;; esac ;;
    esac
fi

_bwimc_engine="${BWIMC_ENGINE:-regex}"
case "$_bwimc_engine" in
    regex|ast|both) ;;
    *) _bwimc_deny "ast-unresolved" "BWIMC_ENGINE=$_bwimc_engine" "(not regex, ast or both)" "" ;;
esac
{ [ "$_bwimc_sourced" = 0 ] && [ "${tool:-}" = Bash ]; } || _bwimc_engine=regex

_bwimc_ast_run() {
    local body="$1" st="$2" depth="$3" envj tree recs rec k f1 f2 f3 f4 cm nm rest b ht=false ct=false
    local dirs='{}' round=0 need p d c
    [ "$depth" -le 4 ] || _bwimc_deny "ast-unresolved" "(shell body)" "(shell bodies nested deeper than 4)" ""
    command -v shfmt >/dev/null 2>&1 || _bwimc_deny "ast-unresolved" "(shfmt not on PATH)" "" ""
    { [ "$_bwimc_home_taint" = 1 ] || [ -z "${HOME:-}" ]; } && ht=true
    [ "$_bwimc_cdpath_taint" = 1 ] && ct=true
    # swallow-ok: a parse failure denies on the next line
    tree=$(printf '%s' "$body" | shfmt -ln bash --to-json 2>/dev/null) \
        || _bwimc_deny "ast-unresolved" "$body" "(shfmt could not parse it)" ""
    while :; do
        envj=$(jq -nc --arg h "${HOME:-}" --argjson ht "$ht" --argjson ct "$ct" --arg c "$_bwimc_cwd" --argjson st "$st" \
            --argjson d "$dirs" '{home: $h, home_taint: $ht, cdpath_taint: $ct, cwd: $c, st: $st, dirs: $d}') \
            || _bwimc_deny "ast-unresolved" "(cwd state)" "" ""
        # swallow-ok: an engine failure denies on the next line
        recs=$(printf '%s' "$tree" | jq -j --argjson E "$envj" "$_BWIMC_AST_PROG" 2>/dev/null) \
            || _bwimc_deny "ast-unresolved" "$body" "(the tree holds a node the engine does not model)" ""
        case "$recs" in ''|*$'\036') ;; *) _bwimc_deny "ast-unresolved" "$body" "(truncated engine output)" "" ;; esac
        round=$((round + 1)); need=0
        [ "$round" -le 4 ] || break
        rest="$recs"
        while [ -n "$rest" ]; do
            rec="${rest%%$'\036'*}"; rest="${rest#*$'\036'}"
            case "$rec" in needpath$'\037'*) ;; *) continue ;; esac
            p="${rec#*$'\037'}"; d=false
            [ -d "$p" ] && [ -x "$p" ] && d=true
            c=$(guard_canon_path "$p" 2>/dev/null) || c="$p" # swallow-ok: an uncanonical path only narrows the mut match
            dirs=$(jq -c --arg p "$p" --arg c "${c%/}" --argjson d "$d" '. + {($p): {d: $d, c: $c}}' <<< "$dirs") \
                || _bwimc_deny "ast-unresolved" "$p" "(directory lookup)" ""
            need=1
        done
        [ "$need" = 1 ] || break
    done
    while [ -n "$recs" ]; do
        rec="${recs%%$'\036'*}"; recs="${recs#*$'\036'}"
        k="${rec%%$'\037'*}"; rest="${rec#*$'\037'}"
        f1="${rest%%$'\037'*}"; rest="${rest#*$'\037'}"
        f2="${rest%%$'\037'*}"; rest="${rest#*$'\037'}"
        f3="${rest%%$'\037'*}"
        case "$k" in
            chk) _bwimc_check_abs "$f1" "$f2" "$f3" ;;
            deny) _bwimc_deny "$f1" "$f2" "$f3" "" ;;
            cwd) _bwimc_cwd_check_direct "$f1" ;;
            root) _bwimc_chroot="$f1" ;;
            needpath) ;;
            reparse) _bwimc_ast_run "$f1" "$f2" $((depth + 1)) ;;
            dird)
                rest="${rest#*$'\037'}"
                f4="${rest%%$'\037'*}"; rest="${rest#*$'\037'}"
                cm="${rest%%$'\037'*}"
                rest="${rest#*$'\037'}"; nm="${rest%%$'\037'*}"
                case "$rest" in *$'\037'*) rest="${rest#*$'\037'}" ;; *) rest="" ;; esac
                if [ "$f3" = 1 ] || [ -d "$f1" ]; then
                    _bwimc_check_abs "$f1" "$f2" "$f4"
                    while [ -n "$rest" ]; do
                        b="${rest%%$'\037'*}"
                        case "$rest" in *$'\037'*) rest="${rest#*$'\037'}" ;; *) rest="" ;; esac
                        [ -n "$b" ] && _bwimc_check_abs "${f1%/}/$b" "$f2" "$cm"
                    done
                else
                    _bwimc_check_abs "$f1" "$f2" "$nm"
                fi ;;
            *) _bwimc_deny "ast-unresolved" "$body" "(unknown engine record: $k)" "" ;;
        esac
    done
}

IFS= read -r -d '' _BWIMC_AST_PROG <<'BWIMC_AST_EOF' || true # swallow-ok: read -d '' returns 1 at the heredoc's end
# bash-ast.jq — the shared Bash command model. Input: the
# `shfmt -ln bash --to-json` tree of ONE Bash command. `ba::model($env)`
# turns it into the normalized model a guard predicate reads, so the
# predicate never re-tokenizes text:
#
#   stmt  {k:"stmt", cmd, redirs:[redir], bg, neg}
#   cmd   {k:"call", assigns:[{name, w}], argv:[word]}
#         {k:"and"|"or"|"pipe", x:stmt, y:stmt}       a && b, a || b, a | b
#         {k:"sub"|"block", body:[stmt]}              ( … ) and { …; }
#         {k:"compound", t, bodies:[[stmt]], words:[word]}
#             if/while/for/case/select and a function body: bodies that run
#             zero or more times, in an order the predicate does not assume
#         {k:"other", t, words:[word]}                [[ ]], (( )), declare, let
#         {k:"wrap", t, body:[stmt]}                  time, coproc
#         null                                        a redirect-only `> f`
#   redir {op, fd, w:word, hdoc:{lit, text, words}|null}
#         A heredoc body is DATA: `text` is its literal text when it has no
#         expansion (`lit`), and the command substitutions inside it, which
#         DO run, sit in `words` like any other word's.
#   word  {raw, t:"lit"|"dyn"|"amb", vals, pfx, dynfirst, why, ak, subs}
#         t "lit": `vals` lists every word bash makes of it, after quote
#         removal, brace expansion (capped at 64), tilde and $HOME, each
#         {v, g, gp}: g = an unquoted glob character survived, gp = the
#         glob-free directory prefix the match lands under.
#         t "dyn": an expansion this model cannot evaluate; `pfx` is the
#         static text before it, `dynfirst` says the word STARTS dynamic.
#         t "amb": the word reads differently across the shells we run
#         under, or past a cap; `ak` is the guard deny kind, `why` the reason.
#         `subs` holds the stmt lists of every $(…), `…` and <(…) inside the
#         word: they run, so a predicate walks them like top-level code.
#
# Fail closed: a node kind this module does not know raises an error, and so
# does any jq failure, so the caller denies rather than guessing.

def _known: ["File","CallExpr","IfClause","WhileClause","ForClause","CaseClause",
  "Block","Subshell","BinaryCmd","FuncDecl","ArithmCmd","TestClause","DeclClause",
  "LetClause","TimeClause","CoprocClause","WordIter","CStyleLoop","Word","Lit",
  "SglQuoted","DblQuoted","ParamExp","CmdSubst","ArithmExp","ProcSubst","ExtGlob",
  "BinaryArithm","UnaryArithm","ParenArithm","BinaryTest","UnaryTest","ParenTest"];

def assert_known:
  ([.. | objects | .Type? // empty] | unique - _known) as $u
  | if ($u | length) > 0 then error("bash-ast: unknown node kind " + ($u | map(tostring) | join(",")))
    else . end;

# ---- words -------------------------------------------------------------
# A static segment is ENCODED: every quoted or escaped byte is preceded by
# \u0001, so brace, glob and tilde handling see only the live characters.
def _protect: gsub("(?<c>[\\[\\]{}*?,~\u0001])"; "\u0001\(.c)");
def _decode: gsub("\u0001(?<c>.)"; "\(.c)"; "s");

def _unq_lit: gsub("\\\\\n"; "") | gsub("\\\\(?<c>.)"; "\u0001\(.c)"; "s");
def _dq_lit: gsub("\\\\\n"; "") | gsub("\\\\(?<c>[$`\"\\\\])"; "\(.c)") | _protect;

# $'…' as bash 5 decodes it. Only escapes every shell we run under agrees on
# are decoded; \u, \U, \c, an unknown escape or a decoded control byte
# (other than tab and newline) or non-ASCII byte makes the word ambiguous.
def _ansic:
  [scan("\\\\(?:[0-7]{1,3}|x[0-9A-Fa-f]{1,2}|.)|[^\\\\]+|\\\\$"; "s")]
  | map(
      if startswith("\\") | not then {v: .}
      elif . == "\\" then {amb: "a trailing backslash"}
      else .[1:] as $e
        | ({"a":7,"b":8,"e":27,"E":27,"f":12,"n":10,"r":13,"t":9,"v":11,
            "\\":92,"'":39,"\"":34,"?":63}[$e]) as $m
        | if $m != null then {c: $m}
          elif ($e | test("^[0-7]{1,3}$")) then
            {c: ($e | explode | reduce .[] as $d (0; . * 8 + $d - 48))}
          elif ($e | test("^x[0-9A-Fa-f]{1,2}$")) then
            {c: ($e[1:] | ascii_downcase | explode
                 | reduce .[] as $d (0; . * 16 + (if $d >= 97 then $d - 87 else $d - 48 end)))}
          else {amb: ("the escape \\" + $e)} end
      end)
  | if any(.[]; has("amb")) then {amb: (map(.amb // empty) | first)}
    elif any(.[]; (has("c") and (.c > 126 or (.c < 32 and .c != 9 and .c != 10)))
                  or (has("v") and (.v | test("[^\\t\\n\\x20-\\x7e]")))) then
      {amb: "a decoded control or non-ASCII byte"}
    else {v: (map(if has("c") then ([.c] | implode) else .v end) | join(""))} end;

def _simple_pe: (keys - ["Type","Pos","End","Dollar","Rbrace","Short","Param"]) == [];

def _is_pwd_subst:
  (.Stmts | length) == 1
  and (.Stmts[0] | (.Redirs // []) == [] and .Cmd.Type? == "CallExpr"
       and (.Cmd.Assigns // []) == [] and (.Cmd.Args | length) == 1
       and (.Cmd.Args[0].Parts | length) == 1
       and .Cmd.Args[0].Parts[0].Type == "Lit" and .Cmd.Args[0].Parts[0].Value == "pwd");

def _raw_part:
  if .Type == "Lit" then .Value
  elif .Type == "SglQuoted" then (if .Dollar then "$'" else "'" end) + (.Value // "") + "'"
  elif .Type == "DblQuoted" then "\"" + ([.Parts[]? | _raw_part] | join("")) + "\""
  elif .Type == "ParamExp" then (if .Short then "$" + .Param.Value else "${" + (.Param.Value // "") + "…}" end)
  elif .Type == "CmdSubst" then "$(…)"
  elif .Type == "ProcSubst" then .Op + "…)"
  elif .Type == "ArithmExp" then "$((…))"
  elif .Type == "ExtGlob" then .Op + .Pattern.Value + ")"
  else "…" end;

# one word part to a list of segments: {s} static (encoded) or {d: kind}
def _segs($env; $dq):
  if .Type == "Lit" then [{s: (.Value | if $dq then _dq_lit else _unq_lit end)}]
  elif .Type == "SglQuoted" then
    if .Dollar then (.Value // "" | _ansic) as $a
      | if $a.amb then [{d: "amb", why: ("$'…' with " + $a.amb)}] else [{s: ($a.v | _protect)}] end
    else [{s: (.Value // "" | _protect)}] end
  elif .Type == "DblQuoted" then
    ([.Parts[]? | _segs($env; true)] | add // []) | if . == [] then [{s: ""}] else . end
  elif .Type == "ParamExp" then
    if _simple_pe and .Param.Value == "HOME" then
      if $env.home_taint then [{d: "amb", why: "HOME is reassigned in this command", ak: "home-reassigned"}]
      else [{s: ($env.home | _protect)}] end
    elif _simple_pe and .Param.Value == "PWD" then
      if $env.pwd_taint then [{d: "amb", why: "PWD is reassigned in this command"}] else [{d: "pwd"}] end
    else [{d: "param"}] end
  elif .Type == "CmdSubst" then if _is_pwd_subst then [{d: "pwd"}] else [{d: "subst"}] end
  elif .Type == "ProcSubst" then [{d: "psub"}]
  elif .Type == "ArithmExp" then [{d: "arith"}]
  elif .Type == "ExtGlob" then [{s: ((.Op | _protect) + "*" + (.Pattern.Value | _protect) + "\u0001)")}]
  else error("bash-ast: unknown word part " + (.Type | tostring)) end;

# ---- brace expansion over an encoded string -----------------------------
def _bclose($a; $i):
  def go($j; $d; $c):
    if $j >= ($a | length) then null
    elif $a[$j] == 1 then go($j + 2; $d; $c)
    elif $a[$j] == 123 then go($j + 1; $d + 1; $c)
    elif $a[$j] == 125 then (if $d == 0 then {close: $j, commas: $c} else go($j + 1; $d - 1; $c) end)
    elif $a[$j] == 44 and $d == 0 then go($j + 1; $d; $c + [$j])
    else go($j + 1; $d; $c) end;
  go($i + 1; 0; []);

# {x..y} and {x..y..step}: bash takes the step's magnitude and the endpoints'
# direction; a step of 0 counts as 1
def _terms($x; $y; $z):
  ((if $z == 0 then 1 else ($z | fabs) end) * (if $y >= $x then 1 else -1 end)) as $s
  | if ((($x - $y) | fabs) / ($s | fabs)) >= 64 then error("bash-ast: brace cap")
    else [range($x; $y + (if $s > 0 then 1 else -1 end); $s)] end;

def _seq($in):
  if ($in | test("^-?[0-9]{1,6}\\.\\.-?[0-9]{1,6}(\\.\\.-?[0-9]{1,6})?$")) then
    ($in | split("..")) as $e
    | ($e | map(tonumber)) as $n
    # a zero-padded endpoint pads every term to the wider endpoint, as bash does
    | (if any($e[:2][]; test("^-?0[0-9]")) then ($e[:2] | map(length) | max) else 0 end) as $w
    | [_terms($n[0]; $n[1]; $n[2] // 1)[]
       | (if . < 0 then "-" else "" end) as $sg | (fabs | tostring) as $d
       | $sg + ([range(0; $w - ($sg | length) - ($d | length))] | map("0") | join("")) + $d]
  elif ($in | test("^[A-Za-z]\\.\\.[A-Za-z](\\.\\.-?[0-9]{1,6})?$")) then
    ($in | explode) as $c
    | [_terms($c[0]; $c[3]; ($in[6:] | if . == "" then 1 else tonumber end))[] | [.] | implode | _protect]
  # a longer number is still a range in bash, but past what tonumber keeps exact
  elif ($in | test("^(-?[0-9]+\\.\\.-?[0-9]+|[A-Za-z]\\.\\.[A-Za-z])(\\.\\.-?[0-9]+)?$")) then error("bash-ast: brace cap")
  else null end;

# one word's first brace group expanded into its words, null when it has none
def _bstep:
  explode as $a
  | (def find($i):
       if $i >= ($a | length) then null
       elif $a[$i] == 1 then find($i + 2)
       elif $a[$i] == 123 then
         (_bclose($a; $i)) as $m
         | if $m == null then null
           elif ($m.commas | length) > 0 then {open: $i} + $m
           elif (($a[$i + 1:$m.close] | implode) as $in | ($in | test("\u0001") | not) and _seq($in) != null) then {open: $i} + $m
           else find($i + 1) end
       else find($i + 1) end;
     find(0)) as $f
  | if $f == null then null
    else ($a[:$f.open] | implode) as $pre | ($a[$f.close + 1:] | implode) as $suf
      | (if ($f.commas | length) > 0 then
           [[$f.open] + $f.commas, $f.commas + [$f.close]] | transpose | map($a[.[0] + 1:.[1]] | implode)
         else _seq($a[$f.open + 1:$f.close] | implode) end)
      | map($pre + . + $suf)
    end;

# a worklist, so the 64-word cap bounds the whole expansion, not each path
def _brace:
  def go($done; $todo):
    if ($todo | length) == 0 then $done
    else ($todo[0] | _bstep) as $x
      | if $x == null then go($done + [$todo[0]]; $todo[1:])
        elif ($done | length) + ($x | length) + ($todo | length) - 1 > 64 then error("bash-ast: brace cap")
        else go($done; $x + $todo[1:]) end
    end;
  go([]; [.]);

def _glob_pfx:
  # the encoded text before the first live glob character, cut back to its
  # directory ("./" when it names no directory), decoded
  (explode | . as $a
   | (def g($i): if $i >= ($a | length) then null
                 elif $a[$i] == 1 then g($i + 2)
                 elif ($a[$i] == 42 or $a[$i] == 63 or $a[$i] == 91) then $i
                 else g($i + 1) end; g(0)) as $p
   | if $p == null then null else ($a[:$p] | implode | _decode
       | if test("/") then sub("/[^/]*$"; "/") else "./" end) end);

def _tilde($env):
  if test("^([A-Za-z_][A-Za-z0-9_]*=)?~(/|$)") then
    if $env.home_taint then error("home-reassigned")
    else sub("^(?<p>([A-Za-z_][A-Za-z0-9_]*=)?)~"; "\(.p)\($env.home | _protect)") end
  elif test("^([A-Za-z_][A-Za-z0-9_]*=)?~") then error("tilde")
  else . end;

def _subs: [.. | objects | select(.Type? == "CmdSubst" or .Type? == "ProcSubst") | .Stmts];

def word($env):
  . as $w
  | ([.Parts[] | _raw_part] | join("")) as $raw
  | ([.Parts[] | _segs($env; false)] | add // []) as $segs0
  # a leading $(pwd)/$PWD is the cwd when a `/` or the word end follows it
  | (if ($segs0[0].d? == "pwd") and (($segs0 | length) == 1 or (($segs0[1].s? // "") | startswith("/")))
     then [{s: "."}] + $segs0[1:] else $segs0 end) as $segs
  | ([$w | _subs[]] | map(.)) as $subs
  | ([$segs[] | select(.d == "amb")] | first) as $amb
  | if $amb != null then {raw: $raw, t: "amb", why: $amb.why, ak: ($amb.ak // "ast-unresolved"), subs: $subs}
    elif any($segs[]; has("d")) then
      ([limit(($segs | map(has("d")) | index(true)); $segs[])] | map(.s) | join("")) as $p
      | ($p | try _tilde($env) catch "\u0000") as $pt
      | if $pt == "\u0000" then {raw: $raw, t: "amb", why: "a ~ prefix this model does not expand", ak: "ast-unresolved", subs: $subs}
        else {raw: $raw, t: "dyn", pfx: ($pt | (_glob_pfx // _decode)), dynfirst: ($segs[0] | has("d")), dk: (first($segs[] | select(has("d"))).d), subs: $subs} end
    else
      ($segs | map(.s) | join("")) as $enc
      | (try ($enc | _brace) catch null) as $alts
      | if $alts == null then {raw: $raw, t: "amb", why: "a brace expansion past 64 words", ak: "ast-unresolved", subs: $subs}
        else
          (try [$alts[] | _tilde($env)] catch ("\u0000" + .)) as $ex
          | if ($ex | type) == "string" then
              {raw: $raw, t: "amb", subs: $subs,
               why: (if $ex == "\u0000home-reassigned" then "HOME is reassigned in this command" else "a ~ prefix this model does not expand" end),
               ak: (if $ex == "\u0000home-reassigned" then "home-reassigned" else "ast-unresolved" end)}
            else {raw: $raw, t: "lit", subs: $subs,
                  vals: [$ex[] | _glob_pfx as $gp | {v: _decode, g: ($gp != null), gp: $gp}]} end
        end
    end;

# ---- statements ---------------------------------------------------------
def _hdoc($env):
  if . == null then null
  else
    (.Parts // []) as $p
    | ([$p[] | select(.Type != "Lit")] | length == 0) as $lit
    | {lit: $lit,
       text: (if $lit then ($p | map(.Value) | join("")) else null end),
       words: [{Parts: $p} | word($env)]}
  end;

def _redir($env):
  {op: .Op, fd: (.N.Value // null), w: (if .Word then (.Word | word($env)) else null end),
   hdoc: (.Hdoc | _hdoc($env))};

def _stmts($env):
  def st:
   def body: [(. // [])[] | st];
   def cm:
    .Type as $t
    | if $t == "CallExpr" then
        {k: "call", argv: [(.Args // [])[] | word($env)],
         assigns: [(.Assigns // [])[] | {name: .Name.Value, w: (if .Value then (.Value | word($env)) else null end),
                                         arr: [(.Array.Elems // [])[] | .Value | select(. != null) | word($env)]}]}
      elif $t == "BinaryCmd" then
        {k: ({"&&": "and", "||": "or", "|": "pipe", "|&": "pipe"}[.Op] // error("bash-ast: unknown operator " + .Op)),
         x: (.X | st), y: (.Y | st)}
      elif $t == "Subshell" then {k: "sub", body: (.Stmts | body)}
      elif $t == "Block" then {k: "block", body: (.Stmts | body)}
      elif $t == "IfClause" then
        {k: "compound", t: $t, words: [],
         bodies: [recurse(.Else // empty) | (.Cond, .Then) | body]}
      elif $t == "WhileClause" then {k: "compound", t: $t, words: [], bodies: [(.Cond | body), (.Do | body)]}
      elif $t == "ForClause" then
        {k: "compound", t: $t, bodies: [.Do | body],
         words: ([(.Loop.Items // [])[] | word($env)] + [.Loop | (.Init, .Cond, .Post) | select(. != null) | .. | objects | select(.Parts?) | word($env)])}
      elif $t == "CaseClause" then
        {k: "compound", t: $t, words: ([.Word | word($env)] + [(.Items // [])[] | (.Patterns // [])[] | word($env)]),
         bodies: [(.Items // [])[] | .Stmts | body]}
      elif $t == "FuncDecl" then {k: "compound", t: $t, words: [], bodies: [[.Body | st]]}
      elif $t == "TimeClause" or $t == "CoprocClause" then {k: "wrap", t: $t, posix: (.PosixFormat // false), body: [.Stmt | select(. != null) | st]}
      elif ($t == "ArithmCmd" or $t == "TestClause" or $t == "DeclClause" or $t == "LetClause") then
        {k: "other", t: $t, words: [.. | objects | select(has("Parts") and (has("Type") | not) or .Type? == "Word") | word($env)]}
      else error("bash-ast: unknown command kind " + ($t | tostring)) end;
   {k: "stmt", bg: (.Background // false), neg: (.Negated // false),
    redirs: [(.Redirs // [])[] | _redir($env)],
    cmd: (if .Cmd == null then null else (.Cmd | cm) end)};
  [(. // [])[] | st];

# A word's `subs` come out of word() as raw shfmt stmt lists; normalize them
# the same way, all the way down.
def stmts($env):
  _stmts($env) | ((.. | objects | select(has("subs")) | .subs) |= map(stmts($env)));

# The model of a whole File node.
# PWD is tainted when the text names it anywhere but a $PWD expansion's own
# parameter (an assignment, export, read, for-loop name, nameref …).
def model($env):
  assert_known
  | ([walk(if type == "object" and .Type? == "ParamExp" then del(.Param) else . end) | .. | strings | select(test("PWD"))] | length > 0) as $pt
  | .Stmts | stmts($env + {pwd_taint: $pt});

# The flat view: every simple command anywhere (inside substitutions and
# heredoc bodies too), with the redirects of the statement that holds it.
def calls:
  [.[] | recurse(
     (.cmd | select(. != null) | (.x, .y, (.body // [])[], ((.bodies // [])[][]))),
     (.. | objects | select(has("subs")) | .subs[][])
   ) | select(.k == "stmt")]
  | unique_by(tojson)
  | map({argv: (.cmd | if .k? == "call" then .argv else [] end), redirs});
# bash-ast-bwimc.jq — block-write-into-main-checkout as a predicate over the
# bash-ast model. Input: the shfmt JSON of one command. $E is
# {home, home_taint, cdpath_taint, cwd, st}: `cwd` the tool payload's cwd,
# `st` the cwd state the command starts in ({cwds, unres, stack}).
#
# The predicate decides WHICH paths a command writes and under which mode;
# the guard's own resolvers decide whether a path lands in a protected
# checkout. It prints records, each a field list joined by \u001f and ended
# by \u001e, for the guard to run in order:
#
#   chk  ABS RAW MODE         _bwimc_check_abs ABS RAW MODE
#   deny KIND RAW RESOLVED    _bwimc_deny KIND RAW RESOLVED
#   dird ABS RAW ISDIR DIRMODE CHILDMODE NOTDIRMODE BASE…
#        a destination whose meaning depends on whether ABS is a directory
#        (cp/mv/ln): ISDIR 1 = it is one by its option (-t); otherwise the
#        guard tests it. A directory is checked under DIRMODE and each
#        ABS/BASE under CHILDMODE; anything else is ABS under NOTDIRMODE.
#   cwd  ABS                  a git commit in the repo at ABS
#   root ABS                  the records up to the next `root` run behind a
#        chroot to ABS (empty: no chroot); the guard's _bwimc_chroot
#   reparse BODY STATE        a shell body (bash -c, eval, env -S, script -c,
#        su -c, a heredoc fed to a shell) to run through this predicate
#        again, starting in the cwd STATE (JSON)
#   needpath PATH             the predicate needs whether PATH is a searchable
#        directory, and its canonical form: the guard adds it to $E.dirs and
#        runs the predicate again; when acting on records it skips these
#
# A relative path is checked against EVERY directory the command may be in
# at that point: each cwd a cd may have reached and the payload cwd, since a
# cd can fail. An unknown cwd denies a relative target (unresolved-cd).


def isabs: test("^(/|[A-Za-z]:[/\\\\])");
def pjoin($b; $p): if ($p | isabs) then $p else ($b | sub("/+$"; "")) + "/" + $p end;
def mfo($v; $mode):
  if $mode == "entry" and ($v | test("(/|/\\.|/\\.\\.)$|^\\.\\.?$")) then "follow" else $mode end;
def base_of: split("/") | last;

# A word becomes one operand per word bash makes of it.
def operands: if .t == "lit" then . as $w | .vals[] | {k: "lit", raw: (if ($w.vals | length) > 1 then .v else $w.raw end), v, g, gp}
              else {k: .t, raw, pfx, dynfirst, why, ak, subs} end;
def mkop($s; $g):
  {k: "lit", v: $s, raw: $s, g: $g,
   gp: (if $g then ($s | sub("[*?\\[].*$"; "") | if test("/") then sub("/[^/]*$"; "/") else "./" end) else null end)};
# the operand minus its first $n characters (`of=X`, `-tX`, `--opt=X`)
def tail_op($n):
  if .k == "lit" then mkop(.v[$n:]; (.g and (.v[$n:] | test("[*?\\[]"))))
  elif .k == "dyn" then . + {pfx: (.pfx[$n:]), dynfirst: ((.pfx | length) <= $n), raw: (.raw[$n:])}
  else . end;
def tv: if .k == "lit" then .v else "" end;
def islong($full; $t): ($t | startswith("--")) and (($t[2:] | split("=")[0]) as $n | $n != "" and ($full | startswith($n)));
def lval($t): if ($t | test("=")) then ($t | sub("^[^=]*="; "")) else null end;

def rec_deny($k; $raw; $res): [["deny", $k, $raw, $res]];

# the records that check operand $o as a write under $mode, in cwd state $st
def target($o; $mode; $st):
  def at($p; $m):
    if ($p | isabs) then [["chk", $p, $o.raw, $m]]
    elif $st.unres then rec_deny("unresolved-cd"; $o.raw; $p)
    else [(($st.cwds + (if $st.jail then [] else [$E.cwd] end)) | unique)[] | ["chk", pjoin(.; $p), $o.raw, $m]] end;
  if $o.k == "amb" then rec_deny($o.ak; $o.raw; ($o.why // ""))
  elif $o.k == "psub" then []
  elif $o.k == "dyn" then
    if ($o.pfx | test("/")) then at($o.pfx | sub("/[^/]*$"; "/"); "follow")
    elif $o.dynfirst then []
    else at("./"; "follow") end
  elif $o.v == "" then []
  elif ($o.v | test("[\u0000-\u001f\u007f]")) then rec_deny("ast-unresolved"; $o.raw; "a control byte in the target")
  elif $o.g then at($o.gp; "follow")
  else at($o.v; mfo($o.v; $mode)) end;

# every absolute path a lit operand names in state $st (empty when unresolved)
def abs_all($o; $st):
  if ($o.v | isabs) then [$o.v] elif $st.unres then [] else [(($st.cwds + (if $st.jail then [] else [$E.cwd] end)) | unique)[] | pjoin(.; $o.v)] end;

def merge($a; $b):
  (($a.mut // []) + ($b.mut // []) | unique) as $m
  | if $a.unres or $b.unres then $a + {unres: true, mut: $m}
    else $a + {cwds: (($a.cwds + $b.cwds) | unique), mut: $m} | (if (.cwds | length) > 8 then .unres = true else . end) end;

# The cwd after `env -C`/`sudo -D` to operand $o from $st.
def chdir($o; $st):
  if $st.unres or $o.k != "lit" or $o.g then $st + {unres: true}
  elif ($o.v | test("[\u0000-\u001f\u007f]")) then $st + {unres: true}
  elif $E.cdpath_taint and ($o.v | test("^(/|\\./|\\.\\./|\\.$|\\.\\.$)") | not) then $st + {unres: true}
  elif ($o.v | isabs) then $st + {cwds: [$o.v]}
  else $st + {cwds: [$st.cwds[] | pjoin(.; $o.v)]} end;

def home_op: if $E.home_taint then {k: "amb", raw: "~", ak: "home-reassigned", why: ""} else mkop($E.home; false) end;

# A `cd`/`pushd` the shell may fail leaves the real cwd where it was, so the
# modelled one goes unresolved: a non-literal target, an extra operand, a
# redirect other than fd 0-2 to /dev/null, a relative target under the CDPATH
# taint, `-P` with `..`, a target that is not a searchable directory, or one
# an earlier command in this call removed, moved or chmod-ed (`mut`). Whether
# a path is a directory comes from $E.dirs ({path: {d, c}}, c = canonical);
# an unknown path prints `needpath PATH` for the guard to look up and run the
# predicate again.
def nullredir:
  ((.fd // "1") | IN("0", "1", "2")) and (.op | IN(">", ">>", "<", "&>", ">|"))
  and ([.w | operands] | length == 1 and .[0].k == "lit" and .[0].v == "/dev/null");
def muthit($p; $st):
  (($E.dirs // {})[$p].c // $p) as $c
  | any(($st.mut // [])[]; . == "*" or (. as $m | [$m, (($E.dirs // {})[$m].c // $m)] | any(.[]; . as $x | any($p, $c; (. + "/") | startswith($x + "/")))));
def cdgo($o; $st; $phys; $extra; $R):
  ($st + {unres: true}) as $u
  | if $st.jail or $o.k != "lit" or $o.g then {r: [], st: $u}
    elif ($o.v | test("[\u0000-\u001f\u007f]")) then {r: [], st: $u}
    elif ($o.v | isabs | not) and $st.unres then {r: [], st: $u}
    elif $extra or any($R[]; nullredir | not) then {r: [], st: $u}
    elif $E.cdpath_taint and ($o.v | test("^(/|\\./|\\.\\./|\\.$|\\.\\.$)") | not) then {r: [], st: $u}
    elif $phys and (("/" + $o.v + "/") | test("/\\.\\./")) then {r: [], st: $u}
    else (if ($o.v | isabs) then [$o.v] else [$st.cwds[] | pjoin(.; $o.v)] end) as $T
      | [$T[] | select(($E.dirs // {})[.] == null)] as $need
      | if ($need | length) > 0 then {r: [$need[] | ["needpath", .]], st: $u}
        elif any($T[]; $E.dirs[.].d != true) or any($T[]; muthit(.; $st)) then {r: [], st: $u}
        else {r: [], st: ($st + {cwds: $T, unres: false})} end
    end;

# The paths a simple command removes, moves or chmods, for muthit: the
# operands after an rm/rmdir/mv/chmod/… word, `*` for anything unresolved,
# for xargs, a find that deletes or execs, or a shell string naming one.
def mutnote($a; $st):
  def mverb: IN("rm", "rmdir", "mv", "chmod", "unlink", "rename", "chown", "chgrp", "setfacl");
  ($a | map(if .k == "lit" then .v else "" end)) as $t
  | (first(range(0; $a | length) as $i | select($a[$i].k == "lit" and ($t[$i] | base_of | mverb)) | $i) // null) as $vi
  | ([$a[] | select(.k == "lit" and (.v | test("\\s")) and (.v | test("(^|[\\s;&|(])(rm|rmdir|mv|chmod|unlink|find|xargs)([\\s;&|)]|$)")))] | length > 0) as $str
  | if any($t[]; base_of == "xargs") or $str
       or (any($t[]; base_of == "find") and any($t[]; IN("-delete", "-exec", "-execdir", "-ok", "-okdir"))) then ["*"]
    elif $vi == null then []
    else $a[$vi + 1:] as $ops
      | (reduce range(0; $ops | length) as $j ({dd: false, l: []};
          ($ops[$j] | tv) as $x
          | if (.dd | not) and $x == "--" then .dd = true
            elif $ops[$j].k == "lit" and $x == "" then .
            elif (.dd | not) and $ops[$j].k == "lit" and ($x | startswith("-")) then .
            elif $ops[$j].k != "lit" or $ops[$j].g or ($st.unres and ($x | isabs | not)) then .l += ["*"]
            else .l += [abs_all($ops[$j]; $st)[] | sub("/+$"; "") | if . == "" then "/" else . end] end)) | .l
    end;

# A body run as shell code: literal → parse it again; otherwise deny when its
# static text names a write.
def body_rec($txt; $lit; $st):
  if $lit then [["reparse", $txt, ($st | tojson)]]
  elif ($txt | test(">|(^|[^A-Za-z0-9_-])(tee|sed|cp|mv|rm|touch|truncate|ln|install|rsync|dd|tar|git|eval|bash|sh|zsh|dash|ksh|cd|pushd)([^A-Za-z0-9_-]|$)"))
  then rec_deny("unsafe-interp-body"; $txt; "")
  else [] end;
# A body built from a variable or from a substitution that reads repository or
# file data (git log/show/cat-file…, cat, head, `$(<f)`) can carry any write.
def datadeny($ops):
  def reader:
    (.argv[0].vals[0].v? // "" | base_of) as $p
    | ($p | IN("cat", "head", "tail", "tac", "less", "more", "nl", "od", "xxd", "strings", "base64", "sed", "awk", "cut", "sort", "uniq", "tr", "grep", "jq", "yq", "rev", "paste"))
      or ($p == "git" and ([.argv[1:][] | .vals[0].v? // ""] | map(select(startswith("-") | not)) | .[0] // "" | IN("log", "show", "cat-file", "blame", "grep", "diff", "rev-list", "notes", "var", "config", "describe", "for-each-ref", "shortlog", "format-patch", "archive")));
  [$ops[] | select(.k != "lit")
   | select((.raw | test("\\$[A-Za-z_{@*#?0-9!-]"))
            or any(.subs[]?[]? | .. | objects | select(.k? == "stmt");
                   (.cmd == null and any(.redirs[]; .op == "<")) or (.cmd.k? == "call" and (.cmd | reader))))]
  | if length > 0 then rec_deny("unsafe-interp-body"; .[0].raw; "a shell body read from a variable or from file data") else [] end;
def op_body($o; $st): body_rec(($o.v // $o.raw); ($o.k == "lit"); $st) + datadeny([$o]);

def optloop($a; $vals):
  # index of the first operand after leading options; $vals lists the
  # options that take the next word as their value
  def go($i): if $i >= ($a | length) then $i
              else ($a[$i] | tv) as $t
              | if $t == "--" then $i + 1
                elif ($t | startswith("-")) and $t != "-" then (if any($vals[]; . == $t) then go($i + 2) else go($i + 1) end)
                else $i end end;
  go(0);

# ---- verb predicates: $a = the operands after the program word ----------

def v_sed($a; $st):
  ($a | length) as $n
  | def go($i; $s):
      if $i >= $n then $s
      else $a[$i] as $o | ($o | tv) as $t
      | if $s.dd then go($i + 1; $s + {bare: ($s.bare + [$o])})
        elif $t == "--" then go($i + 1; $s + {dd: true})
        elif $t == "-e" or $t == "--expression" or $t == "-f" or $t == "--file" then go($i + 2; $s + {ef: true})
        elif ($t | test("^-[ef].|^--expression=|^--file=")) then go($i + 1; $s + {ef: true})
        elif ($t | startswith("--")) then
          if islong("expression"; $t) or islong("file"; $t) then go($i + (if ($t | test("=")) then 1 else 2 end); $s + {ef: true})
          elif islong("follow-symlinks"; $t) then go($i + 1; $s + {fs: true})
          elif islong("in-place"; $t) then go($i + 1; $s + {ip: true})
          else go($i + 1; $s) end
        elif ($t | startswith("-")) and $t != "-" then
          ($t[1:] | explode | map([.] | implode)) as $b
          | (first(range(0; $b | length) | select($b[.] == "i" or $b[.] == "e" or $b[.] == "f" or $b[.] == "l")) // null) as $k
          | if $k == null then go($i + 1; $s)
            elif $b[$k] == "i" then go($i + 1; $s + {ip: true})
            elif $b[$k] == "l" then go($i + 1; $s)
            else go($i + (if $k == ($b | length) - 1 then 2 else 1 end); $s + {ef: true}) end
        else go($i + 1; $s + {bare: ($s.bare + [$o])}) end
      end;
  go(0; {dd: false, ef: false, fs: false, ip: false, bare: []}) as $s
  | if $s.ip | not then []
    else (if $s.fs then "follow" else "entry" end) as $m
      | [($s.bare | if ($s.ef | not) and length >= 1 then .[1:] else . end)[] | target(.; $m; $st)[]] end;

def v_tee($a; $st):
  def go($i; $dd):
    if $i >= ($a | length) then []
    else ($a[$i] | tv) as $t
    | if ($dd | not) and $t == "--" then go($i + 1; true)
      elif ($dd | not) and ($t | startswith("-")) then go($i + 1; false)
      else target($a[$i]; "follow"; $st) + go($i + 1; $dd) end end;
  go(0; false);

def v_rmlike($verb; $a; $st):
  (if $verb == "rm" then "entry" else "follow" end) as $m
  | def go($i; $dd):
      if $i >= ($a | length) then []
      else ($a[$i] | tv) as $t
      | if $dd then target($a[$i]; $m; $st) + go($i + 1; true)
        elif $t == "--" then go($i + 1; true)
        elif ($t == "-s" or $t == "--size" or $t == "-r" or $t == "--reference") and $verb == "truncate" then go($i + 2; false)
        elif ($t | startswith("-")) then go($i + 1; false)
        else target($a[$i]; $m; $st) + go($i + 1; false) end end;
    go(0; false);

def opt_scan($t):
  if ($t | startswith("--")) then
    if islong("no-target-directory"; $t) then {bigt: true}
    elif islong("no-dereference"; $t) then {smalln: true}
    elif islong("remove-destination"; $t) then {rmdest: true}
    elif islong("force"; $t) then {force: true}
    elif islong("target-directory"; $t) then (lval($t) as $v | if ($v // "") != "" then {tdirs: (($t | length) - ($v | length))} else {twant: true} end)
    else {} end
  elif ($t | test("^-.")) then
    ($t[1:] | explode | map([.] | implode)) as $b
    | (first(range(0; $b | length) | select($b[.] == "t")) // null) as $k
    | ($b[: (if $k == null then ($b | length) else $k end)]) as $pre
    | {bigt: any($pre[]; . == "T"), smalln: any($pre[]; . == "n"), force: any($pre[]; . == "f")}
      + (if $k == null then {} elif $k < ($b | length) - 1 then {tdirs: ($k + 2)} else {twant: true} end)
  else {} end;

# cp/mv/ln: options, then the operand list and the target directory
def cpscan($a):
  def go($i; $s):
    if $i >= ($a | length) then $s
    else $a[$i] as $o | ($o | tv) as $t
    | if $s.dd then go($i + 1; $s + {ops: ($s.ops + [$o])})
      elif $t == "--" then go($i + 1; $s + {dd: true})
      elif ($t | startswith("-")) and $t != "-" then
        opt_scan($t) as $f
        # jq-alt-ok: an absent flag and a false one both mean unset
        | ($s + {bigt: ($s.bigt or ($f.bigt // false)), smalln: ($s.smalln or ($f.smalln // false)),
                  rmdest: ($s.rmdest or ($f.rmdest // false)), force: ($s.force or ($f.force // false))}) as $s2 # jq-alt-ok: an absent flag and a false one both mean unset
        | if $f.tdirs then go($i + 1; $s2 + {tdir: ($o | tail_op($f.tdirs))})
          elif $f.twant then go($i + 2; $s2 + {tdir: $a[$i + 1]})
          else go($i + 1; $s2) end
      else go($i + 1; $s + {ops: ($s.ops + [$o])}) end end;
  go(0; {dd: false, ops: [], tdir: null, bigt: false, smalln: false, rmdest: false, force: false});

def dird($d; $isdir; $dm; $cm; $nm; $srcs; $st):
  if $d.k == "lit" and ($d.g | not) and ($d.v != "") and ($d.v | test("[\u0000-\u001f\u007f]") | not) then
    if ($d.v | isabs | not) and $st.unres then rec_deny("unresolved-cd"; $d.raw; $d.v)
    else [abs_all($d; $st)[] | ["dird", ., $d.raw, (if $isdir then "1" else "0" end), $dm, $cm, $nm]
          + [$srcs[] | select(.k == "lit" and (.g | not)) | .v | base_of]] end
  else target($d; "follow"; $st) end;

def v_cpmv($verb; $a; $st):
  cpscan($a) as $s
  | ($verb == "mv" and $s.bigt) as $nodrf
  | ($verb == "cp" and $s.rmdest) as $rmdest
  | ($verb == "cp" and $s.force) as $force
  | (if $verb == "mv" or $rmdest then "entry" elif $force then "both" else "follow" end) as $cm
  | (if $s.tdir != null then {d: $s.tdir, srcs: $s.ops, isdir: true}
     elif ($s.ops | length) >= 2 then {d: $s.ops[-1], srcs: $s.ops[:-1], isdir: false}
     else null end) as $p
  | if $p == null then []
    else
      (if $verb == "mv" then [$p.srcs[] | target(.; "entry"; $st)[]] else [] end)
      + (if $nodrf and ($p.isdir | not) then target($p.d; "entry"; $st)
         else (($p.d.v // "") as $v
               | (if $verb == "mv" or $rmdest then mfo($v; "entry") elif $force then "both" else "follow" end)) as $nm
           | dird($p.d; $p.isdir; "follow"; $cm; $nm; $p.srcs; $st) end)
    end;

def v_ln($a; $st):
  cpscan($a) as $s
  | ($s.bigt or $s.smalln) as $nodrf
  | (if $s.tdir != null then {d: $s.tdir, srcs: $s.ops, isdir: true}
     elif ($s.ops | length) >= 2 then {d: $s.ops[-1], srcs: $s.ops[:-1], isdir: false}
     else null end) as $p
  | if $p == null then []
    elif $nodrf and ($p.isdir | not) then target($p.d; "entry"; $st)
    else dird($p.d; $p.isdir; "follow"; "entry"; mfo($p.d.v // ""; "entry"); $p.srcs; $st) end;

def v_install($a; $st):
  def go($i; $s):
    if $i >= ($a | length) then $s
    else $a[$i] as $o | ($o | tv) as $t
    | if $s.dd then go($i + 1; $s + {ops: ($s.ops + [$o])})
      elif $t == "--" then go($i + 1; $s + {dd: true})
      elif ($t | test("^-t.")) then go($i + 1; $s + {tdir: ($o | tail_op(2))})
      elif $t == "-t" or $t == "--target-directory" then go($i + 2; $s + {tdir: $a[$i + 1]})
      elif ($t | startswith("--target-directory=")) then go($i + 1; $s + {tdir: ($o | tail_op(19))})
      elif $t == "-d" or $t == "--directory" then go($i + 1; $s + {dm: true})
      elif any(("-m","--mode","-o","--owner","-g","--group","-S","--suffix","--strip-program"); . == $t) then go($i + 2; $s)
      elif ($t | startswith("-")) then go($i + 1; $s)
      else go($i + 1; $s + {ops: ($s.ops + [$o])}) end end;
  go(0; {dd: false, ops: [], tdir: null, dm: false}) as $s
  | if $s.tdir != null then target($s.tdir; "follow"; $st)
    elif $s.dm then [$s.ops[] | target(.; "follow"; $st)[]]
    elif ($s.ops | length) >= 2 then target($s.ops[-1]; "follow"; $st)
    else [] end;

def _rsync_vals: ["-e","-f","--filter","--exclude","--exclude-from","--include","--include-from","--files-from",
  "--temp-dir","-T","--backup-dir","--link-dest","--compare-dest","--copy-dest","--partial-dir","--log-file",
  "--log-file-format","--out-format","--password-file","--bwlimit","--timeout","--contimeout","--port",
  "--address","--sockopts","--usermap","--groupmap","--chown","--rsync-path","--rsh","--protocol",
  "--checksum-seed","--max-size","--min-size","--modify-window","--skip-compress","--chmod","-B",
  "--block-size","-M","--remote-option","--suffix","--max-delete","--iconv","--compress-level",
  "--checksum-choice","--write-batch","--only-write-batch","--read-batch","--stop-after"];

def v_rsync($a; $st):
  def go($i; $s):
    if $i >= ($a | length) then $s
    else $a[$i] as $o | ($o | tv) as $t
    | if $s.dd then go($i + 1; $s + {ops: ($s.ops + [$o])})
      elif $t == "--" then go($i + 1; $s + {dd: true})
      elif any(_rsync_vals[]; . == $t) then go($i + 2; $s)
      elif ($t | startswith("-")) then go($i + 1; $s)
      else go($i + 1; $s + {ops: ($s.ops + [$o])}) end end;
  go(0; {dd: false, ops: []}) as $s
  | if ($s.ops | length) < 2 then []
    else $s.ops[-1] as $d | ($d.v // $d.raw) as $v
      | if ($v | test("^[A-Za-z]:[/\\\\]")) then target($d; "follow"; $st)
        elif ($v | startswith("rsync://")) or ($v | split("/")[0] | test(":")) then []
        else target($d; "follow"; $st) end end;

def v_dd($a; $st):
  [$a[] | select((.v // .pfx // "") | startswith("of=")) | target(tail_op(3); "follow"; $st)[]];

def v_tar($a; $st):
  def go($i; $s):
    if $i >= ($a | length) then $s
    else $a[$i] as $o | ($o | tv) as $t
    | if $t == "--directory" then go($i + 2; $s + {dirs: ($s.dirs + [$a[$i + 1] | select(. != null)])})
      elif ($t | startswith("--directory=")) then go($i + 1; $s + {dirs: ($s.dirs + [$o | tail_op(12)])})
      elif $t == "--file" then go($i + 2; $s + {f: $a[$i + 1]})
      elif ($t | startswith("--file=")) then go($i + 1; $s + {f: ($o | tail_op(7))})
      elif $t == "--extract" or $t == "--get" then go($i + 1; $s + {x: true})
      elif any(("--create","--append","--update","--catenate","--concatenate","--delete"); . == $t) then go($i + 1; $s + {w: true})
      elif ($t | startswith("--")) then go($i + 1; $s)
      elif ($t | test("^-.")) then
        ($t[1:] | explode | map([.] | implode)) as $b
        | (first(range(0; $b | length) | select($b[.] | test("^[fCbLNTXFHIKVg]$"))) // null) as $k
        | ($b[: ($k // ($b | length))]) as $fl
        | ($s + {x: ($s.x or any($fl[]; . == "x")), w: ($s.w or any($fl[]; IN("c", "r", "u", "A")))}) as $s2
        | if $k == null then go($i + 1; $s2)
          elif $k < ($b | length) - 1 then
            go($i + 1; $s2 + (if $b[$k] == "C" then {dirs: ($s2.dirs + [$o | tail_op($k + 2)])}
                              elif $b[$k] == "f" then {f: ($o | tail_op($k + 2))} else {} end))
          else go($i + 2; $s2 + (if $a[$i + 1] == null then {}
                                 elif $b[$k] == "C" then {dirs: ($s2.dirs + [$a[$i + 1]])}
                                 elif $b[$k] == "f" then {f: $a[$i + 1]} else {} end)) end
      elif $i == 0 and ($t | test("^[a-zA-Z]+$")) then
        ($t | explode | map([.] | implode)) as $b
        | reduce $b[] as $c ({s: ($s + {x: ($s.x or any($b[]; . == "x")), w: ($s.w or any($b[]; IN("c", "r", "u", "A")))}), j: ($i + 1)};
            if ($c | test("^[fCbLNTXFHIKVg]$")) then
              (if $a[.j] == null then . elif $c == "C" then .s.dirs += [$a[.j]] elif $c == "f" then .s.f = $a[.j] else . end) | .j += 1
            else . end)
        | go(.j; .s)
      else go($i + 1; $s) end end;
  go(0; {x: false, w: false, f: null, dirs: []}) as $s
  # create, append, update and delete write the -f archive
  | (if $s.w and $s.f != null and ($s.f | tv) != "-" then target($s.f; "follow"; $st) else [] end)
  + if $s.x | not then []
    # an extract with no -C lands in the cwd
    else reduce ($s.dirs | if length == 0 then [mkop("."; false)] else . end)[] as $d ({c: null, r: []};
        (if $d.k == "lit" and ($d.g | not) and ($d.v | isabs | not) and .c != null and .c.k == "lit" and (.c.g | not)
         then mkop(.c.v + "/" + $d.v; false) + {raw: (.c.raw + "/" + $d.raw)} else $d end) as $c
        | {c: $c, r: (.r + target($c; "follow"; $st))})
      | .r end;

# git [opts] commit: the repo it commits in
def v_git($a; $st):
  def go($i; $s):
    if $i >= ($a | length) then null
    else ($a[$i] | tv) as $t
    | if ($t | ascii_downcase) == "commit" then $s
      elif $t == "-C" then go($i + 2; $s + {c: ($s.c + [$a[$i + 1]])})
      elif $t == "--git-dir" then go($i + 2; $s + {gd: $a[$i + 1]})
      elif ($t | startswith("--git-dir=")) then go($i + 1; $s + {gd: ($a[$i] | tail_op(10))})
      elif any(("--work-tree","-c","--namespace","--config-env","--exec-path","--super-prefix"); . == $t) then go($i + 2; $s)
      elif ($t | startswith("-")) then go($i + 1; $s)
      else null end end;
  go(0; {c: [], gd: null}) as $s
  | if $s == null then []
    elif $st.jail then rec_deny("chroot-git"; ([$a[] | .raw] | join(" ")); "")
    elif any(($s.c + [$s.gd | select(. != null)])[]; . == null or .k != "lit" or .g) then
      rec_deny("unresolved-git-target"; ([$a[] | .raw] | join(" ")); "")
    else (reduce $s.c[] as $c ($st; chdir($c; .))) as $d
      | (if $s.gd != null then chdir($s.gd | .v |= sub("/\\.git/*$"; "") | if .v == "" then .v = "/" else . end; $d) else $d end) as $g
      | if $g.unres then rec_deny("unresolved-cd"; "git commit"; "")
        else [(($g.cwds + (if ($s.c | length) == 0 and $s.gd == null then [$E.cwd] elif ($s.c + [$s.gd] | map(select(. != null)) | all(.v | isabs)) then [] else [$E.cwd] end)) | unique)[] | ["cwd", .]] end
    end;

def shells: ["bash","sh","zsh","dash","ksh","rbash","mksh","ash","busybox"];

# ---- the walk -----------------------------------------------------------

def own_words:
  ((.redirs[] | (.w, (.hdoc.words[]?))), (.cmd | select(. != null)
    | if .k == "call" then (.argv[], (.assigns[] | .w, .arr[]?))
      elif .k == "compound" or .k == "other" then .words[] else empty end))
  | select(. != null);

def write_redir: (.op | IN(">", ">>", ">|", "&>", "&>>", "<>")) or (.op == ">&" and ((.w.vals[0].v? // "x") | test("^([0-9]+|-)$") | not));

def go($st):
  def seq($l; $s0):
    reduce $l[] as $x ({r: [], st: $s0}; . as $acc | ($x | go($acc.st)) as $o | {r: ($acc.r + $o.r), st: $o.st});
  # one simple command: $a its operands, $R its statement's redirects
  def call($a; $R; $st):
    if ($a | length) == 0 then {r: [], st: $st}
    else $a[0] as $p | $a[1:] as $rest
    | if $p.k == "amb" then {r: rec_deny($p.ak; $p.raw; ($p.why // "")), st: $st}
      elif $p.k != "lit" then {r: [], st: $st}
      else ($p.v | base_of | ascii_downcase | sub("\\.exe$"; "")) as $n
      | ($rest | map(tv)) as $t
      | def after($i): call($rest[$i:]; $R; $st);
        def keep($r): {r: $r, st: $st};
        # the sign of each option that still waits for its name
        def ovals: if startswith("--") then "" else .[0:1] as $s | gsub("[^oO]"; "") | gsub("."; $s) end;
        def optname($s; $n): ($s + (ascii_downcase | gsub("[-_]"; ""))) as $o
          | if $o == "-noexec" or $o == "+exec" then true elif $o == "+noexec" or $o == "-exec" then false else $n end;
        def noexec($n): if startswith("--") then optname("-"; $n)
                        elif test("^-[A-NP-Za-np-z]*n") then true
                        elif test("^[+][A-NP-Za-np-z]*n") then false else $n end;
        # a shell that only checks the syntax keeps the plain next word
        def cbody($i; $v0; $n0):
          def go($j; $v; $n):
            if $j >= ($rest | length) then null
            else ($t[$j]) as $x
            | if $rest[$j].k != "lit" then {b: $rest[$j], n: $n}
              elif $x == "-" or $x == "--" then {b: $rest[$j + 1], n: $n}
              elif ($x | test("^[-+][A-Za-z0-9_-]+$")) then go($j + 1; $v + ($x | ovals); $x | noexec($n))
              elif $v != "" and ($x | test("^[A-Za-z][A-Za-z0-9_]*$")) then go($j + 1; $v[1:]; $x | optname($v[0:1]; $n))
              else {b: $rest[$j], n: $n} end end;
          go($i; $v0; $n0) | if .n then $rest[$i] else .b end;
        # $more run under the new root $ro: every absolute path it names is
        # checked as itself and mapped into the root (`root` records set the
        # guard's _bwimc_chroot), and its cwd is the root's `/`
        def jailed($ro; $more):
          if $st.jail then keep(rec_deny("unresolved-chroot"; $ro.raw; "a chroot inside a chroot"))
          elif $ro.k != "lit" or $ro.g or $ro.v == "" then keep(rec_deny("unresolved-chroot"; $ro.raw; ""))
          elif ($ro.v | test("^/+$")) then call($more; $R; $st)
          else abs_all($ro; $st) as $rs
            | if ($rs | length) != 1 then keep(rec_deny("unresolved-chroot"; $ro.raw; ""))
              else keep([["root", $rs[0]]] + (call($more; $R; {cwds: ["/"], unres: false, stack: [], jail: true}) | .r) + [["root", ""]]) end
          end;
        if $n == "cd" or $n == "pushd" then
          # options: -P -L -e -@ bundles only, so `cd -1/..` is an operand
          (def ci($j): if $j < ($t | length) and ($t[$j] | test("^-[PLe@]+$")) then ci($j + 1)
                       elif $j < ($t | length) and $t[$j] == "--" then $j + 1 else $j end;
           ci(0)) as $i
          | any($t[:$i][]; test("^-[a-zA-Z@]*P")) as $phys
          | $rest[$i] as $o
          | (($rest | length) > $i + 1) as $extra
          | if $o == null then
              if $n == "cd" then cdgo(home_op; $st; false; false; $R)
              elif (($st.stack // []) | length) > 0 then {r: [], st: ($st + {unres: true})}
              else {r: [], st: $st} end
            else ($st | if $n == "pushd" then .stack = ((.stack // []) + [{cwds, unres}]) else . end) as $s1
              | if ($o | tv) == "-" or (($o | tv) | test("^[+-][0-9]")) then {r: [], st: ($s1 + {unres: true})}
                else cdgo($o; $s1; $phys; $extra; $R) end
            end
        elif $n == "popd" then
          if ($rest | length) == 0 and (($st.stack // []) | length) > 0 then {r: [], st: ($st + $st.stack[-1] + {stack: $st.stack[:-1]})}
          else {r: [], st: ($st + {unres: true})} end
        elif $n == "command" then
          (optloop($rest; []) as $i | if any($t[:$i][]; test("^-[a-zA-Z]*[vV]")) then keep([]) else after($i) end)
        # `--` as the program: what `time -p --` and `nohup --` leave behind
        elif $n == "builtin" or $n == "nohup" or $n == "--" then after(0)
        elif $n == "exec" then after(optloop($rest; ["-a"]))
        elif $n == "time" then after(optloop($rest; ["-f","-o","--format","--output"]))
        elif $n == "setsid" then after(optloop($rest; []))
        elif $n == "nice" then after(optloop($rest; ["-n","--adjustment"]))
        elif $n == "timeout" then after(optloop($rest; ["-s","-k","--signal","--kill-after"]) + 1)
        elif $n == "stdbuf" then after(optloop($rest; ["-i","-o","-e","--input","--output","--error"]))
        elif $n == "ionice" then (if any($t[]; . == "-p" or . == "-P" or . == "-u") then keep([]) else after(optloop($rest; ["-c","-n","--class","--classdata"])) end)
        elif $n == "chrt" then (if any($t[]; . == "-p" or . == "--pid") then keep([]) else after(optloop($rest; ["-T","-P","-D"]) + 1) end)
        elif $n == "taskset" then (if any($t[]; test("^-[a-z]*p")) then keep([]) else after(optloop($rest; []) + 1) end)
        elif $n == "doas" then after(optloop($rest; ["-u","-C"]))
        elif $n == "xargs" then after(optloop($rest; ["-I","-L","-n","-P","-s","-d","-E","-a","--arg-file","--delimiter","--max-args","--max-procs","--max-chars","--max-lines","--replace","--eof"]))
        elif $n == "env" then
          def eg($i; $s):
            if $i >= ($rest | length) then $s + {i: $i}
            else $rest[$i] as $o | ($o | tv) as $x
            | if $x == "--" then eg($i + 1; $s + {dd: true})
              elif ($s.dd | not) and $x == "--chdir" then eg($i + 2; $s + {cd: $rest[$i + 1]})
              elif ($s.dd | not) and ($x | startswith("--chdir=")) then eg($i + 1; $s + {cd: ($o | tail_op(8))})
              elif ($s.dd | not) and $x == "--split-string" then $s + {S: $rest[$i + 1], i: ($i + 2)}
              elif ($s.dd | not) and ($x | startswith("--split-string=")) then $s + {S: ($o | tail_op(15)), i: ($i + 1)}
              elif ($s.dd | not) and ($x == "--unset" or $x == "--argv0") then eg($i + 2; $s)
              elif ($s.dd | not) and ($x | startswith("--")) then eg($i + 1; $s)
              elif ($s.dd | not) and $x == "-" then eg($i + 1; $s)
              # a short bundle: flags i0v, then at most one of C S u a whose
              # value is the bundle's rest or the next word; any other letter
              # is an option this model does not know
              elif ($s.dd | not) and ($x | startswith("-")) then
                if ($x | test("^-[i0v]*([CSua].*)?$")) then
                  ($x | capture("^-(?<f>[i0v]*)(?<l>[CSua]?)(?<v>.*)$")) as $m
                  | if $m.l == "" then eg($i + 1; $s)
                    else (if $m.v == "" then [$rest[$i + 1], 2] else [($o | tail_op(2 + ($m.f | length))), 1] end) as [$val, $adv]
                    | if $m.l == "C" then eg($i + $adv; $s + {cd: $val})
                      elif $m.l == "S" then $s + {S: $val, i: ($i + $adv)}
                      else eg($i + $adv; $s) end end
                else $s + {bad: $o, i: $i} end
              elif ($x | test("^[A-Za-z_][A-Za-z0-9_]*=")) or ($o.k == "dyn" and ($o.pfx | test("^[A-Za-z_][A-Za-z0-9_]*="))) then eg($i + 1; $s)
              else $s + {i: $i} end end;
          eg(0; {dd: false}) as $e
          | (if $e.cd then chdir($e.cd; $st) else $st end) as $cst
          | if $e.bad then keep(rec_deny("ast-unresolved"; $e.bad.raw; "an env option this model does not know"))
            elif $e.S then
              ($rest[$e.i:]) as $more
              | keep(body_rec((([$e.S] + $more) | map(.v // .raw) | join(" ")); all(([$e.S] + $more)[]; .k == "lit"); $cst) + datadeny([$e.S] + $more))
            else call($rest[$e.i:]; $R; $cst) | .st = $st end
        elif $n == "sudo" then
          def sg($i; $s):
            if $i >= ($rest | length) then $s + {i: $i}
            else $rest[$i] as $o | ($o | tv) as $x
            | if $x == "--" then $s + {i: ($i + 1)}
              elif $x == "--chdir" then sg($i + 2; $s + {cd: $rest[$i + 1]})
              elif ($x | startswith("--chdir=")) then sg($i + 1; $s + {cd: ($o | tail_op(8))})
              elif $x == "--chroot" then sg($i + 2; $s + {root: $rest[$i + 1]})
              elif ($x | startswith("--chroot=")) then sg($i + 1; $s + {root: ($o | tail_op(9))})
              elif $x == "--login" then sg($i + 1; $s + {login: true})
              elif any(("--user","--group","--close-from","--host","--prompt","--other-user","--role","--type","--command-timeout"); . == $x) then sg($i + 2; $s)
              elif ($x | startswith("--")) then sg($i + 1; $s)
              # a short bundle: flags, then at most one valued letter whose
              # value is the bundle's rest or the next word; `-i` starts in
              # the target user's home; any other letter fails closed
              elif ($x | test("^-[AbBEeHiKklnPSsVv]*([CDghpRrTtUu].*)?$")) and $x != "-" then
                ($x | capture("^-(?<f>[AbBEeHiKklnPSsVv]*)(?<l>[CDghpRrTtUu]?)(?<v>.*)$")) as $m
                | ($s + (if ($m.f | test("i")) then {login: true} else {} end)) as $s
                | if $m.l == "" then sg($i + 1; $s)
                  else (if $m.v == "" then [$rest[$i + 1], 2] else [($o | tail_op(2 + ($m.f | length))), 1] end) as [$val, $adv]
                  | if $m.l == "D" then sg($i + $adv; $s + {cd: $val})
                    elif $m.l == "R" then sg($i + $adv; $s + {root: $val})
                    else sg($i + $adv; $s) end end
              elif ($x | startswith("-")) and $x != "-" then $s + {bad: $o, i: $i}
              elif ($x | test("^[A-Za-z_][A-Za-z0-9_]*=")) then sg($i + 1; $s)
              else $s + {i: $i} end end;
          sg(0; {}) as $e
          | if $e.bad then keep(rec_deny("ast-unresolved"; $e.bad.raw; "a sudo option this model does not know"))
            elif $e.root != null and $e.cd then keep(rec_deny("unresolved-chroot"; $e.root.raw; "sudo -R with -D"))
            elif $e.root != null then jailed($e.root; $rest[$e.i:])
            else (if $e.login then $st + {unres: true} elif $e.cd then chdir($e.cd; $st) else $st end) as $cst
              | call($rest[$e.i:]; $R; $cst) | .st = $st end
        elif $n == "chroot" then
          (optloop($rest; ["--userspec","--groups"]) as $i
           | if $rest[$i] == null then keep([]) else jailed($rest[$i]; $rest[$i + 1:]) end)
        elif $n == "eval" then
          (if ($rest | length) == 0 then keep([])
           else {r: (body_rec(($rest | map(.v // .raw) | join(" ")); all($rest[]; .k == "lit"); $st) + datadeny($rest)),
                 st: (if any($rest[]; (.v // .raw) | test("(^|[^A-Za-z0-9_])(cd|pushd|popd)([^A-Za-z0-9_]|$)")) then $st + {unres: true} else $st end)} end)
        elif $n == "su" or $n == "runuser" or $n == "script" or $n == "flock" then
          (first(range(0; $rest | length) as $i
             | ($t[$i]) as $x
             | if ($x | test("^-[a-zA-Z]*c$")) or $x == "--command" then [$rest[$i + 1]]
               elif ($x | startswith("--command=")) then [$rest[$i] | tail_op(10)]
               else empty end) // [] | map(select(. != null)) | unique) as $b
          | (if $n == "flock" then
               (optloop($rest; ["-E","-w","--conflict-exit-code","--timeout"]) as $i | after($i + 1))
             elif $n == "runuser" and any($t[]; . == "-u" or . == "--user") then
               (optloop($rest; ["-u","--user","-g","--group","-G","--supp-group","-w","--whitelist-environment"]) as $i | after($i))
             else keep([]) end) as $run
          | if ($b | length) > 0 then keep([$b[] | op_body(.; $st)[]] + $run.r)
            else $run end
        elif any(shells[]; . == $n) then
          def sh($i; $v; $n):
            if $i >= ($rest | length) then {k: "stdin"}
            else ($t[$i]) as $x
            | if ($x | test("^-[a-zA-Z]*c[a-zA-Z]*$")) then {k: "c", b: cbody($i + 1; ($x | ovals); ($x | noexec($n)))}
              elif $x == "-o" or $x == "+o" or $x == "-O" or $x == "+O" then sh($i + 2; $v; (($t[$i + 1] // "") | optname($x[0:1]; $n)))
              elif $x == "--" then {k: "file"}
              elif $x == "--rcfile" or $x == "--init-file" then sh($i + 2; $v; $n)
              elif ($x | test("^[-+]")) and $rest[$i].k == "lit" then sh($i + 1; $v + ($x | ovals); ($x | noexec($n)))
              elif $v != "" then sh($i + 1; $v[1:]; ($x | optname($v[0:1]; $n)))
              else {k: "file"} end end;
          sh(0; ""; false) as $m
          | if $m.k == "c" then keep(if $m.b == null then [] else op_body($m.b; $st) end)
            elif $m.k == "stdin" then
              ([$R[] | select((.fd // "0") == "0" and (.op | IN("<<", "<<-", "<<<")))] | last) as $h
              | if $h == null then keep([])
                elif $h.hdoc != null then
                  keep(if $h.hdoc.lit then [["reparse", $h.hdoc.text, ($st | tojson)]] else rec_deny("unresolved-heredoc"; $p.raw; "") end)
                else keep([$h.w | operands] | if length == 1 then op_body(.[0]; $st) else rec_deny("ast-unresolved"; $h.w.raw; "") end)
              end
            else keep([]) end
        elif $n == "sed" then keep(v_sed($rest; $st))
        elif $n == "tee" then keep(v_tee($rest; $st))
        elif $n == "rm" or $n == "touch" or $n == "truncate" then keep(v_rmlike($n; $rest; $st))
        elif $n == "cp" or $n == "mv" then keep(v_cpmv($n; $rest; $st))
        elif $n == "ln" then keep(v_ln($rest; $st))
        elif $n == "install" then keep(v_install($rest; $st))
        elif $n == "rsync" then keep(v_rsync($rest; $st))
        elif $n == "dd" then keep(v_dd($rest; $st))
        elif $n == "tar" or $n == "gtar" or $n == "bsdtar" then keep(v_tar($rest; $st))
        elif $n == "git" then keep(v_git($rest; $st))
        # grep may be ugrep, whose --filter runs commands and --save-config writes
        elif ($n | IN("grep", "egrep", "fgrep", "ugrep", "ug")) and any($t[]; test("^--(filter|save-config)")) then
          keep(rec_deny("ast-unresolved"; $p.raw; "ugrep --filter or --save-config"))
        else keep([]) end
      end
    end;
  if type == "array" then seq(.; $st)
  else . as $S
  | [$S | own_words | .subs[] | go($st)] as $sg
  | ([$sg[].r[]]) as $sr
  | ($st + {mut: ((($st.mut // []) + [$sg[].st.mut[]?]) | unique)}) as $st
  | ([$S.redirs[] | select(write_redir) | .w | operands | target(.; "follow"; $st)[]]) as $rr
  | ($S.cmd) as $c
  | (if $c == null then {r: [], st: $st}
     elif $c.k == "call" then
       [$c.argv[] | operands] as $a
       | call($a; $S.redirs; $st) as $o
       | mutnote($a; $st) as $m
       | {r: ($o.r + [$m[] | select(. != "*" and ($E.dirs // {})[.] == null) | ["needpath", .]]),
          st: ($o.st + {mut: ((($o.st.mut // []) + $m) | unique)})}
     elif $c.k == "and" or $c.k == "or" then
       # `y` runs after x succeeded (&&) or failed (||): a failed x may have
       # moved the cwd part-way, so `||` starts y from both states
       ($c.x | go($st)) as $x
       | ($c.y | go(if $c.k == "and" then $x.st else merge($st; $x.st) end)) as $y
       | {r: ($x.r + $y.r), st: merge($st; merge($x.st; $y.st))}
     elif $c.k == "pipe" then
       ($c.x | go($st)) as $x | ($c.y | go($st)) as $y | {r: ($x.r + $y.r), st: merge($st; $y.st)}
     elif $c.k == "sub" then {r: ($c.body | go($st) | .r), st: $st}
     elif $c.k == "block" then ($c.body | go($st))
     elif $c.k == "compound" then
       (reduce $c.bodies[] as $b ($st; merge(.; ($b | go($st) | .st)))) as $m1
       | [$c.bodies[] | go($m1)] as $p2
       | {r: [$p2[].r[]], st: (reduce $p2[].st as $s ($m1; merge(.; $s)))}
     # zsh reads `time -p` as running a command named -p: the body may not run
     elif $c.k == "wrap" then ($c.body | go($st))
       | (if $c.t == "CoprocClause" then .st = $st elif $c.posix then .st = merge($st; .st) else . end)
     else {r: [], st: $st} end) as $o
  | {r: ($sr + $rr + $o.r), st: (if $S.bg then $st else $o.st end)}
  end;

# a field holding a separator byte would split into forged records
model($E) | go($E.st) | .r[] | map(tostring)
| if any(.[]; test("[\u001e\u001f]")) then ["deny", "ast-unresolved", "(shell body)", "(a raw 0x1e or 0x1f byte, the engine's record separators)"] else . end
| join("\u001f") + "\u001e"
BWIMC_AST_EOF

_bwimc_exotic_byte() {
    local LC_ALL=C
    case "$1" in
        *[!$' \t\n'!-~]*) return 0 ;;
    esac
    return 1
}
case "$cmd" in
    *'$'*|*'`'*|*'<<'*) _bwimc_orig_dynamic=1 ;;
    *) if _bwimc_exotic_byte "$cmd"; then _bwimc_orig_dynamic=1; else _bwimc_orig_dynamic=0; fi ;;
esac
_bwimc_one_cd_word() {
    local LC_ALL=C t="$1" n=0 re='(^|[^A-Za-z0-9_])(cd|pushd|popd|chdir)([^A-Za-z0-9_]|$)'
    _bwimc_exotic_byte "$t" && return 1
    t="${t//\'/}"; t="${t//\"/}"; t="${t//\\/}"; t="${t//\{/}"; t="${t//\}/}"; t="${t//,/}"; t="${t//\[/}"; t="${t//\]/}"
    while [[ $t =~ $re ]]; do
        n=$((n+1)); [ "$n" = 1 ] || return 1
        t="${t#*"${BASH_REMATCH[0]}"}"
    done
    [ "$n" = 1 ]
}
if _bwimc_one_cd_word "$cmd"; then _bwimc_orig_onecd=1; else _bwimc_orig_onecd=0; fi

_BWIMC_GE_RE='^bash[ ]+([A-Za-z0-9_./-]*scripts/vm/guest-exec\.sh)[ ]+[A-Za-z0-9_-]+([ ]+(--sudo|--timeout[ ]+[0-9]+))*[ ]+--[ ]+(.+)$'
_BWIMC_GE_ARGV_RE="^([A-Za-z0-9_./:,+@%=-]|'[^']*'|[ ])+\$"
_bwimc_guest_exec_only() {
    local s u p lib hd f e
    [ -z "${HIMMEL_VMSDK:-}" ] && [ -z "${HIMMEL_GUEST_EXEC_LOG:-}" ] || return 1
    [[ $1 =~ $_BWIMC_GE_RE ]] || return 1
    s="${BASH_REMATCH[1]}"
    [[ ${BASH_REMATCH[4]} =~ $_BWIMC_GE_ARGV_RE ]] || return 1
    case "$s" in *..*|*//*|./*|*/./*) return 1 ;; esac
    case "$s" in /*) u="$s" ;; *) u="$_bwimc_cwd/$s" ;; esac
    p=$(guard_canon_path "$u") || return 1
    [ "$p" = "$u" ] || return 1
    lib="${u%/vm/guest-exec.sh}/lib"
    [ ! -L "$lib" ] || return 1
    hd="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || return 1
    cmp -s "$u" "$hd/../vm/guest-exec.sh" || return 1
    for f in vmsdk.py vbox.py; do
        [ ! -L "$lib/$f" ] && cmp -s "$lib/$f" "$hd/../lib/$f" || return 1
    done
    [ ! -e "$lib/__pycache__" ] && [ ! -L "$lib/__pycache__" ] || return 1
    for e in "$lib"/*; do
        f="${e##*/}"
        case "$f" in
            *.py|*.pyc|*.pyo|*.so|*.pyd)
                [ ! -L "$e" ] && [ -f "$hd/../lib/$f" ] && cmp -s "$e" "$hd/../lib/$f" || return 1 ;;
            *) if [ -d "$e" ]; then [ -d "$hd/../lib/$f" ] || return 1; fi ;;
        esac
    done
}
if [ "${tool:-Bash}" = Bash ] && _bwimc_guest_exec_only "$cmd"; then
    if [ "$_bwimc_sourced" = 1 ]; then return 0; else exit 0; fi
fi

if [ "$_bwimc_engine" != regex ]; then
    _bwimc_ast_run "$cmd" "$(jq -nc --arg c "$_bwimc_cwd" '{cwds: [$c], unres: false, stack: []}')" 0
fi

_bwimc_hb=$(_bwimc_blank_heredocs "$cmd")

_bwimc_strip_comments "$_bwimc_hb"
_bwimc_readings=("$_bwimc_hb"); _bwimc_rmodes=(0)
[ "$_BWIMC_NC" = "$_bwimc_hb" ] || { _bwimc_readings+=("$_BWIMC_NC"); _bwimc_rmodes+=(0); }
_bwimc_hbq=0
_bwimc_hbn=$(_bwimc_blank_heredocs "$cmd" nest) || { _bwimc_hbq=$?; [ "$_bwimc_hbq" = 7 ] || exit "$_bwimc_hbq"; }
case "$_bwimc_hbn" in
    *"$_BWIMC_NL"*)
        _bwimc_readings+=("$_bwimc_hbn"); _bwimc_rmodes+=(1)
        _bwimc_strip_comments "$_bwimc_hbn"
        [ "$_BWIMC_NC" = "$_bwimc_hbn" ] || { _bwimc_readings+=("$_BWIMC_NC"); _bwimc_rmodes+=(1); } ;;
esac
if [ "$_bwimc_hbq" = 7 ] && [ "${#_bwimc_readings[@]}" -gt 1 ]; then
    _bwimc_keep=(); _bwimc_keepm=()
    for _bwimc_ki in "${!_bwimc_readings[@]}"; do
        [ "${_bwimc_rmodes[$_bwimc_ki]}" = 1 ] || continue
        _bwimc_keep+=("${_bwimc_readings[$_bwimc_ki]}"); _bwimc_keepm+=(1)
    done
    if [ "${#_bwimc_keep[@]}" -gt 0 ]; then
        _bwimc_readings=("${_bwimc_keep[@]}"); _bwimc_rmodes=("${_bwimc_keepm[@]}")
    fi
fi

_bwimc_redirect_op_of() {
    case "$1" in
        *'>'*) : ;;
        *'<'*) : ;;
        *) return 1 ;;
    esac
    if [[ "$1" =~ ^([0-9]*|\&)(\>\>?)(\|?)(.*)$ ]]; then
        _bwimc_op_rest="${BASH_REMATCH[4]}"
        _bwimc_op_write=1
        return 0
    fi
    case "$1" in
        *'<<'*) return 1 ;;
    esac
    if [[ "$1" =~ ^([0-9]*)(\<\>)(.*)$ ]]; then
        _bwimc_op_rest="${BASH_REMATCH[3]}"
        _bwimc_op_write=1
        return 0
    fi
    if [[ "$1" =~ ^([0-9]*)(\<)(.*)$ ]]; then
        _bwimc_op_rest="${BASH_REMATCH[3]}"
        _bwimc_op_write=0
        return 0
    fi
    return 1
}

_bwimc_skip_redirect_at() {
    local idx="$1"
    idx=$((idx+1))
    [ -n "$_bwimc_op_rest" ] || idx=$((idx+1))
    printf '%s' "$idx"
}

_bwimc_next_optval_idx() {
    local idx=$(( $1 + 1 ))
    while [ "$idx" -lt "$_bwimc_ntoks" ] && _bwimc_redirect_op_of "${_bwimc_toks[$idx]}"; do
        idx=$(_bwimc_skip_redirect_at "$idx")
    done
    printf '%s' "$idx"
}

_bwimc_is_shc_cflag() {
    case "$1" in
        --*) return 1 ;;
        -*) ;;
        *) return 1 ;;
    esac
    local rest="${1#-}"
    [ -n "$rest" ] || return 1
    case "$rest" in
        *[!a-zA-Z]*) return 1 ;;
    esac
    case "$rest" in
        *c*) return 0 ;;
    esac
    return 1
}

_bwimc_shc_noexec() {
    local sign="${2:-}"
    case "$1" in --*) sign=- ;; esac
    if [ -n "$sign" ]; then
        _tolower_ascii "${1//[-_]/}"
        case "$sign$_TOLOWER_OUT" in
            -noexec | +exec) _BWIMC_NOEXEC=1 ;;
            +noexec | -exec) _BWIMC_NOEXEC=0 ;;
        esac
    elif [[ $1 =~ ^-[A-NP-Za-np-z]*n ]]; then _BWIMC_NOEXEC=1
    elif [[ $1 =~ ^[+][A-NP-Za-np-z]*n ]]; then _BWIMC_NOEXEC=0; fi
}

_bwimc_shc_signs() {
    local o="${1//[!oO]/}"
    case "$1" in --*) o="" ;; esac
    _BWIMC_SIGNS="${o//?/${1:0:1}}"
}

_bwimc_shc_body_idx() {
    local idx="$1" w vals ended=0 next=$(($1 + 1))
    local -a words=("${@:2}")
    _bwimc_unqv "${words[$idx]}"
    _bwimc_shc_noexec "$_BWIMC_UNQ"
    _bwimc_shc_signs "$_BWIMC_UNQ"; vals=$_BWIMC_SIGNS
    idx=$((idx+1))
    while [ "$idx" -lt "${#words[@]}" ]; do
        if _bwimc_redirect_op_of "${words[$idx]}"; then
            idx=$(_bwimc_skip_redirect_at "$idx")
            continue
        fi
        [ "$ended" = 0 ] || break
        _bwimc_unqv "${words[$idx]}"; w=$_BWIMC_UNQ
        if [ "$w" = - ] || [ "$w" = -- ]; then
            ended=1
        elif [[ $w =~ ^[-+][A-Za-z0-9_-]+$ ]]; then
            _bwimc_shc_noexec "$w"
            _bwimc_shc_signs "$w"; vals="$vals$_BWIMC_SIGNS"
        elif [ -n "$vals" ] && [[ $w =~ ^[A-Za-z][A-Za-z0-9_]*$ ]]; then
            _bwimc_shc_noexec "$w" "${vals:0:1}"
            vals="${vals#?}"
        else
            break
        fi
        idx=$((idx+1))
    done
    [ "$_BWIMC_NOEXEC" = 0 ] || idx=$next
    printf '%s' "$idx"
}

_bwimc_shell_owns_cflag() {
    local end="$1" idx=0 w name by="" prev="" lock=0 in_find=0 in_sh=0 vals=""
    local -a words=("${@:2}") split=()
    _BWIMC_NOEXEC=0
    while [ "$idx" -lt "$end" ]; do
        if _bwimc_redirect_op_of "${words[$idx]}"; then idx=$(_bwimc_skip_redirect_at "$idx"); continue; fi
        _bwimc_unqv "${words[$idx]}"; w=$_BWIMC_UNQ
        idx=$((idx+1))
        if [ "$in_sh" = 1 ]; then
            case "$w" in
                - | --) return 1 ;;
                --rcfile | --init-file) vals="${vals}f" ;;
                [-+]*) _bwimc_shc_noexec "$w"; _bwimc_shc_signs "$w"; vals="$vals$_BWIMC_SIGNS" ;;
                *) [ -n "$vals" ] || return 1; _bwimc_shc_noexec "$w" "${vals:0:1}"; vals="${vals#?}" ;;
            esac
            continue
        fi
        if [ "$in_find" = 1 ]; then
            case "$w" in -exec | -execdir | -ok | -okdir) in_find=0 ;; esac
            continue
        fi
        case "$lock:$prev:$w" in
            1:-[wE]:* | 1:--timeout:* | 1:--conflict-exit-code:* | 1:*:-*) prev=$w; continue ;;
            1:*) lock=0; prev=""; continue ;;
        esac
        case "$by:$w" in
            command:-[vV]* | command:-p[vV]*) return 1 ;;
            env:--s* | env:-[!-]*S* | env:-S*)
                case "$w" in
                    --*=*) w=${w#*=} ;;
                    --* | -*S) _bwimc_unqv "${words[$idx]:-}"; w=$_BWIMC_UNQ; idx=$((idx+1)) ;;
                    *) w=${w#*S} ;;
                esac
                case "$w" in *[\'\"\$\\\`\#]*) return 1 ;; esac
                read -r -a split <<< "$w"
                words=(${split[@]+"${split[@]}"} "${words[@]:$idx}")
                end=$((end - idx + ${#split[@]})); idx=0; prev=""
                continue ;;
        esac
        _tolower_ascii "${w##*/}"; name=$_TOLOWER_OUT
        case "$name" in
            bash | sh | zsh | dash | ksh)
                case "$prev" in -u | -g | -I | -a | -C | -D | -U | --user | --group) prev=""; continue ;; esac
                in_sh=1; continue ;;
            grep | egrep | fgrep | rg) return 1 ;;
            flock) lock=1; prev=""; continue ;;
            find) in_find=1; continue ;;
            sudo | doas | env | timeout | nice | nohup | time | command | exec | builtin | stdbuf | setsid | ionice | chrt | xargs | runuser | unshare | nsenter) by=$name; prev=""; continue ;;
        esac
        case "$w" in
            --) prev="" ;;
            -*) prev=$w ;;
            [A-Za-z_]*=* | [0-9]* | '!' | if | then | elif | else | while | until | do | '{') prev="" ;;
            *) [ -n "$prev" ] || return 1; prev="" ;;
        esac
    done
    [ "$in_sh" = 1 ]
}

_bwimc_ib_note_quote() {
    local v=$1 LC_ALL=C
    case "$v" in
        \'*\'|\"*\") v=${v#?}; v=${v%?} ;;
    esac
    case "$v" in
        *[!A-Za-z0-9_./=:%+@,\ -]*) _bwimc_ib_q=1 ;;
    esac
}

_bwimc_ib_tf_re='^TIMEFORMAT=("[^"$`\\]*"|[A-Za-z0-9_.%:+,@/-]*)$'

_bwimc_ib_unq_words() {
    local u c w
    case "$1" in
        *[\'\"\\\$\`]*) ;;
        *) return 0 ;;
    esac
    u=$(_bwimc_unq "$1")
    while IFS= read -r c; do
        _bwimc_nonblank "$c" || continue
        while IFS= read -r w; do
            case "$w" in
                -*) case "$w" in *=*) _bwimc_cd_guard "${w#*=}"; _bwimc_check_target "${w#*=}" "$_bwimc_ecwd" ;; esac ;;
                *)  _bwimc_cd_guard "$w"; _bwimc_check_target "$w" "$_bwimc_ecwd"
                    case "$w" in *=*) _bwimc_cd_guard "${w#*=}"; _bwimc_check_target "${w#*=}" "$_bwimc_ecwd" ;; esac ;;
            esac
        done < <(_bwimc_tokenize "$c")
    done < <(_bwimc_split_clauses "$u")
}

_bwimc_ib_end_re='^([[:space:]]*[a-z][a-z0-9_]*([[:space:]]+[A-Za-z0-9_./-]+)*)[[:space:]]*[)][[:space:]]*$'
_bwimc_ib_lib_fn() {
    local w
    [[ $1 =~ ^[a-z][a-z0-9]*(_[a-z0-9]+)+$ ]] || return 1
    [ -z "$(type -t "$1")" ] || return 1
    for w in "${@:2}"; do [[ $w =~ ^/[A-Za-z0-9_./-]+$ ]] || return 1; done
}

_bwimc_check_interp_body() {
    local kind="$2" toks=() t t2 n i j0 cidx body="" _bwimc_ibody_clause="" _bwimc_ib_text="" _bwimc_ib_texts=() \
        _bwimc_ibody_clause_sp="" _bwimc_ibc_toks=() _bwimc_ibc_n=0 _bwimc_m="" _bwimc_ib_cw=0 _bwimc_ib_ro=0 _bwimc_ib_forlist=0 _bwimc_ib_fwords="" _bwimc_ib_fw="" _bwimc_ib_fchk=0 \
        _bwimc_ibody_saved_ecwd="" _bwimc_ibody_saved_unres=""
    toks=()
    while IFS= read -r t; do toks+=("$t"); done < <(_bwimc_tokenize "$1")
    n=${#toks[@]}
    j0=1
    if [ "$kind" = wrap ]; then
        i=0
        while [ "$i" -lt "$n" ]; do
            case "${toks[$i]}" in
                [A-Za-z_]*=*|'!'|if|then|elif|else|while|until|do|'{') i=$((i+1)) ;;
                *) break ;;
            esac
        done
        if [ "$i" -lt "$n" ]; then
            _bwimc_unqv "${toks[$i]}"; t=$_BWIMC_UNQ; t="${t##*/}"
            _tolower_ascii "$t"; t="${_TOLOWER_OUT%.exe}"
            case "$t" in
                grep|egrep|fgrep)
                    t="${1//[\'\"\\]/}"
                    # shellcheck disable=SC2016  # literal `$(` is the glob pattern
                    case "$1" in
                        *'`'*|*'$('*|*'<('*|*'>('*) ;;
                        *) case "$t" in
                               *--[Ff][Ii][Ll]*|*--[Ss][Aa]*) ;;
                               *) return 0 ;;
                           esac ;;
                    esac ;;
            esac
        fi
        kind=""; i=0; t2=""
        while [ "$i" -lt "$n" ]; do
            _bwimc_unqv "${toks[$i]}"; t=$_BWIMC_UNQ
            case "$t2:$t" in
                split:*) t="${t%%[[:space:]]*}"; t2="env" ;;
                env:--split-string=*) t="${t#*=}"; t="${t%%[[:space:]]*}" ;;
                env:--s* | env:-S | env:-[!-]*S) t2="split" ;;
                env:-S* | env:-[!-]*S*) t="${t#*S}"; t="${t%%[[:space:]]*}" ;;
            esac
            t="${t##*/}"
            _tolower_ascii "$t"; t="${_TOLOWER_OUT%.exe}"
            [ "$t" != env ] || t2="env"
            case "$t" in
                eval) kind="eval"; break ;;
                bash|sh|zsh|dash|ksh|su|runuser|flock) kind=shc; break ;;
            esac
            i=$((i+1))
        done
        [ -n "$kind" ] || return 0
        j0=$((i+1))
    fi
    _bwimc_ib_q=0; _bwimc_ib_raw=""
    if [ "$kind" = eval ]; then
        i=$j0
        while [ "$i" -lt "$n" ]; do
            [ -n "$body" ] && body="$body "
            body="$body$(_bwimc_unq "${toks[$i]}")"
            _bwimc_ib_note_quote "${toks[$i]}"
            i=$((i+1))
        done
    else
        cidx=-1
        i=$j0
        while [ "$i" -lt "$n" ]; do
            if _bwimc_is_shc_cflag "$(_bwimc_unq "${toks[$i]}")"; then
                cidx=$((i+1))
                if _bwimc_shell_owns_cflag "$i" "${toks[@]}"; then cidx=$(_bwimc_shc_body_idx "$i" "${toks[@]}"); fi
                break
            fi
            i=$((i+1))
        done
        if [ "$cidx" -ge 0 ] && [ "$cidx" -lt "$n" ]; then
            body=$(_bwimc_unq "${toks[$cidx]}")
            _bwimc_ib_note_quote "${toks[$cidx]}"
            case "${toks[$cidx]}" in
                \"?*\")
                    t=${toks[$cidx]#?}; t=${t%?}
                    case "$t" in
                        *[\"\'\\$\`!]*) ;;
                        *) _bwimc_ib_raw=${t//$'\006'/$'\n'}; _bwimc_ib_q=0 ;;
                    esac ;;
                \'?*\')
                    t=${toks[$cidx]#?}; t=${t%?}
                    case "$t" in
                        *\'*) ;;
                        *) _bwimc_ib_raw=${t//$'\006'/$'\n'}; _bwimc_ib_q=0 ;;
                    esac ;;
            esac
        fi
    fi
    [ -n "$body" ] || return 0
    _bwimc_ambig_check "$body"
    case "$body" in
        *'>'*) : ;;
        *) case "$(printf '%s' "$body" | tr '[:upper:]' '[:lower:]')" in
               *cp*|*mv*|*rm*|*touch*|*truncate*|*tar*|*unzip*|*ln*|*tee*|*sed*|*install*|*rsync*|*dd*|*cd*|*pushd*|*git*|*commit*|*mktemp*) : ;;
               *) return 0 ;;
           esac ;;
    esac
    _bwimc_ibody_saved_ecwd="$_bwimc_ecwd"
    _bwimc_ibody_saved_unres="$_bwimc_ecwd_unres"
    _bwimc_ibody_saved_pushn="$_bwimc_ecwd_pushn"
    _bwimc_ibody_saved_first="${_bwimc_ecwd_first:-0}"; _bwimc_ibody_saved_sure="${_bwimc_ecwd_sure:-0}"
    _bwimc_ecwd_first=0; _bwimc_ecwd_sure=0
    _bwimc_strip_comments "$body"
    if [ -n "$_bwimc_ib_raw" ]; then
        _bwimc_strip_comments "$_bwimc_ib_raw"
        _bwimc_ib_texts=("$_bwimc_ib_raw")
        [ "$_BWIMC_NC" = "$_bwimc_ib_raw" ] || _bwimc_ib_texts+=("$_BWIMC_NC")
    else
        _bwimc_ib_texts=("$body")
        [ "$_BWIMC_NC" = "$body" ] || _bwimc_ib_texts+=("$_BWIMC_NC")
    fi
    for _bwimc_ib_text in "${_bwimc_ib_texts[@]}"; do
    _bwimc_ecwd="$_bwimc_ibody_saved_ecwd"
    _bwimc_ecwd_unres="$_bwimc_ibody_saved_unres"
    _bwimc_ecwd_pushn="$_bwimc_ibody_saved_pushn"
    _bwimc_ib_fwords=""; _bwimc_ib_lib=0
    while IFS= read -r _bwimc_ibody_clause; do
        _bwimc_nonblank "$_bwimc_ibody_clause" || continue
        _bwimc_clause_unpipe _bwimc_ibody_clause
        if [ "$_bwimc_ib_lib" = 1 ] && [[ $_bwimc_ibody_clause =~ $_bwimc_ib_end_re ]]; then
            _bwimc_ibody_clause=${BASH_REMATCH[1]}
        fi
        _bwimc_ibody_clause_sp=$(_bwimc_space_before_redirects "$_bwimc_ibody_clause")
        _bwimc_ecwd_track "$_bwimc_ibody_clause_sp" "$_bwimc_clause_piped"
        if _bwimc_m=$(printf '%s' "$_bwimc_ibody_clause_sp" | tr '[:upper:]' '[:lower:]' | grep -E '^[[:space:]]*git(\.exe)?([[:space:]]+-[^[:space:]]+([[:space:]]+[^[:space:]]+)?)*[[:space:]]+commit([[:space:]]|$)') && [ -n "$_bwimc_m" ]; then
            _bwimc_git_commit_target "$_bwimc_ibody_clause_sp" "$_bwimc_ecwd"
            if [ "$_BWIMC_GIT_TARGET_UNRESOLVED" = 1 ]; then
                _bwimc_deny "unresolved-git-target" "$1" "$_BWIMC_GIT_TARGET_DIR" ""
            fi
            if [ "$_bwimc_sourced" = 1 ]; then
                _bwimc_cwd_check_sourced "$_BWIMC_GIT_TARGET_DIR"
            else
                _bwimc_cwd_check_direct "$_BWIMC_GIT_TARGET_DIR"
            fi
        fi
        _bwimc_ibc_toks=()
        while IFS= read -r t; do _bwimc_ibc_toks+=("$t"); done < <(_bwimc_tokenize "$_bwimc_ibody_clause_sp")
        _bwimc_ibc_n=${#_bwimc_ibc_toks[@]}
        _bwimc_ib_cw=0; _bwimc_ib_ro=0; _bwimc_ib_forlist=0
        _bwimc_ib_nosub=1
        # shellcheck disable=SC2016  # literal `$(` is the glob pattern
        case "$_bwimc_ibody_clause_sp" in
            *'`'*|*'$('*|*'<('*|*'>('*) _bwimc_ib_nosub=0 ;;
        esac
        _bwimc_ib_new=$_bwimc_ib_nosub
        [ "$_bwimc_ib_q" = 0 ] || _bwimc_ib_new=0
        case "$_bwimc_ibody_clause_sp" in
            *[!A-Za-z0-9_./=:%+@,\ -]*) _bwimc_ib_new=0 ;;
        esac
        while [ "$_bwimc_ib_cw" -lt "$_bwimc_ibc_n" ]; do
            case "${_bwimc_ibc_toks[$_bwimc_ib_cw]}" in
                '!'|'{'|'}'|if|then|elif|else|fi|while|until|do|done) _bwimc_ib_cw=$((_bwimc_ib_cw+1)) ;;
                time) [ "$_bwimc_ib_new" = 1 ] || break; _bwimc_ib_cw=$((_bwimc_ib_cw+1)) ;;
                *) break ;;
            esac
        done
        if [ -n "$_bwimc_ib_fwords" ]; then
            _bwimc_ib_fchk=0
            case "$_bwimc_ibody_clause_sp" in
                *'$'*|*'>'*|*'<'*) _bwimc_ib_fchk=1 ;;
            esac
            if [ "$_bwimc_ib_cw" -lt "$_bwimc_ibc_n" ]; then
                case "${_bwimc_ibc_toks[$_bwimc_ib_cw]}" in
                    sleep|test|'['|'[['|true|false|:|echo|printf|for) : ;;
                    *) _bwimc_ib_fchk=1 ;;
                esac
            fi
            if [ "$_bwimc_ib_fchk" = 1 ]; then
                for _bwimc_ib_fw in $_bwimc_ib_fwords; do
                    _bwimc_cd_guard "$_bwimc_ib_fw"; _bwimc_check_target "$_bwimc_ib_fw" "$_bwimc_ecwd"
                done
            fi
        fi
        if [ "$_bwimc_ib_cw" -lt "$_bwimc_ibc_n" ]; then
            case "${_bwimc_ibc_toks[$_bwimc_ib_cw]}" in
                sleep|test|'['|'[['|true|false|:|echo|printf)
                    [ "$_bwimc_ib_nosub" = 1 ] && _bwimc_ib_ro=1 ;;
                source|.)
                    [ "$_bwimc_ib_new" = 1 ] && { _bwimc_ib_cw=$((_bwimc_ib_cw+2)); _bwimc_ib_lib=1; } ;;
                for)
                    if [ "$_bwimc_ib_new" = 1 ] && [ "${_bwimc_ibc_toks[$((_bwimc_ib_cw+2))]:-}" = in ] &&
                        [[ "${_bwimc_ibc_toks[$((_bwimc_ib_cw+1))]}" =~ ^[a-z][a-z0-9_]*$ ]]; then
                        _bwimc_ib_cw=$((_bwimc_ib_cw+3)); _bwimc_ib_forlist=1
                    fi ;;
                TIMEFORMAT=*|[A-Za-z_]*)
                    if [ "$_bwimc_ib_lib" = 1 ] && [ "$_bwimc_ib_new" = 1 ] && [ "$_bwimc_ibc_n" -gt $((_bwimc_ib_cw+1)) ] &&
                        _bwimc_ib_lib_fn "${_bwimc_ibc_toks[@]:$_bwimc_ib_cw}"; then
                        _bwimc_ib_cw=$((_bwimc_ib_cw+1))
                    elif [ "$_bwimc_ibc_n" -eq $((_bwimc_ib_cw+1)) ]; then
                        if [ "$_bwimc_ib_new" = 1 ] && [[ "${_bwimc_ibc_toks[$_bwimc_ib_cw]}" =~ ^(TIMEFORMAT=|[A-Za-z_][A-Za-z0-9_]*$) ]]; then
                            _bwimc_ib_ro=1
                        elif [ -n "$_bwimc_ib_raw" ] && [ "$_bwimc_ib_nosub" = 1 ] && [[ "${_bwimc_ibc_toks[$_bwimc_ib_cw]}" =~ $_bwimc_ib_tf_re ]]; then
                            _bwimc_ib_ro=1
                        fi
                    fi ;;
            esac
        fi
        i=0
        while [ "$i" -lt "$_bwimc_ibc_n" ]; do
            t="${_bwimc_ibc_toks[$i]}"
            if _bwimc_redirect_op_of "$t"; then
                if [ -n "$_bwimc_op_rest" ]; then
                    case "$_bwimc_op_rest" in
                        '&'*) : ;;
                        *) [ "$_bwimc_op_write" = 1 ] && { _bwimc_cd_guard "$_bwimc_op_rest"; _bwimc_check_target "$_bwimc_op_rest" "$_bwimc_ecwd"; } ;;
                    esac
                    i=$((i+1))
                else
                    i=$((i+1))
                    if [ "$i" -lt "$_bwimc_ibc_n" ]; then
                        t2="${_bwimc_ibc_toks[$i]}"
                        case "$t2" in
                            '&'*) : ;;
                            *) [ "$_bwimc_op_write" = 1 ] && { _bwimc_cd_guard "$t2"; _bwimc_check_target "$t2" "$_bwimc_ecwd"; } ;;
                        esac
                    fi
                    i=$((i+1))
                fi
                continue
            fi
            if [ "$i" -lt "$_bwimc_ib_cw" ] || [ "$_bwimc_ib_ro" = 1 ]; then
                i=$((i+1)); continue
            fi
            if [ "$_bwimc_ib_forlist" = 1 ]; then
                case "$t" in
                    */*|.*) : ;;
                    *) _bwimc_ib_fwords="$_bwimc_ib_fwords $t"; i=$((i+1)); continue ;;
                esac
            fi
            case "$t" in
                -*)
                    case "$t" in
                        *=*) _bwimc_cd_guard "${t#*=}"; _bwimc_check_target "${t#*=}" "$_bwimc_ecwd" ;;
                    esac
                    ;;
                *)
                    _bwimc_cd_guard "$t"; _bwimc_check_target "$t" "$_bwimc_ecwd"
                    case "$t" in
                        *=*) _bwimc_cd_guard "${t#*=}"; _bwimc_check_target "${t#*=}" "$_bwimc_ecwd" ;;
                    esac
                    ;;
            esac
            [ -z "$_bwimc_ib_raw" ] || _bwimc_ib_unq_words "$t"
            i=$((i+1))
        done
    done < <(_bwimc_split_clauses "$_bwimc_ib_text")
    done
    _bwimc_ecwd="$_bwimc_ibody_saved_ecwd"
    _bwimc_ecwd_unres="$_bwimc_ibody_saved_unres"
    _bwimc_ecwd_pushn="$_bwimc_ibody_saved_pushn"
    _bwimc_ecwd_first="$_bwimc_ibody_saved_first"; _bwimc_ecwd_sure="$_bwimc_ibody_saved_sure"
}

_bwimc_subst_paren_end() {
    local text="$1" j="$2" len=${#1} depth=1 ch w="" cs=0 bd=0 sq se sa
    _bwimc_scan_init
    while [ "$j" -lt "$len" ]; do
        ch="${text:$j:1}"
        if [ "$_BWIMC_ESC" != 1 ] && [ "$_BWIMC_Q" != "'" ] && [ "$_BWIMC_Q" != A ]; then
            if [ "$ch" = '$' ] && [ "${text:$((j+1)):1}" = '(' ] && [ "${text:$((j+2)):1}" != '(' ]; then
                sq="$_BWIMC_Q"; se="$_BWIMC_ESC"; sa="$_BWIMC_ACT"
                _bwimc_subst_paren_end "$text" $((j+2))
                _BWIMC_Q="$sq"; _BWIMC_ESC="$se"; _BWIMC_ACT="$sa"; _BWIMC_DL=0
                j=$((_BWIMC_PEND+1)); w=""
                continue
            elif [ "$ch" = '`' ]; then
                j=$((j+1))
                while [ "$j" -lt "$len" ] && [ "${text:$j:1}" != '`' ]; do
                    [ "${text:$j:1}" = "\\" ] && j=$((j+1))
                    j=$((j+1))
                done
                j=$((j+1)); w=""; _BWIMC_DL=0
                continue
            fi
            if [ "$ch" = '$' ] && [ "${text:$((j+1)):1}" = '{' ]; then
                bd=$((bd+1))
            elif [ "$ch" = '}' ] && [ "$bd" -gt 0 ]; then
                bd=$((bd-1))
            fi
        fi
        _bwimc_scan_step "$ch"
        if [ "$_BWIMC_ACT" = 1 ]; then
            case "$ch" in
                [A-Za-z0-9_]) w+="$ch"; j=$((j+1)); continue ;;
            esac
            case "$w" in
                'case') cs=$((cs+1)) ;;
                'esac') [ "$cs" -gt 0 ] && cs=$((cs-1)) ;;
            esac
            w=""
            case "$ch" in
                '(') [ "$bd" -gt 0 ] || depth=$((depth+1)) ;;
                ')') [ "$cs" -gt 0 ] || [ "$bd" -gt 0 ] || { depth=$((depth-1)); [ "$depth" -gt 0 ] || break; } ;;
            esac
        fi
        j=$((j+1))
    done
    [ "$j" -le "$len" ] || j=$len
    _BWIMC_PEND=$j
}

_bwimc_subst_split() {
    local text="${1//$'\001'/_}" i=0 len c q e body sq se sa j end m
    local _ww="" _wb=0 _we=0
    text="${text//$'\005'/_}"
    len=${#text}
    _BWIMC_SKEL=""; _BWIMC_BODIES=()
    _bwimc_scan_init
    while [ "$i" -lt "$len" ]; do
        if [ -n "$_BWIMC_Q" ] && [ "$_BWIMC_ESC" = 0 ]; then
            _bwimc_quote_run "$text" "$i" dq
            if [ "$_BWIMC_RUN" -gt 0 ]; then
                _BWIMC_SKEL="$_BWIMC_SKEL${text:$i:$_BWIMC_RUN}"
                _BWIMC_ACT=0; _BWIMC_DL=0
                i=$((i+_BWIMC_RUN)); continue
            fi
        fi
        if [ -z "$_BWIMC_Q" ] && [ "$_BWIMC_ESC" = 0 ]; then
            _bwimc_plain_run text "$i"
            if [ "$_BWIMC_RUN" -gt 0 ]; then
                _BWIMC_SKEL+="${_BWIMC_RUNTXT}"
                _BWIMC_ACT=1; _BWIMC_DL=0; i=$((i+_BWIMC_RUN)); continue
            fi
        fi
        if [ "$i" -ge "$_we" ] || [ "$i" -lt "$_wb" ]; then _wb=$i; _ww="${text:$i:264}"; _we=$((i+256)); fi
        c="${_ww:$((i-_wb)):1}"; q="$_BWIMC_Q"; e="$_BWIMC_ESC"
        body=""; end=-1
        if [ "$e" != 1 ] && [ "$q" != "'" ] && [ "$q" != A ]; then
            if [ "$c" = '`' ]; then
                j=$((i+1))
                while [ "$j" -lt "$len" ] && [ "${text:$j:1}" != '`' ]; do
                    [ "${text:$j:1}" = "\\" ] && j=$((j+1))
                    j=$((j+1))
                done
                [ "$j" -le "$len" ] || j=$len
                sa="${text:$((i+1)):$((j-i-1))}"; body=""; se=0
                while [ "$se" -lt "${#sa}" ]; do
                    sq="${sa:$se:1}"
                    if [ "$sq" = "\\" ]; then
                        case "${sa:$((se+1)):1}" in
                            '$'|'`'|"\\") se=$((se+1)) ;;
                            '"') [ "$q" = '"' ] && se=$((se+1)) ;;
                        esac
                        sq="${sa:$se:1}"
                    fi
                    body+="$sq"; se=$((se+1))
                done
                end=$j
            elif [ "$c" = '$' ] && [ "${text:$((i+1)):1}" = '(' ] && [ "${text:$((i+2)):1}" != '(' ]; then
                sq="$_BWIMC_Q"; se="$_BWIMC_ESC"; sa="$_BWIMC_ACT"
                _bwimc_subst_paren_end "$text" $((i+2))
                _BWIMC_Q="$sq"; _BWIMC_ESC="$se"; _BWIMC_ACT="$sa"
                end=$_BWIMC_PEND
                body="${text:$((i+2)):$((end-i-2))}"
            fi
        fi
        if [ "$end" -ge 0 ]; then
            sq="${body#"${body%%[![:space:]]*}"}"
            sq="${sq%"${sq##*[![:space:]]}"}"
            case "$sq" in
                pwd|'pwd -P'|'pwd -L') m=$'\005' ;;
                *) m=$'\001'; _BWIMC_BODIES+=("$body") ;;
            esac
            if [ "$c" = '`' ]; then
                _BWIMC_SKEL="$_BWIMC_SKEL"'`'"$m"'`'
            else
                # shellcheck disable=SC2016  # literal `$(`, not an expansion
                _BWIMC_SKEL="$_BWIMC_SKEL"'$('"$m"')'
            fi
            i=$((end+1)); _BWIMC_DL=0
            continue
        fi
        _BWIMC_SKEL+="$c"
        _bwimc_scan_step "$c"
        i=$((i+1))
    done
}

_bwimc_redir_scan_text() {
local _bwimc_rclause _bwimc_rclause_sp _bwimc_rtoks _bwimc_t _bwimc_rn _bwimc_teecmd \
    _bwimc_pfx _bwimc_pflag _bwimc_ri _bwimc_teecollect _bwimc_tee_dd _bwimc_rt \
    _bwimc_rt2 _bwimc_skel _bwimc_sbodies _bwimc_sbi _bwimc_sn \
    _bwimc_sb_ecwd _bwimc_sb_unres _bwimc_sb_pushn \
    _bwimc_pre_ecwd _bwimc_pre_unres _bwimc_pre_pushn _bwimc_rclause_piped
_bwimc_skel="$1"; _bwimc_sbodies=(); _bwimc_sbi=0
_bwimc_ambig_check "$1"
# shellcheck disable=SC2016  # literal `$(` is the glob pattern, not an expansion
case "$1" in
    *'$('*|*'`'*)
        _bwimc_subst_split "$1"
        _bwimc_skel="$_BWIMC_SKEL"
        for _bwimc_sn in ${_BWIMC_BODIES[@]+"${!_BWIMC_BODIES[@]}"}; do
            _bwimc_sbodies+=("${_BWIMC_BODIES[$_bwimc_sn]}")
        done
        ;;
esac
while IFS= read -r _bwimc_rclause; do
    ! _bwimc_is_colon "$_bwimc_rclause" || continue
    _bwimc_nonblank "$_bwimc_rclause" || continue
    _bwimc_clause_unpipe _bwimc_rclause
    _bwimc_rclause_piped="$_bwimc_clause_piped"
    _bwimc_rclause_sp=$(_bwimc_space_before_redirects "$_bwimc_rclause")
    _bwimc_pre_ecwd="$_bwimc_ecwd"; _bwimc_pre_unres="$_bwimc_ecwd_unres"; _bwimc_pre_pushn="$_bwimc_ecwd_pushn"
    _bwimc_ecwd_track "$_bwimc_rclause_sp" "$_bwimc_rclause_piped"
    _bwimc_rtoks=()
    while IFS= read -r _bwimc_t; do _bwimc_rtoks+=("$_bwimc_t"); done < <(_bwimc_tokenize "$_bwimc_rclause_sp")
    _bwimc_rn=${#_bwimc_rtoks[@]}
    _bwimc_teecmd=0
    while [ "$_bwimc_teecmd" -lt "$_bwimc_rn" ]; do
        _bwimc_pfx="${_bwimc_rtoks[$_bwimc_teecmd]}"
        if [[ "$_bwimc_pfx" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
            _bwimc_teecmd=$((_bwimc_teecmd+1))
            continue
        fi
        case "$_bwimc_pfx" in
            sudo|env|command|nohup|time|stdbuf)
                _bwimc_teecmd=$((_bwimc_teecmd+1))
                while [ "$_bwimc_teecmd" -lt "$_bwimc_rn" ]; do
                    _bwimc_pflag="${_bwimc_rtoks[$_bwimc_teecmd]}"
                    case "$_bwimc_pflag" in
                        -*)
                            _bwimc_teecmd=$((_bwimc_teecmd+1))
                            if [ "$_bwimc_pfx" = "sudo" ] && { [ "$_bwimc_pflag" = "-u" ] || [ "$_bwimc_pflag" = "--user" ]; }; then
                                _bwimc_teecmd=$((_bwimc_teecmd+1))
                            fi
                            ;;
                        *) break ;;
                    esac
                done
                continue
                ;;
            *) break ;;
        esac
    done
    _bwimc_ri=0
    _bwimc_teecollect=0
    _bwimc_tee_dd=0
    while [ "$_bwimc_ri" -lt "$_bwimc_rn" ]; do
        _bwimc_rt="${_bwimc_rtoks[$_bwimc_ri]}"
        if [ "$_bwimc_ri" = "$_bwimc_teecmd" ] && [ "$_bwimc_rt" = "tee" ]; then
            _bwimc_teecollect=1
            _bwimc_ri=$((_bwimc_ri+1))
            continue
        fi
        if _bwimc_redirect_op_of "$_bwimc_rt"; then
            if [ -n "$_bwimc_op_rest" ]; then
                case "$_bwimc_op_rest" in
                    '&'*) : ;;
                    *) [ "$_bwimc_op_write" = 1 ] && { _bwimc_cd_guard "$_bwimc_op_rest"; _bwimc_check_target "$_bwimc_op_rest" "$_bwimc_ecwd"; } ;;
                esac
            else
                _bwimc_ri=$((_bwimc_ri+1))
                if [ "$_bwimc_ri" -lt "$_bwimc_rn" ]; then
                    _bwimc_rt2="${_bwimc_rtoks[$_bwimc_ri]}"
                    case "$_bwimc_rt2" in
                        '&'*) : ;;
                        *) [ "$_bwimc_op_write" = 1 ] && { _bwimc_cd_guard "$_bwimc_rt2"; _bwimc_check_target "$_bwimc_rt2" "$_bwimc_ecwd"; } ;;
                    esac
                fi
            fi
            _bwimc_ri=$((_bwimc_ri+1))
        else
            if [ "$_bwimc_teecollect" = 1 ]; then
                if [ "$_bwimc_tee_dd" = 1 ]; then
                    _bwimc_cd_guard "$_bwimc_rt"
                    _bwimc_check_target "$_bwimc_rt" "$_bwimc_ecwd"
                elif [ "$_bwimc_rt" = "--" ]; then
                    _bwimc_tee_dd=1
                else
                    case "$_bwimc_rt" in
                        -*) : ;;
                        *) _bwimc_cd_guard "$_bwimc_rt"; _bwimc_check_target "$_bwimc_rt" "$_bwimc_ecwd" ;;
                    esac
                fi
            fi
            _bwimc_ri=$((_bwimc_ri+1))
        fi
    done
    _bwimc_count_stubs "$_bwimc_rclause"
    _bwimc_sn=$_BWIMC_CNT
    while [ "$_bwimc_sn" -gt 0 ] && [ "$_bwimc_sbi" -lt "${#_bwimc_sbodies[@]}" ]; do
        _bwimc_sb_ecwd="$_bwimc_ecwd"; _bwimc_sb_unres="$_bwimc_ecwd_unres"; _bwimc_sb_pushn="$_bwimc_ecwd_pushn"
        _bwimc_ecwd="$_bwimc_pre_ecwd"; _bwimc_ecwd_unres="$_bwimc_pre_unres"; _bwimc_ecwd_pushn="$_bwimc_pre_pushn"
        _bwimc_redir_scan_text "${_bwimc_sbodies[$_bwimc_sbi]}"
        _bwimc_ecwd="$_bwimc_sb_ecwd"; _bwimc_ecwd_unres="$_bwimc_sb_unres"; _bwimc_ecwd_pushn="$_bwimc_sb_pushn"
        _bwimc_sbi=$((_bwimc_sbi+1)); _bwimc_sn=$((_bwimc_sn-1))
    done
done < <(_bwimc_split_clauses "$_bwimc_skel" skel)
}
for _bwimc_pei in "${!_bwimc_readings[@]}"; do
    _bwimc_flatten_pe "${_bwimc_readings[$_bwimc_pei]}"
    [ "$_BWIMC_PE" = "${_bwimc_readings[$_bwimc_pei]}" ] \
        || { _bwimc_readings+=("$_BWIMC_PE"); _bwimc_rmodes+=("${_bwimc_rmodes[$_bwimc_pei]}"); }
done
for _bwimc_afi in "${!_bwimc_readings[@]}"; do
    _bwimc_assign_flat "${_bwimc_readings[$_bwimc_afi]}"
    _bwimc_flat_mask "${_bwimc_readings[$_bwimc_afi]}"
    [ "$_BWIMC_AF" = "${_bwimc_readings[$_bwimc_afi]}" ] \
        || { _bwimc_readings+=("$_BWIMC_AF"); _bwimc_rmodes+=("${_bwimc_rmodes[$_bwimc_afi]}"); }
done
_BWIMC_WRAP_RE='(^|[[:space:]/])(bash|sh|zsh|dash|ksh|su|runuser|flock|eval)(\.exe)?([[:space:]]|$)'
_BWIMC_ENV_SPLIT_RE='[[:space:]](-[a-z]*s|--split-string=)(bash|sh|zsh|dash|ksh|su|runuser|flock|eval)([[:space:]]|$)'
for _bwimc_ri in "${!_bwimc_readings[@]}"; do
_bwimc_hb="${_bwimc_readings[$_bwimc_ri]}"
_BWIMC_NLENC="${_bwimc_rmodes[$_bwimc_ri]}"
_bwimc_ecwd="$_bwimc_cwd"
_bwimc_ecwd_unres=0
_bwimc_ecwd_pushn=0
_bwimc_ecwd_pure=1
_bwimc_ecwd_first=1
_bwimc_ecwd_sure=0; _bwimc_ecwd_kept=0
_bwimc_fsmut=""
[ "$_bwimc_engine" = ast ] || _bwimc_redir_scan_text "$_bwimc_hb"

_bwimc_ansic() {
    local s="$1" o="" c k=0 h v m
    while [ "$k" -lt "${#s}" ]; do
        c="${s:$k}"; c="${c%%\\*}"
        if [ -n "$c" ]; then o+="$c"; k=$((k+${#c})); continue; fi
        k=$((k+1))
        c="${s:$k:1}"; k=$((k+1))
        case "$c" in
            a) v=7 ;; b) v=8 ;; e|E) v=27 ;; f) v=12 ;; n) v=10 ;;
            r) v=13 ;; t) v=9 ;; v) v=11 ;;
            x|u|U)
                case "$c" in x) m=2 ;; u) m=4 ;; *) m=8 ;; esac
                h=""
                while [ "${#h}" -lt "$m" ]; do
                    case "${s:$k:1}" in
                        [0-9A-Fa-f]) h="$h${s:$k:1}"; k=$((k+1)) ;;
                        *) break ;;
                    esac
                done
                if [ -z "$h" ]; then o+="$c"; continue; fi
                v=$((16#$h)) ;;
            [0-7])
                h="$c"
                while [ "${#h}" -lt 3 ]; do
                    case "${s:$k:1}" in
                        [0-7]) h="$h${s:$k:1}"; k=$((k+1)) ;;
                        *) break ;;
                    esac
                done
                v=$((8#$h)) ;;
            c) k=$((k+1)); o="$o?"; continue ;;
            *) o+="$c"; continue ;;
        esac
        if [ "$v" -eq 0 ] || [ "$v" -ge 128 ]; then o="$o?"; continue; fi
        # shellcheck disable=SC2059  # the format IS the octal escape
        o="$o$(printf "\\$(printf '%03o' "$v")")"
    done
    printf '%s' "$o"
}

_bwimc_git_push() {
    local clause="$1" dir="$2" unres="$3" a want="" d p r dests=() npos=0 ddash=0
    shift 3
    for a in "$@"; do
        if [ -n "$want" ]; then
            [ "$want" = repo ] && dests+=("$a")
            want=""; continue
        fi
        if [ "$ddash" = 1 ]; then
            [ "$npos" = 0 ] && dests+=("$a")
            npos=$((npos+1)); continue
        fi
        case "$a" in
            --) ddash=1 ;;
            --*)
                if _bwimc_long_is "$a" receive-pack 3 || _bwimc_long_is "$a" exec 2; then
                    _bwimc_deny "unresolved-git-target" "$clause" "$dir" ""
                elif _bwimc_long_is "$a" repo 3; then
                    case "$a" in *=*) dests+=("${a#*=}") ;; *) want=repo ;; esac
                elif _bwimc_long_is "$a" push-option 2; then
                    case "$a" in *=*) ;; *) want=skip ;; esac
                fi ;;
            -o) want=skip ;;
            -*) ;;
            *) [ "$npos" = 0 ] && dests+=("$a"); npos=$((npos+1)) ;;
        esac
    done
    [ "${#dests[@]}" -gt 0 ] || return 0
    for d in "${dests[@]}"; do
        p=""
        case "$d" in
            file://*) p="${d#file://}" ;;
            *::*) _bwimc_deny "unresolved-git-target" "$d" "$dir" "" ;;
            *://*) ;;
            [A-Za-z]:[/\\]*) p="$d" ;;
            *)
                case "${d%%/*}" in
                    *:*) ;;
                    *)
                        if ! _bwimc_remote_name_ok "$d" || [ -d "$dir/$d" ]; then p="$d"; fi ;;
                esac ;;
        esac
        [ -n "$p" ] || continue
        case "$p" in
            /*|[A-Za-z]:*) ;;
            *) [ "$unres" = 1 ] && _bwimc_deny "unresolved-git-target" "$d" "$dir" "" ;;
        esac
        r=$(_bwimc_resolve_abs "$p" "$dir") || _bwimc_deny "unresolved-git-target" "$d" "$dir" ""
        _bwimc_git_check_path "$r" "push destination $d"
    done
}

_bwimc_long_is() {
    local p="${1#--}"
    case "$1" in --?*) ;; *) return 1 ;; esac
    p="${p%%=*}"
    [ "${#p}" -ge "$3" ] || return 1
    case "$2" in "$p"*) return 0 ;; esac
    return 1
}

_bwimc_cfg_key() {
    _tolower_ascii "${1%%=*}"
    case "$_TOLOWER_OUT" in
        remote.*.url|remote.*.pushurl|remote.*.receivepack|remote.*.uploadpack|\
        remote.*.vcs|url.*.insteadof|url.*.pushinsteadof|core.sshcommand|protocol.*)
            _bwimc_g_repoint=1 ;;
    esac
}

_bwimc_pager_ok() {
    case "$1" in ""|cat|less|more|"less -R"|"less -FRX") return 0 ;; esac
    return 1
}

_bwimc_cfg_safe() {
    local v=""
    case "$1" in *=*) v="${1#*=}" ;; esac
    [ "${2:-}" != noval ] || v='$'
    _tolower_ascii "${1%%=*}"
    case "$_TOLOWER_OUT" in
        color.*|column.*|advice.*|pretty.*|format.pretty|safe.directory|\
        user.name|user.email|core.quotepath|core.abbrev|init.defaultbranch|\
        i18n.logoutputencoding|log.date|log.decorate|log.abbrevcommit|log.follow|\
        log.showroot|log.mailmap|diff.renames|diff.renamelimit|diff.noprefix|\
        diff.mnemonicprefix|diff.algorithm|diff.context|diff.interhunkcontext|\
        diff.indentheuristic|diff.colormoved|diff.colormovedws|diff.statgraphwidth|\
        diff.relative|diff.suppressblankempty|grep.linenumber|grep.column|\
        grep.patterntype|grep.extendedregexp|grep.fullname|status.short|\
        status.branch|status.showuntrackedfiles|status.relativepaths|\
        status.aheadbehind|status.renames|gc.auto|maintenance.auto)
            return 0 ;;
        core.pager) _bwimc_pager_ok "$v"; return ;;
        pager.*)
            case "$v" in true|false|yes|no|on|off|0|1) return 0 ;; esac
            _bwimc_pager_ok "$v"; return ;;
    esac
    return 1
}

_bwimc_env_prog() {
    local v
    _bwimc_unqv "${1#*=}"; v=$_BWIMC_UNQ
    case "${1%%=*}" in
        GIT_PAGER|PAGER) ! _bwimc_pager_ok "$v"; return ;;
        GIT_CONFIG_GLOBAL|GIT_CONFIG_SYSTEM) [ "$v" != /dev/null ]; return ;;
        GIT_CONFIG_KEY_*) ! _bwimc_cfg_safe "$v" noval; return ;;
        GIT_ALLOW_PROTOCOL) case "$v" in *ext*) return 0 ;; esac; return 1 ;;
        GIT_EXTERNAL_DIFF|GIT_EXEC_PATH|GIT_CONFIG_PARAMETERS|GIT_SSH|\
        GIT_SSH_COMMAND|GIT_ASKPASS|GIT_PROXY_COMMAND|HOME|XDG_CONFIG_HOME|\
        SSH_ASKPASS|SSH_ASKPASS_REQUIRE|LESSOPEN|LESSCLOSE|LD_PRELOAD|\
        LD_AUDIT|LD_LIBRARY_PATH|BASH_ENV|ENV|PATH) return 0 ;;
    esac
    return 1
}

_bwimc_git_args_prog() {
    local sub="$1" a ci skip=0; shift
    for a in "$@"; do
        if [ "$skip" = 1 ]; then skip=0; continue; fi
        case "$sub:$a" in ls-remote:ext::*|fetch:ext::*|pull:ext::*) return 0 ;; esac
        case "$a" in
            --) [ "$sub" = ls-remote ] || return 1; continue ;;
            --ext-diff|--textconv) return 0 ;;
        esac
        case "$sub:$a" in
            ls-remote:--*)
                { _bwimc_long_is "$a" upload-pack 1 || _bwimc_long_is "$a" exec 3; } && return 0 ;;
            cat-file:--*)
                { _bwimc_long_is "$a" filters 2 || _bwimc_long_is "$a" textconv 1; } && return 0 ;;
            grep:--*)
                { _bwimc_long_is "$a" open-files-in-pager 2 || _bwimc_long_is "$a" textconv 5; } && return 0
                case "$a" in *=*) ;; *)
                    { _bwimc_long_is "$a" max-depth 5 || _bwimc_long_is "$a" context 3 ||
                      _bwimc_long_is "$a" after-context 2 || _bwimc_long_is "$a" before-context 2 ||
                      _bwimc_long_is "$a" threads 2 || _bwimc_long_is "$a" max-count 5; } && skip=1 ;;
                esac ;;
            grep:-*)
                ci=1
                while [ "$ci" -lt "${#a}" ]; do
                    case "${a:$ci:1}" in
                        O) return 0 ;;
                        [efABCm]) [ "$((ci+1))" -eq "${#a}" ] && skip=1; break ;;
                    esac
                    ci=$((ci+1))
                done ;;
        esac
    done
    return 1
}

_bwimc_remote_name_ok() {
    case "$1" in
        ""|.*|*/*|*:*|*\\*) return 1 ;;
        *[!A-Za-z0-9._-]*) return 1 ;;
    esac
    return 0
}

_bwimc_short_has() {
    case "$1" in --*|-) return 1 ;; -*) ;; *) return 1 ;; esac
    local ci=1
    while [ "$ci" -lt "${#1}" ]; do
        case "$2" in *"${1:$ci:1}"*) return 0 ;; esac
        ci=$((ci+1))
    done
    return 1
}

_bwimc_tar_clause_ok() {
    local toks=() t n i=1 x=0 c=0 w="" p r vrc
    while IFS= read -r t; do toks+=("$t"); done < <(_bwimc_tokenize "$1")
    n=${#toks[@]}
    [ "$n" -gt 1 ] || return 1
    case "${toks[0]}" in tar|bsdtar|gtar|/usr/bin/tar|/bin/tar|/usr/bin/bsdtar) ;; *) return 1 ;; esac
    while [ "$i" -lt "$n" ]; do
        t="${toks[$i]}"
        if [ "$w" = dir ]; then
            case "$t" in
                /tmp/*) ;;
                *) return 1 ;;
            esac
            case "$t" in
                *[!A-Za-z0-9_./+@%,:-]*|*/../*|*/..|*/./*|*/.) return 1 ;;
            esac
            p="$t"
            while [ -n "$p" ] && [ ! -d "$p" ]; do p="${p%/*}"; done
            r=$(cd -P -- "${p:-/}" 2>/dev/null && pwd -P) || return 1
            case "$r" in /tmp|/tmp/*|/private/tmp|/private/tmp/*) ;; *) return 1 ;; esac
            vrc=0
            main_checkout_verdict "$r" >/dev/null 2>&1 || vrc=$?
            [ "$vrc" = 0 ] || return 1
            c=1; w=""; i=$((i+1)); continue
        fi
        if [ "$w" = file ]; then
            [ "$t" = - ] || return 1
            w=""; i=$((i+1)); continue
        fi
        case "$t" in
            -C|--directory) w=dir ;;
            -C*) toks[i]="${t#-C}"; w=dir; continue ;;
            --directory=*) toks[i]="${t#--directory=}"; w=dir; continue ;;
            -f|--file) w="file" ;;
            --file=-) ;;
            -x|--extract|--get) x=1 ;;
            -v|--verbose|-z|--gzip|--gunzip|-j|--bzip2|-J|--xz|--zstd|-p|\
            --preserve-permissions|-o|--no-same-owner|--no-same-permissions|\
            -k|--keep-old-files|--skip-old-files|-m|--touch) ;;
            --strip-components=[0-9]|--strip-components=[0-9][0-9]) ;;
            -[xvzjJpokm]*)
                case "$t" in -*x*) x=1 ;; esac
                case "$t" in
                    -*f) case "${t%f}" in *[!-xvzjJpokm]*) return 1 ;; esac; w="file" ;;
                    *[!-xvzjJpokm]*) return 1 ;;
                esac ;;
            *) return 1 ;;
        esac
        i=$((i+1))
    done
    [ -z "$w" ] && [ "$x" = 1 ] && [ "$c" = 1 ]
}

_BWIMC_XTRACT_RE='(^|[^[:alnum:]_.-])(tar|bsdtar|gtar|star|cpio|bsdcpio|pax|unzip|funzip|bsdunzip|7z|7za|7zr|ar|unar|atool|jar|busybox|toybox|python[0-9.]*|perl|ruby|node|php|xargs|bash|sh|zsh|dash|ksh|fish|eval|source|exec|ln|link|cp|mv|rsync|install)(\.exe)?([^[:alnum:]_-]|$)'
_bwimc_sink_clause_ok() {
    local toks=() t
    while IFS= read -r t; do toks+=("$t"); done < <(_bwimc_tokenize "$1")
    [ "${#toks[@]}" -gt 0 ] || return 1
    case "${toks[0]}" in
        wc|head|tail|cksum|md5sum|sha1sum|sha256sum|sha512sum|b2sum|od|hexdump) ;;
        *) return 1 ;;
    esac
    for t in "${toks[@]}"; do
        case "$t" in *[\<\>\&\'\"\\]*) return 1 ;; esac
    done
    return 0
}
_bwimc_xtract_ok() {
    local cl lc lead t pipe
    [ -z "${TAR_OPTIONS:-}" ] || return 1
    # shellcheck disable=SC2016  # literal `$(` is the glob pattern
    case "$1" in
        *'$('*|*'`'*|*'<('*|*'>('*|*PATH=*|*TAR_OPTIONS*|*alias*|*hash*|*enable*|*'()'*|*function*) return 1 ;;
    esac
    pipe=0
    t="${1//||/}"
    case "$t" in *'|'*) pipe=1 ;; esac
    while IFS= read -r cl; do
        cl="${cl#"$_BWIMC_PIPE"}"
        lead="${cl#"${cl%%[![:space:]]*}"}"
        [ -n "$lead" ] || continue
        ! _bwimc_is_colon "$cl" || continue
        if [ "$pipe" = 1 ]; then
            case "$lead" in git|git[[:space:]]*) continue ;; esac
            _bwimc_sink_clause_ok "$cl" && continue
            _bwimc_tar_clause_ok "$cl" || return 1
            continue
        fi
        case "$lead" in .|'. '*|.$'\t'*) return 1 ;; esac
        _tolower_ascii "$cl"; lc="$_TOLOWER_OUT"
        if [[ "$lc" =~ $_BWIMC_XTRACT_RE ]]; then
            _bwimc_tar_clause_ok "$cl" || return 1
        fi
    done < <(_bwimc_split_clauses "$1")
    return 0
}

_bwimc_git_sub_is_read() {
    local sub="$1"; shift
    local a npos=0 first="" second="" ff=0 skipval=0
    case "$sub" in
        archive)
            local fmt="" out=""
            for a in "$@"; do
                case "$skipval" in
                    f) fmt="$a"; skipval=0; continue ;;
                    o) out="$a"; skipval=0; continue ;;
                esac
                _bwimc_long_is "$a" exec 1 && return 1
                _bwimc_long_is "$a" remote 1 && return 1
                if _bwimc_long_is "$a" format 1; then
                    case "$a" in *=*) fmt="${a#*=}" ;; *) skipval=f ;; esac
                    continue
                fi
                if _bwimc_long_is "$a" output 1; then
                    case "$a" in *=*) out="${a#*=}" ;; *) skipval=o ;; esac
                    continue
                fi
                case "$a" in
                    --*) ;;
                    -o) skipval=o ;;
                    -*o*) return 1 ;;
                esac
            done
            [ "$skipval" = 0 ] || return 1
            if [ -n "$fmt" ]; then
                [ "$fmt" = tar ] || return 1
            elif [ -n "$out" ]; then
                case "$out" in *.tar) ;; *) return 1 ;; esac
            fi
            [ "${_bwimc_g_xtract_ok:-0}" = 1 ]; return ;;
        ""|status|log|diff|show|rev-parse|rev-list|ls-files|ls-tree|ls-remote|\
        cat-file|blame|annotate|grep|describe|shortlog|whatchanged|for-each-ref|\
        merge-base|name-rev|show-ref|show-branch|cherry|range-diff|diff-tree|\
        diff-files|diff-index|var|version|help|check-ignore|check-attr|\
        check-mailmap|check-ref-format|count-objects|fsck|verify-commit|\
        verify-tag|worktree|gc|prune|repack|pack-refs|\
        maintenance|commit-graph|multi-pack-index)
            return 0 ;;
        stash)
            case "${1:-}" in list|show) return 0 ;; esac
            return 1 ;;
        bundle)
            case "${1:-}" in list-heads|verify) return 0 ;; esac
            return 1 ;;
        reflog)
            case "${1:-}" in expire|delete|drop|write) return 1 ;; esac
            return 0 ;;
        tag)
            for a in "$@"; do
                case "$a" in
                    -l|--list|--list=*|-v|--verify|--contains*|--no-contains*|\
                    --points-at*|--merged*|--no-merged*) return 0 ;;
                    --*) ;;
                    -*) _bwimc_short_has "$a" lv && return 0 ;;
                    *) npos=$((npos+1)) ;;
                esac
            done
            [ "$npos" = 0 ]; return ;;
        submodule)
            case "${1:-}" in status|summary) return 0 ;; esac
            return 1 ;;
        bisect)
            case "${1:-}" in log|view|visualize) return 0 ;; esac
            return 1 ;;
        notes)
            case "${1:-}" in list|show) return 0 ;; esac
            return 1 ;;
        remote)
            for a in "$@"; do
                case "$a" in
                    -v|--verbose) ;;
                    show|get-url) return 0 ;;
                    *) return 1 ;;
                esac
            done
            return 0 ;;
        branch)
            for a in "$@"; do
                case "$a" in
                    -u|--set-upstream-to|--set-upstream-to=*|--set-upstream|--unset-upstream|\
                    -t|--track|--track=*|-f|--force|-m|-M|--move|-c|-C|--copy|--edit-description|\
                    -d|-D|--delete)
                        return 1 ;;
                    -l|--list|--show-current|--contains*|--no-contains*|--points-at*|--merged*|--no-merged*)
                        return 0 ;;
                    --*) ;;
                    -*) _bwimc_short_has "$a" utfmMcCdD && return 1 ;;
                    *) npos=$((npos+1)) ;;
                esac
            done
            [ "$npos" = 0 ]; return ;;
        symbolic-ref)
            for a in "$@"; do
                if [ "$skipval" = 1 ]; then skipval=0; continue; fi
                _bwimc_short_has "$a" d && return 1
                case "$a" in
                    -d|--delete) return 1 ;;
                    -m) skipval=1 ;;
                    -*) ;;
                    *) npos=$((npos+1)) ;;
                esac
            done
            [ "$npos" -le 1 ]; return ;;
        config)
            case "${1:-}" in
                get|list) return 0 ;;
                set|unset|rename-section|remove-section|edit) return 1 ;;
            esac
            for a in "$@"; do
                if [ "$skipval" = 1 ]; then skipval=0; continue; fi
                _bwimc_short_has "$a" e && return 1
                case "$a" in
                    --get|--get-all|--get-regexp|--get-urlmatch|--get-color|--get-colorbool|-l|--list)
                        return 0 ;;
                    --add|--unset|--unset-all|--replace-all|--rename-section|--remove-section|-e|--edit)
                        return 1 ;;
                    -f|--file|--blob|--type|--default|--comment) skipval=1 ;;
                    -*) ;;
                    *) npos=$((npos+1)) ;;
                esac
            done
            [ "$npos" -le 1 ]; return ;;
        fetch)
            for a in "$@"; do
                case "$a" in
                    -u) return 1 ;;
                    --*)
                        _bwimc_long_is "$a" update-head-ok 2 && return 1
                        _bwimc_long_is "$a" upload-pack 2 && return 1
                        _bwimc_long_is "$a" refmap 3 && return 1
                        ;;
                    -*) _bwimc_short_has "$a" u && return 1 ;;
                    *)
                        npos=$((npos+1))
                        if [ "$npos" = 1 ]; then
                            _bwimc_remote_name_ok "$a" || return 1
                        else
                            case "$a" in *:*) return 1 ;; esac
                        fi
                        ;;
                esac
            done
            return 0 ;;
        pull)
            for a in "$@"; do
                case "$a" in
                    --ff-only) ff=1 ;;
                    -q|--quiet|-v|--verbose|--prune|--no-rebase|--tags|--no-tags|\
                    --stat|--no-stat|-n|--progress|--no-progress) ;;
                    -*) return 1 ;;
                    *)
                        npos=$((npos+1))
                        case "$npos" in
                            1) first="$a" ;;
                            2) second="$a" ;;
                            *) return 1 ;;
                        esac
                        ;;
                esac
            done
            [ "$ff" = 1 ] || return 1
            if [ -n "$first" ]; then
                _bwimc_remote_name_ok "$first" || return 1
            fi
            case "$second" in ""|main|master) return 0 ;; esac
            return 1 ;;
    esac
    return 1
}

_bwimc_git_check_path() {
    local path="$1" label="$2" canon root
    canon=$(guard_canon_path "$path" 2>/dev/null) || canon=""
    if [ -z "$canon" ]; then
        _bwimc_deny "cannot-canonicalise" "$label" "$path" ""
    fi
    root=$(repo_root_for_path "$canon" 2>/dev/null) || return 0
    [ -n "$root" ] || return 0
    if [ "$_bwimc_sourced" = 1 ] && [ "$_BWIMC_GIT_SUB" = commit ]; then
        _bwimc_cwd_check_sourced "$root"
    else
        _bwimc_check_canon "$root" "$label" "$path"
    fi
}

_bwimc_git_check_common_owner() {
    local dir="$1" label="$2" canon root owner
    canon=$(guard_canon_path "$dir" 2>/dev/null) || return 0
    root=$(repo_root_for_path "$canon" 2>/dev/null) || return 0
    [ -n "$root" ] || return 0
    owner=$(primary_checkout_root "$root" 2>/dev/null) || return 0
    [ -n "$owner" ] || return 0
    _bwimc_git_check_path "$owner" "$label"
}

_bwimc_git_wrapped() {
    local wsp wsp0 wdir apfx strip wu=0 t wl k xt=() xi=0 xg="" xa=0 xr="" xj=0
    [ "${_bwimc_g_wrap:-0}" = 0 ] || return 0
    _bwimc_strip_prefix "$1"
    wsp="$_BWIMC_SP"; wsp0="$_BWIMC_SP0"; wdir="$_BWIMC_SPDIR"
    while IFS= read -r t; do xt+=("$t"); done < <(_bwimc_tokenize "$wsp")
    [ "${#xt[@]}" -gt 0 ] || return 0
    _bwimc_unqv "${xt[0]}"; t=$_BWIMC_UNQ; t="${t##*/}"; _tolower_ascii "$t"; wl="${_TOLOWER_OUT%.exe}"
    case "$wl" in
        git) [ "$wsp" != "$wsp0" ] || return 0 ;;
        xargs)
            k=1
            while [ "$k" -lt "${#xt[@]}" ]; do
                _bwimc_unqv "${xt[$k]}"; t=$_BWIMC_UNQ
                case "$t" in
                    -I) k=$((k+1)); _bwimc_unqv "${xt[$k]:-}"; xr=$_BWIMC_UNQ; k=$((k+1)); continue ;;
                    -I*) xr="${t#-I}" ;;
                    -i|--replace) xr="{}" ;;
                    -i*) xr="${t#-i}" ;;
                    --replace=*) xr="${t#--replace=}" ;;
                esac
                t="${t##*/}"; _tolower_ascii "$t"
                if [ "${_TOLOWER_OUT%.exe}" = git ]; then xi=$k; break; fi
                k=$((k+1))
            done
            [ "$xi" -gt 0 ] || return 0
            k=0
            while [ "$xi" -lt "${#xt[@]}" ]; do
                t="${xt[$xi]}"
                if [ "$k" = 5 ]; then :
                elif [ "$k" != 2 ] || [ "${t#--output}" != "$t" ]; then
                    case "$t" in *"${xr:-$'\n'}"*) xa=1 ;; esac
                elif [ -n "$xr" ]; then
                    case "$t" in *"$xr"*) xj=1 ;; esac
                fi
                if [ "$k" = 0 ]; then k=1
                elif [ "$k" = 1 ]; then
                    _bwimc_unqv "$t"; case "$_BWIMC_UNQ" in
                        -C|-c|--git-dir|--work-tree|--namespace|--config-env|--super-prefix) k=3 ;;
                        -*) ;;
                        *) k=2 ;;
                    esac
                elif [ "$k" = 3 ]; then k=1
                elif [ "$k" = 4 ]; then k=2
                elif [ "$k" = 5 ]; then :
                elif _bwimc_unq_eq "$t" --output; then k=4
                elif _bwimc_unq_eq "$t" -- || _bwimc_unq_eq "$t" --end-of-options; then
                    _bwimc_unqv "${xt[$((xi-1))]}"; case "$_BWIMC_UNQ" in -*=*|[!-]*) k=5 ;; esac
                fi
                xg="$xg$t "; xi=$((xi+1))
            done
            [ -n "$xr" ] || [ "$k" = 5 ] || xj=1 ;;
        *) return 0 ;;
    esac
    apfx="${1:0:$((${#1} - ${#wsp0}))}"
    strip="${wsp0:0:$((${#wsp0} - ${#wsp}))}"
    case "$strip" in *GIT_*) wu=1 ;; esac
    local wprog="${5:-0}"
    while IFS= read -r t; do
        _bwimc_unqv "$t"; t=$_BWIMC_UNQ
        case "$t" in [A-Za-z_]*=*) ! _bwimc_env_prog "$t" || wprog=1 ;; esac
    done < <(_bwimc_tokenize "$strip")
    if [ -n "$4" ]; then
        case " $strip " in *[[:space:]/]env[[:space:]]*) wu=1 ;; esac
    fi
    [ "$3" = 1 ] && wu=1
    [ "$xa" = 1 ] && wu=1
    if [ -n "$wdir" ]; then
        if t=$(_bwimc_resolve_abs "$wdir" "$2"); then set -- "$1" "$t" "$3" "$4"; else wu=1; fi
    fi
    local saved_cwd="$_bwimc_gcwd" saved_unres="$_bwimc_gcwd_unres"
    _bwimc_gcwd="$2"; _bwimc_gcwd_unres="$wu"
    _bwimc_g_wrap=1; [ -z "$xg" ] || _bwimc_g_xargs=1; _bwimc_g_xinj="$xj"; _bwimc_g_wprog="$wprog"
    if [ -n "$xg" ]; then _bwimc_git_clause "$apfx $xg"; else _bwimc_git_clause "$apfx $wsp"; fi
    _bwimc_g_wrap=0; _bwimc_g_xargs=0; _bwimc_g_xinj=0; _bwimc_g_wprog=0
    _bwimc_gcwd="$saved_cwd"; _bwimc_gcwd_unres="$saved_unres"
}

_bwimc_adopted_worktree_add() {
    local dir="$1" dst="$2" br="$3" canon root leaf hd
    case "$br" in ''|main|master|-*|*..*|*//*|*/|*[!A-Za-z0-9._/+-]*) return 1 ;; esac
    case "$dst" in
        /*) ;;
        *) return 1 ;;
    esac
    case "$dst" in
        *[!A-Za-z0-9._/+-]*|*//*|*/./*|*/../*|*/.|*/..|*/) return 1 ;;
    esac
    canon=$(guard_canon_path "$dir" 2>/dev/null) || return 1 # swallow-ok: no exemption, the destination verdict still applies
    root=$(repo_root_for_path "$canon" 2>/dev/null) || return 1 # swallow-ok: same
    [ -n "$root" ] && [ "$root" = "$canon" ] || return 1
    case "$dst" in
        "$root/.claude/worktrees/"?*) leaf="${dst#"$root"/.claude/worktrees/}" ;;
        *) return 1 ;;
    esac
    case "$leaf" in */*|.*) return 1 ;; esac
    [ "$leaf" = "${br//\//+}" ] || return 1
    [ "$(guard_canon_path "$dst" 2>/dev/null)" = "$root/.claude/worktrees/$leaf" ] || return 1 # swallow-ok: same
    hd="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || return 1
    bash "$hd/../handover/chief-kit/adopted-primary.sh" "$root" >/dev/null 2>&1 # swallow-ok: the helper's exit status is the answer
}

_bwimc_git_clause() {
    local toks=() t tu i n start v r
    local dir gitdir="" wtree="" idx="" unres=0 sub="" args=()
    local e_dir="$_bwimc_genv_dir" e_wt="$_bwimc_genv_wt" e_idx="$_bwimc_genv_idx"
    local e_oth="$_bwimc_genv_oth"
    local e_cfgglobal="$_bwimc_genv_cfgglobal" e_cfgsystem="$_bwimc_genv_cfgsystem"
    local cfg="$_bwimc_genv_cfg"
    local cwd="$_bwimc_gcwd"
    local progrun="$_bwimc_genv_prog"
    if [ "$_bwimc_g_jail" = 0 ]; then
        _bwimc_strip_prefix "$1"
        if [ -n "$_BWIMC_SPROOT" ]; then
            local jroot='$' jsp="$_BWIMC_SP"
            case "$_BWIMC_SPROOT" in
                *'$'*|*'`'*|*[*?[]*|*\\*) ;;
                *)
                    case "$_BWIMC_SPROOT:$_bwimc_gcwd_unres" in /*|*:0)
                        r=$(_bwimc_resolve_abs "$_BWIMC_SPROOT" "$cwd") && r=$(guard_canon_path "$r" 2>/dev/null) && jroot="$r" ;;
                    esac ;;
            esac
            if [ "$jroot" != / ]; then
                _bwimc_g_jail=1
                _bwimc_git_clause "$jsp"
                _bwimc_g_jail=0
                return 0
            fi
        fi
    fi
    while IFS= read -r t; do toks+=("$t"); done < <(_bwimc_tokenize "$1")
    n=${#toks[@]}
    i=0
    while [ "$i" -lt "$n" ]; do
        _bwimc_unqv "${toks[$i]}"; case "$_BWIMC_UNQ" in
            "{"|"!"|"("|""|if|then|else|elif|do|while|until|builtin) i=$((i+1)) ;;
            *) break ;;
        esac
    done
    if [ "$n" -gt 0 ]; then
        t="${toks[$((n-1))]}"
        case "$t" in
            "}"|")") n=$((n-1)) ;;
            *")") toks[n-1]="${t%)}" ;;
        esac
    fi
    [ "$i" -lt "$n" ] || return 0
    _bwimc_unqv "${toks[$i]}"; tu=$_BWIMC_UNQ

    case "$tu" in
        cd|pushd|popd)
            [ "$_bwimc_gcwd_unres" = 1 ] || _bwimc_gcwd_alts+="$_bwimc_gcwd"$'\n' ;;
    esac
    case "$tu" in
        cd|pushd)
            i=$((i+1))
            while [ "$i" -lt "$n" ]; do
                _bwimc_unqv "${toks[$i]}"; case "$_BWIMC_UNQ" in
                    -L|-P|-e|-@) i=$((i+1)) ;;
                    --) i=$((i+1)); break ;;
                    *) break ;;
                esac
            done
            if [ "$i" -ge "$n" ]; then
                [ -n "${HOME:-}" ] && [ "${_bwimc_home_taint:-0}" = 0 ] && { _bwimc_gcwd="$HOME"; _bwimc_gcwd_unres=0; } || _bwimc_gcwd_unres=1
            elif _bwimc_unq_eq "${toks[$i]}" "-"; then
                _bwimc_gcwd_unres=1
            elif r=$(_bwimc_resolve_abs "${toks[$i]}" "$cwd"); then
                _bwimc_gcwd="$r"; _bwimc_gcwd_unres=0
            else
                _bwimc_gcwd_unres=1
            fi
            return 0 ;;
        popd) _bwimc_gcwd_unres=1; return 0 ;;
        export|unset|declare|typeset|readonly)
            local op="$tu"
            i=$((i+1))
            while [ "$i" -lt "$n" ]; do
                _bwimc_unqv "${toks[$i]}"; t=$_BWIMC_UNQ
                if [ "$op" = unset ]; then
                    case "$t" in
                        GIT_DIR) _bwimc_genv_dir="" ;;
                        GIT_WORK_TREE) _bwimc_genv_wt="" ;;
                        GIT_INDEX_FILE) _bwimc_genv_idx="" ;;
                        GIT_CONFIG_GLOBAL) _bwimc_genv_cfgglobal="" ;;
                        GIT_CONFIG_SYSTEM) _bwimc_genv_cfgsystem="" ;;
                    esac
                else
                    case "${toks[$i]}" in [A-Za-z_]*=*) ! _bwimc_env_prog "${toks[$i]}" || _bwimc_genv_prog=1 ;; esac
                    case "${toks[$i]}" in
                        GIT_DIR=*) _bwimc_genv_dir="${toks[$i]#GIT_DIR=}" ;;
                        GIT_WORK_TREE=*) _bwimc_genv_wt="${toks[$i]#GIT_WORK_TREE=}" ;;
                        GIT_INDEX_FILE=*) _bwimc_genv_idx="${toks[$i]#GIT_INDEX_FILE=}" ;;
                        GIT_CONFIG_GLOBAL=*)
                            _bwimc_genv_cfgglobal="${toks[$i]#GIT_CONFIG_GLOBAL=}"; _bwimc_genv_cfg=1 ;;
                        GIT_CONFIG_SYSTEM=*)
                            _bwimc_genv_cfgsystem="${toks[$i]#GIT_CONFIG_SYSTEM=}"; _bwimc_genv_cfg=1 ;;
                        GIT_CONFIG_COUNT*|GIT_CONFIG_PARAMETERS*|GIT_CONFIG_KEY_*)
                            _bwimc_genv_cfg=1; _bwimc_g_repoint=1 ;;
                        GIT_CONFIG*) _bwimc_genv_cfg=1 ;;
                        GIT_*=*) _bwimc_genv_oth=1 ;;
                    esac
                fi
                i=$((i+1))
            done
            return 0 ;;
    esac

    local asg=1
    [ "$_bwimc_g_wprog" = 0 ] || progrun=1
    while [ "$i" -lt "$n" ]; do
        t="${toks[$i]}"
        case "$t" in [A-Za-z_]*=*) ! _bwimc_env_prog "$t" || progrun=1 ;; *) asg=0 ;; esac
        case "$t" in
            GIT_DIR=*) e_dir="${t#GIT_DIR=}" ;;
            GIT_WORK_TREE=*) e_wt="${t#GIT_WORK_TREE=}" ;;
            GIT_INDEX_FILE=*) e_idx="${t#GIT_INDEX_FILE=}" ;;
            GIT_CONFIG_GLOBAL=*) e_cfgglobal="${t#GIT_CONFIG_GLOBAL=}"; cfg=1 ;;
            GIT_CONFIG_SYSTEM=*) e_cfgsystem="${t#GIT_CONFIG_SYSTEM=}"; cfg=1 ;;
            GIT_CONFIG_COUNT=*|GIT_CONFIG_PARAMETERS=*|GIT_CONFIG_KEY_*=*) cfg=1; _bwimc_g_repoint=1 ;;
            GIT_CONFIG*=*) cfg=1 ;;
            GIT_*=*) e_oth=1 ;;
            [A-Za-z_]*=*) ;;
            *)
                _bwimc_unqv "$t"; case "$_BWIMC_UNQ" in
                    env)
                        i=$((i+1))
                        while [ "$i" -lt "$n" ]; do
                            _bwimc_unqv "${toks[$i]}"; t=$_BWIMC_UNQ
                            local eopt="" eval_="" ci ch
                            case "$t" in [A-Za-z_]*=*) ! _bwimc_env_prog "$t" || progrun=1 ;; esac
                            case "$t" in
                                -|-i|--ignore-environment)
                                    e_dir=""; e_wt=""; e_idx=""; e_cfgglobal=""; e_cfgsystem=""; cfg=0; progrun=0 ;;
                                --unset=*) eopt=u; eval_="${t#--unset=}" ;;
                                --unset) eopt=u ;;
                                --chdir=*) eopt=C; eval_="${t#--chdir=}" ;;
                                --chdir) eopt=C ;;
                                --argv0=*) ;;
                                --argv0) i=$((i+1)) ;;
                                --split-string=*) eopt=S; eval_="${t#--split-string=}" ;;
                                --split-string) eopt=S ;;
                                --*) ;;
                                -?*)
                                    ci=1
                                    while [ "$ci" -lt "${#t}" ]; do
                                        ch="${t:$ci:1}"
                                        case "$ch" in
                                            i) e_dir=""; e_wt=""; e_idx=""; e_cfgglobal=""; e_cfgsystem=""; progrun=0 ;;
                                            u|C|a|S) eopt="$ch"; eval_="${t:$((ci+1))}"; break ;;
                                        esac
                                        ci=$((ci+1))
                                    done ;;
                                GIT_DIR=*) e_dir="${t#GIT_DIR=}" ;;
                                GIT_WORK_TREE=*) e_wt="${t#GIT_WORK_TREE=}" ;;
                                GIT_INDEX_FILE=*) e_idx="${t#GIT_INDEX_FILE=}" ;;
                                GIT_CONFIG_GLOBAL=*) e_cfgglobal="${t#GIT_CONFIG_GLOBAL=}"; cfg=1 ;;
                                GIT_CONFIG_SYSTEM=*) e_cfgsystem="${t#GIT_CONFIG_SYSTEM=}"; cfg=1 ;;
                                GIT_CONFIG_COUNT=*|GIT_CONFIG_PARAMETERS=*|GIT_CONFIG_KEY_*=*)
                                    cfg=1; _bwimc_g_repoint=1 ;;
                                GIT_CONFIG*=*) cfg=1 ;;
                                GIT_*=*) e_oth=1 ;;
                                [A-Za-z_]*=*) ;;
                                *) break ;;
                            esac
                            if [ -n "$eopt" ] && [ -z "$eval_" ]; then
                                i=$((i+1)); _bwimc_unqv "${toks[$i]:-}"; eval_=$_BWIMC_UNQ
                            fi
                            case "$eopt" in
                                u) case "$eval_" in
                                       GIT_DIR) e_dir="" ;;
                                       GIT_WORK_TREE) e_wt="" ;;
                                       GIT_INDEX_FILE) e_idx="" ;;
                                       GIT_CONFIG_GLOBAL) e_cfgglobal="" ;;
                                       GIT_CONFIG_SYSTEM) e_cfgsystem="" ;;
                                   esac ;;
                                C) if r=$(_bwimc_resolve_abs "$eval_" "$cwd"); then cwd="$r"; else unres=1; fi ;;
                                S) case "$eval_" in
                                       *git*) _bwimc_deny "unresolved-git-target" "$1" "$cwd" "" ;;
                                   esac ;;
                            esac
                            i=$((i+1))
                        done
                        continue ;;
                    command|exec|nohup|time) ;;
                    setsid)
                        while [ $((i+1)) -lt "$n" ]; do
                            _bwimc_unqv "${toks[$((i+1))]}"; case "$_BWIMC_UNQ" in -*) i=$((i+1)) ;; *) break ;; esac
                        done ;;
                    *) break ;;
                esac
                ;;
        esac
        i=$((i+1))
    done
    if [ "$i" -ge "$n" ]; then
        if [ "$asg" = 1 ]; then
            _bwimc_genv_dir="$e_dir"; _bwimc_genv_wt="$e_wt"; _bwimc_genv_idx="$e_idx"
            _bwimc_genv_cfgglobal="$e_cfgglobal"; _bwimc_genv_cfgsystem="$e_cfgsystem"
            [ "$cfg" = 0 ] || _bwimc_genv_cfg=1
            [ "$progrun" = 0 ] || _bwimc_genv_prog=1
            _bwimc_genv_oth="$e_oth"
        fi
        return 0
    fi
    _bwimc_unqv "${toks[$i]}"; tu=$_BWIMC_UNQ
    case "${tu##*/}" in
        git|git.exe|GIT|GIT.EXE|Git.exe) ;;
        *) _bwimc_git_wrapped "$1" "$_bwimc_gcwd" "$_bwimc_gcwd_unres" "$e_dir$e_wt$e_idx" "$progrun"; return 0 ;;
    esac
    start=$((i+1))

    dir="$cwd"
    [ "$_bwimc_gcwd_unres" = 1 ] && unres=1
    i=$start
    while [ "$i" -lt "$n" ]; do
        _bwimc_unqv "${toks[$i]}"; t=$_BWIMC_UNQ
        case "$t" in
            -C)
                i=$((i+1))
                if r=$(_bwimc_resolve_abs "${toks[$i]:-}" "$dir"); then dir="$r"; else unres=1; fi ;;
            -c|--config-env)
                cfg=1; i=$((i+1)); _bwimc_unqv "${toks[$i]:-}"; v=$_BWIMC_UNQ; _bwimc_cfg_key "$v"
                if [ "$t" = -c ]; then _bwimc_cfg_safe "$v" || progrun=1; else _bwimc_cfg_safe "$v" noval || progrun=1; fi ;;
            --config-env=*) cfg=1; _bwimc_cfg_key "${t#--config-env=}"; _bwimc_cfg_safe "${t#--config-env=}" noval || progrun=1 ;;
            -c*) cfg=1; _bwimc_cfg_key "${t#-c}"; _bwimc_cfg_safe "${t#-c}" || progrun=1 ;;
            --exec-path=*) progrun=1 ;;
            --git-dir|--work-tree|--namespace|--super-prefix) i=$((i+1)) ;;
            -*) ;;
            *) break ;;
        esac
        i=$((i+1))
    done
    i=$start
    while [ "$i" -lt "$n" ]; do
        _bwimc_unqv "${toks[$i]}"; t=$_BWIMC_UNQ
        case "$t" in
            -C|-c|--namespace|--config-env|--super-prefix) i=$((i+1)) ;;
            --git-dir=*) gitdir="${toks[$i]#*=}" ;;
            --git-dir) i=$((i+1)); gitdir="${toks[$i]:-}" ;;
            --work-tree=*) wtree="${toks[$i]#*=}" ;;
            --work-tree) i=$((i+1)); wtree="${toks[$i]:-}" ;;
            -*) ;;
            *) sub="$t"; break ;;
        esac
        i=$((i+1))
    done
    i=$((i+1))
    while [ "$i" -lt "$n" ]; do
        t="${toks[$i]}"
        if _bwimc_redirect_op_of "$t"; then
            [ -n "$_bwimc_op_rest" ] || i=$((i+1))
        else
            args+=("$(_bwimc_unq "$t")")
        fi
        i=$((i+1))
    done

    case "$sub" in
        remote)
            v=""
            for t in ${args[@]+"${args[@]}"}; do
                case "$t" in -*) ;; *) v="$t"; break ;; esac
            done
            case "$v" in add|set-url) _bwimc_g_repoint=1 ;; *) _bwimc_g_netop=1 ;; esac ;;
        push|fetch|pull|ls-remote) _bwimc_g_netop=1 ;;
    esac
    if [ "$_bwimc_g_repoint" = 1 ] && [ "$_bwimc_g_netop" = 1 ]; then
        _BWIMC_GIT_SUB="$sub"
        _bwimc_deny "repointed-remote" "$1" "$dir" ""
    fi

    if [ "$sub" = push ]; then
        [ "$_bwimc_g_jail" = 0 ] || _bwimc_deny "chroot-git" "$1" "$dir" ""
        _BWIMC_GIT_SUB=push
        [ "$_bwimc_gcwd_unres" = 1 ] && unres=1
        if [ "${#args[@]}" -gt 0 ]; then
            _bwimc_git_push "$1" "$dir" "$unres" "${args[@]}"
        fi
        _BWIMC_GIT_SUB=""
        _bwimc_git_alts "$1"
        return 0
    fi

    if [ "${_bwimc_g_xargs:-0}" = 1 ] && [ -z "$sub" ]; then
        _BWIMC_GIT_SUB="(xargs stdin)"
        _bwimc_deny "unresolved-git-target" "$1" "$dir" ""
    fi
    if [ "${_bwimc_g_xinj:-0}" = 1 ]; then
        case "$sub" in
            add|stage|rm|checkout|restore|merge-base|ls-tree|ls-files|rev-parse|cat-file|status) ;;
            *) _BWIMC_GIT_SUB="$sub (xargs args)"
               _bwimc_deny "unresolved-git-target" "$1" "$dir" "" ;;
        esac
    fi
    local ow=0 of="" owt="${wtree:-$e_wt}" bc=0
    for v in ${args[@]+"${args[@]}"}; do
        if [ "$ow" = 1 ]; then
            of="$v"; ow=0
        else
            if [ "$sub" = archive ] && _bwimc_long_is "$v" output 1; then
                case "$v" in *=*) v="--output=${v#*=}" ;; *) v=--output ;; esac
            fi
            case "$v" in
                --) [ "$sub:$bc" = bundle:1 ] || break; ow=1; continue ;;
                --output) ow=1; continue ;;
                --output=*) of="${v#--output=}" ;;
                *)
                    case "$sub:$v" in
                        format-patch:--output-directory) ow=1; continue ;;
                        format-patch:--output-directory=*) of="${v#*=}" ;;
                        archive:-o|format-patch:-o) ow=1; continue ;;
                        archive:-o*|format-patch:-o*) of="${v#-o}" ;;
                        archive:-[!-]*o*|format-patch:-[!-]*o*)
                            of="${v#*o}"
                            [ -n "$of" ] || { ow=1; continue; } ;;
                        bundle:create) [ "$bc" != 0 ] || bc=1; continue ;;
                        bundle:-*) continue ;;
                        bundle:*) [ "$bc" = 1 ] || continue; of="$v"; bc=2 ;;
                        *) continue ;;
                    esac ;;
            esac
        fi
        _BWIMC_GIT_SUB="$sub --output"
        [ "$_bwimc_g_jail" = 0 ] || _bwimc_deny "chroot-git" "$1" "$dir" ""
        case "$of" in
            /*|'~'*|'$'*) ;;
            *) [ "$unres" = 0 ] || _bwimc_deny "unresolved-git-target" "$1" "$dir" ""
               if [ -n "$owt" ]; then
                   r=$(_bwimc_resolve_abs "$owt" "$dir") || _bwimc_deny "unresolved-git-target" "$owt" "$dir" ""
                   _bwimc_check_target "$of" "$r"
               fi ;;
        esac
        _bwimc_check_target "$of" "$dir"
        _BWIMC_GIT_SUB=""
    done

    if [ "$sub" = worktree ]; then
        local wt_op="" wt_dst="" wt_n=0 wt_skip=0 wt_eoo=0 wt_plain=1 wt_br="" wt_bskip=0
        for v in ${args[@]+"${args[@]}"}; do
            if [ "$wt_skip" = 1 ]; then
                [ "$wt_bskip" = 0 ] || wt_br="$v"
                wt_skip=0; wt_bskip=0; continue
            fi
            if [ "$wt_eoo" = 0 ]; then
                case "$v" in
                    --) wt_plain=0; [ -z "$wt_op" ] || wt_eoo=1; continue ;;
                    --reason) wt_plain=0; wt_skip=1; continue ;;
                    -q|--quiet) continue ;;
                    -b) [ -z "$wt_br" ] || wt_plain=0
                        wt_skip=1; wt_bskip=1; continue ;;
                    --*) wt_plain=0; continue ;;
                    -*)
                        wt_plain=0
                        if [[ ! "$v" =~ ^-[fdq]*[bB]. ]]; then
                            case "$v" in *[bB]) wt_skip=1 ;; esac
                        fi
                        continue ;;
                esac
            fi
            if [ -z "$wt_op" ]; then wt_op="$v"; continue; fi
            wt_n=$((wt_n+1))
            case "$wt_op:$wt_n" in add:1|move:2) wt_dst="$v" ;; esac
            [ "$wt_op:$wt_n" != add:1 ] || [ -n "$wt_br" ] || wt_plain=0
        done
        if [ -n "$wt_dst" ]; then
            case "$wt_op" in
                add|move)
                    _BWIMC_GIT_SUB="worktree $wt_op"
                    [ "$_bwimc_g_jail" = 0 ] || _bwimc_deny "chroot-git" "$1" "$dir" ""
                    case "$wt_dst" in
                        /*|'~'*|'$'*) ;;
                        *) [ "$unres" = 0 ] || _bwimc_deny "unresolved-git-target" "$1" "$dir" "" ;;
                    esac
                    if [ "$wt_op" = add ] && [ "$wt_plain" = 1 ] && [ "$wt_n" -le 2 ] \
                        && [ -z "$_bwimc_gcwd_alts" ] \
                        && [ "$cfg" = 0 ] && [ "$progrun" = 0 ] && [ "$unres" = 0 ] \
                        && [ "${_bwimc_g_wrap:-0}" = 0 ] && [ "${_bwimc_g_repoint:-0}" = 0 ] \
                        && [ -z "$gitdir$wtree$idx$e_dir$e_wt$e_idx" ] && [ "$e_oth" = 0 ] \
                        && ! _bwimc_git_args_prog "$sub" "${args[@]}" \
                        && _bwimc_adopted_worktree_add "$dir" "$wt_dst" "$wt_br"; then
                        :
                    else
                        _bwimc_check_target "$wt_dst" "$dir"
                    fi
                    _BWIMC_GIT_SUB="" ;;
            esac
        fi
    fi
    if [ "$progrun" = 0 ] && [ "${#args[@]}" -gt 0 ] && _bwimc_git_args_prog "$sub" "${args[@]}"; then
        progrun=1
    fi

    case "$cfg:$sub" in
        1:pull|1:fetch|1:archive) ;;
        *)
            if [ "${#args[@]}" -gt 0 ]; then
                [ "$progrun" = 0 ] && _bwimc_git_sub_is_read "$sub" "${args[@]}" && return 0
            else
                [ "$progrun" = 0 ] && _bwimc_git_sub_is_read "$sub" && return 0
            fi ;;
    esac
    [ "$_bwimc_g_jail" = 0 ] || _bwimc_deny "chroot-git" "$1" "$dir" ""

    _BWIMC_GIT_SUB="$sub"
    [ "$progrun" = 0 ] || _BWIMC_GIT_SUB="$sub (runs a program: a -c/--config-env key off the safe list, a pager, --exec-path, --ext-diff/--textconv, --upload-pack, an ext:: URL or a program env such as GIT_EXTERNAL_DIFF/HOME, in any earlier statement)"
    [ -n "$gitdir" ] || gitdir="$e_dir"
    [ -n "$wtree" ] || wtree="$e_wt"
    idx="$e_idx"
    if [ "$unres" = 1 ]; then
        _bwimc_deny "unresolved-git-target" "$1" "$dir" ""
    fi
    local gtarget
    if [ -n "$gitdir" ]; then
        r=$(_bwimc_resolve_abs "$gitdir" "$dir") || _bwimc_deny "unresolved-git-target" "$gitdir" "$dir" ""
        _bwimc_git_check_path "$r" "git-dir $gitdir"
        gtarget="$r"
    else
        _bwimc_git_check_path "$dir" "repo $dir"
        gtarget="$dir"
    fi
    case "$sub" in
        config)
            local cfg_scope="" cfg_file="" cfg_want=0
            for v in ${args[@]+"${args[@]}"}; do
                if [ "$cfg_want" != 0 ]; then
                    [ "$cfg_want" = 1 ] && cfg_file="$v"
                    cfg_want=0
                    continue
                fi
                case "$v" in
                    --global|--system|--worktree) cfg_scope="$v" ;;
                    -f|--file) cfg_want=1 ;;
                    -f?*) cfg_file="${v#-f}" ;;
                    --file=*) cfg_file="${v#--file=}" ;;
                    --blob|--type|--default|--comment) cfg_want=2 ;;
                esac
            done
            case "$cfg_scope" in
                --global)
                    if [ -n "$e_cfgglobal" ]; then
                        r=$(_bwimc_resolve_abs "$e_cfgglobal" "$dir") || _bwimc_deny "unresolved-git-target" "$e_cfgglobal" "$dir" ""
                        _bwimc_git_check_path "$r" "config --global (GIT_CONFIG_GLOBAL) $e_cfgglobal"
                    fi ;;
                --system)
                    if [ -n "$e_cfgsystem" ]; then
                        r=$(_bwimc_resolve_abs "$e_cfgsystem" "$dir") || _bwimc_deny "unresolved-git-target" "$e_cfgsystem" "$dir" ""
                        _bwimc_git_check_path "$r" "config --system (GIT_CONFIG_SYSTEM) $e_cfgsystem"
                    fi ;;
                --worktree) : ;;
                "")
                    if [ -n "$cfg_file" ]; then
                        r=$(_bwimc_resolve_abs "$cfg_file" "$dir") || _bwimc_deny "unresolved-git-target" "$cfg_file" "$dir" ""
                        _bwimc_git_check_path "$r" "config --file $cfg_file"
                    else
                        _bwimc_git_check_common_owner "$gtarget" "config clause $1"
                    fi ;;
            esac
            ;;
        remote)
            local remote_first=""
            for v in ${args[@]+"${args[@]}"}; do
                case "$v" in -*) ;; *) remote_first="$v"; break ;; esac
            done
            case "$remote_first" in
                update|prune|show) : ;;
                *) _bwimc_git_check_common_owner "$gtarget" "remote clause $1" ;;
            esac
            ;;
        branch)
            local br_danger=0 br_upstream=0 br_movecopy=0 br_move=0 br_want_val=0
            local br_first="" br_last="" br_target
            for v in ${args[@]+"${args[@]}"}; do
                if [ "$br_want_val" = 1 ]; then
                    br_want_val=0
                    continue
                fi
                case "$v" in
                    -u|--set-upstream-to)
                        br_danger=1; br_upstream=1; br_want_val=1 ;;
                    -u?*)
                        br_danger=1; br_upstream=1 ;;
                    --set-upstream-to=*|--set-upstream|--unset-upstream)
                        br_danger=1; br_upstream=1 ;;
                    -M|--move)
                        br_danger=1; br_movecopy=1; br_move=1 ;;
                    -C|--copy)
                        br_danger=1; br_movecopy=1 ;;
                    -m)
                        br_danger=1; br_movecopy=1; br_move=1 ;;
                    -c)
                        br_movecopy=1 ;;
                    --*)
                        _bwimc_is_long_abbrev "force" "$v" && br_danger=1 ;;
                    -*)
                        _bwimc_short_has "$v" ufmMC && br_danger=1
                        case "$v" in *[mM]*) br_movecopy=1; br_move=1 ;; esac
                        case "$v" in *[cC]*) br_movecopy=1 ;; esac
                        case "$v" in
                            *u) br_danger=1; br_upstream=1; br_want_val=1 ;;
                            *u*) br_danger=1; br_upstream=1 ;;
                        esac ;;
                    *)
                        [ -n "$br_first" ] || br_first="$v"
                        br_last="$v" ;;
                esac
            done
            if [ "$br_upstream" = 1 ] || [ "$br_movecopy" = 1 ]; then
                br_target="$br_last"
            else
                br_target="$br_first"
            fi
            case "$br_target" in
                main|master)
                    [ "$br_danger" = 1 ] && _bwimc_git_check_common_owner "$gtarget" "branch clause $1" ;;
            esac
            if [ "$br_move" = 1 ] && [ "$br_danger" = 1 ]; then
                case "$br_first" in
                    main|master)
                        _bwimc_git_check_common_owner "$gtarget" "branch clause $1 (move source)" ;;
                esac
            fi
            ;;
        update-ref|symbolic-ref)
            local gref_want=""
            for v in ${args[@]+"${args[@]}"}; do
                if [ -n "$gref_want" ]; then
                    gref_want=""
                    continue
                fi
                case "$v" in
                    --stdin)
                        _bwimc_git_check_common_owner "$gtarget" "$sub --stdin clause $1"
                        break ;;
                    -m) gref_want=1 ;;
                    -*) ;;
                    refs/heads/main|refs/heads/master)
                        _bwimc_git_check_common_owner "$gtarget" "$sub clause $1"
                        break ;;
                    *) break ;;
                esac
            done
            ;;
        checkout|switch)
            local gco_flag gco_want=0 gco_rest
            case "$sub" in checkout) gco_flag=B ;; *) gco_flag=C ;; esac
            for v in ${args[@]+"${args[@]}"}; do
                if [ "$gco_want" = 1 ]; then
                    case "$v" in
                        refs/heads/main|refs/heads/master|main|master)
                            _bwimc_git_check_common_owner "$gtarget" "$sub -$gco_flag clause $1" ;;
                    esac
                    gco_want=0
                    continue
                fi
                case "$v" in
                    --force-create=*)
                        case "${v#--force-create=}" in
                            refs/heads/main|refs/heads/master|main|master)
                                _bwimc_git_check_common_owner "$gtarget" "$sub --force-create clause $1" ;;
                        esac ;;
                    --force-create) gco_want=1 ;;
                    --*) ;;
                    -*"$gco_flag"*)
                        gco_rest="${v#*"$gco_flag"}"
                        if [ -n "$gco_rest" ]; then
                            case "$gco_rest" in
                                refs/heads/main|refs/heads/master|main|master)
                                    _bwimc_git_check_common_owner "$gtarget" "$sub -$gco_flag clause $1" ;;
                            esac
                        else
                            gco_want=1
                        fi ;;
                esac
            done
            ;;
    esac
    if [ -n "$wtree" ]; then
        r=$(_bwimc_resolve_abs "$wtree" "$dir") || _bwimc_deny "unresolved-git-target" "$wtree" "$dir" ""
        _bwimc_git_check_path "$r" "work-tree $wtree"
    fi
    if [ -n "$idx" ]; then
        r=$(_bwimc_resolve_abs "$idx" "$dir") || _bwimc_deny "unresolved-git-target" "$idx" "$dir" ""
        _bwimc_git_check_path "$r" "index-file $idx"
    fi
    _BWIMC_GIT_SUB=""
    _bwimc_git_alts "$1"
}

_bwimc_git_alts() {
    if [ -z "$_bwimc_galt_mode" ] && [ -n "$_bwimc_gcwd_alts" ]; then
        local saved_cwd="$_bwimc_gcwd" saved_unres="$_bwimc_gcwd_unres" alt
        _bwimc_galt_mode=1
        while IFS= read -r alt; do
            [ -n "$alt" ] || continue
            _bwimc_gcwd="$alt"; _bwimc_gcwd_unres=0
            _bwimc_git_clause "$1"
        done <<< "$_bwimc_gcwd_alts"
        _bwimc_gcwd="$saved_cwd"; _bwimc_gcwd_unres="$saved_unres"
        _bwimc_galt_mode=""
    fi
}

_BWIMC_GIT_SUB=""
_bwimc_join_continuations() {
    local t="$1" o="" c n
    case "$t" in *\\*) ;; *) printf '%s' "$t"; return 0 ;; esac
    while [[ "$t" == *\\* ]]; do
        c="${t%%\\*}"; o+="$c"
        t="${t:$((${#c}+1))}"
        n="${t:0:1}"; t="${t:1}"
        [ "$n" = "$_BWIMC_NL" ] && continue
        o="$o\\$n"
    done
    printf '%s' "$o$t"
}
_BWIMC_SUBOPEN=$'\003+'
_BWIMC_SUBCLOSE=$'\003-'
_bwimc_verb_clauses() {
    local text="${1//$'\003'/_}" line n bi=0 bodies=() k
    # shellcheck disable=SC2016  # literal `$(` is the glob pattern
    case "$text" in
        *'$('*|*'`'*) ;;
        *) _bwimc_split_clauses "$text"; return 0 ;;
    esac
    _bwimc_subst_split "$text"
    local skel="$_BWIMC_SKEL"
    for k in ${_BWIMC_BODIES[@]+"${!_BWIMC_BODIES[@]}"}; do
        bodies+=("${_BWIMC_BODIES[$k]}")
    done
    while IFS= read -r line; do
        _bwimc_count_stubs "$line"; n=$_BWIMC_CNT
        while [ "$n" -gt 0 ] && [ "$bi" -lt "${#bodies[@]}" ]; do
            printf '%s\n' "$_BWIMC_SUBOPEN"
            _bwimc_verb_clauses "${bodies[$bi]}"
            printf '%s\n' "$_BWIMC_SUBCLOSE"
            bi=$((bi+1)); n=$((n-1))
        done
        printf '%s\n' "$line"
    done < <(_bwimc_split_clauses "$skel" skel)
}

_bwimc_ghb=$(_bwimc_join_continuations "$_bwimc_hb")
_bwimc_gcwd="$_bwimc_cwd"
_bwimc_gcwd_unres=0
_bwimc_gcwd_alts=""
_bwimc_galt_mode=""
_bwimc_genv_dir=""
_bwimc_genv_wt=""
_bwimc_genv_idx=""
_bwimc_genv_cfgglobal=""
_bwimc_genv_cfgsystem=""
_bwimc_genv_cfg=0
_bwimc_genv_prog=0
_bwimc_genv_oth=0
_bwimc_g_repoint=0
_bwimc_g_netop=0
_bwimc_g_jail=0
_bwimc_g_wrap=0
_bwimc_g_wprog=0
_bwimc_g_xargs=0
_bwimc_g_xinj=0
_bwimc_g_xtract_ok=0
case "$_bwimc_ghb" in
    *archive*) ! _bwimc_xtract_ok "$_bwimc_ghb" || _bwimc_g_xtract_ok=1 ;;
esac
while IFS= read -r _bwimc_clause; do
    _bwimc_nonblank "$_bwimc_clause" || continue
    case "$_bwimc_clause" in "$_BWIMC_SUBOPEN"|"$_BWIMC_SUBCLOSE") continue ;; esac
    ! _bwimc_is_colon "$_bwimc_clause" || continue
    _bwimc_clause_unpipe _bwimc_clause
    _bwimc_gclause=$(_bwimc_space_before_redirects "$_bwimc_clause")
    while IFS= read -r _bwimc_gfrag; do
        _bwimc_git_clause "$_bwimc_gfrag"
    done < <(printf '%s\n' "${_bwimc_gclause//\`/$'\n'}")
done < <(_bwimc_verb_clauses "$_bwimc_ghb")

_bwimc_ecwd="$_bwimc_cwd"
_bwimc_ecwd_unres=0
_bwimc_ecwd_pushn=0
_bwimc_ecwd_pure=1
_bwimc_ecwd_first=1
_bwimc_ecwd_sure=0; _bwimc_ecwd_kept=0
_bwimc_fsmut=""
_bwimc_spd_on=0
_bwimc_sub_ecwd=(); _bwimc_sub_unres=(); _bwimc_sub_pushn=(); _bwimc_sub_d=0
while IFS= read -r _bwimc_clause; do
    _bwimc_chroot=""
    if [ "$_bwimc_spd_on" = 1 ]; then
        _bwimc_ecwd="$_bwimc_spd_ecwd"; _bwimc_ecwd_unres="$_bwimc_spd_unres"; _bwimc_spd_on=0
    fi
    case "$_bwimc_clause" in
        "$_BWIMC_SUBOPEN")
            _bwimc_ecwd_first=0; _bwimc_ecwd_sure=0
            _bwimc_sub_ecwd[_bwimc_sub_d]="$_bwimc_ecwd"
            _bwimc_sub_unres[_bwimc_sub_d]="$_bwimc_ecwd_unres"
            _bwimc_sub_pushn[_bwimc_sub_d]="$_bwimc_ecwd_pushn"
            _bwimc_sub_d=$((_bwimc_sub_d+1))
            continue ;;
        "$_BWIMC_SUBCLOSE")
            _bwimc_ecwd_sure=0
            if [ "$_bwimc_sub_d" -gt 0 ]; then
                _bwimc_sub_d=$((_bwimc_sub_d-1))
                _bwimc_ecwd="${_bwimc_sub_ecwd[_bwimc_sub_d]}"
                _bwimc_ecwd_unres="${_bwimc_sub_unres[_bwimc_sub_d]}"
                _bwimc_ecwd_pushn="${_bwimc_sub_pushn[_bwimc_sub_d]}"
            fi
            continue ;;
    esac
    ! _bwimc_is_colon "$_bwimc_clause" || continue
    _bwimc_nonblank "$_bwimc_clause" || continue
    _bwimc_clause_unpipe _bwimc_clause
    _tolower_ascii "$_bwimc_clause"
    _bwimc_clause_lc="$_TOLOWER_OUT"
    _bwimc_interp_seen=0
    _bwimc_clause_sp=$(_bwimc_space_before_redirects "$_bwimc_clause")
    _bwimc_sure_before_clause="$_bwimc_ecwd_sure"
    _bwimc_ecwd_track "$_bwimc_clause_sp" "$_bwimc_clause_piped"
    _bwimc_strip_prefix "$_bwimc_clause"
    if [ "$_BWIMC_SP0" != "$_bwimc_clause" ]; then
        _bwimc_clause_lc="${_bwimc_clause_lc:$((${#_bwimc_clause} - ${#_BWIMC_SP0}))}"
        _bwimc_clause_sp=$(_bwimc_space_before_redirects "$_BWIMC_SP0")
    fi
    _bwimc_wrap_lc="$_bwimc_clause_lc"; _bwimc_wrap_sp="$_bwimc_clause_sp"
    [ -z "$_BWIMC_SPROOT" ] || _bwimc_root_model "$_BWIMC_SPROOT"
    if [ -n "$_BWIMC_SPDIR" ]; then
        _bwimc_spd_ecwd="$_bwimc_ecwd"; _bwimc_spd_unres="$_bwimc_ecwd_unres"; _bwimc_spd_on=1
        _bwimc_chdir_model "$_BWIMC_SPDIR"
    fi
    if [ "$_BWIMC_SP" != "$_BWIMC_SP0" ]; then
        _bwimc_clause_lc="${_bwimc_clause_lc:$((${#_BWIMC_SP0} - ${#_BWIMC_SP}))}"
        _bwimc_clause_sp=$(_bwimc_space_before_redirects "$_BWIMC_SP")
    fi
    _bwimc_here_re="^[[:space:]]*([^[:space:]]*/)?(bash|sh|zsh|dash|ksh)([[:space:]]+-[abd-z]+)*[[:space:]]*<<<[[:space:]]*['\"]((tar|cpio|unzip)[A-Za-z0-9_./=:%+@, -]*)['\"][[:space:]]*$"
    if [[ "$_bwimc_clause_sp" =~ $_bwimc_here_re ]]; then
        _bwimc_clause_sp=${BASH_REMATCH[4]}
        _tolower_ascii "$_bwimc_clause_sp"; _bwimc_clause_lc="$_TOLOWER_OUT"
    fi

    if _bwimc_gm '^[[:space:]]*sed(\.exe)?[[:space:]]+'; then
        _bwimc_toks=()
        while IFS= read -r _bwimc_t; do _bwimc_toks+=("$_bwimc_t"); done < <(_bwimc_tokenize "$_bwimc_clause_sp")
        _bwimc_n=${#_bwimc_toks[@]}
        _bwimc_saw_ef=0
        _bwimc_saw_follow_symlinks=0
        _bwimc_saw_inplace=0
        _bwimc_bare=()
        _bwimc_dd=0
        _bwimc_i=1
        while [ "$_bwimc_i" -lt "$_bwimc_n" ]; do
            _bwimc_t="${_bwimc_toks[$_bwimc_i]}"
            if _bwimc_redirect_op_of "$_bwimc_t"; then
                _bwimc_i=$(_bwimc_skip_redirect_at "$_bwimc_i")
                continue
            fi
            if [ "$_bwimc_dd" = 1 ]; then
                _bwimc_bare+=("$_bwimc_t")
                _bwimc_i=$((_bwimc_i+1))
                continue
            fi
            if [ "$_bwimc_t" = "--" ]; then
                _bwimc_dd=1
                _bwimc_i=$((_bwimc_i+1))
                continue
            fi
            case "$_bwimc_t" in
                -e|--expression|-f|--file)
                    _bwimc_saw_ef=1
                    _bwimc_i=$((_bwimc_i+2))
                    continue
                    ;;
                -e?*|--expression=*|-f?*|--file=*)
                    _bwimc_saw_ef=1
                    _bwimc_i=$((_bwimc_i+1))
                    continue
                    ;;
                --*)
                    if _bwimc_is_long_abbrev "expression" "$_bwimc_t" || _bwimc_is_long_abbrev "file" "$_bwimc_t"; then
                        _bwimc_saw_ef=1
                        case "$_bwimc_t" in
                            *=*) : ;;
                            *) _bwimc_i=$((_bwimc_i+1)) ;;
                        esac
                    elif _bwimc_is_long_abbrev "follow-symlinks" "$_bwimc_t"; then
                        _bwimc_saw_follow_symlinks=1
                    elif _bwimc_is_long_abbrev "in-place" "$_bwimc_t"; then
                        _bwimc_saw_inplace=1
                    fi
                    _bwimc_i=$((_bwimc_i+1))
                    continue
                    ;;
                -*)
                    _bwimc_sed_bundle="${_bwimc_t#-}"
                    while [ -n "$_bwimc_sed_bundle" ]; do
                        case "${_bwimc_sed_bundle:0:1}" in
                            i) _bwimc_saw_inplace=1; break ;;
                            e|f)
                                _bwimc_saw_ef=1
                                _bwimc_sed_bundle="${_bwimc_sed_bundle:1}"
                                [ -z "$_bwimc_sed_bundle" ] && _bwimc_i=$((_bwimc_i+1))
                                break
                                ;;
                            l) break ;;
                        esac
                        _bwimc_sed_bundle="${_bwimc_sed_bundle:1}"
                    done
                    _bwimc_i=$((_bwimc_i+1))
                    continue
                    ;;
                *)
                    _bwimc_bare+=("$_bwimc_t")
                    _bwimc_i=$((_bwimc_i+1))
                    ;;
            esac
        done
        if [ "$_bwimc_saw_inplace" = 1 ]; then
            _bwimc_start=0
            if [ "$_bwimc_saw_ef" = 0 ] && [ "${#_bwimc_bare[@]}" -ge 1 ]; then
                _bwimc_start=1
            fi
            _bwimc_sed_mode=entry
            [ "$_bwimc_saw_follow_symlinks" = 1 ] && _bwimc_sed_mode=follow
            _bwimc_k=$_bwimc_start
            while [ "$_bwimc_k" -lt "${#_bwimc_bare[@]}" ]; do
                _bwimc_cd_guard "${_bwimc_bare[$_bwimc_k]}" "$_bwimc_sed_mode"
                _bwimc_check_target "${_bwimc_bare[$_bwimc_k]}" "$_bwimc_ecwd" "$_bwimc_sed_mode"
                _bwimc_k=$((_bwimc_k+1))
            done
        fi

    elif _bwimc_gm '^[[:space:]]*eval([[:space:]]|$)'; then
        _bwimc_interp_seen=1
        _bwimc_check_interp_body "$_bwimc_clause_sp" eval

    elif _bwimc_gm '^[[:space:]]*([^[:space:]]*/)?(bash|sh|zsh|dash|ksh)(\.exe)?([[:space:]]+[^[:space:]]+)*[[:space:]]+-[a-z]*c[a-z]*([[:space:]]|$)'; then
        _bwimc_interp_seen=1
        _bwimc_check_interp_body "$_bwimc_clause_sp" shc

    elif _bwimc_gm '^[[:space:]]*(install|rsync)(\.exe)?[[:space:]]+'; then
        _bwimc_verb=$(printf '%s' "$_bwimc_clause_lc" | sed -E 's/^[[:space:]]*(install|rsync).*/\1/')
        _bwimc_toks=()
        while IFS= read -r _bwimc_t; do _bwimc_toks+=("$_bwimc_t"); done < <(_bwimc_tokenize "$_bwimc_clause_sp")
        _bwimc_ops=()
        _bwimc_tdir_raw=""
        _bwimc_dd=0
        _bwimc_install_dmode=0
        _bwimc_ntoks=${#_bwimc_toks[@]}
        _bwimc_i=1
        while [ "$_bwimc_i" -lt "$_bwimc_ntoks" ]; do
            _bwimc_t="${_bwimc_toks[$_bwimc_i]}"
            if _bwimc_redirect_op_of "$_bwimc_t"; then
                _bwimc_i=$(_bwimc_skip_redirect_at "$_bwimc_i")
                continue
            fi
            if [ "$_bwimc_dd" = 1 ]; then
                _bwimc_ops+=("$_bwimc_t")
                _bwimc_i=$((_bwimc_i+1))
                continue
            fi
            if [ "$_bwimc_t" = "--" ]; then
                _bwimc_dd=1
                _bwimc_i=$((_bwimc_i+1))
                continue
            fi
            if [ "$_bwimc_verb" = "install" ]; then
                case "$_bwimc_t" in
                    -t?*)
                        _bwimc_tdir_raw="${_bwimc_t#-t}"
                        _bwimc_i=$((_bwimc_i+1))
                        continue
                        ;;
                    -t|--target-directory)
                        _bwimc_i=$(_bwimc_next_optval_idx "$_bwimc_i")
                        [ "$_bwimc_i" -lt "$_bwimc_ntoks" ] && _bwimc_tdir_raw="${_bwimc_toks[$_bwimc_i]}"
                        _bwimc_i=$((_bwimc_i+1))
                        continue
                        ;;
                    --target-directory=*)
                        _bwimc_tdir_raw="${_bwimc_t#--target-directory=}"
                        _bwimc_i=$((_bwimc_i+1))
                        continue
                        ;;
                    -d|--directory)
                        _bwimc_install_dmode=1
                        _bwimc_i=$((_bwimc_i+1))
                        continue
                        ;;
                    -m|--mode|-o|--owner|-g|--group|-S|--suffix|--strip-program)
                        _bwimc_i=$(_bwimc_next_optval_idx "$_bwimc_i")
                        _bwimc_i=$((_bwimc_i+1))
                        continue
                        ;;
                esac
            fi
            if [ "$_bwimc_verb" = "rsync" ]; then
                case "$_bwimc_t" in
                    -e|-f|--filter|--exclude|--exclude-from|--include|--include-from|--files-from|--temp-dir|-T|--backup-dir|--link-dest|--compare-dest|--copy-dest|--partial-dir|--log-file|--log-file-format|--out-format|--password-file|--bwlimit|--timeout|--contimeout|--port|--address|--sockopts|--usermap|--groupmap|--chown|--rsync-path|--rsh|--protocol|--checksum-seed|--max-size|--min-size|--modify-window|--skip-compress|--chmod|-B|--block-size|-M|--remote-option|--suffix|--max-delete|--iconv|--compress-level|--checksum-choice|--write-batch|--only-write-batch|--read-batch|--stop-after)
                        _bwimc_i=$(_bwimc_next_optval_idx "$_bwimc_i")
                        _bwimc_i=$((_bwimc_i+1))
                        continue
                        ;;
                esac
            fi
            case "$_bwimc_t" in
                -*) : ;;
                *) _bwimc_ops+=("$_bwimc_t") ;;
            esac
            _bwimc_i=$((_bwimc_i+1))
        done
        if [ -n "$_bwimc_tdir_raw" ]; then
            _bwimc_cd_guard "$_bwimc_tdir_raw"
            _bwimc_check_target "$_bwimc_tdir_raw" "$_bwimc_ecwd"
        elif [ "$_bwimc_install_dmode" = 1 ]; then
            _bwimc_k=0
            while [ "$_bwimc_k" -lt "${#_bwimc_ops[@]}" ]; do
                _bwimc_cd_guard "${_bwimc_ops[$_bwimc_k]}"
                _bwimc_check_target "${_bwimc_ops[$_bwimc_k]}" "$_bwimc_ecwd"
                _bwimc_k=$((_bwimc_k+1))
            done
        elif [ "${#_bwimc_ops[@]}" -ge 2 ]; then
            _bwimc_dest_raw="${_bwimc_ops[$((${#_bwimc_ops[@]}-1))]}"
            _bwimc_dest_remote=0
            case "$_bwimc_dest_raw" in
                [A-Za-z]:[/\\]*) ;;
                rsync://*) _bwimc_dest_remote=1 ;;
                *) case "${_bwimc_dest_raw%%/*}" in *:*) _bwimc_dest_remote=1 ;; esac ;;
            esac
            if [ "$_bwimc_dest_remote" = 0 ]; then
                _bwimc_cd_guard "$_bwimc_dest_raw"
                _bwimc_check_target "$_bwimc_dest_raw" "$_bwimc_ecwd"
            fi
        fi

    elif _bwimc_gm '^[[:space:]]*dd(\.exe)?([[:space:]]|$)'; then
        _bwimc_toks=()
        while IFS= read -r _bwimc_t; do _bwimc_toks+=("$_bwimc_t"); done < <(_bwimc_tokenize "$_bwimc_clause_sp")
        _bwimc_ntoks=${#_bwimc_toks[@]}
        _bwimc_i=1
        while [ "$_bwimc_i" -lt "$_bwimc_ntoks" ]; do
            _bwimc_t="${_bwimc_toks[$_bwimc_i]}"
            if _bwimc_redirect_op_of "$_bwimc_t"; then
                _bwimc_i=$(_bwimc_skip_redirect_at "$_bwimc_i")
                continue
            fi
            case "$_bwimc_t" in
                of=*)
                    _bwimc_ddof_raw="${_bwimc_t#of=}"
                    _bwimc_cd_guard "$_bwimc_ddof_raw"
                    _bwimc_check_target "$_bwimc_ddof_raw" "$_bwimc_ecwd"
                    ;;
            esac
            _bwimc_i=$((_bwimc_i+1))
        done

    elif _bwimc_gm '^[[:space:]]*(cp|mv)(\.exe)?[[:space:]]+'; then
        _bwimc_verb=$(printf '%s' "$_bwimc_clause_lc" | sed -E 's/^[[:space:]]*(cp|mv).*/\1/')
        _bwimc_toks=()
        while IFS= read -r _bwimc_t; do _bwimc_toks+=("$_bwimc_t"); done < <(_bwimc_tokenize "$_bwimc_clause_sp")
        _bwimc_ops=()
        _bwimc_tdir_raw=""
        _bwimc_nodrf=0
        _bwimc_rmdest=0
        _bwimc_force=0
        _bwimc_dd=0
        _bwimc_ntoks=${#_bwimc_toks[@]}
        _bwimc_i=1
        while [ "$_bwimc_i" -lt "$_bwimc_ntoks" ]; do
            _bwimc_t="${_bwimc_toks[$_bwimc_i]}"
            if _bwimc_redirect_op_of "$_bwimc_t"; then
                _bwimc_i=$(_bwimc_skip_redirect_at "$_bwimc_i")
                continue
            fi
            if [ "$_bwimc_dd" = 1 ]; then
                _bwimc_ops+=("$_bwimc_t")
                _bwimc_i=$((_bwimc_i+1))
                continue
            fi
            if [ "$_bwimc_t" = "--" ]; then
                _bwimc_dd=1
                _bwimc_i=$((_bwimc_i+1))
                continue
            fi
            case "$_bwimc_t" in
                -*)
                    _bwimc_opt_scan "$_bwimc_t"
                    [ -n "$_BWIMC_OPT_TDIR" ] && _bwimc_tdir_raw="$_BWIMC_OPT_TDIR"
                    [ "$_BWIMC_OPT_BIGT" = 1 ] && _bwimc_nodrf=1
                    [ "$_BWIMC_OPT_RMDEST" = 1 ] && _bwimc_rmdest=1
                    [ "$_BWIMC_OPT_FORCE" = 1 ] && _bwimc_force=1
                    if [ "$_BWIMC_OPT_TWANT" = 1 ]; then
                        _bwimc_i=$(_bwimc_next_optval_idx "$_bwimc_i")
                        [ "$_bwimc_i" -lt "$_bwimc_ntoks" ] && _bwimc_tdir_raw="${_bwimc_toks[$_bwimc_i]}"
                    fi
                    ;;
                *) _bwimc_ops+=("$_bwimc_t") ;;
            esac
            _bwimc_i=$((_bwimc_i+1))
        done
        [ "$_bwimc_verb" = "mv" ] || _bwimc_nodrf=0
        [ "$_bwimc_verb" = "cp" ] || _bwimc_rmdest=0
        [ "$_bwimc_verb" = "cp" ] || _bwimc_force=0
        _bwimc_child_mode=follow
        [ "$_bwimc_verb" = "mv" ] && _bwimc_child_mode=entry
        [ "$_bwimc_rmdest" = 1 ] && _bwimc_child_mode=entry
        [ "$_bwimc_rmdest" = 0 ] && [ "$_bwimc_force" = 1 ] && _bwimc_child_mode=both
        _bwimc_src_cdmode=follow
        [ "$_bwimc_verb" = "mv" ] && _bwimc_src_cdmode=entry
        if [ -n "$_bwimc_tdir_raw" ]; then
            _bwimc_dpass=0
            for _bwimc_dbase in "$_bwimc_ecwd" "$_bwimc_cwd"; do
                _bwimc_dpass=$((_bwimc_dpass+1))
                if [ "$_bwimc_dpass" = 2 ] && [ "$_bwimc_cwd" = "$_bwimc_ecwd" ]; then break; fi
                _bwimc_cd_guard "$_bwimc_tdir_raw"
                _bwimc_dest_abs=$(_bwimc_resolve_abs "$_bwimc_tdir_raw" "$_bwimc_dbase") || _bwimc_dest_abs=""
                if [ -n "$_bwimc_dest_abs" ]; then
                    _bwimc_check_abs "$_bwimc_dest_abs" "$_bwimc_tdir_raw" follow
                else
                    _bwimc_check_glob_operand "$_bwimc_tdir_raw" "$_bwimc_dbase"
                fi
                _bwimc_j=0
                while [ "$_bwimc_j" -lt "${#_bwimc_ops[@]}" ]; do
                    _bwimc_src_raw="${_bwimc_ops[$_bwimc_j]}"
                    [ "$_bwimc_verb" = "mv" ] && _bwimc_cd_guard "$_bwimc_src_raw" "$_bwimc_src_cdmode"
                    _bwimc_src_abs=$(_bwimc_resolve_abs "$_bwimc_src_raw" "$_bwimc_ecwd") || _bwimc_src_abs=""
                    if [ "$_bwimc_verb" = "mv" ]; then
                        if [ -n "$_bwimc_src_abs" ]; then
                            _bwimc_check_abs "$_bwimc_src_abs" "$_bwimc_src_raw" \
                                "$(_bwimc_mode_for_operand "$_bwimc_src_raw" entry)"
                        else
                            _bwimc_check_glob_operand "$_bwimc_src_raw" "$_bwimc_ecwd"
                        fi
                    fi
                    if [ -n "$_bwimc_src_abs" ] && [ -n "$_bwimc_dest_abs" ]; then
                        _bwimc_base="${_bwimc_src_abs##*/}"
                        _bwimc_check_abs "${_bwimc_dest_abs%/}/$_bwimc_base" "$_bwimc_tdir_raw" "$_bwimc_child_mode"
                    fi
                    _bwimc_j=$((_bwimc_j+1))
                done
            done
        else
            _bwimc_n=${#_bwimc_ops[@]}
            if [ "$_bwimc_n" -ge 2 ]; then
                _bwimc_dest_raw="${_bwimc_ops[$((_bwimc_n-1))]}"
                _bwimc_dpass=0
                for _bwimc_dbase in "$_bwimc_ecwd" "$_bwimc_cwd"; do
                    _bwimc_dpass=$((_bwimc_dpass+1))
                    if [ "$_bwimc_dpass" = 2 ] && [ "$_bwimc_cwd" = "$_bwimc_ecwd" ]; then break; fi
                    _bwimc_dest_abs=$(_bwimc_resolve_abs "$_bwimc_dest_raw" "$_bwimc_dbase") || _bwimc_dest_abs=""
                    _bwimc_dest_is_dir=0
                    _bwimc_dest_mode=follow
                    if [ -n "$_bwimc_dest_abs" ]; then
                        if [ "$_bwimc_nodrf" = 1 ]; then
                            _bwimc_dest_mode=$(_bwimc_mode_for_operand "$_bwimc_dest_raw" entry)
                        else
                            [ -d "$_bwimc_dest_abs" ] && _bwimc_dest_is_dir=1
                            if [ "$_bwimc_dest_is_dir" = 0 ] && { [ "$_bwimc_verb" = "mv" ] || [ "$_bwimc_rmdest" = 1 ]; }; then
                                _bwimc_dest_mode=$(_bwimc_mode_for_operand "$_bwimc_dest_raw" entry)
                            elif [ "$_bwimc_dest_is_dir" = 0 ] && [ "$_bwimc_force" = 1 ]; then
                                _bwimc_dest_mode=$(_bwimc_mode_for_operand "$_bwimc_dest_raw" both)
                            fi
                        fi
                        _bwimc_check_abs "$_bwimc_dest_abs" "$_bwimc_dest_raw" "$_bwimc_dest_mode"
                    else
                        _bwimc_check_glob_operand "$_bwimc_dest_raw" "$_bwimc_dbase"
                    fi
                    _bwimc_cd_guard "$_bwimc_dest_raw" "$_bwimc_dest_mode"
                    _bwimc_j=0
                    while [ "$_bwimc_j" -lt "$((_bwimc_n-1))" ]; do
                        _bwimc_src_raw="${_bwimc_ops[$_bwimc_j]}"
                        [ "$_bwimc_verb" = "mv" ] && _bwimc_cd_guard "$_bwimc_src_raw" "$_bwimc_src_cdmode"
                        _bwimc_src_abs=$(_bwimc_resolve_abs "$_bwimc_src_raw" "$_bwimc_ecwd") || _bwimc_src_abs=""
                        if [ "$_bwimc_verb" = "mv" ]; then
                            if [ -n "$_bwimc_src_abs" ]; then
                                _bwimc_check_abs "$_bwimc_src_abs" "$_bwimc_src_raw" \
                                    "$(_bwimc_mode_for_operand "$_bwimc_src_raw" entry)"
                            else
                                _bwimc_check_glob_operand "$_bwimc_src_raw" "$_bwimc_ecwd"
                            fi
                        fi
                        if [ -n "$_bwimc_src_abs" ] && [ -n "$_bwimc_dest_abs" ] && [ "$_bwimc_nodrf" = 0 ]; then
                            if [ "$_bwimc_dest_is_dir" = 1 ]; then
                                _bwimc_base="${_bwimc_src_abs##*/}"
                                _bwimc_check_abs "${_bwimc_dest_abs%/}/$_bwimc_base" "$_bwimc_dest_raw" "$_bwimc_child_mode"
                            else
                                _bwimc_check_abs "$_bwimc_dest_abs" "$_bwimc_dest_raw" "$_bwimc_dest_mode"
                            fi
                        fi
                        _bwimc_j=$((_bwimc_j+1))
                    done
                done
            fi
        fi

    elif _bwimc_gm '^[[:space:]]*(rm|touch|truncate)(\.exe)?[[:space:]]+'; then
        _bwimc_verb=$(printf '%s' "$_bwimc_clause_lc" | sed -E 's/^[[:space:]]*(rm|touch|truncate).*/\1/')
        _bwimc_mode=follow
        [ "$_bwimc_verb" = "rm" ] && _bwimc_mode=entry
        _bwimc_toks=()
        while IFS= read -r _bwimc_t; do _bwimc_toks+=("$_bwimc_t"); done < <(_bwimc_tokenize "$_bwimc_clause_sp")
        _bwimc_dd=0
        _bwimc_i=1
        while [ "$_bwimc_i" -lt "${#_bwimc_toks[@]}" ]; do
            _bwimc_t="${_bwimc_toks[$_bwimc_i]}"
            if _bwimc_redirect_op_of "$_bwimc_t"; then
                _bwimc_i=$(_bwimc_skip_redirect_at "$_bwimc_i")
                continue
            fi
            if [ "$_bwimc_dd" = 1 ]; then
                _bwimc_cd_guard "$_bwimc_t" "$_bwimc_mode"
                _bwimc_check_target "$_bwimc_t" "$_bwimc_ecwd" "$_bwimc_mode"
                _bwimc_i=$((_bwimc_i+1))
                continue
            fi
            if [ "$_bwimc_t" = "--" ]; then
                _bwimc_dd=1
                _bwimc_i=$((_bwimc_i+1))
                continue
            fi
            case "$_bwimc_t" in
                -s|--size|-r|--reference)
                    [ "$_bwimc_verb" = truncate ] && _bwimc_i=$((_bwimc_i+1)) ;;
                -*) : ;;
                *) _bwimc_cd_guard "$_bwimc_t" "$_bwimc_mode"; _bwimc_check_target "$_bwimc_t" "$_bwimc_ecwd" "$_bwimc_mode" ;;
            esac
            _bwimc_i=$((_bwimc_i+1))
        done

    elif _bwimc_gm '^[[:space:]]*([^[:space:]]*/)?(tar|gtar|bsdtar)(\.exe)?[[:space:]]+'; then
        _bwimc_toks=()
        while IFS= read -r _bwimc_t; do _bwimc_toks+=("$_bwimc_t"); done < <(_bwimc_tokenize "$_bwimc_clause_sp")
        for _bwimc_dia in gnu bsd; do
            _bwimc_read_opts tar "$_bwimc_dia"
            for _bwimc_t in ${_bwimc_index[@]+"${_bwimc_index[@]}"}; do
                _bwimc_check_extract_cwd "$_bwimc_t"
            done
            [ "$_bwimc_x" = 1 ] || continue
            [ "$_bwimc_early" = 0 ] || [ "$_bwimc_so" = 1 ] || _bwimc_check_extract_cwd
            _bwimc_explicit_dirs=${#_bwimc_dirs[@]}
            if [ -n "$_bwimc_top" ] && [ "$_bwimc_so" = 0 ]; then _bwimc_dirs+=("$_bwimc_top"); _bwimc_explicit_dirs=1; fi
            if [ "${#_bwimc_dirs[@]}" = 0 ] && [ "$_bwimc_so" = 0 ]; then _bwimc_dirs=(.); fi
            _bwimc_cum=""
            for _bwimc_t in ${_bwimc_dirs[@]+"${_bwimc_dirs[@]}"}; do
                if [ "$_bwimc_explicit_dirs" = 0 ]; then
                    _bwimc_check_extract_cwd
                    continue
                fi
                _bwimc_unqv "$_bwimc_t"
                if [[ $_BWIMC_UNQ == /* || $_bwimc_t == '~'* || $_bwimc_t == '$'* || -z $_bwimc_cum ]]; then
                    _bwimc_cum="$_bwimc_t"
                else
                    _bwimc_cum="$_bwimc_cum/$_bwimc_t"
                fi
                _bwimc_cd_guard "$_bwimc_cum"; _bwimc_check_target "$_bwimc_cum" "$_bwimc_ecwd"
            done
        done

    elif _bwimc_gm '^[[:space:]]*([^[:space:]]*/)?(cpio|bsdcpio)[[:space:]]+'; then
        _bwimc_toks=()
        while IFS= read -r _bwimc_t; do _bwimc_toks+=("$_bwimc_t"); done < <(_bwimc_tokenize "$_bwimc_clause_sp")
        for _bwimc_dia in gnu bsd; do
            _bwimc_read_opts cpio "$_bwimc_dia"
            if [ "$_bwimc_pass" = 1 ]; then
                for _bwimc_t in ${_bwimc_names[@]+"${_bwimc_names[@]}"}; do
                    _bwimc_unqv "$_bwimc_t"
                    [[ -z $_bwimc_dest || $_BWIMC_UNQ == /* || $_bwimc_t == '~'* || $_bwimc_t == '$'* ]] || _bwimc_t="$_bwimc_dest/$_bwimc_t"
                    _bwimc_check_extract_cwd "$_bwimc_t"
                done
            fi
            if [ "$_bwimc_out" = 1 ]; then
                for _bwimc_t in ${_bwimc_files[@]+"${_bwimc_files[@]}"}; do
                    _bwimc_check_extract_cwd "$_bwimc_t"
                    _bwimc_unqv "$_bwimc_t"
                    [[ -z $_bwimc_dest || $_BWIMC_UNQ == /* || $_bwimc_t == '~'* || $_bwimc_t == '$'* ]] || _bwimc_check_extract_cwd "$_bwimc_dest/$_bwimc_t"
                done
            fi
            if [ "$_bwimc_x" = 1 ] && [ "$_bwimc_so" = 0 ]; then
                _bwimc_check_extract_cwd "$_bwimc_dest"
            fi
        done

    elif _bwimc_gm '^[[:space:]]*([^[:space:]]*/)?unzip[[:space:]]+'; then
        _bwimc_toks=()
        while IFS= read -r _bwimc_t; do _bwimc_toks+=("$_bwimc_t"); done < <(_bwimc_tokenize "$_bwimc_clause_sp")
        _bwimc_read_opts unzip
        if [ "$_bwimc_opnds" -gt 0 ] && [ "$_bwimc_so" = 0 ]; then
            _bwimc_check_extract_cwd "$_bwimc_dest"
            for _bwimc_t in ${_bwimc_dirs[@]+"${_bwimc_dirs[@]}"}; do
                _bwimc_check_extract_cwd "$_bwimc_t"
            done
        fi

    elif _bwimc_gm '^[[:space:]]*([^[:space:]]*/)?tee(\.exe)?[[:space:]]+'; then
        _bwimc_toks=()
        while IFS= read -r _bwimc_t; do _bwimc_toks+=("$_bwimc_t"); done < <(_bwimc_tokenize "$_bwimc_clause_sp")
        _bwimc_dd=0
        _bwimc_i=1
        while [ "$_bwimc_i" -lt "${#_bwimc_toks[@]}" ]; do
            _bwimc_t="${_bwimc_toks[$_bwimc_i]}"
            if _bwimc_redirect_op_of "$_bwimc_t"; then
                _bwimc_i=$(_bwimc_skip_redirect_at "$_bwimc_i")
                continue
            fi
            if [ "$_bwimc_dd" = 0 ] && [ "$_bwimc_t" = "--" ]; then
                _bwimc_dd=1
            elif [ "$_bwimc_dd" = 1 ]; then
                _bwimc_cd_guard "$_bwimc_t"; _bwimc_check_target "$_bwimc_t" "$_bwimc_ecwd"
            else
                case "$_bwimc_t" in
                    -*) : ;;
                    *) _bwimc_cd_guard "$_bwimc_t"; _bwimc_check_target "$_bwimc_t" "$_bwimc_ecwd" ;;
                esac
            fi
            _bwimc_i=$((_bwimc_i+1))
        done

    elif _bwimc_gm '^[[:space:]]*ln(\.exe)?[[:space:]]+'; then
        _bwimc_toks=()
        while IFS= read -r _bwimc_t; do _bwimc_toks+=("$_bwimc_t"); done < <(_bwimc_tokenize "$_bwimc_clause_sp")
        _bwimc_ops=()
        _bwimc_tdir_raw=""
        _bwimc_ln_nodrf=0
        _bwimc_dd=0
        _bwimc_ntoks=${#_bwimc_toks[@]}
        _bwimc_i=1
        while [ "$_bwimc_i" -lt "$_bwimc_ntoks" ]; do
            _bwimc_t="${_bwimc_toks[$_bwimc_i]}"
            if _bwimc_redirect_op_of "$_bwimc_t"; then
                _bwimc_i=$(_bwimc_skip_redirect_at "$_bwimc_i")
                continue
            fi
            if [ "$_bwimc_dd" = 1 ]; then
                _bwimc_ops+=("$_bwimc_t")
                _bwimc_i=$((_bwimc_i+1))
                continue
            fi
            if [ "$_bwimc_t" = "--" ]; then
                _bwimc_dd=1
                _bwimc_i=$((_bwimc_i+1))
                continue
            fi
            case "$_bwimc_t" in
                -*)
                    _bwimc_opt_scan "$_bwimc_t"
                    [ -n "$_BWIMC_OPT_TDIR" ] && _bwimc_tdir_raw="$_BWIMC_OPT_TDIR"
                    if [ "$_BWIMC_OPT_BIGT" = 1 ] || [ "$_BWIMC_OPT_SMALLN" = 1 ]; then
                        _bwimc_ln_nodrf=1
                    fi
                    if [ "$_BWIMC_OPT_TWANT" = 1 ]; then
                        _bwimc_i=$(_bwimc_next_optval_idx "$_bwimc_i")
                        [ "$_bwimc_i" -lt "$_bwimc_ntoks" ] && _bwimc_tdir_raw="${_bwimc_toks[$_bwimc_i]}"
                    fi
                    ;;
                *) _bwimc_ops+=("$_bwimc_t") ;;
            esac
            _bwimc_i=$((_bwimc_i+1))
        done
        _bwimc_n=${#_bwimc_ops[@]}
        _bwimc_dest_raw=""
        _bwimc_ln_isdir=0
        _bwimc_nsrc=0
        if [ -n "$_bwimc_tdir_raw" ]; then
            _bwimc_dest_raw="$_bwimc_tdir_raw"
            _bwimc_ln_isdir=1
            _bwimc_nsrc=$_bwimc_n
        elif [ "$_bwimc_n" -ge 2 ]; then
            _bwimc_dest_raw="${_bwimc_ops[$((_bwimc_n-1))]}"
            _bwimc_nsrc=$((_bwimc_n-1))
        fi
        if [ -n "$_bwimc_dest_raw" ]; then
            _bwimc_ln_isdir0=$_bwimc_ln_isdir
            _bwimc_dpass=0
            for _bwimc_dbase in "$_bwimc_ecwd" "$_bwimc_cwd"; do
                _bwimc_dpass=$((_bwimc_dpass+1))
                if [ "$_bwimc_dpass" = 2 ] && [ "$_bwimc_cwd" = "$_bwimc_ecwd" ]; then break; fi
                _bwimc_ln_isdir=$_bwimc_ln_isdir0
                _bwimc_dest_abs=$(_bwimc_resolve_abs "$_bwimc_dest_raw" "$_bwimc_dbase") || _bwimc_dest_abs=""
                if [ -z "$_bwimc_dest_abs" ]; then
                    _bwimc_cd_guard "$_bwimc_dest_raw"
                    _bwimc_check_glob_operand "$_bwimc_dest_raw" "$_bwimc_dbase"
                else
                    if [ "$_bwimc_ln_nodrf" = 1 ] && [ -z "$_bwimc_tdir_raw" ]; then
                        _bwimc_ln_isdir=0
                    elif [ -d "$_bwimc_dest_abs" ]; then
                        _bwimc_ln_isdir=1
                    fi
                    if [ "$_bwimc_ln_isdir" = 1 ]; then
                        _bwimc_cd_guard "$_bwimc_dest_raw" follow
                        _bwimc_check_abs "$_bwimc_dest_abs" "$_bwimc_dest_raw" follow
                        _bwimc_j=0
                        while [ "$_bwimc_j" -lt "$_bwimc_nsrc" ]; do
                            _bwimc_src_abs=$(_bwimc_resolve_abs "${_bwimc_ops[$_bwimc_j]}" "$_bwimc_ecwd") || _bwimc_src_abs=""
                            if [ -n "$_bwimc_src_abs" ]; then
                                _bwimc_base="${_bwimc_src_abs##*/}"
                                _bwimc_check_abs "${_bwimc_dest_abs%/}/$_bwimc_base" "$_bwimc_dest_raw" entry
                            fi
                            _bwimc_j=$((_bwimc_j+1))
                        done
                    else
                        _bwimc_cd_guard "$_bwimc_dest_raw" "$(_bwimc_mode_for_operand "$_bwimc_dest_raw" entry)"
                        _bwimc_check_abs "$_bwimc_dest_abs" "$_bwimc_dest_raw" \
                            "$(_bwimc_mode_for_operand "$_bwimc_dest_raw" entry)"
                    fi
                fi
            done
        fi

    elif _bwimc_gm '^[[:space:]]*git(\.exe)?([[:space:]]+-[^[:space:]]+([[:space:]]+[^[:space:]]+)?)*[[:space:]]+commit([[:space:]]|$)'; then
        _bwimc_git_commit_target "$_bwimc_clause_sp" "$_bwimc_ecwd"
        if [ "$_BWIMC_GIT_TARGET_UNRESOLVED" = 1 ]; then
            _bwimc_deny "unresolved-git-target" "$_bwimc_clause_sp" "$_BWIMC_GIT_TARGET_DIR" ""
        fi
        if [ "$_bwimc_sourced" = 1 ]; then
            _bwimc_cwd_check_sourced "$_BWIMC_GIT_TARGET_DIR"
        else
            _bwimc_cwd_check_direct "$_BWIMC_GIT_TARGET_DIR"
        fi

    elif [ "$_bwimc_sourced" = 1 ] && _bwimc_gm '^[[:space:]]*(set-content|out-file|add-content)([[:space:]]|$)'; then
        _bwimc_cwd_check_sourced "$_bwimc_ecwd"
        _bwimc_cwd_check_sourced "$_bwimc_cwd"
    fi
    _bwimc_wq="${_bwimc_wrap_lc//[\$\'\"\\]/}"
    if [ "$_bwimc_interp_seen" = 0 ] && { [[ "$_bwimc_wq" =~ $_BWIMC_WRAP_RE ]] || [[ "$_bwimc_wq" =~ $_BWIMC_ENV_SPLIT_RE ]] || [[ "$_bwimc_wrap_lc" == *"\$'"* ]]; }; then
        _bwimc_check_interp_body "$_bwimc_wrap_sp" wrap
    fi
done < <([ "$_bwimc_engine" = ast ] || _bwimc_verb_clauses "$_bwimc_hb")
_bwimc_chroot=""
done

if [ "$_bwimc_sourced" = 1 ]; then
    return 0
else
    exit 0
fi
