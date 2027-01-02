#!/usr/bin/env bash
# selector: tree-scan
# scripts/ci/test-run-shell-tests-cap-alert.sh -- a suite that only
# hits its time cap (after the one retry) is a CAP-ALERT and exits 0.
# Platform guard: bash-only, like every suite in this family; Linux/macOS.
# shellcheck disable=SC2016 # fixtures are literal shell text
set -uo pipefail

# shellcheck source=run-shell-tests-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/run-shell-tests-fixture.sh"

sb=$(mktemp -d "${TMPDIR:-/tmp}/rst-capalert.XXXXXX") || { fail "CA: mktemp failed"; rst_tally; exit 1; }
: "${sb:?}"
mkdir -p "$sb/scripts" "$sb/logs"
trap 'rm -rf "$sb" "$SUITE_LOCK_SANDBOX"' EXIT

mk() {
  mkdir -p "$sb/$1"
  printf '#!/usr/bin/env bash\nCA_DIR="%s"\necho run >> "$CA_DIR/%s.runs"\n%s\n' "$sb" "$1" "$2" > "$sb/$1/test-$1.sh"
  chmod +x "$sb/$1/test-$1.sh"
}
runs() { wc -l < "$sb/$1.runs" 2>/dev/null | tr -d ' '; }
run() {
  local d="$1"; shift
  out=$(env FAIL_LOG_DIR="$sb/logs/$d" SUITE_FLAKE_LEDGER="$sb/flake.jsonl" SUITE_TIMEOUT=2 SUITE_TIER_MODE=all "$@" bash "$RUNNER" "$sb/$d" 2>&1)
  rc=$?
}

mk capok 'sleep 30'
run capok
if [ "$rc" -eq 0 ] && [ "$(runs capok)" = 2 ] && grepq "$out" -E '^CAP-ALERT [^ ]*test-capok\.sh \(ran [0-9]+s, cap 2s' \
    && grepq "$out" -F ' CAP-ALERT: 1' && ! grepq "$out" -F '[FAIL]' && ! grepq "$out" -F 'TIMED OUT'; then
  pass "CA1: a suite that hit its cap on both attempts and printed no FAIL row is a CAP-ALERT, rc 0, run twice"
else
  fail "CA1: rc=$rc runs=$(runs capok) (want rc 0, 2 runs, a CAP-ALERT line and summary count, no FAIL, no TIMED OUT) out: $out"
fi
if grepq "$(cat "$sb/logs/capok/cap-alerts.txt" 2>/dev/null)" -E '^CAP-ALERT [^ ]*test-capok\.sh'; then
  pass "CA1b: the alert is written to FAIL_LOG_DIR/cap-alerts.txt"
else
  fail "CA1b: no CAP-ALERT line in $sb/logs/capok/cap-alerts.txt"
fi

mk capokfail 'echo "ok - a passing row"; echo "FAIL - a real row (want '"'"'a'"'"' got '"'"'b'"'"')"; sleep 30'
run capokfail
if [ "$rc" -eq 1 ] && grepq "$out" -F '[CAP EXCEEDED]' && ! grepq "$out" -F 'assertions passing' && ! grepq "$out" -E '^CAP-ALERT'; then
  pass "CA2b: a cap hit with an ok row and a FAIL - row is not reported as assertions passing, rc 1"
else
  fail "CA2b: rc=$rc (want rc 1, CAP EXCEEDED without 'assertions passing', no CAP-ALERT) out: $out"
fi

mk row124 'echo "FAIL: (8349) a series whose tickets changed wakes (rc 0) (want '"'"'0'"'"' got '"'"'124'"'"')"; exit 1'
run row124
if [ "$rc" -eq 0 ] && [ "$(runs row124)" = 2 ] && grepq "$out" -E '^CAP-ALERT [^ ]*test-row124\.sh'; then
  pass "CA4: a row that wanted a wake and got rc 124 on both attempts is a CAP-ALERT, rc 0"
else
  fail "CA4: rc=$rc runs=$(runs row124) (want rc 0, 2 runs, a CAP-ALERT line) out: $out"
fi

