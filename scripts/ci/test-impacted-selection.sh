#!/usr/bin/env bash
# selector: tree-scan
# scripts/ci/test-impacted-selection.sh — scripts/ci/impacted-selection.sh:
# the BASE-sourced full-vs-impacted verdict every PR shell-unit
# shard and the aggregator print as their manifest header.
#
# Each case runs a COPY of the script inside a throwaway git repo whose
# refs/remotes/origin/main plays the default branch:
#
#   IS1  a PR touching a trust path          -> mode full, reason trust-path
#   IS2  a PR touching a plain script        -> mode impacted, its suite selected
#   IS3  a docs-only PR                      -> mode impacted, NO suite line
#   IS4  a base that predates the selector   -> mode full (base-predates-selector)
#   IS5  a base not on origin/main (H1)      -> mode full (base-off-default)
#   IS6  no base (push / schedule / non-main) -> mode full (no-base)
#   IS7  the selector line is the BASE blob of impacted-suites.sh
#   IS8  the selector runs from the BASE: a head that guts impacted-suites.sh
#        (outside this fixture's trust list) still gets the base's selection
#   IS9  an unresolvable head is rc 2, never a verdict
#   IS11 a PR that only ADDS an unreferenced file selects the `# selector:
#        tree-scan` suite; an unmarked suite is not selected
#   IS12 a PR that deletes a file selects it
#   IS13 a PR that renames a file selects it
#   IS14 a PR that only modifies an existing file does not select it
#   IS15 lint: a suite that walks the real tree without the marker is flagged
#   IS18 an allowlisted suite's narrow-regex walk still fails; wide-only is exempt
#   IS19 a missing / unflagged / marked / reasonless allowlist entry fails
#   IS20 a lowercase or quote-split uninstall caller selects the callers suite
#   IS21 a template root file edit selects test-vault-git.sh
#   IS22 a suite naming a changed script by its stem, without .sh, is selected
#   IS15b a planted unmarked tree-walking suite is flagged by the real walk list
#   IS23 a hooks-only PR (the real trust list, run 39384886008's diff) is full
#        outside SUITE_TIER_MODE=pr
#   IS24 the same PR under SUITE_TIER_MODE=pr is impacted, its suite selected
#   IS25 a selector-integrity path is full under every tier mode
#   IS27 a one-line edit to a user docs page or a site page selects the docs
#        suites that scan pages; a scripts/ edit selects neither
#
# Platform guard: bash-only; git + tar, Linux CI is the caller.
#
# Usage: bash scripts/ci/test-impacted-selection.sh
# Exit codes: 0 — all cases passed; 1 — at least one failed.
set -uo pipefail

# shellcheck source=run-shell-tests-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/run-shell-tests-fixture.sh"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$RST_FIXTURE_DIR/../lib/fixture-tempdir.sh"

SRC_ROOT="$(cd "$RST_FIXTURE_DIR/../.." && pwd)"
SEL_SRC="$SRC_ROOT/scripts/ci/impacted-selection.sh"
if [ ! -f "$SEL_SRC" ]; then
  fail "impacted-selection.sh not found at $SEL_SRC"
  rst_tally
fi

SB="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$SB" "$SUITE_LOCK_SANDBOX"' EXIT
(
  fixture_enter_git_init_dir "$SB" || exit 1
  git init -q
  git config user.email t@e
  git config user.name t
) || exit 1
g() { git -C "$SB" "$@"; }

mkdir -p "$SB/scripts/ci" "$SB/scripts/cr" "$SB/scripts/tools" "$SB/docs"
printf '# tool\n' > "$SB/scripts/tools/foo.sh"
printf '#!/usr/bin/env bash\n# drives tools/foo.sh\nexit 0\n' > "$SB/scripts/test-foo.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SB/scripts/test-bar.sh"
printf '#!/usr/bin/env bash\n# selector: tree-scan\nexit 0\n' > "$SB/scripts/test-tree.sh"
printf '# doc\n' > "$SB/docs/note.md"
mkdir -p "$SB/templates/luna-second-brain/scripts"
printf '# tpl\n' > "$SB/templates/luna-second-brain/scripts/setup.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SB/templates/luna-second-brain/scripts/test-vault-git.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SB/scripts/test-uninstall-real-home-callers.sh"
printf '# hook\n' > "$SB/scripts/tools/guard-thing.sh"
printf '#!/usr/bin/env bash\nguard_rc guard-thing "x"\nexit 0\n' > "$SB/scripts/test-guard-stem.sh"
printf '# ignore\n' > "$SB/templates/luna-second-brain/.gitignore"
printf '# readme\n' > "$SB/templates/luna-second-brain/README.md"
g add -A; g commit -q -m "chore: pre-selector"
PRE=$(g rev-parse HEAD)

cp "$SEL_SRC" "$SB/scripts/ci/impacted-selection.sh"
cp "$SRC_ROOT/scripts/cr/impacted-suites.sh" "$SB/scripts/cr/impacted-suites.sh"
cp "$SRC_ROOT/scripts/cr/anchor-handoff.sh" "$SB/scripts/cr/anchor-handoff.sh"
printf '# fixture trust list\n\n^scripts/ci/\n' > "$SB/scripts/ci/ci-trust-paths.txt"
g add -A; g commit -q -m "chore: selector"
BASE=$(g rev-parse HEAD)
g update-ref refs/remotes/origin/main "$BASE"
SEL="$SB/scripts/ci/impacted-selection.sh"

