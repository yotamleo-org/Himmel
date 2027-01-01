#!/usr/bin/env bash
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
name=hermes
old="HERMES[_]ENGINE|run-target[-]tests|scripts/$name([^A-Za-z0-9_-]|\$)|resolve-$name-py|$name-runbook|$name-guardrail-parity|(^|[^A-Za-z0-9_.-])$name/(invoke|dispatch-trusted|egress-gate|install-himmel-profile|parity-measure|assets|fixtures|test-)|[^A-Za-z0-9_/-]${name}[^A-Za-z0-9_/-]+(invoke|dispatch-trusted|egress-gate|install-himmel-profile|parity-measure|assets|fixtures|test-)"
records='^(CHANGELOG\.md|docs/(decisions|release)/[^:]*|docs/migration/renamed-identifiers\.md|scripts/ci/fixtures/[^:]*|scripts/eval/prose-ablation/[^:]*|scripts/handover/chief-kit/fixtures/[^:]*|scripts/evidence/drivers/himmel/(12915|14425)\.sh|scripts/machine-setup/test-clear-retired-harness-entries\.sh|scripts/testdata/fixtures/hermes-parity-guard\.py\.txt):'
rule_files='^(scripts/lib/approved-user-scope\.json|scripts/lib/user-scope-filter\.test\.mjs|scripts/setup/(test-)?remove-user-scope-wide-rules\.sh|scripts/test-claude-lane-user-scope\.sh):'
rule="Bash\\(bash [^ ]*scripts/$name/dispatch-trusted\\.sh:\\*\\)"
fixture="^(scripts/graphify/test-harden-graph\\.sh:[0-9]+:.*\"source_file\": \"scripts/$name/SOUL\\.md\"|scripts/evidence/drivers/himmel/12943\\.sh:[0-9]+:(left=.*find scripts/$name -type f|.*fail .scripts/$name still has files))"
review="^(scripts/cr/triviality-gate\\.sh:[0-9]+: +scripts/cr/\\*\\|scripts/$name/\\*\\|scripts/lanes/\\*\\) return 0 ;;|scripts/ci/ci-trust-paths\\.txt:[0-9]+:\\^scripts/$name/invoke\\\\\\.sh\\$|scripts/cr/test-triviality-gate\\.sh:[0-9]+:${name}_one=\"diff --git a/scripts/$name/invoke\\.sh b/scripts/$name/invoke\\.sh|scripts/handover/test-take-back\\.sh:[0-9]+:refused_case ${name}(guard|prog) [^ ]+ [a-z]+)\$"
scan() {
    grep -vE "$records" | grep -vE "$fixture" | grep -vE "$review" | grep -vE "$rule_files.*$rule"
}

fail=0
if [ -n "$(git ls-files "scripts/$name")" ]; then echo "FAIL: scripts/$name is tracked"; fail=1; else echo "PASS: scripts/$name is gone"; fi
hits="$(git grep -nIE "$old")"
[ -n "$hits" ] || { echo "FAIL: the search did not even find the records"; exit 1; }
live="$(printf '%s\n' "$hits" | scan)"
if [ -n "$live" ]; then
    echo "FAIL: a live file names a removed path:"
    printf '%s\n' "$live" | cut -c1-200
    fail=1
else
    echo "PASS: only records, the approved user rule and the review rows name a removed path"
fi
if [ "$(printf '%s\n' "$hits" | grep -cE "$review")" = 5 ]; then
    echo "PASS: the review rows of the removed folder are kept"
else
    echo "FAIL: a review row of the removed folder is lost"
    fail=1
fi
planted="$(printf '%s\n' "scripts/lib/x.sh:3:bash scripts/$name/invoke.sh" "scripts/lib/y.sh:4:cp \"\$HERE/$name/egress-gate.sh\" ." "scripts/lib/z.ts:5:join(ROOT, \"scripts\", \"$name\", \"invoke.sh\")")"
if [ "$(printf '%s\n' "$planted" "CHANGELOG.md:1:scripts/$name/invoke.sh" | grep -E "$old" | scan)" = "$planted" ]; then
    echo "PASS: planted callers, one with a relative path and one joined from parts, are reported and a record is not"
else
    echo "FAIL: a planted caller is not reported"
    fail=1
fi
exit "$fail"
