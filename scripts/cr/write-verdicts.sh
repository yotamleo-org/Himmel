#!/usr/bin/env bash
# scripts/cr/write-verdicts.sh — classifier-sanctioned writer for the
# /pr-check runbook's branch-scoped verdict scratch files.
#
# WHY: the runbook's structural-persistence contract
# has the orchestrating session persist adjudication VERDICT lines to
# <git-common-dir>/cr-prior-blocking/<branch> (step 3.2 phase A) and
# <git-common-dir>/cr-aggregate-verdicts/<branch> (step 4), so step 4's
# exclusion rule and orphan-check DERIVE their blocking
# counts from a file instead of trusting the session's own prose. In
# auto-mode the classifier denies the inline `cat > ... <<EOF` heredoc write
# shape those fences used, so the structural signal silently degraded to
# fail-open (nothing written, both fences read "0 blockers"). This helper is
# the sanctioned single-purpose write path for that contract — the same role
# scripts/cr/ledger-append.sh plays for the CR critic ledger.
#
# Usage:
#   bash scripts/cr/write-verdicts.sh <prior-blocking|aggregate|sweep> [--branch <branch>] [--from-file <path>]
#   bash scripts/cr/write-verdicts.sh batch [--branch <branch>] [--from-file <path>] [--check]
#     The input is the same lines under @prior-blocking, @aggregate and @sweep
#     header lines. Each section is written as its single call writes it, in
#     file order, after every section passed the check; --check validates
#     without writing.
#   Verdict lines come from STDIN by default, or from --from-file <path> when
#   given (the guard's regex-matched inline heredoc/`<`
#   redirect shapes were cut after repeated real bypasses — see
#   scripts/hooks/guard-pr-check-literal.sh's header. --from-file replaces
#   them: the caller writes the verdict lines to a file with a real editing
#   tool first, then runs ONE simple literal command naming it. The guard
#   accepts the path only as a single literal token with no shell
#   metacharacters; this script separately refuses a symlinked, missing,
#   unreadable or empty --from-file path (fails closed) before reading it —
#   the same "sanctioned arbitrary-file-READ primitive" concern raised
#   against an unrestricted `--file` is narrowed by the
#   guard-side literal-path restriction plus the exact-grammar check below,
#   which refuses the whole write on the first line that is not a valid
#   verdict, same as the STDIN path always has.
#   --branch defaults to `git branch --show-current`.
#
# Every non-blank input line must match EXACTLY ONE of:
#   VERDICT [<id>] = agreed|disproved|conflict|unaddressed
#   VERDICT [<id>] = deferred -> <TICKET>
# (id: non-empty, no ']'; TICKET: the same shape ledger-append.sh's
# valid_ticket() requires, e.g. ABC-1294 — a bare `deferred`
# with no ticket is untracked and indistinguishable from a free pass around
# conservation, so it is REJECTED like any other malformed line, not silently
# accepted as a 5th bare verdict). ANY other non-blank line refuses the WHOLE
# write (rc=2) — nothing is written, so a malformed line can never land a
# partial/corrupt file the runbook's awk parsers then misread. The refusal
# reports only the LINE NUMBER and the expected grammar, NEVER the offending
# line's content (echoing it back would disclose
# whatever the caller piped in — secrets included — to this script's stderr).
# Zero verdict lines is a VALID input (the runbook's own fail-open
# "no candidates" state) and writes an empty file, rc=0.
#
# A bare `disproved` line carries no evidence, and that is by
# design - these scratch files feed orphan-check.sh's counts and never reach the
# CR ledger. The evidentiary bar for `disproved` is enforced where the verdict
# enters the ledger, in scripts/cr/ledger-append.sh, so this grammar stays
# unchanged: a shell/platform MEASUREMENT must name the binary and version on
# every path (`amend`, `finding`, `finding --batch-file`); the stricter CLAIM
# check (a finding whose text names a shell needs evidence naming it) runs on
# `amend` only, the one path /pr-check step 4.5 writes a generic reason through.
#
# TRUNCATE-then-write only, matching the heredocs it replaces (both runbook
# fences REPLACE the file's contents every run) — no append mode; YAGNI, the
# runbook never needs one.
#
# `sweep` mode records the CLASS SWEEP of an agreed finding, to
# <git-common-dir>/cr-class-sweeps/<branch>. It APPENDS, unlike the two
# verdict modes: step 0 truncates those every run, and the round that clears
# the marker is never the round that agreed the finding, so a truncated record
# would be gone by the time clear-review-marker.sh gate 4d reads it. Every
# non-blank line must match EXACTLY ONE of:
#   SWEEP [<id>@<head>] class=<text> :: sites=<site>, <site>[, ...]
#   SWEEP [<id>@<head>] class=<text> :: single-site search=<command>
# (id: no ']' or '@'; head: 7-64 lowercase hex, the head the finding was
# raised at). A multi-site record names every site checked, so it needs two or
# more; a one-site claim must carry the search that backs it. Same whole-write
# refusal as the verdict modes, and a VERDICT line is refused here as a SWEEP
# line is refused there.
#
# Exit codes:
#   0  wrote the target file (verdict lines, or empty)
#   2  usage error / malformed verdict line / unresolvable or unsafe branch — NOTHING written
#   3  not inside a git repo (cannot resolve --git-common-dir)
#
# Allow rule: permission-rule prefix matching is LITERAL. The himmel lane runs
# the cwd-relative literal, which the shipped `gateAllow` rule
# `Bash(bash scripts/cr/write-verdicts.sh:*)` matches; no extra operator rule
# is needed.
set -uo pipefail
# A relative-entry copy that is not the anchor's hands off to it.
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2

