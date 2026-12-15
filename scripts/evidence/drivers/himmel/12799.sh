#!/usr/bin/env bash
# evidence: run-shell-tests.sh runs a suite in its own bwrap sandbox that hides the host HOME, and a small run takes a fast-lane slot past a held machine lock
# not-shown: parallel speedup, the two general slots, a real full-suite run, macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
[ -f "$src/scripts/ci/run-shell-tests.sh" ] || fail "runner missing from the checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-12799.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, under its own TMPDIR
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/scripts" "$w/userhome" "$w/lock" || fail "fixture folders"
echo host-secret >"$w/userhome/canary"
cat >"$w/scripts/test-home.sh" <<'EOF'
[ -e "$HOME/canary" ] && exit 1
: >"$HOME/pollution"
EOF
printf 'pid=%s\nhost=%s\nstarted=%s\nscan=other\n' \
    "$$" "${HOSTNAME:-$(hostname)}" "$(date +%s)" >"$w/lock/owner" || fail "held lock"

unset HIMMEL_SUITE_SLOT_HELD HIMMEL_SUITE_LOCK_HELD SUITE_LOCK_WAIT HIMMEL_TEST_FIXTURE
export SUITE_LOCK=1
export HIMMEL_SUITE_SEMAPHORE_DIR="$w/sem" HIMMEL_TMP_ROOT="${HOME:?}/himmel_tmp"
export HIMMEL_RUNTIME_PREFLIGHT=0 HIMMEL_BATCH_SCOPE=1 SUITE_ROTATE=0
bad=""

echo "== one small suite, general lock held, a canary in the host HOME"
out="$(HOME="$w/userhome" SUITE_LOCK_DIR="$w/lock" SUITE_SLOTS=2 SUITE_SANDBOX=bwrap \
    bash "$src/scripts/ci/run-shell-tests.sh" --scan-repo-of-script "$w/scripts" 2>&1)"; rc=$?
case "$out" in
    *'REFUSED: another run'*) echo "run: refused behind the held lock"; bad="$bad queued-behind-full-run" ;;
    *'[PASS]'*)
        if [ "$rc" -eq 0 ]; then echo "run: completed past the held lock"
        else echo "run: a PASS line but the runner failed"; bad="$bad runner-nonzero-exit"; fi ;;
    *'[FAIL]'*) echo "run: completed, suite saw the host HOME"; bad="$bad host-home-visible" ;;
    *) printf '%s\n' "$out"; bad="$bad runner-did-not-run" ;;
esac
echo "exit $rc"
if [ -e "$w/userhome/pollution" ]; then
    echo "host HOME after the run: polluted"
    bad="$bad host-home-written"
else
    echo "host HOME after the run: untouched"
fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
fail "$bad"
