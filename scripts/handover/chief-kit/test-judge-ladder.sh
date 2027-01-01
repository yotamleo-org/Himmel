#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2181  # A && B || C and $? checks are intentional in the pass/fail reporting lines
# test-judge-ladder.sh — judge-ladder.sh: tier order, the per-seat convening budget, and the
# break-glass finding classes.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${JUDGE_LADDER:-$HERE/judge-ladder.sh}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3')" ;; esac; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/judge-ladder-test.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$WORK/policy.json"
export JUDGE_LADDER_STATE="$WORK/state"
export JUDGE_LADDER_NOW=1000000
export JUDGE_LADDER_FABLE_CAP=1 JUDGE_LADDER_OPUS_CAP=2 JUDGE_LADDER_SONNET_CAP=3

run() { bash "$SUT" "$@" 2>&1; }

out="$(run next-tier sonnet)"; has "sonnet escalates to opus" "$out" "opus"
out="$(run next-tier opus)"; has "opus escalates to fable" "$out" "fable"
out="$(run next-tier fable)"; has "fable escalates to the operator" "$out" "operator"
run next-tier haiku >/dev/null; [ "$?" = 2 ] && pass "an unknown tier is refused (rc 2)" || fail "unknown tier not refused"

run convene seatA fable >/dev/null; [ "$?" = 0 ] && pass "first fable convening within cap is allowed" || fail "first fable refused"
out="$(run convene seatA fable)"; rc=$?
[ "$rc" = 3 ] && pass "second fable convening in the window is refused (rc 3)" || fail "fable cap not enforced (rc=$rc)"
has "the refusal says budget" "$out" "budget"
run convene seatB fable >/dev/null; [ "$?" = 0 ] && pass "the budget is per seat" || fail "seatB shared seatA's budget"

JUDGE_LADDER_NOW=$((1000000 + 7200)) run convene seatA fable >/dev/null
[ "$?" = 0 ] && pass "the budget frees after the window" || fail "window did not roll"

run convene seatC sonnet --delta finding >/dev/null; run convene seatC sonnet --delta finding >/dev/null; run convene seatC sonnet --delta finding >/dev/null
run convene seatC sonnet --delta finding >/dev/null; [ "$?" = 3 ] && pass "sonnet cap enforced" || fail "sonnet cap not enforced"

JUDGE_LADDER_FABLE_CAP=abc run convene seatD fable >/dev/null
[ "$?" = 2 ] && pass "a non-numeric cap is refused, not read as unlimited" || fail "non-numeric cap accepted"

run convene "seat F" sonnet --delta finding >/dev/null
[ "$?" = 2 ] && pass "a seat with whitespace is refused" || fail "whitespace seat accepted"
JUDGE_LADDER_WINDOW=0 run convene seatG sonnet --delta finding >/dev/null
[ "$?" = 2 ] && pass "a zero window is refused" || fail "zero window accepted"

run convene 'seat\tH' sonnet --delta finding >/dev/null; run convene 'seat\tH' sonnet --delta finding >/dev/null; run convene 'seat\tH' sonnet --delta finding >/dev/null
run convene 'seat\tH' sonnet --delta finding >/dev/null
[ "$?" = 3 ] && pass "a backslash in the seat still counts against the cap" || fail "backslash seat bypassed the cap"

mkdir "$WORK/state.lock"
out="$(JUDGE_LADDER_STATE="$WORK/state" run convene seatE sonnet --delta finding)"; rc=$?
rmdir "$WORK/state.lock"
[ "$rc" = 3 ] && pass "a held state lock refuses the convening (rc 3)" || fail "held lock did not refuse (rc=$rc)"

# shellcheck source=../../lib/testlib-late-mkdir.sh
. "$HERE/../../lib/testlib-late-mkdir.sh"
for mode in once late; do
  race="$WORK/race-$mode"
  late_mkdir "$race/bin" state.lock "$mode" && : > "$race/state" || fail "$mode: no fixture"
  cat > "$race/bin/awk" <<STAND_IN