mode="${1:-}"; shift || true
case "$mode" in
  prior-blocking|aggregate|sweep|batch) ;;
  *) echo "write-verdicts.sh: first arg must be prior-blocking|aggregate|sweep|batch (got '$mode')" >&2; exit 2 ;;
esac

branch=""
from_file=""
check_only=0
while [ $# -gt 0 ]; do case "$1" in
  --check) check_only=1; shift ;;
  # Check $# BEFORE consuming "$2" — a trailing
  # `--branch` with nothing after it must hit this rc=2 usage error, not a
  # `set -u` crash on "$2" NOR (the ${2:-}-only fix's own bug) a `shift 2`
  # that silently no-ops when only 1 positional arg remains, leaving "--branch"
  # as $1 forever and infinite-looping the arg parser.
  --branch)
    [ $# -ge 2 ] || { echo "write-verdicts.sh: --branch requires a value" >&2; exit 2; }
    branch="$2"; shift 2 ;;
  --from-file)
    [ $# -ge 2 ] || { echo "write-verdicts.sh: --from-file requires a path" >&2; exit 2; }
    from_file="$2"; shift 2 ;;
  *) echo "write-verdicts.sh: unknown arg $1" >&2; exit 2 ;;
esac; done

# --from-file fails closed before anything downstream
# reads it — a symlinked, missing or unreadable path is refused. A genuinely
# empty regular file is NOT refused: /pr-check's own runbook mandates an
# empty --from-file for the "3.0/3.1 produced no candidates" case (it is the
# ONLY sanctioned shape post-round-3-cut, so this is the sole way that valid
# case can ever reach the script), and the read loop below already treats
# zero lines as a no-op write — the same "no candidates" semantics the old
# STDIN path had.
if [ -n "$from_file" ]; then
  if [ -L "$from_file" ]; then
    echo "write-verdicts.sh: refusing to read through a symlink at $from_file" >&2; exit 2
  fi
  if [ ! -f "$from_file" ]; then
    echo "write-verdicts.sh: --from-file path does not exist or is not a regular file: $from_file" >&2; exit 2
  fi
  if [ ! -r "$from_file" ]; then
    echo "write-verdicts.sh: --from-file path is not readable: $from_file" >&2; exit 2
  fi
  exec < "$from_file"
fi

