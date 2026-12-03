#!/usr/bin/env bash
# scripts/ci/test-shellcheck-pr-range.sh -- regression suite for
# scripts/ci/shellcheck-pr-range.sh, the PR-path selector of CI's
# lint job. Every case builds a commit in a throwaway repo (scratch HOME, no
# network, no pre-commit) and asserts the --dry-run verdict: ALL (fall back to
# --all-files) or FILES (+ the neighbours that must be linted). A selector that
# wrongly says FILES is a false-green lint on a PR, so each escape the judges
# found has a case here.
#
# An optional path argument (or SPR=<path>) runs the suite against another copy
# of the script (RED control).
# Usage: bash scripts/ci/test-shellcheck-pr-range.sh [script-copy]
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
# SC2016: the single-quoted bodies are literal fixture file contents, not expansions.
# SC2015: `|| bad` only reports; a failed commit still reaches the verdict check.
# shellcheck disable=SC2016,SC2015
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SPR="${1:-${SPR:-$ROOT/scripts/ci/shellcheck-pr-range.sh}}"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

T="$(mktemp -d "${TMPDIR:-/tmp}/spr-test.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" GIT_CONFIG_GLOBAL="$T/home/gitconfig" GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$HOME"
R="$T/repo"
git init -q "$R" || exit 1
cd "$R" || exit 1
git config user.email t@example.com
git config user.name t
git config commit.gpgsign false

w() { mkdir -p "$(dirname "$1")"; printf '%s' "$2" > "$1"; }

