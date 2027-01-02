#!/usr/bin/env bash
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TRUST="$DIR/../ci/ci-trust-paths.txt"
trust_patterns=$(grep -Ev '^[[:space:]]*(#|$)' "$TRUST") || {
  printf 'FAIL B1: cannot load active trust patterns from %s\n' "$TRUST" >&2
  exit 1
}
passed=0
failed=0

check() {
  local path="$1" want_blast="$2" want_trust="$3" blast trust rc
  blast=$(node -e 'console.log(require(process.argv[1]).inScope(process.argv[2]))' "$DIR/../handover/blast-scope.cjs" "$path") || exit "$?"
  if printf '%s\n' "$path" | grep -E -f <(printf '%s\n' "$trust_patterns") >/dev/null; then
    trust=true
  else
    rc=$?
    [ "$rc" -eq 1 ] || exit "$rc"
    trust=false
  fi
  if [ "$blast" = "$want_blast" ] && [ "$trust" = "$want_trust" ]; then
    printf 'PASS B1 %s blast=%s trust=%s\n' "$path" "$blast" "$trust"
    passed=$((passed + 1))
  else
    printf 'FAIL B1 %s blast=%s (want %s) trust=%s (want %s)\n' "$path" "$blast" "$want_blast" "$trust" "$want_trust"
    failed=$((failed + 1))
  fi
}

check scripts/guardrails/egress-matrix.json true true
check scripts/handover/merge-on-green.sh true true
check scripts/lib/model-family.cjs true true
check scripts/lib/review-merge-gate.sh true true
check scripts/guardrails/egress-matrix-eval.mjs true true
check scripts/guardrails/test-egress-matrix.mjs false false
check scripts/guardrails/lib.sh false true
check scripts/api-lane/gemini-api.mjs false true
check scripts/lanes/lanes.json false true
check scripts/lanes/routing-table.json false true
check scripts/lanes/route.mjs false true
check scripts/cr/set-impl-family.sh true true
check scripts/t3/impl-family-sweep.sh true true
check scripts/t3/impl-family-sweep.sh.bak false false
check scripts/guardrails/egress-matrix.json.bak false false
check scripts/api-lane-extra/gemini-api.mjs false false
check scripts/lib/pair-scope.sh true true
check scripts/cr/critic-pair.cjs true true
check scripts/cr/critic-model.sh true true
check scripts/cr/critics.json true true
check scripts/lib/test-pair-scope.sh false false
check scripts/cr/test-critic-pair.sh false false
check scripts/testing/check-unwired-hooks.sh true false
check scripts/handover/set-impl-family.sh true true
check scripts/handover/critics.json true true
check scripts/handover/critic-pair.cjs true true
check scripts/handover/perspectives/evidence-claim.md false true
check scripts/handover/perspectives/outside-security.md false true
check scripts/handover/install-cr-gate.sh false true
check scripts/handover/single-family.sh false true
check scripts/handover/known-findings.sh false true
check scripts/handover/known-findings.json false true
check scripts/handover/blast-scope.cjs false true
check scripts/handover/claude-floor.mjs false true
check scripts/handover/cr-scores.sh false false
check scripts/handover/cr-tune.sh false false
check scripts/handover/coderabbit-count.mjs false false
check scripts/handover/standards-cadence.sh false false
check scripts/handover/perspectives/not-moved.md false false
check scripts/handover/done-check.sh false true
check scripts/handover/chief-kit/station-sync.sh false true
check scripts/handover/station-sync.sh false true
check scripts/handover/chief-kit/owed-events.py false true
check scripts/handover/chief-kit/append-results.sh false true
check scripts/eval/conflicts/conflicts.py false true
check scripts/eval/bug-origin/bug-origin-report.py false true
check scripts/setup/dedupe-plugin-installs.sh false true
check scripts/eval/escapes.py false true
check scripts/eval/cr-ledger/cr_ledger_eval.py false true
check scripts/eval/judge-accuracy/judge_accuracy.py false true
check scripts/eval/conflicts/conflicts.py.bak false false

for place in cr handover; do
  loaded=$(node -e 'const m = require(process.argv[1]); console.log(Object.keys(m).join(), m.inScope("scripts/hooks/a.sh"), m.inScope("docs/a.md"))' "$DIR/../$place/blast-scope.cjs" </dev/null)
  touched=$(printf 'docs/a.md\0scripts/hooks/a.sh\0' | node "$DIR/../$place/blast-scope.cjs"; echo "rc=$?")
  untouched=$(printf 'docs/a.md\0' | node "$DIR/../$place/blast-scope.cjs"; echo "rc=$?")
  started="${touched//$'\n'/ }:${untouched//$'\n'/ }"
  if [ "$loaded|$started" = "inScope true false|touched rc=0:untouched rc=0" ]; then
    printf 'PASS B2 scripts/%s/blast-scope.cjs answers loaded and started\n' "$place"
    passed=$((passed + 1))
  else
    printf 'FAIL B2 scripts/%s/blast-scope.cjs: %s\n' "$place" "$loaded|$started"
    failed=$((failed + 1))
  fi
done

printf 'B1: %s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