if [ "$mode" = batch ]; then
  case "${BASH_SOURCE[0]}" in */*) _bt_dir="${BASH_SOURCE[0]%/*}" ;; *) _bt_dir=. ;; esac
  _bt_self=$(cd "$_bt_dir" && pwd) || exit 2
  _bt_self="$_bt_self/${BASH_SOURCE[0]##*/}"
  _bt=$(mktemp -d "${TMPDIR:-/tmp}/write-verdicts-batch.XXXXXX") || { echo "write-verdicts.sh: cannot create a scratch directory" >&2; exit 2; }  # prim-ok: this script sources no prim.sh (the sweep check below makes its scratch file the same way)
  trap 'rm -rf "$_bt"' EXIT
  _bt_put() { printf '%s\n' "$1" >> "$_cur" || { echo "write-verdicts.sh: cannot stage a batch section — nothing written" >&2; exit 2; }; }
  _n=0; _cur=""; nr=0; _modes=()
  while IFS= read -r line || [ -n "$line" ]; do
    nr=$((nr + 1))
    case "$line" in
      @prior-blocking|@aggregate|@sweep)
        _n=$((_n + 1)); _modes[_n]="${line#@}"; _cur="$_bt/$_n"; : > "$_cur" || exit 2
        _k=1; while [ "$_k" -le "$nr" ]; do _bt_put ""; _k=$((_k + 1)); done
        continue ;;
      @*) echo "write-verdicts.sh: unknown section header at line $nr (want @prior-blocking, @aggregate or @sweep) — refusing the whole write" >&2; exit 2 ;;
    esac
    case "$line" in *[![:space:]]*) ;; *) [ -z "$_cur" ] || _bt_put ""; continue ;; esac
    [ -n "$_cur" ] || { echo "write-verdicts.sh: batch line $nr comes before any @prior-blocking, @aggregate or @sweep header — refusing the whole write" >&2; exit 2; }
    _bt_put "$line"
  done
  [ "$_n" -gt 0 ] || { echo "write-verdicts.sh: batch input holds no @prior-blocking, @aggregate or @sweep section — nothing written" >&2; exit 2; }
  [ -n "$branch" ] || branch=$(git branch --show-current) || branch=""
  [ -n "$branch" ] || { echo "write-verdicts.sh: cannot resolve the branch (detached HEAD?) — pass --branch explicitly." >&2; exit 2; }
  _bt_i=1
  while [ "$_bt_i" -le "$_n" ]; do
    bash "$_bt_self" "${_modes[_bt_i]}" ${branch:+--branch "$branch"} --from-file "$_bt/$_bt_i" --check || exit $?
    _bt_i=$((_bt_i + 1))
  done
  [ "$check_only" -eq 0 ] || exit 0
  _bt_i=1
  while [ "$_bt_i" -le "$_n" ]; do
    bash "$_bt_self" "${_modes[_bt_i]}" ${branch:+--branch "$branch"} --from-file "$_bt/$_bt_i" || exit $?
    _bt_i=$((_bt_i + 1))
  done
  exit 0
fi

# Derived EXACTLY like the runbook fences: $(git rev-parse --git-common-dir)
# is the SHARED git dir across every worktree in the checkout.
git_dir=$(git rev-parse --git-common-dir 2>/dev/null) || git_dir=""
[ -n "$git_dir" ] || { echo "write-verdicts.sh: not a git repository (cannot resolve --git-common-dir) — refusing." >&2; exit 3; }

[ -n "$branch" ] || branch=$(git branch --show-current 2>/dev/null || true)
[ -n "$branch" ] || { echo "write-verdicts.sh: cannot resolve the branch (detached HEAD?) — pass --branch explicitly." >&2; exit 2; }

