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
export SHELLCHECK_RANGE_JOBS=2

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SPR="${1:-${SPR:-$ROOT/scripts/ci/shellcheck-pr-range.sh}}"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

INSTALL_STEP=$(awk '
  /^      - name: Install pre-commit \(scripts\/test-template-nostash-hooks.sh\)/ { f=1; next }
  f && /^      - / { exit }
  f && /^        run: \|$/ { r=1; next }
  r && /^[[:space:]]*$/ { print ""; next }
  r && /^          / { sub(/^          /, ""); print; next }
  r { exit }
' "$ROOT/.github/workflows/ci.yml")
valid_install_step() {
  grep -Fxq 'python -m venv "$RUNNER_TEMP/ci-python"' <<< "$1" &&
  grep -Fxq '"$RUNNER_TEMP/ci-python/bin/python" -m pip install --disable-pip-version-check --require-hashes --only-binary=:all: -r .github/ci-image/requirements-ci.txt' <<< "$1" &&
  grep -Fxq "\"\$RUNNER_TEMP/ci-python/bin/python\" -I -c 'import identify'" <<< "$1" &&
  grep -Fxq 'echo "$RUNNER_TEMP/ci-python/bin" >> "$GITHUB_PATH"' <<< "$1"
}
if valid_install_step "$INSTALL_STEP"; then
  ok "host shell-unit exposes the hash-pinned classifier to isolated Python"
else
  bad "host shell-unit must install the classifier into an isolated-Python-visible venv"
fi
negative_rc=0
valid_install_step "# ${INSTALL_STEP//$'\n'/$'\n# '}" || negative_rc=$?
case "$negative_rc" in
  0) bad "commented-out classifier setup is not executable" ;;
  1) ok "commented-out classifier setup is rejected" ;;
  *) bad "classifier setup matcher failed with exit $negative_rc" ;;
esac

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

reset() { git checkout -q -f "$BASE" && git clean -fdxq; }
commit_case() { git add -A && git commit -q --allow-empty -m "$1" || bad "$1: commit failed"; }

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

reset; git mv scripts/lib/gh-ci-cache.sh scripts/lib/gh-ci-cache-v2.sh; commit_case rename_lib
verdict rename_lib FILES scripts/lib/check-ci-watch.sh scripts/lib/gh-ci-cache-v2.sh

reset; git mv scripts/zzj scripts/zzk; commit_case rename_dir
verdict rename_dir FILES scripts/zzk/zzjlib.sh scripts/zzj-consumer.sh scripts/zzj-glob.sh

reset; git mv scripts/zzj scripts/zzk; ln -s zzk scripts/zzj; commit_case rename_dir_symlink
verdict rename_dir_symlink FILES scripts/zzk/zzjlib.sh scripts/zzj-consumer.sh scripts/zzj-glob.sh

reset; mkdir -p docs; git mv .shellcheckrc docs/shellcheckrc.bak; commit_case rename_rc
verdict rename_rc ALL

reset; w "scripts/café.sh" '#!/usr/bin/env bash
echo $x
'; commit_case nonascii
verdict nonascii FILES "scripts/café.sh"

# directive: a `# shellcheck source=` directive is a consumer edge
reset; w scripts/zzj/zzjlib.sh '#!/usr/bin/env bash
ZZJ_X=2
'; commit_case directive
verdict directive FILES scripts/zzj/zzjlib.sh scripts/zzj-consumer.sh

reset; w scripts/zzj-revc.sh '#!/usr/bin/env bash
# shellcheck source=scripts/zzj/zzjlib.sh
echo hi
'; commit_case directive_revc
verdict directive_revc FILES scripts/zzj-revc.sh scripts/zzj/zzjlib.sh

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

reset; printf '# touched\n' >> scripts/lib/gh-ci-cache.sh; commit_case noop
verdict noop FILES scripts/lib/gh-ci-cache.sh scripts/lib/check-ci-watch.sh

reset; w scripts/lib/.shellcheckrc 'enable=require-variable-braces
'; commit_case nested_rc
verdict nested_rc ALL
reset; w scripts/lib/shellcheckrc 'enable=require-variable-braces
'; commit_case nested_rc2
verdict nested_rc2 ALL

reset; w "$(printf '\nzzbad.sh')" '#!/usr/bin/env bash
echo $x
'; commit_case nl_lead
verdict nl_lead ALL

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

reset; w scripts/zzg.sh '#!/usr/bin/env bash
. "${ZZ_DIR}zzjlib.sh"
'; commit_case glued_brace
verdict glued_brace ALL
reset; w scripts/zzg.sh '#!/usr/bin/env bash
. "$ZZ_NAME.sh"
'; commit_case glued_bare
verdict glued_bare ALL

reset; w scripts/zzg.sh '#!/usr/bin/env bash
. "$ZZ_DIR/zzjlib.sh"
'; commit_case slash_var
verdict slash_var FILES scripts/zzg.sh scripts/zzj/zzjlib.sh

reset; w scripts/zzq.sh '#!/usr/bin/env bash
. scripts/zzj/zzjlib.sh
rules=$("$GH" api "repos/$nwo/rules/branches/$branch" \
        --jq '"'"'(if type == "array" then . else [] end) | [.[] | select(.type == "required_status_checks")] as $r | "\([$r[] | .parameters.required_status_checks | if type == "array" then length else 0 end] | add | if . == null then 0 else . end)|\([$r[] | .ruleset_id] | unique | join(","))"'"'"' 2>/dev/null || true)
'; commit_case quoted_dot
verdict quoted_dot FILES scripts/zzq.sh scripts/zzj/zzjlib.sh

reset; w scripts/zzd.sh '#!/usr/bin/env bash
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo refuse >&2
fi
'; commit_case dyn_real
verdict dyn_real FILES scripts/zzd.sh

reset; w scripts/zzc.sh '#!/usr/bin/env bash
out="$(. "$lib")"
'; commit_case dyn_cmdsub
verdict dyn_cmdsub FILES scripts/zzc.sh

reset; w scripts/zzm.sh '#!/usr/bin/env bash
out="'"'"'$(. "$lib")'"'"'"
'; commit_case dyn_mixq
verdict dyn_mixq FILES scripts/zzm.sh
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
reset; w scripts/zzy.sh '#!/usr/bin/env bash
# shellcheck source=scripts/zzj/zzjlib.sh

if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo refuse >&2
fi
'; commit_case dyn_nodir
verdict dyn_nodir FILES scripts/zzy.sh

absent() {
  local out
  out=$(bash "$SPR" --dry-run "$BASE" 2>/dev/null) || { bad "$1: dry-run failed"; return; }
  if printf '%s\n' "$out" | grep -Fxq -- "$2"; then bad "$1: list wrongly carries $2"; else ok "$1: list omits $2"; fi
}

