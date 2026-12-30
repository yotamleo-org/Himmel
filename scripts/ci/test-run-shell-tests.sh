#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false disable=SC2016
# selector: tree-scan
# scripts/ci/test-run-shell-tests.sh — hermetic test for run-shell-tests.sh.
#
# This file's expensive case groups live in sibling files so the
# sharded shell-unit job can place them independently — the
# sharder parallelises across FILES, so one 382s file was a hard floor on
# every shard count. The family, with the measured per-group wall clock that
# decided the cut:
#
#   test-run-shell-tests.sh                  Cases 1-15, 2267, 19, 22   ~18s
#   test-run-shell-tests-timing.sh           Cases 16, 20                41s
#   test-run-shell-tests-discovery.sh        Cases 18, 21                ~4s
#   test-run-shell-tests-rotation.sh         Case 17a-17f               111s
#   test-run-shell-tests-rotation-guards.sh  Case 17g-17j               114s
#   test-run-shell-tests-rotation-cursor.sh  Case 17k-17m               102s
#   test-run-shell-tests-ledger-fresh.sh     Case 22-fresh               ~97s
#   test-run-shell-tests-retry.sh            Cases 26-34                 ~58s
#
# (Case 22-fresh and Cases 26-34 moved out of this file, so what
# remains here is Cases 1-25, about 36s locally; the Case lists below keep their
# numbers, and each moved case's banner is unique to its new file.)
#
# No case was dropped, merged or renumbered: the six files' PASS lines still
# sum to the 193 this file alone printed before the split. Case 17 is the one
# case that spans more than one file (each sub-case drives a sandbox whose
# test-a.sh sleeps 25s, so the eleven of them were 327s of the 382s); every
# sub-case banner 17a..17m is still unique to exactly one file, and each of
# the three carries a header naming its siblings. Shared fixtures (the
# sandboxed lock/cursor, grepq, pass/fail, mk_rotate_sandbox, red-control)
# live in run-shell-tests-fixture.sh.
#
# Creates a mktemp sandbox with fake suites; asserts the cases the runner must
# honour:
#   1. all-pass sandbox (test-pass.sh only) → exit 0.
#   2. failing suite present (test-fail.sh) → exit 1.
#   3. --skip-extra test-skipme.sh → [SKIP], sentinel absent, exit 0.
#   4. --list <sandbox> lists-only, no sentinels, exit 0.
#   5. <sandbox> --list ≡ --list <sandbox> (same output, same exit 0).
#   6-10. scan-root grammar and discovery-failure cases: a
#       trailing-slash root, zero discovered suites, a masked discovery error
#       in either stage, and an all-skipped EXECUTION root.
#   11. path-specific slow-suite budgets vs an explicit SUITE_TIMEOUT,
#       plus the malformed-value fallback.
#   12/13. conditional-suite filter and SUITE_REQUIRE_TOOL
#       capability gating.
#   14. SUITE_TIER / SUITE_TIER_MODE: fast/extended/all filter
#       plus its exit-2 invalid-mode case and its composition with SKIP_LIST
#       and SUITE_REQUIRE_TOOL.
#   15. Docs-only fast lane: --changed-since + an all-docs diff
#       skips the whole corpus (ran=0 reported as a pass); a mixed or empty
#       diff leaves the fast lane inert.
#   2267. _suite_timeout_for's path-specific timeout table, asserted directly
#       against the function body rather than through a full run.
#   19. --pr <N> / SUITE_REPORT_PR: the runner posts its
#       after-report to a PR, and does not post when it must not.
#   22. --shard <i>/<n> partitions the run list.
#   27. SUITE_TIER_MODE=pr reads suite-tiers.tsv: a local suite runs only when
#       impacted, an unlisted suite runs, a quarantine failure does not fail the
#       run, in pr mode and in all mode (and unset) alike.
#   28. A session env leaked from the caller (WORKER_SESSION_*, HIMMEL_WORKER_*) never
#       reaches a suite; the runner-set HIMMEL_TEST_FIXTURE still does.
#
# Usage: bash scripts/ci/test-run-shell-tests.sh
#
# Exit codes: 0 — all cases passed; 1 — at least one failed.
#
# Every sandbox `mktemp -d` below is templated and checked —
# a failed allocation leaves the variable empty, is reported via `fail`, and
# the case body it would have populated is skipped instead of writing at "/".
set -uo pipefail

# shellcheck source=run-shell-tests-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/run-shell-tests-fixture.sh"
export HIMMEL_SUITE_SEMAPHORE_DIR="$SUITE_LOCK_SANDBOX/suite-semaphore"

echo "== Case 1: all-pass sandbox =="
sb1=$(mktemp -d "${TMPDIR:-/tmp}/rst-case1.XXXXXX") || { fail "1: mktemp failed"; sb1=""; }
if [ -n "$sb1" ]; then
mkdir -p "$sb1"
cat > "$sb1/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
set -uo pipefail
exit 0
SHEOF
chmod +x "$sb1/test-pass.sh"

out1=$(bash "$RUNNER" "$sb1" 2>&1)
rc1=$?
if [ "$rc1" -eq 0 ]; then
  pass "all-pass sandbox -> exit 0"
else
  fail "all-pass sandbox -> expected exit 0 got $rc1; output: $out1"
fi
rm -rf "$sb1"
fi

echo "== Case 1b: the closing counts, whole-suite skip and partial skip reach the ledger =="
counts="$SUITE_LOCK_SANDBOX/counts"
mkdir "$counts" || exit 1
printf '%s\n' 'echo "Results: 0 passed, 0 failed"' > "$counts/test-none.sh"
printf '%s\n' 'echo "pass=0 fail=0"' > "$counts/test-fields.sh"
printf '%s\n' 'echo "PASS: 0"; echo "FAIL: 0"' > "$counts/test-lines.sh"
printf '%s\n' 'echo "PASS: 0"; echo "SKIP: 0"; echo "FAIL: 0"' > "$counts/test-triple.sh"
printf '%s\n' 'echo "SKIP all — pre-commit not on PATH"' > "$counts/test-away.sh"
printf '%s\n' 'echo "test-footer.sh: SKIPPED — 0 cases ran (jq not on PATH)"' > "$counts/test-footer.sh"
printf '%s\n' 'trap "echo cleaned" EXIT' 'echo "Results: 0 passed, 0 failed"' > "$counts/test-cleanup.sh"
printf '%s\n' 'echo "SKIP optional tool"; echo "Results: 0 passed, 0 failed"' > "$counts/test-optional.sh"
printf '%s\n' 'echo "SKIP all"' > "$counts/test-bare.sh"
printf '%s\n' 'echo "SKIP all — "' > "$counts/test-dash.sh"
printf '%s\n' 'echo "Passed: 0"; echo "Failed: 0"' > "$counts/test-long.sh"
printf '%s\n' 'echo "child.sh: SKIPPED — 0 cases ran (no jq)"; echo "Results: 0 passed, 0 failed"' > "$counts/test-wrapper.sh"
printf '%s\n' 'echo "0 passed, 1 skipped, 0 failed"; echo "Expected 1 passed"' > "$counts/test-middle.sh"
printf '%s\n' 'echo "Results: passed 0, skipped 1, failed 0"' > "$counts/test-labels.sh"
printf '%s\n' 'echo "Results: 0 passed, 0 failed"' 'echo "Results: 10 / 11 passed, 0 failed, 1 skipped"; echo "SKIP all network cases"' > "$counts/test-some.sh"
printf '%s\n' '[ -f "$0.tried" ] || { touch "$0.tried"; exit 7; }' 'echo "SKIP optional tool"; echo "0 passed, 0 failed"' > "$counts/test-retry.sh"
printf '%s\n' '[ -f "$0.tried" ] || { touch "$0.tried"; exit 7; }' 'echo "0 passed, 0 failed"' > "$counts/test-again.sh"
printf '%s\n' 'echo "Results: 0 passed, 0 failed"' 'echo "---3 passed, 0 failed, 0 skipped ---"' > "$counts/test-glued.sh"
printf '%s\n' 'echo "Results: 0 passed, 0 failed"' 'echo "--- 3 passed ---"' > "$counts/test-framed.sh"
out=$(HIMMEL_SUITE_LEDGER="$counts/runs" SUITE_MANIFEST="$counts/manifest" FAIL_LOG_DIR="$counts/logs" bash "$RUNNER" "$counts" 2>&1)
rc=$?
grep -E 'test-(away|footer)\.sh' "$counts/runs"
skip_rc=$?
if [ "$rc" = 1 ] && grepq "$out" -x ' PASS: 3' && grepq "$out" -x ' FAIL: 14' && grepq "$out" -x ' SKIP: 2' &&
   grepq "$out" -F "[PASS] $counts/test-glued.sh " && grepq "$out" -F "[PASS] $counts/test-framed.sh " &&
   grepq "$out" -F "[SKIP] $counts/test-away.sh — ran no case: pre-commit not on PATH" &&
   grepq "$out" -F "[SKIP] $counts/test-footer.sh — ran no case: jq not on PATH" &&
   grepq "$out" -F "[PASS] $counts/test-some.sh " &&
   grep -qx 'test-some.sh' "$counts/logs/skip-passes.txt" &&
   grep -q '^none .*test-away\.sh$' "$counts/manifest" && grep -q '^none .*test-footer\.sh$' "$counts/manifest" && [ "$skip_rc" = 1 ]; then
  pass "1b: only a partial skip can pass, and a whole skip has no success receipt"
else
  fail "1b: wrong counts or skip accounting (rc=$rc): $out"
fi
for form in retry again; do
  if grepq "$out" -F "[FAIL] $counts/test-$form.sh (rc=7," &&
     grep -q "^ran 7 .*test-$form\\.sh$" "$counts/manifest" && grep -q "test-$form\\.sh.*\"rc\":7," "$counts/runs"; then
    pass "1b: $form preserves the first failure when the retry runs no cases"
  else
    fail "1b: $form lost the original exit code: $out"
  fi
done
for form in none fields lines triple cleanup optional bare dash long wrapper middle labels; do
  if grepq "$out" -F "[FAIL] $counts/test-$form.sh (rc=1," &&
     grep -q '^ran 1 .*test-'"$form"'\.sh$' "$counts/manifest" &&
     grep -q "test-$form\.sh.*\"rc\":1," "$counts/runs" &&
     grep -q 'ran no case' "$counts/logs/test-$form.sh.log"; then
    pass "1b: $form reports zero cases in the runner, manifest and ledger"
  else
    fail "1b: $form did not record the failure: $out"
  fi
done

echo "== Case 2: failing suite present =="
sb2=$(mktemp -d "${TMPDIR:-/tmp}/rst-case2.XXXXXX") || { fail "2: mktemp failed"; sb2=""; }
if [ -n "$sb2" ]; then
cat > "$sb2/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
cat > "$sb2/test-fail.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 1
SHEOF
chmod +x "$sb2/test-pass.sh" "$sb2/test-fail.sh"

out2=$(bash "$RUNNER" "$sb2" 2>&1)
rc2=$?
if [ "$rc2" -eq 1 ]; then
  pass "failing suite -> exit 1"
else
  fail "failing suite -> expected exit 1 got $rc2; output: $out2"
fi
rm -rf "$sb2"
fi

echo "== Case 3: --skip-extra suppresses skipme, exit 0 =="
sb3=$(mktemp -d "${TMPDIR:-/tmp}/rst-case3.XXXXXX") || { fail "3: mktemp failed"; sb3=""; }
if [ -n "$sb3" ]; then
cat > "$sb3/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
cat > "$sb3/test-skipme.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/skipme.sentinel"
exit 1
SHEOF
chmod +x "$sb3/test-pass.sh" "$sb3/test-skipme.sh"
sentinel3="$sb3/skipme.sentinel"

out3=$(bash "$RUNNER" "$sb3" --skip-extra test-skipme.sh 2>&1)
rc3=$?

if [ "$rc3" -eq 0 ]; then
  pass "--skip-extra: exit 0 when skipme is suppressed"
else
  fail "--skip-extra: expected exit 0 got $rc3; output: $out3"
fi

if [ ! -f "$sentinel3" ]; then
  pass "--skip-extra: sentinel absent (skipme not executed)"
else
  fail "--skip-extra: sentinel present — skipme ran despite being in skip list"
fi

if grepq "$out3" -F '[SKIP]'; then
  pass "--skip-extra: [SKIP] tag present in output"
else
  fail "--skip-extra: expected [SKIP] in output, got: $out3"
fi

rm -rf "$sb3"
fi

echo "== Case NV: a suite that reports no verdict is never counted as passed =="
sbnv=$(mktemp -d "${TMPDIR:-.}/rst-casenv.XXXXXX") || { fail "NV: mktemp failed"; sbnv=""; }
if [ -n "$sbnv" ]; then
printf '#!/usr/bin/env bash\nexit 0\n' > "$sbnv/test-pass.sh"
printf '#!/usr/bin/env bash\necho "SKIP: NO VERDICT: the parser"\n' > "$sbnv/test-noverdict.sh"
chmod +x "$sbnv/test-pass.sh" "$sbnv/test-noverdict.sh"
outnv=$(bash "$RUNNER" "$sbnv" 2>&1)
rcnv=$?
if [ "$rcnv" -eq 0 ] && grepq "$outnv" -F '[NO VERDICT]' && grepq "$outnv" -E '^ PASS: 1$' \
    && grepq "$outnv" -E '^ NO VERDICT: 1 ' && ! grepq "$outnv" -F 'OK: all ' \
    && grepq "$outnv" -F 'OK: no suite failed; 1 of 2 run suites passed'; then
  pass "NV: no verdict is listed apart from PASS and does not fail the run"
else
  fail "NV: rc=$rcnv output: $outnv"
fi
rm -rf "$sbnv"
fi
sbnf=$(mktemp -d "${TMPDIR:-.}/rst-casenf.XXXXXX") || { fail "NF: mktemp failed"; sbnf=""; }
if [ -n "$sbnf" ]; then
printf '#!/usr/bin/env bash\necho "SKIP: NO VERDICT: the parser"\nif [ ! -e "$0.ran" ]; then : > "$0.ran"; exit 1; fi\n' > "$sbnf/test-once.sh"
chmod +x "$sbnf/test-once.sh"
outnf=$(SUITE_FLAKE_LEDGER="$sbnf/flake.jsonl" SUITE_FLAKE_REPO_ID=nf bash "$RUNNER" "$sbnf" 2>&1)
rcnf=$?
if [ "$rcnf" -ne 0 ] && grepq "$outnf" -F '[RETRY-SKIP]' && grepq "$outnf" -E '^ FAIL: 1$' \
    && ! grepq "$outnf" -F '[NO VERDICT]' && ! grepq "$outnf" -F '[FLAKE]'; then
  pass "NF: a first failure stays a failure when the retry gives no verdict"
else
  fail "NF: rc=$rcnf output: $outnf"
fi
rm -rf "$sbnf"
fi
sbna=$(mktemp -d "${TMPDIR:-.}/rst-casena.XXXXXX") || { fail "NA: mktemp failed"; sbna=""; }
if [ -n "$sbna" ]; then
printf '#!/usr/bin/env bash\necho "SKIP: NO VERDICT: the parser"\n' > "$sbna/test-noverdict.sh"
chmod +x "$sbna/test-noverdict.sh"
outna=$(bash "$RUNNER" "$sbna" 2>&1)
rcna=$?
if [ "$rcna" -ne 0 ] && grepq "$outna" -F '[NO VERDICT]' && grepq "$outna" -F 'ERROR: no suite passed' \
    && ! grepq "$outna" -E '^OK:'; then
  pass "NA: a run in which no suite passed is not green"
else
  fail "NA: rc=$rcna output: $outna"
fi
rm -rf "$sbna"
fi

echo "== Case 4: --list <sandbox> lists only, no execution =="
sb4=$(mktemp -d "${TMPDIR:-/tmp}/rst-case4.XXXXXX") || { fail "4: mktemp failed"; sb4=""; }
if [ -n "$sb4" ]; then
cat > "$sb4/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
cat > "$sb4/test-skipme.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/list4.sentinel"
exit 0
SHEOF
chmod +x "$sb4/test-pass.sh" "$sb4/test-skipme.sh"
sentinel4="$sb4/list4.sentinel"

out4=$(bash "$RUNNER" --list "$sb4" 2>&1)
rc4=$?

if [ "$rc4" -eq 0 ]; then
  pass "--list <sandbox>: exit 0"
else
  fail "--list <sandbox>: expected exit 0 got $rc4"
fi

if [ ! -f "$sentinel4" ]; then
  pass "--list <sandbox>: no sentinel (nothing executed)"
else
  fail "--list <sandbox>: sentinel present — suite executed during --list mode"
fi

echo "== Case 5: <sandbox> --list ≡ --list <sandbox> =="
sentinel5="$sb4/list5.sentinel"

out5=$(bash "$RUNNER" "$sb4" --list 2>&1)
rc5=$?

if [ "$rc5" -eq 0 ]; then
  pass "<sandbox> --list: exit 0"
else
  fail "<sandbox> --list: expected exit 0 got $rc5"
fi

if [ ! -f "$sentinel5" ]; then
  pass "<sandbox> --list: no sentinel (nothing executed)"
else
  fail "<sandbox> --list: sentinel present — suite executed"
fi

if [ "$out4" = "$out5" ]; then
  pass "--list <sandbox> and <sandbox> --list produce identical output"
else
  fail "--list <sandbox> vs <sandbox> --list differ:
  form1: $out4
  form2: $out5"
fi

rm -rf "$sb4"
fi

echo "== Case 6: trailing-slash scan-root does not un-skip --skip-extra entries =="
sb6=$(mktemp -d "${TMPDIR:-/tmp}/rst-case6.XXXXXX") || { fail "6: mktemp failed"; sb6=""; }
if [ -n "$sb6" ]; then
cat > "$sb6/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
cat > "$sb6/test-skipme.sh" <<'SHEOF'
#!/usr/bin/env bash
# Creates a sentinel to prove this suite was executed.
touch "$(dirname "$0")/skipme6.sentinel"
exit 1
SHEOF
chmod +x "$sb6/test-pass.sh" "$sb6/test-skipme.sh"
sentinel6="$sb6/skipme6.sentinel"

out6=$(bash "$RUNNER" "${sb6}/" --skip-extra test-skipme.sh 2>&1)
rc6=$?

if [ "$rc6" -eq 0 ]; then
  pass "trailing-slash scan-root: exit 0 when skipme is suppressed"
else
  fail "trailing-slash scan-root: expected exit 0 got $rc6; output: $out6"
fi

if [ ! -f "$sentinel6" ]; then
  pass "trailing-slash scan-root: sentinel absent (skipme not executed)"
else
  fail "trailing-slash scan-root: sentinel present — skipme ran despite --skip-extra"
fi

if grepq "$out6" -F '[SKIP]'; then
  pass "trailing-slash scan-root: [SKIP] tag present in output"
else
  fail "trailing-slash scan-root: expected [SKIP] in output, got: $out6"
fi

rm -rf "$sb6"
fi

echo "== Case 7: zero discovered suites -> non-zero exit =="

out7a=$(bash "$RUNNER" no-such-directory-xyz 2>&1)
rc7a=$?
if [ "$rc7a" -ne 0 ]; then
  pass "non-existent scan root -> non-zero exit ($rc7a)"
else
  fail "non-existent scan root -> expected non-zero got 0; output: $out7a"
fi

sb7=$(mktemp -d "${TMPDIR:-/tmp}/rst-case7.XXXXXX") || { fail "7: mktemp failed"; sb7=""; }
if [ -n "$sb7" ]; then
out7b=$(bash "$RUNNER" "$sb7" 2>&1)
rc7b=$?
if [ "$rc7b" -ne 0 ]; then
  pass "empty scan root -> non-zero exit ($rc7b)"
else
  fail "empty scan root -> expected non-zero got 0; output: $out7b"
fi
fi

out7c=$(bash "$RUNNER" --list no-such-directory-xyz 2>&1)
rc7c=$?
if [ "$rc7c" -ne 0 ]; then
  pass "--list non-existent scan root -> non-zero exit ($rc7c)"
else
  fail "--list non-existent scan root -> expected non-zero got 0; output: $out7c"
fi

if [ -n "$sb7" ]; then
out7d=$(bash "$RUNNER" --list "$sb7" 2>&1)
rc7d=$?
if [ "$rc7d" -ne 0 ]; then
  pass "--list empty scan root -> non-zero exit ($rc7d)"
else
  fail "--list empty scan root -> expected non-zero got 0; output: $out7d"
fi
rm -rf "$sb7"
fi

echo "== Case 8: find discovery error -> non-zero exit =="
sb8=$(mktemp -d "${TMPDIR:-/tmp}/rst-case8.XXXXXX") || { fail "8: mktemp failed"; sb8=""; }
fakebin=$(mktemp -d "${TMPDIR:-/tmp}/rst-case8-fakebin.XXXXXX") || { fail "8: mktemp failed (fake find fixture)"; fakebin=""; }
[ -n "$sb8" ] && [ -z "$fakebin" ] && { rm -rf "$sb8"; sb8=""; }
[ -z "$sb8" ] && [ -n "$fakebin" ] && { rm -rf "$fakebin"; fakebin=""; }
if [ -n "$sb8" ] && [ -n "$fakebin" ]; then
cat > "$sb8/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
chmod +x "$sb8/test-pass.sh"
cat > "$fakebin/find" <<SHEOF
#!/usr/bin/env bash
printf '%s\n' "$sb8/test-pass.sh"
exit 2
SHEOF
chmod +x "$fakebin/find"

out8=$(PATH="$fakebin:$PATH" bash "$RUNNER" "$sb8" 2>&1)
rc8=$?
if [ "$rc8" -ne 0 ]; then
  pass "find discovery error -> non-zero exit ($rc8)"
else
  fail "find discovery error -> expected non-zero got 0; output: $out8"
fi
rm -rf "$sb8" "$fakebin"
fi

echo "== Case 9: sort discovery error -> non-zero exit =="
sb9=$(mktemp -d "${TMPDIR:-/tmp}/rst-case9.XXXXXX") || { fail "9: mktemp failed"; sb9=""; }
fakebin9=$(mktemp -d "${TMPDIR:-/tmp}/rst-case9-fakebin.XXXXXX") || { fail "9: mktemp failed (fake sort fixture)"; fakebin9=""; }
[ -n "$sb9" ] && [ -z "$fakebin9" ] && { rm -rf "$sb9"; sb9=""; }
[ -z "$sb9" ] && [ -n "$fakebin9" ] && { rm -rf "$fakebin9"; fakebin9=""; }
if [ -n "$sb9" ] && [ -n "$fakebin9" ]; then
cat > "$sb9/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
chmod +x "$sb9/test-pass.sh"
cat > "$fakebin9/sort" <<SHEOF
#!/usr/bin/env bash
printf '%s\n' "$sb9/test-pass.sh"
exit 2
SHEOF
chmod +x "$fakebin9/sort"

out9=$(PATH="$fakebin9:$PATH" bash "$RUNNER" "$sb9" 2>&1)
rc9=$?
if [ "$rc9" -ne 0 ]; then
  pass "sort discovery error -> non-zero exit ($rc9)"
else
  fail "sort discovery error -> expected non-zero got 0; output: $out9"
fi
rm -rf "$sb9" "$fakebin9"
fi

echo "== Case 10: all-skipped root -> execution fails, --list succeeds =="
sb10=$(mktemp -d "${TMPDIR:-/tmp}/rst-case10.XXXXXX") || { fail "10: mktemp failed"; sb10=""; }
if [ -n "$sb10" ]; then
cat > "$sb10/test-skipme.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
chmod +x "$sb10/test-skipme.sh"

out10a=$(bash "$RUNNER" "$sb10" --skip-extra test-skipme.sh 2>&1)
rc10a=$?
if [ "$rc10a" -ne 0 ]; then
  pass "all-skipped execution root -> non-zero exit ($rc10a)"
else
  fail "all-skipped execution root -> expected non-zero got 0; output: $out10a"
fi

out10b=$(bash "$RUNNER" --list "$sb10" --skip-extra test-skipme.sh 2>&1)
rc10b=$?
if [ "$rc10b" -eq 0 ]; then
  pass "--list all-skipped root -> exit 0 (skip plan is valid inspection)"
else
  fail "--list all-skipped root -> expected exit 0 got $rc10b; output: $out10b"
fi
rm -rf "$sb10"
fi

echo "== Case 11: known slow suite budget and explicit override =="
sb11=$(mktemp -d -t himmel-suite-budget.XXXXXX) || { fail "11: mktemp failed"; sb11=""; }
if [ -n "$sb11" ]; then
mkdir -p "$sb11/scripts/handover" "$sb11/bin"
cat > "$sb11/scripts/handover/test-pr-merge.sh" <<'SHEOF'
#!/usr/bin/env bash
command -p sleep 1
exit 0
SHEOF
cat > "$sb11/bin/sleep" <<'SHEOF'
#!/usr/bin/env bash
printf '%s\n' "$1" > "$SLEEP_LOG"
command -p sleep 5
SHEOF
chmod +x "$sb11/scripts/handover/test-pr-merge.sh" "$sb11/bin/sleep"

want11=2150; [ "$(uname -s)" != "Darwin" ] || want11=4300
SLEEP_LOG="$sb11/default-timeout.log" PATH="$sb11/bin:$PATH" \
  env -u SUITE_TIMEOUT -u SUITE_TIER_MODE bash "$RUNNER" "$sb11/scripts" >/dev/null 2>&1
rc11a=$?
if [ "$rc11a" -eq 0 ] && [ "$(cat "$sb11/default-timeout.log" 2>/dev/null)" = "$want11" ]; then
  pass "known slow suite receives its ${want11}s path-specific budget"
else
  fail "known slow suite budget: rc=$rc11a recorded=$(cat "$sb11/default-timeout.log" 2>/dev/null) (want rc=0, $want11)"
fi

SLEEP_LOG="$sb11/explicit-timeout.log" PATH="$sb11/bin:$PATH" SUITE_TIMEOUT=7 \
  env -u SUITE_TIER_MODE bash "$RUNNER" "$sb11/scripts" >/dev/null 2>&1
rc11b=$?
if [ "$rc11b" -eq 0 ] && [ "$(cat "$sb11/explicit-timeout.log" 2>/dev/null)" = "7" ]; then
  pass "explicit SUITE_TIMEOUT overrides the path-specific budget"
else
  fail "explicit timeout override: rc=$rc11b recorded=$(cat "$sb11/explicit-timeout.log" 2>/dev/null) (want rc=0, 7)"
fi
for bad in '' '0' 'abc'; do
  log11="$sb11/bad-${bad:-empty}.log"
  SLEEP_LOG="$log11" PATH="$sb11/bin:$PATH" SUITE_TIMEOUT="$bad" \
    env -u SUITE_TIER_MODE bash "$RUNNER" "$sb11/scripts" >/dev/null 2>&1
  rc11c=$?
  if [ "$rc11c" -eq 0 ] && [ "$(cat "$log11" 2>/dev/null)" = "$want11" ]; then
    pass "malformed SUITE_TIMEOUT='$bad' falls back to the path-specific budget"
  else
    fail "malformed SUITE_TIMEOUT='$bad': rc=$rc11c recorded=$(cat "$log11" 2>/dev/null) (want rc=0, $want11)"
  fi
done
rm -rf "$sb11"
fi

echo "== Case 12: conditional-suite filter (--changed-since) =="
COND12='scripts/test-cond.sh  ^scripts/cond-trigger\.sh$  # injected conditional entry'

mk_cond_sandbox() {
  mkdir -p "$1/scripts/nested"
  cat > "$1/scripts/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
  cat > "$1/scripts/test-cond.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/prop-ran.sentinel"
exit 0
SHEOF
  cat > "$1/scripts/nested/test-cond.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/../namesake-ran.sentinel"
exit 0
SHEOF
  chmod +x "$1/scripts/test-pass.sh" "$1/scripts/test-cond.sh" \
           "$1/scripts/nested/test-cond.sh"
}

fakebin12=$(mktemp -d "${TMPDIR:-/tmp}/rst-case12-fakebin.XXXXXX") || { fail "12: mktemp failed (fake git fixture)"; fakebin12=""; }
if [ -n "$fakebin12" ]; then
cat > "$fakebin12/git" <<'SHEOF'
#!/usr/bin/env bash
case "$1" in
  rev-parse)
    # The runner resolves the ref via `rev-parse --end-of-options "<ref>^{commit}"`
    # BEFORE diffing. Mimic real git: an OPTION-shaped value
    # (--exit-code, etc.) is not a commit and does not resolve -> exit 1, which
    # drives the runner's fail-open path; anything else resolves to a stable
    # pseudo-SHA so the runner feeds `git diff` a non-empty commit.
    _ref=
    for _a in "$@"; do _ref="$_a"; done   # last arg, e.g. "HEAD^{commit}"
    case "$_ref" in
      -*) exit 1 ;;                       # option-shaped: not a commit
      *) printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef\n'; exit 0 ;;
    esac
    ;;
  diff)
    [ -f "${GIT_FAKE_DIFF:-}" ] && cat "${GIT_FAKE_DIFF:-}"
    ;;
  ls-files)
    [ -f "${GIT_FAKE_UNTRACKED:-}" ] && cat "${GIT_FAKE_UNTRACKED:-}"
    ;;
