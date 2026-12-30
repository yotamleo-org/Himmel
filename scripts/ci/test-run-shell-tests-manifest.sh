#!/usr/bin/env bash
# shellcheck disable=SC2016  # fixture suite bodies are single-quoted on purpose: their $vars must stay literal
# scripts/ci/test-run-shell-tests-manifest.sh — run-shell-tests.sh under
# SUITE_IMPACTED_FROM_BASE + SUITE_MANIFEST, end to end with
# scripts/ci/shard-manifest-verify.sh: what a PR's fixed shards and the
# shell-unit aggregator do on CI.
#
# A throwaway repo whose refs/remotes/origin/main is BASE, with a COPY of the
# runner, the selection script, a trust list and the selector committed there:
#
#   RM1  a code PR: only the impacted suite runs; the manifest says so; the
#        aggregator's verify passes
#   RM2  a trust-path PR: the FULL sweep runs (both suites)
#   RM3  a docs-only PR: rc 0, nothing runs, manifest + verify still green
#   RM4  the two env vars never reach a suite the runner starts
#   RM5  two shards: the union of their manifests verifies; dropping one
#        shard's `ran` line makes the verify refuse
#   RM6  a shard that records a listed suite as `notfound` is refused
#        (the aggregator's real `--list .` output is the check)
#
# Platform guard: bash-only; the shards run on Linux CI.
#
# Usage: bash scripts/ci/test-run-shell-tests-manifest.sh
# Exit codes: 0 — all cases passed; 1 — at least one failed.
set -uo pipefail

# shellcheck source=run-shell-tests-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/run-shell-tests-fixture.sh"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$RST_FIXTURE_DIR/../lib/fixture-tempdir.sh"

SRC_ROOT="$(cd "$RST_FIXTURE_DIR/../.." && pwd)"
SB="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$SB" "$SUITE_LOCK_SANDBOX"' EXIT
(
  fixture_enter_git_init_dir "$SB" || exit 1
  git init -q
  git config user.email t@e
  git config user.name t
) || exit 1
g() { git -C "$SB" "$@"; }

mkdir -p "$SB/scripts/ci" "$SB/scripts/lib" "$SB/scripts/cr" "$SB/scripts/tools" "$SB/docs" \
         "$SB/templates" "$SB/marketplace" "$SB/packaging"
cp "$RUNNER" "$SB/scripts/ci/run-shell-tests.sh"
cp "$SRC_ROOT/scripts/ci/impacted-selection.sh" "$SB/scripts/ci/impacted-selection.sh"
cp "$SRC_ROOT/scripts/cr/impacted-suites.sh" "$SB/scripts/cr/impacted-suites.sh"
cp "$SRC_ROOT/scripts/cr/anchor-handoff.sh" "$SB/scripts/cr/anchor-handoff.sh"
for lib in proc-tree.sh git-test-env.sh override-env.sh runtime-preflight.sh suite-semaphore.sh chokepoint-seam-guard.sh himmel-tmp.sh suite-bwrap.sh; do
  cp "$SRC_ROOT/scripts/lib/$lib" "$SB/scripts/lib/$lib"
done
printf '^scripts/ci/\n' > "$SB/scripts/ci/ci-trust-paths.txt"

RM_LOG="$SB/ran.log"
export RM_LOG
mksuite() {
  printf '#!/usr/bin/env bash\n# %s\necho "%s ${SUITE_MANIFEST-unset} ${SUITE_IMPACTED_FROM_BASE-unset}" >> "$RM_LOG"\nexit 0\n' \
    "$3" "$2" > "$SB/$1"
}
printf '# tool\n' > "$SB/scripts/tools/foo.sh"
mksuite scripts/test-foo.sh foo 'drives tools/foo.sh'
mksuite scripts/test-bar.sh bar 'drives nothing that changes'
printf '# doc\n' > "$SB/docs/note.md"
printf 'ran.log\nm/\n' > "$SB/.gitignore"
g add -A; g commit -q -m "chore: base"
BASE=$(g rev-parse HEAD)
g update-ref refs/remotes/origin/main "$BASE"

pr() {
  g checkout -q -B "$1" "$BASE"
  printf '# edit\n' >> "$SB/$2"
  g commit -q -am "change $2"
}
RUN="$SB/scripts/ci/run-shell-tests.sh"
VERIFY="$SRC_ROOT/scripts/ci/shard-manifest-verify.sh"

shard_run() {
  out=$(SUITE_IMPACTED_FROM_BASE="$BASE" SUITE_MANIFEST="$SB/m/manifest-shard$1.txt" \
        bash "$RUN" --scan-repo-of-script --shard "$1/$2" . 2>&1); rc=$?
}
aggregate() {
  (cd "$SB" && bash scripts/ci/impacted-selection.sh "$BASE" HEAD) > "$SB/sel.txt"
  bash "$RUN" --scan-repo-of-script --list . > "$SB/disc.txt" 2>&1
  vout=$(bash "$VERIFY" --dir "$SB/m" --shards "$1" --selection "$SB/sel.txt" \
         --discovered "$SB/disc.txt" 2>&1); vrc=$?
}
fresh() { rm -rf "$SB/m"; : > "$RM_LOG"; }