w .shellcheckrc 'external-sources=true
'
w scripts/lib/gh-ci-cache.sh '#!/usr/bin/env bash
CIC_SLEEP_CMD=sleep
'
w scripts/lib/check-ci-watch.sh '#!/usr/bin/env bash
. scripts/lib/gh-ci-cache.sh
echo "$CIC_SLEEP_CMD"
'
w scripts/zzj/zzjlib.sh '#!/usr/bin/env bash
ZZJ_X=1
'
w scripts/zzj-consumer.sh '#!/usr/bin/env bash
# shellcheck source=scripts/zzj/zzjlib.sh
. "$ZZJ_LIB"
'
w scripts/zzj-revc.sh '#!/usr/bin/env bash
echo hi
'
w scripts/zzj-glob.sh '#!/usr/bin/env bash
for f in scripts/zzj/*.sh; do . "$f"; done
'
w scripts/zzj/zzcfg.env 'ZZJ_CFG=1
'
w scripts/zzenv.sh '#!/usr/bin/env bash
. scripts/zzj/zzcfg.env
'
git add -A && git commit -q -m base || exit 1
BASE=$(git rev-parse HEAD)

# case <name>: reset to BASE; the caller then edits the tree; commit_case commits it
reset() { git checkout -q -f "$BASE" && git clean -fdxq; }
commit_case() { git add -A && git commit -q --allow-empty -m "$1" || bad "$1: commit failed"; }

# verdict <name> <ALL|FILES> [expected file ...]: dry-run at HEAD against BASE
verdict() {
  local name="$1" want="$2" out first
  shift 2
  out=$(bash "$SPR" --dry-run "$BASE" 2>/dev/null)
  first=${out%%$'\n'*}
  first=${first%% *}
  if [ "$first" != "$want" ]; then
    bad "$name: want $want, got: $(printf '%s' "$out" | head -3 | tr '\n' '|')"
    return
  fi
  local f
  for f in "$@"; do
    printf '%s\n' "$out" | grep -Fxq -- "$f" || { bad "$name: $want list lacks $f"; return; }
  done
  ok "$name -> $want"
}

verdict_exact() {
  local name="$1" out got want=""
  shift
  out=$(bash "$SPR" --dry-run "$BASE" 2>/dev/null) || { bad "$name: dry-run failed"; return; }
  if [ "${out%%$'\n'*}" != "FILES" ]; then
    bad "$name: want FILES, got: $(printf '%s' "$out" | head -3 | tr '\n' '|')"
    return
  fi
  got=$(printf '%s\n' "$out" | sed '1d' | LC_ALL=C sort)
  if [ -n "${1+x}" ]; then want=$(printf '%s\n' "$@" | LC_ALL=C sort); fi
  if [ "$got" != "$want" ]; then
    bad "$name: want exact FILES [$(printf '%s' "$want" | tr '\n' ' ')], got [$(printf '%s' "$got" | tr '\n' ' ')]"
    return
  fi
  ok "$name -> FILES (exact)"
}

# rename_lib: a renamed lib is a delete + add, so its consumers are found
reset; git mv scripts/lib/gh-ci-cache.sh scripts/lib/gh-ci-cache-v2.sh; commit_case rename_lib
verdict rename_lib FILES scripts/lib/check-ci-watch.sh scripts/lib/gh-ci-cache-v2.sh

# rename_dir: a directory rename also selects an untouched consumer that names the OLD directory
# (a glob), which no basename lookup can find
reset; git mv scripts/zzj scripts/zzk; commit_case rename_dir
verdict rename_dir FILES scripts/zzk/zzjlib.sh scripts/zzj-consumer.sh scripts/zzj-glob.sh

# rename_dir_symlink: the same rename with a symlink left at the old directory path
# still selects the consumers that name the old directory
reset; git mv scripts/zzj scripts/zzk; ln -s zzk scripts/zzj; commit_case rename_dir_symlink
verdict rename_dir_symlink FILES scripts/zzk/zzjlib.sh scripts/zzj-consumer.sh scripts/zzj-glob.sh

# rename_rc: moving the root rc away changes lint config
reset; mkdir -p docs; git mv .shellcheckrc docs/shellcheckrc.bak; commit_case rename_rc
verdict rename_rc ALL

# nonascii: a non-ASCII path reaches the lint verbatim (no quotePath mangling)
reset; w "scripts/café.sh" '#!/usr/bin/env bash
echo $x
'; commit_case nonascii
verdict nonascii FILES "scripts/café.sh"

# directive: a `# shellcheck source=` directive is a consumer edge
reset; w scripts/zzj/zzjlib.sh '#!/usr/bin/env bash
ZZJ_X=2
'; commit_case directive
verdict directive FILES scripts/zzj/zzjlib.sh scripts/zzj-consumer.sh

# directive_revc: ...and the directive target of a changed consumer is linted too
reset; w scripts/zzj-revc.sh '#!/usr/bin/env bash
# shellcheck source=scripts/zzj/zzjlib.sh
echo hi
'; commit_case directive_revc
verdict directive_revc FILES scripts/zzj-revc.sh scripts/zzj/zzjlib.sh

# selfedit: a PR that edits the selector never gets to narrow its own lint
reset; w scripts/ci/shellcheck-pr-range.sh '#!/usr/bin/env bash
exit 0
'; commit_case selfedit
verdict selfedit ALL

reset; w .github/workflows/ci.yml 'name: CI
'; w scripts/zzok.sh '#!/usr/bin/env bash
echo ok
'; commit_case ci_yml_scoped
verdict_exact ci_yml_scoped .github/workflows/ci.yml scripts/zzok.sh

reset && w .pre-commit-config.yaml 'repos:
  - repo: https://github.com/shellcheck-py/shellcheck-py
    rev: v0.10.0.1
    hooks:
      - id: shellcheck
  - repo: local
    hooks:
      - id: alpha
' && git add -A && git commit -q -m pc_base || { bad "pc_base: commit failed"; exit 1; }
PCBASE=$(git rev-parse HEAD)
w .pre-commit-config.yaml 'repos:
  - repo: https://github.com/shellcheck-py/shellcheck-py
    rev: v0.10.0.1
    hooks:
      - id: shellcheck
  - repo: local
    hooks:
      - id: beta
'; w scripts/zzok.sh '#!/usr/bin/env bash
echo ok
'; commit_case pc_other_hook
BASE=$PCBASE verdict_exact pc_other_hook .pre-commit-config.yaml scripts/zzok.sh

git checkout -q -f "$PCBASE" && git clean -fdxq
w .pre-commit-config.yaml 'repos:
  - repo: https://github.com/shellcheck-py/shellcheck-py
    rev: v0.11.0.1
    hooks:
      - id: shellcheck
  - repo: local
    hooks:
      - id: alpha
'; commit_case pc_shellcheck_rev
BASE=$PCBASE verdict pc_shellcheck_rev ALL

git checkout -q -f "$PCBASE" && git clean -fdxq
w .pre-commit-config.yaml 'repos:
  - repo: https://github.com/shellcheck-py/shellcheck-py
    rev: v0.10.0.1
    hooks:
      - id: shellcheck
  - repo: local
    hooks:
      - id: alpha
exclude: ^vendor/
'; commit_case pc_toplevel_exclude
BASE=$PCBASE verdict pc_toplevel_exclude ALL

reset && w .pre-commit-config.yaml 'repos:
  - repo: local
    hooks:
      - id: shellcheck
        args: [-S, warning]
' && git add -A && git commit -q -m pc_local_base || { bad "pc_local_base: commit failed"; exit 1; }
PCLOCAL=$(git rev-parse HEAD)
w .pre-commit-config.yaml 'repos:
  - repo: local
    hooks:
      - id: shellcheck
        args: [-S, error]
'; commit_case pc_local_hook
BASE=$PCLOCAL verdict pc_local_hook ALL

# noop: a comment-only touch of a lib still pulls in its consumer
reset; printf '# touched\n' >> scripts/lib/gh-ci-cache.sh; commit_case noop
verdict noop FILES scripts/lib/gh-ci-cache.sh scripts/lib/check-ci-watch.sh

# nested_rc / nested_rc2: a shellcheckrc at any depth shadows the root one
reset; w scripts/lib/.shellcheckrc 'enable=require-variable-braces
'; commit_case nested_rc
verdict nested_rc ALL
reset; w scripts/lib/shellcheckrc 'enable=require-variable-braces
'; commit_case nested_rc2
verdict nested_rc2 ALL

# nl_lead: a newline anywhere in a changed path (even leading) is uncertain
reset; w "$(printf '\nzzbad.sh')" '#!/usr/bin/env bash
echo $x
'; commit_case nl_lead
verdict nl_lead ALL

# chain3: a three-level source chain -- only the closure reaches the third consumer
reset; w scripts/zzc/c0.sh '#!/usr/bin/env bash
ZZC=1
'; w scripts/zzc/c1.sh '#!/usr/bin/env bash
. scripts/zzc/c0.sh
'; w scripts/zzc/c2.sh '#!/usr/bin/env bash
. scripts/zzc/c1.sh
'; w scripts/zzc/c3.sh '#!/usr/bin/env bash
. scripts/zzc/c2.sh
'; git add -A && git commit -q -m chain_base; CBASE=$(git rev-parse HEAD)
printf '# touched\n' >> scripts/zzc/c0.sh; commit_case chain3
BASE=$CBASE verdict chain3 FILES scripts/zzc/c0.sh scripts/zzc/c1.sh scripts/zzc/c2.sh scripts/zzc/c3.sh

# glued_brace / glued_bare: a .sh token glued to a variable expansion is dynamic
reset; w scripts/zzg.sh '#!/usr/bin/env bash
. "${ZZ_DIR}zzjlib.sh"
'; commit_case glued_brace
verdict glued_brace ALL
reset; w scripts/zzg.sh '#!/usr/bin/env bash
. "$ZZ_NAME.sh"
'; commit_case glued_bare
verdict glued_bare ALL

# slash_var: `$X/name.sh` keeps a literal basename, which the tracked-name match resolves
reset; w scripts/zzg.sh '#!/usr/bin/env bash
. "$ZZ_DIR/zzjlib.sh"
'; commit_case slash_var
verdict slash_var FILES scripts/zzg.sh scripts/zzj/zzjlib.sh

# quoted_dot: a `.` inside a quoted jq program is not a source command (filter copied verbatim
# from scripts/handover/merge-on-green.sh, whose false "dynamic source line" forced ALL FILES)
reset; w scripts/zzq.sh '#!/usr/bin/env bash
. scripts/zzj/zzjlib.sh
rules=$("$GH" api "repos/$nwo/rules/branches/$branch" \
        --jq '"'"'(if type == "array" then . else [] end) | [.[] | select(.type == "required_status_checks")] as $r | "\([$r[] | .parameters.required_status_checks | if type == "array" then length else 0 end] | add | if . == null then 0 else . end)|\([$r[] | .ruleset_id] | unique | join(","))"'"'"' 2>/dev/null || true)
'; commit_case quoted_dot
verdict quoted_dot FILES scripts/zzq.sh scripts/zzj/zzjlib.sh

# dyn_real: the bare-variable source line from merge-on-green.sh adds no edge (the
# linter cannot follow it, SC1090)
reset; w scripts/zzd.sh '#!/usr/bin/env bash
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo refuse >&2
fi
'; commit_case dyn_real
verdict dyn_real FILES scripts/zzd.sh

# dyn_cmdsub: a bare-variable source inside a double-quoted command substitution is executable, but names no file
reset; w scripts/zzc.sh '#!/usr/bin/env bash
out="$(. "$lib")"
'; commit_case dyn_cmdsub
verdict dyn_cmdsub FILES scripts/zzc.sh

# dyn_mixq: apostrophes inside a double-quoted span do not open a single-quoted span
reset; w scripts/zzm.sh '#!/usr/bin/env bash
out="'"'"'$(. "$lib")'"'"'"
'; commit_case dyn_mixq
verdict dyn_mixq FILES scripts/zzm.sh
# dyn_escq: an escaped quote outside a span opens nothing, so the real source after it counts
reset; w scripts/zze.sh '#!/usr/bin/env bash
echo \" ; . "$lib"
'; commit_case dyn_escq
verdict dyn_escq FILES scripts/zze.sh

# dyn_dir: a dynamic source directly under a `# shellcheck source=<x>.sh` directive is static
reset; w scripts/zzy.sh '#!/usr/bin/env bash
# shellcheck source=scripts/zzj/zzjlib.sh
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo refuse >&2
fi
'; commit_case dyn_dir
verdict dyn_dir FILES scripts/zzy.sh scripts/zzj/zzjlib.sh
# dyn_stack: a stacked `# shellcheck disable=` between directive and source keeps the cover
reset; w scripts/zzy.sh '#!/usr/bin/env bash
# shellcheck source=scripts/zzj/zzjlib.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo refuse >&2
fi
'; commit_case dyn_stack
verdict dyn_stack FILES scripts/zzy.sh scripts/zzj/zzjlib.sh
# dyn_nodir: the same line with a blank line between directive and source is not covered, and adds no edge
reset; w scripts/zzy.sh '#!/usr/bin/env bash
# shellcheck source=scripts/zzj/zzjlib.sh

if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo refuse >&2
fi
'; commit_case dyn_nodir
verdict dyn_nodir FILES scripts/zzy.sh

# absent <name> <file>: the dry-run list must NOT carry <file>
absent() {
  local out
  out=$(bash "$SPR" --dry-run "$BASE" 2>/dev/null) || { bad "$1: dry-run failed"; return; }
  if printf '%s\n' "$out" | grep -Fxq -- "$2"; then bad "$1: list wrongly carries $2"; else ok "$1: list omits $2"; fi
}

# a1_doc: a changed non-shell file is never a shellcheck input, so its prose is not
# scanned for source edges. Line copied from docs/hermes-runbook.md:35 (the real doc line that set
# off the full sweep on PRs touching it); the shell file beside it is all that is linted.
reset; w docs/zzrunbook.md 'reload PATH:

source ~/.bashrc            # or ~/.zshrc — reload PATH
source scripts/zzj/zzjlib.sh   # a doc line that names a .sh: the doc is no input, so it adds no edge
'; w scripts/zzok.sh '#!/usr/bin/env bash
echo ok
'; commit_case a1_doc
verdict a1_doc FILES scripts/zzok.sh
absent a1_doc scripts/zzj/zzjlib.sh
# a1_name: a no-shebang file the hook still lints by name (PKGBUILD) keeps its forward edges
reset; w PKGBUILD 'pkgname=zz
. scripts/zzj/zzjlib.sh
'; commit_case a1_name
verdict a1_name FILES PKGBUILD scripts/zzj/zzjlib.sh
absent a1_name scripts/zzj-revc.sh
# a1_kshrc: ...and so does any other no-shebang dotfile the hook may lint (.kshrc, .bash_logout, ...):
# only known non-shell types lose their forward edges
reset; w scripts/.kshrc '. scripts/zzj/zzjlib.sh
'; commit_case a1_kshrc
verdict a1_kshrc FILES scripts/.kshrc scripts/zzj/zzjlib.sh
absent a1_kshrc scripts/zzj-revc.sh
# a1_ash: ...and so does a no-shebang *.ash file
reset; w scripts/zzx.ash '. scripts/zzj/zzjlib.sh
'; commit_case a1_ash
verdict a1_ash FILES scripts/zzx.ash scripts/zzj/zzjlib.sh
absent a1_ash scripts/zzj-revc.sh
# a1_ext: ...and a shell file with no extension is scanned by its shebang, so its dynamic line counts
reset; w scripts/zztool '#!/usr/bin/env bash
. "${ZZ_DIR}zzjlib.sh"
'; commit_case a1_ext
verdict a1_ext ALL
# a1_rev: a changed non-shell file still selects the shell files that source it
reset; w scripts/zzj/zzcfg.env 'ZZJ_CFG=2
'; commit_case a1_rev
verdict a1_rev FILES scripts/zzj/zzcfg.env scripts/zzenv.sh

# a2_var: a source line naming no *.sh/*.bash (here a bare variable, copied from
# scripts/lib/test-afk-sudo.sh:1049) adds no edge; the static source beside it still does
reset; w scripts/zza.sh '#!/usr/bin/env bash
out=$( ( PATH="$STUBS/linux"; export EDITOR=nano; unset SUDO_EDITOR VISUAL; source "$INSTALL" && enable_cmd ) ) # read-sink-ok: fixture text, never executed
. scripts/zzj/zzjlib.sh
'; commit_case a2_var
verdict a2_var FILES scripts/zza.sh scripts/zzj/zzjlib.sh
# a2_glued / a2_ext: a variable-glued name, or an operand whose literal tail is a tracked shell
# file with no extension, stays dynamic and keeps the full sweep
reset; w scripts/zza.sh '#!/usr/bin/env bash
. "$ZZ_DIR/zztool"
'; w scripts/zztool '#!/usr/bin/env bash
echo tool
'; commit_case a2_ext
verdict a2_ext ALL
# a2_dotname: ...and so is an operand whose tail names a tracked dotfile with no shebang
reset; w scripts/zza.sh '#!/usr/bin/env bash
. "$ZZ_DIR/.kshrc"
'; w scripts/.kshrc 'ZZK=1
'; commit_case a2_dotname
verdict a2_dotname ALL
# a2_extglued: a variable glued in front of the extensionless name is the same dynamic shape
reset; w scripts/zza.sh '#!/usr/bin/env bash
. "${ZZ_DIR}zztool"
'; w scripts/zztool '#!/usr/bin/env bash
echo tool
'; commit_case a2_extglued
verdict a2_extglued ALL
reset; w scripts/zza.sh '#!/usr/bin/env bash
. "$ZZ_LIB" # read-sink-ok: fixture text, never executed
. "${ZZ_DIR}zzjlib.sh"
'; commit_case a2_glued
verdict a2_glued ALL
# a2_cmdsub: an operand built by a command substitution can name any file, so it keeps the full sweep
reset; w scripts/zza.sh '#!/usr/bin/env bash
. "$(dirname "$0")/common"
'; commit_case a2_cmdsub
verdict a2_cmdsub ALL

# merge_ref: CI's pull_request checkout is GitHub's merge ref (^1 = base branch tip, ^2 = PR head)
# and a rerun reuses the event's STALE base.sha, so base..HEAD spans every main commit since. Shape
# copied from lint job 117489260636 (run 39059106090, PR 2997): $BASE stale, main moved on, the PR
# adds one file. Only the PR's own file may be linted, not the main-side file.
reset; w scripts/zzmain.sh '#!/usr/bin/env bash
echo main
'; commit_case mr_main; MR_MAIN=$(git rev-parse HEAD)
reset; w scripts/zzpr.sh '#!/usr/bin/env bash
echo pr
'; commit_case mr_pr; MR_PR=$(git rev-parse HEAD)
git checkout -q "$MR_MAIN" && git merge -q --no-ff -m mergeref "$MR_PR" || bad "merge_ref: fixture merge failed"
export GITHUB_EVENT_NAME=pull_request
verdict merge_ref FILES scripts/zzpr.sh
absent merge_ref scripts/zzmain.sh
unset GITHUB_EVENT_NAME

# one_pass: the closure must not re-grep the tree once per file (a 324-file closure ran past the
# job cap). A git shim logs every call; the 4-deep chain needs at most the one up-front grep.
mkdir -p "$T/gshim"
RGIT=$(command -v git)
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/git.log"\nexec %s "$@"\n' "$T" "$RGIT" > "$T/gshim/git"
chmod +x "$T/gshim/git"
git checkout -q -f "$CBASE" && git clean -fdxq
printf '# touched again\n' >> scripts/zzc/c0.sh; commit_case one_pass
: > "$T/git.log"
PATH="$T/gshim:$PATH" BASE=$CBASE verdict one_pass FILES scripts/zzc/c3.sh
greps=$(grep -c ' grep ' "$T/git.log")
[ "$greps" -le 2 ] && ok "one_pass: $greps git grep call(s) for a 4-deep closure" || bad "one_pass: $greps git grep calls, want at most 2"

# timings: a slow run must be diagnosable from the job log
out=$(bash "$SPR" --dry-run "$CBASE" 2>&1 >/dev/null)
printf '%s' "$out" | grep -q 'selection took' && ok "timings: selection time is printed" || bad "timings: no selection time in: $out"

# sweep_*: the non-dry fallback shards the full sweep in parallel through a stub pre-commit.
# A stub shard fails when handed a file named *bad*; it records every invocation's file list.
mkdir -p "$T/bin"
cat > "$T/bin/pre-commit" <<'STUB'
#!/usr/bin/env bash
# stub: pre-commit run shellcheck [--show-diff-on-failure] [--all-files | --files f...]
if [ "$*" = "run shellcheck --all-files --show-diff-on-failure" ]; then
  echo "STUB serial"; exit 0
fi
shift 3
[ "${1:-}" = "--files" ] && shift
printf '%s\n' "$*" >> "$STUB_LOG"
echo "STUB shard: $#"
case "$*" in *bad*) exit 1 ;; esac
exit 0
STUB
chmod +x "$T/bin/pre-commit"
# The sweep types files with identify, and pre-commit is stubbed below: hand it the interpreter the real
# pre-commit runs on (or any python3 that has identify). Neither found leaves the seam unset, and the sweep
# then treats every file as shell.
real_py() {
  local pc sb a b
  pc=$(command -v pre-commit) || return 1
  sb=$(head -n 1 "$pc"); sb=${sb#\#!}
  read -r a b <<< "$sb"
  case "${a##*/}" in env) a=$(command -v "$b") ;; esac
  [ -n "$a" ] && "$a" -I -c 'import identify' 2>/dev/null && printf '%s\n' "$a"
}
if py=$(real_py) || { py=$(command -v python3) && "$py" -I -c 'import identify' 2>/dev/null; }; then
  export SHELLCHECK_RANGE_PY="$py"