esac
exit 0
SHEOF
chmod +x "$fakebin12/git"

sb12a=$(mktemp -d "${TMPDIR:-/tmp}/rst-case12a.XXXXXX") || { fail "12a: mktemp failed"; sb12a=""; }
if [ -n "$sb12a" ]; then
mk_cond_sandbox "$sb12a"
sentinel12a="$sb12a/scripts/prop-ran.sentinel"
out12a=$(env SUITE_CONDITIONAL="$COND12" bash "$RUNNER" "$sb12a/scripts" 2>&1); rc12a=$?
if [ "$rc12a" -eq 0 ] && [ -f "$sentinel12a" ]; then
  pass "12a: flag absent -> conditional suite runs"
else
  fail "12a: flag absent expected run (rc=0, sentinel); rc=$rc12a sentinel=$([ -f "$sentinel12a" ] && echo yes || echo no); out: $out12a"
fi
rm -rf "$sb12a"
fi

sb12b=$(mktemp -d "${TMPDIR:-/tmp}/rst-case12b.XXXXXX") || { fail "12b: mktemp failed"; sb12b=""; }
if [ -n "$sb12b" ]; then
mk_cond_sandbox "$sb12b"
sentinel12b="$sb12b/scripts/prop-ran.sentinel"
diff12b="$sb12b/diff.txt"; printf 'scripts/cond-trigger.sh\n' > "$diff12b"
out12b=$(GIT_FAKE_DIFF="$diff12b" PATH="$fakebin12:$PATH" env SUITE_CONDITIONAL="$COND12" bash "$RUNNER" "$sb12b/scripts" --changed-since HEAD 2>&1); rc12b=$?
if [ "$rc12b" -eq 0 ] && [ -f "$sentinel12b" ] && ! grepq "$out12b" "conditional: no changed path matches"; then
  pass "12b: flag + matching change -> conditional suite runs"
else
  fail "12b: expected run on matching change; rc=$rc12b sentinel=$([ -f "$sentinel12b" ] && echo yes || echo no); out: $out12b"
fi
rm -rf "$sb12b"
fi

sb12c=$(mktemp -d "${TMPDIR:-/tmp}/rst-case12c.XXXXXX") || { fail "12c: mktemp failed"; sb12c=""; }
if [ -n "$sb12c" ]; then
mk_cond_sandbox "$sb12c"
sentinel12c="$sb12c/scripts/prop-ran.sentinel"
diff12c="$sb12c/diff.txt"; printf 'scripts/ci/run-shell-tests.sh\n' > "$diff12c"
out12c=$(GIT_FAKE_DIFF="$diff12c" PATH="$fakebin12:$PATH" env SUITE_CONDITIONAL="$COND12" bash "$RUNNER" "$sb12c/scripts" --changed-since HEAD 2>&1); rc12c=$?
if [ "$rc12c" -eq 0 ] && [ ! -f "$sentinel12c" ] && grepq "$out12c" "conditional: no changed path matches"; then
  pass "12c: flag + no matching change -> conditional suite SKIPped with reason"
else
  fail "12c: expected SKIP with reason; rc=$rc12c sentinel=$([ -f "$sentinel12c" ] && echo yes || echo no); out: $out12c"
fi
if [ -f "$sb12c/scripts/namesake-ran.sentinel" ]; then
  pass "12c: the nested same-basename suite still RAN — the conditional entry did not suffix-match it"
else
  fail "12c: scripts/nested/test-cond.sh was withheld by the conditional entry; out: $out12c"
fi
rm -rf "$sb12c"
fi

sb12d=$(mktemp -d "${TMPDIR:-/tmp}/rst-case12d.XXXXXX") || { fail "12d: mktemp failed"; sb12d=""; }
if [ -n "$sb12d" ]; then
mk_cond_sandbox "$sb12d"
sentinel12d="$sb12d/scripts/prop-ran.sentinel"
out12d=$(env SUITE_CONDITIONAL="$COND12" bash "$RUNNER" "$sb12d/scripts" --changed-since definitely-not-a-ref-xyz-1589 2>&1); rc12d=$?
if [ "$rc12d" -eq 0 ] && [ -f "$sentinel12d" ] && grepq "$out12d" "running every suite"; then
  pass "12d: bad ref -> fail-open runs every suite (NOTE printed)"
else
  fail "12d: expected fail-open run-all; rc=$rc12d sentinel=$([ -f "$sentinel12d" ] && echo yes || echo no); out: $out12d"
fi
rm -rf "$sb12d"
fi

sb12e=$(mktemp -d "${TMPDIR:-/tmp}/rst-case12e.XXXXXX") || { fail "12e: mktemp failed"; sb12e=""; }
if [ -n "$sb12e" ]; then
mk_cond_sandbox "$sb12e"
sentinel12e="$sb12e/scripts/prop-ran.sentinel"
out12e=$(PATH="$fakebin12:$PATH" env SUITE_CONDITIONAL="$COND12" bash "$RUNNER" "$sb12e/scripts" --changed-since --exit-code 2>&1); rc12e=$?
if [ "$rc12e" -eq 0 ] && [ -f "$sentinel12e" ] && grepq "$out12e" "running every suite"; then
  pass "12e: option-shaped --changed-since value -> fail-open runs every suite (NOTE printed)"
else
  fail "12e: expected fail-open run-all for option-shaped value; rc=$rc12e sentinel=$([ -f "$sentinel12e" ] && echo yes || echo no); out: $out12e"
fi
rm -rf "$sb12e"
fi

rm -rf "$fakebin12"
fi

echo "== Case 13: capability-conditional suites (SUITE_REQUIRE_TOOL) =="

mk_cap_sandbox() {
  mkdir -p "$1/scripts"
  cat > "$1/scripts/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
  cat > "$1/scripts/test-cap-tool.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/cap-ran.sentinel"
exit 0
SHEOF
  chmod +x "$1/scripts/test-pass.sh" "$1/scripts/test-cap-tool.sh"
}

sb13b=$(mktemp -d "${TMPDIR:-/tmp}/rst-case13b.XXXXXX") || { fail "13b: mktemp failed"; sb13b=""; }
if [ -n "$sb13b" ]; then
mk_cap_sandbox "$sb13b"
sentinel13b="$sb13b/scripts/cap-ran.sentinel"
out13b=$(SUITE_REQUIRE_TOOL="test-cap-tool.sh  himmel-no-such-tool-1792  # deterministic absent-tool stub" \
  bash "$RUNNER" "$sb13b/scripts" 2>&1); rc13b=$?
if [ "$rc13b" -eq 0 ] && [ ! -f "$sentinel13b" ] && grepq "$out13b" "capability: himmel-no-such-tool-1792 not on PATH"; then
  pass "13b: absent tool -> capability suite SKIPped loudly, not executed"
else
  fail "13b: expected loud capability skip; rc=$rc13b sentinel=$([ -f "$sentinel13b" ] && echo yes || echo no); out: $out13b"
fi

out13c=$(SUITE_REQUIRE_TOOL="test-cap-tool.sh  himmel-no-such-tool-1792  # deterministic absent-tool stub" \
  bash "$RUNNER" --list "$sb13b/scripts" 2>&1); rc13c=$?
if [ "$rc13c" -eq 0 ] && grepq "$out13c" "capability:"; then
  pass "13c: --list shows the capability skip in the plan"
else
  fail "13c: --list expected a capability [SKIP] plan line; rc=$rc13c out: $out13c"
fi
rm -rf "$sb13b"
fi

sb13d=$(mktemp -d "${TMPDIR:-/tmp}/rst-case13d.XXXXXX") || { fail "13d: mktemp failed"; sb13d=""; }
if [ -n "$sb13d" ]; then
mkdir -p "$sb13d/bin" "$sb13d/scripts/lib" "$sb13d/scripts/eval/guard-corpus" "$sb13d/scripts/hooks"
printf '#!/bin/bash\nprintf "Darwin\\n"\n' > "$sb13d/bin/uname"
printf '#!/bin/bash\nexit 0\n' > "$sb13d/bin/sandbox-exec"
for suite in lib/test-sandbox-run.sh eval/guard-corpus/test-guard-corpus.sh hooks/test-block-destructive-commands-a.sh \
    hooks/test-block-destructive-commands-b.sh hooks/test-block-destructive-commands-c.sh hooks/test-block-destructive-commands-d.sh; do
  printf '#!/bin/bash\nprintf "DARWIN_SUITE_RAN\\n"\nexit 0\n' > "$sb13d/scripts/$suite"
  chmod +x "$sb13d/scripts/$suite"
done
chmod +x "$sb13d/bin/uname" "$sb13d/bin/sandbox-exec"
for tool in awk basename bash cat chmod cp cut date dirname env find flock git grep \
    head hostname mkdir mktemp mv node npm perl pgrep ps python3 readlink realpath rm rmdir sed sh \
    sha256sum sha1sum md5sum cksum sleep sort stat tail timeout tr uname uniq wc xargs; do
  [ "$tool" != uname ] || continue
  tool_path=$(command -v "$tool") || continue
  ln -s "$tool_path" "$sb13d/bin/$tool"
done
out13d=$(PATH="$sb13d/bin" bash "$RUNNER" "$sb13d/scripts" 2>&1); rc13d=$?
if [ "$rc13d" = 0 ] && grepq "$out13d" 'PASS: 6' && ! grepq "$out13d" 'capability: bwrap'; then
  pass '13d: all six Darwin corpus suites run, not bwrap capability skip'
else fail "13d: Darwin coverage lost: rc=$rc13d out: $out13d"; fi
rm -f "$sb13d/bin/sandbox-exec"
out13e=$(PATH="$sb13d/bin" bash "$RUNNER" "$sb13d/scripts" 2>&1); rc13e=$?
if [ "$rc13e" = 125 ] && grepq "$out13e" 'required Darwin sandbox-exec'; then
  pass '13e: missing Darwin sandbox-exec fails instead of green-skipping'
else fail "13e: missing Darwin sandbox green-washed: rc=$rc13e out: $out13e"; fi
rm -rf "$sb13d"
fi

sb13f=$(mktemp -d "${TMPDIR:-/tmp}/rst-case13f.XXXXXX") || { fail "13f: mktemp failed"; sb13f=""; }
if [ -n "$sb13f" ]; then
mkdir -p "$sb13f/bin" "$sb13f/scripts/hooks"
printf '#!/usr/bin/env bash\nexit 0\n' > "$sb13f/scripts/test-pass.sh"
chmod +x "$sb13f/scripts/test-pass.sh"
for suite in test-check-cr-before-push-precommit.sh test-check-commit-msg-precommit.sh; do
  # shellcheck disable=SC2016  # $0 must expand in the generated suite, not here
  printf '#!/usr/bin/env bash\ntouch "$(dirname "$0")/%s.ran"\nexit 0\n' "$suite" > "$sb13f/scripts/hooks/$suite"
  chmod +x "$sb13f/scripts/hooks/$suite"
done
for tool in awk basename bash cat chmod cp cut date dirname env find flock git grep \
    head hostname mkdir mktemp mv node npm perl pgrep ps python3 readlink realpath rm rmdir sed sh touch \
    sha256sum sha1sum md5sum cksum sleep sort stat tail timeout tr uname uniq wc xargs; do
  tool_path=$(command -v "$tool") || continue
  ln -s "$tool_path" "$sb13f/bin/$tool"
done
out13f=$(PATH="$sb13f/bin" bash "$RUNNER" "$sb13f/scripts" 2>&1); rc13f=$?
if [ "$rc13f" -eq 0 ] && [ ! -f "$sb13f/scripts/hooks/test-check-cr-before-push-precommit.sh.ran" ] \
    && [ ! -f "$sb13f/scripts/hooks/test-check-commit-msg-precommit.sh.ran" ] \
    && [ "$(grep -c 'capability: pre-commit not on PATH' <<< "$out13f")" -ge 2 ]; then
  pass "13f: pre-commit absent -> both real-pre-commit suites SKIPped loudly, not run"
else
  fail "13f: expected two loud pre-commit capability skips; rc=$rc13f out: $out13f"
fi
printf '#!/bin/bash\nexit 0\n' > "$sb13f/bin/pre-commit"
chmod +x "$sb13f/bin/pre-commit"
out13f2=$(PATH="$sb13f/bin" bash "$RUNNER" "$sb13f/scripts" 2>&1); rc13f2=$?
if [ "$rc13f2" -eq 0 ] && [ -f "$sb13f/scripts/hooks/test-check-cr-before-push-precommit.sh.ran" ] \
    && [ -f "$sb13f/scripts/hooks/test-check-commit-msg-precommit.sh.ran" ]; then
  pass "13f: pre-commit present -> both real-pre-commit suites RUN"
else
  fail "13f: expected both suites to run; rc=$rc13f2 out: $out13f2"
fi
rm -rf "$sb13f"
fi

sweep13g_rows="
gitleaks scripts/guardrails/test-gitleaks-retired-org.sh
flock scripts/handover/chief-kit/test-worker-doc-lock.sh
node scripts/hooks/test-check-hook-lib-suites.sh
jq scripts/hooks/test-check-hook-file-parse.sh
jq scripts/hooks/test-crlf-boundary.sh
jq scripts/hooks/test-trigger-cr-on-pr-create.sh
jq scripts/hooks/test-trigger-cr-on-push.sh
jq scripts/lib/test-merge-block-alert.sh
jq scripts/observability/test-tool-call-census.sh
"
for tool13g in gitleaks flock node jq; do
  sb13g=$(mktemp -d "${TMPDIR:-/tmp}/rst-case13g.XXXXXX") || { fail "13g: mktemp failed ($tool13g)"; continue; }
  mkdir -p "$sb13g/bin" "$sb13g/scripts"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$sb13g/scripts/test-pass.sh"
  chmod +x "$sb13g/scripts/test-pass.sh"
  rows13g=""
  while read -r t13g s13g; do
    [ "$t13g" = "$tool13g" ] || continue
    mkdir -p "$sb13g/$(dirname "$s13g")"
    # shellcheck disable=SC2016  # $0 must expand in the generated suite, not here
    printf '#!/usr/bin/env bash\ntouch "$0.ran"\nexit 0\n' > "$sb13g/$s13g"
    chmod +x "$sb13g/$s13g"
    rows13g="$rows13g $s13g"
  done <<< "$sweep13g_rows"
  for tool in awk basename bash cat chmod cp cut date dirname env find flock git grep \
      head hostname mkdir mktemp mv node npm perl pgrep ps python3 readlink realpath rm rmdir sed sh touch \
      sha256sum sha1sum md5sum cksum sleep sort stat tail timeout tr uname uniq wc xargs; do
    [ "$tool" != "$tool13g" ] || continue
    tool_path=$(command -v "$tool") || continue
    ln -s "$tool_path" "$sb13g/bin/$tool"
  done
  out13g=$(PATH="$sb13g/bin" bash "$RUNNER" "$sb13g/scripts" 2>&1); rc13g=$?
  for s13g in $rows13g; do
    if [ "$rc13g" -eq 0 ] && [ ! -f "$sb13g/$s13g.ran" ] \
        && grepq "$out13g" -F "$s13g — capability: $tool13g not on PATH"; then
      pass "13g: $tool13g absent -> $s13g SKIPped loudly, not run"
    else
      fail "13g: $tool13g absent -> expected a loud capability skip for $s13g; rc=$rc13g out: $out13g"
    fi
  done
  rm -rf "$sb13g"
done

echo "== Case 14: tier suites (SUITE_TIER / SUITE_TIER_MODE) =="

mk_tier_sandbox() {
  mkdir -p "$1"
  cat > "$1/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/pass-ran.sentinel"
exit 0
SHEOF
  cat > "$1/test-tier-extended.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/tier-ran.sentinel"
exit 0
SHEOF
  chmod +x "$1/test-pass.sh" "$1/test-tier-extended.sh"
}
TIER_FIXTURE='test-tier-extended.sh  extended  # fixture: tier test'

sb14a=$(mktemp -d "${TMPDIR:-/tmp}/himmel-tier-14a.XXXXXX") || { fail "14a: mktemp failed"; sb14a=""; }
if [ -n "$sb14a" ]; then
mk_tier_sandbox "$sb14a"
out14a=$(SUITE_TIER="$TIER_FIXTURE" env -u SUITE_TIER_MODE bash "$RUNNER" "$sb14a" 2>&1); rc14a=$?
if [ "$rc14a" -eq 0 ] && [ -f "$sb14a/pass-ran.sentinel" ] && [ -f "$sb14a/tier-ran.sentinel" ]; then
  pass "14a: mode unset -> extended-listed suite runs (filter inert)"
else
  fail "14a: expected both suites to run; rc=$rc14a out: $out14a"
fi
rm -rf "$sb14a"
fi

sb14b=$(mktemp -d "${TMPDIR:-/tmp}/himmel-tier-14b.XXXXXX") || { fail "14b: mktemp failed"; sb14b=""; }
if [ -n "$sb14b" ]; then
mk_tier_sandbox "$sb14b"
out14b=$(SUITE_TIER="$TIER_FIXTURE" SUITE_TIER_MODE=all bash "$RUNNER" "$sb14b" 2>&1); rc14b=$?
if [ "$rc14b" -eq 0 ] && [ -f "$sb14b/pass-ran.sentinel" ] && [ -f "$sb14b/tier-ran.sentinel" ]; then
  pass "14b: mode=all -> extended-listed suite runs"
else
  fail "14b: expected both suites to run; rc=$rc14b out: $out14b"
fi
rm -rf "$sb14b"
fi

sb14c=$(mktemp -d "${TMPDIR:-/tmp}/himmel-tier-14c.XXXXXX") || { fail "14c: mktemp failed"; sb14c=""; }
if [ -n "$sb14c" ]; then
mk_tier_sandbox "$sb14c"
out14c=$(SUITE_TIER="$TIER_FIXTURE" SUITE_TIER_MODE=fast bash "$RUNNER" "$sb14c" 2>&1); rc14c=$?
if [ "$rc14c" -eq 0 ] && [ -f "$sb14c/pass-ran.sentinel" ] && [ ! -f "$sb14c/tier-ran.sentinel" ] \
   && grepq "$out14c" "tier: extended (SUITE_TIER_MODE=fast)"; then
  pass "14c: mode=fast -> extended-listed suite SKIPped loudly, unlisted suite runs"
else
  fail "14c: expected loud tier skip + unlisted run; rc=$rc14c pass-ran=$([ -f "$sb14c/pass-ran.sentinel" ] && echo yes || echo no) tier-ran=$([ -f "$sb14c/tier-ran.sentinel" ] && echo yes || echo no); out: $out14c"
fi
rm -rf "$sb14c"
fi

sb14d=$(mktemp -d "${TMPDIR:-/tmp}/himmel-tier-14d.XXXXXX") || { fail "14d: mktemp failed"; sb14d=""; }
if [ -n "$sb14d" ]; then
mk_tier_sandbox "$sb14d"
out14d=$(SUITE_TIER="$TIER_FIXTURE" SUITE_TIER_MODE=extended bash "$RUNNER" "$sb14d" 2>&1); rc14d=$?
if [ "$rc14d" -eq 0 ] && [ ! -f "$sb14d/pass-ran.sentinel" ] && [ -f "$sb14d/tier-ran.sentinel" ] \
   && grepq "$out14d" "tier: not extended-listed"; then
  pass "14d: mode=extended -> runs only the extended-listed suite"
else
  fail "14d: expected extended-only run; rc=$rc14d pass-ran=$([ -f "$sb14d/pass-ran.sentinel" ] && echo yes || echo no) tier-ran=$([ -f "$sb14d/tier-ran.sentinel" ] && echo yes || echo no); out: $out14d"
fi
rm -rf "$sb14d"
fi

sb14e=$(mktemp -d "${TMPDIR:-/tmp}/himmel-tier-14e.XXXXXX") || { fail "14e: mktemp failed"; sb14e=""; }
if [ -n "$sb14e" ]; then
mk_tier_sandbox "$sb14e"
out14e=$(SUITE_TIER_MODE=bogus bash "$RUNNER" "$sb14e" 2>&1); rc14e=$?
if [ "$rc14e" -eq 2 ] && grepq "$out14e" "SUITE_TIER_MODE"; then
  pass "14e: invalid SUITE_TIER_MODE -> exit 2 with a loud error"
else
  fail "14e: expected exit 2 + error mentioning SUITE_TIER_MODE; rc=$rc14e out: $out14e"
fi
rm -rf "$sb14e"
fi

sb14f=$(mktemp -d "${TMPDIR:-/tmp}/himmel-tier-14f.XXXXXX") || { fail "14f: mktemp failed"; sb14f=""; }
if [ -n "$sb14f" ]; then
mk_tier_sandbox "$sb14f"
out14f=$(SUITE_TIER="$TIER_FIXTURE" SUITE_TIER_MODE=all \
  bash "$RUNNER" "$sb14f" --skip-extra test-tier-extended.sh 2>&1); rc14f=$?
if [ "$rc14f" -eq 0 ] && [ -f "$sb14f/pass-ran.sentinel" ] && [ ! -f "$sb14f/tier-ran.sentinel" ] \
   && grepq "$out14f" "skipped via --skip-extra"; then
  pass "14f: SKIP_LIST wins over an extended-tier listing (never runs)"
else
  fail "14f: expected SKIP_LIST to win over tier; rc=$rc14f tier-ran=$([ -f "$sb14f/tier-ran.sentinel" ] && echo yes || echo no); out: $out14f"
fi
rm -rf "$sb14f"
fi

sb14g=$(mktemp -d "${TMPDIR:-/tmp}/himmel-tier-14g.XXXXXX") || { fail "14g: mktemp failed"; sb14g=""; }
if [ -n "$sb14g" ]; then
mk_tier_sandbox "$sb14g"
cat > "$sb14g/test-tier-extended-ok.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/tier-ok-ran.sentinel"
exit 0
SHEOF
chmod +x "$sb14g/test-tier-extended-ok.sh"
tier14g="$TIER_FIXTURE
test-tier-extended-ok.sh  extended  # fixture: tier test (tool-satisfied twin)"
out14g=$(SUITE_TIER="$tier14g" SUITE_TIER_MODE=extended \
  SUITE_REQUIRE_TOOL='test-tier-extended.sh  himmel-no-such-tool-2120  # deterministic absent-tool stub' \
  bash "$RUNNER" "$sb14g" 2>&1); rc14g=$?
if [ "$rc14g" -eq 0 ] && [ ! -f "$sb14g/tier-ran.sentinel" ] && [ -f "$sb14g/tier-ok-ran.sentinel" ] \
   && grepq "$out14g" "capability: himmel-no-such-tool-2120 not on PATH"; then
  pass "14g: extended-listed suite with a missing required tool loud-skips on the tool"
else
  fail "14g: expected a capability skip for the extended-listed suite; rc=$rc14g tier-ran=$([ -f "$sb14g/tier-ran.sentinel" ] && echo yes || echo no); out: $out14g"
fi
rm -rf "$sb14g"
fi

sb14h=$(mktemp -d "${TMPDIR:-/tmp}/himmel-tier-14h.XXXXXX") || { fail "14h: mktemp failed"; sb14h=""; }
if [ -n "$sb14h" ]; then
mkdir -p "$sb14h/sub"; mk_tier_sandbox "$sb14h/sub"
tier14h='sub/test-tier-extended.sh  extended  # fixture: subtree-scan tier test'
out14h=$(SUITE_TIER="$tier14h" SUITE_TIER_MODE=fast bash "$RUNNER" "$sb14h/sub" 2>&1); rc14h=$?
if [ "$rc14h" -eq 0 ] && [ -f "$sb14h/sub/pass-ran.sentinel" ] && [ ! -f "$sb14h/sub/tier-ran.sentinel" ] \
   && grepq "$out14h" "tier: extended (SUITE_TIER_MODE=fast)"; then
  pass "14h: subtree scan still classifies an extended-listed suite (relpath vs repo-root-relative table path)"
else
  fail "14h: expected subtree-scan tier classification to hold; rc=$rc14h pass-ran=$([ -f "$sb14h/sub/pass-ran.sentinel" ] && echo yes || echo no) tier-ran=$([ -f "$sb14h/sub/tier-ran.sentinel" ] && echo yes || echo no); out: $out14h"
fi
rm -rf "$sb14h"
fi

sb14i=$(mktemp -d "${TMPDIR:-/tmp}/himmel-tier-14i.XXXXXX") || { fail "14i: mktemp failed"; sb14i=""; }
if [ -n "$sb14i" ]; then
mkdir -p "$sb14i/a" "$sb14i/b/a"; mk_tier_sandbox "$sb14i/a"; mk_tier_sandbox "$sb14i/b/a"
tier14i='a/test-tier-extended.sh  extended  # fixture: shared-tail tier test'
out14i=$(SUITE_TIER="$tier14i" SUITE_TIER_MODE=fast bash "$RUNNER" "$sb14i" 2>&1); rc14i=$?
if [ "$rc14i" -eq 0 ] && [ ! -f "$sb14i/a/tier-ran.sentinel" ] && [ -f "$sb14i/b/a/tier-ran.sentinel" ]; then
  pass "14i: only the exactly-listed suite is extended-tier; a namesake sharing the path tail still runs in fast mode"
else
  fail "14i: expected a/ skipped and b/a/ run; rc=$rc14i listed-ran=$([ -f "$sb14i/a/tier-ran.sentinel" ] && echo yes || echo no) namesake-ran=$([ -f "$sb14i/b/a/tier-ran.sentinel" ] && echo yes || echo no); out: $out14i"
fi
rm -rf "$sb14i"
fi

out14j=$(env -u SUITE_TIER SUITE_TIER_MODE=fast bash "$RUNNER" --list scripts 2>&1); rc14j=$?
n14j=$(printf '%s\n' "$out14j" | grep -c 'tier: extended (SUITE_TIER_MODE=fast)')
if [ "$rc14j" -eq 0 ] && [ "$n14j" -eq 1 ]; then
  pass "14j: production SUITE_TIER table classifies 1 suite in a full scan"
else
  fail "14j: expected 1 tier skip; rc=$rc14j got $n14j"
fi

echo "== Case 15: docs-only fast lane (--changed-since) =="

mk_docs_sandbox() {
  mkdir -p "$1"
  cat > "$1/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/pass-ran.sentinel"
exit 0
SHEOF
  cat > "$1/test-pass2.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/pass2-ran.sentinel"
exit 0
SHEOF
  chmod +x "$1/test-pass.sh" "$1/test-pass2.sh"
}

fakebin15=$(mktemp -d "${TMPDIR:-/tmp}/rst-case15-fakebin.XXXXXX") || { fail "15: mktemp failed (fake git fixture)"; fakebin15=""; }
if [ -n "$fakebin15" ]; then
cat > "$fakebin15/git" <<'SHEOF'
#!/usr/bin/env bash
case "$1" in
  rev-parse)
    _ref=
    for _a in "$@"; do _ref="$_a"; done
    case "$_ref" in
      -*) exit 1 ;;
      *) printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef\n'; exit 0 ;;
    esac
    ;;
  diff)
    [ -f "${GIT_FAKE_DIFF:-}" ] && cat "${GIT_FAKE_DIFF:-}"
    ;;
  ls-files)
    [ -f "${GIT_FAKE_UNTRACKED:-}" ] && cat "${GIT_FAKE_UNTRACKED:-}"
    ;;
esac
exit 0
SHEOF
chmod +x "$fakebin15/git"

sb15a=$(mktemp -d "${TMPDIR:-/tmp}/rst-case15a.XXXXXX") || { fail "15a: mktemp failed"; sb15a=""; }
if [ -n "$sb15a" ]; then
mk_docs_sandbox "$sb15a"
diff15a="$sb15a/diff.txt"; printf 'docs/foo.md\nREADME.md\n' > "$diff15a"
out15a=$(GIT_FAKE_DIFF="$diff15a" PATH="$fakebin15:$PATH" bash "$RUNNER" "$sb15a" --changed-since HEAD 2>&1); rc15a=$?
if [ "$rc15a" -eq 0 ] && [ ! -f "$sb15a/pass-ran.sentinel" ] && [ ! -f "$sb15a/pass2-ran.sentinel" ] \
   && grepq "$out15a" -F "docs-only diff (no code path changed)" \
   && grepq "$out15a" -F "docs-only diff — 0 shell suites needed"; then
  pass "15a: docs-only diff -> every suite SKIPped, exit 0 (not the false-green refusal)"