mk spent '[ "$(wc -l < "$CA_DIR/spent.runs")" -ge 2 ] || { echo "FAIL: (8349) a series whose tickets changed wakes (rc 0) (want '"'"'0'"'"' got '"'"'124'"'"')"; exit 1; }
while [ "$SECONDS" -lt 40 ]; do echo row; sleep 0.3; done'
for jobs in 1 2; do
  rm -f "$sb/spent.runs"
  run spent SUITE_JOBS="$jobs" SUITE_RUN_BUDGET=9 HOME_CANARY_TIMEOUT=60
  if [ "$rc" -eq 1 ] && [ "$(runs spent)" = 2 ] && grepq "$out" -F 'the run has no time left' && grepq "$out" -F 'TIMED OUT: 1' && ! grepq "$out" -E '^CAP-ALERT'; then
    pass "CA4b: a rerun that the run budget cut off is no CAP-ALERT, rc 1 (jobs=$jobs)"
  else
    fail "CA4b: jobs=$jobs rc=$rc runs=$(runs spent) (want rc 1, 2 runs, TIMED OUT: 1, no CAP-ALERT) out: $out"
  fi
done

mk latefail '[ "$(wc -l < "$CA_DIR/latefail.runs")" -lt 2 ] || sleep 30
while [ "$SECONDS" -lt 5 ]; do echo row; sleep 0.3; done
echo "FAIL: (8349) a series whose tickets changed wakes (rc 0) (want '"'"'0'"'"' got '"'"'124'"'"')"; exit 1'
run latefail SUITE_RUN_BUDGET=7 HOME_CANARY_TIMEOUT=
if [ "$rc" -eq 1 ] && [ "$(runs latefail)" = 1 ] && grepq "$out" -F '[NO-RETRY]' && ! grepq "$out" -E '^CAP-ALERT'; then
  pass "CA4c: a suite that failed past its cap is not run again when a rerun cannot fit, rc 1"
else
  fail "CA4c: rc=$rc runs=$(runs latefail) (want rc 1, 1 run, [NO-RETRY], no CAP-ALERT) out: $out"
fi

mk guard124 'echo "FAIL: (8349) the same series pool does not wake again (rc 124) (want '"'"'124'"'"' got '"'"'0'"'"')"; exit 1'
run guard124
if [ "$rc" -eq 1 ] && ! grepq "$out" -E '^CAP-ALERT'; then
  pass "CA5: a hang-guard row (want 124) that failed stays a FAIL, rc 1"
else
  fail "CA5: rc=$rc (want rc 1, no CAP-ALERT) out: $out"
fi

mk firstfail '[ "$(wc -l < "$CA_DIR/firstfail.runs")" -ge 2 ] || { echo "FAIL: a real row (want '"'"'a'"'"' got '"'"'b'"'"')"; exit 1; }
sleep 30'
run firstfail
if [ "$rc" -eq 1 ] && ! grepq "$out" -E '^CAP-ALERT'; then
  pass "CA6: a real FAIL on the first attempt then a cap hit on the retry stays rc 1"
else
  fail "CA6: rc=$rc (want rc 1, no CAP-ALERT) out: $out"
fi

mkdir -p "$sb/noretry"
printf '#!/usr/bin/env bash\n# no-retry\necho run >> "%s/noretry.runs"\nsleep 30\n' "$sb" > "$sb/noretry/test-noretry.sh"
chmod +x "$sb/noretry/test-noretry.sh"
run noretry
if [ "$rc" -eq 1 ] && [ "$(runs noretry)" = 1 ] && ! grepq "$out" -E '^CAP-ALERT'; then
  pass "CA7: a no-retry suite that hit its cap ran once and stays rc 1"
else
  fail "CA7: rc=$rc runs=$(runs noretry) (want rc 1, 1 run, no CAP-ALERT) out: $out"
fi

mkdir -p "$sb/tier"
printf '#!/usr/bin/env bash\necho run >> "%s/tier-daily.runs"\nexit 0\n' "$sb" > "$sb/tier/test-timed.sh"
printf '#!/usr/bin/env bash\necho run >> "%s/tier-plain.runs"\nexit 0\n' "$sb" > "$sb/tier/test-plain.sh"
chmod +x "$sb/tier/test-timed.sh" "$sb/tier/test-plain.sh"
printf '# fixture tiers\n%s/tier/test-timed.sh\tdaily\ttiming rows only\n' "$sb" > "$sb/tiers.tsv"
for mode in all pr fast; do
  rm -f "$sb/tier-daily.runs" "$sb/tier-plain.runs"
  out=$(SUITE_TIERS_TSV="$sb/tiers.tsv" SUITE_TIER_MODE="$mode" bash "$RUNNER" "$sb/tier" 2>&1); rc=$?
  if [ "$rc" -eq 0 ] && [ ! -e "$sb/tier-daily.runs" ] && [ -e "$sb/tier-plain.runs" ] && grepq "$out" -E '\[SKIP\] [^ ]*test-timed\.sh .*tier: daily'; then
    pass "CA8-$mode: SUITE_TIER_MODE=$mode skips a daily suite and runs the others"
  else
    fail "CA8-$mode: rc=$rc daily-ran=$([ -e "$sb/tier-daily.runs" ] && echo yes || echo no) plain-ran=$([ -e "$sb/tier-plain.runs" ] && echo yes || echo no) out: $out"
  fi