reset; w docs/zzrunbook.md 'reload PATH:

source ~/.bashrc            # or ~/.zshrc — reload PATH
source scripts/zzj/zzjlib.sh   # a doc line that names a .sh: the doc is no input, so it adds no edge
'; w scripts/zzok.sh '#!/usr/bin/env bash
echo ok
'; commit_case a1_doc
verdict a1_doc FILES scripts/zzok.sh
absent a1_doc scripts/zzj/zzjlib.sh
reset; w PKGBUILD 'pkgname=zz
. scripts/zzj/zzjlib.sh
'; commit_case a1_name
verdict a1_name FILES PKGBUILD scripts/zzj/zzjlib.sh
absent a1_name scripts/zzj-revc.sh
reset; w scripts/.kshrc '. scripts/zzj/zzjlib.sh
'; commit_case a1_kshrc
verdict a1_kshrc FILES scripts/.kshrc scripts/zzj/zzjlib.sh
absent a1_kshrc scripts/zzj-revc.sh
reset; w scripts/zzx.ash '. scripts/zzj/zzjlib.sh
'; commit_case a1_ash
verdict a1_ash FILES scripts/zzx.ash scripts/zzj/zzjlib.sh
absent a1_ash scripts/zzj-revc.sh
reset; w scripts/zztool '#!/usr/bin/env bash
. "${ZZ_DIR}zzjlib.sh"
'; commit_case a1_ext
verdict a1_ext ALL
reset; w scripts/zzj/zzcfg.env 'ZZJ_CFG=2
'; commit_case a1_rev
verdict a1_rev FILES scripts/zzj/zzcfg.env scripts/zzenv.sh

reset; w scripts/zza.sh '#!/usr/bin/env bash
out=$( ( PATH="$STUBS/linux"; export EDITOR=nano; unset SUDO_EDITOR VISUAL; source "$INSTALL" && enable_cmd ) ) # read-sink-ok: fixture text, never executed
. scripts/zzj/zzjlib.sh
'; commit_case a2_var
verdict a2_var FILES scripts/zza.sh scripts/zzj/zzjlib.sh
reset; w scripts/zza.sh '#!/usr/bin/env bash
. "$ZZ_DIR/zztool"
'; w scripts/zztool '#!/usr/bin/env bash
echo tool
'; commit_case a2_ext
verdict a2_ext ALL
reset; w scripts/zza.sh '#!/usr/bin/env bash
. "$ZZ_DIR/.kshrc"
'; w scripts/.kshrc 'ZZK=1
'; commit_case a2_dotname
verdict a2_dotname ALL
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
reset; w scripts/zza.sh '#!/usr/bin/env bash
. "$(dirname "$0")/common"
'; commit_case a2_cmdsub
verdict a2_cmdsub ALL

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

reset; w scripts/zzboth.sh '#!/usr/bin/env bash
A=1
echo 1
echo 2
echo 3
B=1
'; w scripts/zzclash.sh '#!/usr/bin/env bash
C=1
'; commit_case mf_fork; MF_FORK=$(git rev-parse HEAD)
w scripts/zzown.sh '#!/usr/bin/env bash
x=1
( x=2 )
echo "$x"
'; w scripts/zzboth.sh '#!/usr/bin/env bash
A=2
echo 1
echo 2
echo 3
B=1
'; w scripts/zzclash.sh '#!/usr/bin/env bash
C=2
'; commit_case mf_branch; MF_BRANCH=$(git rev-parse HEAD)
git checkout -q "$MF_FORK" || bad "mf: checkout of the fork point failed"
w scripts/zzupstream.sh '#!/usr/bin/env bash
echo upstream
'; w scripts/zzboth.sh '#!/usr/bin/env bash
A=1
echo 1
echo 2
echo 3
B=2
'; w scripts/zzclash.sh '#!/usr/bin/env bash
C=3
'; commit_case mf_main; MF_MAIN=$(git rev-parse HEAD)
git checkout -q "$MF_BRANCH" || bad "mf: checkout of the branch failed"
git merge -q --no-ff -m mf "$MF_MAIN" > /dev/null 2>&1 && bad "mf: the fixture merge must conflict"
w scripts/zzclash.sh '#!/usr/bin/env bash
C=4
'; commit_case mf_resolved; MF_HEAD=$(git rev-parse HEAD)
git checkout -q "$MF_MAIN" || bad "mf: checkout of main failed"
w scripts/zzj-revc.sh '#!/usr/bin/env bash
echo later
'; commit_case mf_main_later; MF_TIP=$(git rev-parse HEAD)
git checkout -q "$MF_HEAD" || bad "mf: checkout of the merged branch failed"
BASE=$MF_TIP verdict_exact merged_forward_own_changes_only scripts/zzboth.sh scripts/zzclash.sh scripts/zzown.sh
BASE=0123456789012345678901234567890123456789 verdict merged_forward_base_not_found ALL
git checkout -q "$MF_TIP" && git merge -q --no-ff -m mergeref "$MF_HEAD" || bad "mf: merge ref fixture failed"
export GITHUB_EVENT_NAME=pull_request
BASE=$MF_FORK verdict_exact merged_forward_pr_merge_ref scripts/zzboth.sh scripts/zzclash.sh scripts/zzown.sh
unset GITHUB_EVENT_NAME

cfg=$ROOT/.pre-commit-config.yaml
sc_hook=$(awk '/^  - repo:/ { on = /shellcheck-py/ } on' "$cfg")
grep -Fxq 'default_stages: [pre-commit]' "$cfg" && grep -q 'id: shellcheck$' <<< "$sc_hook" && ! grep -q 'stages:' <<< "$sc_hook" \
  && ok "push_has_no_shellcheck_hook: the pre-commit shellcheck hook runs at commit only, never over a push range" || bad "push_has_no_shellcheck_hook: a push would lint every file in its range, main's merged files included"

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

out=$(bash "$SPR" --dry-run "$CBASE" 2>&1 >/dev/null)
printf '%s' "$out" | grep -q 'selection took' && ok "timings: selection time is printed" || bad "timings: no selection time in: $out"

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
: > "$T/empty.list"; printf '\n\n' > "$T/blank.list"
for lst in "$T/empty.list" "$T/blank.list" "$T/nolist.txt"; do
  : > "$T/stub.log"
  STUB_LOG="$T/stub.log" PATH="$T/bin:$PATH" bash "$SPR" --sweep "$lst" > "$T/sweep.out" 2> "$T/sweep.err"; rc=$?
  [ "$rc" -eq 2 ] && ok "sweep_empty_list: ${lst##*/} exits 2" || bad "sweep_empty_list: ${lst##*/} want rc 2, got $rc"
  [ ! -s "$T/stub.log" ] && ok "sweep_empty_list: ${lst##*/} runs no pre-commit" || bad "sweep_empty_list: ${lst##*/} invoked pre-commit: $(head -c 200 "$T/stub.log")"
  grep -q 'is missing or empty' "$T/sweep.err" && ok "sweep_empty_list: ${lst##*/} says why" || bad "sweep_empty_list: ${lst##*/} no refusal message: $(head -c 200 "$T/sweep.err")"
