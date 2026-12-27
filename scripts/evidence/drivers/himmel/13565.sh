#!/usr/bin/env bash
# evidence: keep-floor runs a safety suite that is in quarantine itself, although the CI matrix lists it, and with none in quarantine runs none of them again
# verify: fix
# mutate: scripts/cr/pr-check-prepublish.sh::    hand_over
# not-shown: GitHub Actions and its shard matrix (https://docs.github.com/en/actions), a stand-in runner answers the plan here; the rest of the final check; the 18 real suites (stand-ins that record their name) and macOS
set -u

ROOT="${EVIDENCE_REPO:-$PWD}"
no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
: "${TMPDIR:?}"
# shellcheck source=/dev/null
. "$ROOT/scripts/lib/prim.sh" || setup "no shared library"
work="$(tmpdir)" || setup "no scratch directory"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/scripts/ci" "$work/repo/.github/workflows" "$work/t" || setup "no demo repository"
printf '  lanes-and-trust-suites:\n' > "$work/repo/.github/workflows/ci.yml"
printf 'cat plan\n' > "$work/repo/scripts/ci/run-shell-tests.sh"
echo 'mode full' > "$work/manifest"
step="$ROOT/scripts/cr/pr-check-prepublish.sh"
for f in clean hand_over floor_last; do sed -n "/^$f() {\$/,/^}\$/p" "$step"; done > "$work/step.sh" || setup "no final check"

group2() (
    set +u
    # shellcheck source=/dev/null
    . "$ROOT/scripts/lanes/test-keep-floor.sh" || exit 2
    export KF_REPO="$work/repo" KF_T="$work/t"
    for s in "${KF_G2_SUITES[@]}"; do
        mkdir -p "$KF_REPO/${s%/*}" && printf 'echo %s >> "%s"\n' "$s" "$work/ran" > "$KF_REPO/$s"
    done
    printf '[RUN ] %s\n' "${KF_G2_SUITES[@]}" > "$KF_REPO/plan"
    : > "$KF_REPO/scripts/ci/suite-tiers.tsv"
    [ "$1" = none ] || printf '%s\tquarantine\tdemo\n' "${KF_G2_SUITES[9]}" > "$KF_REPO/scripts/ci/suite-tiers.tsv"
    : > "$work/ran"
    KEEP_FLOOR_GROUP2=names KEEP_FLOOR_MANIFEST="$work/manifest" kf_group2
)

echo "1. one of the 18 is in quarantine; the CI plan still lists it"
out=$(group2 one)
printf '%s\n' "$out" | sed 's|scripts/.*/||; s/^/   | /' | cut -c1-150
echo "   suites run by keep-floor itself:"
sed 's|.*/||; s/^/   | /' "$work/ran"
[ "$(cat "$work/ran")" = scripts/cr/test-blast-scope.sh ] || no "the quarantined suite was counted as covered"
echo "2. none is in quarantine"
out=$(group2 none) || no "the all-covered check failed"
grep -qF 'group 2 all 18 named suites exist' <<< "$out" || no "the check did not confirm full coverage"
printf '%s\n' "$out" | sed 's|scripts/.*/||; s/^/   | /' | cut -c1-150
[ ! -s "$work/ran" ] || no "a suite without quarantine ran again"

printf '%s\tquarantine\tdemo\n' scripts/cr/test-blast-scope.sh > "$work/repo/scripts/ci/suite-tiers.tsv"
printf 'ran\nplan\n' > "$work/repo/.gitignore"
(
    cd "$work/repo" || exit 1
    git init -q -b topic . && git add -A && git -c user.name=demo -c user.email=demo -c commit.gpgsign=false commit -qm demo
) || setup "no demo commit"
cat > "$work/batch.sh" <<'BATCH'
shell_batch() {
    [ "$1" = "$tmp/local-floor" ] || return 0
    KF_REPO=$work/repo KF_T=$work/t KEEP_FLOOR_PASSED=$floor_list KEEP_FLOOR_PASSED_RUN=${floor_list##*.} kf_group2 > /dev/null
}
BATCH
: > "$work/ran"
(
    cd "$work/repo" || exit 2
    set +u
    # shellcheck source=/dev/null
    . "$work/step.sh" && . "$ROOT/scripts/lanes/test-keep-floor.sh" && . "$ROOT/scripts/lib/git-clean.sh" || exit 2
    export tmp="$work/t" floor=scripts/lanes/test-keep-floor.sh floor_list="" suite_deferred=0 branch=topic
    tip=$(git rev-parse HEAD)
    export common="$work/repo/.git"
    printf '%s\n' "${KF_G2_SUITES[@]}" > "$tmp/fresh"
    printf '%s\n' "$floor" > "$tmp/local"
    . "$work/batch.sh" || exit 2
    floor_last "$tip..$tip"
) > "$work/out" 2>&1
echo "3. one final check in which all 18 passed, one of them in quarantine; run again by keep-floor:"
echo "   | suites run again: $(grep -c . "$work/ran")"
[ "$(cat "$work/ran")" = scripts/cr/test-blast-scope.sh ] || no "the final check did not run exactly the quarantined suite again"
echo "EVIDENCE-CLAIM holds"
