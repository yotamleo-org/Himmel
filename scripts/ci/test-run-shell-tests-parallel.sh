#!/usr/bin/env bash
# scripts/ci/test-run-shell-tests-parallel.sh — run-shell-tests.sh runs up to
# SUITE_JOBS suites at once, and a suite on the parallel deny-list alone.
#
#   P2. A deny-listed suite starts only after every running suite finished,
#       and nothing starts beside it.
#   P3. A real shard's duration profile (copied from a CI log, scaled down)
#       runs four suites at once under SUITE_JOBS=4.
#   P4. With no SUITE_JOBS outside CI the runner stays serial.
#   P5. A failing suite's rc, [FAIL] line and log tail survive a parallel run.
#   P6. Under SUITE_STOP_ON_FAIL, a failure collected while draining the lanes
#       for a deny-listed suite stops that suite from running.
#   P7. A run budget that expires while the runner waits for a free lane keeps
#       the waiting suite from starting.
#   P8. The deny-list matches a suite however the scan root is spelled (a
#       symlink to the suites' directory).
#   P9. A runner terminated mid-run leaves no parallel suite running.
#  P10. A lane that dies without a result stops the run with rc 2.
#  P11. A hard-listed suite that writes a live-state sentinel in one lane
#       fails with [LIVE-STATE]; the clean suite in the other lane passes.
#  P12. An unreadable deny-list runs a parallel run one suite at a time.
#  P13. With no SUITE_JOBS, GitHub Actions uses the CPU count (2 or 4)
#       capped at 4, and a runner inside a suite (HIMMEL_TEST_FIXTURE=1)
#       stays serial.
#  P14. A deny-list whose last line has no final newline still keeps that
#       entry's suite alone.
#  P15. A TERM that reaches a lane before its first suite signals no
#       process group id the lane inherited.
#  P16. A lane result file without its completion marker reads as no result
#       (rc 2), however much of it was written.
#  P17. A lane worker killed with SIGKILL leaves no running suite or
#       watchdog group and no per-suite temp root or attempt log.
#  P18. The bash 3.2 polling fallback (SUITE_LANE_WAIT=poll) still reaps
#       finished lanes and drains for a deny-listed suite.
#
# Each fixture suite records how many fixture suites were running when it
# started, so overlap is read from the suites themselves, not from timing.
#
# Usage: bash scripts/ci/test-run-shell-tests-parallel.sh
#
# Exit codes: 0 — all cases passed; 1 — at least one failed.
set -uo pipefail

# shellcheck source=run-shell-tests-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/run-shell-tests-fixture.sh"

mk_suite() {
  local _d="$1" _n="$2" _t="$3" _rc="${4:-0}"
  cat > "$_d/scripts/$_n" <<SHEOF
#!/usr/bin/env bash
: > "$_d/run.$_n"
_c=0; for _f in "$_d"/run.*; do [ -e "\$_f" ] && _c=\$((_c + 1)); done
for _f in "$_d"/run.*-alone.sh; do [ -e "\$_f" ] && [ "\$_f" != "$_d/run.$_n" ] && printf '%s\n' "$_n" >> "$_d/beside-alone.log"; done
printf '%s %s\n' "$_n" "\$_c" >> "$_d/peak.log"
sleep $((_t / 10)).$((_t % 10))
rm -f "$_d/run.$_n"
echo "fixture $_n done"
exit $_rc
SHEOF
  chmod +x "$_d/scripts/$_n"
}

peak_of() { sed -n "s/^$2 //p" "$1/peak.log" 2>/dev/null; }

pair_peaks() { printf '%s\n%s\n' "$(peak_of "$1" "$2")" "$(peak_of "$1" "$3")" | sort -n | paste -sd' ' -; }

overlapped() { case "$(pair_peaks "$@")" in "1 2"|"2 2") return 0 ;; esac; return 1; }

max_peak() { sort -n -k2 "$1/peak.log" 2>/dev/null | tail -n 1 | cut -d' ' -f2; }

mk_sandbox() {
  local _d
  _d=$(mktemp -d "$SUITE_LOCK_SANDBOX/rst-par.XXXXXX") || return 1
  mkdir -p "$_d/scripts" || { rm -rf "$_d"; return 1; }
  : > "$_d/peak.log"
  printf '%s' "$_d"
}

echo "== P2: a deny-listed suite runs alone =="
if sb=$(mk_sandbox); then
  mk_suite "$sb" test-a.sh 15
  mk_suite "$sb" test-b.sh 15
  mk_suite "$sb" test-c-alone.sh 10
  mk_suite "$sb" test-d.sh 15
  mk_suite "$sb" test-e.sh 15
  printf '# fixture deny-list\n*/scripts/test-c-alone.sh  fixture: must run alone\n' > "$sb/deny.txt"
  out=$(SUITE_JOBS=3 SUITE_PARALLEL_DENY="$sb/deny.txt" env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  pc=$(peak_of "$sb" test-c-alone.sh)
  if [ "$rc" -eq 0 ] && [ "$pc" = 1 ] && [ ! -s "$sb/beside-alone.log" ]; then
    pass "P2: test-c-alone.sh started with nothing else running, and the next suite only after it ended"
  else
    fail "P2: expected rc 0, running count 1 for test-c-alone.sh and no suite started beside it, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log") beside-alone.log=$(tr '\n' ' ' < "$sb/beside-alone.log" 2>/dev/null); out: $out"
  fi
  if overlapped "$sb" test-a.sh test-b.sh && overlapped "$sb" test-d.sh test-e.sh; then
    pass "P2: the suites around it still ran in parallel"
  else
    fail "P2: expected test-a.sh/test-b.sh and test-d.sh/test-e.sh to overlap; peak.log=$(tr '\n' ' ' < "$sb/peak.log")"
  fi
  rm -rf "$sb"
else
  fail "P2: mktemp failed"
fi

nested() {
  mkdir -p "$1/parent"
  printf '#!/usr/bin/env bash\nSUITE_SANDBOX=off SUITE_HOST_LOCK=%q SUITE_LOCK_DIR=%q bash %q\n' \
    "$1/child-host" "$1/child.lock" "$1/child.sh" > "$1/parent/test-parent.sh"
  env -u SUITE_TIER_MODE SUITE_JOBS=1 SUITE_HOST_LOCK="$1/parent-host" SUITE_LOCK_DIR="$1/parent.lock" bash "$RUNNER" "$1/parent" 2>&1
}

