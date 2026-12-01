#!/usr/bin/env bash
# PreToolUse hook for Bash/PowerShell.
#
# `git stash` is a CROSS-WORKTREE hazard. Every worktree of this
# checkout (~50 of them) shares ONE `refs/stash`, so a stash created in one
# session is popped/dropped by another. Measured twice in a single worker
# (2026-08-12): a `git stash drop` from one worker
# destroyed a different session's entry, hand-recovered only because it had been
# tagged (`recovered-leg15-graphify-stash`).
#
# Guards the MUTATIONS, not the reads. REFUSED: a bare `git stash` (which git
# treats as `push`, including its option/pathspec forms) and the verbs `push`,
# `save`, `pop`, `drop`, `clear`, `branch`, `store`. ALLOWED: `list`, `show`,
# `apply` (apply leaves the entry in place for its owner), `create` (prints a
# dangling commit, writes no ref) and the VERB-LESS help forms (`git stash -h`,
# `git stash --help`). `git stash push --help` is refused WITH its verb: the
# rule keys on the verb, and a false deny on a help page is the safe direction
# (codex-3 r5).
#
# NOT a hermes/parity_guard floor rule: `parity_guard.py` ports the
# catastrophic/shared-machine terminal shapes, and this is fleet policy about
# ONE checkout's shared ref namespace, not a machine-destroying command.
#
# Hook input arrives on stdin as JSON. Exit codes:
#   0 - allow
#   2 - block; stderr is shown to the model/user
#
# Bypass: set GIT_STASH_OK=1 in the shell that launched the agent. Session-
# sticky; restart without it to re-enable the guard.
set -euo pipefail

# Security hook: any unexpected top-level failure must deny, not fail open as a
# plain rc=1 hook error.
# shellcheck disable=SC2154 # rc is assigned inside the trap string.
trap 'rc=$?; if [ "$rc" != 0 ] && [ "$rc" != 2 ]; then exit 2; fi' EXIT

if [ "${GIT_STASH_OK:-0}" = "1" ]; then
    exit 0
fi

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-git-stash.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

if ! command -v jq >/dev/null 2>&1; then
    echo "block-git-stash: jq not on PATH - refusing to evaluate; install jq" >&2
    exit 2
fi

# Bash builtin `read` instead of `$(cat)` drops one spawn per
# call; the three separate `printf | jq` pipelines below (validate + extract
# tool_name + extract command) collapse into ONE jq call via `<<<` (no printf
# fork). The filter reproduces the old two-step semantics (see
# block-destructive-commands.sh's identical shape, for the
# null/false/malformed-vs-truthy-non-object case analysis this mirrors):
# top-level null/false or unparsable JSON -> jq exits non-zero -> fail-closed;
# anything else -> field access wrapped in `try/catch empty` so a non-object
# top-level value yields empty tool/cmd exactly like the old per-field
# `|| true` fallbacks did. Strip a stray CR off $tool defensively (same
# shape as require-quiet-run.sh).
input=""
IFS= read -r -d '' input 2>/dev/null || true
# Empty/whitespace-only stdin must fail CLOSED,
# same as the old `printf | jq -e .` did on it. `read -d ''` on EOF leaves
# $input empty with no error to catch, and `jq <<<""` emits zero values
# with zero errors, so the `if ! result=$(...)` guard below never fires ->
# silent fail-OPEN on a security fence. Catch it here, before jq ever runs.
case "$input" in
    *[![:space:]]*) ;;
    *) echo "block-git-stash: empty/blank stdin - failing closed" >&2; exit 2 ;;
esac
# RETASK R2123A (independent review): a NON-STRING but present
# `command`/`cmd` (e.g. `"command":["git stash drop"]`) made jq's `+` a
# type error, swallowed by `catch empty`, silently blanking tool AND cmd
# and falling through to ALLOW. A `|tostring` fix was tried first but
# rejected: it renders arrays/objects COMPACT, while old's `jq -r` rendered
# them pretty-printed multi-line, and THOSE embedded newlines (folded to
# `;` by cmd_lc below) accidentally created a command-position separator
# that let the match still fire on old -- `tostring` doesn't reproduce
# that fluke (verified: stayed allowed). See block-destructive-commands.sh
# for the full analysis; same fix here: explicitly error (fail closed,
# MORE conservative than old's incidental behavior) when `command`/`cmd`
# is present with a non-string, non-null type -- a shape no real harness
# payload produces.
if ! result=$(jq -r 'if (. == null or . == false) then error("bad-shape") else ((try (.tool_input | if has("command") and .command != null then .command else .cmd end) catch null) as $c | if ($c != null and ($c|type) != "string") then error("non-string-command") else (((try (.tool_name) catch null) // "" | tostring) + "\n" + ($c // "")) end) end' <<<"$input" 2>/dev/null); then
    echo "block-git-stash: malformed/truncated JSON on stdin - failing closed" >&2
    exit 2