else
  fail "15a: expected docs-only skip-all + exit 0; rc=$rc15a pass-ran=$([ -f "$sb15a/pass-ran.sentinel" ] && echo yes || echo no) pass2-ran=$([ -f "$sb15a/pass2-ran.sentinel" ] && echo yes || echo no); out: $out15a"
fi
rm -rf "$sb15a"
fi

sb15b=$(mktemp -d "${TMPDIR:-/tmp}/rst-case15b.XXXXXX") || { fail "15b: mktemp failed"; sb15b=""; }
if [ -n "$sb15b" ]; then
mk_docs_sandbox "$sb15b"
diff15b="$sb15b/diff.txt"; printf 'docs/foo.md\nscripts/ci/run-shell-tests.sh\n' > "$diff15b"
out15b=$(GIT_FAKE_DIFF="$diff15b" PATH="$fakebin15:$PATH" bash "$RUNNER" "$sb15b" --changed-since HEAD 2>&1); rc15b=$?
if [ "$rc15b" -eq 0 ] && [ -f "$sb15b/pass-ran.sentinel" ] && [ -f "$sb15b/pass2-ran.sentinel" ] \
   && ! grepq "$out15b" -F "docs-only"; then
  pass "15b: mixed diff -> fast lane inert, both suites run"
else
  fail "15b: expected both suites to run (fast lane inert); rc=$rc15b pass-ran=$([ -f "$sb15b/pass-ran.sentinel" ] && echo yes || echo no) pass2-ran=$([ -f "$sb15b/pass2-ran.sentinel" ] && echo yes || echo no); out: $out15b"
fi
rm -rf "$sb15b"
fi

sb15c=$(mktemp -d "${TMPDIR:-/tmp}/rst-case15c.XXXXXX") || { fail "15c: mktemp failed"; sb15c=""; }
if [ -n "$sb15c" ]; then
mk_docs_sandbox "$sb15c"
diff15c="$sb15c/diff.txt"; : > "$diff15c"
out15c=$(GIT_FAKE_DIFF="$diff15c" PATH="$fakebin15:$PATH" bash "$RUNNER" "$sb15c" --changed-since HEAD 2>&1); rc15c=$?
if [ "$rc15c" -eq 0 ] && [ -f "$sb15c/pass-ran.sentinel" ] && [ -f "$sb15c/pass2-ran.sentinel" ] \
   && ! grepq "$out15c" -F "docs-only"; then
  pass "15c: empty diff -> not treated as docs-only, both suites run"
else
  fail "15c: expected both suites to run (empty diff is not docs-only); rc=$rc15c pass-ran=$([ -f "$sb15c/pass-ran.sentinel" ] && echo yes || echo no) pass2-ran=$([ -f "$sb15c/pass2-ran.sentinel" ] && echo yes || echo no); out: $out15c"
fi
rm -rf "$sb15c"
fi

rm -rf "$fakebin15"
fi


echo "== Case 2267: _suite_timeout_for path-specific timeouts =="
fn2267=$(awk '/^_suite_timeout_for\(\) \{/{f=1} f{print} f && /^}/{exit}' "$RUNNER")
if [ -z "$fn2267" ]; then
  fail "2267: could not extract _suite_timeout_for() from $RUNNER"
else
  check_timeout_2267() {
    local got
    # shellcheck disable=SC2034,SC2329 # SUITE_* and the uname stub are used by the eval-defined _suite_timeout_for, invisible to static analysis
    got=$(eval "$fn2267"; uname() { printf 'Linux\n'; }; SUITE_TIMEOUT=600; SUITE_TIMEOUT_EXPLICIT=''; SUITE_TIER_MODE="${3:-all}"; GUARD_CORPUS_TIER="${4:-}"; _suite_timeout_for "$1")
    if [ "$got" = "$2" ]; then
      pass "2267: _suite_timeout_for '$1' (tier ${3:-all}) -> ${2}s"
    else
      fail "2267: _suite_timeout_for '$1' (tier ${3:-all}) expected ${2}s got '$got'"
    fi
  }
  check_timeout_2267 "scripts/test-adopt.sh" "1200"
  check_timeout_2267 "/repo/scripts/test-adopt.sh" "1200"
  check_timeout_2267 "scripts/ci/test-suite-concurrency.sh" "1500"
  check_timeout_2267 "/repo/scripts/ci/test-suite-concurrency.sh" "1500"
  check_timeout_2267 "scripts/handover/chief-kit/test-chief-wait-pool.sh" "1250"
  check_timeout_2267 "/repo/scripts/handover/chief-kit/test-chief-wait-pool.sh" "1250"
  check_timeout_2267 "scripts/handover/chief-kit/test-chief-wait-pool-b.sh" "1250"
  check_timeout_2267 "/repo/scripts/handover/chief-kit/test-chief-wait-pool-b.sh" "1250"
  check_timeout_2267 "scripts/handover/chief-kit/test-auto-go.sh" "1200"
  check_timeout_2267 "/repo/scripts/handover/chief-kit/test-auto-go.sh" "1200"
  check_timeout_2267 "scripts/handover/chief-kit/test-ready-check.sh" "2700"
  check_timeout_2267 "/repo/scripts/handover/chief-kit/test-ready-check.sh" "2700"
  check_timeout_2267 "scripts/handover/chief-kit/test-ready-check-b.sh" "2700"
  check_timeout_2267 "/repo/scripts/handover/chief-kit/test-ready-check-f.sh" "2700"
  check_timeout_2267 "scripts/handover/chief-kit/test-ready-check-g.sh" "600"
  check_timeout_2267 "scripts/handover/chief-kit/test-ready-check-i.sh" "2700"
  check_timeout_2267 "/repo/scripts/handover/chief-kit/test-ready-check-k.sh" "2700"
  check_timeout_2267 "scripts/test-himmel-doctor.sh" "1200"
  check_timeout_2267 "/repo/scripts/test-himmel-doctor.sh" "1200"
  check_timeout_2267 "scripts/test-himmel-doctor-b.sh" "1200"
  check_timeout_2267 "/repo/scripts/test-himmel-doctor-c.sh" "1200"
  check_timeout_2267 "scripts/test-himmel-doctor-d.sh" "600"
  check_timeout_2267 "scripts/test-uninstall.sh" "1200"
  check_timeout_2267 "/repo/scripts/test-uninstall-b.sh" "1200"
  check_timeout_2267 "scripts/test-uninstall-c.sh" "600"

  check_timeout_2267 "scripts/eval/guard-corpus/test-guard-corpus.sh" "1800" fast
  check_timeout_2267 "/repo/scripts/eval/guard-corpus/test-guard-corpus.sh" "1800" fast
  check_timeout_2267 "scripts/eval/guard-corpus/test-guard-corpus.sh" "10800" all
  check_timeout_2267 "/repo/scripts/eval/guard-corpus/test-guard-corpus.sh" "10800"
  check_timeout_2267 "scripts/eval/guard-corpus/test-guard-corpus.sh" "1800" all fast
  check_timeout_2267 "scripts/hooks/test-block-destructive-commands-a.sh" "1200"
  check_timeout_2267 "/repo/scripts/hooks/test-block-destructive-commands-a.sh" "1200"
  check_timeout_2267 "scripts/hooks/test-block-destructive-commands-b.sh" "1200"
  check_timeout_2267 "scripts/hooks/test-block-destructive-commands-c.sh" "1200"
  check_timeout_2267 "scripts/hooks/test-block-destructive-commands-d.sh" "1200"
  check_timeout_2267 "/repo/scripts/hooks/test-block-destructive-commands-d.sh" "1200"


  check_timeout_2267 "scripts/hooks/test-block-write-into-main-checkout.sh" "1200"
  check_timeout_2267 "/repo/scripts/hooks/test-block-write-into-main-checkout.sh" "1200"

  for p2267 in test-run-shell-tests-timing \
               test-run-shell-tests-discovery \
               test-run-shell-tests-rotation \
               test-run-shell-tests-rotation-guards \
               test-run-shell-tests-rotation-cursor; do
    check_timeout_2267 "scripts/ci/$p2267.sh" "600"
    check_timeout_2267 "/repo/scripts/ci/$p2267.sh" "600"
  done

  check_timeout_2267 "scripts/ci/test-not-in-any-arm-2895.sh" "600"

  check_timeout_2267 "scripts/himmelctl/test/test-wizard-probes.sh" "1200"
  check_timeout_2267 "/repo/scripts/himmelctl/test/test-wizard-probes.sh" "1200"

  check_os_timeout_2267() {
    local got os_2267=$1
    # shellcheck disable=SC2034,SC2329 # SUITE_* and the uname stub are used by the eval-defined _suite_timeout_for
    got=$(eval "$fn2267"; uname() { printf '%s\n' "$os_2267"; }; SUITE_TIMEOUT=600; SUITE_TIMEOUT_EXPLICIT=''; SUITE_TIER_MODE=all; GUARD_CORPUS_TIER=''; _suite_timeout_for "$2")
    if [ "$got" = "$3" ]; then
      pass "2267: _suite_timeout_for '$2' on $1 -> ${3}s"
    else
      fail "2267: _suite_timeout_for '$2' on $1 expected ${3}s got '$got'"
    fi
  }
  check_os_timeout_2267 Linux "scripts/ci/test-tier-replay.sh" "600"
  check_os_timeout_2267 Linux "/repo/scripts/ci/test-tier-replay.sh" "600"
  check_os_timeout_2267 Linux "scripts/cr/test-pr-check-rounds.sh" "1200"
  check_os_timeout_2267 Linux "/repo/scripts/cr/test-pr-check-rounds.sh" "1200"
  check_os_timeout_2267 Darwin "scripts/ci/test-tier-replay.sh" "1800"
  check_os_timeout_2267 Darwin "/repo/scripts/ci/test-tier-replay.sh" "1800"
  check_os_timeout_2267 Darwin "scripts/cr/test-pr-check-rounds.sh" "3400"
  check_os_timeout_2267 Darwin "/repo/scripts/cr/test-pr-check-rounds.sh" "3400"
  check_os_timeout_2267 Linux "scripts/cr/test-pr-check-rounds-b.sh" "1200"
  check_os_timeout_2267 Linux "/repo/scripts/cr/test-pr-check-rounds-c.sh" "1200"
  check_os_timeout_2267 Darwin "scripts/cr/test-pr-check-rounds-b.sh" "3400"
  check_os_timeout_2267 Darwin "/repo/scripts/cr/test-pr-check-rounds-c.sh" "3400"
  check_os_timeout_2267 Linux "scripts/ci/test-run-shell-tests.sh" "1500"
  check_os_timeout_2267 Linux "/repo/scripts/ci/test-run-shell-tests.sh" "1500"
  check_os_timeout_2267 Darwin "scripts/ci/test-run-shell-tests.sh" "3000"
  check_os_timeout_2267 Darwin "/repo/scripts/ci/test-run-shell-tests.sh" "3000"
  check_os_timeout_2267 Darwin "scripts/ci/test-run-shell-tests-timing.sh" "1200"
  check_os_timeout_2267 Linux "scripts/hooks/test-block-edit-live-settings.sh" "600"
  check_os_timeout_2267 Darwin "scripts/hooks/test-block-edit-live-settings.sh" "3600"
  check_os_timeout_2267 Darwin "/repo/scripts/hooks/test-block-edit-live-settings.sh" "3600"
  check_os_timeout_2267 Linux "scripts/hooks/test-block-write-into-main-checkout-evaldata.sh" "600"
  check_os_timeout_2267 Darwin "scripts/hooks/test-block-write-into-main-checkout-evaldata.sh" "3600"
  check_os_timeout_2267 Darwin "/repo/scripts/hooks/test-block-write-into-main-checkout-evaldata.sh" "3600"
  check_os_timeout_2267 Linux "scripts/test-adopt-sequences.sh" "600"
  check_os_timeout_2267 Darwin "scripts/test-adopt-sequences.sh" "1200"
  check_os_timeout_2267 Darwin "/repo/scripts/test-adopt-sequences.sh" "1200"
  check_os_timeout_2267 Linux "scripts/test-adopt-sequences-b.sh" "600"
  check_os_timeout_2267 Darwin "scripts/test-adopt-sequences-b.sh" "1200"
  check_os_timeout_2267 Darwin "/repo/scripts/test-adopt-sequences-b.sh" "1200"
  check_os_timeout_2267 Linux "scripts/test-adopt-sequences-c.sh" "600"
  check_os_timeout_2267 Darwin "scripts/test-adopt-sequences-c.sh" "1200"
  check_os_timeout_2267 Darwin "/repo/scripts/test-adopt-sequences-c.sh" "1200"
  check_os_timeout_2267 Linux "scripts/test-adopt-features.sh" "1200"
  check_os_timeout_2267 Linux "/repo/scripts/test-adopt-features.sh" "1200"
  check_os_timeout_2267 Darwin "scripts/test-adopt-features.sh" "2400"
  check_os_timeout_2267 Darwin "/repo/scripts/test-adopt-features.sh" "2400"
  check_os_timeout_2267 Darwin "scripts/test-adopt.sh" "2400"
  check_os_timeout_2267 Darwin "scripts/ci/test-not-in-any-arm-2895.sh" "1200"
  for p2267 in scripts/handover/chief-kit/test-gen-briefs.sh scripts/evidence/test-gate.sh \
               scripts/handover/test-merge-on-green-b.sh scripts/api-lane/test-claude-api.sh; do
    check_os_timeout_2267 Linux "$p2267" "900"
    check_os_timeout_2267 Linux "/repo/$p2267" "900"
    check_os_timeout_2267 Darwin "$p2267" "1800"
  done
  for p2267 in scripts/test-adopt.sh scripts/test-adopt-features.sh scripts/test-himmel-doctor.sh \
               scripts/hooks/test-block-bare-qmd-query.sh scripts/hooks/test-block-primary-git-writes.sh \
               scripts/hooks/test-block-unresolved-cr-merge.sh scripts/hooks/test-block-destructive-commands-d.sh; do
    # shellcheck disable=SC2034,SC2329 # SUITE_* and the uname stub are used by the eval-defined _suite_timeout_for
    lin2267=$(eval "$fn2267"; uname() { printf 'Linux\n'; }; SUITE_TIMEOUT=600; SUITE_TIMEOUT_EXPLICIT=''; SUITE_TIER_MODE=all; GUARD_CORPUS_TIER=''; _suite_timeout_for "$p2267")
    # shellcheck disable=SC2034,SC2329 # SUITE_* and the uname stub are used by the eval-defined _suite_timeout_for
    dar2267=$(eval "$fn2267"; uname() { printf 'Darwin\n'; }; SUITE_TIMEOUT=600; SUITE_TIMEOUT_EXPLICIT=''; SUITE_TIER_MODE=all; GUARD_CORPUS_TIER=''; _suite_timeout_for "$p2267")
    if [ "$dar2267" = "$((lin2267 * 2))" ]; then
      pass "2267: Darwin cap ${dar2267}s for '$p2267' is 2x its Linux cap ${lin2267}s"
    else
      fail "2267: Darwin cap '${dar2267}' for '$p2267' is not 2x its Linux cap '${lin2267}'"
    fi
  done
  for k2267 in "scripts/test-himmel-doctor.sh 604" "scripts/test-adopt-features.sh 1203" \
               "scripts/hooks/test-block-write-into-main-checkout-evaldata.sh 603" \
               "scripts/hooks/test-block-unresolved-cr-merge.sh 604" "scripts/hooks/test-block-primary-git-writes.sh 603" \
               "scripts/hooks/test-block-edit-live-settings.sh 1803" "scripts/hooks/test-block-destructive-commands-d.sh 1204" \
               "scripts/hooks/test-block-bare-qmd-query.sh 604"; do
    s2267=${k2267% *}; d2267=${k2267#* }
    # shellcheck disable=SC2034,SC2329 # SUITE_* and the uname stub are used by the eval-defined _suite_timeout_for
    cap2267=$(eval "$fn2267"; uname() { printf 'Darwin\n'; }; SUITE_TIMEOUT=600; SUITE_TIMEOUT_EXPLICIT=''; SUITE_TIER_MODE=all; GUARD_CORPUS_TIER=''; _suite_timeout_for "$s2267")
    if [ "$cap2267" -gt "$d2267" ] 2>/dev/null; then
      pass "2267: Darwin cap ${cap2267}s for '$s2267' clears its 40664974972 kill at ${d2267}s"
    else
      fail "2267: Darwin cap '${cap2267}' for '$s2267' does not clear its 40664974972 kill at ${d2267}s"
    fi
  done
  for m2267 in "scripts/ci/test-tier-replay.sh 874" "scripts/cr/test-pr-check-rounds.sh 1700" "scripts/ci/test-run-shell-tests.sh 911" \
               "scripts/hooks/test-block-write-into-main-checkout-evaldata.sh 1203"; do
    s2267=${m2267% *}; d2267=${m2267#* }
    # shellcheck disable=SC2034,SC2329 # SUITE_* and the uname stub are used by the eval-defined _suite_timeout_for
    cap2267=$(eval "$fn2267"; uname() { printf 'Darwin\n'; }; SUITE_TIMEOUT=600; SUITE_TIMEOUT_EXPLICIT=''; SUITE_TIER_MODE=all; GUARD_CORPUS_TIER=''; _suite_timeout_for "$s2267")
    if [ "$cap2267" -ge $((d2267 * 2)) ] 2>/dev/null; then
      pass "2267: Darwin cap ${cap2267}s for '$s2267' is at least 2x its measured ${d2267}s"
    else
      fail "2267: Darwin cap '${cap2267}' for '$s2267' is under 2x its measured ${d2267}s"
    fi
  done
fi

echo "== Case 19: --pr / SUITE_REPORT_PR after-report posting =="
sb19=$(mktemp -d "${TMPDIR:-/tmp}/rst-case19.XXXXXX") || { fail "19: mktemp failed"; sb19=""; }
if [ -n "$sb19" ]; then
cat > "$sb19/test-pass.sh" <<'SHEOF'
#!/usr/bin/env bash
exit 0
SHEOF
chmod +x "$sb19/test-pass.sh"

mk_gh19() {
  cat > "$1" <<GHEOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$sb19/gh.log"
exit $2
GHEOF
  chmod +x "$1"
}

gh19a="$sb19/gh-19a"
mk_gh19 "$gh19a" 0
rm -f "$sb19/gh.log"
out19a=$(GH_CMD="$gh19a" bash "$RUNNER" "$sb19" --pr 77 2>&1)
rc19a=$?
gh19a_log=$(cat "$sb19/gh.log" 2>/dev/null)
if [ "$rc19a" -eq 0 ] && grepq "$gh19a_log" -F 'pr comment 77' \
   && grepq "$gh19a_log" -F '== Summary ==' \
   && grepq "$gh19a_log" -F 'PASS:' \
   && grepq "$gh19a_log" -F "scope: $sb19"; then
  pass "19a: --pr 77 posts the SUMMARY block (incl. scope: <scan-root>), run exit unaffected"
else
  fail "19a: --pr 77 -> rc=$rc19a gh.log='$gh19a_log' output: $out19a"
fi

gh19b="$sb19/gh-19b"
mk_gh19 "$gh19b" 0
rm -f "$sb19/gh.log"
out19b=$(GH_CMD="$gh19b" bash "$RUNNER" "$sb19" 2>&1)
rc19b=$?
if [ "$rc19b" -eq 0 ] && [ ! -s "$sb19/gh.log" ]; then
  pass "19b: no --pr/no env -> gh never invoked"
else
  fail "19b: expected gh untouched; rc=$rc19b gh.log='$(cat "$sb19/gh.log" 2>/dev/null)' output: $out19b"
fi

gh19c="$sb19/gh-19c"
mk_gh19 "$gh19c" 0
rm -f "$sb19/gh.log"
out19c=$(GH_CMD="$gh19c" SUITE_REPORT_PR=88 bash "$RUNNER" "$sb19" 2>&1)
rc19c=$?
if [ "$rc19c" -eq 0 ] && grepq "$(cat "$sb19/gh.log" 2>/dev/null)" -F 'pr comment 88'; then
  pass "19c: SUITE_REPORT_PR=88 env alone posts"
else
  fail "19c: expected a post to PR 88; rc=$rc19c gh.log='$(cat "$sb19/gh.log" 2>/dev/null)' output: $out19c"
fi

gh19d="$sb19/gh-19d"
mk_gh19 "$gh19d" 1
rm -f "$sb19/gh.log"
out19d=$(GH_CMD="$gh19d" bash "$RUNNER" "$sb19" --pr 99 2>&1)
rc19d=$?
if [ "$rc19d" -eq 0 ] && grepq "$out19d" -F 'WARN' && grepq "$out19d" -F '99'; then
  pass "19d: gh post failure is best-effort — WARN printed, run exit unaffected"
else
  fail "19d: gh post failure -> rc=$rc19d output: $out19d"
fi

gh19g="$sb19/gh-19g"
cat > "$gh19g" <<'GHEOF'
#!/usr/bin/env bash
[ "${1:-}" = "pr" ] && [ "${2:-}" = "comment" ] && [ "${3:-}" = "88" ] \
  && [ "${4:-}" = "--body" ] && [ -n "${5:-}" ] || exit 64
echo "https://github.com/yotamleo-org/Himmel/pull/88#issuecomment-99887766"
exit 0
GHEOF
chmod +x "$gh19g"
out19g=$(PR_POLL_STATE_DIR="$sb19/pp" GH_CMD="$gh19g" bash "$RUNNER" "$sb19" --pr 88 2>&1)
rc19g=$?
if [ "$rc19g" -eq 0 ] && grepq "$out19g" -F 'NOTE: after-report posted to PR #88' \
   && awk -F'\t' 'NR==1 && $1=="99887766" && $3=="run-shell-tests" && $4=="88" {ok=1} END {exit !(ok && NR==1)}' "$sb19/pp/own-comments.tsv" 2>/dev/null; then
  pass "19-ledger: posted comment id is recorded in the own-comment ledger"
else
  fail "19-ledger: ledger missing id; rc=$rc19g ledger='$(cat "$sb19/pp/own-comments.tsv" 2>/dev/null)' output: $out19g"
fi

gh19h="$sb19/gh-19h"
cat > "$gh19h" <<'GHEOF'
#!/usr/bin/env bash
[ "${1:-}" = "pr" ] && [ "${2:-}" = "comment" ] && [ "${3:-}" = "89" ] \
  && [ "${4:-}" = "--body" ] && [ -n "${5:-}" ] || exit 64
echo "posted, no link"
exit 0
GHEOF
chmod +x "$gh19h"
out19h=$(PR_POLL_STATE_DIR="$sb19/pp-h" GH_CMD="$gh19h" bash "$RUNNER" "$sb19" --pr 89 2>&1)
rc19h=$?
if [ "$rc19h" -eq 0 ] && grepq "$out19h" -F 'NOTE: after-report posted to PR #89' \
   && grepq "$out19h" -F 'no comment id found' && [ ! -s "$sb19/pp-h/own-comments.tsv" ]; then
  pass "19-ledger-b: unparseable gh output surfaces the recording error without failing the post"
else
  fail "19-ledger-b: rc=$rc19h output: $out19h"
fi
if ! grepq "$out19a" -F 'no comment id found'; then
  pass "19-ledger-c: empty gh output records nothing and prints no recording error"
else
  fail "19-ledger-c: empty gh output printed a recording error: $out19a"
fi

gh19e="$sb19/gh-19e"
mk_gh19 "$gh19e" 0
rm -f "$sb19/gh.log"
out19e=$(GH_CMD="$gh19e" bash "$RUNNER" "$sb19" --list --pr 100 2>&1)
rc19e=$?
if [ "$rc19e" -eq 0 ] && [ ! -s "$sb19/gh.log" ]; then
  pass "19e: --list never posts even with --pr set"
else
  fail "19e: expected gh untouched under --list; rc=$rc19e gh.log='$(cat "$sb19/gh.log" 2>/dev/null)' output: $out19e"
fi

gh19f="$sb19/gh-19f"
mk_gh19 "$gh19f" 0
rm -f "$sb19/gh.log"
out19f=$(GH_CMD="$gh19f" bash "$RUNNER" "$sb19" --pr --list 2>&1)
rc19f=$?
if [ "$rc19f" -eq 1 ] && [ ! -s "$sb19/gh.log" ] && grepq "$out19f" -F 'requires a PR number'; then
  pass "19f: --pr --list refuses instead of consuming the flag"
else
  fail "19f: --pr --list -> rc=$rc19f gh.log='$(cat "$sb19/gh.log" 2>/dev/null)' output: $out19f"
fi

gh19g="$sb19/gh-19g"
mk_gh19 "$gh19g" 0
rm -f "$sb19/gh.log"
out19g=$(GH_CMD="$gh19g" SUITE_REPORT_PR='not-a-number' bash "$RUNNER" "$sb19" 2>&1)
rc19g=$?
if [ "$rc19g" -eq 1 ] && [ ! -s "$sb19/gh.log" ] && grepq "$out19g" -F 'must be a PR number'; then
  pass "19g: a malformed SUITE_REPORT_PR refuses instead of being silently used"
else
  fail "19g: SUITE_REPORT_PR='not-a-number' -> rc=$rc19g gh.log='$(cat "$sb19/gh.log" 2>/dev/null)' output: $out19g"
fi

gh19h="$sb19/gh-19h"
mk_gh19 "$gh19h" 0
rm -f "$sb19/gh.log"
out19h=$(GH_CMD="$gh19h" bash "$RUNNER" "$sb19" --changed-since HEAD --pr 77 2>&1)
rc19h=$?
gh19h_log=$(cat "$sb19/gh.log" 2>/dev/null)
if [ "$rc19h" -eq 0 ] && grepq "$gh19h_log" -F 'CHANGED-SINCE: HEAD'; then
  pass "19h: --changed-since + --pr posts a CHANGED-SINCE marker line"
else
  fail "19h: --changed-since + --pr -> rc=$rc19h gh.log='$gh19h_log' output: $out19h"
fi

rm -rf "$sb19"
fi


echo "== Case 22: --shard partitions the run list =="

mk_shard_sandbox() {
  mkdir -p "$1"
  local _i
  for _i in $(seq 1 "$2"); do
    cat > "$1/test-s${_i}.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "${0%.sh}.sentinel"
exit 0
SHEOF
    chmod +x "$1/test-s${_i}.sh"
  done
}

run_lines() { grep -F '[RUN ] ' <<< "$1" | sed 's/^\[RUN \] //'; }

sb22a=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22a.XXXXXX") || { fail "22a: mktemp failed"; sb22a=""; }
if [ -n "$sb22a" ]; then
mk_shard_sandbox "$sb22a" 7
full22a=$(run_lines "$(bash "$RUNNER" --list "$sb22a" 2>&1)")
s122a=$(run_lines "$(bash "$RUNNER" --list --shard 1/3 "$sb22a" 2>&1)")
s222a=$(run_lines "$(bash "$RUNNER" --list --shard 2/3 "$sb22a" 2>&1)")
s322a=$(run_lines "$(bash "$RUNNER" --list --shard 3/3 "$sb22a" 2>&1)")
union22a=$(printf '%s\n%s\n%s\n' "$s122a" "$s222a" "$s322a" | grep -v '^$' | sort)
dupes22a=$(printf '%s\n%s\n%s\n' "$s122a" "$s222a" "$s322a" | grep -v '^$' | sort | uniq -d)
if [ "$union22a" = "$(sort <<< "$full22a")" ] && [ -z "$dupes22a" ] \
   && [ -n "$s122a" ] && [ -n "$s222a" ] && [ -n "$s322a" ]; then
  pass "22a: shards 1..3 union to the full run list, pairwise disjoint, none empty"
else
  fail "22a: partition broken; full='$full22a' s1='$s122a' s2='$s222a' s3='$s322a' dupes='$dupes22a'"
fi

again22b=$(run_lines "$(bash "$RUNNER" --list --shard 2/3 "$sb22a" 2>&1)")
if [ "$s222a" = "$again22b" ]; then
  pass "22b: --list --shard 2/3 is deterministic across invocations"
else
  fail "22b: shard 2/3 differed between runs; first='$s222a' second='$again22b'"
fi

one22c=$(run_lines "$(bash "$RUNNER" --list --shard 1/1 "$sb22a" 2>&1)")
if [ "$one22c" = "$full22a" ]; then
  pass "22c: --shard 1/1 plans exactly the unsharded run list"
else
  fail "22c: --shard 1/1 diverged from the full plan; full='$full22a' got='$one22c'"
fi
rm -rf "$sb22a"
fi

sb22d=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22d.XXXXXX") || { fail "22d: mktemp failed"; sb22d=""; }
if [ -n "$sb22d" ]; then
mk_shard_sandbox "$sb22d" 3
for spec22d in '0/3' '4/3' 'abc' '1/0' '1/2/3' '/3' '1/' '-1/3' '1/-3' 'x/y' '' '3' \
               '1/18446744073709551618' '1/99999999999999999999' '99999999999999999999/3'; do
  out22d=$(bash "$RUNNER" --list --shard "$spec22d" "$sb22d" 2>&1); rc22d=$?
  if [ "$rc22d" -eq 2 ] && grepq "$out22d" -F -- '--shard'; then
    pass "22d: --shard '$spec22d' -> refused rc 2"
  else
    fail "22d: --shard '$spec22d' -> expected rc 2 with a --shard message, got rc=$rc22d; out: $out22d"
  fi
done
out22d2=$(bash "$RUNNER" --list "$sb22d" --shard 2>&1); rc22d2=$?
if [ "$rc22d2" -eq 2 ] && grepq "$out22d2" -F -- '--shard'; then
  pass "22d: --shard with no argument -> refused rc 2"
else
  fail "22d: --shard with no argument -> expected rc 2, got rc=$rc22d2; out: $out22d2"
fi
rm -rf "$sb22d"
fi

sb22e=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22e.XXXXXX") || { fail "22e: mktemp failed"; sb22e=""; }
if [ -n "$sb22e" ]; then
mk_shard_sandbox "$sb22e" 2
out22e=$(bash "$RUNNER" --shard 3/3 "$sb22e" 2>&1); rc22e=$?
if [ "$rc22e" -eq 0 ] && grepq "$out22e" -F '0 suites in this shard' && ! grepq "$out22e" -F 'refusing to report green'; then
  pass "22e: an empty shard (0 assigned) passes (exit 0) and says '0 suites in this shard'"
else
  fail "22e: expected exit 0 with '0 suites in this shard' for shard 3/3; rc=$rc22e out: $out22e"
fi
out22e1=$(bash "$RUNNER" --shard 1/3 "$sb22e" 2>&1); rc22e1=$?
out22e2=$(bash "$RUNNER" --shard 2/3 "$sb22e" 2>&1); rc22e2=$?
if [ "$rc22e1" -eq 0 ] && [ "$rc22e2" -eq 0 ]; then
  pass "22e: the non-empty shards of the same run still pass"
else
  fail "22e: expected shards 1/3 and 2/3 to pass; rc1=$rc22e1 rc2=$rc22e2; out1: $out22e1 out2: $out22e2"
fi
rm -rf "$sb22e"
fi

sb22f=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22f.XXXXXX") || { fail "22f: mktemp failed"; sb22f=""; }
fakebin22f=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22f-fakebin.XXXXXX") || { fail "22f: mktemp failed (fake git fixture)"; fakebin22f=""; }
if [ -n "$sb22f" ] && [ -n "$fakebin22f" ]; then
mk_docs_sandbox "$sb22f"
cat > "$fakebin22f/git" <<'SHEOF'
#!/usr/bin/env bash
case "$1" in
  rev-parse)
    _ref=
    for _a in "$@"; do _ref="$_a"; done
    case "$_ref" in
      -*) exit 1 ;;
      *) printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef\n'; exit 0 ;;
    esac
    ;;
  diff)
    [ -f "${GIT_FAKE_DIFF:-}" ] && cat "${GIT_FAKE_DIFF:-}"
    ;;
  ls-files)
    [ -f "${GIT_FAKE_UNTRACKED:-}" ] && cat "${GIT_FAKE_UNTRACKED:-}"
    ;;