#!/usr/bin/env bash
'$(type -P awk)' "\$@"; rc=\$?
: > '$race/read.'"\$\$"
for _ in \$(seq 20); do set -- '$race'/read.*; [ "\$#" -lt 2 ] || break; sleep 0.1; done
exit "\$rc"
STAND_IN
  chmod +x "$race/bin/awk"
  for n in 1 2; do
    ( PATH="$race/bin:$PATH" JUDGE_LADDER_STATE="$race/state" run convene seatR fable > "$race/out$n"; echo "$?" > "$race/rc$n" ) &
  done
  wait
  [ "$(sort "$race/rc1" "$race/rc2" | tr '\n' ' ')" = "0 3 " ] && pass "$mode: of two convenings at once, one is allowed and one is over budget" || fail "$mode: two convenings at once ended with $(cat "$race/rc1" "$race/rc2" | tr '\n' ' ')"
  [ "$(grep -c . "$race/state")" = 1 ] && pass "$mode: one convening is recorded" || fail "$mode: $(grep -c . "$race/state") convenings recorded"
  [ ! -e "$race/state.lock" ] && pass "$mode: no lock is left" || fail "$mode: the lock is still there"
done

out="$(run convene seatS sonnet)"; rc=$?
[ "$rc" = 2 ] && pass "a Sonnet seat with no delta context is refused (rc 2)" || fail "bare sonnet convening rc=$rc"
has "the refusal names the opus start" "$out" "opus"
has "the refusal names the finding-delta flag" "$out" "--delta finding"
run convene seatS sonnet --delta trust >/dev/null; [ "$?" = 2 ] && pass "a trust delta cannot take a Sonnet seat" || fail "trust delta took a sonnet seat"
run convene seatS sonnet --delta >/dev/null; [ "$?" = 2 ] && pass "an empty --delta is refused" || fail "empty --delta accepted"
run convene seatS opus --delta finding >/dev/null; [ "$?" = 2 ] && pass "--delta is only for a Sonnet seat" || fail "opus took --delta"
[ "$(grep -c ' seatS ' "$JUDGE_LADDER_STATE" 2>/dev/null)" = 0 ] && pass "a refused convening spends no budget" || fail "a refused convening was recorded"
out="$(run convene seatS sonnet --delta finding)"; rc=$?
[ "$rc" = 0 ] && has "a finding delta convenes a Sonnet seat" "$out" "convened sonnet" || fail "finding delta sonnet rc=$rc: $out"
run convene seatS opus >/dev/null; [ "$?" = 0 ] && pass "an ordinary opus convening needs no delta context" || fail "opus convening refused"
out="$(bash "$SUT" 2>&1)"
has "usage names the Sonnet seat's delta flag" "$out" "sonnet --delta finding"

out="$(run breakglass guard-no-fire)"; rc=$?
[ "$rc" = 0 ] && has "a guard that did not fire reaches the operator" "$out" "operator" || fail "breakglass guard-no-fire rc=$rc"
out="$(run breakglass invariant-regression)"; has "an invariant regression reaches the operator" "$out" "operator"
run breakglass style-nit >/dev/null; [ "$?" = 2 ] && pass "an ordinary finding class does not break glass" || fail "style-nit broke glass"

out="$(run next-tier cheap)"; rc=$?; [ "$rc" = 0 ] && [ "$out" = "mid" ] && pass "cheap escalates to mid" || fail "cheap next-tier rc=$rc out=[$out]"
out="$(run next-tier mid)"; rc=$?; [ "$rc" = 0 ] && [ "$out" = "top" ] && pass "mid escalates to top" || fail "mid next-tier rc=$rc out=[$out]"
out="$(run next-tier top)"; rc=$?; [ "$rc" = 0 ] && [ "$out" = "operator" ] && pass "top escalates to operator" || fail "top next-tier rc=$rc out=[$out]"

run convene seatAlias opus >/dev/null; [ "$?" = 0 ] && pass "first opus convening succeeds" || fail "first opus failed"
run convene seatAlias mid >/dev/null; [ "$?" = 0 ] && pass "second convening via mid alias shares opus budget" || fail "mid alias failed"
out="$(run convene seatAlias mid)"; rc=$?
[ "$rc" = 3 ] && pass "third convening across opus+mid hits shared cap (rc 3)" || fail "alias cap not shared (rc=$rc)"
run convene seatAlias cheap >/dev/null; [ "$?" = 2 ] && pass "bare cheap without --delta finding is refused (rc 2)" || fail "bare cheap accepted"
run convene seatAlias cheap --delta finding >/dev/null; [ "$?" = 0 ] && pass "cheap --delta finding convenes" || fail "cheap --delta finding failed"

