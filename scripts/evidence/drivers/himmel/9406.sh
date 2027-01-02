#!/usr/bin/env bash
# evidence: the new suite part is planned on a PR, its parent suite refuses an unknown part, and the shard ledger carries a row for each of the six parts of the next-dispatchable suite, at least 500 s together.
# verify: fix
# mutate: scripts/ci/suite-durations.tsv::scripts/handover/chief-kit/test-next-dispatchable.sh
# not-shown: the suites' own rows, which take minutes and run under quiet-run in the PR proof, and the shard wall times, which only a CI run measures (https://docs.github.com/en/actions)
set -u

kit=scripts/handover/chief-kit
b=scripts/cr/test-impacted-suites-b.sh
row=$(awk -F'\t' -v s="$kit/test-next-dispatchable" '$1 == s ".sh" || (index($1, s "-") == 1 && substr($1, length(s) + 2) ~ /^[b-f]\.sh$/) { n += $2; c++ } END { if (c == 6) print n }' scripts/ci/suite-durations.tsv)
if [ ! -f "$b" ]; then
    echo "EVIDENCE-CLAIM fails: split-suite-absent"
    exit 1
fi

w="$(mktemp -d "${TMPDIR:?}/ev-9406.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
env SUITE_TIER_MODE=pr bash scripts/ci/run-shell-tests.sh --list >"$w/plan" || { echo "setup: the runner --list failed"; exit 2; }
bad=""

echo "== the new suite is in the PR plan"
line=$(awk -v b="$b" 'index($0, b)' "$w/plan")
case "$line" in
"") bad="$bad absent:$b" ;;
*SKIP*) bad="$bad skipped:$b" ;;
*) echo "   $b runs" ;;
esac

echo "== the wrapper runs its part and the parent refuses an unknown part"
wraps() { grep -qxF "exec bash \"\$(dirname \"\$0\")/$2\" --part $3" "$1"; }
wraps "$b" test-impacted-suites.sh b || bad="$bad impacted-b-wrapper"
sed 's/test-impacted/old-test-impacted/' "$b" >"$w/old-b.sh"
if wraps "$w/old-b.sh" test-impacted-suites.sh b; then bad="$bad prefixed-parent-accepted"; else echo "   a prefixed parent name is refused"; fi
suite=scripts/cr/test-impacted-suites.sh
bash "$suite" --part z >"$w/z.out" 2>&1
rc=$?
if [ "$rc" -eq 2 ]; then echo "   $suite exit 2"; else bad="$bad part-z-rc$rc:$suite"; fi

echo "== the shard ledger row"
echo "   test-next-dispatchable.sh and its parts ${row:-none}"
[ "${row:-0}" -ge 500 ] || bad="$bad ledger-row-${row:-none}"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