esac
exit 0
SHEOF
chmod +x "$fakebin22f/git"
diff22f="$sb22f/diff.txt"; printf 'docs/foo.md\nREADME.md\n' > "$diff22f"
ok22f=1
for i22f in 1 2 3; do
  out22f=$(GIT_FAKE_DIFF="$diff22f" PATH="$fakebin22f:$PATH" \
    bash "$RUNNER" "$sb22f" --changed-since HEAD --shard "$i22f/3" 2>&1); rc22f=$?
  if [ "$rc22f" -ne 0 ] || ! grepq "$out22f" -F "docs-only diff — 0 shell suites needed"; then
    ok22f=0
    fail "22f: shard $i22f/3 on a docs-only diff -> expected the fast-lane pass; rc=$rc22f out: $out22f"
  fi
done
[ "$ok22f" -eq 1 ] && pass "22f: every shard reports the docs-only fast-lane pass, not the empty-shard refusal"
rm -rf "$sb22f" "$fakebin22f"
fi

sb22g=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22g.XXXXXX") || { fail "22g: mktemp failed"; sb22g=""; }
if [ -n "$sb22g" ]; then
mk_shard_sandbox "$sb22g" 6
g122g=$(run_lines "$(bash "$RUNNER" --list --skip-extra test-s1.sh --shard 1/2 "$sb22g" 2>&1)")
g222g=$(run_lines "$(bash "$RUNNER" --list --skip-extra test-s1.sh --shard 2/2 "$sb22g" 2>&1)")
want1_22g=$(printf '%s/test-s2.sh\n%s/test-s4.sh\n%s/test-s6.sh' "$sb22g" "$sb22g" "$sb22g")
want2_22g=$(printf '%s/test-s3.sh\n%s/test-s5.sh' "$sb22g" "$sb22g")
if [ "$g122g" = "$want1_22g" ] && [ "$g222g" = "$want2_22g" ]; then
  pass "22g: the shard split is over the filtered run list, not raw discovery"
else
  fail "22g: expected shard1={s2,s4,s6} shard2={s3,s5} (post-filter); got shard1='$g122g' shard2='$g222g'"
fi
skip22g=$(bash "$RUNNER" --list --skip-extra test-s1.sh --shard 2/2 "$sb22g" 2>&1)
if grepq "$skip22g" -F 'test-s1.sh' && grepq "$skip22g" -F '[SKIP]'; then
  pass "22g: a skipped suite is still reported on a shard that was not assigned it"
else
  fail "22g: expected a [SKIP] line for test-s1.sh on shard 2/2; out: $skip22g"
fi
rm -rf "$sb22g"
fi

sb22h=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22h.XXXXXX") || { fail "22h: mktemp failed"; sb22h=""; }
if [ -n "$sb22h" ]; then
mk_shard_sandbox "$sb22h" 4
cat > "$sb22h/test-s2.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "${0%.sh}.sentinel"
exit 1
SHEOF
chmod +x "$sb22h/test-s2.sh"
out22h1=$(bash "$RUNNER" --shard 1/2 "$sb22h" 2>&1); rc22h1=$?
ran22h1=$([ -f "$sb22h/test-s2.sentinel" ] && echo yes || echo no)
rm -f "$sb22h"/*.sentinel
out22h2=$(bash "$RUNNER" --shard 2/2 "$sb22h" 2>&1); rc22h2=$?
if [ "$rc22h1" -eq 0 ] && [ "$ran22h1" = no ] && [ "$rc22h2" -eq 1 ] \
   && [ -f "$sb22h/test-s2.sentinel" ] && [ ! -f "$sb22h/test-s1.sentinel" ]; then
  pass "22h: each shard executes only its own suites; a red suite reddens its shard alone"
else
  fail "22h: expected shard1 green without running s2, shard2 red running s2; rc1=$rc22h1 s2-in-shard1=$ran22h1 rc2=$rc22h2; out1: $out22h1 out2: $out22h2"
fi
rm -rf "$sb22h"
fi



echo "== Case 22-dur: --shard assigns by a duration bin-pack =="

sb22i=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22i.XXXXXX") || { fail "22i: mktemp failed"; sb22i=""; }
if [ -n "$sb22i" ]; then
mk_shard_sandbox "$sb22i" 6
led22i="$sb22i/durations.tsv"
{ printf '# suite\tseconds\n'
  printf '%s/test-s1.sh\t100\n' "$sb22i"
  printf '%s/test-s2.sh\t1\n'   "$sb22i"
  printf '%s/test-s3.sh\t90\n'  "$sb22i"
  printf '%s/test-s4.sh\t1\n'   "$sb22i"
  printf '%s/test-s5.sh\t1\n'   "$sb22i"
  printf '%s/test-s6.sh\t1\n'   "$sb22i"; } > "$led22i"
a22i=$(run_lines "$(SUITE_DURATIONS="$led22i" bash "$RUNNER" --list --shard 1/2 "$sb22i" 2>&1)")
b22i=$(run_lines "$(SUITE_DURATIONS="$led22i" bash "$RUNNER" --list --shard 2/2 "$sb22i" 2>&1)")
same22i=0
if grepq "$a22i" -Fx "$sb22i/test-s1.sh" && grepq "$a22i" -Fx "$sb22i/test-s3.sh"; then same22i=1; fi
if grepq "$b22i" -Fx "$sb22i/test-s1.sh" && grepq "$b22i" -Fx "$sb22i/test-s3.sh"; then same22i=1; fi
if [ "$same22i" -eq 0 ] && [ -n "$a22i" ] && [ -n "$b22i" ]; then
  pass "22i: the two heaviest suites land on different shards (round-robin collides them)"
else
  fail "22i: expected the heaviest two split across shards; shard1='$a22i' shard2='$b22i'"
fi

sum22i() {
  local _t=0 _p _s
  while IFS= read -r _p; do
    [ -n "$_p" ] || continue
    _s=$(awk -F'\t' -v k="$_p" '$1 == k { print $2 + 0; exit }' "$led22i")
    _t=$(( _t + ${_s:-0} ))
  done <<< "$1"
  printf '%s\n' "$_t"
}
ta22i=$(sum22i "$a22i"); tb22i=$(sum22i "$b22i")
slow22i=$ta22i; [ "$tb22i" -gt "$slow22i" ] && slow22i=$tb22i
if [ "$slow22i" -lt 191 ]; then
  pass "22i: slowest shard ${slow22i}s beats round-robin's 191s on the same ledger"
else
  fail "22i: slowest shard ${slow22i}s did not beat round-robin's 191s (shard1=${ta22i}s shard2=${tb22i}s)"
fi
rm -rf "$sb22i"
fi

sb22a=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22ia.XXXXXX") || { fail "22i-alone: mktemp failed"; sb22a=""; }
if [ -n "$sb22a" ]; then
mk_shard_sandbox "$sb22a" 4
led22a="$sb22a/durations.tsv"
{ printf '# suite\tseconds\n'
  printf '%s/test-s1.sh\t100\n' "$sb22a"
  printf '%s/test-s2.sh\t100\n' "$sb22a"
  printf '%s/test-s3.sh\t150\n' "$sb22a"
  printf '%s/test-s4.sh\t10\n'  "$sb22a"; } > "$led22a"
deny22a="$sb22a/deny.txt"
printf '# run alone\n*/test-s1.sh  fixed port\n*/test-s2.sh  tight budget\n' > "$deny22a"
a22a=$(run_lines "$(SUITE_PARALLEL_DENY="$deny22a" SUITE_DURATIONS="$led22a" bash "$RUNNER" --list --shard 1/2 "$sb22a" 2>&1)")
b22a=$(run_lines "$(SUITE_PARALLEL_DENY="$deny22a" SUITE_DURATIONS="$led22a" bash "$RUNNER" --list --shard 2/2 "$sb22a" 2>&1)")
same22a=0
if grepq "$a22a" -Fx "$sb22a/test-s1.sh" && grepq "$a22a" -Fx "$sb22a/test-s2.sh"; then same22a=1; fi
if grepq "$b22a" -Fx "$sb22a/test-s1.sh" && grepq "$b22a" -Fx "$sb22a/test-s2.sh"; then same22a=1; fi
cnt22a=$(printf '%s\n%s\n' "$a22a" "$b22a" | grep -c '/test-s')
if [ "$same22a" -eq 0 ] && [ "$cnt22a" -eq 4 ]; then
  pass "22i-alone: two run-alone suites land on different shards, every suite placed once"
else
  fail "22i-alone: run-alone suites share a shard or a suite is lost; shard1='$a22a' shard2='$b22a'"
fi
o22a=$(SUITE_PARALLEL_DENY="$sb22a/missing.txt" SUITE_DURATIONS="$led22a" bash "$RUNNER" --list --shard 1/2 "$sb22a" 2>&1); rc22a=$?
if [ "$rc22a" -ne 0 ] && grepq "$o22a" -F 'parallel deny-list'; then
  pass "22i-alone: an unreadable deny-list refuses the shard"
else
  fail "22i-alone: unreadable deny-list rc=$rc22a: $o22a"
fi
rm -rf "$sb22a"
fi

sb22j=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22j.XXXXXX") || { fail "22j: mktemp failed"; sb22j=""; }
if [ -n "$sb22j" ]; then
mk_shard_sandbox "$sb22j" 6
led22j="$sb22j/durations.tsv"
{ printf '# suite\tseconds\n'
  printf '%s/test-s1.sh\t50\n' "$sb22j"
  printf '%s/test-s2.sh\t40\n' "$sb22j"
  printf '%s/test-s3.sh\t30\n' "$sb22j"; } > "$led22j"
full22j=$(run_lines "$(SUITE_DURATIONS="$led22j" bash "$RUNNER" --list "$sb22j" 2>&1)")
all22j=""
for i22j in 1 2 3; do
  all22j="${all22j}$(run_lines "$(SUITE_DURATIONS="$led22j" bash "$RUNNER" --list --shard "$i22j/3" "$sb22j" 2>&1)")
"
done
union22j=$(printf '%s' "$all22j" | grep -v '^$' | sort)
dupes22j=$(printf '%s' "$all22j" | grep -v '^$' | sort | uniq -d)
missing22j=""
for n22j in 4 5 6; do
  grepq "$union22j" -Fx "$sb22j/test-s${n22j}.sh" || missing22j="${missing22j}s${n22j} "
done
if [ "$union22j" = "$(sort <<< "$full22j")" ] && [ -z "$dupes22j" ] && [ -z "$missing22j" ]; then
  pass "22j: suites absent from the ledger are each assigned to exactly one shard"
else
  fail "22j: ledger-miss suites lost or duplicated; missing='$missing22j' dupes='$dupes22j' union='$union22j' full='$full22j'"
fi
rm -rf "$sb22j"
fi

sb22k=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22k.XXXXXX") || { fail "22k: mktemp failed"; sb22k=""; }
if [ -n "$sb22k" ]; then
mk_shard_sandbox "$sb22k" 6
rr1_22k=$(printf '%s/test-s1.sh\n%s/test-s3.sh\n%s/test-s5.sh' "$sb22k" "$sb22k" "$sb22k")
rr2_22k=$(printf '%s/test-s2.sh\n%s/test-s4.sh\n%s/test-s6.sh' "$sb22k" "$sb22k" "$sb22k")
empty22k="$sb22k/empty.tsv";  : > "$empty22k"
bad22k="$sb22k/bad.tsv";      printf 'not a ledger at all\nstill not\n<<<merge conflict\n' > "$bad22k"
miss22k="$sb22k/does-not-exist.tsv"
for led22k in "$miss22k" "$empty22k" "$bad22k"; do
  o1_22k=$(SUITE_DURATIONS="$led22k" bash "$RUNNER" --list --shard 1/2 "$sb22k" 2>&1); rc1_22k=$?
  o2_22k=$(SUITE_DURATIONS="$led22k" bash "$RUNNER" --list --shard 2/2 "$sb22k" 2>&1)
  if [ "$rc1_22k" -eq 0 ] \
     && [ "$(run_lines "$o1_22k")" = "$rr1_22k" ] \
     && [ "$(run_lines "$o2_22k")" = "$rr2_22k" ]; then
    pass "22k: unusable ledger ($(basename "$led22k")) -> the round-robin partition, exactly"
  else
    fail "22k: unusable ledger ($(basename "$led22k")) diverged; rc=$rc1_22k shard1='$(run_lines "$o1_22k")' shard2='$(run_lines "$o2_22k")' out1: $o1_22k"
  fi
done
o1miss_22k=$(SUITE_DURATIONS="$miss22k" bash "$RUNNER" --list --shard 1/2 "$sb22k" 2>&1)
o1bad_22k=$(SUITE_DURATIONS="$bad22k" bash "$RUNNER" --list --shard 1/2 "$sb22k" 2>&1)
if grepq "$o1miss_22k" -F 'falling back to round-robin' \
   && ! grepq "$o1bad_22k" -F 'falling back to round-robin'; then
  pass "22k: the missing ledger announces the fallback; a junk one does not"
else
  fail "22k: fallback notice misplaced; miss: $o1miss_22k --- bad: $o1bad_22k"
fi
o1empty_22k=$(SUITE_DURATIONS="$empty22k" bash "$RUNNER" --list --shard 1/2 "$sb22k" 2>&1)
if grepq "$o1bad_22k" -F 'parsed 0 rows' \
   && grepq "$o1empty_22k" -F 'parsed 0 rows' \
   && ! grepq "$o1miss_22k" -F 'parsed 0 rows'; then
  pass "22k: a present ledger parsing 0 rows says so once; a missing one does not (it has its own notice)"
else
  fail "22k: 0-row notice misplaced; bad: $o1bad_22k --- empty: $o1empty_22k --- miss: $o1miss_22k"
fi
rm -rf "$sb22k"
fi

sb22l=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22l.XXXXXX") || { fail "22l: mktemp failed"; sb22l=""; }
if [ -n "$sb22l" ]; then
mk_shard_sandbox "$sb22l" 7
led22l="$sb22l/durations.tsv"
{ printf '# suite\tseconds\n'
  printf '%s/test-s1.sh\t389\n' "$sb22l"
  printf '%s/test-s2.sh\t330\n' "$sb22l"
  printf '%s/test-s3.sh\t12\n'  "$sb22l"
  printf '%s/test-s4.sh\t7\n'   "$sb22l"
  printf '%s/test-s5.sh\t3\n'   "$sb22l"; } > "$led22l"
full22l=$(run_lines "$(SUITE_DURATIONS="$led22l" bash "$RUNNER" --list "$sb22l" 2>&1)")
s122l=$(run_lines "$(SUITE_DURATIONS="$led22l" bash "$RUNNER" --list --shard 1/3 "$sb22l" 2>&1)")
s222l=$(run_lines "$(SUITE_DURATIONS="$led22l" bash "$RUNNER" --list --shard 2/3 "$sb22l" 2>&1)")
s322l=$(run_lines "$(SUITE_DURATIONS="$led22l" bash "$RUNNER" --list --shard 3/3 "$sb22l" 2>&1)")
union22l=$(printf '%s\n%s\n%s\n' "$s122l" "$s222l" "$s322l" | grep -v '^$' | sort)
dupes22l=$(printf '%s\n%s\n%s\n' "$s122l" "$s222l" "$s322l" | grep -v '^$' | sort | uniq -d)
if [ "$union22l" = "$(sort <<< "$full22l")" ] && [ -z "$dupes22l" ] \
   && [ -n "$s122l" ] && [ -n "$s222l" ] && [ -n "$s322l" ]; then
  pass "22l: under a ledger, shards 1..3 still union to the full run list, pairwise disjoint"
else
  fail "22l: bin-pack partition broken; full='$full22l' s1='$s122l' s2='$s222l' s3='$s322l' dupes='$dupes22l'"
fi
again22l=$(run_lines "$(SUITE_DURATIONS="$led22l" bash "$RUNNER" --list --shard 2/3 "$sb22l" 2>&1)")
if [ "$s222l" = "$again22l" ]; then
  pass "22l: the bin-pack is deterministic across invocations"
else
  fail "22l: shard 2/3 differed between runs; first='$s222l' second='$again22l'"
fi
own22l=""
for sh22l in "$s122l" "$s222l" "$s322l"; do
  if grepq "$sh22l" -Fx "$sb22l/test-s1.sh"; then own22l="$sh22l"; fi
done
if [ "$own22l" = "$sb22l/test-s1.sh" ]; then
  pass "22l: the 389s suite is the whole of its shard — the floor the ticket names"
else
  fail "22l: expected the 389s suite alone on its shard; got '$own22l'"
fi
rm -rf "$sb22l"
fi


# shellcheck disable=SC2016
rst_tool_stub() {
  mkdir -p "$1"
  { printf '#!/usr/bin/env bash\n'
    printf 'for _a in "$@"; do\n'
    printf '  if printf %s "$_a" | grep -qF -- %s; then exit 1; fi\n' "'%s'" "'$3'"
    printf 'done\n'
    printf 'exec %s "$@"\n' "$4"; } > "$1/$2"
  chmod +x "$1/$2"
}

sb22m=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22m.XXXXXX") || { fail "22m: mktemp failed"; sb22m=""; }
real_sort_22m=$(command -v sort)
real_awk_22m=$(command -v awk)
if [ -n "$sb22m" ] && [ -n "$real_sort_22m" ] && [ -n "$real_awk_22m" ]; then
mk_shard_sandbox "$sb22m" 6
led22m="$sb22m/durations.tsv"
{ printf '# suite\tseconds\n'
  printf '%s/test-s1.sh\t100\n' "$sb22m"
  printf '%s/test-s2.sh\t1\n'   "$sb22m"
  printf '%s/test-s3.sh\t90\n'  "$sb22m"
  printf '%s/test-s4.sh\t1\n'   "$sb22m"
  printf '%s/test-s5.sh\t1\n'   "$sb22m"
  printf '%s/test-s6.sh\t1\n'   "$sb22m"; } > "$led22m"

rst_tool_stub "$sb22m/stub-m" sort '-k1,1r'  "$real_sort_22m"
rst_tool_stub "$sb22m/stub-n" awk  '%012d'   "$real_awk_22m"
rst_tool_stub "$sb22m/stub-o" awk  'load['   "$real_awk_22m"
rst_tool_stub "$sb22m/stub-p" awk  'me='     "$real_awk_22m"

for case22m in "m:the pack sort" "n:the join and its median" "o:the packer" "p:the verify"; do
  id22m="22${case22m%%:*}"
  what22m="${case22m#*:}"
  o22m=$(PATH="$sb22m/stub-${case22m%%:*}:$PATH" SUITE_DURATIONS="$led22m" \
    bash "$RUNNER" --list --shard 1/2 "$sb22m" 2>&1); rc22m=$?
  if [ "$rc22m" -ne 0 ] \
     && [ -z "$(run_lines "$o22m")" ] \
     && grepq "$o22m" -F 'refusing to report green'; then
    pass "$id22m: killing $what22m refuses — no suite is silently dropped or re-partitioned"
  else
    fail "$id22m: killing $what22m did not refuse; rc=$rc22m shard1='$(run_lines "$o22m")' out: $o22m"
  fi
done

o22mc=$(SUITE_DURATIONS="$led22m" bash "$RUNNER" --list --shard 1/2 "$sb22m" 2>&1); rc22mc=$?
if [ "$rc22mc" -eq 0 ] && [ "$(run_lines "$o22mc")" = "$sb22m/test-s1.sh" ]; then
  pass "22m-p: control — the same ledger and sandbox bin-pack normally with every tool working"
else
  fail "22m-p: control did not bin-pack; rc=$rc22mc shard1='$(run_lines "$o22mc")' out: $o22mc"
fi
rm -rf "$sb22m"
fi

sb22q=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22q.XXXXXX") || { fail "22q: mktemp failed"; sb22q=""; }
real_awk_22q=$(command -v awk)
if [ -n "$sb22q" ] && [ -n "$real_awk_22q" ]; then
mk_shard_sandbox "$sb22q" 6
led22q="$sb22q/durations.tsv"
{ printf '# suite\tseconds\n'
  printf '%s/test-s1.sh\t100\n' "$sb22q"
  printf '%s/test-s2.sh\t1\n'   "$sb22q"
  printf '%s/test-s3.sh\t90\n'  "$sb22q"
  printf '%s/test-s4.sh\t1\n'   "$sb22q"
  printf '%s/test-s5.sh\t1\n'   "$sb22q"
  printf '%s/test-s6.sh\t1\n'   "$sb22q"; } > "$led22q"

mkdir -p "$sb22q/stub-q"
# shellcheck disable=SC2016
{ printf '#!/usr/bin/env bash\n'
  printf 'for _a in "$@"; do\n'
  printf '  if grep -qF -- %s <<< "$_a"; then\n' "'%012d'"
  printf '    _ledger="${@: -1}"\n'
  printf '    _short=$(mktemp "%s/rst-case22q-short.XXXXXX")\n' "$sb22q"
  printf '    head -n 2 "$_ledger" > "$_short"\n'
  printf '    set -- "${@:1:$(($#-1))}" "$_short"\n'
  printf '    exec %s "$@"\n' "$real_awk_22q"
  printf '  fi\n'
  printf 'done\n'
  printf 'exec %s "$@"\n' "$real_awk_22q"; } > "$sb22q/stub-q/awk"
chmod +x "$sb22q/stub-q/awk"

o22q=$(PATH="$sb22q/stub-q:$PATH" SUITE_DURATIONS="$led22q" \
  bash "$RUNNER" --list --shard 1/2 "$sb22q" 2>&1); rc22q=$?
if [ "$rc22q" -ne 0 ] \
   && [ -z "$(run_lines "$o22q")" ] \
   && grepq "$o22q" -F 'refusing to report green' \
   && grepq "$o22q" -F 'ledger bytes'; then
  pass "22q: a clean short read (rc=0, still a complete plan) is caught by bytes consumed, not completeness"
else
  fail "22q: short read not refused; rc=$rc22q shard1='$(run_lines "$o22q")' out: $o22q"
fi
rm -rf "$sb22q"
fi

sb22r=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22r.XXXXXX") || { fail "22r: mktemp failed"; sb22r=""; }
real_awk_22r=$(command -v awk)
if [ -n "$sb22r" ] && [ -n "$real_awk_22r" ]; then
mk_shard_sandbox "$sb22r" 6
led22r="$sb22r/durations.tsv"
{ printf '# suite\tseconds\n'
  printf '%s/test-s1.sh\t100\n' "$sb22r"
  printf '%s/test-s2.sh\t1\n'   "$sb22r"
  printf '%s/test-s3.sh\t90\n'  "$sb22r"
  printf '%s/test-s4.sh\t1\n'   "$sb22r"
  printf '%s/test-s5.sh\t1\n'   "$sb22r"
  printf '%s/test-s6.sh\t1\n'   "$sb22r"; } > "$led22r"

mkdir -p "$sb22r/stub-r"
# shellcheck disable=SC2016
{ printf '#!/usr/bin/env bash\n'
  printf 'for _a in "$@"; do\n'
  printf '  if grep -qF -- %s <<< "$_a"; then\n' "'%012d'"
  printf '    %s "$@"\n' "$real_awk_22r"
  printf '    exit 7\n'
  printf '  fi\n'
  printf 'done\n'
  printf 'exec %s "$@"\n' "$real_awk_22r"; } > "$sb22r/stub-r/awk"
chmod +x "$sb22r/stub-r/awk"

o22r=$(PATH="$sb22r/stub-r:$PATH" SUITE_DURATIONS="$led22r" \
  bash "$RUNNER" --list --shard 1/2 "$sb22r" 2>&1); rc22r=$?
if [ "$rc22r" -ne 0 ] \
   && [ -z "$(run_lines "$o22r")" ] \
   && grepq "$o22r" -F 'refusing to report green' \
   && grepq "$o22r" -F 'pipeline exited'; then
  pass "22r: a join that exits 7 after printing a complete plan is refused via the pipeline exit status"
else
  fail "22r: exit-after-print not refused; rc=$rc22r shard1='$(run_lines "$o22r")' out: $o22r"
fi
rm -rf "$sb22r"
fi

sb22s=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22s.XXXXXX") || { fail "22s: mktemp failed"; sb22s=""; }
if [ -n "$sb22s" ]; then
mk_shard_sandbox "$sb22s" 7
led22s="$sb22s/durations.tsv"
{ printf '# suite\tseconds\n'
  printf '%s/test-s1.sh\t389\n' "$sb22s"
  printf '%s/test-s2.sh\t330\n' "$sb22s"
  printf '%s/test-s3.sh\t12\n'  "$sb22s"
  printf '%s/test-s4.sh\t7\n'   "$sb22s"
  printf '%s/test-s5.sh\t3\n'   "$sb22s"; } > "$led22s"
s122s_1=$(run_lines "$(SUITE_DURATIONS="$led22s" bash "$RUNNER" --list --shard 1/3 "$sb22s" 2>&1)")
s122s_2=$(run_lines "$(SUITE_DURATIONS="$led22s" bash "$RUNNER" --list --shard 1/3 "$sb22s" 2>&1)")
s222s_1=$(run_lines "$(SUITE_DURATIONS="$led22s" bash "$RUNNER" --list --shard 2/3 "$sb22s" 2>&1)")
s222s_2=$(run_lines "$(SUITE_DURATIONS="$led22s" bash "$RUNNER" --list --shard 2/3 "$sb22s" 2>&1)")
if [ "$s122s_1" = "$s122s_2" ] && [ "$s222s_1" = "$s222s_2" ] \
   && [ -n "$s122s_1" ] && [ -n "$s222s_1" ]; then
  pass "22s: shard 1/3 and 2/3 are byte-identical across repeated invocations under the new checks"
else
  fail "22s: plan moved under the new checks; s1a='$s122s_1' s1b='$s122s_2' s2a='$s222s_1' s2b='$s222s_2'"
fi
rm -rf "$sb22s"
fi