pr code scripts/tools/foo.sh; fresh
shard_run 1 1
ran=$(cut -d' ' -f1 "$RM_LOG")
if [ "$rc" -eq 0 ] && [ "$ran" = foo ]; then
  pass "RM1: a code PR runs only its impacted suite"
else fail "RM1: rc=$rc ran='$ran' out: $out"; fi
m=$(cat "$SB/m/manifest-shard1.txt" 2>/dev/null)
if grepq "$m" -x 'mode impacted' && grepq "$m" -x 'shard 1/1' \
   && grepq "$m" -x 'ran 0 scripts/test-foo.sh' && grepq "$m" -x 'skip scripts/test-bar.sh'; then
  pass "RM1: the manifest records the selection and each suite's fate"
else fail "RM1: manifest: $m"; fi
aggregate 1
if [ "$vrc" -eq 0 ]; then pass "RM1: the aggregator verifies it"; else fail "RM1: verify rc=$vrc: $vout"; fi

pr trust scripts/ci/ci-trust-paths.txt; fresh
shard_run 1 1
ran=$(cut -d' ' -f1 "$RM_LOG" | sort | tr '\n' ' ')
m=$(cat "$SB/m/manifest-shard1.txt" 2>/dev/null)
if [ "$rc" -eq 0 ] && [ "$ran" = "bar foo " ] && grepq "$m" -x 'mode full'; then
  pass "RM2: a trust-path PR runs the FULL sweep"
else fail "RM2: rc=$rc ran='$ran' out: $out manifest: $m"; fi
aggregate 1
if [ "$vrc" -eq 0 ]; then pass "RM2: the aggregator verifies the full sweep"; else fail "RM2: verify rc=$vrc: $vout"; fi

pr docs docs/note.md; fresh
shard_run 1 2; rc1=$rc
shard_run 2 2; rc2=$rc
if [ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ] && [ ! -s "$RM_LOG" ]; then
  pass "RM3: a docs-only PR is green on every shard and runs nothing"
else fail "RM3: rc=$rc1/$rc2 log: $(cat "$RM_LOG") out: $out"; fi
aggregate 2
if [ "$vrc" -eq 0 ]; then pass "RM3: the aggregator verifies the empty selection"; else fail "RM3: verify rc=$vrc: $vout"; fi

pr code2 scripts/tools/foo.sh; fresh
shard_run 1 1
if [ "$(cat "$RM_LOG")" = "foo unset unset" ]; then
  pass "RM4: neither env var reaches a suite"
else fail "RM4: suite saw: $(cat "$RM_LOG")"; fi

pr both scripts/tools/foo.sh
printf '# drives tools/foo.sh too\n' >> "$SB/scripts/test-bar.sh"
g commit -q -am "bar drives foo"; fresh
shard_run 1 2; rc1=$rc
shard_run 2 2; rc2=$rc
aggregate 2
if [ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ] && [ "$vrc" -eq 0 ] \
   && [ "$(cut -d' ' -f1 "$RM_LOG" | sort | tr '\n' ' ')" = "bar foo " ]; then
  pass "RM5: two shards split the selection and verify"
else fail "RM5: rc=$rc1/$rc2 vrc=$vrc: $vout log: $(cat "$RM_LOG")"; fi
for k in 1 2; do sed -i.bak '/^ran /d' "$SB/m/manifest-shard$k.txt"; rm -f "$SB/m/manifest-shard$k.txt.bak"; done
aggregate 2
if [ "$vrc" -eq 1 ] && grepq "$vout" 'never ran'; then
  pass "RM5: a shard that drops its ran lines is refused"
else fail "RM5: verify rc=$vrc: $vout"; fi

pr hide scripts/tools/foo.sh; fresh
shard_run 1 1
sed -i.bak 's#^ran 0 scripts/test-foo.sh$#notfound scripts/test-foo.sh#' "$SB/m/manifest-shard1.txt"
rm -f "$SB/m/manifest-shard1.txt.bak"
aggregate 1
if [ "$vrc" -eq 1 ] && grepq "$vout" 'scripts/test-foo.sh never ran.*discovery lists it'; then
  pass "RM6: a shard claiming notfound for a suite the runner lists is refused"
else fail "RM6: verify rc=$vrc: $vout"; fi

pr skipp scripts/ci/ci-trust-paths.txt
printf '#!/usr/bin/env bash\necho "SKIP: node_modules absent"\nexit 0\n' > "$SB/scripts/test-skippy.sh"
g add -A; g commit -q -m "add skippy"; fresh
out=$(FAIL_LOG_DIR="$SB/fl" SUITE_IMPACTED_FROM_BASE="$BASE" SUITE_MANIFEST="$SB/m/manifest-shard1.txt" \
      bash "$RUN" --scan-repo-of-script --shard 1/1 . 2>&1); rc=$?