done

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
mkdir -p "$T/realsc"
cat > "$T/realsc/pre-commit" <<'STUB'
#!/usr/bin/env bash
while [ $# -gt 0 ] && [ "$1" != "--files" ]; do shift; done
shift
exec shellcheck "$@"
STUB
chmod +x "$T/realsc/pre-commit"
if command -v shellcheck > /dev/null 2>&1; then
  git checkout -q -f "$MF_HEAD" || bad "mf: checkout of the merged branch failed"
  SHELLCHECK_OPTS=--exclude=SC2034 PATH="$T/realsc:$PATH" bash "$SPR" "$MF_TIP" > "$T/sweep.out" 2>&1; rc=$?
  [ "$rc" -ne 0 ] && grep -q '^In scripts/zzown\.sh line ' "$T/sweep.out" && grep -q 'SC2031' "$T/sweep.out" \
    && ok "merged_forward_own_error_fails: an SC2031 in a branch-changed file still fails the range lint" || bad "merged_forward_own_error_fails: rc $rc: $(head -c 400 "$T/sweep.out" | tr '\n' '|')"
else
  bad "no shellcheck on PATH; merged_forward_own_error_fails cannot run"
fi
reset; w .shellcheckrc 'external-sources=true
# touched
'; w scripts/zzbad.sh '#!/usr/bin/env bash
echo $x
'; commit_case sweep_fail; : > "$T/stub.log"
sweep; rc=$?
[ "$rc" -ne 0 ] && ok "sweep_fail: non-zero when one shard fails" || bad "sweep_fail: a failing shard was swallowed (rc 0)"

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
cat > "$T/bin/pre-commit" <<'STUB'
#!/usr/bin/env bash
if [ "$*" = "run shellcheck --all-files --show-diff-on-failure" ]; then echo "STUB serial"; exit 0; fi
kill -9 "$(ps -o ppid= -p $PPID)"
STUB
chmod +x "$T/bin/pre-commit"
sweep; rc=$?
[ "$rc" -ne 0 ] && ok "sweep_norc: a signalled shard fails the sweep" || bad "sweep_norc: signalled shard passed (rc 0)"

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

printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = "\\0" ] && exit 1; done\nexec %s "$@"\n' "$RTR" > "$T/shim/tr"
chmod +x "$T/shim/tr"; : > "$T/stub.log"
shimsweep; rc=$?
[ "$rc" -ne 0 ] && ok "sweep_pipefail: a failing tr fails the shard" || bad "sweep_pipefail: failing tr passed (rc 0)"
rm -f "$T/shim/tr"

printf '#!/bin/sh\nfor a in "$@"; do case "$a" in sd=*) sd=${a#sd=} ;; esac; done\n%s "$@"; r=$?\n[ -n "$sd" ] && [ -f "$sd/bin.1" ] && sed "$ d" "$sd/bin.1" > "$sd/bin.1.t" && mv "$sd/bin.1.t" "$sd/bin.1"\nexit $r\n' "$RAWK" > "$T/shim/awk"
chmod +x "$T/shim/awk"
shimsweep; rc=$?
grep -q 'STUB serial' "$T/sweep.out" && ok "sweep_short: a short shard set falls back to the serial sweep" || bad "sweep_short: ran sharded over a short plan: $(head -3 "$T/sweep.out" | tr '\n' '|')"
rm -f "$T/shim/awk"

printf '#!/bin/sh\ncase "$1" in *.rc) echo -0; exit 0 ;; esac\nexec %s "$@"\n' "$RCAT" > "$T/shim/cat"
chmod +x "$T/shim/cat"
shimsweep; rc=$?
[ "$rc" -ne 0 ] && ok "sweep_badrc: a non-numeric rc fails the sweep" || bad "sweep_badrc: non-numeric rc passed (rc 0)"
rm -f "$T/shim/cat"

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
printf '#!/bin/sh\necho 1\n' > "$T/shim/nproc"; chmod +x "$T/shim/nproc"
: > "$T/stub.log"; shimsweep; rc=$?
[ "$rc" -ne 0 ] && ok "files_serial: a failing selected file fails the serial subset lint" || bad "files_serial: failing selected file passed (rc 0)"
[ "$(cat "$T/stub.log")" = "scripts/zzbad.sh" ] && ok "files_serial: the stub was handed exactly the FILES list" || bad "files_serial: stub got: $(tr '\n' '|' < "$T/stub.log")"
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
printf '#!/bin/sh\ncase "$*" in *ENVIRON*) exit 2 ;; esac\nexec %s "$@"\n' "$RAWK" > "$T/shim/awk"
chmod +x "$T/shim/awk"
reset; w scripts/lib/gh-ci-cache.sh '#!/usr/bin/env bash
CIC_SLEEP_CMD=sleep
# touched
'; commit_case consumers_rc
out=$(PATH="$T/shim:$PATH" bash "$SPR" --dry-run "$BASE" 2>/dev/null)
case "$out" in ALL*) ok "consumers_rc: a failing neighbour lookup selects ALL" ;; *) bad "consumers_rc: failing lookup gave: ${out%%$'\n'*}" ;; esac
rm -f "$T/shim/awk"

