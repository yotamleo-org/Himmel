#!/usr/bin/env bash
# evidence: a range that edits only a file a listed whole-tree check reads plans that check LOCAL-FAST, so pre-push runs it, while a range CI does not select it for leaves it out.
# verify: fix
# mutate: scripts/cr/impacted-suites.sh::scripts/docs/test-workflow-page-drift.sh
# not-shown: the --fast-local run of the planned suite going red on a planted break (test-impacted-suites.sh FA2), the scripts/lib/tests refusal that a case * matching / forces (J7b to J7d, https://www.gnu.org/software/bash/manual/bash.html#Pattern-Matching), and the tick state suite edits (TK5, TK11)
set -uo pipefail

broken() { echo "driver setup or selector failure: $1 (no claim)"; exit 2; }

src="$(cd "${EVIDENCE_REPO:-.}" && pwd -P)" || broken "EVIDENCE_REPO unreadable"
w="$(mktemp -d "${TMPDIR:?}/ev-13151.XXXXXX")" || broken "mktemp" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
r="$w/repo"
mkdir -p "$r/scripts/handover" "$r/scripts/parity" "$r/scripts/docs" "$r/fixture-trust" "$r/plain" "$w/fixhome/state" || broken "mkdir"
cp -R "$src/scripts/ci" "$src/scripts/cr" "$src/scripts/lib" "$r/scripts/" || broken "copy scripts"
cp "$src/scripts/handover/suite-coverage.sh" "$r/scripts/handover/" || broken "copy suite-coverage.sh"
find "$r/scripts" -name 'test-*.sh' -exec rm -f {} + || broken "drop copied suites"
printf '^fixture-trust/' > "$r/scripts/ci/ci-trust-paths.txt" || broken "trust list"
: > "$r/scripts/ci/tree-invariant-suites.txt" || broken "tree invariants"
: > "$r/scripts/ci/suite-tiers.tsv" || broken "tiers"
printf '#!/usr/bin/env bash\nexit 0\n' > "$r/scripts/parity/test-ws5-invariants.sh" || broken "floor stub"
printf '#!/usr/bin/env bash\n! grep -q DRIFT plain/data.txt\n' > "$r/scripts/docs/test-workflow-page-drift.sh" || broken "page-drift stub"
printf 'scripts/parity/test-ws5-invariants.sh\t1\nscripts/docs/test-workflow-page-drift.sh\t1\n' > "$r/scripts/ci/suite-durations.tsv" || broken "ledger"
for f in fixture-trust/rule.txt plain/data.txt plain/other.txt; do printf 'ok\n' > "$r/$f" || broken "seed $f"; done
for d in templates marketplace packaging; do { mkdir "$r/$d" && : > "$r/$d/.gitkeep"; } || broken "seed $d"; done
g() { git -C "$r" -c user.email=fixture@example.test -c user.name=Fixture -c commit.gpgSign=false "$@"; }
g init -q || broken "git init"
g add -A || broken "git add"
g commit -qm 'chore: fixture base' || broken "base commit"
base="$(g rev-parse HEAD)" || broken "rev-parse"
g update-ref refs/remotes/origin/main "$base" || broken "origin/main ref"

plan() {
    g reset -q --hard "$base" || broken "reset for $1"
    printf 'DRIFT\n' >> "$r/$1" || broken "edit $1"
    g commit -qam "fix: $1" || broken "commit $1"
    (cd "$r" && env -u HIMMEL_FAST_LOCAL_CLOSURE -u HIMMEL_SUITES_LOCAL HOME="$w/fixhome" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 HIMMEL_SUITE_LEDGER="$w/fixhome/ledger" bash "$r/scripts/cr/impacted-suites.sh" --plan "$base..HEAD") > "$2" 2>&1
}
ran() {
    grep -q '^impacted-suites: plan ' "$1" || { cat "$1"; broken "$2: no plan summary line"; } # read-sink-ok: $1 is always the driver's own plan output under its mktemp dir
    if grep -q 'FAST-LOCAL UNAVAILABLE' "$1"; then cat "$1"; broken "$2: the fast-local class was unavailable"; fi
}
fail=""
echo '$ impacted-suites.sh --plan (edit plain/data.txt, which the page-drift check reads)'
plan plain/data.txt "$w/plan1"; rc=$?
[ "$rc" -eq 0 ] || { cat "$w/plan1"; broken "impacted-suites.sh --plan exited $rc on the data.txt range"; }
ran "$w/plan1" 'data.txt range'
grep -E '^(LOCAL|LOCAL-FAST|CI) ' "$w/plan1"
if grep -q '^LOCAL-FAST scripts/docs/test-workflow-page-drift\.sh ' "$w/plan1"; then
    echo 'ok    the whole-tree check CI selects is planned LOCAL-FAST, so pre-push runs it'
elif grep -qx 'CI scripts/docs/test-workflow-page-drift\.sh' "$w/plan1"; then
    echo 'fails the whole-tree check CI selects is left to CI'
    fail="the listed whole-tree check was left to CI"
else
    broken "the page-drift stub was not selected at all on the data.txt range"
fi
echo '$ impacted-suites.sh --plan (edit plain/other.txt, which no check reads)'
plan plain/other.txt "$w/plan2"; rc=$?
[ "$rc" -eq 0 ] || { cat "$w/plan2"; broken "impacted-suites.sh --plan exited $rc on the other.txt range"; }
ran "$w/plan2" 'other.txt range'
grep -E '^(LOCAL|LOCAL-FAST|CI) |^impacted-suites: plan ' "$w/plan2"
grep -q -e '^LOCAL-FAST ' -e 'scripts/docs/test-workflow-page-drift\.sh' "$w/plan2"; grc=$?
if [ "$grc" -eq 0 ]; then
    echo 'fails a listed check CI does not select was planned anyway'
    fail="${fail:-a listed check ran for a range CI does not select it for}"
elif [ "$grc" -eq 1 ]; then
    echo 'ok    a listed check CI does not select stays out of the plan'
else
    broken "reading the other.txt plan failed (grep exit $grc)"
fi
if [ -z "$fail" ]; then echo 'EVIDENCE-CLAIM holds'; exit 0; fi
echo "EVIDENCE-CLAIM fails: $fail"
exit 1