sp=$(cat "$SB/fl/skip-passes.txt" 2>/dev/null)
if [ "$rc" -eq 0 ] && [ "$sp" = "scripts/test-skippy.sh" ]; then
  pass "RM8: a passing suite that printed SKIP is listed in skip-passes.txt, a plain pass is not"
else fail "RM8: rc=$rc skip-passes='$sp' out: $out"; fi
if grepq "$(cat "$SB/m/manifest-shard1.txt")" -x 'ran 0 scripts/test-skippy.sh'; then
  pass "RM8: the manifest line for the skip-pass is unchanged"
else fail "RM8: manifest: $(cat "$SB/m/manifest-shard1.txt")"; fi

g checkout -q -B base7 "$BASE"
printf '#!/usr/bin/env bash\n# reads docs/note.md\necho "doc" >> "$RM_LOG"\nexit 0\n' > "$SB/scripts/test-doc.sh"
g add -A; g commit -q -m "chore: base7"
BASE7=$(g rev-parse HEAD)
g update-ref refs/remotes/origin/main "$BASE7"
g checkout -q -B docs7 "$BASE7"
printf '# edit\n' >> "$SB/docs/note.md"
g commit -q -am "docs: edit note"
: > "$RM_LOG"; rm -rf "$SB/shard-manifest"
probe7=$(SUITE_TIER_MODE=fast SUITE_CHANGED_SINCE="$BASE7" SUITE_IMPACTED_FROM_BASE="$BASE7" \
         bash "$RUN" --scan-repo-of-script --list --shard 1/1 . 2>&1)
run7=$(SUITE_TIER_MODE=fast SUITE_CHANGED_SINCE="$BASE7" SUITE_IMPACTED_FROM_BASE="$BASE7" \
       SUITE_MANIFEST=shard-manifest/manifest-shard1.txt \
       bash "$RUN" --scan-repo-of-script --shard 1/1 . 2>&1); rc7=$?
if grepq "$probe7" '\[RUN \] scripts/test-doc.sh' && [ "$rc7" -eq 0 ] && [ "$(cat "$RM_LOG")" = doc ]; then
  pass "RM7: probe and run step (in-repo manifest) agree: the referencing suite is selected and runs"
else fail "RM7: probe: $probe7 -- run rc=$rc7 ran: $(cat "$RM_LOG") out: $run7"; fi
(cd "$SB" && bash scripts/ci/impacted-selection.sh "$BASE7" HEAD) > "$SB/sel.txt"
bash "$RUN" --scan-repo-of-script --list . > "$SB/disc.txt" 2>&1
vout=$(bash "$VERIFY" --dir "$SB/shard-manifest" --shards 1 --selection "$SB/sel.txt" \
       --discovered "$SB/disc.txt" 2>&1); vrc=$?
if [ "$vrc" -eq 0 ]; then pass "RM7: the aggregator verifies the docs-only shard"; else fail "RM7: verify rc=$vrc: $vout"; fi
rm -rf "$SB/shard-manifest"

g update-ref refs/remotes/origin/main "$BASE"
planned_run() {
  out=$(SUITE_IMPACTED_FROM_BASE="$BASE" SUITE_MANIFEST="$SB/m/manifest-shard1.txt" \
        SUITE_SELECTION_FILE="$SB/m/planned.txt" \
        bash "$RUN" --scan-repo-of-script --shard 1/1 . 2>&1); rc=$?
}
plan_for() {
  mkdir -p "$SB/m"
  (cd "$SB" && bash scripts/ci/impacted-selection.sh "$BASE" HEAD) \
    | sed 's#^suite scripts/test-foo.sh$#suite scripts/test-bar.sh#' > "$SB/m/planned.txt"
  [ -z "$1" ] || sed -i.bak "s/^head .*/head $1/" "$SB/m/planned.txt"
}
pr planned scripts/tools/foo.sh; fresh
plan_for ""
planned_run
if [ "$rc" -eq 0 ] && [ "$(cut -d' ' -f1 "$RM_LOG")" = bar ]; then
  pass "RM9: the shard runs the planned selection, not a second one"
else fail "RM9: rc=$rc ran: $(cat "$RM_LOG") out: $out"; fi
aggregate 1
if [ "$vrc" -eq 1 ]; then pass "RM9: the aggregator's own selection refuses a plan that differs"
else fail "RM9: verify rc=$vrc: $vout"; fi
fresh; plan_for "$BASE"
planned_run
if [ "$rc" -eq 0 ] && [ "$(cut -d' ' -f1 "$RM_LOG")" = foo ]; then
  pass "RM10: a selection made for another head is chosen again"
else fail "RM10: rc=$rc ran: $(cat "$RM_LOG") out: $out"; fi
fresh; plan_for ""
out=$(SUITE_MANIFEST="$SB/m/manifest-shard1.txt" SUITE_SELECTION_FILE="$SB/m/planned.txt" \
      bash "$RUN" --scan-repo-of-script --shard 1/1 . 2>&1); rc=$?
if grep -q '^foo' "$RM_LOG"; then
  pass "RM11: a run without a base takes no ready-made selection"
else fail "RM11: rc=$rc ran: $(cat "$RM_LOG") out: $out"; fi

rst_tally