else
  bad "no interpreter can import identify; the classifier rows cannot run"
fi
sweep() { STUB_LOG="$T/stub.log" PATH="$T/bin:$PATH" bash "$SPR" "$BASE" >"$T/sweep.out" 2>&1; }
reset; w .shellcheckrc 'external-sources=true
# touched
'; commit_case sweep_ok; : > "$T/stub.log"
sweep; rc=$?
[ "$rc" -eq 0 ] && ok "sweep_ok: rc 0 when every shard passes" || bad "sweep_ok: want rc 0, got $rc"
grep -q 'STUB shard' "$T/sweep.out" && ok "sweep_ok: shard output is preserved" || bad "sweep_ok: no shard output: $(head -3 "$T/sweep.out" | tr '\n' '|')"
grep -E 'gh-ci-cache.sh' "$T/stub.log" | grep -q 'check-ci-watch.sh' \
  && ok "sweep_ok: a lib and its consumer share one shard" || bad "sweep_ok: lib and consumer split: $(tr '\n' '|' < "$T/stub.log")"
# sweep_empty_list: an empty, blank-only or missing --sweep list is refused (rc 2), never widened to the whole tree
: > "$T/empty.list"; printf '\n\n' > "$T/blank.list"
for lst in "$T/empty.list" "$T/blank.list" "$T/nolist.txt"; do
  : > "$T/stub.log"
  STUB_LOG="$T/stub.log" PATH="$T/bin:$PATH" bash "$SPR" --sweep "$lst" > "$T/sweep.out" 2> "$T/sweep.err"; rc=$?
  [ "$rc" -eq 2 ] && ok "sweep_empty_list: ${lst##*/} exits 2" || bad "sweep_empty_list: ${lst##*/} want rc 2, got $rc"
  [ ! -s "$T/stub.log" ] && ok "sweep_empty_list: ${lst##*/} runs no pre-commit" || bad "sweep_empty_list: ${lst##*/} invoked pre-commit: $(head -c 200 "$T/stub.log")"
  grep -q 'is missing or empty' "$T/sweep.err" && ok "sweep_empty_list: ${lst##*/} says why" || bad "sweep_empty_list: ${lst##*/} no refusal message: $(head -c 200 "$T/sweep.err")"