sb22t=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22t.XXXXXX") || { fail "22t: mktemp failed"; sb22t=""; }
if [ -n "$sb22t" ]; then
mk_shard_sandbox "$sb22t" 3
led22t="$sb22t/durations.tsv"
{ printf '# suite\tseconds\n'
  printf '%s/test-s1.sh\t100\n' "$sb22t"
  printf '%s/test-s4.sh\t1\n'   "$sb22t"; } > "$led22t"
full22t=$(run_lines "$(SUITE_DURATIONS="$led22t" bash "$RUNNER" --list "$sb22t" 2>&1)")
all22t=""
for i22t in 1 2; do
  all22t="${all22t}$(run_lines "$(SUITE_DURATIONS="$led22t" bash "$RUNNER" --list --shard "$i22t/2" "$sb22t" 2>&1)")
"
done
union22t=$(printf '%s' "$all22t" | grep -v '^$' | sort)
dupes22t=$(printf '%s' "$all22t" | grep -v '^$' | sort | uniq -d)
if [ "$union22t" = "$(sort <<< "$full22t")" ] && [ -z "$dupes22t" ]; then
  pass "22t: a deleted-suite ledger row does not drop or duplicate any suite"
else
  fail "22t: deleted-suite row broke the partition; union='$union22t' full='$full22t' dupes='$dupes22t'"
fi
own22t=""
for i22t in 1 2; do
  sh22t=$(run_lines "$(SUITE_DURATIONS="$led22t" bash "$RUNNER" --list --shard "$i22t/2" "$sb22t" 2>&1)")
  if grepq "$sh22t" -Fx "$sb22t/test-s1.sh"; then own22t="$sh22t"; fi
done
if [ "$own22t" = "$sb22t/test-s1.sh" ]; then
  pass "22t: s1 is alone on its shard — the deleted row's 1s entered the median (1s), not the 100s a filtered row would leave"
else
  fail "22t: expected s1 alone (median=1s from the deleted row); got '$own22t'"
fi
rm -rf "$sb22t"
fi

sb22u=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22u.XXXXXX") || { fail "22u: mktemp failed"; sb22u=""; }
if [ -n "$sb22u" ]; then
mk_shard_sandbox "$sb22u" 3
led22u="$sb22u/durations.tsv"
{ printf '# suite\tseconds\n'
  printf '%s/test-s1.sh\t100\n' "$sb22u"
  printf '%s/test-s2.sh\t1\n'   "$sb22u"
  printf '%s/test-s3.sh\t1' "$sb22u"; } > "$led22u"
if [ -n "$(tail -c 1 "$led22u")" ]; then
  o22u=$(SUITE_DURATIONS="$led22u" bash "$RUNNER" --list --shard 1/2 "$sb22u" 2>&1); rc22u=$?
  if [ "$rc22u" -eq 0 ] \
     && [ -n "$(run_lines "$o22u")" ] \
     && ! grepq "$o22u" -F 'refusing to report green'; then
    pass "22u: a ledger without a final trailing newline is not spuriously refused"
  else
    fail "22u: no-trailing-newline ledger wrongly refused; rc=$rc22u out: $o22u"
  fi
else
  fail "22u: sandbox setup did not produce a no-trailing-newline ledger"
fi
rm -rf "$sb22u"
fi

sb22v=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22v.XXXXXX") || { fail "22v: mktemp failed"; sb22v=""; }
real_wc_22v=$(command -v wc)
if [ -n "$sb22v" ] && [ -n "$real_wc_22v" ]; then
mk_shard_sandbox "$sb22v" 3
led22v="$sb22v/durations.tsv"
{ printf '# suite\tseconds\n'
  printf '%s/test-s1.sh\t100\n' "$sb22v"
  printf '%s/test-s2.sh\t1\n'   "$sb22v"
  printf '%s/test-s3.sh\t1\n'   "$sb22v"; } > "$led22v"

mkdir -p "$sb22v/stub-v"
# shellcheck disable=SC2016
{ printf '#!/usr/bin/env bash\n'
  printf 'if [ "$1" = "-c" ] && [ "$#" -eq 1 ]; then\n'
  printf '  n=$(%s -c)\n' "$real_wc_22v"
  printf '  printf "%%8s\\n" "$n"\n'
  printf '  exit 0\n'
  printf 'fi\n'
  printf 'exec %s "$@"\n' "$real_wc_22v"; } > "$sb22v/stub-v/wc"
chmod +x "$sb22v/stub-v/wc"

o22v=$(PATH="$sb22v/stub-v:$PATH" SUITE_DURATIONS="$led22v" \
  bash "$RUNNER" --list --shard 1/2 "$sb22v" 2>&1); rc22v=$?
if [ "$rc22v" -eq 0 ] \
   && [ -n "$(run_lines "$o22v")" ] \
   && ! grepq "$o22v" -F 'refusing to report green'; then
  pass "22v: a padded wc -c count (BSD/macOS-style) does not desync the bytes check"
else
  fail "22v: padded wc -c wrongly refused; rc=$rc22v out: $o22v"
fi
rm -rf "$sb22v"
fi

echo "== Case 23: scan root '.' covers scripts/ templates/ marketplace/ =="
repo23=$(cd "$RST_FIXTURE_DIR/../.." && pwd)
o23=$(cd "$repo23" && bash "$RUNNER" --list . 2>&1); rc23=$?
if [ "$rc23" -eq 0 ]; then
  pass "23a: --list . exits 0"
else
  fail "23a: --list . expected exit 0 got $rc23; out: $o23"
fi
for tree23 in scripts templates marketplace packaging; do
  if grepq "$o23" -E "^\[(RUN |SKIP)\] (\./)?${tree23}/"; then
    pass "23b: --list . lists a ${tree23}/ suite"
  else
    fail "23b: --list . lists no ${tree23}/ suite"
  fi
done

trees23=$(cd "$repo23" && git ls-files | grep -E '/test-[^/]*\.sh$' \
  | grep -v '/node_modules/' | grep -v '^archive/' | cut -d/ -f1 | sort -u)
missing23=""
for tree23 in $trees23; do
  grepq "$o23" -E "^\[(RUN |SKIP)\] (\./)?${tree23}/" || missing23="$missing23 $tree23"
done
if [ -n "$trees23" ] && [ -z "$missing23" ]; then
  pass "23c: every top-level tree with a tracked test-*.sh is covered by --list ."
else
  fail "23c: trees with tracked suites but absent from --list .:${missing23:- (git ls-files found none)}"
fi

if grepq "$o23" -E '^\[(RUN |SKIP)\] \./'; then
  fail "23d: --list . emits \"./\"-prefixed paths (ledger keys would all miss): $(grep -m1 -E '^\[(RUN |SKIP)\] \./' <<< "$o23")"
else
  pass "23d: --list . paths are repo-root-relative (ledger-keyable)"
fi

q23_ok() { [ -z "$1" ] || ! grep -qvE 'HIMMEL-[0-9]+' <<< "$1"; }
q23=$(grep -E '^\[SKIP\] (marketplace|templates)/' <<< "$o23")
if q23_ok "$q23"; then
  pass "23e: quarantined marketplace/templates suites (if any) are [SKIP]s that each name a ticket"
else
  fail "23e: every marketplace/templates [SKIP] must name a HIMMEL-N; got: $q23"
fi
if ! q23_ok $'[SKIP] marketplace/plugins/x/test-a.sh  # no ticket named here'; then
  pass "23e-control: a marketplace [SKIP] with no ticket is rejected"
else
  fail "23e-control: a ticketless marketplace [SKIP] was accepted"
fi
_TK='HIMMEL-'
if ! q23_ok "[SKIP] marketplace/plugins/x/test-a.sh  # ${_TK}1: ok"$'\n''[SKIP] templates/y/test-b.sh  # missing'; then
  pass "23e-control: one ticketless line among ticketed ones is rejected"
else
  fail "23e-control: a mixed set with one ticketless [SKIP] was accepted"
fi
if q23_ok "[SKIP] marketplace/plugins/x/test-a.sh  # ${_TK}1: ok" && q23_ok ""; then
  pass "23e-control: a ticketed [SKIP] and an empty set are accepted"
else
  fail "23e-control: a ticketed [SKIP] or the empty set was rejected"
fi

ci23="$repo23/.github/workflows/ci.yml"
dep_ln=$(grep -n 'run: bash marketplace/plugins/obsidian-triage/tools/ensure-deps.sh' "$ci23" | cut -d: -f1)
shard_ln=$(grep -nFx "      - run: bash scripts/ci/home-canary.sh --shard \${{ matrix.shard }}/\${{ needs.plan.outputs.shard_total || (github.event_name == 'pull_request' && 32 || 8) }} ." "$ci23" | cut -d: -f1)
if [ -n "$dep_ln" ] && [ -n "$shard_ln" ] && [ "$dep_ln" -lt "$shard_ln" ]; then
  pass "23f: ci.yml installs the tool deps before the shard run, and the shard run passes root ."
else
  fail "23f: ci.yml wiring — ensure-deps line='${dep_ln:-missing}' shard-with-root-. line='${shard_ln:-missing}' (deps must come first)"
fi
if [ -n "$dep_ln" ] && ! sed -n "$((dep_ln - 2)),$((dep_ln + 2))p" "$ci23" | grep -qE '\|\| *(true|:)|continue-on-error'; then # pipefail-ok: a 5-line sed window, far under the pipe buffer, so grep -q cannot SIGPIPE the producer
  pass "23f: the ensure-deps step is not swallowed (no || true, no continue-on-error)"
else
  fail "23f: the ensure-deps step is swallowed (|| true / continue-on-error near line ${dep_ln:-?})"
fi

echo "== Case 24: skipped=<n> counts passing suites that print a SKIP line =="
sb24=$(mktemp -d "${TMPDIR:-/tmp}/rst-case24.XXXXXX") || { fail "24: mktemp failed"; sb24=""; }
if [ -n "$sb24" ]; then
printf '#!/usr/bin/env bash\nexit 0\n' > "$sb24/test-pass.sh"
cat > "$sb24/test-mention.sh" <<'SHEOF'
#!/usr/bin/env bash
echo "ok - the SKIP list is honoured"
echo "  assertion: no SKIP leaked into the plan"
echo "not a SKIP: mid-line"
exit 0
SHEOF
cat > "$sb24/test-nested-summary.sh" <<'SHEOF'
#!/usr/bin/env bash
printf '== Summary ==\n PASS: 3\n SKIP: 0\n FAIL: 0\n'
exit 0
SHEOF
chmod +x "$sb24"/test-*.sh

out24a=$(bash "$RUNNER" "$sb24" 2>&1)
rc24a=$?
if [ "$rc24a" -eq 0 ] && grepq "$out24a" -F ' PASS: 3' && grepq "$out24a" -F ' SKIP: 0' \
   && grepq "$out24a" -F ' FAIL: 0' && grepq "$out24a" -F ' skipped=0' \
   && grepq "$out24a" -F 'OK: all 3 run suites passed (0 skipped) skipped=0'; then
  pass "24a: mid-line SKIP mentions and a nested ' SKIP: 0' count do not count; skipped=0 reported"
else
  fail "24a: expected rc=0, PASS: 3, SKIP: 0, FAIL: 0, skipped=0; rc=$rc24a output: $out24a"
fi

cat > "$sb24/test-skip-colon.sh" <<'SHEOF'
#!/usr/bin/env bash
echo "  SKIP: live path not available here"
exit 0
SHEOF
cat > "$sb24/test-skip-space.sh" <<'SHEOF'
#!/usr/bin/env bash
echo "SKIP no hermes on PATH" >&2
exit 0
SHEOF
chmod +x "$sb24"/test-*.sh
out24b=$(bash "$RUNNER" "$sb24" 2>&1)
rc24b=$?
if [ "$rc24b" -eq 0 ] && grepq "$out24b" -F ' PASS: 5' && grepq "$out24b" -F ' SKIP: 0' \
   && grepq "$out24b" -F ' FAIL: 0' && grepq "$out24b" -F ' skipped=2' \
   && grepq "$out24b" -F 'OK: all 5 run suites passed (0 skipped) skipped=2'; then
  pass "24b: two passing suites that print SKIP -> skipped=2, still counted in PASS, other fields unchanged"
else
  fail "24b: expected rc=0, PASS: 5, SKIP: 0, FAIL: 0, skipped=2; rc=$rc24b output: $out24b"
fi

cat > "$sb24/test-fail-skip.sh" <<'SHEOF'
#!/usr/bin/env bash
echo "SKIP: half the cases"
exit 1
SHEOF
chmod +x "$sb24"/test-*.sh
out24c=$(bash "$RUNNER" "$sb24" 2>&1)
rc24c=$?
if [ "$rc24c" -eq 1 ] && grepq "$out24c" -F ' FAIL: 1' && grepq "$out24c" -F ' skipped=2'; then
  pass "24c: a failing suite that prints SKIP is a FAIL and is not counted in skipped= (still 2), rc=1"
else
  fail "24c: expected rc=1, FAIL: 1, skipped=2; rc=$rc24c output: $out24c"
fi
rm -rf "$sb24"
fi

echo "== Case 25: a SKIP_LIST entry skipped everywhere, off-Linux skips still Linux-only =="
sb25=$(mktemp -d "${TMPDIR:-/tmp}/rst-case25.XXXXXX") || { fail "25: mktemp failed"; sb25=""; }
fakebin25=$(mktemp -d "${TMPDIR:-/tmp}/rst-case25-fakebin.XXXXXX") || { fail "25: fakebin mktemp failed"; fakebin25=""; }
[ -n "$sb25" ] && [ -z "$fakebin25" ] && { rm -rf "$sb25"; sb25=""; }
[ -z "$sb25" ] && [ -n "$fakebin25" ] && { rm -rf "$fakebin25"; fakebin25=""; }
if [ -n "$sb25" ] && [ -n "$fakebin25" ]; then
mkdir -p "$sb25/scripts"
cat > "$sb25/scripts/test-plugin-test.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/adopt-ran.sentinel"
exit 0
SHEOF
chmod +x "$sb25/scripts/test-plugin-test.sh"
sentinel25="$sb25/scripts/adopt-ran.sentinel"
mkdir -p "$sb25/scripts/vm"
cat > "$sb25/scripts/vm/test-vm-clone-lib.sh" <<'SHEOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/vmclone-ran.sentinel"
exit 0
SHEOF
chmod +x "$sb25/scripts/vm/test-vm-clone-lib.sh"
vmsentinel25="$sb25/scripts/vm/vmclone-ran.sentinel"

for os25 in Linux Darwin; do
  cat > "$fakebin25/uname" <<SHEOF
#!/usr/bin/env bash
echo "$os25"
SHEOF
  chmod +x "$fakebin25/uname"
  rm -f "$sentinel25" "$vmsentinel25"
  out25=$(HIMMEL_RUNTIME_PREFLIGHT=0 PATH="$fakebin25:$PATH" bash "$RUNNER" "$sb25/scripts" 2>&1); rc25=$?
  if [ ! -f "$sentinel25" ] && grepq "$out25" -E '\[SKIP\] .*test-plugin-test\.sh .*self-bootstraps a plugin'; then
    pass "25a: uname=$os25 -> scripts/test-plugin-test.sh SKIPped with its SKIP_LIST reason, not run"
  else
    fail "25a: uname=$os25 -> expected loud SKIP_LIST skip; rc=$rc25 sentinel=$([ -f "$sentinel25" ] && echo yes || echo no); out: $out25"
  fi
  if [ "$os25" = "Linux" ]; then
    if [ "$rc25" -eq 0 ] && [ -f "$vmsentinel25" ] && grepq "$out25" -E '\[PASS\] .*test-vm-clone-lib\.sh' && ! grepq "$out25" -E '\[SKIP\] .*test-vm-clone-lib\.sh'; then
      pass "25b: uname=Linux -> scripts/vm/test-vm-clone-lib.sh RUNS and passes, rc=0"
    else
      fail "25b: uname=Linux -> expected test-vm-clone-lib.sh to run, rc=0; rc=$rc25 sentinel=$([ -f "$vmsentinel25" ] && echo yes || echo no); out: $out25"
    fi
  else
    if [ "$rc25" -eq 1 ] && [ ! -f "$vmsentinel25" ] && grepq "$out25" -E '\[SKIP\] .*test-vm-clone-lib\.sh .*skipped off-Linux only'; then
      pass "25c: uname=$os25 -> scripts/vm/test-vm-clone-lib.sh SKIPped with its off-Linux reason, not run, rc=1"
    else
      fail "25c: uname=$os25 -> expected loud off-Linux skip, rc=1; rc=$rc25 sentinel=$([ -f "$vmsentinel25" ] && echo yes || echo no); out: $out25"
    fi
  fi
done
rm -rf "$sb25" "$fakebin25"
fi

echo "== Case 26: a SKIP_LIST reason is read from SUITE_REASONS_TSV =="
_sb26_base="${TMPDIR:-${HOME:-.}/himmel_tmp}"
mkdir -p "$_sb26_base" 2>/dev/null || _sb26_base="."
sb26=$(mktemp -d "${_sb26_base%/}/rst-case26.XXXXXX") || { fail "26: mktemp failed"; sb26=""; }
if [ -n "$sb26" ]; then
mkdir -p "$sb26/scripts"
printf '#!/usr/bin/env bash\nexit 0\n' > "$sb26/scripts/test-plugin-test.sh"
chmod +x "$sb26/scripts/test-plugin-test.sh"
printf 'skip\tscripts/test-plugin-test.sh\treason from the data file\n' > "$sb26/reasons.tsv"
out26=$(HIMMEL_RUNTIME_PREFLIGHT=0 SUITE_REASONS_TSV="$sb26/reasons.tsv" bash "$RUNNER" "$sb26/scripts" 2>&1); rc26=$?
if grepq "$out26" -E '\[SKIP\] .*test-plugin-test\.sh .*reason from the data file'; then
  pass "26a: the SKIP reason is the one in SUITE_REASONS_TSV"
else
  fail "26a: expected the TSV reason in the SKIP line; rc=$rc26; out: $out26"
fi
rm -rf "$sb26"
fi

live="$SUITE_LOCK_SANDBOX/caller-live.jsonl"
: > "$live"
# shellcheck disable=SC2016
iso=$(env HIMMEL_CGROUP_EVENTS_LEDGER="$live" HIMMEL_BATCH_SCOPE='' bash -c '. "$1"
  printf "%s\n%s\n%s\n" "$HIMMEL_CGROUP_EVENTS_LEDGER" "$SUITE_LOCK_SANDBOX" "$HIMMEL_BATCH_SCOPE"' _ "$RST_FIXTURE_DIR/run-shell-tests-fixture.sh" 2>&1)
{ read -r iso_ledger; read -r iso_box; read -r iso_scope; } <<< "$iso"
if [ -n "$iso_box" ] && [ "$iso_ledger" = "$iso_box/cgroup-events.jsonl" ] && [ "$iso_scope" = 1 ] && [ ! -s "$live" ]; then
  pass "fixture redirects the cgroup ledger into its sandbox"
else
  fail "fixture leaves the caller's cgroup ledger or batch scope in place: $iso"
fi

echo "== Case 35: bwrap sandbox hides the host HOME and keeps suite writes out of it =="
_in_sandbox=0
[ ! -e /run/.himmel-suite-sandbox ] || _in_sandbox=1
if [ "$_in_sandbox" -eq 0 ] && command -v bwrap >/dev/null 2>&1 && bwrap --die-with-parent --ro-bind / / --dev /dev true >/dev/null 2>&1; then
  sb35=$(tmpdir) || { fail "35: mktemp failed"; sb35=""; }
else
  printf '  SKIP  35-39: no bwrap namespace here, or this suite already runs inside the sandbox\n'
  sb35=""
fi
if [ -n "$sb35" ]; then
  mkdir -p "$sb35/scripts" "$sb35/home"
  echo secret > "$sb35/home/canary"
  cat > "$sb35/scripts/test-home.sh" <<'SHEOF'
#!/usr/bin/env bash
[ -e "$HOME/canary" ] && { echo "saw the host canary"; exit 1; }
: > "$HOME/pollution"
: > "$TMPDIR/scratch"
SHEOF
  out35=$(HOME="$sb35/home" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 bash "$RUNNER" "$sb35/scripts" 2>&1); rc35=$?
  if [ "$rc35" -eq 0 ] && [ ! -e "$sb35/home/pollution" ] && [ -f "$sb35/home/canary" ]; then
    pass "35a: sandboxed suite neither reads nor writes the host HOME"
  else
    fail "35a: rc=$rc35 pollution=$([ -e "$sb35/home/pollution" ] && echo yes || echo no); out: $out35"
  fi
  out35b=$(HOME="$sb35/home" SUITE_SANDBOX=off HIMMEL_RUNTIME_PREFLIGHT=0 bash "$RUNNER" "$sb35/scripts" 2>&1); rc35b=$?
  if [ "$rc35b" -eq 1 ] && grepq "$out35b" -F 'saw the host canary'; then
    pass "35b: control: without the sandbox the same suite sees the canary"
  else
    fail "35b: expected rc 1 with the canary seen; rc=$rc35b out: $out35b"
  fi

  echo "== Case 36: --classify names bwrap vs direct-host, with the reason =="
  mkdir -p "$sb35/scripts/lib"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$sb35/scripts/lib/test-afk-sudo.sh"
  out36=$(SUITE_SANDBOX=bwrap SUITE_DIRECT='*/test-home.sh an env list is ignored' bash "$RUNNER" --classify "$sb35/scripts" 2>&1); rc36=$?
  if [ "$rc36" -eq 0 ] \
     && grepq "$out36" -E '^\[BWRAP \] .*test-home\.sh$' \
     && grepq "$out36" -E '^\[DIRECT\] .*test-afk-sudo\.sh — checks real root ownership and file groups, which a user namespace does not map$' \
     && grepq "$out36" -F ' bwrap: 1' && grepq "$out36" -F ' direct: 1'; then
    pass "36: --classify splits the two lanes and runs nothing"
  else
    fail "36: rc=$rc36 out: $out36"
  fi

  echo "== Case 36b: a sandboxed suite has a session id of its own namespace =="
  mkdir -p "$sb35/suites36b"
  cat > "$sb35/suites36b/test-sid.sh" <<'SHEOF'
#!/usr/bin/env bash
inner=$(readlink /proc/self/ns/pid) || { echo "inner pid ns unreadable"; exit 1; }
[ -n "$PROBE_HOST_PIDNS" ] && [ -n "$inner" ] && [ "$inner" != "$PROBE_HOST_PIDNS" ] || { echo "pid ns not isolated (host=$PROBE_HOST_PIDNS inner=$inner)"; exit 1; }
sid=$(ps -o sid= -p "$$" | tr -d '[:space:]')
[ "${sid:-0}" -gt 0 ] || { echo "session id is ${sid:-empty}"; exit 1; }
SHEOF
  out36b=$(PROBE_HOST_PIDNS="$(readlink /proc/self/ns/pid)" SUITE_DIRECT='' HOME="$sb35/home" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 bash "$RUNNER" "$sb35/suites36b" 2>&1); rc36b=$?
  if [ "$rc36b" -eq 0 ] && grepq "$out36b" -F '[PASS]'; then
    pass "36b: ps reports a non-zero session id inside the sandbox"
  else
    fail "36b: rc=$rc36b out: $out36b"
  fi

  echo "== Case 38: a HOME that cannot be private is refused when forced; a sibling prefix is outside =="
  out38=$(HOME="$sb35/scripts" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 bash "$RUNNER" "$sb35/scripts" 2>&1); rc38=$?
  if [ "$rc38" -eq 2 ] && grepq "$out38" -F 'cannot be made private'; then
    pass "38a: forced bwrap with HOME inside the scan root -> rc 2"
  else
    fail "38a: expected rc 2; rc=$rc38 out: $out38"
  fi
  out38c=$(HOME="$sb35/home/../scripts" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 bash "$RUNNER" "$sb35/scripts" 2>&1); rc38c=$?
  if [ "$rc38c" -eq 2 ] && grepq "$out38c" -F 'cannot be made private'; then
    pass "38c: a HOME that only resolves into the scan root is refused too"
  else
    fail "38c: expected rc 2; rc=$rc38c out: $out38c"
  fi
  mkdir -p "$sb35/tree/scripts" "$sb35/tree-sibling"
  cp -R "$RST_FIXTURE_DIR" "$RST_FIXTURE_DIR/../lib" "$sb35/tree/scripts/"
  cp "$sb35/scripts/lib/test-afk-sudo.sh" "$sb35/tree-sibling/test-hostly.sh"
  out38b=$(cd "$sb35/tree" && env -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME -u SUITE_SANDBOX \
    bash "$sb35/tree/scripts/ci/run-shell-tests.sh" --classify "$sb35/tree-sibling" 2>&1); rc38b=$?
  if [ "$rc38b" -eq 0 ] && grepq "$out38b" -F 'scan root outside'; then
    pass "38b: a sibling sharing the tree's name prefix is outside it"
  else
    fail "38b: rc=$rc38b out: $out38b"
  fi

  echo "== Case 39: a PATH entry never re-binds the host HOME; the checkout .env stays masked =="
  out39=$(HOME="$sb35/home" PATH="$sb35/home/:$PATH" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 bash "$RUNNER" "$sb35/scripts" 2>&1); rc39=$?
  if [ "$rc39" -eq 0 ] && [ ! -e "$sb35/home/pollution" ]; then
    pass "39a: a PATH entry spelled HOME/ keeps the host HOME hidden"
  else
    fail "39a: rc=$rc39 pollution=$([ -e "$sb35/home/pollution" ] && echo yes || echo no); out: $out39"
  fi
  out39b=$(HOME="$sb35/home" PATH="$sb35/home/.:$PATH" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 bash "$RUNNER" "$sb35/scripts" 2>&1); rc39b=$?
  if [ "$rc39b" -eq 0 ] && [ ! -e "$sb35/home/pollution" ]; then
    pass "39b: a PATH entry spelled HOME/. keeps the host HOME hidden"
  else
    fail "39b: rc=$rc39b out: $out39b"
  fi
  mkdir -p "$sb35/tree/suites"
  echo envsecret > "$sb35/tree/.env"
  cat > "$sb35/tree/suites/test-env.sh" <<'SHEOF'
#!/usr/bin/env bash
[ -s "$(dirname "$0")/../.env" ] && { echo "saw the checkout .env"; exit 1; }
exit 0
SHEOF
  out39c=$(cd "$sb35/tree" && env -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME -u SUITE_SANDBOX \
    HOME="$sb35/home" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 bash "$sb35/tree/scripts/ci/run-shell-tests.sh" "$sb35/tree/suites" 2>&1); rc39c=$?
  if [ "$rc39c" -eq 0 ] && grepq "$out39c" -F '[PASS]'; then
    pass "39c: the checkout .env is masked inside the sandbox"
  else
    fail "39c: rc=$rc39c out: $out39c"
  fi
  mkdir -p "$sb35/suites39d"
  echo hostsecret > "$sb35/home/secret"
  ln -s / "$sb35/home/rootlink"
  cat > "$sb35/suites39d/test-root.sh" <<SHEOF
#!/usr/bin/env bash
[ -e "\$HOME/rootlink$sb35/home/secret" ] && { echo "saw the host HOME via the PATH root alias"; exit 1; }
exit 0
SHEOF
  out39d=$(HOME="$sb35/home" PATH="$sb35/home/rootlink:$PATH" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 bash "$RUNNER" "$sb35/suites39d" 2>&1); rc39d=$?
  if [ "$rc39d" -eq 0 ] && grepq "$out39d" -F '[PASS]'; then
    pass "39d: a PATH entry resolving to / is skipped and keeps the host HOME hidden"
  else
    fail "39d: rc=$rc39d out: $out39d"
  fi
  ln -s "$sb35/tree" "$sb35/home/treelink"
  cat > "$sb35/tree/suites/test-env.sh" <<'SHEOF'
#!/usr/bin/env bash
[ -s "$HOME/treelink/.env" ] && { echo "saw the checkout .env via the PATH alias"; exit 1; }
exit 0
SHEOF
  out39e=$(cd "$sb35/tree" && env -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME -u SUITE_SANDBOX \
    HOME="$sb35/home" PATH="$sb35/home/treelink:$PATH" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 \
    bash "$sb35/tree/scripts/ci/run-shell-tests.sh" "$sb35/tree/suites" 2>&1); rc39e=$?
  if [ "$rc39e" -eq 0 ] && grepq "$out39e" -F '[PASS]'; then
    pass "39e: a PATH entry resolving to the checkout root is skipped and cannot alias the .env"
  else
    fail "39e: rc=$rc39e out: $out39e"
  fi
  mkdir -p "$sb35/home/binddir" "$sb35/suites39f"
  ln "$sb35/tree/.env" "$sb35/home/binddir/.env"
  cat > "$sb35/suites39f/test-env.sh" <<'SHEOF'
#!/usr/bin/env bash
for f in "$HOME/binddir/.env"; do
  [ -s "$f" ] && { echo "saw the checkout .env via $f"; exit 1; }
done
exit 0
SHEOF
  out39f=$(cd "$sb35/tree" && env -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME -u SUITE_SANDBOX \
    HOME="$sb35/home" PATH="$sb35/home/binddir:$PATH" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 \
    bash "$sb35/tree/scripts/ci/run-shell-tests.sh" "$sb35/suites39f" 2>&1); rc39f=$?
  if [ "$rc39f" -eq 0 ] && grepq "$out39f" -F '[PASS]'; then
    pass "39f: a PATH dir hardlinking the checkout .env is skipped"
  else
    fail "39f: rc=$rc39f out: $out39f"
  fi
  rm -f "$sb35/home/binddir/.env"
  mkdir -p "$sb35/home/binddir/sub"
  ln "$sb35/tree/.env" "$sb35/home/binddir/sub/copied-env"
  cat > "$sb35/suites39f/test-env.sh" <<'SHEOF'
#!/usr/bin/env bash
for f in "$HOME/binddir/sub/copied-env"; do
  [ -s "$f" ] && { echo "saw the checkout .env via $f"; exit 1; }
done
exit 0
SHEOF
  out39f2=$(cd "$sb35/tree" && env -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME -u SUITE_SANDBOX \
    HOME="$sb35/home" PATH="$sb35/home/binddir:$PATH" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 \
    bash "$sb35/tree/scripts/ci/run-shell-tests.sh" "$sb35/suites39f" 2>&1); rc39f2=$?
  if [ "$rc39f2" -eq 0 ] && grepq "$out39f2" -F '[PASS]'; then
    pass "39f2: a PATH dir holding a differently named descendant hardlink of the checkout .env is skipped"
  else
    fail "39f2: rc=$rc39f2 out: $out39f2"
  fi
  rm -rf "$sb35/home/binddir/sub"
  mkdir -p "$sb35/home/binddir/sub"
  mv "$sb35/tree/.env" "$sb35/real.env"
  ln -s "$sb35/real.env" "$sb35/tree/.env"
  ln "$sb35/real.env" "$sb35/home/binddir/sub/hl"
  cat > "$sb35/suites39f/test-env.sh" <<'SHEOF'
#!/usr/bin/env bash
for f in "$HOME/binddir/sub/hl"; do
  [ -s "$f" ] && { echo "saw the checkout .env via $f"; exit 1; }
done
exit 0
SHEOF
  out39f3=$(cd "$sb35/tree" && env -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME -u SUITE_SANDBOX \
    HOME="$sb35/home" PATH="$sb35/home/binddir:$PATH" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 \
    bash "$sb35/tree/scripts/ci/run-shell-tests.sh" "$sb35/suites39f" 2>&1); rc39f3=$?
  if [ "$rc39f3" -eq 0 ] && grepq "$out39f3" -F '[PASS]'; then
    pass "39f3: a hardlink of the file a symlinked checkout .env points at is skipped"
  else
    fail "39f3: rc=$rc39f3 out: $out39f3"
  fi
  rm -rf "$sb35/home/binddir/sub" "$sb35/tree/.env"
  mv "$sb35/real.env" "$sb35/tree/.env"
  mkdir -p "$sb35/tree/tools"
  mv "$sb35/tree/.env" "$sb35/tree/tools/real.env"
  ln -s tools/real.env "$sb35/tree/.env"
  ln -s "$sb35/tree/tools" "$sb35/home/tooldir"
  cat > "$sb35/suites39f/test-env.sh" <<'SHEOF'
#!/usr/bin/env bash
for f in "$HOME/tooldir/real.env"; do
  [ -s "$f" ] && { echo "saw the checkout .env via $f"; exit 1; }
done
exit 0
SHEOF
  out39f4=$(cd "$sb35/tree" && env -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME -u SUITE_SANDBOX \
    HOME="$sb35/home" PATH="$sb35/home/tooldir:$PATH" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 \
    bash "$sb35/tree/scripts/ci/run-shell-tests.sh" "$sb35/suites39f" 2>&1); rc39f4=$?
  if [ "$rc39f4" -eq 0 ] && grepq "$out39f4" -F '[PASS]'; then
    pass "39f4: a PATH dir that is the directory a symlinked checkout .env resolves into is skipped"
  else
    fail "39f4: rc=$rc39f4 out: $out39f4"
  fi
  rm -f "$sb35/home/tooldir" "$sb35/tree/.env"
  mv "$sb35/tree/tools/real.env" "$sb35/tree/.env"
  mkdir -p "$sb35/nlp/tools" "$sb35/nlp/"$'tools\n'
  echo clean > "$sb35/nlp/tools/clean"
  ln "$sb35/tree/.env" "$sb35/nlp/"$'tools\n'/env
  ln -s "$sb35/nlp/"$'tools\n' "$sb35/home/nllink"
  cat > "$sb35/suites39f/test-env.sh" <<'SHEOF'
#!/usr/bin/env bash
[ -s "$HOME/nllink/env" ] && { echo "saw the checkout .env via the newline-named PATH dir"; exit 1; }
[ -e "$HOME/nllink/clean" ] && { echo "bound the sibling dir the newline was stripped to"; exit 1; }
exit 0
SHEOF
  out39f6=$(cd "$sb35/tree" && env -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME -u SUITE_SANDBOX \
    HOME="$sb35/home" PATH="$sb35/home/nllink:$PATH" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 \
    bash "$sb35/tree/scripts/ci/run-shell-tests.sh" "$sb35/suites39f" 2>&1); rc39f6=$?
  if [ "$rc39f6" -eq 0 ] && grepq "$out39f6" -F '[PASS]'; then
    pass "39f6: a PATH symlink to a newline-named dir is resolved exactly, never to its newline-stripped sibling"
  else
    fail "39f6: rc=$rc39f6 out: $out39f6"
  fi
  rm -f "$sb35/home/nllink"
  mkdir -p "$sb35/home/bindtree" "$sb35/other"
  SBLIB="$(dirname "$RUNNER")/../lib/suite-bwrap.sh"
  { sed -n '/^_sbx_is_same_or_ancestor() {$/,/^}$/p' "$SBLIB"; sed -n '/^_sbx_no_submount() {$/,/^}$/p' "$SBLIB"; sed -n '/^_sbx_real_file() {$/,/^}$/p' "$SBLIB"; sed -n '/^_sbx_dir_contains_inode() {$/,/^}$/p' "$SBLIB"; } > "$sb35/helper.sh"
  if ! unshare -rm true >/dev/null 2>&1; then
    echo "  [SKIP] 39g: no unprivileged mount namespace here"
  else
    mkdir -p "$sb35/home/bindparent/nested"
    cat > "$sb35/bindcheck.sh" <<'SHEOF'
. "$1/helper.sh"
command -v mount >/dev/null || exit 10
mkdir -p "$1/probe-src" "$1/probe-dst" || exit 10
perr=$(mount --bind "$1/probe-src" "$1/probe-dst" 2>&1) || {
  case "$perr" in
    *"not permitted"*|*"ermission denied"*|*EPERM*|*EACCES*|*"must be superuser"*) exit 9 ;;
  esac
  exit 10
}
mount --bind "$1/tree" "$1/home/bindtree" || exit 10
mount --bind "$1/tree" "$1/home/bindparent/nested" || exit 10
mkdir -p "$1/home/dir\\tname/nested" || exit 10
mount --bind "$1/tree" "$1/home/dir\\tname/nested" || exit 10
_sbx_is_same_or_ancestor "$1/home/bindtree" "$1/tree/scripts/ci" || exit 11
_sbx_is_same_or_ancestor "$1/home/bindtree" "$1/other" && exit 12
_sbx_no_submount "$1/home/bindparent" && exit 13
_sbx_no_submount "$1/home/dir\\tname" && exit 14
_sbx_no_submount "$1/other" || exit 15
exit 0
SHEOF
    unshare -rm bash "$sb35/bindcheck.sh" "$sb35" >/dev/null 2>&1; rc39g=$?
    case "$rc39g" in
      0) pass "39g: a bind-mount alias of an ancestor is recognized, an unrelated dir is not, and nested submounts (incl. a backslash-t dir name) are detected" ;;
      9) echo "  [SKIP] 39g: mount --bind denied here" ;;
      *) fail "39g: assertion failed, rc=$rc39g" ;;
    esac
  fi
  mkdir -p "$sb35/real/alice"
  ln -s "$sb35/real/alice" "$sb35/hlink"
  cat > "$sb35/anc.sh" <<'SHEOF'