reset; w scripts/zzu/lib/shared.sh '#!/usr/bin/env bash
. scripts/zzu/lib/deeper.sh
'; w scripts/zzu/lib/deeper.sh '#!/usr/bin/env bash
ZZU_D=1
'; w scripts/zzu/lib/other.sh '#!/usr/bin/env bash
ZZU_O=1
'; w scripts/zzu/lib/twin.sh '#!/usr/bin/env bash
ZZU_T=1
'; w scripts/zzu/b1.sh '#!/usr/bin/env bash
. scripts/zzu/lib/shared.sh
. scripts/zzu/lib/other.sh
'; w scripts/zzu/b2.sh '#!/usr/bin/env bash
. scripts/zzu/lib/shared.sh
'; w docs/zzu.md 'the source of truth is zzu-notes.md
'; w scripts/zzu/prose.sh '#!/usr/bin/env bash
echo "open source . see zzu-notes.md"
'; git add -A && git commit -q -m zzu_base; UBASE=$(git rev-parse HEAD)
w scripts/zzu/new.sh '#!/usr/bin/env bash
. "$HERE/lib/shared.sh"
'; commit_case unchanged_lib
BASE=$UBASE verdict_exact unchanged_lib scripts/zzu/new.sh scripts/zzu/lib/shared.sh scripts/zzu/lib/deeper.sh
git checkout -q -f "$UBASE" && git clean -fdxq
printf '# touched\n' >> scripts/zzu/lib/shared.sh; commit_case changed_lib
BASE=$UBASE verdict_exact changed_lib scripts/zzu/lib/shared.sh scripts/zzu/lib/deeper.sh scripts/zzu/b1.sh scripts/zzu/b2.sh scripts/zzu/lib/other.sh
git checkout -q -f "$UBASE" && git clean -fdxq
w zzu-notes.md 'notes
'; commit_case changed_doc
BASE=$UBASE verdict_exact changed_doc zzu-notes.md
git checkout -q -f "$UBASE" && git clean -fdxq
w scripts/zzu/sub/up.sh '#!/usr/bin/env bash
. "${ZZU_DIR}/../lib/other.sh"
'; commit_case var_parent
BASE=$UBASE verdict_exact var_parent scripts/zzu/sub/up.sh scripts/zzu/lib/other.sh
git checkout -q -f "$UBASE" && git clean -fdxq
w scripts/zzu/sub/twin.sh '#!/usr/bin/env bash
ZZU_S=1
'; w scripts/zzu/sub/user.sh '#!/usr/bin/env bash
. "$ZZU_LIB/twin.sh"
'; commit_case var_sibling
BASE=$UBASE verdict_exact var_sibling scripts/zzu/sub/user.sh scripts/zzu/sub/twin.sh scripts/zzu/lib/twin.sh