out="$(run resolve claudeAgent cheap)"; [ "$?" = 0 ] && [ "$out" = "claude-sonnet-5-6 high" ] && pass "resolve claudeAgent cheap" || fail "resolve claudeAgent cheap ($out)"
out="$(run resolve claudeAgent_console-judge mid)"; [ "$?" = 0 ] && [ "$out" = "claude-opus-5-6 high" ] && pass "resolve claudeAgent_* mid" || fail "resolve claudeAgent_* mid ($out)"
out="$(run resolve claudeAgent top)"; [ "$?" = 0 ] && [ "$out" = "claude-fable-5-2 high" ] && pass "resolve claudeAgent top" || fail "resolve claudeAgent top ($out)"
run resolve codex cheap >/dev/null; [ "$?" = 2 ] && pass "unranked codex cheap refused" || fail "codex cheap not refused"
out="$(run resolve codex mid)"; [ "$?" = 0 ] && [ "$out" = "gpt-6.3-astra high" ] && pass "resolve codex mid" || fail "resolve codex mid ($out)"
out="$(run resolve codex top)"; [ "$?" = 0 ] && [ "$out" = "gpt-6.3-astra xhigh" ] && pass "resolve codex top" || fail "resolve codex top ($out)"
out="$(cd "$HERE/../../.." && node --input-type=module -e "import { effectiveJudgeClass } from './scripts/lib/judge-calibration.mjs'; console.log(String(effectiveJudgeClass('codex','gpt-6.2-sol','high')));" 2>&1)"
[ "$out" = "deep" ] && pass "effectiveJudgeClass(codex, gpt-6.2-sol, high) is deep" || fail "effectiveJudgeClass(codex, gpt-6.2-sol, high) = [$out]"
run resolve antigravity cheap >/dev/null; [ "$?" = 2 ] && pass "judge-denied Hydrogen refused" || fail "judge-denied Hydrogen admitted"
out="$(run resolve antigravity_creative mid)"; [ "$?" = 0 ] && [ "$out" = "gemini-4-neon high" ] && pass "resolve antigravity_* mid" || fail "resolve antigravity_* mid ($out)"
run resolve antigravity top >/dev/null; [ "$?" = 2 ] && pass "unranked antigravity top is refused (rc 2)" || fail "antigravity top not refused"
for unranked in cursor grok acpRegistry_github_copilot; do
  run resolve "$unranked" mid >/dev/null; [ "$?" = 2 ] && pass "unranked provider $unranked is refused (rc 2)" || fail "$unranked not refused"
done

out="$(run route first trust abc123)"; [ "$?" = 0 ] && [ "$out" = "$(printf 'ROUTE: judge first trust abc123\nJ0 opus high')" ] && pass "route: a first trust judge prints its ROUTE line and the router's J0 answer" || fail "route first trust ($out)"
out="$(run route first non-trust)"; [ "$?" = 0 ] && [ "$out" = "$(printf 'ROUTE: judge first non-trust\nJ3 opus medium')" ] && pass "route: a first non-trust judge is J3 at medium" || fail "route first non-trust ($out)"
out="$(run route re-judge finding)"; [ "$?" = 0 ] && [ "$out" = "$(printf 'ROUTE: judge re-judge finding\nJ2 sonnet high')" ] && pass "route: a finding re-judge is J2 on Sonnet at high" || fail "route re-judge finding ($out)"
run route first bogus >/dev/null; [ "$?" = 2 ] && pass "route: an unknown delta class is a usage refusal (rc 2)" || fail "route bogus class not refused"
run route later trust >/dev/null; [ "$?" = 2 ] && pass "route: an unknown phase is a usage refusal (rc 2)" || fail "route bogus phase not refused"
run route first trust 'abc;x' >/dev/null; [ "$?" = 2 ] && pass "route: a non-hex head is refused (rc 2)" || fail "route bad head not refused"

