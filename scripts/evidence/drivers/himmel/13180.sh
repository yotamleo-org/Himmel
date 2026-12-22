#!/usr/bin/env bash
# evidence: a full-selection range plans the manifest-coverage, main-cron and prompt-targets contract checks LOCAL-FAST on their committed duration rows, while an unlisted fast suite stays with CI.
# verify: fix
# mutate: scripts/cr/impacted-suites.sh::scripts/models/test-prompt-targets.sh
# not-shown: a run of the three real suites in this fixture, which holds stubs of them, and the CI timings behind the rows (https://github.com/yotamleo-org/Himmel/actions/workflows/ci.yml)
set -uo pipefail

broken() { echo "driver setup or selector failure: $1 (no claim)"; exit 2; }

src="$(cd "${EVIDENCE_REPO:-.}" && pwd -P)" || broken "EVIDENCE_REPO unreadable"
w="$(mktemp -d "${TMPDIR:?}/ev-13180.XXXXXX")" || broken "mktemp" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
r="$w/repo"
contract="scripts/ci/test-check-manifest-coverage.sh scripts/ci/test-ci-main-cron.sh scripts/models/test-prompt-targets.sh"
mkdir -p "$r/scripts/handover" "$r/scripts/models" "$r/fixture-trust" "$w/fixhome/state" || broken "mkdir"
cp -R "$src/scripts/ci" "$src/scripts/cr" "$src/scripts/lib" "$r/scripts/" || broken "copy scripts"
cp "$src/scripts/handover/suite-coverage.sh" "$r/scripts/handover/" || broken "copy suite-coverage.sh"
find "$r/scripts" -name 'test-*.sh' -exec rm -f {} + || broken "drop copied suites"
printf '^fixture-trust/' > "$r/scripts/ci/ci-trust-paths.txt" || broken "trust list"
: > "$r/scripts/ci/tree-invariant-suites.txt" || broken "tree invariants"
: > "$r/scripts/ci/suite-tiers.tsv" || broken "tiers"
printf 'scripts/test-fx-plain.sh\t1\n' > "$r/scripts/ci/suite-durations.tsv" || broken "ledger"
for s in $contract scripts/test-fx-plain.sh; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$r/$s" || broken "stub $s"
    awk -F '\t' -v s="$s" '$1 == s' "$src/scripts/ci/suite-durations.tsv" >> "$r/scripts/ci/suite-durations.tsv" || broken "row $s"
done
printf 'ok\n' > "$r/fixture-trust/rule.txt" || broken "seed rule.txt"
for d in templates marketplace packaging; do { mkdir "$r/$d" && : > "$r/$d/.gitkeep"; } || broken "seed $d"; done
g() { git -C "$r" -c user.email=fixture -c user.name=Fixture -c commit.gpgSign=false "$@"; }
g init -q || broken "git init"
g add -A || broken "git add"
g commit -qm 'chore: fixture base' || broken "base commit"
base="$(g rev-parse HEAD)" || broken "rev-parse"
g update-ref refs/remotes/origin/main "$base" || broken "origin/main ref"
printf 'more\n' >> "$r/fixture-trust/rule.txt" || broken "edit rule.txt"
g commit -qam 'fix: rule' || broken "head commit"

echo '$ impacted-suites.sh --plan (edit a trust path, which selects every suite)'
(cd "$r" && env -u HIMMEL_FAST_LOCAL_CLOSURE -u HIMMEL_SUITES_LOCAL HOME="$w/fixhome" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 HIMMEL_SUITE_LEDGER="$w/fixhome/ledger" bash "$r/scripts/cr/impacted-suites.sh" --plan "$base..HEAD") > "$w/plan" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$w/plan"; broken "impacted-suites.sh --plan exited $rc"; }
grep -q '^impacted-suites: plan ' "$w/plan" || { cat "$w/plan"; broken "no plan summary line"; }
if grep -q 'FAST-LOCAL UNAVAILABLE' "$w/plan"; then cat "$w/plan"; broken "the fast-local class was unavailable"; fi
grep -E '^(LOCAL|LOCAL-FAST|CI) |^impacted-suites: plan ' "$w/plan"

fail=""
for s in $contract; do
    if grep -qF "LOCAL-FAST $s " "$w/plan"; then
        echo "ok    $s is planned LOCAL-FAST"
    else
        echo "fails $s is left to CI"
        fail="$fail $s"
    fi
done
if grep -q '^LOCAL-FAST scripts/test-fx-plain\.sh ' "$w/plan"; then
    echo 'fails an unlisted fast suite joined the class'
    fail="$fail scripts/test-fx-plain.sh"
else
    echo 'ok    an unlisted fast suite stays out of the class'
fi
if [ -z "$fail" ]; then echo 'EVIDENCE-CLAIM holds'; exit 0; fi
echo "EVIDENCE-CLAIM fails: wrong fast-local plan for$fail"
exit 1