branch() {
  g checkout -q -B "$1" "$BASE"
  printf '%s\n' "$3" >> "$SB/$2"
  g commit -q -am "change $2"
  g rev-parse HEAD
}
H_TRUST=$(branch trust scripts/ci/ci-trust-paths.txt '# edit')
H_CODE=$(branch code scripts/tools/foo.sh '# edit')
H_DOCS=$(branch docs docs/note.md '# edit')
g checkout -q -B gut "$BASE"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SB/scripts/cr/impacted-suites.sh"
printf '# edit\n' >> "$SB/scripts/tools/foo.sh"
g commit -q -am "gut the selector"
H_GUT=$(g rev-parse HEAD)
OFF=$(branch off docs/note.md '# unmerged')
g checkout -q -B onoff "$OFF"
printf '# edit\n' >> "$SB/scripts/tools/foo.sh"
g commit -q -am "code on off"
H_ONOFF=$(g rev-parse HEAD)
g checkout -q -B added "$BASE"
printf '# new\n' > "$SB/scripts/tools/brand-new.sh"
g add -A; g commit -q -m "add an unreferenced file"
H_ADD=$(g rev-parse HEAD)
g checkout -q -B deleted "$BASE"
g rm -q "$SB/scripts/tools/foo.sh"
g commit -q -m "delete a file"
H_DEL=$(g rev-parse HEAD)
g checkout -q -B renamed "$BASE"
g mv "$SB/scripts/tools/foo.sh" "$SB/scripts/tools/foo2.sh"
g commit -q -m "rename a file"
H_REN=$(g rev-parse HEAD)
g checkout -q -B typed "$BASE"
rm -f "$SB/scripts/tools/foo.sh"
ln -s ../test-bar.sh "$SB/scripts/tools/foo.sh"
g commit -q -am "typechange a file"
H_TYP=$(g rev-parse HEAD)
g checkout -q -B tpl "$BASE"
printf '# edit\n' >> "$SB/templates/luna-second-brain/scripts/setup.sh"
g commit -q -am "edit a template script"
H_TPL=$(g rev-parse HEAD)
g checkout -q -B lcps "$BASE"
UN_A=HIMMEL; UN_B=_UNINSTALL_; UN_C=REAL_HOME
UN_LOWER=$(printf '%s%s%s' "$UN_A" "$UN_B" "$UN_C" | tr '[:upper:]' '[:lower:]')
# shellcheck disable=SC2016  # the planted text keeps a literal $env:
printf '$env:%s = 1\n' "$UN_LOWER" > "$SB/scripts/tools/caller.ps1"
g add -A; g commit -q -m "lowercase ps1 caller"
H_LCPS=$(g rev-parse HEAD)
g checkout -q -B qsplit "$BASE"
printf 'export %s""%s%s=1\n' "$UN_A" "$UN_B" "$UN_C" > "$SB/scripts/tools/split.sh"
g add -A; g commit -q -m "quote-split caller"
H_QSPLIT=$(g rev-parse HEAD)
g checkout -q -B contsplit "$BASE"
printf 'export %s%s\\\n%s=1\n' "$UN_A" "$UN_B" "$UN_C" > "$SB/scripts/tools/cont.sh"
g add -A; g commit -q -m "continuation-split caller"
H_CONT=$(g rev-parse HEAD)
H_STEM=$(branch stem scripts/tools/guard-thing.sh '# edit')
H_TPLGI=$(branch tplgi templates/luna-second-brain/.gitignore '# edit')
H_TPLRM=$(branch tplrm templates/luna-second-brain/README.md '# edit')
g checkout -q "$BASE" 2>/dev/null

sel() { (cd "$SB" && env -u SUITE_TIER_MODE bash "$SEL" "$@" 2>&1); }

