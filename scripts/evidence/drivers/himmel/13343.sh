#!/usr/bin/env bash
# evidence: A shell-suite run with one job that is stopped with TERM leaves neither the running suite nor its children alive, including a child in a process group of its own.
# verify: fix
# mutate: scripts/ci/run-shell-tests.sh::got[pid[i]] = 1; want[pid[i]] = 1
# not-shown: INT, HUP, several jobs, the lock and the slot; a child in its own process group under several jobs; Git Bash on Windows, whose ps has no -o (https://cygwin.com/cygwin-ug-net/ps.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/13343.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib

alive() { local s; s=$(ps -o stat= -p "$1" 2>/dev/null) || return 1; case "$s" in ''|*Z*) return 1 ;; esac; }
cleanup() {
    local f
    for f in "$w"/pid.*; do [ ! -e "$f" ] || kill -KILL "$(cat "$f")" 2>/dev/null; done
    rm -rf "$w"
}
trap cleanup EXIT

mkdir -p "$w/tree/scripts/t" "$w/home" || fail "fixture folders"
cp -R scripts/ci scripts/lib "$w/tree/scripts/" || fail "fixture copy of the runner"
cat >"$w/tree/scripts/t/test-long.sh" <<EOF
#!/usr/bin/env bash
echo \$\$ > "$w/pid.suite"
sleep 600 & echo \$! > "$w/pid.child"
set -m
sleep 600 & echo \$! > "$w/pid.own-group-child"
set +m
: > "$w/ready"
wait
EOF

cat >"$w/run.sh" <<'EOF'
cd "$1/tree" || exit 9
unset HIMMEL_SUITE_HOST_LOCK_HELD HIMMEL_SUITE_LOCK_HELD HIMMEL_SUITE_SLOT_HELD SUITE_PARALLEL_DENY SUITE_TIMEOUT SUITE_TIER_MODE SUITE_CHANGED_SINCE GITHUB_ACTIONS HIMMEL_CANARY_HOME
export HOME="$1/home" HIMMEL_TEST_FIXTURE=1 HIMMEL_TMP_ROOT="$1/tmproot" SUITE_SANDBOX=off SUITE_JOBS=1 SUITE_SLOTS=1
export HIMMEL_SUITE_SEMAPHORE_DIR="$1/sem" SUITE_LOCK_DIR="$1/lock" SUITE_HOST_LOCK="$1/host"
echo $$ > "$1/runner"
exec bash scripts/ci/run-shell-tests.sh scripts/t
EOF

set -m
bash "$w/run.sh" "$w" >"$w/out" 2>&1 &
job=$!
set +m
i=0
while [ ! -e "$w/ready" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
[ -e "$w/ready" ] || { tail -n 8 "$w/out"; fail "the suite never started"; }

kill -TERM "$(cat "$w/runner")" || fail "the runner was already gone"
wait "$job" 2>/dev/null
rc=$?
echo "runner exit after TERM: $rc"

live=""
for f in "$w"/pid.*; do
    i=0
    while alive "$(cat "$f")" && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
    ! alive "$(cat "$f")" || live="$live ${f##*/pid.}"
done
echo "still alive:${live:- none}"

[ "$rc" -eq 143 ] || fail "the exit code of a stopped run changed"
[ -z "$live" ] || fail "a stopped one-job run left processes behind:$live"
echo "EVIDENCE-CLAIM holds"