# Path-escape refusal: $branch — whether typed
# via --branch or read back from `git branch --show-current` — becomes a path
# segment below with no further checks. An unvalidated `../../evil`, a
# leading `/` or `\`, or a `C:`-style drive-absolute value escapes
# <git-common-dir>/cr-prior-blocking/ entirely, turning the future standing
# allow-rule (`Bash(bash scripts/cr/write-verdicts.sh:*)`) into an
# arbitrary-file-truncate primitive an auto-approved caller could ride. Refuse
# before $target is ever built.
case "$branch" in
  /*|\\*) echo "write-verdicts.sh: --branch must not be an absolute path (got '$branch')" >&2; exit 2 ;;
  [A-Za-z]:*) echo "write-verdicts.sh: --branch must not be a drive-absolute path (got '$branch')" >&2; exit 2 ;;
esac
case "$branch" in
  *\\*) echo "write-verdicts.sh: --branch must not contain a backslash (got '$branch')" >&2; exit 2 ;;
esac
case "/$branch/" in
  */../*) echo "write-verdicts.sh: --branch must not contain a '..' path segment (got '$branch')" >&2; exit 2 ;;
esac

case "$mode" in
  prior-blocking) subdir="cr-prior-blocking" ;;
  aggregate)      subdir="cr-aggregate-verdicts" ;;
  sweep)          subdir="cr-class-sweeps" ;;
esac
target="$git_dir/$subdir/$branch"

# Exact grammar: VERDICT [<id>] = agreed|disproved|conflict|unaddressed.
# `[^]]+` is a valid POSIX bracket expression (a leading ']' right after '^'
# is a literal member, not a syntax error) matching "one or more non-']'".
verdict_re='^VERDICT \[[^]]+\] = (agreed|disproved|conflict|unaddressed)$'
# `deferred` is a 5th verdict, accepted ONLY with a trailing
# ` -> <TICKET>` — a real finding dispositioned onto another ticket rather
# than fixed on this branch. Ticket shape mirrors ledger-append.sh's
# valid_ticket() exactly (scripts/cr/ledger-append.sh), so any line accepted
# here is also a ticket ledger-append.sh's --deferred-to would accept. A line
# with the bare word `deferred` and no ticket matches NEITHER regex and falls
# through to the generic malformed-line refusal below.
deferred_re='^VERDICT \[[^]]+\] = deferred -> [A-Z][A-Z0-9]*-[0-9]+$'
# The sweep grammar. clear-review-marker.sh gate 4d parses the same
# shape with a JS twin of this regex - keep the two in step.
sweep_re='^SWEEP \[[^]@]+@[0-9a-f]{7,64}\] class=[^[:space:]].* :: (sites=[^,]*[^[:space:],][^,]*(,[^,]*[^[:space:],][^,]*)+|single-site search=[^[:space:]].*)$'

lines=""
nr=0
while IFS= read -r line || [ -n "$line" ]; do
  nr=$((nr + 1))
  # known-findings grep-q-pipe-under-pipefail: a
  # `<producer> | grep -q` under `set -o pipefail` lets grep's early exit on
  # first match SIGPIPE the producer, and pipefail then reports that SIGPIPE
  # as the pipeline's failure — a here-string feeds grep directly with no
  # producer process to SIGPIPE.
  trimmed="$line"
  case "$trimmed" in *[![:space:]]*) ;; *) continue ;; esac   # blank line — skipped, not an error
  if [ "$mode" = sweep ]; then
    if ! grep -qE "$sweep_re" <<< "$line"; then
      echo "write-verdicts.sh: malformed sweep line at line $nr (want 'SWEEP [<id>@<head>] class=<text> :: sites=<site>, <site>[, ...]' or 'SWEEP [<id>@<head>] class=<text> :: single-site search=<command>') — refusing the whole write" >&2
      exit 2
    fi
  elif ! grep -qE "$verdict_re" <<< "$line" && ! grep -qE "$deferred_re" <<< "$line"; then
    echo "write-verdicts.sh: malformed verdict line at line $nr (want 'VERDICT [<id>] = agreed|disproved|conflict|unaddressed' or 'VERDICT [<id>] = deferred -> <TICKET>') — refusing the whole write" >&2
    exit 2
  fi
  lines="$lines$line"$'\n'
done

# Symlink-through truncate defense: an auto-approved writer following a pre-planted symlink at the
# target OR at ANY path component under the git dir (a nested branch like
# feat/x means cr-prior-blocking/feat is itself a walkable component) would
# truncate/create whatever the link points to instead of the intended scratch
# file. Walk every component from $git_dir/$subdir down to the target and
# refuse on the first symlink — BEFORE mkdir -p, so a symlinked ancestor
# component is never followed to create directories outside the intended
# subtree in the first place (mkdir -p running first would let a
# planted parent-component symlink get walked before this check ever ran).
# `[ -L ]` on a not-yet-existing path is simply false, so the walk tolerates
# components mkdir -p has not created yet. Lexical belt within the
# local-write-access trust boundary, not a TOCTOU-proof boundary (bash cannot
# open O_NOFOLLOW; a racing local writer already owns the hook stack).
_walk="$git_dir/$subdir"
_rel="$branch"
while :; do
  if [ -L "$_walk" ]; then
    echo "write-verdicts.sh: refusing to write through a symlinked path component at $_walk" >&2
    exit 2
  fi
  [ -n "$_rel" ] || break
  case "$_rel" in
    */*) _walk="$_walk/${_rel%%/*}"; _rel="${_rel#*/}" ;;
    *)   _walk="$_walk/$_rel"; _rel="" ;;
  esac
done
if [ -L "$target" ]; then
  echo "write-verdicts.sh: refusing to write through a symlink at $target" >&2
  exit 2
fi

