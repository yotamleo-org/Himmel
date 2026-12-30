#!/usr/bin/env bash
# evidence: a red whole-tree scan that the branch's own selection leaves out stops the final check, and the check names it
# verify: fix
# mutate: scripts/cr/pr-check-prepublish.sh::    final_scans || return 1
# not-shown: the rest of the final check, the real suite runner and its sandbox (https://github.com/containers/bubblewrap), a stand-in runs the listed scripts; the real scans and their times, off-box runs and macOS
# shellcheck disable=SC2015,SC2034,SC2329
set -u

ROOT="${EVIDENCE_REPO:-$PWD}"
no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
work="$(mktemp -d "${TMPDIR:?}/ev-13345.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
export HOME="$work/home"
mkdir -p "$HOME" "$work/anchor/cr" "$work/repo/scripts/ci" "$work/repo/scripts/t" "$work/tmp" || setup "no demo repository"
step="$ROOT/scripts/cr/pr-check-prepublish.sh"
for f in station_runner shell_batch scan_list scans_passed final_scans reuse suites; do sed -n "/^$f() {\$/,/^}\$/p" "$step"; done > "$work/step.sh"
grep '^latest_receipts() {' "$step" >> "$work/step.sh" || setup "the final check has no receipt reader"
grep -q '^suites() {$' "$work/step.sh" || setup "the final check has no suite step"

cat > "$work/anchor/cr/impacted-suites.sh" <<'IMPACT'
case "$1" in --plan) echo 'impacted-suites: plan 0 fast-local' ;; esac
IMPACT
cat > "$work/repo/scripts/ci/run-shell-tests.sh" <<'RUNNER'
while [ $# -gt 0 ]; do
    case "$1" in --only-list) list=$2; shift ;; esac
    shift
done
while IFS= read -r s; do
    if bash "$s" > /dev/null 2>&1; then echo "[PASS] $s (0s)"; else echo "[FAIL] $s (rc=1, 0s)"; fi
done < "$list"
RUNNER

demo() { git -C "$work/repo" -c user.name=demo -c user.email=demo -c commit.gpgsign=false "$@"; }
git init -q "$work/repo" || setup "no demo git"
printf 'scripts/t/test-scan.sh\trun\t1\n' > "$work/repo/scripts/ci/final-check-scans.txt"

check() {
    echo "exit $1" > "$work/repo/scripts/t/test-scan.sh"
    demo add -A && demo commit -qm "scan $1" && tip=$(demo rev-parse HEAD) || setup "no demo commit"
    rm -rf "$work/tmp" && mkdir "$work/tmp" && : > "$work/receipts" || setup "no scratch"
    (
        cd "$work/repo" || exit 2
        # shellcheck source=/dev/null
        . "$work/step.sh"
        offbox_batch() { :; }
        nonshell_batch() { :; }
        start_phase() { :; }
        anchor=$work/anchor tmp=$work/tmp cert=$work/receipts-cert common=$work branch=topic mb=$tip suite_deferred=0 suite_count=0
        order="" way="" trial=0 fast_place="" here_reason="" store=cr-prepublish
        suites
    ) > "$work/out" 2>&1
}

echo "1. a final check whose one listed scan is green:"
check 0 || { sed 's/^/   | /' "$work/out" | tail -n 5; no "a green scan stopped the check"; }
echo "   | the suite step passed"
echo "2. the same check with that scan red; the branch's selection does not contain it:"
if check 1; then no "a red scan did not stop the check"; fi
grep -q 'whole-tree scan without a pass' "$work/out" || no "the red scan was not named"
grep 'whole-tree scan without a pass' "$work/out" | sed 's|scripts/.*/||; s/^/   | /'
echo "EVIDENCE-CLAIM holds"