done

# sweep_nonproc: macOS has no nproc; the sweep takes the CPU count from sysctl and still shards
if mkdir -p "$T/nonproc" \
  && printf '#!/bin/sh\nexit 127\n' > "$T/nonproc/nproc" \
  && printf '#!/bin/sh\n[ "$*" = "-n hw.ncpu" ] && echo 4\n' > "$T/nonproc/sysctl" \
  && chmod +x "$T/nonproc/nproc" "$T/nonproc/sysctl"; then
  : > "$T/stub.log"; PATH="$T/nonproc:$PATH" sweep; rc=$?
  [ "$rc" -eq 0 ] && grep -q 'STUB shard' "$T/sweep.out" \
    && ok "sweep_nonproc: no nproc still shards through sysctl" || bad "sweep_nonproc: no nproc fell back to the serial sweep (rc $rc): $(head -3 "$T/sweep.out" | tr '\n' '|')"
else
  bad "sweep_nonproc: the nproc and sysctl shims could not be set up"
fi
reset; w .shellcheckrc 'external-sources=true
# touched
'; w scripts/zzbad.sh '#!/usr/bin/env bash
echo $x
'; commit_case sweep_fail; : > "$T/stub.log"
sweep; rc=$?
[ "$rc" -ne 0 ] && ok "sweep_fail: non-zero when one shard fails" || bad "sweep_fail: a failing shard was swallowed (rc 0)"

