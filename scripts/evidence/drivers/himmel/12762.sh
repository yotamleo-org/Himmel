#!/usr/bin/env bash
# evidence: on a trust-path diff, impacted-suites.sh --fast-local runs the static floor and a broken invariant exits 1.
# not-shown: the real floor suites' own assertions, and the .github/workflows/ci.yml fail-fast jobs
set -u
unset HIMMEL_FAST_LOCAL_CLOSURE

repo="${EVIDENCE_REPO:-$PWD}"
[ -f "$repo/scripts/cr/impacted-suites.sh" ] || { echo "setup: no impacted-suites.sh under the repo"; exit 2; }
export HIMMEL_TMP_ROOT="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}"
. "$repo/scripts/lib/himmel-tmp.sh" || { echo "setup: no scripts/lib/himmel-tmp.sh"; exit 2; }
work="$(himmel_tmp_mkdir run)" || { echo "setup: no disk temp root"; exit 2; }
trap 'rm -rf "$work"' EXIT
fx="$work/repo"
mkdir -p "$fx/scripts/handover" "$fx/scripts/parity" "$fx/fixture-trust" "$work/home" "$work/state" || exit 2
cp -R "$repo/scripts/ci" "$repo/scripts/cr" "$repo/scripts/lib" "$fx/scripts/" || exit 2
cp "$repo/scripts/handover/suite-coverage.sh" "$fx/scripts/handover/" || exit 2
find "$fx/scripts" -name 'test-*.sh' -exec rm -f {} + || exit 2
printf '^fixture-trust/' > "$fx/scripts/ci/ci-trust-paths.txt"
: > "$fx/scripts/ci/tree-invariant-suites.txt"
: > "$fx/scripts/ci/suite-tiers.tsv"
printf '#!/usr/bin/env bash\n! grep -q VIOLATION fixture-trust/rule.txt\n' > "$fx/scripts/parity/test-ws5-invariants.sh"
printf 'scripts/parity/test-ws5-invariants.sh\t1\n' > "$fx/scripts/ci/suite-durations.tsv"
printf 'ok\n' > "$fx/fixture-trust/rule.txt"
for d in templates marketplace packaging; do mkdir "$fx/$d" && : > "$fx/$d/.gitkeep" || exit 2; done

g() { git -C "$fx" -c user.email=ev -c user.name=Fixture -c commit.gpgsign=false "$@"; }
git init -q "$fx" && g add -A && g commit -qm 'chore: fixture base' || exit 2
base="$(git -C "$fx" rev-parse HEAD)" || exit 2
git -C "$fx" update-ref refs/remotes/origin/main "$base" || exit 2
printf 'VIOLATION\n' >> "$fx/fixture-trust/rule.txt"
g commit -qam 'fix: plant an invariant failure' || exit 2

out="$(cd "$fx" && HOME="$work/home" HIMMEL_TEST_FIXTURE=1 HIMMEL_WORKER=1 HIMMEL_SUITE_LEDGER="$work/ledger" \
    bash "$fx/scripts/cr/impacted-suites.sh" --fast-local "$base..HEAD" --state-dir "$work/state" --lock-dir "$work/mutex" 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^FAST-LOCAL (SELECTION|SUMMARY)'
printf '%s\n' "$out" | awk '$1 == "fail" { print $1, $2, $3 }'
echo "--fast-local exit: $rc"

case "$out" in
    *'FAST-LOCAL SELECTION FULL'*) ;;
    *) printf '%s\n' "$out"; echo "setup: the fixture did not select the full corpus"; exit 2 ;;
esac
if [ "$rc" -eq 1 ] && grep -q '^FAST-LOCAL SUMMARY: pass=0 fail=1 ' <<< "$out"; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
if [ "$rc" -eq 0 ] && grep -q '^FAST-LOCAL SUMMARY: pass=0 fail=0 ' <<< "$out"; then
    echo "EVIDENCE-CLAIM fails: no suite ran and the planted failure passed"
    exit 1
fi
printf '%s\n' "$out"
echo "setup: unexpected --fast-local outcome"
exit 2