# A sweep record is judged here by the gate's own check
# (clear-review-marker.sh --check-sweeps), so one the gate would refuse is refused
# now, not rounds later. Only the gate's refusal (rc 14) refuses; any other
# result (no node, an adopter checkout, an older gate that lacks the flag) leaves
# the shape check above as the write-time floor - gate 4d still decides at clear.
case "${BASH_SOURCE[0]}" in */*) _sw_dir="${BASH_SOURCE[0]%/*}" ;; *) _sw_dir=. ;; esac
_sw_dir=$(cd "$_sw_dir" 2>/dev/null && pwd) || _sw_dir=""
if [ "$mode" = sweep ] && [ -n "$lines" ] && [ -n "$_sw_dir" ] && [ -f "$_sw_dir/clear-review-marker.sh" ]; then
  _sw_tmp=$(mktemp "${TMPDIR:-/tmp}/write-verdicts-sweep.XXXXXX") || _sw_tmp=""
  if [ -n "$_sw_tmp" ]; then
    printf '%s' "$lines" > "$_sw_tmp"
    _sw_out=$(bash "$_sw_dir/clear-review-marker.sh" --check-sweeps "$_sw_tmp" "$branch" 2>&1); _sw_rc=$?
    rm -f "$_sw_tmp"
    if [ "$_sw_rc" -eq 14 ]; then
      echo "write-verdicts.sh: the gate would refuse a sweep record — refusing the whole write: ${_sw_out#*the gate would refuse: }" >&2
      exit 2
    fi
  fi
fi

[ "$check_only" -eq 0 ] || exit 0

mkdir -p "$(dirname "$target")"
if [ "$mode" = sweep ]; then
  printf '%s' "$lines" >> "$target"
else
  printf '%s' "$lines" > "$target"
fi

if [ "$mode" = aggregate ] && [ -n "$lines" ]; then
  _agreed_ids=$(printf '%s' "$lines" | sed -n 's/^VERDICT \[\([^]]*\)\] = agreed$/\1/p')
  if [ -n "$_agreed_ids" ]; then
    _owed=$(LEDGER="$git_dir/cr-critic-scores.jsonl" SWEEPS="$git_dir/cr-class-sweeps/$branch" BRANCH="$branch" IDS="$_agreed_ids" node -e '
      const fs = require("fs"), e = process.env;
      const read = (p) => { try { return fs.readFileSync(p, "utf8").split("\n").filter(Boolean); } catch (_) { return []; } };
      const ids = new Set(e.IDS.split("\n").filter((i) => i !== "" && !i.includes("@")));
      const latest = new Map();
      for (const l of read(e.LEDGER)) {
        let r; try { r = JSON.parse(l); } catch (_) { continue; }
        if (r && r.kind === "finding" && r.branch === e.BRANCH && ids.has(r.finding_id) && /^[0-9a-f]{7,64}$/.test(String(r.head || ""))) latest.set(r.finding_id, r);
      }
      const swept = read(e.SWEEPS).map((l) => /^SWEEP \[([^\]@]+)@([0-9a-f]{7,64})\]/.exec(l)).filter(Boolean);
      for (const [id, r] of latest) {
        if (swept.some((s) => s[1] === id && (s[2].startsWith(r.head) || r.head.startsWith(s[2])))) continue;
        console.log("  SWEEP [" + id + "@" + r.head + "] class=<the class> :: sites=" + (r.file ? r.file + (r.line ? ":" + r.line : "") : "<path>") + ", <path>");
      }' 2>/dev/null) || _owed=""
    if [ -n "$_owed" ]; then
      echo "write-verdicts.sh: agreed finding(s) still owe a variant-sweep record, and clear-review-marker.sh gate 4d refuses the clear without one. Sweep each finding's whole class across the tree, then record it at the finding's own head (the first site is the finding's own file; add the others you checked):" >&2
      printf '%s\n' "$_owed" >&2
      echo "  Write those lines to a file, then: bash scripts/cr/write-verdicts.sh sweep --branch '$branch' --from-file <path>" >&2
    fi
  fi
fi

# Event point 2 of the ci:go release: a disposition just landed, so the reviewer
# gate may now pass at the head. Best effort; the lib reads the CI_GO_GATE switch
# first and prints nothing when it is off.
if [ -n "${_sw_dir:-}" ] && [ -f "$_sw_dir/../lib/cr-first-release.sh" ]; then
  # shellcheck source=../lib/timeout-bin.sh
  . "$_sw_dir/../lib/timeout-bin.sh" 2>/dev/null
  ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 60} bash "$_sw_dir/../lib/cr-first-release.sh" >&2 || true
fi