# sweep_E: a tracked root file named E (the planner's old in-band sentinel) must still be linted,
# and the shards must cover exactly git ls-files
reset; w .shellcheckrc 'external-sources=true
# touched
'; w E '#!/usr/bin/env bash
echo e
'; w T '#!/usr/bin/env bash
echo t
'; commit_case sweep_E; : > "$T/stub.log"
sweep; rc=$?
[ "$rc" -eq 0 ] && ok "sweep_E: rc 0" || bad "sweep_E: want rc 0, got $rc"
tr ' ' '\n' < "$T/stub.log" | grep -v '^$' | sort -u > "$T/shards.txt"
git ls-files | sort > "$T/tracked.txt"
cmp -s "$T/shards.txt" "$T/tracked.txt" \
  && ok "sweep_E: union of shard file lists equals git ls-files" || bad "sweep_E: shards differ from git ls-files: $(diff "$T/shards.txt" "$T/tracked.txt" | head -4 | tr '\n' '|')"

# closure_edge: a.sh assigns X and sources "$ROOT/lib/b.sh", which reads X (the shape of
# scripts/lib/test-provenance-identity.sh). The `$VAR/` prefix must not hide the edge: with it
# hidden, a.sh and b.sh can land in different bins and a.sh gets a false SC2034. Four bins forced.
mkdir -p "$T/n4"
printf '#!/bin/sh\necho 4\n' > "$T/n4/nproc"; chmod +x "$T/n4/nproc"
sweep4() { STUB_LOG="$T/stub.log" PATH="$T/n4:$T/bin:$PATH" bash "$SPR" "$BASE" >"$T/sweep.out" 2>&1; }
reset; w .shellcheckrc 'external-sources=true
# touched
'; w scripts/zzr/a.sh '#!/usr/bin/env bash
X=1
. "$ROOT/lib/b.sh"
'; w scripts/zzr/lib/b.sh '#!/usr/bin/env bash
echo "$X"
'; commit_case closure_edge; : > "$T/stub.log"
sweep4; rc=$?
[ "$rc" -eq 0 ] && ok "closure_edge: rc 0" || bad "closure_edge: want rc 0, got $rc"
grep -q 'parallel full sweep over [2-9]' "$T/sweep.out" && ok "closure_edge: the sweep ran with two or more bins" || bad "closure_edge: not a multi-bin sweep: $(head -3 "$T/sweep.out" | tr '\n' '|')"
grep 'scripts/zzr/a\.sh' "$T/stub.log" | grep -q 'scripts/zzr/lib/b\.sh' \
  && ok "closure_edge: a.sh is linted with the lib it sources through \$ROOT/" || bad "closure_edge: a.sh and b.sh split across bins: $(tr '\n' '|' < "$T/stub.log" | cut -c1-300)"