echo "== P2n: a deny-listed suite runs alone under a shared parent with its own lock =="
if sb=$(mk_sandbox); then
  mk_suite "$sb" test-a.sh 15
  mk_suite "$sb" test-b.sh 15
  mk_suite "$sb" test-c-alone.sh 10
  printf '*/scripts/test-c-alone.sh  fixture: must run alone\n' > "$sb/deny.txt"
  printf 'SUITE_JOBS=3 SUITE_PARALLEL_DENY=%q env -u SUITE_TIER_MODE bash %q %q\n' "$sb/deny.txt" "$RUNNER" "$sb/scripts" > "$sb/child.sh"
  out=$(nested "$sb"); rc=$?
  if [ "$rc" -eq 0 ] && [ "$(peak_of "$sb" test-c-alone.sh)" = 1 ] && [ ! -s "$sb/beside-alone.log" ] && overlapped "$sb" test-a.sh test-b.sh; then
    pass "P2n: the nested run keeps its own exclusion and lanes"
  else
    fail "P2n: rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  rm -rf "$sb"
else
  fail "P2n: mktemp failed"
fi

echo "== P12n: an unknown deny list runs one at a time under a shared parent with its own lock =="
if sb=$(mk_sandbox); then
  mk_suite "$sb" test-a.sh 10
  mk_suite "$sb" test-b.sh 10
  printf 'SUITE_JOBS=2 SUITE_PARALLEL_DENY=%q env -u SUITE_TIER_MODE bash %q %q\n' "$sb/no-such-deny.txt" "$RUNNER" "$sb/scripts" > "$sb/child.sh"
  out=$(nested "$sb"); rc=$?
  if [ "$rc" -eq 0 ] && [ "$(max_peak "$sb")" = 1 ]; then
    pass "P12n: the nested run serialised its suites"
  else
    fail "P12n: rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  rm -rf "$sb"
else
  fail "P12n: mktemp failed"
fi