done
rm -f "$sb/tier-daily.runs" "$sb/tier-plain.runs"
out=$(SUITE_TIERS_TSV="$sb/tiers.tsv" SUITE_TIER_MODE=daily bash "$RUNNER" "$sb/tier" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ -e "$sb/tier-daily.runs" ] && [ ! -e "$sb/tier-plain.runs" ] && grepq "$out" -E '\[SKIP\] [^ ]*test-plain\.sh .*tier: not daily'; then
  pass "CA8-daily: SUITE_TIER_MODE=daily runs only the daily suite"
else
  fail "CA8-daily: rc=$rc daily-ran=$([ -e "$sb/tier-daily.runs" ] && echo yes || echo no) plain-ran=$([ -e "$sb/tier-plain.runs" ] && echo yes || echo no) out: $out"
fi

mk mfalert 'sleep 30'
mkdir -p "$sb/mf/m"
run mfalert SUITE_MANIFEST="$sb/mf/runner.txt"
mf_suite=$(sed -n 's/^ran [0-9]* //p' "$sb/mf/runner.txt")
printf 'mode full\nreason no-base: x\nbase -\nhead 1111111111111111111111111111111111111111\nselector -\n' > "$sb/mf/sel.txt"
{ cat "$sb/mf/sel.txt"; printf 'shard 1/1\n'; grep -E '^(ran|skip) ' "$sb/mf/runner.txt"; } > "$sb/mf/m/manifest-shard1.txt"
printf '[RUN ] %s\n' "$mf_suite" > "$sb/mf/disc.txt"
mf_out=$(SUITE_TIER_MODE='' SUITE_TIERS_TSV='' bash "$RST_FIXTURE_DIR/shard-manifest-verify.sh" --dir "$sb/mf/m" --shards 1 --selection "$sb/mf/sel.txt" --discovered "$sb/mf/disc.txt" 2>&1); mf_rc=$?
if [ "$rc" -eq 0 ] && grepq "$(cat "$sb/mf/runner.txt")" -E '^ran 0 [^ ]*test-mfalert\.sh$' && [ "$mf_rc" -eq 0 ] && grepq "$mf_out" -E '^OK'; then
  pass "CA9: a CAP-ALERT suite is a passing suite to the shard manifest verifier"
else
  fail "CA9: runner rc=$rc, verifier rc=$mf_rc, manifest: $(cat "$sb/mf/runner.txt") verifier: $mf_out"
fi

mk trustrow "echo \"FAIL: (8349) a series whose tickets changed wakes (rc 0) (want '0' got '124')\"; exit 1"
printf '# fixture trust list\ntest-trustrow\\.sh$\n' > "$sb/trust.txt"
run trustrow SUITE_TRUST_PATHS="$sb/trust.txt"
if [ "$rc" -eq 1 ] && ! grepq "$out" -E '^CAP-ALERT'; then
  pass "CA10: a got-124 row in a trust-path suite stays a FAIL, rc 1"
else
  fail "CA10: rc=$rc (want rc 1, no CAP-ALERT) out: $out"
fi

mkdir -p "$sb/sibling"
printf '#!/usr/bin/env bash\nexit 0\n' > "$sb/sibling/guard.sh"
printf '#!/usr/bin/env bash\necho "FAIL: a row (want '"'"'0'"'"' got '"'"'124'"'"')"\nexit 1\n' > "$sb/sibling/test-guard-extra.sh"
chmod +x "$sb/sibling/test-guard-extra.sh"
printf '# fixture trust list\n/sibling/guard\\.sh$\n' > "$sb/trust-sibling.txt"
run sibling SUITE_TRUST_PATHS="$sb/trust-sibling.txt"
if [ "$rc" -eq 1 ] && ! grepq "$out" -E '^CAP-ALERT'; then
  pass "CA11: a got-124 row in a sibling of a trust-path file stays a FAIL, rc 1"
else
  fail "CA11: rc=$rc (want rc 1, no CAP-ALERT) out: $out"
fi

mk badtrust "echo \"FAIL: (8349) a row (want '0' got '124')\"; exit 1"
printf '# fixture trust list\n[unclosed\n' > "$sb/trust-bad.txt"
run badtrust SUITE_TRUST_PATHS="$sb/trust-bad.txt"
if [ "$rc" -eq 1 ] && ! grepq "$out" -E '^CAP-ALERT'; then
  pass "CA12: a trust list grep cannot read keeps the trust protection, rc 1"