out=$(sel "$BASE" "$H_TRUST"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full' \
   && grepq "$out" -x 'reason trust-path: scripts/ci/ci-trust-paths.txt' \
   && ! grepq "$out" '^suite '; then
  pass "IS1: a trust-path PR gets the FULL sweep"
else fail "IS1: rc=$rc out: $out"; fi

out=$(sel "$BASE" "$H_CODE"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' \
   && grepq "$out" -x 'suite scripts/test-foo.sh' \
   && ! grepq "$out" -x 'suite scripts/test-bar.sh' \
   && grepq "$out" -x 'changed scripts/tools/foo.sh' \
   && grepq "$out" -x "base $BASE" && grepq "$out" -x "head $H_CODE"; then
  pass "IS2: a plain-script PR is impacted and selects only its suite"
else fail "IS2: rc=$rc out: $out"; fi

out=$(sel "$BASE" "$H_DOCS"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' && ! grepq "$out" '^suite '; then
  pass "IS3: a docs-only PR is impacted with an empty selection"
else fail "IS3: rc=$rc out: $out"; fi

out=$(sel "$PRE" "$H_CODE"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full' && grepq "$out" -x 'reason base-predates-selector'; then
  pass "IS4: a base without the selector -> full"
else fail "IS4: rc=$rc out: $out"; fi

out=$(sel "$OFF" "$H_ONOFF"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full' && grepq "$out" '^reason base-off-default: '; then
  pass "IS5: a base that is not on origin/main -> full (H1)"
else fail "IS5: rc=$rc out: $out"; fi

out=$(sel '' "$H_CODE"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full' && grepq "$out" '^reason no-base' \
   && grepq "$out" -x 'base -'; then
  pass "IS6: no base -> full"
else fail "IS6: rc=$rc out: $out"; fi

blob=$(g rev-parse "$BASE:scripts/cr/impacted-suites.sh")
out=$(sel "$BASE" "$H_CODE")
if grepq "$out" -x "selector $blob"; then
  pass "IS7: the selector line is the base blob of impacted-suites.sh"
else fail "IS7: want selector $blob, out: $out"; fi

out=$(sel "$BASE" "$H_GUT"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' && grepq "$out" -x 'suite scripts/test-foo.sh'; then
  pass "IS8: a gutted head selector is ignored; the BASE copy selects"
else fail "IS8: rc=$rc out: $out"; fi

out=$(sel "$BASE" nope-not-a-ref); rc=$?
if [ "$rc" -eq 2 ] && ! grepq "$out" '^mode '; then
  pass "IS9: an unresolvable head is rc 2 with no verdict"
else fail "IS9: rc=$rc out: $out"; fi

n=0
for name in 'scripts/ci/we"ird.sh' 'scripts/ci/back\slash.sh' $'scripts/ci/ta\tb.sh'; do
  n=$((n + 1))
  g checkout -q -B "quoted$n" "$BASE"
  printf '# x\n' > "$SB/$name"
  g add -A; g commit -q -m "quoted trust name $n"
  hq=$(g rev-parse HEAD)
  out=$(sel "$BASE" "$hq"); rc=$?
  if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full' && grepq "$out" '^reason trust-path: scripts/ci/'; then
    pass "IS10.$n: a trust-path name git would C-quote still forces the FULL sweep"
  else fail "IS10.$n: rc=$rc out: $out"; fi
done
g checkout -q "$BASE" 2>/dev/null

SHIM_MK="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$SB" "$SUITE_LOCK_SANDBOX" "$SHIM_MK"' EXIT
# shellcheck disable=SC2016  # the shim body keeps its $vars literal
printf '#!/usr/bin/env bash\nd="$(%s "$@")" || exit $?\nmkdir "$d/hits.z" || exit 1\nprintf "%%s\\n" "$d"\n' "$(command -v mktemp)" > "$SHIM_MK/mktemp"
chmod +x "$SHIM_MK/mktemp"
out=$(cd "$SB" && PATH="$SHIM_MK:$PATH" bash "$SEL" "$BASE" "$H_TRUST" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full' && grepq "$out" '^reason trust-match-failed'; then
  pass "IS10b: a trust-match output that cannot open fails CLOSED (full sweep)"
else fail "IS10b: rc=$rc out: $out"; fi
out=$(cd "$SB" && PATH="$SHIM_MK:$PATH" bash "$SEL" "$BASE" "$H_CODE" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full' && grepq "$out" '^reason trust-match-failed'; then
  pass "IS10b: the same open failure on a non-trust PR is full too, never impacted"
else fail "IS10b (non-trust): rc=$rc out: $out"; fi

out=$(sel "$BASE" "$H_ADD"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' \
   && grepq "$out" -x 'suite scripts/test-tree.sh' \
   && ! grepq "$out" -x 'suite scripts/test-bar.sh'; then
  pass "IS11: an added file selects the tree-scan suite, not an unmarked one"
else fail "IS11: rc=$rc out: $out"; fi

out=$(sel "$BASE" "$H_DEL"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'suite scripts/test-tree.sh'; then
  pass "IS12: a deleted file selects the tree-scan suite"
else fail "IS12: rc=$rc out: $out"; fi

out=$(sel "$BASE" "$H_REN"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'suite scripts/test-tree.sh'; then
  pass "IS13: a renamed file selects the tree-scan suite"
else fail "IS13: rc=$rc out: $out"; fi

out=$(sel "$BASE" "$H_CODE"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' \
   && ! grepq "$out" -x 'suite scripts/test-tree.sh'; then
  pass "IS14: a content-only edit does not select the tree-scan suite"
else fail "IS14: rc=$rc out: $out"; fi

out=$(sel "$BASE" "$H_TYP"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'suite scripts/test-tree.sh'; then
  pass "IS16: a typechange selects the tree-scan suite"
else fail "IS16: rc=$rc out: $out"; fi

out=$(sel "$BASE" "$H_TPL"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' \
   && grepq "$out" -x 'suite templates/luna-second-brain/scripts/test-vault-git.sh' \
   && ! grepq "$out" -x 'suite scripts/test-bar.sh'; then
  pass "IS17: a template script edit selects test-vault-git.sh"
else fail "IS17: rc=$rc out: $out"; fi

for pair in "lowercase .ps1 caller:$H_LCPS" "quote-split name:$H_QSPLIT" "continuation-split name:$H_CONT"; do
  out=$(sel "$BASE" "${pair##*:}"); rc=$?
  if [ "$rc" -eq 0 ] && grepq "$out" -x 'suite scripts/test-uninstall-real-home-callers.sh'; then
    pass "IS20: a ${pair%%:*} selects the uninstall callers suite"
  else fail "IS20: ${pair%%:*}: rc=$rc out: $out"; fi
done
for pair in ".gitignore:$H_TPLGI" "README.md:$H_TPLRM"; do
  out=$(sel "$BASE" "${pair##*:}"); rc=$?
  if [ "$rc" -eq 0 ] && grepq "$out" -x 'suite templates/luna-second-brain/scripts/test-vault-git.sh'; then
    pass "IS21: a template ${pair%%:*} edit selects test-vault-git.sh"
  else fail "IS21: ${pair%%:*}: rc=$rc out: $out"; fi
done

out=$(sel "$BASE" "$H_STEM"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'suite scripts/test-guard-stem.sh'; then
  pass "IS22: a suite naming a changed script without .sh is selected"
else fail "IS22: rc=$rc out: $out"; fi

IS15_NARROW='\$\{?(REPO|REPO_ROOT|SRC_ROOT)\}?|, *repo\b'
IS15_WIDE='\$\{?[A-Za-z_]*(repo|root)[A-Za-z_0-9]*\}?|, *repo\b'

is15_walks() {
  grep -vE '^[[:space:]]*#' "$1" \
    | grep -E '(ls-files|ls-tree|find )' \
    | grep -vE 'ls-files -s|--error-unmatch' \
    | grep "$2" "$3" || true
}

is15_scan() {
  local root=$1 allow=$2 ts out=""
  while IFS= read -r ts; do
    [ -n "$ts" ] || continue
    if [ ! -r "$root/$ts" ]; then out="$out $ts(unreadable)"; continue; fi
    grep -qx '# selector: tree-scan' "$root/$ts" && continue
    if [ -n "$(is15_walks "$root/$ts" -E "$IS15_NARROW")" ]; then out="$out $ts"; continue; fi
    [ -n "$(is15_walks "$root/$ts" -iE "$IS15_WIDE")" ] || continue
    case " $(printf '%s\n' "$allow" | cut -d'|' -f1 | tr '\n' ' ') " in
      *" $ts "*) continue ;;
    esac
    out="$out $ts"
  done
  local p reason
  while IFS='|' read -r p reason; do
    [ -n "$p" ] || continue
    if [ ! -r "$root/$p" ]; then out="$out $p(stale:missing)"; continue; fi
    if grep -qx '# selector: tree-scan' "$root/$p"; then out="$out $p(stale:marked)"; continue; fi
    if [ -z "$reason" ]; then out="$out $p(no-reason)"; continue; fi
    if [ -z "$(is15_walks "$root/$p" -iE "$IS15_WIDE")" ]; then out="$out $p(stale:not-flagged)"; fi
  done <<< "$allow"
  printf '%s' "$out"
}

IS15_ALLOW='scripts/test-adopt.sh|real tree, cost-excluded (follow-up if a selector-miss row names it)
scripts/himmelctl/test/test-versioned-layout.sh|real tree, cost-excluded (follow-up if a selector-miss row names it)
scripts/hooks/test-gitattributes-no-driver.sh|real tree, selected by the changed-suite name match, runs 0.01 s (not cost-excluded)
scripts/test-uninstall-real-home-callers.sh|real tree, selected by the content_rules ERE in impacted-suites.sh (case- and quote/continuation-split tolerant)
scripts/cr/test-pr-check-run.sh|real tree, selected by the scripts/*.sh scan_roots row
scripts/test-check-plugin-drift.sh|real tree, selected by the *package.json scan_roots row
scripts/cr/test-pr-check-rounds.sh|fixture root, not the repo tree
scripts/hooks/test-block-unbounded-tmp-walk.sh|fixture payloads only, never walks the repo tree
scripts/handover/chief-kit/test-go.sh|fixture root, not the repo tree
scripts/handover/chief/test-chief-b.sh|fixture root, not the repo tree
scripts/handover/chief/test-chief.sh|fixture root, not the repo tree
scripts/handover/test-breadcrumb.sh|fixture root, not the repo tree
scripts/handover/test-queue-lock.sh|fixture root, not the repo tree
scripts/handover/test-move-renamed-dirs.sh|fixture root, not the repo tree
scripts/lanes/bench/scorecard/test-agg-burn.sh|fixture root, not the repo tree
scripts/lib/test-verify-judge-route-t3.sh|fixture root, not the repo tree
scripts/lib/test-worktree-owner.sh|fixture root, not the repo tree
scripts/release/test-tarball-vs-clone.sh|fixture root, not the repo tree
scripts/test-tmp-reap.sh|fixture root, not the repo tree
scripts/test-uninstall-b.sh|fixture root, not the repo tree
scripts/usage/test-correct-copies.sh|fixture root, not the repo tree
scripts/verify/test-live-receipt.sh|fixture root, not the repo tree'

is15_suites() {
  git -C "$1" ls-files -- 'scripts/**/test-*.sh' 'scripts/test-*.sh' \
    'templates/**/test-*.sh' 'marketplace/**/test-*.sh'
}

unmarked=""
if ! suite_list=$(is15_suites "$SRC_ROOT") || [ -z "$suite_list" ]; then
  unmarked=" (git ls-files failed or listed no suites)"
  suite_list=""
fi
unmarked="$unmarked$(is15_scan "$SRC_ROOT" "$IS15_ALLOW" <<< "$suite_list")"
if [ -z "$unmarked" ]; then
  pass "IS15: every suite that walks the real tree carries '# selector: tree-scan'"
else fail "IS15: tree-walking suite(s) without the marker:$unmarked"; fi

S15="$(fixture_mktemp_dir)" || exit 1
mkdir -p "$S15/scripts"
# shellcheck disable=SC2016  # the planted lines must keep a literal $REPO / $root
printf '%s\n' '#!/usr/bin/env bash' 'git -C "$REPO" ls-files' > "$S15/scripts/test-narrow.sh"
# shellcheck disable=SC2016
printf '%s\n' '#!/usr/bin/env bash' 'find "$root" -name x' > "$S15/scripts/test-wide.sh"
printf '%s\n' '#!/usr/bin/env bash' 'echo nothing' > "$S15/scripts/test-quiet.sh"

o=$(is15_scan "$S15" 'scripts/test-narrow.sh|planted' <<< 'scripts/test-narrow.sh')
case "$o" in
  *scripts/test-narrow.sh*) pass "IS18: a narrow-regex walk in an allowlisted suite still fails" ;;
  *) fail "IS18: allowlist hid a walk main's narrow regex catches: [$o]" ;;
esac

o=$(is15_scan "$S15" 'scripts/test-wide.sh|fixture root' <<< 'scripts/test-wide.sh')
if [ -z "$o" ]; then pass "IS18: a wide-only walk in an allowlisted suite is exempt"
else fail "IS18: wide-only allowlisted walk flagged: [$o]"; fi

o=$(is15_scan "$S15" 'scripts/test-gone.sh|stale
scripts/test-quiet.sh|no longer flagged
scripts/test-wide.sh|' <<< 'scripts/test-wide.sh')
case "$o" in
  *scripts/test-gone.sh*scripts/test-quiet.sh*scripts/test-wide.sh*)
    pass "IS19: a missing, unflagged or reasonless allowlist entry fails" ;;
  *) fail "IS19: stale allowlist entries not all caught: [$o]" ;;
esac
# shellcheck disable=SC2016
printf '%s\n' '#!/usr/bin/env bash' '# selector: tree-scan' 'find "$root" -name x' > "$S15/scripts/test-marked.sh"
o=$(is15_scan "$S15" 'scripts/test-marked.sh|marked but allowlisted' <<< 'scripts/test-marked.sh')
case "$o" in
  *'scripts/test-marked.sh(stale:marked)'*) pass "IS19: a marked allowlist entry is stale" ;;
  *) fail "IS19: marked allowlist entry not caught: [$o]" ;;
esac
rm -rf "$S15"

P15="$(fixture_mktemp_dir)" || exit 1
# shellcheck disable=SC2016  # the planted lines keep a literal $REPO
(
  cd "$P15" && git init -q && git config user.email t@e && git config user.name t \
    && mkdir -p scripts \
    && printf '%s\n' '#!/usr/bin/env bash' 'git -C "$REPO" ls-files' > scripts/test-planted.sh \
    && printf '%s\n' '#!/usr/bin/env bash' '# selector: tree-scan' 'git -C "$REPO" ls-files' > scripts/test-planted-marked.sh \
    && git add -A && git commit -q -m planted
) || exit 1
o=$(is15_scan "$P15" '' <<< "$(is15_suites "$P15")")
case "$o" in
  *scripts/test-planted.sh*) pass "IS15b: a planted unmarked tree-walking suite is flagged" ;;
  *) fail "IS15b: planted suite not flagged: [$o]" ;;
esac
case "$o" in
  *test-planted-marked.sh*) fail "IS15b: a marked planted suite was flagged: [$o]" ;;
  *) pass "IS15b: a marked planted suite is not flagged" ;;
esac
rm -rf "$P15"

TP="$(fixture_mktemp_dir)" || exit 1
HOOK=scripts/hooks/check-cr-marker-on-pr-create.sh
HOOK_T=scripts/hooks/test-check-cr-marker-on-pr-create.sh
(
  cd "$TP" && git init -q && git config user.email t@e && git config user.name t \
    && mkdir -p scripts/ci scripts/cr scripts/hooks \
    && cp "$SEL_SRC" scripts/ci/impacted-selection.sh \
    && cp "$SRC_ROOT/scripts/cr/impacted-suites.sh" "$SRC_ROOT/scripts/cr/anchor-handoff.sh" scripts/cr/ \
    && cp "$SRC_ROOT/scripts/ci/ci-trust-paths.txt" scripts/ci/ci-trust-paths.txt \
    && printf '# runner\n' > scripts/ci/run-shell-tests.sh \
    && printf '# hook\n' > "$HOOK" \
    && printf '#!/usr/bin/env bash\n# drives %s\nexit 0\n' "$HOOK" > "$HOOK_T" \
    && git add -A && git commit -q -m base && git update-ref refs/remotes/origin/main HEAD \
    && git checkout -q -b hook && printf '# edit\n' | tee -a "$HOOK" >> "$HOOK_T" \
    && git commit -q -am hook \
    && git checkout -q -b runner refs/remotes/origin/main \
    && printf '# edit\n' >> scripts/ci/run-shell-tests.sh && git commit -q -am runner
) || exit 1
TP_BASE=$(git -C "$TP" rev-parse refs/remotes/origin/main)
tsel() {
  if [ "$1" = - ]; then
    (cd "$TP" && env -u SUITE_TIER_MODE bash scripts/ci/impacted-selection.sh "$TP_BASE" "$2" 2>&1)
  else
    (cd "$TP" && SUITE_TIER_MODE="$1" bash scripts/ci/impacted-selection.sh "$TP_BASE" "$2" 2>&1)
  fi
}

for m in - fast all; do
  out=$(tsel "$m" hook); rc=$?
  if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full' \
     && grepq "$out" -x "reason trust-path: $HOOK"; then
    pass "IS23: a hooks-only PR is full under tier mode $m"
  else fail "IS23: tier mode $m: rc=$rc out: $out"; fi
done

out=$(tsel pr hook); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' \
   && grepq "$out" -x "suite $HOOK_T" && grepq "$out" -x "changed $HOOK"; then
  pass "IS24: a hooks-only PR under SUITE_TIER_MODE=pr is impacted and selects its suite"
else fail "IS24: rc=$rc out: $out"; fi

for m in - fast pr impacted; do
  out=$(tsel "$m" runner); rc=$?
  if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full' && ! grepq "$out" '^suite '; then
    pass "IS25: a run-shell-tests.sh PR is full under tier mode $m"
  else fail "IS25: tier mode $m: rc=$rc out: $out"; fi
done

out=$(tsel impacted hook); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' && grepq "$out" -x "reason trust-path-pr-tier: $HOOK" \
   && grepq "$out" -x 'tier pr' && grepq "$out" -x "suite $HOOK_T"; then
  pass "IS32: a non-selector trust-path PR under impacted is impacted plus tier pr, not full"
else fail "IS32: rc=$rc out: $out"; fi

out=$(tsel pr hook)
if ! grepq "$out" -x 'tier pr'; then pass "IS32b: pr mode prints no tier line (it is already the pr floor)"
else fail "IS32b: out: $out"; fi

(
  cd "$TP" && for f in plan-shards.sh suite-tiers.tsv ci-trust-paths.txt; do
         git checkout -q -b "sel-$f" refs/remotes/origin/main \
           && printf '# y\n' >> "scripts/ci/$f" && git add -A && git commit -q -m "edit $f" || exit 1
       done \
    && git checkout -q -b sel-ci refs/remotes/origin/main \
    && mkdir -p .github/workflows && printf '# y\n' > .github/workflows/ci.yml \
    && git add -A && git commit -q -m "edit ci.yml"
) || exit 1
for b in sel-plan-shards.sh sel-suite-tiers.tsv sel-ci-trust-paths.txt sel-ci; do
  out=$(tsel impacted "$b"); rc=$?
  if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full' && grepq "$out" '^reason selector-path: ' && ! grepq "$out" -x 'tier pr'; then
    pass "IS33: a $b edit (planner, tier list, trust list or workflow) stays FULL under impacted"
  else fail "IS33: $b: rc=$rc out: $out"; fi
done
rm -rf "$TP"

TS="$(fixture_mktemp_dir)" || exit 1
REAL_TAR="$(command -v tar)"
mkdir -p "$TS/early" "$TS/broken"
# shellcheck disable=SC2016  # the stub body is literal sh, expanded by the stub not here
printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = -f ] && exec "%s" "$@"; done\nexec <&-\nsleep 1\nexit 0\n' "$REAL_TAR" > "$TS/early/tar"
printf '#!/bin/sh\nexit 1\n' > "$TS/broken/tar"
chmod +x "$TS/early/tar" "$TS/broken/tar"
out=$(cd "$SB" && env -u SUITE_TIER_MODE PATH="$TS/early:$PATH" bash "$SEL" "$BASE" "$H_CODE" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' && ! grepq "$out" 'base-extract-failed'; then
  pass "IS26: a tar that stops reading early does not turn a good extraction into base-extract-failed"
else fail "IS26: rc=$rc out: $out"; fi
out=$(cd "$SB" && env -u SUITE_TIER_MODE PATH="$TS/broken:$PATH" bash "$SEL" "$BASE" "$H_CODE" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full' && grepq "$out" -x 'reason base-extract-failed'; then
  pass "IS26: a tar that really fails is still base-extract-failed"
else fail "IS26: broken tar: rc=$rc out: $out"; fi
rm -rf "$TS"

DP="$(fixture_mktemp_dir)" || exit 1
DT=scripts/docs/test-docs-dropped-terms.sh
DV=scripts/docs/test-docs-current-version.sh
if grep -qE 'troubleshooting\.md|hero\.html' "$SRC_ROOT/$DT" "$SRC_ROOT/$DV"; then
  fail "IS27: a docs suite names a fixture page, so the reference search selects it and IS27 proves nothing"
else pass "IS27: neither docs suite names a fixture page"; fi
(
  cd "$DP" && git init -q && git config user.email t@e && git config user.name t \
    && mkdir -p scripts/ci scripts/cr scripts/docs scripts/tools docs \
    && cp "$SEL_SRC" scripts/ci/impacted-selection.sh \
    && cp "$SRC_ROOT/scripts/cr/impacted-suites.sh" "$SRC_ROOT/scripts/cr/anchor-handoff.sh" scripts/cr/ \
    && printf '# fixture trust list\n\n^scripts/ci/\n' > scripts/ci/ci-trust-paths.txt \
    && cp "$SRC_ROOT/$DT" "$SRC_ROOT/$DV" scripts/docs/ \
    && cp "$SRC_ROOT/docs/troubleshooting.md" docs/troubleshooting.md \
    && mkdir -p site/src/trail && cp "$SRC_ROOT/site/src/trail/hero.html" site/src/trail/hero.html \
    && printf '# tool\n' > scripts/tools/foo.sh \
    && git add -A && git commit -q -m base && git update-ref refs/remotes/origin/main HEAD \
    && git checkout -q -b page \
    && awk 'NR == 3 { $0 = $0 " (edited)" } { print }' docs/troubleshooting.md > page.tmp \
    && mv page.tmp docs/troubleshooting.md && git commit -q -am page \
    && git checkout -q -b site refs/remotes/origin/main \
    && awk 'NR == 3 { $0 = $0 " (edited)" } { print }' site/src/trail/hero.html > page.tmp \
    && mv page.tmp site/src/trail/hero.html && git commit -q -am site \
    && git checkout -q -b script refs/remotes/origin/main \
    && printf '# edit\n' >> scripts/tools/foo.sh && git commit -q -am script
) || exit 1
DP_BASE=$(git -C "$DP" rev-parse refs/remotes/origin/main)
dsel() { (cd "$DP" && env -u SUITE_TIER_MODE bash scripts/ci/impacted-selection.sh "$DP_BASE" "$1" 2>&1); }

out=$(dsel page); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' \
   && grepq "$out" -x 'changed docs/troubleshooting.md' \
   && grepq "$out" -x "suite $DT" && grepq "$out" -x "suite $DV"; then
  pass "IS27: a one-line edit to a user docs page selects the docs suites that scan pages"
else fail "IS27: docs page: rc=$rc out: $out"; fi

out=$(dsel site); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' && grepq "$out" -x "suite $DT"; then
  pass "IS27: a one-line edit to a site page selects test-docs-dropped-terms.sh"
else fail "IS27: site page: rc=$rc out: $out"; fi

out=$(dsel script); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' \
   && ! grepq "$out" -x "suite $DT" && ! grepq "$out" -x "suite $DV"; then
  pass "IS27: a one-line edit outside the docs pages selects neither docs suite"
else fail "IS27: scripts edit: rc=$rc out: $out"; fi
rm -rf "$DP"

TB="$(fixture_mktemp_dir)" || exit 1
(
  cd "$TB" && git init -q && git config user.email t@e && git config user.name t \
    && mkdir -p scripts/ci scripts/cr scripts/tools/inv scripts/tools/new \
    && cp "$SEL_SRC" scripts/ci/impacted-selection.sh \
    && cp "$SRC_ROOT/scripts/cr/impacted-suites.sh" "$SRC_ROOT/scripts/cr/anchor-handoff.sh" scripts/cr/ \
    && printf '# fixture trust list\n\n^scripts/ci/\n' > scripts/ci/ci-trust-paths.txt \
    && printf 'scripts/test-inv.sh\t^scripts/tools/inv/\n' > scripts/ci/tree-invariant-suites.txt \
    && printf '# tool\n' > scripts/tools/inv/x.sh && printf '# tool\n' > scripts/tools/new/y.sh \
    && printf '#!/usr/bin/env bash\nexit 0\n' > scripts/test-inv.sh \
    && printf '#!/usr/bin/env bash\nexit 0\n' > scripts/test-newrow.sh \
    && git add -A && git commit -q -m base && git update-ref refs/remotes/origin/main HEAD \
    && git checkout -q -b delrow && : > scripts/ci/tree-invariant-suites.txt && printf '# edit\n' >> scripts/tools/inv/x.sh \
    && git commit -q -am "delete the row and touch its tree" \
    && git checkout -q -b newrow refs/remotes/origin/main \
    && printf 'scripts/test-inv.sh\t^scripts/tools/inv/\nscripts/test-newrow.sh\t^scripts/tools/new/\n' > scripts/ci/tree-invariant-suites.txt \
    && printf '# edit\n' >> scripts/tools/new/y.sh && git commit -q -am "add a row and touch its tree"
) || exit 1
TB_BASE=$(git -C "$TB" rev-parse refs/remotes/origin/main)
tsel() { (cd "$TB" && env SUITE_TIER_MODE=pr bash scripts/ci/impacted-selection.sh "$TB_BASE" "$1" 2>&1); }

out=$(tsel delrow); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' && grepq "$out" -x 'suite scripts/test-inv.sh'; then
  pass "IS28: a PR that deletes a manifest row and touches that row's tree still selects the suite, through the base extraction"
else fail "IS28: deleted row: rc=$rc out: $out"; fi

out=$(tsel newrow); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' && grepq "$out" -x 'suite scripts/test-newrow.sh'; then
  pass "IS28: a row the PR adds selects its suite, through the head read"
else fail "IS28: added row: rc=$rc out: $out"; fi
rm -rf "$TB"

MB="$(fixture_mktemp_dir)" || exit 1
(
  cd "$MB" && git init -q && git config user.email t@e && git config user.name t \
    && mkdir -p scripts/ci scripts/cr docs \
    && cp "$SEL_SRC" scripts/ci/impacted-selection.sh \
    && cp "$SRC_ROOT/scripts/cr/impacted-suites.sh" "$SRC_ROOT/scripts/cr/anchor-handoff.sh" scripts/cr/ \
    && printf '# fixture trust list\n\n^scripts/ci/\n' > scripts/ci/ci-trust-paths.txt \
    && printf '# doc\n' > docs/note.md && printf '# doc\n' > docs/other.md \
    && git add -A && git commit -q -m stale \
    && git branch stale && git branch pr-docs && git branch pr-trust && git branch pr-forge \
    && printf '# main moved\n' >> scripts/ci/ci-trust-paths.txt && git commit -q -am "main advances a trust path" \
    && git update-ref refs/remotes/origin/main HEAD \
    && git checkout -q pr-docs && printf '# edit\n' >> docs/note.md && git commit -q -am "docs" \
    && git checkout -q -b m-docs refs/remotes/origin/main && git merge -q --no-ff -m merge pr-docs \
    && git checkout -q pr-trust && printf '# edit\n' > scripts/ci/extra.txt && git add -A && git commit -q -m "trust" \
    && git checkout -q -b m-trust refs/remotes/origin/main && git merge -q --no-ff -m merge pr-trust \
    && git checkout -q pr-forge && printf '# forged\n' >> scripts/ci/ci-trust-paths.txt && git commit -q -am "forged parent" \
    && git checkout -q -b pr-forge-docs stale && printf '# edit\n' >> docs/note.md && git commit -q -am "docs" \
    && git checkout -q pr-forge && git merge -q --no-ff -m merge pr-forge-docs && git branch m-forge \
    && git checkout -q -b pr-oct stale && printf '# edit\n' >> docs/other.md && git commit -q -am "oct docs" \
    && git checkout -q -b m-oct refs/remotes/origin/main && git merge -q --no-ff -m merge pr-docs pr-oct
) || exit 1
MB_STALE=$(git -C "$MB" rev-parse stale)
msel() { (cd "$MB" && env -u SUITE_TIER_MODE bash scripts/ci/impacted-selection.sh "$MB_STALE" "$1" 2>&1); }

out=$(msel m-docs); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' && grepq "$out" -x 'changed docs/note.md' \
   && ! grepq "$out" -x 'changed scripts/ci/ci-trust-paths.txt'; then
  pass "IS29: a stale base with a merge head diffs against the merge's first parent"
else fail "IS29: stale base: rc=$rc out: $out"; fi

out=$(msel m-trust); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full' && grepq "$out" '^reason trust-path: '; then
  pass "IS29: a genuine trust-path PR behind a stale base is still full"
else fail "IS29: trust PR: rc=$rc out: $out"; fi

out=$(msel m-forge); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full'; then
  pass "IS29: a merge head whose first parent is off the default branch stays full"
else fail "IS29: forged parent: rc=$rc out: $out"; fi

out=$(msel m-oct); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode full'; then
  pass "IS29: an octopus merge head keeps the given base and stays full"
else fail "IS29: octopus: rc=$rc out: $out"; fi
rm -rf "$MB"

out=$(sel "$BASE" "$H_CODE"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'mode impacted' && ! grepq "$out" 'selector-error' \
   && [ ! -e "$SB/.git/impacted-memo" ]; then
  pass "IS30: a base copy without the lister inputs bypasses the memo and stays impacted"
else fail "IS30: bypass: rc=$rc out: $out"; fi

g checkout -q -B withlib "$BASE"
mkdir -p "$SB/scripts/lib"
cp "$SRC_ROOT/scripts/lib/review-default-base.sh" "$SB/scripts/lib/review-default-base.sh"
cp "$SRC_ROOT/scripts/ci/tree-invariant-suites.txt" "$SB/scripts/ci/tree-invariant-suites.txt"
g add -A; g commit -q -m "chore: base ships the lister inputs"
BASE2=$(g rev-parse HEAD)
g update-ref refs/remotes/origin/main "$BASE2"
printf '# edit\n' >> "$SB/scripts/tools/foo.sh"
g commit -q -am "change foo on the new base"
H_MEMO=$(g rev-parse HEAD)
out1=$(sel "$BASE2" "$H_MEMO"); rc1=$?
n_memo=$(find "$SB/.git/impacted-memo" -maxdepth 1 -type f 2>/dev/null | wc -l | tr -d ' ')
out2=$(sel "$BASE2" "$H_MEMO"); rc2=$?
if [ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ] && [ "$out1" = "$out2" ] && [ "$n_memo" = 1 ] \
   && grepq "$out1" -x 'mode impacted' && grepq "$out1" -x 'suite scripts/test-foo.sh'; then
  pass "IS31: a base that ships the lister inputs memoises its --shell listing and a hit gives the same verdict"
else fail "IS31: memo: rc=$rc1/$rc2 n=$n_memo out: $out1 / $out2"; fi

rst_tally