# sweep_cap: a host with many CPUs still sweeps over two bins, because four bins peak past a hosted runner's memory
{ mkdir -p "$T/n8" && printf '#!/bin/sh\necho 8\n' > "$T/n8/nproc" && chmod +x "$T/n8/nproc"; } || bad "sweep_cap: the nproc shim could not be set up"
reset; w .shellcheckrc 'external-sources=true
# touched
'; for k in a b c d; do w "scripts/zzcap/$k.sh" '#!/usr/bin/env bash
echo ok
'; done; commit_case sweep_cap; : > "$T/stub.log"
STUB_LOG="$T/stub.log" PATH="$T/n8:$T/bin:$PATH" bash "$SPR" "$BASE" >"$T/sweep.out" 2>&1; rc=$?
[ "$rc" -eq 0 ] && ok "sweep_cap: rc 0" || bad "sweep_cap: want rc 0, got $rc"
grep -q 'parallel full sweep over 2 bins' "$T/sweep.out" && ok "sweep_cap: eight CPUs still sweep over two bins" || bad "sweep_cap: not two bins: $(grep 'full sweep' "$T/sweep.out" | head -2 | tr '\n' '|')"
[ "$(grep -c . "$T/stub.log")" -eq 2 ] && ok "sweep_cap: both bins ran the linter" || bad "sweep_cap: want two linter runs, got $(grep -c . "$T/stub.log")"

# closure_shebang_ext: an executable file with an extension the hook's file typing does not know is typed by its shebang, so it keeps its source edges.
reset; w .shellcheckrc 'external-sources=true
# touched
'; w scripts/zzl/run.lock '#!/usr/bin/env bash
X=1
. "$ROOT/lib/c.sh"
'; chmod +x scripts/zzl/run.lock; w scripts/zzl/lib/c.sh '#!/usr/bin/env bash
echo "$X"
'; commit_case closure_shebang_ext; : > "$T/stub.log"
sweep4; rc=$?
[ "$rc" -eq 0 ] && ok "closure_shebang_ext: rc 0" || bad "closure_shebang_ext: want rc 0, got $rc"
grep 'scripts/zzl/run\.lock' "$T/stub.log" | grep -q 'scripts/zzl/lib/c\.sh' \
  && ok "closure_shebang_ext: run.lock is linted with the lib it sources" || bad "closure_shebang_ext: run.lock and c.sh split across bins: $(tr '\n' '|' < "$T/stub.log" | cut -c1-300)"

# closure_dotfile_ext: identify gives a dotfile named only by an extension no type, so an executable one is
# typed by its shebang, linted by the hook, and must keep its source edges.
reset; w .shellcheckrc 'external-sources=true
# touched
'; w scripts/zzd/.json '#!/usr/bin/env bash
X=1
. "$ROOT/lib/d.sh"
'; chmod +x scripts/zzd/.json; w scripts/zzd/lib/d.sh '#!/usr/bin/env bash
echo "$X"
'; commit_case closure_dotfile_ext; : > "$T/stub.log"
sweep4; rc=$?
[ "$rc" -eq 0 ] && ok "closure_dotfile_ext: rc 0" || bad "closure_dotfile_ext: want rc 0, got $rc"
grep 'scripts/zzd/\.json' "$T/stub.log" | grep -q 'scripts/zzd/lib/d\.sh' \
  && ok "closure_dotfile_ext: the dotfile is linted with the lib it sources" || bad "closure_dotfile_ext: .json and d.sh split across bins: $(tr '\n' '|' < "$T/stub.log" | cut -c1-300)"

# closure_namepart: identify types a name with a PKGBUILD part shell whatever its extension, with no shebang
# and no exec bit
reset; w .shellcheckrc 'external-sources=true
# touched
'; w scripts/zzp/PKGBUILD.md 'X=1
. "$ROOT/lib/p.sh"
'; w scripts/zzp/lib/p.sh '#!/usr/bin/env bash
echo "$X"
'; commit_case closure_namepart; : > "$T/stub.log"
sweep4; rc=$?
[ "$rc" -eq 0 ] && ok "closure_namepart: rc 0" || bad "closure_namepart: want rc 0, got $rc"
grep 'scripts/zzp/PKGBUILD\.md' "$T/stub.log" | grep -q 'scripts/zzp/lib/p\.sh' \
  && ok "closure_namepart: the PKGBUILD.md is linted with the lib it sources" || bad "closure_namepart: PKGBUILD.md and p.sh split across bins: $(tr '\n' '|' < "$T/stub.log" | cut -c1-300)"

# classify_nonshell: a markdown file that quotes a source line has no edges: the real classifier keeps it
# out of every bin (a fill-list member), while its lib is still linted
w scripts/zzn/notes.md 'notes
. "$ROOT/lib/n.sh"
'; w scripts/zzn/lib/n.sh '#!/usr/bin/env bash
echo n
'; commit_case classify_nonshell; : > "$T/stub.log"
P="$T/plan.nonshell"
SHELLCHECK_RANGE_KEEP_PLAN="$P" sweep4; rc=$?
[ "$rc" -eq 0 ] && ok "classify_nonshell: rc 0" || bad "classify_nonshell: want rc 0, got $rc"
grep -Fxq 'scripts/zzn/notes.md' "$P"/fill.* 2> /dev/null \
  && ok "classify_nonshell: notes.md is a fill-list member" || bad "classify_nonshell: notes.md is not in any fill list: $(find "$P" -type f 2>&1 | tr "\n" " ")"
if grep -Fxq 'scripts/zzn/notes.md' "$P"/bin.* 2> /dev/null; then bad "classify_nonshell: notes.md sits in a bin"; else ok "classify_nonshell: notes.md is in no bin"; fi
grep -Fxq 'scripts/zzn/lib/n.sh' "$P"/bin.* 2> /dev/null \
  && ok "classify_nonshell: n.sh is still linted" || bad "classify_nonshell: n.sh is in no bin"

# classify_failsafe: with no interpreter that can type files, every file is treated as shell (edges for all),
# so the sweep still lints each file with the lib it sources and exits as a normal run does
: > "$T/stub.log"; P="$T/plan.failsafe"
SHELLCHECK_RANGE_KEEP_PLAN="$P" SHELLCHECK_RANGE_PY=/nonexistent/python sweep4; rc=$?
[ "$rc" -eq 0 ] && ok "classify_failsafe: rc 0" || bad "classify_failsafe: want rc 0, got $rc"
grep -Fxq 'scripts/zzn/notes.md' "$P"/bin.* 2> /dev/null \
  && ok "classify_failsafe: notes.md is treated as shell and binned" || bad "classify_failsafe: notes.md is in no bin, the fallback did not run"