reset; git checkout -q -f "$UBASE"
sh_file() { w "$1" "#!/usr/bin/env bash
$2
"; }
sh_file scripts/zzs/del/lib.lock 'ZZS_D=1'
chmod +x scripts/zzs/del/lib.lock
sh_file scripts/zzs/del/a.sh '. scripts/zzs/del/lib.lock'
sh_file scripts/zzs/pipe/lib.sh 'ZZS_P=1'
sh_file scripts/zzs/pipe/a.sh '. scripts/zzs/pipe/lib.sh'
sh_file scripts/zzs/cs/lib.sh 'ZZS_C=1'
sh_file zzsroot.sh 'ZZS_R=1'
sh_file scripts/zzs/rel/zzsroot.sh 'ZZS_R=2'
sh_file scripts/zzs/up/up.sh 'ZZS_U=1'
sh_file scripts/zzs/up/sub/keep.sh ':'
sh_file scripts/zzs/real/linked.sh 'ZZS_L=1'
sh_file scripts/zzs/other/linked.sh 'ZZS_L=2'
ln -s real scripts/zzs/alias
sh_file "scripts/zzs/my dir/spaced.sh" 'ZZS_S=1'
sh_file "scripts/zzs/lib .sh" 'ZZS_W=1'
sh_file "scripts/zzs/my #dir/hashed.sh" 'ZZS_H=1'
sh_file scripts/zzs/other/hashed.sh 'ZZS_H=2'
sh_file "scripts/zzs/lib#.sh" 'ZZS_Q=1'
sh_file scripts/zzs/other/lib#.sh 'ZZS_Q=2'
sh_file zzsx/scripts/zzs/alias/linked.sh 'ZZS_L=3'
git add -A && git commit -q -m zzs_base || bad "zzs_base: commit failed"
SBASE=$(git rev-parse HEAD)
sreset() { BASE=$SBASE reset; }

git rm -q scripts/zzs/del/lib.lock; commit_case del_shebang
BASE=$SBASE verdict_exact del_shebang scripts/zzs/del/a.sh
printf '#!/bin/sh\ncase " $* " in *" show "*) exit 128 ;; esac\nexec %s "$@"\n' "$RGIT" > "$T/shim/git"; chmod +x "$T/shim/git"
PATH="$T/shim:$PATH" BASE=$SBASE verdict del_show_fails ALL
rm -f "$T/shim/git"

sreset; git rm -q scripts/zzs/del/lib.lock; w scripts/zzs/del/lib.lock/keep.txt 'plain
'; commit_case del_replaced_by_dir
BASE=$SBASE verdict_exact del_replaced_by_dir scripts/zzs/del/a.sh scripts/zzs/del/lib.lock/keep.txt
printf '#!/bin/sh\ncase " $* " in *" show "*) exit 128 ;; esac\nexec %s "$@"\n' "$RGIT" > "$T/shim/git"; chmod +x "$T/shim/git"
PATH="$T/shim:$PATH" BASE=$SBASE verdict del_replaced_by_dir_show_fails ALL
rm -f "$T/shim/git"
printf '#!/bin/sh\ncase " $* " in *" show "* | *" ls-tree "* | *" cat-file "*) exit 128 ;; esac\nexec %s "$@"\n' "$RGIT" > "$T/shim/git"; chmod +x "$T/shim/git"
PATH="$T/shim:$PATH" BASE=$SBASE verdict del_replaced_by_dir_show_and_probe_fail ALL
rm -f "$T/shim/git"

sreset; sh_file zzfl.lock 'ZZS_F=1'; w zzfsub/other.txt 'plain
'; commit_case fulltree_base
FBASE=$(git rev-parse HEAD)
git rm -q zzfl.lock; w zzfl.lock/keep.sh '#!/usr/bin/env bash
'; w zzfsub/zzfl.lock/keep.sh '#!/usr/bin/env bash
'; commit_case fulltree_replaced
printf '#!/bin/sh\ncase " $* " in *" show "*) exit 128 ;; esac\nexec %s "$@"\n' "$RGIT" > "$T/shim/git"; chmod +x "$T/shim/git"
ft_out=$(cd zzfsub && PATH="$T/shim:$PATH" bash "$SPR" --dry-run "$FBASE" 2>/dev/null)
ft_first=${ft_out%%$'\n'*}; [ "${ft_first%% *}" = ALL ] && ok "fulltree_subdir_show_fails -> ALL" || bad "fulltree_subdir_show_fails: want ALL, got: $(printf '%s' "$ft_out" | head -3 | tr '\n' '|')"
rm -f "$T/shim/git"

sreset; printf '# touched\n' >> scripts/zzs/pipe/lib.sh; commit_case index_stage
printf '#!/bin/sh\nexit 2\n' > "$T/shim/cut"; chmod +x "$T/shim/cut"
PATH="$T/shim:$PATH" BASE=$SBASE verdict index_stage_cut ALL
rm -f "$T/shim/cut"
printf '#!/bin/sh\ncase " $* " in *.s" "*) exit 2 ;; esac\nexec %s "$@"\n' "$(command -v sort)" > "$T/shim/sort"; chmod +x "$T/shim/sort"
PATH="$T/shim:$PATH" BASE=$SBASE verdict index_stage_sort_only_source_index ALL
rm -f "$T/shim/sort"

sreset; sh_file scripts/zzs/cs/a.sh 'out=$(. scripts/zzs/cs/lib.sh && true)'; commit_case cmdsub_forward
BASE=$SBASE verdict_exact cmdsub_forward scripts/zzs/cs/a.sh scripts/zzs/cs/lib.sh

sreset; sh_file scripts/zzs/rel/a.sh '. ./zzsroot.sh'; commit_case rel_ambiguous
BASE=$SBASE verdict_exact rel_ambiguous scripts/zzs/rel/a.sh scripts/zzs/rel/zzsroot.sh zzsroot.sh
sreset; sh_file scripts/zzs/dd.sh '. scripts/zzs/up/sub/../up.sh'; commit_case rel_dotdot
BASE=$SBASE verdict_exact rel_dotdot scripts/zzs/dd.sh scripts/zzs/up/up.sh
sreset; sh_file scripts/zzs/ln.sh '. scripts/zzs/alias/linked.sh'; commit_case rel_symlink_dir
BASE=$SBASE verdict_exact rel_symlink_dir scripts/zzs/ln.sh scripts/zzs/real/linked.sh scripts/zzs/other/linked.sh zzsx/scripts/zzs/alias/linked.sh
sreset; sh_file scripts/zzs/sp.sh '. "scripts/zzs/my dir/spaced.sh"'; commit_case quoted_space
BASE=$SBASE verdict_exact quoted_space scripts/zzs/sp.sh "scripts/zzs/my dir/spaced.sh"
sreset; sh_file scripts/zzs/es.sh '. scripts/zzs/my\ dir/spaced.sh'; commit_case escaped_space_operand
BASE=$SBASE verdict_exact escaped_space_operand scripts/zzs/es.sh "scripts/zzs/my dir/spaced.sh"
sreset; sh_file scripts/zzs/eo.sh 'source -- scripts/zzs/cs/lib.sh'; commit_case end_of_options_operand
BASE=$SBASE verdict_exact end_of_options_operand scripts/zzs/eo.sh scripts/zzs/cs/lib.sh
sreset; sh_file scripts/zzs/ws.sh '. scripts/zzs/lib\ .sh'; commit_case space_before_ext_operand
BASE=$SBASE verdict_exact space_before_ext_operand scripts/zzs/ws.sh "scripts/zzs/lib .sh"
sreset; sh_file scripts/zzs/qe.sh 'source "--" scripts/zzs/cs/lib.sh'; commit_case quoted_end_of_options_operand
BASE=$SBASE verdict_exact quoted_end_of_options_operand scripts/zzs/qe.sh scripts/zzs/cs/lib.sh
sreset; sh_file scripts/zzs/hs.sh '. "scripts/zzs/my #dir/hashed.sh"'; commit_case quoted_hash
BASE=$SBASE verdict_exact quoted_hash scripts/zzs/hs.sh "scripts/zzs/my #dir/hashed.sh"
sreset; sh_file scripts/zzs/qh.sh '. "scripts/zzs/lib#.sh"'; commit_case quoted_hash_filename
BASE=$SBASE verdict_exact quoted_hash_filename scripts/zzs/qh.sh "scripts/zzs/lib#.sh"
sreset; sh_file scripts/zzs/hc.sh '. scripts/zzs/other/hashed.sh # trailing comment'; commit_case unquoted_comment
BASE=$SBASE verdict_exact unquoted_comment scripts/zzs/hc.sh scripts/zzs/other/hashed.sh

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

cat > "$T/bin/pre-commit" <<'STUB'
#!/usr/bin/env bash
if [ "$*" = "run shellcheck --all-files --show-diff-on-failure" ]; then echo "STUB serial"; exit 0; fi
shift 3
[ "${1:-}" = "--files" ] && shift
printf '%s\n' "$*" >> "$STUB_LOG"
echo "STUB shard: $#"
for f in "$@"; do grep -qs FAILME -- "$f" && exit 1; done
exit 0
STUB
chmod +x "$T/bin/pre-commit"
CACHE="$T/cache"
unset SHELLCHECK_OPTS SKIP GITHUB_ACTIONS
csweep() {
  git ls-files > "$T/clist"; : > "$T/stub.log"
  STUB_LOG="$T/stub.log" PATH="$T/n4:$T/bin:$PATH" SHELLCHECK_RESULT_CACHE="$CACHE" bash "${CSPR:-$SPR}" --sweep "$T/clist" > "$T/sweep.out" 2> "$T/sweep.err"
}
linted() { grep -Fxq -- "$1" < <(tr ' ' '\n' < "$T/stub.log"); }
cache_fixture() {
  rm -rf "$CACHE"; reset
  w .pre-commit-config.yaml 'repos:
  - repo: https://github.com/shellcheck-py/shellcheck-py
    rev: v0.11.0.1
    hooks:
      - id: shellcheck
'
  w .shellcheckrc 'external-sources=true
'
  w scripts/zzc/a.sh '#!/usr/bin/env bash
echo a
'
  w scripts/zzc/b.sh '#!/usr/bin/env bash
echo b
'
  w scripts/zzc/lib/l.sh '#!/usr/bin/env bash
L=1
'
  w scripts/zzc/c.sh '#!/usr/bin/env bash
. "$ROOT/lib/l.sh"
echo "$L"
'
  commit_case cache_fixture
}
want_linted() { local n=$1 f; shift; for f in "$@"; do linted "$f" || { bad "$n: $f was not linted"; return; }; done; ok "$n: linted $*"; }
want_skipped() { local n=$1 f; shift; for f in "$@"; do ! linted "$f" || { bad "$n: $f was linted despite a cache hit"; return; }; done; ok "$n: skipped $*"; }
ALLSH=(scripts/zzc/a.sh scripts/zzc/b.sh scripts/zzc/c.sh scripts/zzc/lib/l.sh)

cache_fixture; csweep; rc=$?
[ "$rc" -eq 0 ] && ok "cache_cold: rc 0" || bad "cache_cold: want rc 0, got $rc"
want_linted cache_cold "${ALLSH[@]}"
NSH=$(git ls-files '*.sh' | wc -l | tr -d ' ')
[ -f "$CACHE/clean.keys" ] && [ "$(grep -c -E '^[0-9a-f]{64}$' "$CACHE/clean.keys")" -eq "$NSH" ] \
  && ok "cache_cold: every shell root's clean key is recorded" || bad "cache_cold: cache is: $(cat "$CACHE/clean.keys" 2>&1 | head -3 | tr '\n' '|')"
csweep; rc=$?
[ "$rc" -eq 0 ] && ok "cache_warm: rc 0" || bad "cache_warm: want rc 0, got $rc"
want_skipped cache_warm "${ALLSH[@]}"
grep -q "skipped $NSH of $NSH shell roots" "$T/sweep.err" && ok "cache_warm: the skip is reported" || bad "cache_warm: no skip report: $(head -3 "$T/sweep.err" | tr '\n' '|')"
cp "$CACHE/clean.keys" "$T/clean.keys.good"

w scripts/zzc/a.sh '#!/usr/bin/env bash
echo a2
'; csweep; rc=$?
[ "$rc" -eq 0 ] && ok "cache_edit_root: rc 0" || bad "cache_edit_root: want rc 0, got $rc"
want_linted cache_edit_root scripts/zzc/a.sh
want_skipped cache_edit_root scripts/zzc/b.sh scripts/zzc/c.sh scripts/zzc/lib/l.sh

cache_fixture; csweep
w scripts/zzc/lib/l.sh '#!/usr/bin/env bash
L=2
'; csweep; rc=$?
[ "$rc" -eq 0 ] && ok "cache_edit_closure: rc 0" || bad "cache_edit_closure: want rc 0, got $rc"
want_linted cache_edit_closure scripts/zzc/c.sh scripts/zzc/lib/l.sh
want_skipped cache_edit_closure scripts/zzc/a.sh scripts/zzc/b.sh

cache_fixture; csweep
w .pre-commit-config.yaml 'repos:
  - repo: https://github.com/shellcheck-py/shellcheck-py
    rev: v0.11.0.2
    hooks:
      - id: shellcheck
'; csweep
want_linted cache_version "${ALLSH[@]}"

cache_fixture; csweep
w .pre-commit-config.yaml 'repos:
  - repo: https://github.com/shellcheck-py/shellcheck-py
    rev: v0.11.0.1
    hooks:
      - id: shellcheck
        args: [--severity=style]
'; csweep
want_linted cache_hook_args "${ALLSH[@]}"

cache_fixture; csweep
w .shellcheckrc 'external-sources=true
disable=SC2034
'; csweep
want_linted cache_rcfile "${ALLSH[@]}"

cache_fixture; csweep
: > "$T/stub.log"
STUB_LOG="$T/stub.log" PATH="$T/n4:$T/bin:$PATH" SHELLCHECK_OPTS=--severity=style SHELLCHECK_RESULT_CACHE="$CACHE" bash "$SPR" --sweep "$T/clist" > "$T/sweep.out" 2> "$T/sweep.err"
want_linted cache_env_flags "${ALLSH[@]}"

cache_fixture
: > "$T/stub.log"
STUB_LOG="$T/stub.log" PATH="$T/n4:$T/bin:$PATH" SKIP=shellcheck SHELLCHECK_RESULT_CACHE="$CACHE" bash "$SPR" --sweep "$T/clist" > "$T/sweep.out" 2> "$T/sweep.err"
want_linted cache_skip_env "${ALLSH[@]}"
grep -q 'SKIP is set' "$T/sweep.err" && ok "cache_skip_env: a set SKIP turns the cache off" || bad "cache_skip_env: no SKIP report: $(head -3 "$T/sweep.err" | tr '\n' '|')"
[ ! -e "$CACHE/clean.keys" ] && ok "cache_skip_env: a skipped hook records no clean key" || bad "cache_skip_env: a skipped run wrote the cache"
csweep; rc=$?
[ "$rc" -eq 0 ] && ok "cache_skip_env: the next plain run is still fine" || bad "cache_skip_env: want rc 0, got $rc"
want_linted cache_skip_env_plain "${ALLSH[@]}"

cache_fixture; csweep
w .pre-commit-config.yaml 'repos:
    - repo: https://github.com/shellcheck-py/shellcheck-py
      rev: v0.11.0.1
      hooks:
        - id: shellcheck
'; csweep
want_linted cache_indented_config "${ALLSH[@]}"
grep -q 'no shellcheck-py hook block' "$T/sweep.err" && ok "cache_indented_config: an unreadable hook block turns the cache off" || bad "cache_indented_config: no report: $(head -3 "$T/sweep.err" | tr '\n' '|')"

cache_fixture; csweep
cp "$SPR" "$T/spr-copy.sh"; printf 'true\n' >> "$T/spr-copy.sh"
CSPR="$T/spr-copy.sh" csweep
want_linted cache_script_edit "${ALLSH[@]}"

cache_fixture; w scripts/zzc/f.sh '#!/usr/bin/env bash
echo FAILME
'; commit_case cache_failing; csweep; rc=$?
[ "$rc" -ne 0 ] && ok "cache_failed: the failing root fails the sweep" || bad "cache_failed: failing root passed (rc 0)"
csweep; rc=$?
[ "$rc" -ne 0 ] && ok "cache_failed_again: still failing on the second run" || bad "cache_failed_again: failing root passed from the cache (rc 0)"
want_linted cache_failed_again scripts/zzc/f.sh
fkey=$(grep -c -E '^[0-9a-f]{64}$' "$CACHE/clean.keys")
NSF=$(git ls-files '*.sh' | wc -l | tr -d ' ')
[ "$fkey" -lt "$NSF" ] && ok "cache_failed: the failing root is not recorded" || bad "cache_failed: $fkey keys recorded, the failing root is cached"
w scripts/zzc/f.sh '#!/usr/bin/env bash
echo fixed
'; csweep; rc=$?
[ "$rc" -eq 0 ] && ok "cache_fixed: rc 0 once the file is fixed" || bad "cache_fixed: want rc 0, got $rc"
want_linted cache_fixed scripts/zzc/f.sh
csweep
want_skipped cache_fixed_warm scripts/zzc/f.sh scripts/zzc/a.sh

corrupt_case() {
  local name=$1
  cache_fixture; csweep
  cp "$CACHE/clean.keys" "$T/clean.keys.good"
  corrupt_apply "$2"
  csweep; rc=$?
  [ "$rc" -eq 0 ] && ok "$name: rc 0" || bad "$name: want rc 0, got $rc"
  want_linted "$name" "${ALLSH[@]}"
  grep -q 'malformed' "$T/sweep.err" && ok "$name: the corrupt cache is reported" || bad "$name: no corrupt-cache report: $(head -3 "$T/sweep.err" | tr '\n' '|')"
}
corrupt_apply() {
  case "$1" in
    junk) printf 'not a cache\n\001\002junk\n' > "$CACHE/clean.keys" ;;
    tail) printf 'zz\n' >> "$CACHE/clean.keys" ;;
    short) head -c 60 "$T/clean.keys.good" > "$CACHE/clean.keys" ;;
    nul) printf 'shellcheck-result-cache v1\n\000\000\000\n' > "$CACHE/clean.keys" ;;
    nohdr) sed 1d "$T/clean.keys.good" > "$CACHE/clean.keys" ;;
    dir) rm -f "$CACHE/clean.keys"; mkdir "$CACHE/clean.keys" ;;
  esac
}
for c in junk tail short nul nohdr dir; do corrupt_case "cache_corrupt_$c" "$c"; done
cache_fixture; csweep; corrupt_apply junk; csweep; rc1=$?; csweep; rc2=$?
[ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ] && ok "cache_selfheal: both sweeps exit 0" || bad "cache_selfheal: rc $rc1 then $rc2"
want_skipped cache_selfheal "${ALLSH[@]}"

