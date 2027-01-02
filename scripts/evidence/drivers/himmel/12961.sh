#!/usr/bin/env bash
# evidence: test-status-drift.sh is split into four parts that the PR-tier plan runs, each part rejects an unknown part name, and every part has its own guarded rows.
# mutate: scripts/handover/chief-kit/test-status-drift-b.sh::exec bash "$(dirname "$0")/test-status-drift.sh" --part b
# not-shown: the suites' own rows, which take minutes and run under quiet-run in the PR proof
set -u

kit=scripts/handover/chief-kit
pre=""
base=test-status-drift
for p in b c d; do
    [ -f "$kit/$base-$p.sh" ] || pre="$pre $base-$p-absent"
done
grep -q -- '--part' "$kit/$base.sh" || pre="$pre $base-no-part"
if [ -n "$pre" ]; then
    echo "EVIDENCE-CLAIM fails:$pre"
    exit 1
fi

w="$(mktemp -d "${TMPDIR:?}/ev-12961.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
[ -f scripts/ci/run-shell-tests.sh ] || { echo "setup: run-shell-tests.sh is absent"; exit 2; }
env SUITE_TIER_MODE=pr bash scripts/ci/run-shell-tests.sh --list >"$w/plan" || { echo "setup: the runner --list failed"; exit 2; }
bad=""

echo "== $base: four suites in the PR plan, none skipped"
for sfx in "" -b -c -d; do
    suite="$kit/$base$sfx.sh"
    line=$(grep -F "$suite" "$w/plan" || true)
    if [ -z "$line" ]; then
        bad="$bad $base$sfx-absent"
    elif grep -qi 'skip' <<<"$line"; then
        bad="$bad $base$sfx-skipped"
    else
        echo "   $base$sfx runs"
    fi
done

echo "== $base: an unknown part is refused before any row runs"
bash "$kit/$base.sh" --part z >"$w/z.out" 2>&1
rc=$?
if [ "$rc" -eq 2 ] && grep -q 'takes a, b, c or d' "$w/z.out"; then
    echo "   exit 2"
else
    bad="$bad $base-part-z-rc$rc"
fi

echo "== $base: each wrapper runs its own part and each part has guarded rows"
for p in b c d; do
    grep -qE "$base\.sh\" --part $p\$" "$kit/$base-$p.sh" || bad="$bad $base-$p-wrapper"
done
for p in a b c d; do
    n=$(grep -c "^if _part $p; then\$" "$kit/$base.sh")
    [ "$n" -ge 1 ] || bad="$bad $base-part-$p-empty"
done
echo "   wrappers and guards present"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