FAKE="$WORK/fake"
mkdir -p "$FAKE/scripts/handover/chief-kit" "$FAKE/scripts/lanes"
cp "$SUT" "$FAKE/scripts/handover/chief-kit/judge-ladder.sh"
FSUT="$FAKE/scripts/handover/chief-kit/judge-ladder.sh"
printf 'process.stderr.write("router down\\n"); process.exit(3);\n' > "$FAKE/scripts/lanes/route.mjs"
out="$(bash "$FSUT" route first trust abc123 2>&1)"; rc=$?
[ "$rc" = 3 ] && has "route: a router that fails refuses (rc 3), fail closed" "$out" "router refused" || fail "route with a failing router: rc=$rc out=$out"
case "$out" in *"ROUTE:"*) fail "route: a failing router still printed a ROUTE line ($out)" ;; *) pass "route: a failing router prints no ROUTE line" ;; esac
printf 'console.log(JSON.stringify({ rule: "J0", effort: "high" }));\n' > "$FAKE/scripts/lanes/route.mjs"
out="$(bash "$FSUT" route first trust abc123 2>&1)"; rc=$?
[ "$rc" = 3 ] && has "route: an answer with no alias refuses (rc 3)" "$out" "missing or malformed rule, alias or effort" || fail "route with a partial answer: rc=$rc out=$out"
printf 'console.log(JSON.stringify({ rule: "J0", alias: "opus", effort: "high" }));\n' > "$FAKE/scripts/lanes/route.mjs"
out="$(bash "$FSUT" route first trust abc123 2>&1)"; rc=$?
[ "$rc" = 0 ] && [ "$out" = "$(printf 'ROUTE: judge first trust abc123\nJ0 opus high')" ] && pass "route control: a stub router with a whole answer is accepted" || fail "route control: rc=$rc out=$out"
printf 'process.stderr.write("route: a note\\n"); console.log(JSON.stringify({ rule: "J0", alias: "opus", effort: "high" }));\n' > "$FAKE/scripts/lanes/route.mjs"
out="$(bash "$FSUT" route first trust abc123 2>/dev/null)"; rc=$?
[ "$rc" = 0 ] && [ "$out" = "$(printf 'ROUTE: judge first trust abc123\nJ0 opus high')" ] && pass "route: a note of the router beside its answer is no malformed answer" || fail "route with a router note: rc=$rc out=$out"
stub_effort() {
  printf 'console.log(JSON.stringify({ rule: "J0", alias: "opus", effort: %s }));\n' "$1" > "$FAKE/scripts/lanes/route.mjs" || fail "route fixture not written (effort $1)"
  node "$FAKE/scripts/lanes/route.mjs" > /dev/null || fail "route fixture does not run (effort $1)"
}
refuses_effort() {
  stub_effort "$2"
  out="$(bash "$FSUT" route first trust abc123 2>&1)"; rc=$?
  if [ "$rc" = 3 ]; then
    case "$out" in *"ROUTE:"*) fail "$1: printed a ROUTE line ($out)" ;; *) pass "$1" ;; esac
  else
    fail "$1: rc=$rc out=$out"
  fi
}
refuses_effort "route: an unknown effort refuses (rc 3), no ROUTE line" '"ultra"'
refuses_effort "route: an effort with a newline refuses (rc 3), no ROUTE line" '"high\nmax"'
refuses_effort "route: an empty effort refuses (rc 3), no ROUTE line" '""'
refuses_effort "route: a non-string effort refuses (rc 3), no ROUTE line" '5'
refuses_effort "route: a cased effort refuses (rc 3), no ROUTE line" '"High"'
printf 'console.log(JSON.stringify({ rule: "J0\\nX", alias: "opus", effort: "high" }));\n' > "$FAKE/scripts/lanes/route.mjs" || fail "route fixture not written (newline rule)"
node "$FAKE/scripts/lanes/route.mjs" > /dev/null || fail "route fixture does not run (newline rule)"
out="$(bash "$FSUT" route first trust abc123 2>&1)"; rc=$?
case "$out" in
  *"ROUTE:"*) fail "route: a rule with a newline printed a ROUTE line ($out)" ;;
  *) [ "$rc" = 3 ] && pass "route: a rule with a newline refuses (rc 3), no ROUTE line" || fail "route newline rule: rc=$rc out=$out" ;;
esac
for e in low medium high xhigh max; do
  stub_effort "\"$e\""
  out="$(bash "$FSUT" route first trust abc123 2>&1)"; rc=$?
  [ "$rc" = 0 ] && [ "$out" = "$(printf 'ROUTE: judge first trust abc123\nJ0 opus %s' "$e")" ] && pass "route control: effort $e is accepted" || fail "route control effort $e: rc=$rc out=$out"
done

[ "$fails" = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
