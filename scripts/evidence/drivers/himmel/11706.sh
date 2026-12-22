#!/usr/bin/env bash
# evidence: The judge ladder asks the router for a judge: it prints the ROUTE line a judge opens with and the router's rule, model and effort (J0 Opus at high for a trust-path first judge, J2 Sonnet at high for a finding re-judge), and when the router fails, or answers with an effort it does not know or one that holds a newline, it refuses with exit 3 and prints no ROUTE line. A Sonnet judge dispatch is allowed by a first-line `ROUTE: judge re-judge finding <head>` and refused when it carries only a legacy `DELTA-JUDGE:` or `ESCALATION:` line.
# verify: feature
# mutate: scripts/hooks/guard-agent-model.sh::capture("^ROUTE: judge re-judge finding
# not-shown: the generator and the sweep asking the router, and the all-accounts-spent API stop, which are proven by their suites; the route id signing is slice 1 (https://github.com/yotamleo-org/Himmel/pull/6666)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
. "$repo/scripts/lib/prim.sh" || fail "no scratch helper"
w=$(tmpdir) || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
head40=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

cd "$repo" || fail "no checkout"
[ -f scripts/handover/chief-kit/judge-ladder.sh ] || fail "no judge ladder at this ref"

echo "1. judge-ladder.sh route first trust <head>"
out="$(bash scripts/handover/chief-kit/judge-ladder.sh route first trust "$head40" 2>&1)"
rc=$?
printf '%s\n' "$out"
echo "   exit $rc"
[ "$rc" = 0 ] || fail "the ladder has no route verb or the router refused"
[ "$out" = "$(printf 'ROUTE: judge first trust %s\nJ0 opus high' "$head40")" ] || fail "a trust-path first judge is not the router's J0 answer with its ROUTE line"

echo "2. judge-ladder.sh route re-judge finding"
out="$(bash scripts/handover/chief-kit/judge-ladder.sh route re-judge finding 2>&1)"
rc=$?
printf '%s\n' "$out"
echo "   exit $rc"
[ "$out" = "$(printf 'ROUTE: judge re-judge finding\nJ2 sonnet high')" ] || fail "a finding re-judge is not the router's J2 answer"

echo "3. the same verb with a router that exits 3"
mkdir -p "$w/scripts/handover/chief-kit" "$w/scripts/lanes" || fail "no fixture tree"
cp scripts/handover/chief-kit/judge-ladder.sh "$w/scripts/handover/chief-kit/judge-ladder.sh" || fail "no fixture ladder"
printf 'process.stderr.write("router down\\n"); process.exit(3);\n' > "$w/scripts/lanes/route.mjs" || fail "no fixture router"
out="$(bash "$w/scripts/handover/chief-kit/judge-ladder.sh" route first trust "$head40" 2>&1)"
rc=$?
printf '%s\n' "$out"
echo "   exit $rc"
[ "$rc" = 3 ] || fail "a failing router did not refuse with exit 3"
case "$out" in *"ROUTE:"*) fail "a failing router still printed a ROUTE line" ;; esac
for bad in '"ultra"' '"high\nmax"'; do
  echo "4. the same verb with a router that answers effort $bad"
  printf 'console.log(JSON.stringify({ rule: "J0", alias: "opus", effort: %s }));\n' "$bad" > "$w/scripts/lanes/route.mjs" || fail "no fixture router"
  out="$(bash "$w/scripts/handover/chief-kit/judge-ladder.sh" route first trust "$head40" 2>&1)"
  rc=$?
  printf '%s\n' "$out"
  echo "   exit $rc"
  [ "$rc" = 3 ] || fail "an unusable effort did not refuse with exit 3"
  case "$out" in *"ROUTE:"*) fail "an unusable effort still printed a ROUTE line" ;; esac
  case "$out" in *"answered a judge ask"*) ;; *) fail "the refusal did not come from the answer check" ;; esac
done
hook=scripts/hooks/guard-agent-model.sh
[ -f "$hook" ] || fail "no agent-model guard at this ref"
judge() { jq -cn --arg p "$1" '{tool_name:"Agent",tool_input:{description:"d",subagent_type:"judge",model:"sonnet",prompt:$p}}' | bash "$hook" 2>&1; }

echo "5. a Sonnet judge whose prompt opens with the ROUTE re-judge line"
out="$(judge "$(printf 'ROUTE: judge re-judge finding %s\nre-judge the later push' "$head40")")"
rc=$?
printf '%s\n' "$out"
echo "   exit $rc"
[ "$rc" = 0 ] || fail "a ROUTE re-judge finding line did not rescue the Sonnet judge"

echo "6. a Sonnet judge with only the legacy DELTA-JUDGE or ESCALATION line"
for legacy in "DELTA-JUDGE: $head40" "ESCALATION: one hard call, needs taste"; do
    out="$(judge "$(printf 're-judge the later push\n%s' "$legacy")")"
    rc=$?
    echo "   [$legacy] exit $rc"
    [ "$rc" = 2 ] || fail "the legacy line '${legacy%%:*}' still rescues a Sonnet judge"
done
echo "EVIDENCE-CLAIM holds"