fi
tool="${result%%$'\n'*}"
tool="${tool%$'\r'}"
cmd="${result#*$'\n'}"
case "$tool" in
    Bash|PowerShell|"") ;;
    *) exit 0 ;;
esac

[ -z "$cmd" ] && exit 0

# Lower-case (git subcommands are case-sensitive, but the surrounding grammar is
# matched lower-cased for parity with the sibling guards) and fold newlines to
# ';' so the line-oriented anchors below see one line. One `tr`
# call (a single SET1/SET2 mapping covers both the case fold and the
# newline/CR fold) instead of two chained `tr` invocations. `printf`, not
# `<<<`, feeds it: several patterns below anchor on `$` and a herestring's
# synthetic trailing newline would fold to an unexpected trailing ';'.
cmd_lc=$(printf '%s' "$cmd" | LC_ALL=C tr '[:upper:]\n\r' '[:lower:];;')
# The same text with line continuations, quotes and backslashes dropped: the
# shell joins sta''sh, s\tash and sta\<newline>sh back into one word, so the
# prefilter and the regex fallback read this spelling as well.
cmd_nq=$(printf '%s' "${cmd//\\$'\n'/}" | LC_ALL=C tr '[:upper:]\n\r' '[:lower:];;' | LC_ALL=C tr -d "'\"\\\\")

# In-process ERE match, zero spawns per call -- see block-destructive-commands.sh
# for why this is `[[ =~ ]]` and not `grep -Eq`. The pattern MUST
# stay unquoted on the right of `=~`.
contains() {
    local re="$1"
    [[ $cmd_lc =~ $re ]]
}