cache_fixture; csweep
git ls-files '*.sh' > "$T/clist"; : > "$T/stub.log"
STUB_LOG="$T/stub.log" PATH="$T/n4:$T/bin:$PATH" SHELLCHECK_RESULT_CACHE="$CACHE" bash "$SPR" --sweep "$T/clist" > "$T/sweep.out" 2> "$T/sweep.err"; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$T/stub.log" ] && ok "cache_all_hit: nothing is linted when every root hits" || bad "cache_all_hit: rc $rc, stub got: $(head -c 200 "$T/stub.log")"
grep -q 'nothing to lint' "$T/sweep.err" && ok "cache_all_hit: says nothing to lint" || bad "cache_all_hit: no report: $(head -3 "$T/sweep.err" | tr '\n' '|')"
[ "$(grep -c -E '^[0-9a-f]{64}$' "$CACHE/clean.keys")" -eq "$NSH" ] && ok "cache_all_hit: the cache keeps its keys" || bad "cache_all_hit: cache is: $(cat "$CACHE/clean.keys" | head -3 | tr '\n' '|')"

cache_fixture
: > "$T/stub.log"
STUB_LOG="$T/stub.log" PATH="$T/n4:$T/bin:$PATH" bash "$SPR" --sweep "$T/clist" > "$T/sweep.out" 2> "$T/sweep.err"; rc=$?
[ ! -e "$CACHE" ] && ok "cache_off: no cache directory unless SHELLCHECK_RESULT_CACHE is set" || bad "cache_off: a cache was written without the variable"
git ls-files > "$T/clist"
STUB_LOG="$T/stub.log" PATH="$T/n4:$T/bin:$PATH" SHELLCHECK_RESULT_CACHE="$CACHE" bash "$SPR" "$BASE" > "$T/sweep.out" 2> "$T/sweep.err"
[ ! -e "$CACHE" ] && ok "cache_run_all_path: an ALL FILES fallback never reads or writes the cache" || bad "cache_run_all_path: the ALL FILES fallback wrote a cache"
grep -q 'SHELLCHECK_RESULT_CACHE=' "$ROOT/scripts/ci/shellcheck-sweep-parity.sh" && ok "cache_parity: the parity sweep runs with the cache off" || bad "cache_parity: the parity script does not pin the cache off"

