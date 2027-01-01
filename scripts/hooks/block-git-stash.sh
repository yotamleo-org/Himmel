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
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -euo pipefail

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

input=""
IFS= read -r -d '' input 2>/dev/null || true
case "$input" in
    *[![:space:]]*) ;;
    *) echo "block-git-stash: empty/blank stdin - failing closed" >&2; exit 2 ;;
esac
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
has_special_blank() {
    local LC_ALL=C
    case "$1" in
        *[$'\v\f']* | *$'\xc2'[$'\x85\xa0']* | *$'\xe1\x9a\x80'* | *$'\xe2\x80'[$'\x80'-$'\x8a\xa8\xa9\xaf']* | *$'\xe2\x81\x9f'* | *$'\xe3\x80\x80'*) return 0 ;;
    esac
    return 1
}
if has_special_blank "$cmd"; then
    case "${BASH_SOURCE[0]}" in */*) _gu_lib=${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh ;; *) _gu_lib=lib/guard-unwrap.sh ;; esac
    # shellcheck source=lib/guard-unwrap.sh
    if ! { [ -r "$_gu_lib" ] && . "$_gu_lib"; } 2>/dev/null; then echo "block-git-stash: cannot load $_gu_lib - failing closed" >&2; exit 2; fi
    guard_plain_blanks "${BASH_SOURCE[0]}" "$tool" "$cmd" || exit 2
fi

if [[ ( $tool == Bash || -z $tool ) && $cmd == *rtk* ]]; then
    # shellcheck source=lib/guard-unwrap.sh
    . "${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh" 2>/dev/null || { echo "block-git-stash: cannot load lib/guard-unwrap.sh - refusing to evaluate" >&2; exit 2; }
    guard_drop_rtk "$cmd"; cmd=$GU_NO_RTK
fi

cmd_lc=$(printf '%s' "$cmd" | LC_ALL=C tr '[:upper:]\n\r' '[:lower:];;')
cmd_nq=$(printf '%s' "${cmd//\\$'\n'/}" | LC_ALL=C tr '[:upper:]\n\r' '[:lower:];;' | LC_ALL=C tr -d "'\"\\\\")

contains() {
    local re="$1"
    [[ $cmd_lc =~ $re ]]
}

EXEPFX='["'\'']?([a-z]:)?([^[:space:]|;&(`"'\'']*[/\\])?'
ASSIGN='[[:alnum:]_]+=('\''[^'\'']*'\''|"[^"]*"|[^[:space:]|;&]*)'
CMDPOS='(^|[|;&(`])[[:space:]]*(('"$ASSIGN"'|'"$EXEPFX"'(sudo([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*|env([[:space:]]+(-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?|'"$ASSIGN"'))*|cmd(\.exe)?([[:space:]]+/[[:alnum:]]+(:[[:alnum:]]+)?)*[[:space:]]+/c|(powershell|pwsh)(\.exe)?([[:space:]]+-[^[:space:]]+)*[[:space:]]+-c[[:alnum:]]*))[[:space:]]+)*'"$EXEPFX"

SEP='([[:space:]]|\\[[:space:]]*;+)+[[:space:]]*'
GITOPTVAL='('\''[^'\'']*'\''|"[^"]*"|[^-[:space:]][^[:space:]]*)'
GITOPTS='('"${SEP}"'-[^[:space:]]+('"${SEP}${GITOPTVAL}"')?)*'
GITSTASH="${CMDPOS}"'git(\.exe)?'"${GITOPTS}${SEP}"'stash'

GITREFVERB="${CMDPOS}"'git(\.exe)?'"${GITOPTS}${SEP}"'(update-ref|symbolic-ref)'
REFSTASH_LIT='refs/stash'
REFSTASH_IN_CLAUSE='[^|;&`]*'"${REFSTASH_LIT}"'([^[:alnum:]_./-]|$)'
STDIN_LIT='--stdin'
GITUPDATEREF_STDIN="${CMDPOS}"'git(\.exe)?'"${GITOPTS}${SEP}"'update-ref[^|;&`]*'"${STDIN_LIT}"'([^[:alnum:]_-]|$)'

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

case "$cmd_nq" in
    *stash* | *update-ref* | *symbolic-ref*) ;;
    *) exit 0 ;;
esac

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