# FALLBACK reader (PowerShell, or text shfmt cannot parse); a Bash command that
# parses is read by the command-position model below, which has none of the
# residuals listed here. COMMAND-POSITION grammar, copied verbatim from
# block-destructive-commands.sh (shared shape). It is what keeps `grep -rn "git stash drop" src/`
# and a `# git stash` comment ALLOWED: `git` only counts when it is the invoked
# program, i.e. at the start of the command or right after a separator, behind
# an optional bounded prefix of env assignments / launcher wrappers / an
# executable path. The documented residuals are the same ones the sibling
# carries, in BOTH directions and for the same reason -- this is not a shell
# parser: a quoted-payload wrapper (`bash -c "git stash drop"`) is a MISS, and a
# separator inside quoted DATA (`printf 'x; git stash drop'`) reads as a command
# boundary and is a false DENY. The false deny is the safe direction and costs
# one `GIT_STASH_OK=1` at worst. The wrapper set is likewise BOUNDED, not
# exhaustive: `command`/`exec`/`nohup`/`time git stash drop` are misses here
# exactly as `command rm -rf /` is a miss in the sibling — widening this copy
# alone would fork a grammar whose whole value is being identical. Closing any
# of these properly needs a shared tokenizer, not a wider regex.
# The path run stops at `(`, itself a CMDPOS anchor, so a `((((...`
# run is not rescanned from every anchor (quadratic; a timed-out hook does not
# deny). `/tmp/a(b)/git` still matches, from the anchor at its `(`.
EXEPFX='["'\'']?([a-z]:)?([^[:space:]|;&(`"'\'']*[/\\])?'
ASSIGN='[[:alnum:]_]+=('\''[^'\'']*'\''|"[^"]*"|[^[:space:]|;&]*)'
CMDPOS='(^|[|;&(`])[[:space:]]*(('"$ASSIGN"'|'"$EXEPFX"'(sudo([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*|env([[:space:]]+(-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?|'"$ASSIGN"'))*|cmd(\.exe)?([[:space:]]+/[[:alnum:]]+(:[[:alnum:]]+)?)*[[:space:]]+/c|(powershell|pwsh)(\.exe)?([[:space:]]+-[^[:space:]]+)*[[:space:]]+-c[[:alnum:]]*))[[:space:]]+)*'"$EXEPFX"

# git's own GLOBAL options sit between the program and the subcommand, and both
# `git -C <worktree> stash drop` and `git --git-dir=<d> stash pop` reach the very
# same shared ref -- so the prefix must be stepped over, not treated as a
# mismatch. A run of dash-tokens, each optionally consuming ONE following
# non-dash value (`-C <path>`, `-c <k=v>`, `--git-dir <d>`); the `=` spellings
# need no value token. Generic, no per-option table: it over-consumes at worst
# one benign token, which cannot turn a stash mutation into an allow because the
# verb allow-list below is applied to whatever token lands after `stash`.
#
# GITOPTVAL (codex-2 r4): the value may be QUOTED and then contains spaces --
# `git -c 'foo.bar=a b' stash drop` is a real, executable mutation, and an
# unquoted-only value token stopped at the space, dropped `stash` out of
# position and let it through. Same quoted/unquoted alternation ASSIGN above
# already uses for env assignments; the unquoted branch still refuses a leading
# `-` so it cannot swallow the NEXT option.
#
# SEP, not a bare `[[:space:]]+`, between every token of this rule:
# a backslash LINE CONTINUATION is whitespace to the shell,
# and the newline fold above leaves it as a literal `\` in front of the folded
# `;` -- so `git \<newline>stash drop` arrives here as `git \;stash drop` and a
# plain-whitespace separator would miss a real, executable mutation. `;+`
# because on Windows jq's text-mode stdout turns one decoded `\n` into `\r\n`,
# which folds to TWO semicolons. The `\` prefix is required, so a genuine
# `git ; stash` (two separate commands) still does not match.
SEP='([[:space:]]|\\[[:space:]]*;+)+[[:space:]]*'
GITOPTVAL='('\''[^'\'']*'\''|"[^"]*"|[^-[:space:]][^[:space:]]*)'
GITOPTS='('"${SEP}"'-[^[:space:]]+('"${SEP}${GITOPTVAL}"')?)*'
GITSTASH="${CMDPOS}"'git(\.exe)?'"${GITOPTS}${SEP}"'stash'

# `refs/stash` is an ordinary ref, so it is also reachable through
# the low-level plumbing verbs, entirely bypassing the `stash` keyword grammar
# above -- `git update-ref -d refs/stash` drops it (equivalent to `stash
# clear`/`drop`) and `git update-ref refs/stash <sha>` overwrites it
# (equivalent to `stash push`/`store`), same shared-ref hazard either way.
# `git symbolic-ref -d refs/stash` is the same shape for the rarer case of a
# symbolic (rather than direct) ref at that path. Matched the same way as
# GITSTASH (verb at command position, options stepped over), then require
# `refs/stash` to appear later in the SAME clause -- bounded by `[^|;&`]*` so
# it cannot reach across a command separator into unrelated text (a stray
# match there is a false DENY, the guard's documented safe direction).
GITREFVERB="${CMDPOS}"'git(\.exe)?'"${GITOPTS}${SEP}"'(update-ref|symbolic-ref)'
# The literals are matched as typed. Quoting evasions (backslash,
# quote concatenation, ANSI-C, brace, variable indirection) are not chased.
REFSTASH_LIT='refs/stash'
REFSTASH_IN_CLAUSE='[^|;&`]*'"${REFSTASH_LIT}"'([^[:alnum:]_./-]|$)'
# `git update-ref --stdin` reads its ref
# commands (`delete refs/stash`, `update refs/stash <sha> ...`) from STDIN
# DATA, not from this argv string, so `printf 'delete refs/stash\n' | git
# update-ref --stdin` puts `refs/stash` on the far side of the `|` --
# outside REFSTASH_IN_CLAUSE's same-clause window -- and the rule above
# never sees it. The batch target is opaque to a command-string regex by
# design, so refuse `--stdin` unconditionally rather than try to peek into
# piped data: false-denying an update-ref --stdin batch that never touched
# refs/stash is the guard's documented safe direction, and nothing in this
# repo uses that flag (verified: no other caller).
STDIN_LIT='--stdin'
GITUPDATEREF_STDIN="${CMDPOS}"'git(\.exe)?'"${GITOPTS}${SEP}"'update-ref[^|;&`]*'"${STDIN_LIT}"'([^[:alnum:]_-]|$)'

# The mutations, matched POSITIVELY in one pass. A two-step
# "matches stash AND NOT matches an allowed verb" would be wrong on a compound
# command: `git stash list; git stash drop` satisfies the allow-check on its
# FIRST clause and would let the drop through. Every alternative below is
# anchored to the text immediately after this occurrence of `stash`, so each
# clause is judged on its own verb.
#
#   1. a named ref-mutating verb. `store` is in the list because it WRITES
#      refs/stash; `create` is deliberately NOT -- it only prints a dangling
#      commit sha and touches no ref, so it stays allowed alongside the reads.
#   2. no verb at all -- which git treats as `git stash push`. "No verb" means
#      end of command, a command separator, a subshell close, a comment, or a
#      REDIRECTION (codex-1 r2: `git stash >/tmp/out`, `git stash 2>&1` and
#      `git stash # note` are all bare stashes, and recognizing only `|;&`
#      let them through). This one canNOT use SEP: a folded continuation is
#      `\;` or (Windows CRLF) `\;;`, and SEP's `;+` would backtrack to leave a
#      trailing `;` that reads as the separator, denying the READ
#      `git stash \<newline>list`. So the continuation form is spelled out with
#      an anchored `$` after `;+`, which forces the whole run to be consumed.
#   3. no verb, only options/pathspec (`git stash -u`, `git stash -m "wip"`,
#      `git stash -- path`): also `push`. The first-letter class excludes `h`,
#      so `git stash -h` / `git stash --help` stay allowed as documentation.
legacy_denied() {
    contains "${GITSTASH}${SEP}"'(push|save|pop|drop|clear|branch|store)([^[:alnum:]_-]|$)' \
        || contains "${GITSTASH}"'[[:space:]]*(($|[|;&#)]|[0-9]*[<>])|\\[[:space:]]*;+[[:space:]]*$)' \
        || contains "${GITSTASH}${SEP}"'(--?[a-gi-z]|--([[:space:]]|$))' \
        || contains "${GITREFVERB}${REFSTASH_IN_CLAUSE}" \
        || contains "${GITUPDATEREF_STDIN}"
}

deny_stash() {
    cat >&2 <<'DENY'
block-git-stash: git stash MUTATION refused.

Every worktree of this checkout shares ONE refs/stash, so `push`/`pop`/`drop`/
`clear`/`branch` (and a bare `git stash`) act on entries other live sessions
own -- so does a low-level `update-ref`/`symbolic-ref` against `refs/stash`
directly. This has already destroyed another session's stash twice.

Use one of the sanctioned alternatives instead:
  * a checkpoint snapshot under refs/checkpoints/<slug> (checkpointWorktree --
    already wired into both spawners), which is per-worktree and never shared;
  * just commit on your branch -- a WIP commit is cheap and recoverable;
  * if you need a stash-SHAPED snapshot, take the race-free one:
        git tag wip-<slug> "$(git stash create)"
    `create` writes NO ref, so there is never an entry for another session to
    drop or clear; the tag is the durable handle and
    `git stash apply wip-<slug>` restores it. Both commands are ALLOWED here --
    no escape hatch needed. (`push` then `tag` is NOT equivalent: another
    session can drop the entry between the two.)

Reads stay allowed: `git stash list`, `git stash show`, `git stash apply`.
Bypass (deliberate, session-sticky): launch with GIT_STASH_OK=1.
DENY
    exit 2
}

# The verdict over bash_ast_positions output: deny when some position runs a git
# whose subcommand is a stash mutation, or an update-ref / symbolic-ref that
# names refs/stash. The subcommand is reachable the way the regex above reads it
# (global dash-options, each with one optional value word), and a verb the model
# cannot read (an expansion) is a deny. A git whose words include an expansion
# leaves the verdict "legacy": the model cannot tell an option from a value there.
# swallow-ok: read -d '' on a literal heredoc always returns 1 at EOF
IFS= read -r -d '' GS_JQ <<'GS_JQ_EOF' || true
def lcs: (. // "") | ascii_downcase;
def base: lcs | sub("^.*[/\\\\]"; "") | sub("\\.exe$"; "");
def isgit: .t == "lit" and (.v | base) == "git";
def interp: ((.prog // "") | base) | test("^(bash|sh|zsh|dash|ksh|rbash|mksh|ash|fish|csh|tcsh|busybox|python[0-9.]*|pypy[0-9]*|perl[0-9.]*|ruby[0-9.]*|node|nodejs|deno|bun|awk|gawk|mawk|nawk|php[0-9.]*|lua[0-9.]*|tclsh[0-9.]*|osascript)$");
def unread: (.opaque != null) or (interp and (.body == null));
def isopt: .t == "lit" and (.v | startswith("-"));
def reach($w):
  reduce range(0; $w | length) as $i ([true];
    if (.[$i] // false) and ($w[$i] | isopt)
    then (.[$i + 1] = true)
      | if ($w[$i + 1] != null) and (($w[$i + 1] | isopt) | not) then .[$i + 2] = true else . end
    else . end);
def split_words:
  [.[] | if .t == "lit" then (.v | split(" ") | map(select(length > 0) | {t: "lit", v: ., raw: .})) else [.] end] | add // [];
def gitwords:
  .argv as $a0
  | (if (.prog | IN("cmd", "cmd.exe", "powershell", "pwsh", "powershell.exe", "pwsh.exe")) then ($a0 | split_words) else $a0 end) as $a
  | if (.prog | base) == "git" then $a[1:]
    elif (.opaque != null) or (.prog | IN("cmd", "cmd.exe", "powershell", "pwsh", "powershell.exe", "pwsh.exe")) then
      ([range(0; $a | length) | select($a[.] | isgit)] | first) as $g
      | if $g == null then empty else $a[$g + 1:] end
    else empty end;
def bad($w):
  reach($w) as $r
  | any(range(0; $w | length);
      ($r[.] // false) and ($w[.].t == "lit") and
      (($w[.].v | lcs) as $sub
       | if $sub == "stash" then
           ($w[. + 1]) as $n
           | $n == null or $n.t != "lit"
             or ($n.v | lcs | test("^(push|save|pop|drop|clear|branch|store)($|[^a-z0-9_-])"))
             or ($n.v | lcs | test("^--?[a-gi-z]|^--$"))
         elif $sub == "update-ref" or $sub == "symbolic-ref" then
           any($w[. + 1:][];
             (.t == "lit" and (.v | lcs | test("refs/stash($|[^a-z0-9_./-])")))
             or (.t != "lit" and (.raw | lcs | contains("refs/stash")))
             or ($sub == "update-ref" and .t == "lit" and (.v | lcs | test("^--stdin($|[^a-z0-9_-])"))))
         else false end));
def dynargs: [gitwords | any(.[]; .t != "lit")] | any;
def viaenv: (.via // []) | any(. == "env");
if any(.[]; gitwords as $w | bad($w)) then "deny"
elif any(.[]; unread or dynargs or viaenv) then "legacy"
else "allow" end
GS_JQ_EOF

# A command that names none of the guarded words cannot be a stash mutation, so
# it never pays for shfmt (and a station without shfmt only loses the commands
# that name them).
case "$cmd_nq" in
    *stash* | *update-ref* | *symbolic-ref*) ;;
    *) exit 0 ;;
esac

# The command-position model (scripts/lib/bash-ast.sh) reads where each command
# runs: a heredoc body or a quoted string is data, and command / exec / nohup /
# time / timeout / sudo / xargs / find -exec / bash -c / eval reach the git they
# run. Not for PowerShell, which shfmt cannot read, and not when shfmt cannot
# parse the text: the regex above stays the reader for both.
if [ "$tool" != PowerShell ]; then
    lib=${BASH_SOURCE[0]%/*}/../lib/bash-ast.sh
    # shellcheck source=../lib/bash-ast.sh
    if ! { [ -r "$lib" ] && . "$lib"; } 2>/dev/null; then
        echo "block-git-stash: cannot load $lib - refusing to evaluate" >&2
        exit 2
    fi
    ast_rc=0
    pos=$(bash_ast_positions "$cmd" 2>/dev/null) || ast_rc=$? # swallow-ok: the rc is read next
    case "$ast_rc" in
        0)
            # A position the model cannot read (a shell reading stdin, an eval or
            # source of an expansion, a runner such as ssh) leaves the verdict
            # "legacy", and so does a jq failure or an empty verdict: the regex
            # below reads the text, so the model only ever adds denials.
            # swallow-ok: a jq failure falls through to the legacy regex verdict, never weaker
            if verdict=$(printf '%s' "$pos" | jq -r "$GS_JQ" 2>/dev/null); then
                [ "$verdict" = deny ] && deny_stash
                [ "$verdict" = allow ] && exit 0
            fi
            ;;
        2)
            echo "block-git-stash: shfmt not on PATH, so this command that names a git stash verb cannot be read; refusing. Install shfmt (a station install goes to a test VM first) or bypass with GIT_STASH_OK=1." >&2
            exit 2
            ;;
        5)
            echo "block-git-stash: the command model timed out, so this command that names a git stash verb cannot be read; refusing. Split the command, or bypass with GIT_STASH_OK=1." >&2
            exit 2
            ;;
    esac
fi

legacy_denied && deny_stash
cmd_lc=$cmd_nq
legacy_denied && deny_stash
exit 0