. "$1/helper.sh"
cd "$1" || exit 9
_sbx_is_same_or_ancestor "$1/other" home && exit 21
_sbx_is_same_or_ancestor "$1/other" nonexistent-rel && exit 22
_sbx_is_same_or_ancestor "$1/real" "$1/hlink" || exit 23
_sbx_is_same_or_ancestor "$1/real/alice" "$1/hlink" || exit 24
exit 0
SHEOF
  timeout 10 bash "$sb35/anc.sh" "$sb35" >/dev/null 2>&1; rc39h=$?
  if [ "$rc39h" -eq 0 ]; then
    pass "39h: a relative arg terminates with 1 and a symlinked HOME resolves to its physical ancestors"
  else
    fail "39h: rc=$rc39h (124 = hang)"
  fi
  mkdir -p "$sb35/nl"
  printf x > "$sb35/nl/"$'target\n'
  ln -s $'target\n' "$sb35/nl/lnk"
  ln -s missing "$sb35/nl/dangling"
  mkdir -p "$sb35/nl/"$'dir\n' "$sb35/inode"
  echo x > "$sb35/inode/f"
  cat > "$sb35/real.sh" <<'SHEOF'
. "$1/helper.sh"
_sbx_is_same_or_ancestor "$1/nl/"$'dir\n' "$1/nl/"$'dir\n' || exit 36
_sbx_dir_contains_inode "$1/inode" "$1/inode/f" || exit 37
_sbx_dir_contains_inode "$1/nl" "$1/inode/f" && exit 38
_sbx_dir_contains_inode "$1/inode" "" && exit 39
_sbx_real_file "$1/nl/lnk" || exit 31
[ "${_SBX_REAL_OUT##*/}" = $'target\n' ] || exit 32
[ "$_SBX_REAL_OUT" -ef "$1/nl/lnk" ] || exit 33
_sbx_real_file "$1/nl/dangling" && exit 34
[ -z "$_SBX_REAL_OUT" ] || exit 35
exit 0
SHEOF
  timeout 10 bash "$sb35/real.sh" "$sb35" >/dev/null 2>&1; rc39f5=$?
  if [ "$rc39f5" -eq 0 ]; then
    pass "39f5: _sbx_real_file keeps a trailing newline in a link target and refuses a dangling link"
  else
    fail "39f5: rc=$rc39f5"
  fi
  mkdir -p "$sb35/primary39i" "$sb35/gitshim" "$sb35/suites39i"
  git -C "$sb35/primary39i" init -q
  git -C "$sb35/primary39i" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
  git -C "$sb35/primary39i" worktree add -q "$sb35/linked39i"
  mkdir -p "$sb35/linked39i/scripts"
  cp -R "$RST_FIXTURE_DIR" "$RST_FIXTURE_DIR/../lib" "$sb35/linked39i/scripts/"
  # shellcheck disable=SC2016  # the shim body expands when it runs
  printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" != --git-common-dir ] || exit 1; done\nexec %s "$@"\n' "$(command -v git)" > "$sb35/gitshim/git"
  chmod +x "$sb35/gitshim/git"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$sb35/suites39i/test-ok.sh"
  out39i=$(cd "$sb35/linked39i" && env -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME -u SUITE_SANDBOX \
    HOME="$sb35/home" PATH="$sb35/gitshim:$PATH" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 \
    bash "$sb35/linked39i/scripts/ci/run-shell-tests.sh" "$sb35/suites39i" 2>&1); rc39i=$?
  out39ia=$(cd "$sb35/linked39i" && env -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME -u SUITE_SANDBOX \
    HOME="$sb35/home" PATH="$sb35/gitshim:$PATH" SUITE_SANDBOX=auto HIMMEL_RUNTIME_PREFLIGHT=0 \
    bash "$sb35/linked39i/scripts/ci/run-shell-tests.sh" "$sb35/suites39i" 2>&1); rc39ia=$?
  if [ "$rc39i" -eq 2 ] && grepq "$out39i" -F 'primary checkout cannot be discovered' \
    && [ "$rc39ia" -eq 0 ] && ! grepq "$out39ia" -F 'sandbox: bwrap'; then
    pass "39i: a linked worktree whose primary cannot be found is refused under bwrap and runs unsandboxed under auto"
  else
    fail "39i: bwrap rc=$rc39i out: $out39i; auto rc=$rc39ia out: $out39ia"
  fi
  mkdir -p "$sb35/suites39j"
  cat > "$sb35/suites39j/test-attack.sh" <<SHEOF
#!/usr/bin/env bash
ln -sf "$sb35/tree/.env" "\$TMPDIR/.survivors"
exit 0
SHEOF
  printf '#!/usr/bin/env bash\nsleep 5 &\nexit 0\n' > "$sb35/suites39j/test-survivor.sh"
  out39j=$(cd "$sb35/tree" && env -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME -u SUITE_SANDBOX \
    HOME="$sb35/home" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 \
    bash "$sb35/tree/scripts/ci/run-shell-tests.sh" "$sb35/suites39j" 2>&1)
  if ! grepq "$out39j" -F envsecret && grepq "$out39j" -F 'process survived the suite'; then
    pass "39j: a suite-planted survivor symlink never leaks a host file, and a real survivor is still reported"
  else
    fail "39j: out: $out39j"
  fi
  rm -rf "$sb35"
fi

echo "== Case 37: an unusable bwrap falls back under auto and is refused when forced =="
sb37=""
if [ "$_in_sandbox" -eq 1 ]; then printf '  SKIP  37: this suite already runs inside the sandbox\n'; else sb37=$(tmpdir) || fail "37: mktemp failed"; fi
if [ -n "$sb37" ]; then
  printf '#!/usr/bin/env bash\nexit 1\n' > "$sb37/bwrap"
  chmod +x "$sb37/bwrap"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$sb37/test-a.sh"
  out37=$(cd "$RST_FIXTURE_DIR/../.." && env -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME -u SUITE_SANDBOX \
    PATH="$sb37:$PATH" bash "$RUNNER" --classify scripts/ci 2>&1); rc37=$?
  _real_bwrap=0
  for _bw in /usr/bin/bwrap /bin/bwrap; do
    if [ -x "$_bw" ] && "$_bw" --die-with-parent --unshare-pid --unshare-net --ro-bind / / --dev /dev --proc /proc true >/dev/null 2>&1; then _real_bwrap=1; fi
  done
  if [ "$_real_bwrap" -eq 1 ]; then
    if [ "$rc37" -eq 0 ] && grepq "$out37" -F '[BWRAP ]' && ! grepq "$out37" -F 'sandbox off: bwrap missing'; then
      pass "37a: a failing bwrap earlier on PATH is ignored; the fixed-directory bwrap decides"
    else
      fail "37a: rc=$rc37 out: $out37"
    fi
  elif [ "$rc37" -eq 0 ] && grepq "$out37" -F 'sandbox off: ' && ! grepq "$out37" -F '[BWRAP ]'; then
    pass "37a: auto with no usable bwrap runs every suite direct and says why"
  else
    fail "37a: rc=$rc37 out: $out37"
  fi
  out37b=$(SUITE_SANDBOX=bwrap PATH="$sb37:$PATH" bash "$RUNNER" "$sb37" 2>&1); rc37b=$?
  if [ "$_real_bwrap" -eq 1 ]; then
    printf '  SKIP  37b: a usable bwrap exists here; the forced-bwrap refusal is proved by test-suite-bwrap.sh\n'
  elif [ "$rc37b" -eq 2 ] && grepq "$out37b" -F 'refusing'; then
    pass "37b: SUITE_SANDBOX=bwrap with no usable bwrap -> rc 2"
  else
    fail "37b: expected rc 2; rc=$rc37b out: $out37b"
  fi
  rm -rf "$sb37"
fi

echo "== Case 37c: a half-loaded sandbox library refuses the run =="
sb37c=$(tmpdir) || fail "37c: mktemp failed"
if [ -n "$sb37c" ]; then
  mkdir -p "$sb37c/tree/scripts" "$sb37c/suites" "$sb37c/home"
  cp -R "$RST_FIXTURE_DIR" "$RST_FIXTURE_DIR/../lib" "$sb37c/tree/scripts/"
  printf '#!/usr/bin/env bash\necho suite-ran\nexit 0\n' > "$sb37c/suites/test-a.sh"
  run37c() {
    (cd "$sb37c/tree" && env -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME -u SUITE_SANDBOX \
      HOME="$sb37c/home" HIMMEL_TEST_FIXTURE=1 HIMMEL_RUNTIME_PREFLIGHT=0 "$@" \
      bash scripts/ci/run-shell-tests.sh "$sb37c/suites" 2>&1)
  }
  out37c=$(run37c); rc37c=$?
  if [ "$rc37c" -eq 0 ] && grepq "$out37c" -F '[PASS]'; then
    pass "37c: control: the intact library loads and the suite runs"
  else
    fail "37c: control rc=$rc37c out: $out37c"
  fi
  lib37c="$sb37c/tree/scripts/lib/suite-bwrap.sh"
  sed 's/^suite_bwrap_argv() {$/suite_bwrap_argv() { )/' "$RST_FIXTURE_DIR/../lib/suite-bwrap.sh" > "$lib37c"
  # shellcheck disable=SC2016
  defs37c=$(bash -c '. "$1" 2>/dev/null; type suite_bwrap_decide >/dev/null 2>&1 && echo decide; type suite_bwrap_exec >/dev/null 2>&1 && echo exec' _ "$lib37c")
  if [ "$defs37c" = decide ]; then
    pass "37c: the broken copy stops after suite_bwrap_decide and before suite_bwrap_exec"
  else
    fail "37c: the broken copy defines [$defs37c]"
  fi
  for env37c in _UNRELATED=1 _SUITE_BWRAP_LOADED=1; do
    out37c=$(run37c "$env37c"); rc37c=$?
    if [ "$rc37c" -eq 2 ] && grepq "$out37c" -F 'did not load completely' && ! grepq "$out37c" -F '[PASS]'; then
      pass "37c: a late syntax error in the library -> rc 2, no suite runs ($env37c exported)"
    else
      fail "37c: late syntax error with $env37c exported: rc=$rc37c out: $out37c"
    fi
  done
  rm -rf "$sb37c"
fi

echo "== Cases 40-46: the host-wide run-alone lock =="
hl_flock=""
for hl_f in /usr/bin/flock /bin/flock; do
  if [ -x "$hl_f" ]; then hl_flock=$hl_f; break; fi
done