cache_fixture; CB=$(git rev-parse HEAD)
w scripts/zzc/lib/l.sh '#!/usr/bin/env bash
L=2
'; commit_case scope_edit_lib
dry() { bash "$SPR" --dry-run "$@" 2> /dev/null; }
out=$(dry "$CB")
printf '%s\n' "$out" | grep -Fxq scripts/zzc/lib/l.sh && printf '%s\n' "$out" | grep -Fxq scripts/zzc/c.sh \
  && ok "scope_closure: the closure scope lints the changed lib and its consumer" || bad "scope_closure: want l.sh and c.sh, got: $(printf '%s' "$out" | tr '\n' '|')"
out=$(dry --touched "$CB")
[ "${out%%$'\n'*}" = FILES ] && printf '%s\n' "$out" | grep -Fxq scripts/zzc/lib/l.sh && ! printf '%s\n' "$out" | grep -Fxq scripts/zzc/c.sh \
  && ok "scope_touched: the touched scope lints only the changed file, not its consumer" || bad "scope_touched: got: $(printf '%s' "$out" | tr '\n' '|')"
out=$(bash "$SPR" --touched --dry-run "$CB" 2> /dev/null)
[ "${out%%$'\n'*}" = FILES ] && ok "scope_flag_order: --touched is accepted ahead of --dry-run" || bad "scope_flag_order: got: $(printf '%s' "$out" | tr '\n' '|')"
GITHUB_ACTIONS=true bash "$SPR" --touched "$CB" > /dev/null 2> "$T/ga.err"; rc=$?
[ "$rc" -eq 2 ] && grep -q 'local-only' "$T/ga.err" && ok "scope_ci_refuses_touched: --touched exits 2 under GITHUB_ACTIONS" || bad "scope_ci_refuses_touched: rc $rc: $(cat "$T/ga.err")"
: > "$T/stub.log"
STUB_LOG="$T/stub.log" PATH="$T/n4:$T/bin:$PATH" bash "$SPR" --touched "$CB" > "$T/sweep.out" 2> "$T/sweep.err"; rc=$?
[ "$rc" -eq 0 ] && linted scripts/zzc/lib/l.sh && ! linted scripts/zzc/c.sh && ok "scope_touched_lint: the touched run hands only the changed file to the hook" || bad "scope_touched_lint: rc $rc, stub got: $(head -c 200 "$T/stub.log")"
w scripts/zzc/notes.txt 'plain text
'; commit_case scope_nonshell_only
out=$(bash "$SPR" --dry-run --touched "$(git rev-parse HEAD~1)" 2> /dev/null)
[ "$out" = FILES ] && ok "scope_touched_nonshell: a PR touching no shell file lints nothing" || bad "scope_touched_nonshell: got: $(printf '%s' "$out" | tr '\n' '|')"