else
  fail "CA12: rc=$rc (want rc 1, no CAP-ALERT) out: $out"
fi

mk dirtrust "echo \"FAIL: (8349) a row (want '0' got '124')\"; exit 1"
run dirtrust SUITE_TRUST_PATHS="$sb"
if [ "$rc" -eq 1 ] && ! grepq "$out" -E '^CAP-ALERT'; then
  pass "CA13: a trust list that is a directory keeps the trust protection, rc 1"
else
  fail "CA13: rc=$rc (want rc 1, no CAP-ALERT) out: $out"
fi

src15="$(cd "$RST_FIXTURE_DIR/../.." && pwd)"
sb15="$sb/prrepo"
mkdir -p "$sb15/scripts/ci" "$sb15/scripts/lib" "$sb15/scripts/cr" "$sb15/templates" "$sb15/marketplace" "$sb15/packaging"
git -C "$sb15" init -q && git -C "$sb15" config user.email t@e && git -C "$sb15" config user.name t
cp "$RUNNER" "$sb15/scripts/ci/run-shell-tests.sh"
cp "$src15/scripts/ci/suite-ledger.sh" "$src15/scripts/ci/parallel-deny.txt" "$sb15/scripts/ci/" || exit 1
cp "$src15/scripts/cr/impacted-suites.sh" "$src15/scripts/cr/anchor-handoff.sh" "$sb15/scripts/cr/"
for lib15 in portable-timeout.sh chokepoint-seam-guard.sh proc-tree.sh git-test-env.sh override-env.sh runtime-preflight.sh suite-semaphore.sh himmel-tmp.sh suite-bwrap.sh; do
  cp "$src15/scripts/lib/$lib15" "$sb15/scripts/lib/$lib15"
done
printf '# thing\n' > "$sb15/scripts/lib/thing.sh"
printf '#!/usr/bin/env bash\n# drives scripts/lib/thing.sh\nsleep 30\n' > "$sb15/scripts/test-hit.sh"
printf '#!/usr/bin/env bash\n# drives nothing that changed\nsleep 30\n' > "$sb15/scripts/test-miss.sh"
: > "$sb15/scripts/ci/suite-tiers.tsv"
git -C "$sb15" add -A && git -C "$sb15" commit -q -m "chore: base"
base15=$(git -C "$sb15" rev-parse HEAD)
printf 'echo changed\n' >> "$sb15/scripts/lib/thing.sh"
git -C "$sb15" commit -q -am "fix: thing"
list15=""
run15() {
  out=$(cd "$sb15" && env SUITE_JOBS=2 FAIL_LOG_DIR="$sb/logs/pr15" SUITE_FLAKE_LEDGER="$sb/flake15.jsonl" SUITE_TIMEOUT=2 "$@" bash scripts/ci/run-shell-tests.sh ${list15:+--only-list "$list15" .} --scan-repo-of-script 2>&1)
  rc=$?
}
run15 SUITE_TIER_MODE=pr SUITE_IMPACTED_FROM_BASE="$base15"
if [ "$rc" -eq 1 ] && grepq "$out" -E '^CAP-FAIL [^ ]*test-hit\.sh' && grepq "$out" -E '\[CAP EXCEEDED\] [^ ]*test-hit\.sh' &&! grepq "$out" -E '^CAP-ALERT [^ ]*test-hit\.sh' \
    && grepq "$out" -E '^CAP-ALERT [^ ]*test-miss\.sh'; then
  pass "CA15: on a PR run a cap overrun twice of an impacted suite fails the run and names it; a suite the diff does not impact stays a CAP-ALERT"
else
  fail "CA15: rc=$rc (want rc 1, CAP EXCEEDED for test-hit.sh, CAP-ALERT only for test-miss.sh) out: $out"
fi
run15 SUITE_TIER_MODE=all
if [ "$rc" -eq 0 ] && grepq "$out" -E '^CAP-ALERT [^ ]*test-hit\.sh' && grepq "$out" -E '^CAP-ALERT [^ ]*test-miss\.sh' \
    && ! grepq "$out" -F '[CAP EXCEEDED]'; then
  pass "CA16: a run with no PR base (daily, main) keeps both overruns as CAP-ALERT, rc 0"
else
  fail "CA16: rc=$rc (want rc 0, a CAP-ALERT for each suite) out: $out"
fi