hl_new() {
  sbX=$(tmpdir) || return 1
  mkdir -p "$sbX/t" "$sbX/sem" "$sbX/locks" "$sbX/home"
  ev="$sbX/ev"
  hp="$sbX/locks/host"
  : > "$ev"
}
hl_run() (
  local _l=$1 _d=$2 _n
  shift 2
  _n=${_l//\//_}
  cd "$sbX" && env -u HIMMEL_SUITE_HOST_LOCK_HELD -u SUITE_SLOTS -u SUITE_PARALLEL_DENY \
    HIMMEL_TEST_FIXTURE=1 TMPDIR="$sbX/t" SUITE_SANDBOX=off SUITE_JOBS=1 \
    HIMMEL_SUITE_SEMAPHORE_DIR="$sbX/sem" SUITE_HOST_LOCK="$hp" HOME="$sbX/home" HIMMEL_TMP_ROOT="$sbX/tmproot" \
    HIMMEL_SUITE_LEDGER="$sbX/ledger" SUITE_FLAKE_LEDGER="$sbX/flake" FAIL_LOG_DIR="$sbX/fail-$_n" \
    SUITE_LOCK_DIR="$sbX/$_l.lock" SUITE_LOCK_WAIT=20 SUITE_LOCK_WAIT_INTERVAL=1 "$@" \
    bash "$RUNNER" "$_d" > "$sbX/$_n.out" 2>&1
)
hl_suite() {
  mkdir -p "${1%/*}"
  {
    printf '#!/usr/bin/env bash\n# no-retry\n'
    printf 'ev=%q sb=%q hp=%q flock_=%q R=%q who=%q\n' "$ev" "$sbX" "$hp" "$hl_flock" "$RUNNER" "$2"
    cat <<'PRE'
ev_() { printf '%s %s %s\n' "$(date +%s.%N)" "$who" "$1" >> "$ev"; }
wait_() { local i; for ((i = 0; i < 300; i++)); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }
held_() {
  local i
  for ((i = 0; i < 300; i++)); do
    if grep -rqs --exclude=.env 'WAITING: host suite lock' "$@"; then ev_ end; return 0; fi
    sleep 0.1
  done
  ev_ no-WAITING-line-in-30s
  ev_ end
  return 1
}
probe_() { "$flock_" -E 75 -n "$1" "$2" true; echo $?; }
kids_() { local c; for c in $(pgrep -P "$1"); do echo "$c"; kids_ "$c"; done; }
fd8_() {
  local top p l
  top=$(ps -o ppid= -p "$PPID" | tr -d ' ')
  for p in $(kids_ "$top"); do
    l=$(readlink "/proc/$p/fd/8" 2>/dev/null) || continue
    case "$l" in *.rw) printf 'pid %s holds %s\n' "$p" "$l" ;; esac
  done
}
child_() {
  local n=$1 d=$2 dl=$3
  shift 3
  env SUITE_SANDBOX=off SUITE_JOBS=1 SUITE_PARALLEL_DENY="$dl" SUITE_LOCK_DIR="$sb/locks/child-$n.lock" \
    FAIL_LOG_DIR="$sb/fail-child-$n" "$@" timeout 60 bash "$R" "$d" > "$sb/child-$n.out" 2>&1
}
PRE
    printf '%s\n' "$3"
  } > "$1"
}
hl_wait() { local _i; for ((_i = 0; _i < 300; _i++)); do eval "$1" && return 0; sleep 0.1; done; return 1; }
hl_saw() { grep -q " $1 $2\$" "$ev"; }
hl_at() { awk -v w="$1" -v e="$2" '$2==w && $3==e {print $1; exit}' "$ev"; }
hl_overlap() {
  awk -v a="$1" -v b="$2" '$2==a&&$3=="start"{sa=$1} $2==a&&$3=="end"{ea=$1} $2==b&&$3=="start"{sb=$1} $2==b&&$3=="end"{eb=$1}
    END{exit !(sa && ea && sb && eb && sa<eb && sb<ea)}' "$ev"
}
hl_ran() { hl_saw "$1" start && hl_saw "$1" end; }
hl_probe() { "$hl_flock" -E 75 -n "$1" "$2" true; echo $?; }
hl_dump() { printf 'ev: %s | ' "$(tr '\n' ';' < "$ev")"; tail -n 6 "$sbX"/*.out 2>/dev/null | tr '\n' ' '; }
hl_body='ev_ start; sleep 2; ev_ end'
hl_held='ev_ start; held_ "$sb/locks_b.out" "$sb/t" "$sb/tmproot"'

if [ -z "$hl_flock" ]; then
  echo "  SKIP (no flock): Cases 40, 40a, 40b, 40d, 42-46"
else
  echo "== Case 40: a run-alone suite never overlaps a suite of another slot =="
  for hl_first in normal alone; do
    hl_second=alone
    [ "$hl_first" = normal ] || hl_second=normal
    hl_new || { fail "40: mktemp"; continue; }
    hl_suite "$sbX/normal/test-normal.sh" normal "$hl_held"
    hl_suite "$sbX/alone/test-alone.sh" alone "$hl_held"
    printf '*/test-alone.sh fixed port\n' > "$sbX/deny.txt"
    [ "$(hl_probe -x "$hp.rw" 2>/dev/null)" = 0 ] || fail "40: the lock is not free before the run"
    hl_run locks/a "$sbX/$hl_first" SUITE_PARALLEL_DENY="$sbX/deny.txt" & pid_a=$!
    hl_wait "hl_saw $hl_first start"
    hl_run locks/b "$sbX/$hl_second" SUITE_PARALLEL_DENY="$sbX/deny.txt"; rc_b=$?
    wait "$pid_a"; rc_a=$?
    if [ "$rc_a$rc_b" = 00 ] && hl_ran normal && hl_ran alone && ! hl_overlap normal alone \
      && grepq "$(cat "$sbX/locks_b.out")" -F 'WAITING: host suite lock' && [ "$(hl_probe -x "$hp.rw")" = 0 ]; then
      pass "40: a $hl_second suite waits for the $hl_first suite of another slot"
    else
      fail "40: $hl_first-first rc=$rc_a/$rc_b $(hl_dump)"
    fi
    rm -rf "$sbX"
  done
  for hl_first in R W; do
    hl_new || { fail "40j: mktemp"; continue; }
    for hl_w in r1 r2; do
      hl_suite "$sbX/two/test-$hl_w.sh" "$hl_w" 'ev_ start; : > "$sb/up.$who"; wait_ "$sb/up.r1"; wait_ "$sb/up.r2"; held_ "$sb/locks_b.out" "$sb/t" "$sb/tmproot"'
    done
    hl_suite "$sbX/alone/test-alone.sh" w "$hl_held"
    printf '*/test-alone.sh fixed port\n' > "$sbX/deny.txt"
    if [ "$hl_first" = R ]; then
      hl_run locks/a "$sbX/two" SUITE_JOBS=2 SUITE_PARALLEL_DENY="$sbX/deny.txt" & pid_a=$!
      hl_wait 'hl_saw r1 start && hl_saw r2 start'
      hl_run locks/b "$sbX/alone" SUITE_PARALLEL_DENY="$sbX/deny.txt"; rc_b=$?
      hl_late=locks_b.out
    else
      hl_run locks/a "$sbX/alone" SUITE_PARALLEL_DENY="$sbX/deny.txt" & pid_a=$!
      hl_wait 'hl_saw w start'
      hl_run locks/b "$sbX/two" SUITE_JOBS=2 SUITE_PARALLEL_DENY="$sbX/deny.txt"; rc_b=$?
      hl_late=locks_b.out
    fi
    wait "$pid_a"; rc_a=$?
    if [ "$rc_a$rc_b" = 00 ] && hl_ran w && hl_overlap r1 r2 && ! hl_overlap w r1 && ! hl_overlap w r2 \
      && grepq "$(cat "$sbX/$hl_late")" -F 'WAITING: host suite lock'; then
      pass "40: a run-alone suite stays outside both lanes of a two-lane run ($hl_first first)"
    else
      fail "40: two lanes, $hl_first-first rc=$rc_a/$rc_b $(hl_dump)"
    fi
    rm -rf "$sbX"
  done

  echo "== Case 40b: an explicit SUITE_HOST_LOCK joins two unrelated lock dirs =="
  for hl_first in normal alone; do
    hl_second=alone
    [ "$hl_first" = normal ] || hl_second=normal
    hl_new || { fail "40b: mktemp"; continue; }
    mkdir -p "$sbX/phase"
    hl_suite "$sbX/normal/test-normal.sh" normal "$hl_body"
    hl_suite "$sbX/alone/test-alone.sh" alone "$hl_body"
    printf '*/test-alone.sh fixed port\n' > "$sbX/deny.txt"
    # shellcheck disable=SC2034  # read through the indirect names below
    hl_dir_normal=phase/scan-root hl_dir_alone=locks/scripts
    hl_d1=hl_dir_$hl_first hl_d2=hl_dir_$hl_second
    hl_run "${!hl_d1}" "$sbX/$hl_first" SUITE_PARALLEL_DENY="$sbX/deny.txt" & pid_a=$!
    hl_wait "hl_saw $hl_first start"
    hl_run "${!hl_d2}" "$sbX/$hl_second" SUITE_PARALLEL_DENY="$sbX/deny.txt"; rc_b=$?
    wait "$pid_a"; rc_a=$?
    if [ "$rc_a$rc_b" = 00 ] && hl_ran normal && hl_ran alone && ! hl_overlap normal alone; then
      pass "40b: $hl_first-first runs on two lock dirs never overlap"
    else
      fail "40b: $hl_first-first rc=$rc_a/$rc_b $(hl_dump)"
    fi
    rm -rf "$sbX"
  done

  echo "== Case 40a: the default host lock sits in the account home =="
  if hl_new; then
    mkdir -p "$sbX/copy/scripts" "$sbX/decoy" "$sbX/a" "$sbX/phase" "$sbX/gone"
    cp -R "$RST_FIXTURE_DIR" "$RST_FIXTURE_DIR/../lib" "$sbX/copy/scripts/"
    cp -R "$sbX/copy" "$sbX/copy2"
    # shellcheck disable=SC2016
    hl_sub='s|command -p getent passwd "\${UID:-\$(command -p id -u)}"|cat "$RST_PWDB"|'  # read-sink-ok: the test's own synthetic account database
    sed -i.bak "$hl_sub" "$sbX/copy/scripts/lib/himmel-tmp.sh" "$sbX/copy2/scripts/lib/himmel-tmp.sh"
    printf 'u:x:1:1::%s/home:/bin/sh\n' "$sbX" > "$sbX/pwdb"
    hl_path="$sbX/home/himmel_tmp/locks/himmel-shell-suite-host"
    hl_marker='ev_ "marker=${HIMMEL_SUITE_HOST_LOCK_HELD:-none}"; ev_ start; sleep 2; ev_ end'
    hl_suite "$sbX/normal/test-normal.sh" normal "$hl_marker"
    hl_suite "$sbX/alone/test-alone.sh" alone "$hl_marker"
    printf '*/test-alone.sh fixed port\n' > "$sbX/deny.txt"
    hl_real() (
      local _c=$1 _l=$2 _d=$3 _db=$4 _n
      shift 4
      _n=${_l//\//_}
      cd "$sbX" && env -u SUITE_HOST_LOCK -u HIMMEL_SUITE_HOST_LOCK_HELD -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u SUITE_SLOTS \
        -u HIMMEL_CANARY_HOME TMPDIR="$sbX/t" HOME="$sbX/decoy" RST_PWDB="$_db" SUITE_SANDBOX=off SUITE_JOBS=1 \
        HIMMEL_RUNTIME_PREFLIGHT=0 HIMMEL_SUITE_SEMAPHORE_DIR="$sbX/sem" HIMMEL_TMP_ROOT="$sbX/tmproot" \
        HIMMEL_SUITE_LEDGER="$sbX/ledger" SUITE_FLAKE_LEDGER="$sbX/flake" FAIL_LOG_DIR="$sbX/fail-$_n" \
        SUITE_PARALLEL_DENY="$sbX/deny.txt" SUITE_LOCK_DIR="$sbX/$_l.lock" SUITE_LOCK_WAIT=20 SUITE_LOCK_WAIT_INTERVAL=1 "$@" \
        bash "$sbX/$_c/scripts/ci/run-shell-tests.sh" "$_d" > "$sbX/$_n.out" 2>&1
    )
    hl_marked() { [ "$(awk -v w="$1" '$2==w && $3 ~ /^marker=2:/ {sub(/^marker=2:[sx]:/, "", $3); print $3}' "$ev")" = "$hl_path" ]; }
    for hl_first in alone normal; do
      hl_second=normal
      [ "$hl_first" = alone ] || hl_second=alone
      : > "$ev"
      # shellcheck disable=SC2034  # read through the indirect names below
      hl_dir_normal=phase/scan-root hl_dir_alone=a/scan
      hl_d1=hl_dir_$hl_first hl_d2=hl_dir_$hl_second
      hl_real copy "${!hl_d1}" "$sbX/$hl_first" "$sbX/pwdb" & pid_a=$!
      hl_wait "hl_saw $hl_first start"
      hl_real copy "${!hl_d2}" "$sbX/$hl_second" "$sbX/pwdb"; rc_b=$?
      wait "$pid_a"; rc_a=$?
      if [ "$rc_a$rc_b" = 00 ] && hl_marked normal && hl_marked alone && ! hl_overlap normal alone; then
        pass "40a(a): $hl_first-first runs name the account-home lock and never overlap"
      else
        fail "40a(a): $hl_first-first rc=$rc_a/$rc_b $(hl_dump)"
      fi
    done

    : > "$ev"
    mkdir -p "$sbX/tb"
    hl_suite "$sbX/alone/test-alone.sh" alone "${hl_marker%%sleep 2;*}"'held_ "$sb/tb"'
    hl_real copy a/scan "$sbX/alone" "$sbX/pwdb" & pid_a=$!
    hl_wait 'hl_saw alone start'
    cd "$sbX" && env -u SUITE_HOST_LOCK -u HIMMEL_SUITE_HOST_LOCK_HELD -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u SUITE_SLOTS \
      -u HIMMEL_CANARY_HOME TMPDIR="$sbX/tb" HOME="$sbX/decoy" RST_PWDB="$sbX/pwdb" SUITE_SANDBOX=off SUITE_JOBS=1 \
      HIMMEL_RUNTIME_PREFLIGHT=0 HIMMEL_SUITE_SEMAPHORE_DIR="$sbX/sem" HIMMEL_TMP_ROOT="$sbX/tmproot" \
      HIMMEL_SUITE_LEDGER="$sbX/ledger" SUITE_FLAKE_LEDGER="$sbX/flake" FAIL_LOG_DIR="$sbX/fail-canary" \
      SUITE_PARALLEL_DENY="$sbX/deny.txt" SUITE_LOCK_DIR="$sbX/phase/scan-root.lock" SUITE_LOCK_WAIT=20 SUITE_LOCK_WAIT_INTERVAL=1 \
      bash "$RST_FIXTURE_DIR/home-canary.sh" --runner "$sbX/copy/scripts/ci/run-shell-tests.sh" "$sbX/normal" > "$sbX/canary.out" 2>&1 & pid_b=$!
    cd "$RST_FIXTURE_DIR" || fail "40a(b): cd back"
    hl_queued=0
    hl_wait 'grep -qs "WAITING: host suite lock" "$sbX"/tb/*/runner.log' && hl_queued=1
    wait "$pid_a"; rc_a=$?
    wait "$pid_b"; rc_b=$?
    if [ "$hl_queued$rc_a$rc_b" = 100 ] && hl_marked normal && ! hl_overlap normal alone; then
      pass "40a(b): a run behind home-canary meets its caller on the same lock file"
    else
      fail "40a(b): queued=$hl_queued rc=$rc_a/$rc_b $(hl_dump)"
    fi

    : > "$ev"
    hl_suite "$sbX/reader/test-reader.sh" reader 'ev_ start; sleep 4; ev_ end'
    hl_real copy a/scan "$sbX/reader" "$sbX/pwdb" & pid_a=$!
    hl_wait 'hl_saw reader start'
    hl_real copy2 gone/scan "$sbX/alone" "$sbX/no-such-db" SUITE_SLOTS=4; rc_b=$?
    wait "$pid_a"; rc_a=$?
    if [ "$rc_a" = 0 ] && [ "$rc_b" = 2 ] && ! hl_saw alone start; then
      pass "40a(c): a runner whose account lookup fails refuses beside a locked reader"
    else
      fail "40a(c): rc=$rc_a/$rc_b $(hl_dump)"
    fi

    mkdir -p "$sbX/shim"
    printf '#!/usr/bin/env bash\necho "u:x:%s:%s::%s/other:/bin/sh"\n' "$(id -u)" "$(id -g)" "$sbX" > "$sbX/shim/getent"
    printf '#!/usr/bin/env bash\necho 0\n' > "$sbX/shim/id"
    printf '#!/usr/bin/env bash\necho "NFSHomeDirectory: %s/other"\n' "$sbX" > "$sbX/shim/dscl"
    chmod +x "$sbX/shim/"*
    if [ -x /usr/bin/getent ]; then
      hl_home=$(/usr/bin/getent passwd "$(/usr/bin/id -u)" | { IFS=: read -r _ _ _ _ _ h _; printf '%s' "$h"; })
    else
      hl_home=$(/usr/bin/dscl . -read "/Users/$(/usr/bin/id -un)" NFSHomeDirectory | awk '{print $2}')
    fi
    hl_want="${hl_home%/}/himmel_tmp/locks/himmel-shell-suite-host"
    hl_got1=$(bash -c '. "$1" && himmel_suite_host_lock' _ "$RST_FIXTURE_DIR/../lib/himmel-tmp.sh" 2>&1)
    hl_got2=$(env PATH="$sbX/shim:$PATH" bash -c '. "$1" && himmel_suite_host_lock' _ "$RST_FIXTURE_DIR/../lib/himmel-tmp.sh" 2>&1)
    if [ "$hl_got1" = "$hl_want" ] && [ "$hl_got2" = "$hl_want" ]; then
      pass "40a(d): neither PATH changes the account-home lock path"
    else
      fail "40a(d): want $hl_want got '$hl_got1' and '$hl_got2'"
    fi
    rm -rf "$sbX"
  else
    fail "40a: mktemp"
  fi

  echo "== Case 40d: the marker carries the declared protocol version =="
  if hl_new; then
    hl_suite "$sbX/normal/test-normal.sh" normal 'ev_ "marker=${HIMMEL_SUITE_HOST_LOCK_HELD:-none}"'
    hl_run locks/a "$sbX/normal"; rc_a=$?
    hl_decl=$(grep -xE 'readonly HIMMEL_SUITE_HOST_LOCK_PROTOCOL=[0-9]+' "$RUNNER")
    hl_first_code=$(grep -m1 -vE '^[[:space:]]*(#|$)' "$RUNNER")
    hl_mark=$(awk '$2=="normal" {sub(/^marker=/, "", $3); print $3}' "$ev")
    if [ "$rc_a" = 0 ] && [ "$hl_decl" = "$hl_first_code" ] && [ "${hl_mark%%:*}" = "${hl_decl##*=}" ] && [ -n "$hl_decl" ] \
      && [ "$hl_mark" = "2:s:$hp" ]; then
      pass "40d: one declaration line, first in the file, matches the marker"
    else
      fail "40d: decl='$hl_decl' first='$hl_first_code' marker='$hl_mark' rc=$rc_a"
    fi
    rm -rf "$sbX"
  else
    fail "40d: mktemp"
  fi
fi

echo "== Case 41: sandboxed slot tiers follow CPUs and available RAM, 4 at most =="
fn41=$(sed -n '/^_suite_slot_default() {/,/^}/p' "$RUNNER")
got41=$(eval "$fn41"; for a41 in "24 25165824" "20 25165824" "24 25165823" "20 16777216" "24 16777215" "19 41943040" \
  "12 12582912" "12 12582911" "11 41943040" "64 67108864"; do
  # shellcheck disable=SC2086
  _suite_slot_default $a41
done 2>&1 | tr '\n' ' ')
if [ "$got41" = "4 4 3 3 2 2 2 1 1 4 " ]; then
  pass "41: slot default follows CPUs and available RAM"
else
  fail "41: expected '4 4 3 3 2 2 2 1 1 4 ' got '$got41'"
fi

echo "== Case 41b/41e: the pool is above 1 only with a usable host lock =="
hl_suite_num=$(sed -n '/^_suite_num() {/,/^}/p' "$RUNNER")
hl_block=$(sed -n '/^_ncpu=\$(getconf/,/^_host_lock_take() {/p' "$RUNNER" | sed '$d')
hl_slots() {
  local _a=$1
  shift
  # shellcheck disable=SC2016
  env -u SUITE_HOST_LOCK -u HIMMEL_SUITE_HOST_LOCK_HELD -u SUITE_SLOTS -u SUITE_HOST_LOCK_FLOCK \
    SUITE_LOCK=1 HIMMEL_TEST_FIXTURE=1 TMPDIR="$sbX/t" "$@" bash -c '
      set -u
      eval "$1"
      getconf() { echo 24; }
      awk() { echo 25165824; }
      sandbox_active=$2 list_only=0
      eval "$3"
      echo "$suite_slots"' _ "$hl_suite_num" "$_a" "$hl_block" 2>"$sbX/slots.err"
}
if hl_new; then
  got=$(hl_slots 0); err=$(cat "$sbX/slots.err")
  if [ "$got" = 1 ] && [ -z "$err" ]; then pass "41b: no sandbox, one slot"; else fail "41b: sandbox off got '$got' $err"; fi
  got=$(hl_slots 1 SUITE_HOST_LOCK_FLOCK=/nonexistent); err=$(cat "$sbX/slots.err")
  if [ "$got" = 1 ] && [ -z "$err" ]; then pass "41b: no flock, one slot"; else fail "41b: no flock got '$got' $err"; fi
  got=$(hl_slots 1 SUITE_HOST_LOCK_FLOCK=/nonexistent SUITE_SLOTS=4); err=$(cat "$sbX/slots.err")
  if [ "$got" = 1 ] && grepq "$err" -F 'WARN: SUITE_SLOTS=4 needs the host suite lock for run-alone exclusion — using 1 slot'; then
    pass "41b: SUITE_SLOTS is clamped without a flock"
  else
    fail "41b: clamp got '$got' $err"
  fi
  if [ -n "$hl_flock" ]; then
    got=$(hl_slots 1 SUITE_SLOTS=4); err=$(cat "$sbX/slots.err")
    if [ "$got" = 4 ] && [ -z "$err" ]; then pass "41b: SUITE_SLOTS stands with a usable lock"; else fail "41b: usable got '$got' $err"; fi

    mkdir -p "$sbX/copy/scripts" "$sbX/decoy"
    cp -R "$RST_FIXTURE_DIR" "$RST_FIXTURE_DIR/../lib" "$sbX/copy/scripts/"
    # shellcheck disable=SC2016
    sed -i.bak 's|command -p getent passwd "\${UID:-\$(command -p id -u)}"|false|' "$sbX/copy/scripts/lib/himmel-tmp.sh"
    hl_suite "$sbX/normal/test-normal.sh" normal 'ev_ start'
    out=$(cd "$sbX" && env -u SUITE_HOST_LOCK -u HIMMEL_SUITE_HOST_LOCK_HELD -u HIMMEL_TEST_FIXTURE -u GITHUB_ACTIONS -u SUITE_SLOTS \
      HOME="$sbX/decoy" HIMMEL_RUNTIME_PREFLIGHT=0 SUITE_SANDBOX=off HIMMEL_TMP_ROOT="$sbX/tmproot" TMPDIR="$sbX/t" \
      HIMMEL_SUITE_SEMAPHORE_DIR="$sbX/sem" SUITE_LOCK_DIR="$sbX/locks/a.lock" FAIL_LOG_DIR="$sbX/fail" \
      HIMMEL_SUITE_LEDGER="$sbX/ledger" SUITE_FLAKE_LEDGER="$sbX/flake" \
      bash "$sbX/copy/scripts/ci/run-shell-tests.sh" "$sbX/normal" 2>&1); rc=$?
    if [ "$rc" = 2 ] && grepq "$out" -F 'host suite lock indeterminate — refusing' && ! hl_saw normal start; then
      pass "41b: a present flock with no lock path refuses before any suite"
    else
      fail "41b: no path rc=$rc $out"
    fi

    mkdir -p "$sbX/shim"
    printf '#!/usr/bin/env bash\nexit 64\n' > "$sbX/shim/flock"
    chmod +x "$sbX/shim/flock"
    got=$(hl_slots 1 PATH="$sbX/shim:$PATH"); err=$(cat "$sbX/slots.err")
    if [ "$got" = 4 ]; then pass "41e: a flock on PATH does not change usability"; else fail "41e: shimmed PATH got '$got' $err"; fi
    printf '*/test-alone.sh fixed port\n' > "$sbX/deny.txt"
    hl_suite "$sbX/alone/test-alone.sh" alone 'ev_ start; ev_ "probe=$(probe_ -s "$hp.rw")"; ev_ end'
    hl_run locks/a "$sbX/alone" SUITE_PARALLEL_DENY="$sbX/deny.txt" PATH="$sbX/shim:$PATH"; rc=$?
    if [ "$rc" = 0 ] && hl_saw alone 'probe=75'; then
      pass "41e: a run-alone suite holds the lock exclusively despite the shim"
    else
      fail "41e: rc=$rc $(hl_dump)"
    fi
    : > "$ev"
    hl_suite "$sbX/reader/test-reader.sh" reader 'ev_ start; sleep 4; ev_ end'
    hl_run locks/a "$sbX/reader" & pid_a=$!
    hl_wait 'hl_saw reader start'
    hl_run locks/b "$sbX/alone" SUITE_PARALLEL_DENY="$sbX/deny.txt" SUITE_HOST_LOCK_FLOCK="$sbX/shim/flock"; rc_b=$?
    wait "$pid_a"; rc_a=$?
    if [ "$rc_a" = 0 ] && [ "$rc_b" = 2 ] && ! hl_saw alone start; then
      pass "41e: a contender whose probe fails refuses beside a locked reader"
    else
      fail "41e: rc=$rc_a/$rc_b $(hl_dump)"
    fi
  else
    echo "  SKIP (no flock): 41b usable rows, 41e"
  fi
  rm -rf "$sbX"
else
  fail "41b: mktemp"
fi

if [ -n "$hl_flock" ]; then
  echo "== Case 42: a deny list is known only after a checked read =="
  for hl_row in missing directory unreadable partial empty nonewline; do
    hl_new || { fail "42: mktemp"; continue; }
    hl_suite "$sbX/probe/test-probe.sh" probe 'ev_ start; ev_ "probe=$(probe_ -s "$hp.rw")"; sleep 2; ev_ end'
    hl_suite "$sbX/reader/test-reader.sh" reader "$hl_body"
    dl="$sbX/deny.txt" hl_path=$PATH
    case "$hl_row" in
      missing) ;;
      directory) mkdir "$dl" ;;
      unreadable) : > "$dl"; chmod 000 "$dl" ;;
      partial)
        printf '*/test-nothing.sh first\n*/test-probe.sh second\n' > "$dl"
        mkdir -p "$sbX/shim"
        printf '#!/usr/bin/env bash\nif [ "${!#}" = %q ]; then head -n 1 -- %q; exit 1; fi\nexec /bin/cat "$@"\n' "$dl" "$dl" > "$sbX/shim/cat"
        chmod +x "$sbX/shim/cat"
        hl_path="$sbX/shim:$PATH" ;;
      empty) : > "$dl" ;;
      nonewline) printf '*/test-probe.sh last' > "$dl" ;;
    esac
    if [ "$hl_row" = unreadable ] && [ -r "$dl" ]; then echo "  SKIP (running as a reader of mode 000): 42 unreadable"; rm -rf "$sbX"; continue; fi
    [ "$(hl_probe -s "$hp.rw")" = 0 ] || fail "42: lock not free before $hl_row"
    hl_run locks/a "$sbX/probe" SUITE_PARALLEL_DENY="$dl" PATH="$hl_path" & pid_a=$!
    hl_wait 'hl_saw probe start'
    hl_run locks/b "$sbX/reader"; rc_b=$?
    wait "$pid_a"; rc_a=$?
    hl_free=$(hl_probe -x "$hp.rw")
    if [ "$hl_row" = empty ]; then
      if [ "$rc_a$rc_b$hl_free" = 000 ] && hl_saw probe 'probe=0' && hl_overlap probe reader; then
        pass "42: an empty list is known: the suite is ordinary"
      else
        fail "42: empty rc=$rc_a/$rc_b $(hl_dump)"
      fi
    elif [ "$rc_a$rc_b$hl_free" = 000 ] && hl_saw probe 'probe=75' && hl_ran reader && ! hl_overlap probe reader; then
      pass "42: $hl_row deny list: the suite runs alone"
    else
      fail "42: $hl_row rc=$rc_a/$rc_b free=$hl_free $(hl_dump)"
    fi
    chmod -R u+rw "$sbX" 2>/dev/null
    rm -rf "$sbX"
  done

  echo "== Case 43: nesting follows the parent's path, mode and version =="
  hl_parent() { hl_run locks/p "$sbX/parent" SUITE_HOST_LOCK= SUITE_PARALLEL_DENY="$sbX/pdeny.txt" "$@"; }
  hl_nest_new() {
    hl_new || return 1
    pp="$sbX/t/himmel-shell-suite-host"
    printf '*/test-parent.sh fixed port\n' > "$sbX/pdeny.alone"
    : > "$sbX/pdeny.txt"
    printf '*/test-alone.sh fixed port\n' > "$sbX/cdeny.txt"
    : > "$sbX/cdeny.none"
    hl_suite "$sbX/cnormal/test-normal.sh" child 'ev_ "marker=${HIMMEL_SUITE_HOST_LOCK_HELD:-none}"; ev_ start; [ ! -e "$sb/park" ] || { : > "$sb/parked"; wait_ "$sb/release"; }; ev_ end'
    hl_suite "$sbX/calone/test-alone.sh" calone 'ev_ start; ev_ end'
  }

  if hl_nest_new; then
    hl_suite "$sbX/parent/test-parent.sh" parent 'ev_ start; child_ a "$sb/cnormal" "$sb/cdeny.none"; ev_ "rc=$?"; ev_ end'
    hl_parent; rc_a=$?
    hl_mark=$(awk '$2=="child" && $3 ~ /^marker=/ {sub(/^marker=2:[sx]:/, "", $3); print $3}' "$ev")
    if [ "$rc_a" = 0 ] && hl_saw parent 'rc=0' && [ "$hl_mark" = "$pp" ]; then
      pass "43a: a nested runner uses its parent's lock path"
    else
      fail "43a: rc=$rc_a marker='$hl_mark' want $pp $(hl_dump)"
    fi
    rm -rf "$sbX"
  else
    fail "43a: mktemp"
  fi

  if hl_nest_new; then
    cp "$sbX/pdeny.alone" "$sbX/pdeny.txt"
    : > "$sbX/park"
    hl_suite "$sbX/parent/test-parent.sh" parent '
pp=$sb/t/himmel-shell-suite-host
ev_ start; ev_ "probe=$(probe_ -s "$pp.rw")"
child_ d1 "$sb/calone" "$sb/cdeny.txt"; ev_ "d1=$?"
child_ o "$sb/cnormal" "$sb/cdeny.none" & o=$!
wait_ "$sb/parked"
ev_ "fd8=$(fd8_ | wc -l | tr -d " ")"; fd8_ >> "$sb/fd8.txt"
child_ d2 "$sb/calone" "$sb/cdeny.txt"; ev_ "d2=$?"
child_ u "$sb/calone" "$sb/no-such-deny"; ev_ "u=$?"
: > "$sb/release"; wait "$o"; ev_ "o=$?"
ev_ end'
    hl_parent; rc_a=$?
    if [ "$rc_a" = 0 ] && hl_saw parent 'probe=75' && hl_saw parent 'd1=2' && hl_saw parent 'd2=2' && hl_saw parent 'u=2' \
      && hl_saw parent 'o=0' && ! hl_saw calone start \
      && grepq "$(cat "$sbX/child-d2.out")" -F 'run-alone suite nested under a shared host lock'; then
      pass "43b: under an exclusive parent a run-alone child suite is refused, an ordinary one runs"
    else
      fail "43b: rc=$rc_a $(hl_dump)"
    fi
    if hl_saw parent 'fd8=0'; then pass "43f: no suite, wrapper or watcher holds the lock fd under an exclusive parent"; else fail "43f(b): $(cat "$sbX/fd8.txt" 2>/dev/null) $(hl_dump)"; fi
    rm -rf "$sbX"
  else
    fail "43b: mktemp"
  fi

  if hl_nest_new; then
    mkdir "$sbX/cdeny.dir"
    hl_suite "$sbX/parent/test-parent.sh" parent '
ev_ start
child_ 1 "$sb/calone" "$sb/cdeny.txt"; ev_ "c1=$?"
child_ 2 "$sb/calone" "$sb/no-such-deny"; ev_ "c2=$?"
child_ 3 "$sb/calone" "$sb/cdeny.dir"; ev_ "c3=$?"
sleep 1; ev_ end'
    hl_suite "$sbX/reader/test-reader.sh" reader "$hl_body"
    hl_parent & pid_a=$!
    hl_wait 'hl_saw parent start'
    hl_run locks/r "$sbX/reader" SUITE_HOST_LOCK="$pp"; rc_b=$?
    wait "$pid_a"; rc_a=$?
    if [ "$rc_a$rc_b" = 00 ] && hl_saw parent 'c1=2' && hl_saw parent 'c2=2' && hl_saw parent 'c3=2' && ! hl_saw calone start; then
      pass "43c: under a shared parent every run-alone child suite is refused"
    else
      fail "43c: rc=$rc_a/$rc_b $(hl_dump)"
    fi
    rm -rf "$sbX"
  else
    fail "43c: mktemp"
  fi

  if hl_nest_new; then
    hl_suite "$sbX/parent/test-parent.sh" parent '
ev_ start; : > "$sb/parent.up"; wait_ "$sb/go"
child_ d "$sb/cnormal" "$sb/cdeny.none" SUITE_LOCK_WAIT=0; ev_ "rc=$?"
ev_ end'
    hl_suite "$sbX/alone/test-alone.sh" w 'ev_ start; ev_ end'
    printf '*/test-alone.sh fixed port\n' > "$sbX/wdeny.txt"
    hl_parent & pid_a=$!
    hl_wait '[ -e "$sbX/parent.up" ]'
    hl_run locks/w "$sbX/alone" SUITE_HOST_LOCK="$pp" SUITE_PARALLEL_DENY="$sbX/wdeny.txt" & pid_b=$!
    hl_gate=0
    hl_wait '[ "$(hl_probe -x "$pp.gate" 2>/dev/null)" = 75 ]' && hl_gate=1
    : > "$sbX/go"
    wait "$pid_a"; rc_a=$?
    wait "$pid_b"; rc_b=$?
    hl_ce=$(hl_at child end) hl_ws=$(hl_at w start)
    if [ "$hl_gate$rc_a$rc_b" = 100 ] && hl_saw parent 'rc=0' && [ -n "$hl_ce" ] && [ -n "$hl_ws" ] \
      && awk -v a="$hl_ce" -v b="$hl_ws" 'BEGIN{exit !(a<b)}'; then
      pass "43d: an ordinary child takes no second hold behind a waiting writer"
    else
      fail "43d: rc=$rc_a/$rc_b $(hl_dump)"
    fi
    rm -rf "$sbX"
  else
    fail "43d: mktemp"
  fi

  if hl_nest_new; then
    : > "$sbX/park"
    hl_suite "$sbX/parent/test-parent.sh" parent '
ev_ start
child_ e "$sb/cnormal" "$sb/cdeny.none" & o=$!
wait_ "$sb/parked"
ev_ "fd8=$(fd8_ | wc -l | tr -d " ")"; fd8_ >> "$sb/fd8.txt"
wait_ "$sb/release"
wait "$o"; ev_ "rc=$?"
ev_ end'
    hl_suite "$sbX/reader/test-reader.sh" reader 'ev_ start; sleep 1; ev_ end; : > "$sb/release"'
    hl_parent & pid_a=$!
    hl_wait '[ -e "$sbX/parked" ]'
    hl_run locks/r "$sbX/reader" SUITE_HOST_LOCK="$pp"; rc_b=$?
    : > "$sbX/release"
    wait "$pid_a"; rc_a=$?
    if [ "$rc_a$rc_b" = 00 ] && hl_saw parent 'rc=0' && hl_overlap reader child; then
      pass "43e: an ordinary parent, child and outside reader share the lock"
    else
      fail "43e: rc=$rc_a/$rc_b $(hl_dump)"
    fi
    if hl_saw parent 'fd8=0'; then pass "43f: no suite, wrapper or watcher holds the lock fd under a shared parent"; else fail "43f(e): $(cat "$sbX/fd8.txt" 2>/dev/null) $(hl_dump)"; fi
    rm -rf "$sbX"
  else
    fail "43e: mktemp"
  fi

  if hl_nest_new; then
    hl_suite "$sbX/parent/test-parent.sh" parent '
ev_ start
export HIMMEL_SUITE_HOST_LOCK_HELD=$sb/t/himmel-shell-suite-host
child_ g "$sb/cnormal" "$sb/cdeny.none"; ev_ "rc=$?"
ev_ end'
    hl_parent; rc_a=$?
    if [ "$rc_a" = 0 ] && hl_saw parent 'rc=2' && ! hl_saw child start; then
      pass "43g: a marker that is not version 2 refuses every child suite"
    else
      fail "43g: rc=$rc_a $(hl_dump)"
    fi
    rm -rf "$sbX"
  else
    fail "43g: mktemp"
  fi

  for hl_mode in x s; do
    hl_nest_new || { fail "43h: mktemp"; continue; }
    [ "$hl_mode" != x ] || cp "$sbX/pdeny.alone" "$sbX/pdeny.txt"
    pa="$sbX/locks/A"
    hl_suite "$sbX/calone/test-alone.sh" calone 'ev_ start; ev_ "b=$(probe_ -s "$sb/locks/B.rw")"; ev_ "a=$(probe_ -s "$sb/locks/A.rw")"; ev_ end'
    hl_suite "$sbX/parent/test-parent.sh" parent '
