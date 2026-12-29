#!/usr/bin/env bash
# evidence: a suite started by the test runner hears its own interrupt and quit signals, also when several suites run at once or the runner was started with both ignored
# verify: fix
# mutate: scripts/ci/run-shell-tests.sh::_dfl=(perl -e
# not-shown: the sandboxed launch line, which GitHub and the runner's own suite run; this shows the direct one
# not-shown: scripts/ci/test-run-shell-tests.sh, whose own new case carries the same claim
# not-shown: macOS and a host without perl, where the runner behaves as before
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "EVIDENCE-SETUP $1"; exit 2; }

cd "${EVIDENCE_REPO:-.}" || setup "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-10614.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/tree/scripts/t" "$w/home" "$w/tmproot" || setup "fixture folders"
cp -R scripts/ci scripts/lib "$w/tree/scripts/" || setup "fixture copy of the runner"
git init -q "$w/tree" || setup "fixture repo"
for name in one two; do
    cat >"$w/tree/scripts/t/test-$name.sh" <<'EOF' || setup "fixture suite"
#!/usr/bin/env bash
got=""
trap 'got="$got interrupt"' INT
trap 'got="$got quit"' QUIT
kill -s INT $$
kill -s QUIT $$
echo "${got:- nothing}" >"$0.heard"
[ "$got" = " interrupt quit" ]
EOF
done

unset HIMMEL_SUITE_HOST_LOCK_HELD HIMMEL_SUITE_LOCK_HELD HIMMEL_SUITE_SLOT_HELD SUITE_PARALLEL_DENY SUITE_TIMEOUT SUITE_TIER_MODE SUITE_CHANGED_SINCE GITHUB_ACTIONS HIMMEL_CANARY_HOME
export HOME="$w/home"
export HIMMEL_TEST_FIXTURE="1"
export HIMMEL_TMP_ROOT="$w/tmproot"
export SUITE_SANDBOX="off"
export SUITE_SLOTS="1"
export HIMMEL_SUITE_SEMAPHORE_DIR="$w/sem"
export SUITE_LOCK_DIR="$w/lock"
export SUITE_HOST_LOCK="$w/host"

bad=0
run() {
    local label="$1" jobs="$2" rc name
    rm -f "$w"/tree/scripts/t/*.heard
    (
        cd "$w/tree" || exit 125
        [ "$3" = ignored ] && trap '' INT QUIT
        SUITE_JOBS="$jobs" exec bash scripts/ci/run-shell-tests.sh scripts/t
    ) >"$w/out" 2>&1
    rc=$?
    echo "$label: the runner ended with $rc"
    for name in one two; do
        echo "  suite $name heard:$(cat "$w/tree/scripts/t/test-$name.sh.heard" 2>/dev/null || echo ' nothing, it did not run')"
    done
    [ "$rc" -eq 0 ] || bad=1
}
run "two suites at once" 2 normal
run "one at a time, runner started with both signals ignored" 1 ignored

[ "$bad" -eq 0 ] || fail "a suite did not hear its own signals"
echo "EVIDENCE-CLAIM holds"