list15="$sb/only15.txt"
printf 'scripts/test-miss.sh\n' > "$list15"
for event in pull_request merge_group; do
run15 GITHUB_EVENT_NAME="$event"
if [ "$rc" -eq 1 ] && grepq "$out" -E '^CAP-FAIL [^ ]*test-miss\.sh' && grepq "$out" -E '\[CAP EXCEEDED\] [^ ]*test-miss\.sh' && ! grepq "$out" -E '^CAP-ALERT'; then
  pass "CA19 $event: a suite named in --only-list that hits its cap twice fails the run and is named"
else
  fail "CA19 $event: rc=$rc (want rc 1, CAP-FAIL and CAP EXCEEDED for test-miss.sh, no CAP-ALERT) out: $out"
fi
done
run15 GITHUB_EVENT_NAME=push
if [ "$rc" -eq 0 ] && grepq "$out" -E '^CAP-ALERT [^ ]*test-miss\.sh'; then
  pass "CA20: outside a pull request and a merge queue the same list keeps the CAP-ALERT, rc 0"
else
  fail "CA20: rc=$rc (want rc 0, a CAP-ALERT for test-miss.sh) out: $out"
fi
list15=""

run15 SUITE_TIER_MODE=pr SUITE_IMPACTED_FROM_BASE=0000000000000000000000000000000000000001
if [ "$rc" -eq 2 ] && grepq "$out" -F 'refusing to guess which cap overruns fail the run' && ! grepq "$out" -E '^CAP-ALERT'; then
  pass "CA17: a PR run whose impacted suites cannot be listed is refused rc 2, never read as alert-only"
else
  fail "CA17: rc=$rc (want rc 2, a refusal, no CAP-ALERT) out: $out"
fi

{ sed -n '1p' "$sb15/scripts/cr/impacted-suites.sh"; printf 'exit 0\n'; sed -n '2,$p' "$sb15/scripts/cr/impacted-suites.sh"; } > "$sb15/scripts/cr/impacted-suites.new"
mv "$sb15/scripts/cr/impacted-suites.new" "$sb15/scripts/cr/impacted-suites.sh"
git -C "$sb15" commit -q -am "fix: the head selector lists nothing"
run15 SUITE_TIER_MODE=pr SUITE_IMPACTED_FROM_BASE="$base15"
git -C "$sb15" diff --quiet "$base15" HEAD -- scripts/cr/impacted-suites.sh; sel18=$?
if [ "$sel18" -eq 1 ] && [ "$rc" -eq 1 ] && grepq "$out" -E '^CAP-FAIL [^ ]*test-hit\.sh' && grepq "$out" -E '\[CAP EXCEEDED\] [^ ]*test-hit\.sh' && ! grepq "$out" -E '^CAP-ALERT [^ ]*test-hit\.sh' \
    && grepq "$out" -E '^CAP-ALERT [^ ]*test-miss\.sh'; then
  pass "CA18: a head selector that omits an impacted suite does not remove it from the cap-fail set; an unimpacted suite stays a CAP-ALERT"
else
  fail "CA18: selector-diff-rc=$sel18 (want 1: the head selector differs from the base's) rc=$rc (want rc 1, CAP EXCEEDED for test-hit.sh from the base selector, CAP-ALERT only for test-miss.sh) out: $out"
fi

ci_yml="$RST_FIXTURE_DIR/../../.github/workflows/ci.yml"
ci_step() { awk -v n="$1" '$0 == "      - name: " n { f = 1; print; next } f && /^      - name:/ { exit } f' "$ci_yml"; }
cap_upload=$(ci_step 'Upload cap alerts')
cap_summary=$(ci_step 'Summarize cap alerts')
if grepq "$cap_upload" -E '^        if: always\(\)$' \
    && grepq "$cap_upload" -E '^        uses: actions/upload-artifact@[0-9a-f]{40} ' \
    && grepq "$cap_upload" -E '^          path: failed-suite-logs/cap-alerts\.txt$' \
    && grepq "$cap_upload" -E '^          name: cap-alerts-.*shard\$\{\{ matrix\.shard \}\}' \
    && grepq "$cap_summary" -E '^        if: always\(\)$' \
    && grepq "$cap_summary" -E "^ +echo \"CAP-ALERT: .* >> \"\\\$GITHUB_STEP_SUMMARY\"$"; then
  pass "CA14: ci.yml uploads each shard's cap-alerts.txt as an artifact and prints a CAP-ALERT summary line"
else
  fail "CA14: ci.yml has no cap-alerts.txt upload step or no CAP-ALERT job-summary line"
fi

rst_tally