ev_ start; child_ h "$sb/calone" "$sb/cdeny.txt" SUITE_HOST_LOCK="$sb/locks/B"; ev_ "rc=$?"; ev_ end'
    hl_parent SUITE_HOST_LOCK="$pa"; rc_a=$?
    hl_a=0
    [ "$hl_mode" = s ] || hl_a=75
    if [ "$rc_a" = 0 ] && hl_saw parent 'rc=0' && hl_saw calone 'b=75' && hl_saw calone "a=$hl_a"; then
      pass "43h: a child with its own lock runs alone on it under a $hl_mode parent"
    else
      fail "43h: $hl_mode rc=$rc_a $(hl_dump)"
    fi
    rm -rf "$sbX"
  done

  echo "== Case 44: no shared request passes a run-alone suite that owns the gate =="
  if hl_new; then
    hl_suite "$sbX/alone/test-alone.sh" w 'ev_ start; sleep 1; ev_ end'
    hl_suite "$sbX/normal/test-normal.sh" r 'ev_ start; ev_ end'
    printf '*/test-alone.sh fixed port\n' > "$sbX/deny.txt"
    exec 5>>"$hp.rw"
    "$hl_flock" -s 5
    hl_run locks/a "$sbX/alone" SUITE_PARALLEL_DENY="$sbX/deny.txt" 5>&- & pid_a=$!
    hl_wait '[ "$(hl_probe -x "$hp.gate" 2>/dev/null)" = 75 ]'
    hl_run locks/b "$sbX/normal" 5>&- & pid_b=$!
    hl_wait 'hl_saw r start || grep -qs "WAITING: host suite lock" "$sbX/locks_b.out"'
    hl_early=0
    ! hl_saw r start || hl_early=1
    exec 5>&-
    wait "$pid_a"; rc_a=$?
    wait "$pid_b"; rc_b=$?
    hl_ws=$(hl_at w start) hl_rs=$(hl_at r start)
    if [ "$rc_a$rc_b$hl_early" = 000 ] && [ -n "$hl_ws" ] && [ -n "$hl_rs" ] \
      && awk -v a="$hl_ws" -v b="$hl_rs" 'BEGIN{exit !(a<b)}'; then
      pass "44: the run-alone suite goes first"
    else
      fail "44: rc=$rc_a/$rc_b early=$hl_early $(hl_dump)"
    fi
    rm -rf "$sbX"
  else
    fail "44: mktemp"
  fi

  echo "== Case 45: admission and the fast lane =="
  hl_many() {
    local _i
    for ((_i = 1; _i <= $2; _i++)); do
      hl_suite "$sbX/$1/test-$1-$_i.sh" "$1" 'ev_ start; wait_ "$sb/release"; ev_ end'
    done
  }
  hl_waiting() { grep -qs 'queued behind the machine lock' "$sbX/$1.out"; }
  if hl_new; then
    for hl_w in r1 r2 r3 r4 r5; do hl_many "$hl_w" 6; done
    hl_many small 5
    pids=()
    for hl_w in r1 r2 r3 r4; do
      hl_run "locks/$hl_w" "$sbX/$hl_w" SUITE_SLOTS=4 HIMMEL_SUITE_SLOTS=6 SUITE_LOCK_DIR="$sbX/locks/one.lock" & pids+=("$!")
    done
    hl_wait 'hl_saw r1 start && hl_saw r2 start && hl_saw r3 start && hl_saw r4 start'
    hl_owners=$(cat "$sbX"/locks/one.lock/owner "$sbX"/locks/one.lock.[234]/owner 2>/dev/null | grep '^scan=' | sort -u | wc -l | tr -d ' ')
    hl_run locks/r5 "$sbX/r5" SUITE_SLOTS=4 HIMMEL_SUITE_SLOTS=6 SUITE_LOCK_DIR="$sbX/locks/one.lock" & pids+=("$!")
    hl_wait 'hl_waiting locks_r5'
    hl_fifth=0
    ! hl_waiting locks_r5 || hl_saw r5 start || hl_fifth=1
    hl_run locks/small "$sbX/small" SUITE_SLOTS=4 HIMMEL_SUITE_SLOTS=6 SUITE_LOCK_DIR="$sbX/locks/one.lock" & pids+=("$!")
    hl_wait 'hl_saw small start'
    hl_fast=0
    ! grep -qs '^scan=.*small' "$sbX/locks/one.lock.fast/owner" || hl_fast=1
    : > "$sbX/release"
    hl_rc=0
    for hl_p in "${pids[@]}"; do wait "$hl_p" || hl_rc=1; done
    if [ "$hl_owners$hl_fifth$hl_fast$hl_rc" = 4110 ] && hl_saw r5 start; then
      pass "45a: four full runs and one small run hold slots, a fifth full run waits"
    else
      fail "45a: owners=$hl_owners fifth=$hl_fifth fast=$hl_fast rc=$hl_rc $(hl_dump)"
    fi
    rm -rf "$sbX"
  else
    fail "45a: mktemp"
  fi
  if hl_new; then
    hl_many first 5
    hl_many second 6
    hl_run locks/first "$sbX/first" SUITE_SLOTS=1 SUITE_LOCK_DIR="$sbX/locks/one.lock" & pid_a=$!
    hl_wait 'hl_saw first start'
    hl_held=0
    ! grep -qs '^scan=.*first' "$sbX/locks/one.lock/owner" || hl_held=1
    hl_run locks/second "$sbX/second" SUITE_SLOTS=1 SUITE_LOCK_DIR="$sbX/locks/one.lock" & pid_b=$!
    hl_wait 'hl_waiting locks_second'
    hl_q=0
    ! hl_waiting locks_second || hl_saw second start || hl_q=1
    : > "$sbX/release"
    wait "$pid_a"; rc_a=$?
    wait "$pid_b"; rc_b=$?
    if [ "$rc_a$rc_b$hl_held$hl_q" = 0011 ] && hl_saw second start && [ ! -e "$sbX/locks/one.lock.fast" ]; then
      pass "45b: at one slot every run queues for the base directory"
    else
      fail "45b: rc=$rc_a/$rc_b held=$hl_held queued=$hl_q $(hl_dump)"
    fi
    rm -rf "$sbX"
  else
    fail "45b: mktemp"
  fi
  if hl_new; then
    hl_many small 3
    hl_many full 6
    hl_run locks/small "$sbX/small" SUITE_SLOTS=4 SUITE_LOCK_DIR="$sbX/locks/one.lock" & pid_a=$!
    hl_wait 'hl_saw small start'
    hl_run locks/full "$sbX/full" SUITE_SLOTS=1 SUITE_LOCK_DIR="$sbX/locks/one.lock" & pid_b=$!
    hl_wait 'hl_saw full start'
    hl_both=0
    [ ! -e "$sbX/locks/one.lock.fast/owner" ] || [ ! -e "$sbX/locks/one.lock/owner" ] || hl_both=1
    : > "$sbX/release"
    wait "$pid_a"; rc_a=$?
    wait "$pid_b"; rc_b=$?
    if [ "$rc_a$rc_b$hl_both" = 001 ] && hl_saw full start; then
      pass "45c: a fast run and a one-slot run hold their directories together"
    else
      fail "45c: rc=$rc_a/$rc_b both=$hl_both $(hl_dump)"
    fi
    rm -rf "$sbX"
  else
    fail "45c: mktemp"
  fi

  echo "== Case 46: the hold spans every attempt and ends after the last =="
  if hl_new; then
    mkdir -p "$sbX/copy/scripts"
    cp -R "$RST_FIXTURE_DIR" "$RST_FIXTURE_DIR/../lib" "$sbX/copy/scripts/"
    hl_copy="$sbX/copy/scripts/ci/run-shell-tests.sh"
    sed -i.bak -e 's|^    _attempt=2$|    _attempt=2; : > "$SB46/between"; while [ ! -e "$SB46/go1" ]; do sleep 0.1; done|' \
      -e 's|^  _host_lock_drop$|  _host_lock_drop; : > "$SB46/dropped"; while [ ! -e "$SB46/go2" ]; do sleep 0.1; done|' "$hl_copy"
    hl_suite "$sbX/alone/test-alone.sh" alone ''
    printf '#!/usr/bin/env bash\n[ -e %q ] && exit 0\n: > %q\nexit 1\n' "$sbX/once" "$sbX/once" > "$sbX/alone/test-alone.sh"
    printf '*/test-alone.sh fixed port\n' > "$sbX/deny.txt"
    hl_saved=$RUNNER
    RUNNER=$hl_copy
    hl_run locks/a "$sbX/alone" SUITE_PARALLEL_DENY="$sbX/deny.txt" SB46="$sbX" & pid_a=$!
    RUNNER=$hl_saved
    hl_wait '[ -e "$sbX/between" ]'
    hl_mid=$(hl_probe -x "$hp.rw")
    : > "$sbX/go1"
    hl_wait '[ -e "$sbX/dropped" ]'
    hl_after=$(hl_probe -x "$hp.rw")
    hl_alive=0
    ! kill -0 "$pid_a" 2>/dev/null || hl_alive=1
    : > "$sbX/go2"
    wait "$pid_a"; rc_a=$?
    if [ "$hl_mid" = 75 ]; then pass "46a: the lock is held between attempts"; else fail "46a: probe=$hl_mid $(hl_dump)"; fi
    if [ "$hl_after$hl_alive$rc_a" = 010 ] && grep -qs 'test-alone' "$sbX/flake"; then
      pass "46b: the lock is free after the last attempt, with the runner still alive"
    else
      fail "46b: probe=$hl_after alive=$hl_alive rc=$rc_a $(hl_dump)"
    fi
    rm -rf "$sbX"
  else
    fail "46: mktemp"
  fi
fi

echo "== Cases 47-50: --print-jobs, [RED-SKIP] and [NOT-STARTED] =="
pj_new() {
  pj=$(mktemp -d "$SUITE_LOCK_SANDBOX/pj.XXXXXX") || { fail "$1: mktemp"; return 1; }
  mkdir -p "$pj/tree/scripts/t" "$pj/bin" "$pj/peak" "$pj/home" || { fail "$1: mkdir"; return 1; }
  cp -R "$RST_FIXTURE_DIR" "$RST_FIXTURE_DIR/../lib" "$pj/tree/scripts/"
  cat >> "$pj/tree/scripts/lib/suite-bwrap.sh" <<'SHEOF'
suite_bwrap_decide() { echo bwrap; }
suite_bwrap_prepare_tmp() { [ ! -e "${PJ_NO_PREPARE:-/nonexistent}" ]; }
suite_bwrap_argv() { SUITE_BWRAP_ARGV=(env); }
SHEOF
  # shellcheck disable=SC2016  # the shim body expands when it runs
  printf '#!/usr/bin/env bash\nif [ "$*" = _NPROCESSORS_ONLN ]; then echo "$PJ_CPUS"; else exec %s "$@"; fi\n' "$(command -v getconf)" > "$pj/bin/getconf"
  chmod +x "$pj/bin/getconf"
}
pj_peers() {
  local _n
  for _n in 1 2 3 4 5; do
    cat > "$pj/tree/scripts/t/test-peer$_n.sh" <<SHEOF
#!/usr/bin/env bash
: > "$pj/peak/run.$_n"
for _i in 1 2 3 4 5 6 7 8 9 10; do set -- "$pj/peak"/run.*; echo "\$#" >> "$pj/peak/seen"; sleep 0.2; done
rm -f "$pj/peak/run.$_n"
SHEOF
  done
}
pj_run() {
  (cd "$pj/tree" && env -u SUITE_JOBS -u SUITE_SANDBOX -u SUITE_PARALLEL_DENY -u SUITE_LOCK_WAIT -u SUITE_TIMEOUT -u GITHUB_ACTIONS -u HIMMEL_CANARY_HOME \
    HOME="$pj/home" PATH="$pj/bin:$PATH" PJ_CPUS="${pj_cpus:-4}" HIMMEL_SUITE_SEMAPHORE_DIR="$pj/sem" SUITE_SLOTS=1 "$@")
}
pj_runner=scripts/ci/run-shell-tests.sh

if pj_new 47; then
  pj_peers
  pj_case() {
    local _label="$1" _want="$2" _said _rc _peak _run
    shift 2
    _said=$(pj_run "$@" bash "$pj_runner" --print-jobs scripts/t 2>/dev/null); _rc=$?
    rm -f "$pj/peak/seen"
    pj_run "$@" bash "$pj_runner" scripts/t > "$pj/out" 2>&1; _run=$?
    _peak=$(sort -n "$pj/peak/seen" 2>/dev/null | tail -n 1)
    if [ "$_rc/$_run" = 0/0 ] && [ "$_said" = "$_want" ] && [ "$_peak" = "$_want" ]; then
      pass "47: --print-jobs says $_want and a real run peaks at $_want ($_label)"
    else
      fail "47: $_label: want $_want, said '$_said' (rc=$_rc), peak '$_peak' (rc=$_run); out: $(tail -n 5 "$pj/out")"
    fi
  }
  pj_cpus=4 pj_case "4 CPUs" 1 env
  pj_cpus=8 pj_case "8 CPUs" 2 env
  pj_cpus=16 pj_case "16 CPUs" 4 env
  pj_cpus=4 pj_case "SUITE_JOBS=3" 3 env SUITE_JOBS=3
  rm -f "$pj/tree/scripts/ci/parallel-deny.txt"
  pj_cpus=4 pj_case "SUITE_JOBS=3 without the deny list" 1 env SUITE_JOBS=3
  rm -rf "$pj"
fi

if pj_new 48; then
  printf '#!/usr/bin/env bash\nexit 0\n' > "$pj/tree/scripts/t/test-one.sh"
  mkdir -p "$pj/scan.lock" "$pj/sem/slot-1"
  printf 'pid=%s\nhost=%s\nstarted=%s\n' "$$" "${HOSTNAME:-$(hostname)}" "$(date +%s)" > "$pj/scan.lock/owner"
  printf 'pid=%s\nidentity=\nlabel=held\nstarted=%s\n' "$$" "$(date +%s)" > "$pj/sem/slot-1/owner"
  pj_run SUITE_LOCK_DIR="$pj/scan.lock" bash "$pj_runner" scripts/t > "$pj/out" 2>&1; pj_scan_rc=$?
  pj_run HIMMEL_SUITE_SLOTS=1 bash "$pj_runner" scripts/t >> "$pj/out" 2>&1; pj_slot_rc=$?
  pj_said=$(pj_run SUITE_LOCK_DIR="$pj/scan.lock" HIMMEL_SUITE_SLOTS=1 SUITE_LOCK_WAIT=2 bash "$pj_runner" --print-jobs scripts/t 2>/dev/null); pj_rc=$?
  if [ "$pj_scan_rc/$pj_slot_rc" = 2/75 ] && [ "$pj_rc/$pj_said" = 0/1 ]; then
    pass "48: --print-jobs answers while the scan lock and every slot are held"
  else
    fail "48: control rc=$pj_scan_rc/$pj_slot_rc (want 2/75), --print-jobs rc=$pj_rc said '$pj_said'; out: $(tail -n 8 "$pj/out")"
  fi
  rm -rf "$pj"
fi

if pj_new 49; then
  printf '#!/usr/bin/env bash\n[ -e %q ] || { : > %q; echo "SKIP x"; }\nexit 7\n' "$pj/once" "$pj/once" > "$pj/tree/scripts/t/test-skipred.sh"
  printf '#!/usr/bin/env bash\nexit 7\n' > "$pj/tree/scripts/t/test-plainred.sh"
  out49=$(pj_run bash "$pj_runner" scripts/t 2>&1); rc49=$?
  if [ "$rc49" -eq 1 ] && [ "$(grep -c '^\[FAIL\] scripts/t/test-skipred.sh (rc=7' <<< "$out49")" = 1 ] \
     && [ "$(grep '^\[RED-SKIP\]' <<< "$out49")" = '[RED-SKIP] scripts/t/test-skipred.sh' ]; then
    pass "49: a red whose first attempt alone printed SKIP gets one [RED-SKIP] line, a plain red gets none"
  else
    fail "49: rc=$rc49 out: $out49"
  fi
  rm -rf "$pj"
fi

if pj_new 50; then
  printf '#!/usr/bin/env bash\n: > %q\nexit 1\n' "$pj/started" > "$pj/tree/scripts/t/test-one.sh"
  : > "$pj/no-prepare"
  out50=$(pj_run PJ_NO_PREPARE="$pj/no-prepare" bash "$pj_runner" scripts/t 2>&1); rc50=$?
  pj_started=no; [ ! -e "$pj/started" ] || pj_started=yes
  out50b=$(pj_run bash "$pj_runner" scripts/t 2>&1); rc50b=$?
  if [ "$rc50/$pj_started" = 1/no ] && [ "$(grep -cxF '[NOT-STARTED] scripts/t/test-one.sh' <<< "$out50")" = 2 ]; then
    pass "50a: a suite whose sandbox cannot be prepared prints [NOT-STARTED] for each attempt and never starts"
  else
    fail "50a: rc=$rc50 started=$pj_started out: $out50"
  fi
  if [ "$rc50b" -eq 1 ] && [ -e "$pj/started" ] && ! grepq "$out50b" -F '[NOT-STARTED]'; then
    pass "50b: a suite that really exits 1 prints no [NOT-STARTED]"
  else
    fail "50b: rc=$rc50b out: $out50b"
  fi
  rm -rf "$pj"
fi

echo "== Cases 51-52: SUITE_TIER_MODE=flow =="
if pj_new 51; then
  printf '#!/usr/bin/env bash\n: > %q\n' "$pj/flow-ran" > "$pj/tree/scripts/t/test-flow.sh"
  printf '#!/usr/bin/env bash\n: > %q\n' "$pj/pr-ran" > "$pj/tree/scripts/t/test-pr.sh"
  printf 'scripts/t/test-flow.sh\tflow\tflow:x\n' > "$pj/tiers.tsv"
  out51=$(pj_run SUITE_TIER_MODE=flow SUITE_TIERS_TSV="$pj/tiers.tsv" bash "$pj_runner" scripts/t 2>&1); rc51=$?
  if [ "$rc51" -eq 0 ] && [ -e "$pj/flow-ran" ] && [ ! -e "$pj/pr-ran" ]; then
    pass "51: flow mode runs the flow suite and skips the pr suite"
  else
    fail "51: rc=$rc51 out: $out51"
  fi
  out51b=$(pj_run SUITE_TIER_MODE=flow SUITE_TIERS_TSV="$pj/no-such-tiers" bash "$pj_runner" scripts/t 2>&1); rc51b=$?
  if [ "$rc51b" -eq 2 ] && grepq "$out51b" 'could not read'; then
    pass "51b: flow mode with an unreadable tier file is refused, not green on nothing"
  else
    fail "51b: rc=$rc51b out: $out51b"
  fi
  for m51 in all pr impacted daily; do
    out52=$(pj_run SUITE_TIER_MODE="$m51" SUITE_TIERS_TSV="$pj/tiers.tsv" bash "$pj_runner" --list scripts/t 2>&1); rc52=$?
    n52=$(grep -c '^\[RUN \] scripts/t/test-' <<< "$out52")
    want52=2; [ "$m51" != daily ] || want52=0
    if [ "$rc52" -eq 0 ] && [ "$n52" -eq "$want52" ]; then
      pass "52: mode $m51 treats a flow suite like a pr suite ($n52 of 2 listed to run)"
    else
      fail "52: mode $m51: rc=$rc52, $n52 listed to run, want $want52; out: $out52"
    fi
  done
  rm -rf "$pj"
fi

path_without() {
  local farm="$1" dir
  mkdir -p "$farm" || return 1
  local IFS=:
  for dir in $PATH; do
    case "$dir" in /*) ln -s "$dir"/* "$farm/" 2>/dev/null ;; esac
  done
  rm -f "${farm:?}/$2"
}

echo "== Cases 53-54: the flow suites never pass without their tools, and the flow suite is always listed =="
if pj_new 53; then
  src53=$(cd "$RST_FIXTURE_DIR/../.." && pwd)
  for t53 in pre-commit git; do
    path_without "$pj/no-$t53" "$t53" || fail "53: could not build the PATH without $t53"
    if [ "$t53" != pre-commit ] && ! command -v pre-commit >/dev/null 2>&1; then
      { printf '#!/bin/sh\nexit 0\n' > "$pj/no-$t53/pre-commit" && chmod +x "$pj/no-$t53/pre-commit"; } || fail "53: could not stand in for pre-commit"
    fi
    for s53 in scripts/testing/test-flow-commit-push.sh scripts/hooks/test-check-commit-msg-precommit.sh scripts/hooks/test-fork-precommit-core.sh; do
      out53=$(cd "$src53" && env HOME="$pj/home" PATH="$pj/no-$t53" bash "$s53" 2>&1); rc53=$?
      if [ "$rc53" -ne 0 ] && grep -qE "(missing tool: $t53|FAIL: $t53 not installed)" <<< "$out53"; then
        pass "53: $s53 without $t53 exits $rc53 and names it"
      else
        fail "53: $s53 without $t53: rc=$rc53 out: $out53"
      fi
    done
  done

  mkdir -p "$pj/tree/scripts/cr" "$pj/tree/scripts/testing" "$pj/tree/docs"
  cp "$src53/scripts/cr/impacted-suites.sh" "$src53/scripts/cr/anchor-handoff.sh" "$pj/tree/scripts/cr/"
  cp "$src53/scripts/testing/test-flow-commit-push.sh" "$pj/tree/scripts/testing/"
  printf '# doc\n' > "$pj/tree/docs/note.md"
  { git -C "$pj/tree" init -q && git -C "$pj/tree" config user.email t@e && git -C "$pj/tree" config user.name t &&
    git -C "$pj/tree" add -A && git -C "$pj/tree" commit -q -m "chore: base"; } || fail "54: fixture repository"
  printf 'more\n' >> "$pj/tree/docs/note.md"
  git -C "$pj/tree" commit -q -am "docs: note" || fail "54: fixture docs commit"
  out54=$(pj_run env PATH="$pj/no-pre-commit" bash "$pj_runner" --list --impacted HEAD~1..HEAD scripts 2>&1); rc54=$?
  if [ "$rc54" -eq 0 ] && grep -qE '^\[RUN \] scripts/testing/test-flow-commit-push\.sh' <<< "$out54"; then
    pass "54: a docs-only selection on a host without pre-commit still lists the flow suite to run"
  else
    fail "54: rc=$rc54 out: $out54"
  fi
  rm -rf "$pj"
fi

echo "== Case 55: a stopped run leaves no suite behind =="
if [ -r "/proc/$$/winpid" ]; then
  echo "  SKIP  55: the runner does not stop a suite tree on Git Bash, whose ps has no -o"
else
st_wait() { local _i; for ((_i = 0; _i < 150; _i++)); do eval "$1" && return 0; sleep 0.1; done; return 1; }
st_alive() { local _s; _s=$(ps -o stat= -p "$1" 2>/dev/null) || return 1; case "$_s" in ''|*Z*) return 1 ;; esac; }
st_gone() { local _f; for _f in "$pj"/pid.*; do ! st_alive "$(cat "$_f")" || return 1; done; }
st_case() {
  local _jobs="$1" _sig="$2" _want="$3" _child="$4" _rc=not-ready _pid _run _f _foreign _live=""
  pj_new "55 $_jobs/$_sig" || return
  cat > "$pj/tree/scripts/t/test-long.sh" <<SHEOF
#!/usr/bin/env bash
echo \$\$ > "$pj/pid.test"
sleep 600 & echo \$! > "$pj/pid.group"
if [ "$_child" = own ]; then set -m; sleep 600 & echo \$! > "$pj/pid.own"; set +m; fi
if [ "$_child" = stubborn ]; then
  bash -c 'trap "" TERM; echo \$\$ > "\$0"; exec sleep 600' "$pj/pid.stubborn" &
  while [ ! -s "$pj/pid.stubborn" ]; do sleep 0.1; done
fi
: > "$pj/ready"
wait
SHEOF
  bash -c 'exec -a "$0" sleep 600' "$pj/tree/scripts/t/test-long.sh" &
  _foreign=$!
  set -m
  # shellcheck disable=SC2016  # expands in the runner's own shell
  pj_run SUITE_JOBS="$_jobs" SUITE_TIMEOUT="$st_cap" SUITE_LOCK_DIR="$pj/lock" bash -c 'echo $$ > "$0"; exec bash "$@"' "$pj/runner.pid" "$pj_runner" scripts/t > "$pj/out" 2>&1 &
  _pid=$!
  set +m
  if st_wait '[ -e "$pj/ready" ]'; then
    _run=$(cat "$pj/runner.pid")
    if [ "$_sig" = none ]; then
      kill "$(cat "$pj/pid.group")" 2>/dev/null
    else
      kill -s "$_sig" "$_run" 2>/dev/null
      [ "$_child" != stubborn ] || { sleep 0.5; kill -s "$_sig" "$_run" 2>/dev/null; }
    fi
    st_wait '! st_alive "$_run"' || kill -KILL "$_run" 2>/dev/null
    wait "$_pid" 2>/dev/null; _rc=$?
    st_wait 'st_gone' || for _f in "$pj"/pid.*; do
      ! st_alive "$(cat "$_f")" || _live="$_live ${_f##*.}"
    done
  else
    [ ! -s "$pj/runner.pid" ] || kill -TERM "$(cat "$pj/runner.pid")" 2>/dev/null
    st_wait '! st_alive "$_pid"' || kill -KILL "$_pid" 2>/dev/null
    wait "$_pid" 2>/dev/null
  fi
  ! pgrep -f -x "sleep $st_cap" >/dev/null || _live="$_live watchdog"
  if [ "$_rc" = "$_want" ] && [ -z "$_live" ] && [ ! -e "$pj/lock" ] && st_alive "$_foreign" \
    && [ -z "$(find "$pj/sem" -name 'slot-*' 2>/dev/null)" ]; then
    pass "55: jobs=$_jobs signal=$_sig -> rc $_want, nothing of the suite lives, lock and slot free, foreign process alive"
  else
    fail "55: jobs=$_jobs signal=$_sig rc=$_rc (want $_want) live:$_live sem=$(find "$pj/sem" 2>/dev/null | tr '\n' ' ') out: $(tail -n 8 "$pj/out")"
  fi
  for _f in "$pj"/pid.*; do [ ! -e "$_f" ] || kill -KILL "$(cat "$_f")" 2>/dev/null; done
  kill -KILL "$_foreign" 2>/dev/null
  for _f in $(ps -e -o pid=,command= | awk -v c="$st_cap" '$2 == "sleep" && $3 == c { print $1 }'); do kill "$_f" 2>/dev/null; done
  rm -rf "$pj"
}
st_cap=$((100000 + $$))
st_int=130
# shellcheck disable=SC2016  # expands in the runner's bash
[ "$(bash -c 'echo "${BASH_VERSINFO[0]}"')" -ge 4 ] || st_int=129
st_case 1 TERM 143 own
st_case 1 INT "$st_int" own
st_case 1 HUP 129 own
st_case 1 none 0 group
st_case 1 TERM 143 stubborn
st_case 2 TERM 143 group
st_reuse=$(
  # shellcheck source=../lib/proc-tree.sh
  # shellcheck disable=SC1091
  . "$RST_FIXTURE_DIR/../lib/proc-tree.sh"
  eval "$(sed -n '/^_suite_ours() {/,/^trap /{/^trap /!p;}' "$RUNNER")"
  set -m
  sleep 600 & _p=$!
  set +m
  # shellcheck disable=SC2034  # read by the functions just evaluated
  suite_pid=$_p suite_ident='posix:an earlier process' watch_pid=$_p watch_ident='posix:an earlier process'
  _suite_stop
  st_alive "$_p" && printf 'kept '
  # shellcheck disable=SC2034  # read by the functions just evaluated
  suite_ident=$(proc_tree_process_identity "$_p") watch_pid=''
  _suite_stop
  st_wait '! st_alive "$_p"' && printf 'stopped'
  kill "$_p" 2>/dev/null
  _f=$(mktemp "$SUITE_LOCK_SANDBOX/orphan.XXXXXX") || exit 1
  set -m
  bash -c 'sleep 600 >/dev/null 2>&1 & echo $! > "$0"' "$_f" & _p=$!
  set +m
  wait "$_p"
  # shellcheck disable=SC2034  # read by the functions just evaluated
  suite_pid=$_p suite_ident='posix:an exited suite' watch_pid=''
  _suite_stop
  st_wait '! st_alive "$(cat "$_f")"' && printf ' orphan'
  kill "$(cat "$_f")" 2>/dev/null
  rm -f "$_f"
)
if [ "$st_reuse" = 'kept stopped orphan' ]; then
  pass "55: a reused number is left alone, the recorded process and an exited suite's child are stopped"
else
  fail "55: reused number: got '$st_reuse' (want 'kept stopped orphan')"
fi
fi

echo "== Case 56: a suite starts with interrupts at their default =="
for si_jobs in 1 2; do
  pj_new "56 jobs=$si_jobs" || continue
  printf '#!/usr/bin/env bash\ntrap "exit 0" INT\nkill -s INT $$\nexit 1\n' > "$pj/tree/scripts/t/test-int.sh"
  if (trap '' INT; pj_run SUITE_JOBS="$si_jobs" bash "$pj_runner" scripts/t) > "$pj/out" 2>&1; then
    pass "56: jobs=$si_jobs a suite hears INT although the runner was started with it ignored"
  else
    fail "56: jobs=$si_jobs the suite did not hear INT: $(tail -n 8 "$pj/out")"
  fi
  rm -rf "$pj"
done

rst_tally