if grep -Fxq 'scripts/zzn/notes.md' "$P"/fill.* 2> /dev/null; then bad "classify_failsafe: notes.md is still a fill member"; else ok "classify_failsafe: notes.md is not a fill member"; fi
grep 'scripts/zzp/PKGBUILD\.md' "$T/stub.log" | grep -q 'scripts/zzp/lib/p\.sh' \
  && ok "classify_failsafe: the PKGBUILD.md keeps its lib without a classifier" || bad "classify_failsafe: PKGBUILD.md and p.sh split across bins: $(tr '\n' '|' < "$T/stub.log" | cut -c1-300)"
tr ' ' '\n' < "$T/stub.log" | grep -v '^$' | sort -u > "$T/shards.txt"
git ls-files | sort > "$T/tracked.txt"
cmp -s "$T/shards.txt" "$T/tracked.txt" \
  && ok "classify_failsafe: every tracked file is linted" || bad "classify_failsafe: shards differ from git ls-files: $(diff "$T/shards.txt" "$T/tracked.txt" | head -4 | tr '\n' '|')"

# closure_shared: a lib in the closure of two roots lands in both bins (each root's bin carries its
# own closure) and its finding is printed once. The two roots are padded so they outweigh every
# other file and land in different bins.
cat > "$T/bin/pre-commit" <<'STUB'
#!/usr/bin/env bash
if [ "$*" = "run shellcheck --all-files --show-diff-on-failure" ]; then echo "STUB serial"; exit 0; fi
shift 3
[ "${1:-}" = "--files" ] && shift
printf '%s\n' "$*" >> "$STUB_LOG"
case "$*" in *zzrlib/shared.sh*)
  printf '\nIn scripts/zzr/zzrlib/shared.sh line 2:\nunused=1\n^----^ SC2034 (warning): unused appears unused.\n\nFor more information:\n  https://www.shellcheck.net/wiki/SC2034 -- unused appears unused...\n'
  exit 1 ;;
esac
exit 0
STUB
chmod +x "$T/bin/pre-commit"
pad() { { echo '#!/usr/bin/env bash'; i=0; while [ "$i" -lt 400 ]; do echo '# padding padding padding padding padding padding padding padding'; i=$((i + 1)); done; echo ". \"\$ROOT/zzrlib/shared.sh\""; } > "$1"; }
reset; w .shellcheckrc 'external-sources=true
# touched
'; w scripts/zzr/zzrlib/shared.sh '#!/usr/bin/env bash
unused=1
'; mkdir -p scripts/zzr; pad scripts/zzr/c1.sh; pad scripts/zzr/c2.sh
commit_case closure_shared; : > "$T/stub.log"
sweep4; rc=$?
[ "$rc" -ne 0 ] && ok "closure_shared: the shared lib's finding fails the sweep" || bad "closure_shared: want non-zero rc, got 0"
[ "$(grep -c 'zzrlib/shared\.sh' "$T/stub.log")" -ge 2 ] \
  && ok "closure_shared: the shared lib is an input of both roots' bins" || bad "closure_shared: lib not in two bins: $(tr '\n' '|' < "$T/stub.log" | cut -c1-300)"
[ "$(grep -c '^In scripts/zzr/zzrlib/shared\.sh line 2:$' "$T/sweep.out")" -eq 1 ] \
  && ok "closure_shared: the finding is printed once" || bad "closure_shared: finding not deduplicated: $(grep -c '^In scripts/zzr/zzrlib' "$T/sweep.out") copies"
[ "$(grep -c 'wiki/SC2034' "$T/sweep.out")" -eq 1 ] \
  && ok "closure_shared: the finding's wiki line is printed once" || bad "closure_shared: wiki line not deduplicated: $(grep -c 'wiki/SC2034' "$T/sweep.out") copies"
# sweep_norc: a shard that dies before writing its rc is a failure, not a pass
cat > "$T/bin/pre-commit" <<'STUB'
#!/usr/bin/env bash
if [ "$*" = "run shellcheck --all-files --show-diff-on-failure" ]; then echo "STUB serial"; exit 0; fi
kill -9 "$(ps -o ppid= -p $PPID)"
STUB
chmod +x "$T/bin/pre-commit"
sweep; rc=$?
[ "$rc" -ne 0 ] && ok "sweep_norc: a signalled shard fails the sweep" || bad "sweep_norc: signalled shard passed (rc 0)"

# The next rows break one inner tool through a shim dir ahead on PATH; the shim defers to the
# real tool for every other call, so only the shard path under test sees the fault.
cat > "$T/bin/pre-commit" <<'STUB'
#!/usr/bin/env bash
if [ "$*" = "run shellcheck --all-files --show-diff-on-failure" ]; then echo "STUB serial"; exit 0; fi
echo "STUB shard"
exit 0
STUB
RTR=$(command -v tr); RCAT=$(command -v cat); RAWK=$(command -v awk)
mkdir -p "$T/shim"
shimsweep() { STUB_LOG="$T/stub.log" PATH="$T/shim:$T/bin:$PATH" bash "$SPR" "$BASE" >"$T/sweep.out" 2>&1; }
reset; w .shellcheckrc 'external-sources=true
# touched
'; commit_case sweep_shim

# sweep_pipefail: the shard's tr dies, xargs still sees empty input and the stub passes; the shard
# must fail on the pipeline status, not on xargs alone
printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = "\\0" ] && exit 1; done\nexec %s "$@"\n' "$RTR" > "$T/shim/tr"
chmod +x "$T/shim/tr"; : > "$T/stub.log"
shimsweep; rc=$?
[ "$rc" -ne 0 ] && ok "sweep_pipefail: a failing tr fails the shard" || bad "sweep_pipefail: failing tr passed (rc 0)"
rm -f "$T/shim/tr"