echo "== P3: a real shard's duration profile runs four suites at once =="
P3_CI_LINES='[PASS] scripts/hooks/test-block-bare-qmd-query.sh (92s)
[PASS] scripts/hooks/test-block-destructive-commands-d.sh (63s)
[PASS] scripts/hooks/test-block-docker-privesc.sh (7s)
[PASS] scripts/hooks/test-block-graphify-egress.sh (8s)
[PASS] scripts/hooks/test-block-mcp-when-plugin-exists.sh (2s)
[PASS] scripts/hooks/test-block-write-into-main-checkout-ast.sh (4s)
[PASS] scripts/hooks/test-block-write-into-main-checkout-matrix1.sh (117s)
[PASS] scripts/hooks/test-check-cr-before-push.sh (9s)
[PASS] scripts/hooks/test-check-gh-json-fields.sh (0s)
[PASS] scripts/hooks/test-check-no-headless-gemini.sh (0s)
[PASS] scripts/hooks/test-check-pr-lane-isolation.sh (0s)
[PASS] scripts/hooks/test-check-security-reviewed.sh (4s)
[PASS] scripts/hooks/test-codex-run-hook.sh (0s)
[PASS] scripts/hooks/test-gitattributes-no-driver.sh (0s)
[PASS] scripts/hooks/test-guard-worker-context-handoff.sh (15s)'
if sb=$(mk_sandbox); then
  serial10=0
  while IFS= read -r l; do
    n=${l#\[PASS\] scripts/hooks/}; n=${n%% *}
    s=${l##*(}; s=${s%s)}
    mk_suite "$sb" "$n" "$s"
    serial10=$((serial10 + s))
  done <<< "$P3_CI_LINES"
  out=$(SUITE_JOBS=4 env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  if [ "$rc" -eq 0 ] && [ "$(max_peak "$sb")" = 4 ]; then
    pass "P3: four of the shard's suites ran at once ($((serial10 / 10))s of serial suite time)"
  else
    fail "P3: expected rc 0 and a running count of 4, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  rm -rf "$sb"
else
  fail "P3: mktemp failed"
fi

echo "== P4: no SUITE_JOBS outside CI keeps the runner serial =="
if sb=$(mk_sandbox); then
  mk_suite "$sb" test-a.sh 10
  mk_suite "$sb" test-b.sh 10
  mkdir -p "$sb/bin"
  printf '#!/usr/bin/env bash\necho 4\n' > "$sb/bin/getconf"
  chmod +x "$sb/bin/getconf"
  out=$(PATH="$sb/bin:$PATH" env -u SUITE_JOBS -u GITHUB_ACTIONS -u HIMMEL_TEST_FIXTURE -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  if [ "$rc" -eq 0 ] && [ "$(max_peak "$sb")" = 1 ]; then
    pass "P4: the default ran one suite at a time"
  else
    fail "P4: expected rc 0 and a running count of 1, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  rm -rf "$sb"
else
  fail "P4: mktemp failed"
fi

echo "== P5: a failing suite keeps its rc, [FAIL] line and log tail in a parallel run =="
if sb=$(mk_sandbox); then
  mk_suite "$sb" test-a.sh 10
  mk_suite "$sb" test-b-red.sh 10 3
  out=$(GITHUB_ACTIONS=true SUITE_JOBS=2 env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  if grepq "$out" -xF "::error title=Failed suites::$sb/scripts/test-b-red.sh (rc=3)"; then
    pass "P5: on GitHub the failed suite is named in a note on the job"
  else
    fail "P5: no 'Failed suites' note names test-b-red.sh; out: $out"
  fi
  if [ "$rc" -eq 1 ] && grepq "$out" -E '\[FAIL\] .*/test-b-red\.sh \(rc=3, [0-9]+s\)' \
     && grepq "$out" -F '    fixture test-b-red.sh done' && grepq "$out" -E '\[RETRY\] .*/test-b-red\.sh failed \(rc=3\)' \
     && [ "$(max_peak "$sb")" = 2 ]; then
    pass "P5: rc 1, [RETRY] and [FAIL] (rc=3) with the suite's own output, run in parallel"
  else
    fail "P5: expected rc 1, a retried [FAIL] rc=3 with the log tail and a running count of 2, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  rm -rf "$sb"
else
  fail "P5: mktemp failed"
fi

echo "== P6: a failure found while draining stops the deny-listed suite =="
if sb=$(mk_sandbox); then
  mk_suite "$sb" test-a-red.sh 5 3
  mk_suite "$sb" test-b.sh 20
  mk_suite "$sb" test-c-alone.sh 5
  printf '*/scripts/test-c-alone.sh  fixture: must run alone\n' > "$sb/deny.txt"
  out=$(SUITE_JOBS=2 SUITE_STOP_ON_FAIL=1 SUITE_PARALLEL_DENY="$sb/deny.txt" env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  if [ "$rc" -ne 0 ] && [ -z "$(peak_of "$sb" test-c-alone.sh)" ] \
     && printf '%s\n' "$out" | sed -n '/^STOPPED:/,$p' | grep -qF "$sb/scripts/test-c-alone.sh"; then
    pass "P6: test-c-alone.sh never started and is named under STOPPED"
  else
    fail "P6: expected a non-zero rc and test-c-alone.sh unrun under STOPPED, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  rm -rf "$sb"
else
  fail "P6: mktemp failed"
fi

echo "== P7: a budget that expires while waiting for a lane keeps the suite from starting =="
if sb=$(mk_sandbox); then
  mk_suite "$sb" test-a.sh 40
  mk_suite "$sb" test-b.sh 40
  mk_suite "$sb" test-c.sh 5
  out=$(SUITE_JOBS=2 SUITE_RUN_BUDGET=2 SUITE_ROTATE_STATE="$sb/rotate.cursor" env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  if grep -qx 'ran out of time: no suite failed; the suites named above did not run' <<< "$out"; then
    pass "P7: a budget stop with no failed suite says it ran out of time"
  else
    fail "P7: no 'ran out of time' line; out: $out"
  fi
  if grep -qE 'STILL-RUNNING|NEVER-RAN|Stopped before' <<< "$out"; then
    fail "P7: a runner that ends by itself printed the report of a stopped one; out: $out"
  else
    pass "P7: a runner that ends by itself prints no still-running report"
  fi
  if [ "$rc" -ne 0 ] && [ -z "$(peak_of "$sb" test-c.sh)" ] && [ -s "$sb/rotate.cursor" ] \
     && grep -qF "$sb/scripts/test-c.sh" <<< "$(sed -n '/run budget of 2s expired/,$p' <<< "$out")"; then
    pass "P7: test-c.sh never started and is named as unrun by the budget, and the cursor went to P7's own path"
  else
    fail "P7: expected a non-zero rc and test-c.sh unrun by the budget, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  rm -rf "$sb"
else
  fail "P7: mktemp failed"
fi

echo "== P8: a deny-listed suite runs alone when the scan root is a symlink =="
if sb=$(mk_sandbox); then
  mk_suite "$sb" test-a.sh 15
  mk_suite "$sb" test-c-alone.sh 10
  mk_suite "$sb" test-d.sh 15
  printf '*/scripts/test-c-alone.sh  fixture: must run alone\n' > "$sb/deny.txt"
  ln -s "$sb/scripts" "$sb/link"
  out=$(SUITE_JOBS=3 SUITE_PARALLEL_DENY="$sb/deny.txt" env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/link" 2>&1); rc=$?
  if [ "$rc" -eq 0 ] && [ "$(peak_of "$sb" test-c-alone.sh)" = 1 ] && [ "$(peak_of "$sb" test-d.sh)" = 1 ]; then
    pass "P8: the deny-list matched link/test-c-alone.sh through its resolved path"
  else
    fail "P8: expected rc 0 and running counts 1/1 for test-c-alone.sh/test-d.sh, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  rm -rf "$sb"
else
  fail "P8: mktemp failed"
fi

echo "== P9: a runner terminated mid-run leaves no parallel suite running =="
if sb=$(mk_sandbox); then
  printf '#!/usr/bin/env bash\necho $$ > "%s/long.pid"\nexec sleep 30\n' "$sb" > "$sb/scripts/test-long.sh"
  chmod +x "$sb/scripts/test-long.sh"
  printf '#!/usr/bin/env bash\necho $$ > "%s/b.pid"\nexec sleep 30\n' "$sb" > "$sb/scripts/test-b.sh"
  chmod +x "$sb/scripts/test-b.sh"
  mk_suite "$sb" test-a-red.sh 1 3
  mk_suite "$sb" test-z.sh 5
  GITHUB_ACTIONS=true SUITE_JOBS=2 env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" > "$sb/out" 2>&1 &
  rpid=$!
  for _w in $(seq 1 100); do [ -s "$sb/long.pid" ] && [ -s "$sb/b.pid" ] && break; sleep 0.1; done
  lpid=$(cat "$sb/long.pid" 2>/dev/null); bpid=$(cat "$sb/b.pid" 2>/dev/null)
  kill -TERM "$rpid" 2>/dev/null
  wait "$rpid" 2>/dev/null
  if grep -qE '^\[STILL-RUNNING\] .*/test-b\.sh \([0-9]+s\)$' "$sb/out" && grep -qE '^\[STILL-RUNNING\] .*/test-long\.sh \([0-9]+s\)$' "$sb/out" \
     && [ "$(grep '^\[NEVER-RAN\]' "$sb/out")" = "[NEVER-RAN] $sb/scripts/test-z.sh" ]; then
    pass "P9: a stopped runner names the suites still running with their age, and the one never started"
  else
    fail "P9: expected two [STILL-RUNNING] rows and test-z.sh as [NEVER-RAN]; out: $(cat "$sb/out")"
  fi
  if grep -qxF "::error title=Failed suites::$sb/scripts/test-a-red.sh (rc=3)" "$sb/out"; then
    pass "P9: a stopped runner names the suite that had failed before"
  else
    fail "P9: no 'Failed suites' note names test-a-red.sh; out: $(cat "$sb/out")"
  fi
  sleep 1
  if [ -n "$lpid" ] && [ -n "$bpid" ] && ! kill -0 "$lpid" 2>/dev/null && ! kill -0 "$bpid" 2>/dev/null; then
    pass "P9: the suites both lanes were running ended with the runner"
  else
    fail "P9: expected both lanes' suites (pids ${bpid:-none} ${lpid:-none}) to end with the runner; out: $(cat "$sb/out")"
    [ -z "$lpid" ] || kill "$lpid" 2>/dev/null
    [ -z "$bpid" ] || kill "$bpid" 2>/dev/null
  fi
  rm -rf "$sb"
else
  fail "P9: mktemp failed"
fi

echo "== P10: a lane that dies without a result stops the run with rc 2 =="
if sb=$(mk_sandbox); then
  cat > "$sb/scripts/test-a-kill-lane.sh" <<'SHEOF'
#!/usr/bin/env bash
gp=$(ps -o ppid= -p "$PPID" 2>/dev/null); gp=${gp//[[:space:]]/}
case "$(ps -o args= -p "$gp" 2>/dev/null)" in *run-shell-tests.sh*) kill -KILL "$gp" ;; esac
exit 0
SHEOF
  chmod +x "$sb/scripts/test-a-kill-lane.sh"
  mk_suite "$sb" test-b.sh 10
  mk_suite "$sb" test-c.sh 10
  mk_suite "$sb" test-d.sh 10
  out=$(SUITE_JOBS=2 SUITE_TIMEOUT=5 env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  if [ "$rc" -eq 2 ] && grepq "$out" -F 'a parallel suite worker ended without a result — refusing to run more suites' \
     && [ -z "$(peak_of "$sb" test-d.sh)" ]; then
    pass "P10: rc 2, the refusal named, and no later suite started"
  else
    fail "P10: expected rc 2, the without-a-result refusal and test-d.sh unrun, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  rm -rf "$sb"
else
  fail "P10: mktemp failed"
fi

echo "== P11: a live-state write in one lane fails that suite only =="
if sb=$(mk_sandbox); then
  mk_suite "$sb" test-a-clean.sh 10
  cat > "$sb/scripts/test-b-writer.sh" <<SHEOF
#!/usr/bin/env bash
: > "$sb/run.test-b-writer.sh"
_c=0; for _f in "$sb"/run.*; do [ -e "\$_f" ] && _c=\$((_c + 1)); done
printf '%s %s\n' test-b-writer.sh "\$_c" >> "$sb/peak.log"
printf -- '- 22:03 PARTIAL ACME-374: next slice not dispatched\n' >> "\$HIMMEL_CONSOLE_DOC"
sleep 2.5
rm -f "$sb/run.test-b-writer.sh"
exit 0
SHEOF
  chmod +x "$sb/scripts/test-b-writer.sh"
  out=$(SUITE_JOBS=2 SUITE_LIVE_HARD='*/test-b-writer.sh' env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  if [ "$rc" -eq 1 ] && overlapped "$sb" test-a-clean.sh test-b-writer.sh \
     && grepq "$out" -E '^\[LIVE-STATE\] .*/test-b-writer\.sh — .*HIMMEL_CONSOLE_DOC' \
     && grepq "$out" -E '^\[FAIL\] .*/test-b-writer\.sh ' \
     && grepq "$out" -F '[PASS] '"$sb"'/scripts/test-a-clean.sh (' \
     && ! grepq "$out" -E '^\[LIVE-STATE\] .*/test-a-clean\.sh'; then
    pass "P11: test-b-writer.sh failed with [LIVE-STATE] while test-a-clean.sh ran beside it and passed"
  else
    fail "P11: expected rc 1, an overlap, [LIVE-STATE] and [FAIL] for test-b-writer.sh only, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  rm -rf "$sb"
else
  fail "P11: mktemp failed"
fi

echo "== P12: an unreadable deny-list runs one suite at a time =="
if sb=$(mk_sandbox); then
  mk_suite "$sb" test-a.sh 10
  mk_suite "$sb" test-b.sh 10
  out=$(SUITE_JOBS=2 SUITE_PARALLEL_DENY="$sb/no-such-deny.txt" env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  if [ "$rc" -eq 0 ] && [ "$(max_peak "$sb")" = 1 ] \
     && grepq "$out" -F "WARN: parallel deny-list $sb/no-such-deny.txt is unreadable — running suites one at a time"; then
    pass "P12: the WARN named the list and the suites ran one at a time"
  else
    fail "P12: expected rc 0, the unreadable WARN and a running count of 1, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  rm -rf "$sb"
else
  fail "P12: mktemp failed"
fi

echo "== P13: the default lane count on GitHub Actions =="
p13_run() {
  mkdir -p "$sb/bin"
  printf '#!/usr/bin/env bash\necho %s\n' "$1" > "$sb/bin/getconf"
  chmod +x "$sb/bin/getconf"
  : > "$sb/peak.log"
  if [ "$2" = - ]; then
    out=$(PATH="$sb/bin:$PATH" GITHUB_ACTIONS=true env -u SUITE_JOBS -u HIMMEL_TEST_FIXTURE -u GITHUB_STEP_SUMMARY -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  else
    out=$(PATH="$sb/bin:$PATH" GITHUB_ACTIONS=true HIMMEL_TEST_FIXTURE="$2" env -u SUITE_JOBS -u GITHUB_STEP_SUMMARY -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  fi
}
if sb=$(mk_sandbox); then
  for _n in a b c d e; do mk_suite "$sb" "test-$_n.sh" 15; done
  p13_run 4 -
  if [ "$rc" -eq 0 ] && [ "$(max_peak "$sb")" = 4 ] && grepq "$out" -F 'parallel: up to 4 suites at once'; then
    pass "P13: 4 CPUs ran 4 suites at once"
  else
    fail "P13: 4 CPUs: expected rc 0, 4 lanes and a running count of 4, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  p13_run 2 -
  if [ "$rc" -eq 0 ] && [ "$(max_peak "$sb")" = 2 ] && grepq "$out" -F 'parallel: up to 2 suites at once'; then
    pass "P13: 2 CPUs ran 2 suites at once"
  else
    fail "P13: 2 CPUs: expected rc 0, 2 lanes and a running count of 2, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  p13_run 16 -
  if [ "$rc" -eq 0 ] && [ "$(max_peak "$sb")" = 4 ] && grepq "$out" -F 'parallel: up to 4 suites at once'; then
    pass "P13: 16 CPUs are capped at 4 lanes"
  else
    fail "P13: 16 CPUs: expected rc 0, 4 lanes and a running count of 4, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  p13_run 16 1
  if [ "$rc" -eq 0 ] && [ "$(max_peak "$sb")" = 1 ] && ! grepq "$out" -F 'parallel: up to'; then
    pass "P13: HIMMEL_TEST_FIXTURE=1 keeps a runner inside a suite serial"
  else
    fail "P13: HIMMEL_TEST_FIXTURE=1: expected rc 0, no parallel line and a running count of 1, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log"); out: $out"
  fi
  rm -rf "$sb"
else
  fail "P13: mktemp failed"
fi

echo "== P14: a deny-list whose last line has no final newline still keeps its suite alone =="
if sb=$(mk_sandbox); then
  printf '%s\n%s' "$(cat "$RST_FIXTURE_DIR/parallel-deny.txt")" '*/scripts/test-p14-last-entry.sh' > "$sb/deny.txt"
  last=$(tail -n 1 "$sb/deny.txt"); glob=${last%%[[:space:]]*}; rel=${glob#\*/}
  case "$glob" in
    \*/scripts/*)
      mkdir -p "$sb/$(dirname "$rel")"
      sed "s|@SB@|$sb|g" <<'SHEOF' > "$sb/$rel"
#!/usr/bin/env bash
: > "@SB@/run.last-entry-alone.sh"
_c=0; for _f in "@SB@"/run.*; do [ -e "$_f" ] && _c=$((_c + 1)); done
printf '%s %s\n' last-entry-alone.sh "$_c" >> "@SB@/peak.log"
sleep 1.5
rm -f "@SB@/run.last-entry-alone.sh"
exit 0
SHEOF
      chmod +x "$sb/$rel"
      mk_suite "$sb" test-a.sh 15
      mk_suite "$sb" test-b.sh 15
      mk_suite "$sb" test-c.sh 15
      out=$(SUITE_JOBS=3 SUITE_PARALLEL_DENY="$sb/deny.txt" env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
      if [ "$rc" -eq 0 ] && [ "$(peak_of "$sb" last-entry-alone.sh)" = 1 ] && [ ! -s "$sb/beside-alone.log" ]; then
        pass "P14: the suite on the list's unterminated last line ($glob) ran with nothing beside it"
      else
        fail "P14: expected rc 0 and nothing started beside $glob, got rc=$rc peak.log=$(tr '\n' ' ' < "$sb/peak.log") beside-alone.log=$(tr '\n' ' ' < "$sb/beside-alone.log" 2>/dev/null); out: $out"
      fi ;;
    *) fail "P14: the deny-list's last line is not a */scripts/ entry ('$last'); point this row at an entry it can run" ;;
  esac
  rm -rf "$sb"
else
  fail "P14: mktemp failed"
fi

echo "== P15: a TERM before a lane's first suite signals no inherited group id =="
if sb=$(mk_sandbox); then
  mk_suite "$sb" test-a.sh 10
  mk_suite "$sb" test-b.sh 10
  set -m; sleep 60 & sentinel=$!; set +m
  mkdir -p "$sb/bin"
  cat > "$sb/bin/mktemp" <<'SHEOF'
#!/usr/bin/env bash
args=("$@")
case "${args[0]:-} ${args[1]:-}" in "-d "*/stmp.*) is_dir=1 ;; *) is_dir=0 ;; esac
# Only the lane's own per-suite temp root call, the stmp.* dir it makes inside its lane directory.
if [ ! -e "$P15_FIRED" ] && [ "$is_dir" -eq 1 ]; then
  p=$PPID; chain=""
  while [ -n "$p" ] && [ "$p" -gt 1 ]; do
    case "$(ps -o args= -p "$p" 2>/dev/null)" in
      *run-shell-tests.sh*) chain="$chain $p" ;;
      *) break ;;
    esac
    p=$(ps -o ppid= -p "$p" 2>/dev/null); p=${p//[[:space:]]/}
  done
  # chain: the runner's processes, nearest first; the last is the main shell, the one before it a lane.
  set -- $chain
  if [ "$#" -ge 2 ]; then
    : > "$P15_FIRED"
    eval "lane=\${$(($# - 1))}"
    kill -TERM "$lane"
  fi
fi
PATH=${PATH#"$P15_STUB_DIR":}
exec mktemp "${args[@]}"
SHEOF
  chmod +x "$sb/bin/mktemp"
  out=$(P15_FIRED="$sb/fired" P15_STUB_DIR="$sb/bin" PATH="$sb/bin:$PATH" suite_pid="$sentinel" watch_pid="$sentinel" SUITE_JOBS=2 env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  if [ -e "$sb/fired" ] && [ "$rc" -eq 2 ] && kill -0 "$sentinel" 2>/dev/null; then
    pass "P15: the TERMed lane left the group id it inherited alone"
  else
    fail "P15: expected the lane TERMed (fired=$([ -e "$sb/fired" ] && echo yes || echo no)), rc 2 and the inherited group (pid $sentinel) still running, got rc=$rc alive=$(kill -0 "$sentinel" 2>/dev/null && echo yes || echo no); out: $out"
  fi
  kill "$sentinel" 2>/dev/null
  rm -rf "$sb"
else
  fail "P15: mktemp failed"
fi

echo "== P16: a lane result file without its completion marker reads as no result =="
if sb=$(mk_sandbox); then
  cat > "$sb/reap-harness.sh" <<'SHEOF'
#!/usr/bin/env bash
lane_out=() lane_pid=()
suite=s relpath=r suite_key=k mf_rel=m
_suite_account() { echo ACCOUNTED; }
_lanes_stop() { echo STOPPED; }
eval "$(sed -n '/^_lane_recover_live() {/,/^}/p;/^_lane_reap() {/,/^}/p' "$1")"
d=$(mktemp -d "$2/lane.XXXXXX")
printf 'rc=0\ncapped=0\n' > "$d/res"
: > "$d/out"; : > "$d/err"
lane_out[0]=$d
sleep 0 & lane_pid[0]=$!
_lane_reap 0
echo "REAPED-AS-RESULT"
SHEOF
  out=$(bash "$sb/reap-harness.sh" "$RUNNER" "$sb" 2>&1); rc=$?
  if [ "$rc" -eq 2 ] && grepq "$out" -F 'a parallel suite worker ended without a result — refusing to run more suites' \
     && grepq "$out" -F STOPPED && ! grepq "$out" -F ACCOUNTED && ! grepq "$out" -F 'command not found'; then
    pass "P16: a partial result file stopped the run with rc 2 and was not accounted"
  else
    fail "P16: expected rc 2, the without-a-result refusal, STOPPED and no ACCOUNTED for a result file with no completion marker, got rc=$rc; out: $out"
  fi
  rm -rf "$sb"
else
  fail "P16: mktemp failed"
fi

echo "== P16b: lane recovery stops at a tombstone or an unreadable newer record, never falling back to a stale one =="
if sb=$(mk_sandbox); then
  cat > "$sb/recover-harness.sh" <<'SHEOF'
#!/usr/bin/env bash
_lane_worker_stop() { echo "STOP:$suite_pid"; }
eval "$(sed -n '/^_lane_recover_live() {/,/^}/p' "$1")"
base="$2"
mk() { d="$base/$1"; mkdir -p "$d"; }
mk pos; printf 'suite_pid=111\n_live_complete=1\n' > "$d/live.1.1"
echo "POS $(_lane_recover_live "$2/pos")"
echo "POSENV $(QUOTING_STYLE=c CLICOLOR_FORCE=1 LS_COLORS='di=01;31:fi=01;32' _lane_recover_live "$2/pos")"
mk tomb; printf 'suite_pid=222\n_live_complete=1\n' > "$d/live.1.1"; : > "$d/live.1.3"
echo "TOMB $(_lane_recover_live "$2/tomb")"
mk unread; printf 'suite_pid=333\n_live_complete=1\n' > "$d/live.1.1"; printf 'suite_pid=444\n_live_complete=1\n' > "$d/live.1.2"; chmod 000 "$d/live.1.2"
echo "UNREAD $(_lane_recover_live "$2/unread")"
chmod 644 "$d/live.1.2"
mk nodir
echo "MISSING $(_lane_recover_live "$2/nodir-absent")"
SHEOF
  out=$(bash "$sb/recover-harness.sh" "$RUNNER" "$sb" 2>&1)
  if [ "$(id -u)" -eq 0 ]; then
    pass "P16b: skipped as root (chmod 000 stays readable)"
  elif grepq "$out" -x 'POS STOP:111' && grepq "$out" -x 'POSENV STOP:111' && grepq "$out" -x 'TOMB ' && grepq "$out" -x 'UNREAD ' && grepq "$out" -x 'MISSING ' \
     && ! grepq "$out" -F 'command not found'; then
    pass "P16b: recovery sources only the newest readable complete record, and stops at a tombstone or unreadable record"
  else
    fail "P16b: unexpected recovery output: $out"
  fi
  rm -rf "$sb"
else
  fail "P16b: mktemp failed"
fi

echo "== P17: a SIGKILLed lane worker leaves no suite, watchdog or temp path behind =="
if sb=$(mk_sandbox); then
  mkdir -p "$sb/tmp"
  # shellcheck disable=SC1090  # the lib path is computed from this file
  . "$(cd "$(dirname "$0")" && pwd)/../lib/himmel-tmp.sh"
  p17_disk=$(himmel_tmp_mkdir p17disk) || { fail "P17: no disk-backed temp root"; p17_disk=""; }
  sed "s|@SB@|$sb|g" <<'SHEOF' > "$sb/scripts/test-a-orphan.sh"
#!/usr/bin/env bash
printf '%s\n' "$TMPDIR" > "@SB@/suite-tmp.path"
sleep 4301 &
printf '%s\n' "$!" > "@SB@/orphan.pid"
sleep 1
gp=$(ps -o ppid= -p "$PPID" 2>/dev/null); gp=${gp//[[:space:]]/}
case "$(ps -o args= -p "$gp" 2>/dev/null)" in *run-shell-tests.sh*) kill -KILL "$gp" ;; esac
exit 0
SHEOF
  chmod +x "$sb/scripts/test-a-orphan.sh"
  cap=$((40000 + RANDOM % 20000))
  out=$(TMPDIR="$sb/tmp" HIMMEL_TMP_ROOT="$p17_disk" SUITE_JOBS=2 SUITE_TIMEOUT=$cap env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  sleep 1
  orphan=$(cat "$sb/orphan.pid" 2>/dev/null); stmp=$(cat "$sb/suite-tmp.path" 2>/dev/null)
  leaks=""
  [ -n "$orphan" ] && ! kill -0 "$orphan" 2>/dev/null || leaks="$leaks suite-group-child(${orphan:-none})"
  ! pgrep -f "sleep $cap\$" >/dev/null 2>&1 || leaks="$leaks watchdog-sleep"
  [ -n "$stmp" ] && [ ! -e "$stmp" ] || leaks="$leaks suite-tmp(${stmp:-none})"
  for _f in "$sb"/tmp/tmp.*; do [ ! -e "$_f" ] || leaks="$leaks attempt-log(${_f##*/})"; done
  if [ -n "$p17_disk" ]; then
    for _f in "$p17_disk"/*; do [ ! -e "$_f" ] || leaks="$leaks disk-tmp(${_f##*/})"; done
  else
    leaks="$leaks disk-root-missing"
  fi
  if [ "$rc" -eq 2 ] && [ -z "$leaks" ]; then
    pass "P17: rc 2 and the dead lane's suite group, watchdog group, temp root, lane directory and attempt log are gone"
  else
    fail "P17: expected rc 2 and nothing left behind, got rc=$rc leaks:${leaks:- none}; out: $out"
  fi
  [ -z "$orphan" ] || kill "$orphan" 2>/dev/null
  pkill -f "sleep $cap\$" 2>/dev/null
  rm -rf "$sb" "${stmp:-/nonexistent}" "${p17_disk:-/nonexistent}"
else
  fail "P17: mktemp failed"
fi

echo "== P23: a lane defers TERM from before the suite launch until its live record is published =="
p23_body=$(sed -n '/^_suite_attempts() {/,/^}/p' "$RUNNER")
p23_ln() { grep -nF -- "$1" <<<"$p23_body" | sed -n "${2:-1}p" | cut -d: -f1; }
p23_defer=$(p23_ln "trap '_lane_term_pending=1' TERM")
p23_suite=$(p23_ln 'suite_pid=$!')
p23_watch=$(p23_ln 'watch_pid=$!')
p23_publish=$(p23_ln "> \"\$_lane_live.\$_attempt.1\"")
p23_restore=$(p23_ln "trap '_lane_worker_stop; exit 143' TERM")
p23_honor=$(p23_ln "\"\$_lane_term_pending\" -ne 0")
p23_wait=$(p23_ln "wait \"\$suite_pid\"")
p23_prev=0; p23_ok=1
for _n in "$p23_defer" "$p23_suite" "$p23_watch" "$p23_publish" "$p23_restore" "$p23_honor" "$p23_wait"; do
  if [ -n "$_n" ] && [ "$_n" -gt "$p23_prev" ]; then p23_prev=$_n; else p23_ok=0; fi
done
if [ "$p23_ok" -eq 1 ]; then
  pass "P23: TERM is deferred before the suite launch and honored only after both pids are set and the record is published"
else
  fail "P23: expected defer < suite_pid < watch_pid < publish < restore < honor < wait, got ${p23_defer:-?} ${p23_suite:-?} ${p23_watch:-?} ${p23_publish:-?} ${p23_restore:-?} ${p23_honor:-?} ${p23_wait:-?}"
fi

echo "== P18: the bash 3.2 polling fallback still reaps and drains =="
if sb=$(mk_sandbox); then
  mk_suite "$sb" test-a.sh 15
  mk_suite "$sb" test-b.sh 15
  mk_suite "$sb" test-c-alone.sh 10
  mk_suite "$sb" test-d.sh 15
  mk_suite "$sb" test-e.sh 15
  printf '*/scripts/test-c-alone.sh  fixture: must run alone\n' > "$sb/deny.txt"
  mkdir -p "$sb/bin"
  sed -e "s|@SB@|$sb|g" -e "s|@REAL@|$(command -v sleep)|g" <<'SHEOF' > "$sb/bin/sleep"
#!/usr/bin/env bash
[ "$1" != 0.2 ] || echo poll >> "@SB@/poll.log"
exec @REAL@ "$@"
SHEOF
  chmod +x "$sb/bin/sleep"
  out=$(PATH="$sb/bin:$PATH" SUITE_JOBS=3 SUITE_LANE_WAIT=poll SUITE_PARALLEL_DENY="$sb/deny.txt" env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" 2>&1); rc=$?
  if [ "$rc" -eq 0 ] && [ -s "$sb/poll.log" ] && [ "$(peak_of "$sb" test-c-alone.sh)" = 1 ] && [ ! -s "$sb/beside-alone.log" ] \
     && [ "$(wc -l < "$sb/peak.log" | tr -d ' ')" = 5 ] && [ "$(max_peak "$sb")" -ge 2 ]; then
    pass "P18: the lanes were polled, all five suites ran, two or more at once, and test-c-alone.sh ran alone"
  else
    fail "P18: expected rc 0, a polling sleep, five suites, an overlap and test-c-alone.sh alone, got rc=$rc poll.log=$(wc -l < "$sb/poll.log" 2>/dev/null | tr -d ' ') peak.log=$(tr '\n' ' ' < "$sb/peak.log") beside-alone.log=$(tr '\n' ' ' < "$sb/beside-alone.log" 2>/dev/null); out: $out"
  fi
  rm -rf "$sb"
else
  fail "P18: mktemp failed"
fi

echo "== P24: a finished suite is reported while an earlier lane still runs =="
for p24_wait in auto poll; do
  if sb=$(mk_sandbox); then
    cat > "$sb/scripts/test-a.sh" <<SHEOF
#!/usr/bin/env bash
for _ in {1..100}; do grep -q "PASS.*/test-b.sh" "$sb/out" && exit 0; sleep 0.1; done
exit 1
SHEOF
    mk_suite "$sb" test-b.sh 5
    SUITE_JOBS=2 SUITE_LANE_WAIT="$p24_wait" env -u SUITE_TIER_MODE bash "$RUNNER" "$sb/scripts" > "$sb/out" 2>&1; rc=$?
    if [ "$rc" -eq 0 ]; then pass "P24: the later lane's line came first ($p24_wait)"; else fail "P24: ($p24_wait) rc=$rc; out: $(cat "$sb/out")"; fi
    rm -rf "$sb"
  else
    fail "P24: mktemp failed"
  fi
done

echo "== P19: run-alone suites run first in a bin-packed shard and the shard's suite set is unchanged =="
if sb=$(mk_sandbox); then
  for _n in a b d f; do mk_suite "$sb" "test-$_n.sh" 3; done
  mk_suite "$sb" test-c-alone.sh 1
  mk_suite "$sb" test-e-alone.sh 1
  mk_suite "$sb" test-g-alone.sh 1
  : > "$sb/dur.tsv"
  for _r in a:90 c-alone:80 b:70 e-alone:60 d:50 g-alone:40 f:30; do printf '%s/scripts/test-%s.sh\t%s\n' "$sb" "${_r%%:*}" "${_r##*:}" >> "$sb/dur.tsv"; done
  printf '*/scripts/test-c-alone.sh  fixture\n*/scripts/test-e-alone.sh  fixture\n*/scripts/test-g-alone.sh  fixture\n' > "$sb/deny.txt"
  started_in_order() { cut -d' ' -f1 "$1/peak.log"; }
  for _shard in 1 2; do
    : > "$sb/peak.log"
    env -u SUITE_TIER_MODE SUITE_JOBS=1 SUITE_PARALLEL_DENY="$sb/deny.txt" SUITE_DURATIONS="$sb/dur.tsv" bash "$RUNNER" --shard "$_shard/2" "$sb/scripts" > /dev/null 2>&1
    serial_set=$(started_in_order "$sb" | sort | paste -sd' ' -)
    : > "$sb/peak.log"
    out=$(env -u SUITE_TIER_MODE SUITE_JOBS=3 SUITE_PARALLEL_DENY="$sb/deny.txt" SUITE_DURATIONS="$sb/dur.tsv" bash "$RUNNER" --shard "$_shard/2" "$sb/scripts" 2>&1); rc=$?
    par_set=$(started_in_order "$sb" | sort | paste -sd' ' -)
    order=$(started_in_order "$sb" | paste -sd' ' -)
    last_alone=$(started_in_order "$sb" | awk '/-alone\.sh$/ { i = NR } END { print i + 0 }')
    first_par=$(started_in_order "$sb" | awk '!/-alone\.sh$/ { print NR; exit }')
    n_alone=$(started_in_order "$sb" | awk '/-alone\.sh$/ { n++ } END { print n + 0 }')
    if [ "$rc" -eq 0 ] && [ -n "$serial_set" ] && [ "$serial_set" = "$par_set" ] \
       && [ "$last_alone" -lt "${first_par:-0}" ]; then
      pass "P19: shard $_shard/2 ran the same suites as a serial run ($par_set), run-alone ones first ($order)"
    else
      fail "P19: shard $_shard/2 rc=$rc serial=[$serial_set] parallel=[$par_set] order=[$order]; out: $out"
    fi
    if [ "$n_alone" -ge 1 ] && [ "$first_par" != "" ]; then
      pass "P19: shard $_shard/2 holds run-alone and parallel suites, so its order check is not vacuous"
    else
      fail "P19: shard $_shard/2 needs both kinds of suite for the order check; order=[$order]"
    fi
  done
  rm -rf "$sb"
else
  fail "P19: mktemp failed"
fi

echo "== P20: a bin-packed shard starts each group longest-first by the duration ledger =="
if sb=$(mk_sandbox); then
  for _n in a b d f h j k l; do mk_suite "$sb" "test-$_n.sh" 3; done
  for _n in c e g i; do mk_suite "$sb" "test-$_n-alone.sh" 1; done
  : > "$sb/dur.tsv"
  for _r in k:110 l:105 f:95 g-alone:85 j:80 i-alone:75 c-alone:65 h:60 e-alone:50 a:40 d:35 b:15; do printf '%s/scripts/test-%s.sh\t%s\n' "$sb" "${_r%%:*}" "${_r##*:}" >> "$sb/dur.tsv"; done
  printf '*/scripts/test-*-alone.sh  fixture\n' > "$sb/deny.txt"
  started_in_order() { cut -d' ' -f1 "$1/peak.log"; }
  ledger_order=$(awk -F'\t' '{ n = $1; sub(/.*\//, "", n); print n, $2 }' "$sb/dur.tsv" | sort -k2,2nr -k1,1 | cut -d' ' -f1)
  for _shard in 1 2; do
    : > "$sb/peak.log"
    env -u SUITE_TIER_MODE SUITE_JOBS=1 SUITE_PARALLEL_DENY="$sb/deny.txt" SUITE_DURATIONS="$sb/dur.tsv" bash "$RUNNER" --shard "$_shard/2" "$sb/scripts" > /dev/null 2>&1
    serial_set=$(started_in_order "$sb" | sort | paste -sd' ' -)
    : > "$sb/peak.log"
    out=$(env -u SUITE_TIER_MODE SUITE_JOBS=3 SUITE_PARALLEL_DENY="$sb/deny.txt" SUITE_DURATIONS="$sb/dur.tsv" bash "$RUNNER" --shard "$_shard/2" "$sb/scripts" 2>&1); rc=$?
    par_set=$(started_in_order "$sb" | sort | paste -sd' ' -)
    want_alone="" want_par="" n_alone=0 n_par=0
    for _n in $ledger_order; do
      case " $par_set " in *" $_n "*) ;; *) continue ;; esac
      case "$_n" in
        *-alone.sh) want_alone="$want_alone $_n"; n_alone=$((n_alone + 1)) ;;
        *)          want_par="$want_par $_n"; n_par=$((n_par + 1)) ;;
      esac
    done
    want_alone=$(printf '%s' "$want_alone" | xargs)
    want_par=$(printf '%s' "$want_par" | xargs)
    order=$(started_in_order "$sb" | paste -sd' ' -)
    got_alone=$(printf '%s\n' "$order" | tr ' ' '\n' | grep -e '-alone\.sh$' | paste -sd' ' - || true)
    got_par=$(printf '%s\n' "$order" | tr ' ' '\n' | grep -v -e '-alone\.sh$' | paste -sd' ' - || true)
    alone_first=1 seen_par=0
    for _n in $order; do
      case "$_n" in *-alone.sh) [ "$seen_par" -eq 0 ] || alone_first=0 ;; *) seen_par=1 ;; esac
    done
    within_bound() {
      local _pos="$1" _i=0 _n _x _p
      for _n in $want_par; do
        _p=0
        for _x in $_pos; do [ "$_x" = "$_n" ] && break; _p=$((_p + 1)); done
        [ "$_p" -lt $((_i + 3)) ] || return 1
        _i=$((_i + 1))
      done
    }
    if [ "$rc" -eq 0 ] && [ -n "$serial_set" ] && [ "$serial_set" = "$par_set" ] && [ "$alone_first" -eq 1 ] \
       && [ "$got_alone" = "$want_alone" ] && within_bound "$got_par"; then
      pass "P20: shard $_shard/2 ran the same suites as a serial run, run-alone first in ledger order, parallel suites within the longest-first bound ($order)"
    else
      fail "P20: shard $_shard/2 rc=$rc serial=[$serial_set] parallel=[$par_set] order=[$order] want_alone=[$want_alone] want_par=[$want_par]; out: $out"
    fi
    path_par=$(printf '%s\n' "$par_set" | tr ' ' '\n' | grep -v -e '-alone\.sh$' | paste -sd' ' -)
    if [ "$n_alone" -ge 2 ] && [ "$n_par" -ge 4 ] && ! within_bound "$path_par"; then
      pass "P20: shard $_shard/2 holds $n_alone run-alone and $n_par parallel suites whose path order breaks the longest-first bound"
    else
      fail "P20: shard $_shard/2 needs two run-alone and four parallel suites whose path order breaks the bound; want_par=[$want_par] path=[$path_par]"
    fi
  done
  rm -rf "$sb"
else
  fail "P20: mktemp failed"
fi

echo "== P21: every lane and sentinel root is a run dir under the disk temp root, never /tmp =="
p21_hits=$(grep -nE 'mktemp[^|]*"/tmp/' "$(cd "$(dirname "$0")" && pwd)/run-shell-tests.sh"); p21_rc=$?
if [ "$p21_rc" -eq 1 ] && [ -z "$p21_hits" ]; then pass "P21: run-shell-tests.sh makes no temp root under literal /tmp"; else fail "P21: literal /tmp roots remain: $p21_hits"; fi

echo "== P22: two runs with different TMPDIRs share one machine-wide suite lock =="
p22_lib="$(cd "$(dirname "$0")" && pwd)/../lib/himmel-tmp.sh"
# shellcheck disable=SC2016  # the child shell expands $1
p22_a="$(env -u HIMMEL_TMP_ROOT TMPDIR=/nonexistent-a bash -c '. "$1" && himmel_suite_lock_dir scripts' _ "$p22_lib" 2>/dev/null)"
# shellcheck disable=SC2016  # the child shell expands $1
p22_b="$(env -u HIMMEL_TMP_ROOT TMPDIR=/nonexistent-b HIMMEL_TMP_ROOT=/nonexistent-c bash -c '. "$1" && himmel_suite_lock_dir scripts' _ "$p22_lib" 2>/dev/null)"
if [ -n "$p22_a" ] && [ "$p22_a" = "$p22_b" ]; then pass "P22: the default lock is the same for two TMPDIRs and HIMMEL_TMP_ROOTs ($p22_a)"; else fail "P22: lock dirs differ: [$p22_a] vs [$p22_b]"; fi
case "$p22_a" in /nonexistent-*|/tmp/*) fail "P22: the default lock [$p22_a] follows TMPDIR or sits in /tmp" ;; *) pass "P22: the default lock follows neither TMPDIR nor HIMMEL_TMP_ROOT" ;; esac
# shellcheck disable=SC2016  # a literal $_scan_key is the text searched for
if grep -q 'himmel_suite_lock_dir "\$_scan_key"' "$(cd "$(dirname "$0")" && pwd)/run-shell-tests.sh"; then pass "P22: the runner takes its default lock from himmel_suite_lock_dir"; else fail "P22: the runner does not use himmel_suite_lock_dir"; fi

rst_tally