cache_fixture; CB=$(git rev-parse HEAD)
w scripts/zzc/a.sh '#!/usr/bin/env bash
echo a2
'; commit_case range_edit_a
rsweep() { : > "$T/stub.log"; STUB_LOG="$T/stub.log" PATH="$T/n4:$T/bin:$PATH" SHELLCHECK_RESULT_CACHE="$CACHE" bash "$SPR" "$@" > "$T/sweep.out" 2> "$T/sweep.err"; }
rsweep "$CB"; rc=$?
[ "$rc" -eq 0 ] && linted scripts/zzc/a.sh && ok "cache_range_cold: the first range run lints the changed file" || bad "cache_range_cold: rc $rc, stub got: $(head -c 200 "$T/stub.log")"
[ "$(grep -c -E '^[0-9a-f]{64}$' "$CACHE/clean.keys" 2> /dev/null)" -ge 1 ] && ok "cache_range_written: the range run saved clean keys" || bad "cache_range_written: cache is: $(head -3 "$CACHE/clean.keys" 2>&1 | tr '\n' '|')"
rsweep "$CB"; rc=$?
[ "$rc" -eq 0 ] && ! linted scripts/zzc/a.sh && grep -q 'result cache skipped' "$T/sweep.err" && ok "cache_range_hit: the second range run skips the clean root" || bad "cache_range_hit: rc $rc, stub got: $(head -c 200 "$T/stub.log"), err: $(head -3 "$T/sweep.err" | tr '\n' '|')"
w scripts/zzc/a.sh '#!/usr/bin/env bash
echo a3
'; commit_case range_edit_a_again
rsweep "$CB"
linted scripts/zzc/a.sh && ok "cache_range_miss: an edited root is linted again" || bad "cache_range_miss: edited root hit a stale cache"
rsweep --touched "$CB"; rc=$?
[ "$rc" -eq 0 ] && ! linted scripts/zzc/a.sh && ok "cache_touched_hit: the touched scope shares the cache" || bad "cache_touched_hit: rc $rc, stub got: $(head -c 200 "$T/stub.log")"

cache_fixture; CB=$(git rev-parse HEAD)
w scripts/zzc/b.sh '#!/usr/bin/env bash
echo b2
'; commit_case union_edit_b
FOREIGN=$(printf 'f%.0s' $(seq 1 64))
mkdir -p "$CACHE"; printf 'shellcheck-result-cache v1\n%s\n' "$FOREIGN" > "$CACHE/clean.keys"
rsweep "$CB"; rc=$?
grep -Fxq "$FOREIGN" "$CACHE/clean.keys" && [ "$(grep -c -E '^[0-9a-f]{64}$' "$CACHE/clean.keys")" -ge 2 ] \
  && ok "cache_union: a foreign key survives and this run's keys are added" || bad "cache_union: rc $rc, cache is: $(cat "$CACHE/clean.keys" | tr '\n' '|')"
rm -rf "$CACHE"
( rsweep "$CB" ) & ( sleep 0.2; STUB_LOG="$T/stub2.log" PATH="$T/n4:$T/bin:$PATH" SHELLCHECK_RESULT_CACHE="$CACHE" bash "$SPR" --sweep "$T/clist" > "$T/sweep2.out" 2> "$T/sweep2.err" ) &
wait
awk 'NR == 1 { exit ($0 != "shellcheck-result-cache v1") } length($0) != 64 || $0 ~ /[^0-9a-f]/ { exit 1 }' "$CACHE/clean.keys" \
  && ok "cache_concurrent: two overlapping saves leave a well-formed cache" || bad "cache_concurrent: malformed cache: $(head -3 "$CACHE/clean.keys" | tr '\n' '|')"
[ ! -e "$CACHE/clean.keys.lock.d" ] && ok "cache_lock_released: no lock directory is left behind" || bad "cache_lock_released: a stale lock directory remains"

nbins() { local P="$T/plan.jobs"; rm -rf "$P"; SHELLCHECK_RANGE_KEEP_PLAN="$P" "$@" > /dev/null 2>&1 || :; local n=0 b; for b in "$P"/bin.[0-9]*; do case "$b" in *.out | *.rc) ;; *) [ -f "$b" ] && n=$((n + 1)) ;; esac; done; echo "$n"; }
cache_fixture; git ls-files '*.sh' > "$T/clist"
rm -rf "$CACHE"
unset SHELLCHECK_RANGE_JOBS
mkdir -p "$T/peak"; cat > "$T/peak/pre-commit" <<'STUB'
#!/usr/bin/env bash
: > "$PEAK/in.$$"
for ((i = 0; i < 20; i++)); do
  set -- "$PEAK"/in.*
  [ $# -lt 2 ] || { : > "$PEAK/overlap"; break; }
  [ -e "$PEAK/overlap" ] && break
  sleep 0.1
done
rm -f "$PEAK/in.$$"
STUB
chmod +x "$T/peak/pre-commit"
peak() { rm -rf "$T/pk"; mkdir -p "$T/pk"; PEAK="$T/pk" PATH="$T/peak:$T/n4:$PATH" bash "$SPR" --sweep "$T/clist" > /dev/null 2>&1; if [ -e "$T/pk/overlap" ]; then echo 2; else echo 1; fi; }
c_default=$(STUB_LOG="$T/stub.log" PATH="$T/n4:$T/bin:$PATH" nbins bash "$SPR" --sweep "$T/clist")
p_default=$(peak)
p_one=$(SHELLCHECK_RANGE_JOBS=1 peak)
p_junk=$(SHELLCHECK_RANGE_JOBS=bogus peak)
p_ci=$(GITHUB_ACTIONS=true peak)
c_four=$(SHELLCHECK_RANGE_JOBS=4 STUB_LOG="$T/stub.log" PATH="$T/n4:$T/bin:$PATH" nbins bash "$SPR" --sweep "$T/clist")
[ "$c_default" -eq 2 ] && [ "$c_four" -gt 2 ] && [ "$p_default" = 1 ] && [ "$p_one" = 1 ] && [ "$p_junk" = 1 ] && [ "$p_ci" = 2 ] \
  && ok "jobs_cap: two bins run one at a time locally and together under CI; SHELLCHECK_RANGE_JOBS raises the bin cap" || bad "jobs_cap: bins default=$c_default four=$c_four peak default=$p_default one=$p_one junk=$p_junk ci=$p_ci"
export SHELLCHECK_RANGE_JOBS=2

step=$(awk '/^      - name: shellcheck \(PR range\)$/ { f = 1; print; next } f && /^      - / { exit } f' "$ROOT/.github/workflows/ci.yml")
printf '%s\n' "$step" | grep -Fxq '          PREPUBLISH_SHELLCHECK_SCOPE: closure' && ! printf '%s\n' "$step" | grep -q -e '--touched' \
  && ok "ci_closure_gate: the PR-range lint step pins the closure scope and never passes --touched" || bad "ci_closure_gate: step is: $(printf '%s' "$step" | head -8 | tr '\n' '|')"

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2
exit 1