# sweep_short: a packer that drops a file would let a pass cover less than the tree; the
# count check must send the run to the serial sweep
printf '#!/bin/sh\nfor a in "$@"; do case "$a" in sd=*) sd=${a#sd=} ;; esac; done\n%s "$@"; r=$?\n[ -n "$sd" ] && [ -f "$sd/bin.1" ] && sed "$ d" "$sd/bin.1" > "$sd/bin.1.t" && mv "$sd/bin.1.t" "$sd/bin.1"\nexit $r\n' "$RAWK" > "$T/shim/awk"
chmod +x "$T/shim/awk"
shimsweep; rc=$?
grep -q 'STUB serial' "$T/sweep.out" && ok "sweep_short: a short shard set falls back to the serial sweep" || bad "sweep_short: ran sharded over a short plan: $(head -3 "$T/sweep.out" | tr '\n' '|')"
rm -f "$T/shim/awk"

# sweep_badrc: a non-numeric rc must not become the exit status (exit -0 would be a pass)
printf '#!/bin/sh\ncase "$1" in *.rc) echo -0; exit 0 ;; esac\nexec %s "$@"\n' "$RCAT" > "$T/shim/cat"
chmod +x "$T/shim/cat"
shimsweep; rc=$?
[ "$rc" -ne 0 ] && ok "sweep_badrc: a non-numeric rc fails the sweep" || bad "sweep_badrc: non-numeric rc passed (rc 0)"
rm -f "$T/shim/cat"

# files_*: the selected-set lint with NO config change (no run_all), so only the FILES path runs.
# The logging stub fails a shard handed a file named *bad*.
cat > "$T/bin/pre-commit" <<'STUB'
#!/usr/bin/env bash
if [ "$*" = "run shellcheck --all-files --show-diff-on-failure" ]; then echo "STUB serial"; exit 0; fi
shift 3
[ "${1:-}" = "--files" ] && shift
printf '%s\n' "$*" >> "$STUB_LOG"
case "$*" in *bad*) exit 1 ;; esac
exit 0
STUB
reset; w scripts/zzbad.sh '#!/usr/bin/env bash
echo $x
'; commit_case files_fail
: > "$T/stub.log"; shimsweep; rc=$?
[ "$rc" -ne 0 ] && ok "files_parallel: a failing selected file fails the lint" || bad "files_parallel: failing selected file passed (rc 0)"
[ "$(cat "$T/stub.log")" = "scripts/zzbad.sh" ] && ok "files_parallel: the stub was handed exactly the FILES list" || bad "files_parallel: stub got: $(tr '\n' '|' < "$T/stub.log")"
# files_serial: one cpu forces the subset serial fallback
printf '#!/bin/sh\necho 1\n' > "$T/shim/nproc"; chmod +x "$T/shim/nproc"
: > "$T/stub.log"; shimsweep; rc=$?
[ "$rc" -ne 0 ] && ok "files_serial: a failing selected file fails the serial subset lint" || bad "files_serial: failing selected file passed (rc 0)"
[ "$(cat "$T/stub.log")" = "scripts/zzbad.sh" ] && ok "files_serial: the stub was handed exactly the FILES list" || bad "files_serial: stub got: $(tr '\n' '|' < "$T/stub.log")"
# files_serial_pipefail: tr dies, xargs runs the stub with no files and it passes; the serial
# subset lint must fail on the pipeline status
cat > "$T/shim/tr" <<SHIM
#!/bin/sh
[ "\$1" = '\\n' ] && [ "\$2" = '\\0' ] && exit 1
exec $RTR "\$@"
SHIM
chmod +x "$T/shim/tr"
reset; w scripts/zzok.sh '#!/usr/bin/env bash
echo ok
'; commit_case files_pipefail
: > "$T/stub.log"; shimsweep; rc=$?
[ "$rc" -ne 0 ] && ok "files_serial_pipefail: a failing tr fails the serial subset lint" || bad "files_serial_pipefail: failing tr passed (rc 0)"
rm -f "$T/shim/tr" "$T/shim/nproc"
# consumers_rc: the neighbour lookup's awk fails; the sort after it must not hide that, the
# selection falls back to ALL rather than silently dropping a consumer
printf '#!/bin/sh\ncase "$*" in *ENVIRON*) exit 2 ;; esac\nexec %s "$@"\n' "$RAWK" > "$T/shim/awk"
chmod +x "$T/shim/awk"
reset; w scripts/lib/gh-ci-cache.sh '#!/usr/bin/env bash
CIC_SLEEP_CMD=sleep
# touched
'; commit_case consumers_rc
out=$(PATH="$T/shim:$PATH" bash "$SPR" --dry-run "$BASE" 2>/dev/null)
case "$out" in ALL*) ok "consumers_rc: a failing neighbour lookup selects ALL" ;; *) bad "consumers_rc: failing lookup gave: ${out%%$'\n'*}" ;; esac
rm -f "$T/shim/awk"

# script-absent-at-base: the workflow runs `git show <base>:<script>`; at a base
# that predates the script it must fail, which drives the --all-files branch
pre=$(git commit-tree "$(git rev-parse "$BASE^{tree}")" -m pre)
if git show "$pre:scripts/ci/shellcheck-pr-range.sh" >/dev/null 2>&1; then
  bad "script-absent-at-base: git show unexpectedly succeeded"
else
  ok "script-absent-at-base: git show fails, workflow takes --all-files"
fi

stages="sweep_plan sweep_pack sweep_verify sweep_lint sweep_dedup"
miss=""
for s in $stages; do grep -q "^$s() {" "$SPR" || miss="$miss $s"; done
[ -z "$miss" ] && ok "sweep_stages: every stage function is defined" || bad "sweep_stages: not defined:$miss"
drv=$(awk '/^sweep_all\(\) \{/ { on = 1; next } on && /^}/ { exit } on' "$SPR")
order=$(printf '%s\n' "$drv" | grep -o -E "\\<sweep_(plan|pack|verify|lint|dedup)\\>" | tr '\n' ' ')
[ "$order" = "sweep_plan sweep_pack sweep_verify sweep_lint sweep_dedup " ] && ok "sweep_stages: the driver calls the stages in order" || bad "sweep_stages: driver order was: $order"
[ "$(printf '%s\n' "$drv" | grep -c .)" -le 30 ] && ok "sweep_stages: the driver is short" || bad "sweep_stages: the driver holds $(printf '%s\n' "$drv" | grep -c .) lines"

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2
exit 1
