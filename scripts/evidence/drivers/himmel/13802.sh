#!/usr/bin/env bash
# evidence: in one final check the 18 safety suites that passed there are not run a second time by keep-floor, so each runs exactly once
# verify: fix
# mutate: scripts/cr/pr-check-prepublish.sh::    hand_over
# not-shown: the rest of the final check, the real suite runner and its bubblewrap sandbox (https://github.com/containers/bubblewrap), a stand-in runs the listed scripts; the 18 real suites (stand-ins that record their name), off-box runs and macOS
set -u

ROOT="${EVIDENCE_REPO:-$PWD}"
no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
: "${TMPDIR:?}"
# shellcheck source=/dev/null
. "$ROOT/scripts/lib/prim.sh" || setup "no shared library"
work="$(tmpdir)" || setup "no scratch directory"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home"
mkdir -p "$HOME" "$work/repo/scripts/ci" "$work/repo/scripts/lanes" "$work/repo/scripts/lib" "$work/tmp" "$work/kf" || setup "no demo repository"
step="$ROOT/scripts/cr/pr-check-prepublish.sh"
for f in clean station_runner shell_batch hand_over floor_last; do sed -n "/^$f() {\$/,/^}\$/p" "$step"; done > "$work/step.sh"
grep -q '^shell_batch() {$' "$work/step.sh" || setup "the final check has no suite batch"

cp "$ROOT/scripts/lanes/test-keep-floor.sh" "$work/repo/scripts/lanes/keep-floor-real.sh" || setup "no keep-floor"
cp "$ROOT/scripts/lib/git-clean.sh" "$work/repo/scripts/lib/" || setup "no git helper"
{
    cat <<'HEAD'
cd "$(dirname "$0")/../.." || exit 9
. scripts/lanes/keep-floor-real.sh || exit 9
. scripts/lib/git-clean.sh || exit 9
HEAD
    printf 'KF_T=%q\nkf_group2 > keep-floor.out\n' "$work/kf"
} > "$work/repo/scripts/lanes/test-keep-floor.sh"
cat > "$work/repo/scripts/ci/run-shell-tests.sh" <<'RUNNER'
skip=" "
while [ $# -gt 0 ]; do
    case "$1" in --skip-extra) skip="$skip$2 "; shift ;; --only-list) list=$2; shift ;; esac
    shift
done
while IFS= read -r s; do
    case "$skip" in *" $s "*) continue ;; esac
    if bash "$s" > /dev/null 2>&1; then echo "[PASS] $s (0s)"; else echo "[FAIL] $s (rc=1, 0s)"; fi
done < "$list"
RUNNER
suites=()
while IFS= read -r s; do suites+=("$s"); done < <(sed -n '/^KF_G2_SUITES=($/,/^)$/p' "$ROOT/scripts/lanes/test-keep-floor.sh" | sed '1d;$d' | tr -d ' ')
for s in "${suites[@]}"; do
    if ! mkdir -p "$work/repo/${s%/*}" || ! printf 'echo %s >> "%s"\n' "$s" "$work/ran" > "$work/repo/$s"; then setup "no stand-in suite"; fi
done
: > "$work/repo/scripts/ci/suite-tiers.tsv"
printf 'ran\nkeep-floor.out\n' > "$work/repo/.gitignore"
(
    cd "$work/repo" || exit 1
    git init -q -b topic . && git add -A && git -c user.name=demo -c user.email=demo -c commit.gpgsign=false commit -qm demo
) || setup "no demo commit"

(
    cd "$work/repo" || exit 2
    # shellcheck source=/dev/null
    . "$work/step.sh"
    export tmp="$work/tmp" log="$work/receipts" floor=scripts/lanes/test-keep-floor.sh floor_list="" suite_deferred=0 branch=topic
    tip=$(git rev-parse HEAD)
    export common="$work/repo/.git"
    { printf '%s\n' "${suites[@]}"; echo "$floor"; } > "$tmp/local"
    : > "$tmp/passed" && : > "$tmp/fresh" && : > "$tmp/failed" && : > "$tmp/skipped"
    if declare -F floor_last > /dev/null; then floor_last "$tip..$tip"; else shell_batch "$tmp/local" --impacted "$tip..$tip" .; fi
) > "$work/out" 2>&1 || { sed 's/^/   | /' "$work/out" | tail -n 5; no "the suite batch of the check failed"; }

echo "1. one final check: the 18 safety suites and keep-floor are all to run here"
echo "2. what keep-floor said:"
grep -v 'ci.yml' "$work/repo/keep-floor.out" | head -n 4 | sed 's|scripts/.*/||; s/^/   | /' | cut -c1-150
total=$(grep -c . "$work/ran") names=$(sort -u "$work/ran" | grep -c .)
echo "3. runs of the 18 safety suites in this check: $total, of $names different suites"
[ "$names" = 18 ] || no "not all 18 ran"
[ "$total" = 18 ] || no "suites ran a second time"
echo "EVIDENCE-CLAIM holds"
