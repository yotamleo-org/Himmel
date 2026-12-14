#!/usr/bin/env bash
# evidence: a suite run through quiet-run.sh enters the batch scope on an armed host, the runner test fixture keeps synthetic rows out of the caller's cgroup ledger, and the worker and cronie caps are raised.
# not-shown: the live systemd units, a real scope or out-of-memory kill, the live ledger and the VM rehearsal
set -u

repo="$PWD"
[ -f "$repo/scripts/quiet-run.sh" ] || { echo "setup: no quiet-run.sh"; exit 2; }
command -v git >/dev/null 2>&1 || { echo "setup: no git"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-12722.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""

echo "== quiet-run.sh suite on an armed host (cgroup-run.sh stubbed)"
t="$w/tree"
mkdir -p "$t/lib" "$t/ci" "$w/home"
git -C "$t" init -q || { echo "setup: git init failed"; exit 2; }
cp "$repo/scripts/quiet-run.sh" "$t/"
cp "$repo"/scripts/lib/{suite-semaphore.sh,proc-tree.sh,chokepoint-seam-guard.sh,himmel-tmp.sh} "$t/lib/"
cp "$repo/scripts/ci/suite-ledger.sh" "$t/ci/"
cat >"$t/lib/cgroup-run.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" != --armed ] || { [ -z "${HIMMEL_BATCH_SCOPE:-}" ]; exit $?; }
shift 3
HIMMEL_BATCH_SCOPE=1 exec "$@"
STUB
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\necho "batch-scope=${HIMMEL_BATCH_SCOPE:-none}" >"$PROBE_OUT"\n' >"$t/test-probe.sh"
(
    cd "$t" || exit 2
    unset HIMMEL_BATCH_SCOPE HIMMEL_SUITE_SLOT_HELD SUITE_LOCK_WAIT
    export HOME="$w/home" PROBE_OUT="$w/probe" HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SEMAPHORE_DIR="$w/sem" HIMMEL_SUITE_LEDGER="$w/suites.jsonl"
    export HIMMEL_TMP_ROOT="$w/tmproot"
    bash quiet-run.sh suite -- bash test-probe.sh >"$w/qr.out" 2>&1
) || bad="$bad suite-failed"
probe="$(cat "$w/probe" 2>/dev/null)"
echo "   the suite saw: ${probe:-nothing}"
[ "$probe" = batch-scope=1 ] || bad="$bad suite-not-scoped"

echo "== the runner test fixture with a caller ledger set"
: >"$w/live.jsonl"
iso="$(
    export HIMMEL_CGROUP_EVENTS_LEDGER="$w/live.jsonl"
    unset HIMMEL_BATCH_SCOPE
    bash -c '. "$1"; case "$HIMMEL_CGROUP_EVENTS_LEDGER" in "$SUITE_LOCK_SANDBOX"/*) echo sandboxed ;; *) echo caller-ledger ;; esac' \
        _ "$repo/scripts/ci/run-shell-tests-fixture.sh" 2>&1
)"
echo "   fixture ledger: $iso"
[ "$iso" = sandboxed ] || bad="$bad ledger-not-isolated"

echo "== caps in values.json"
# shellcheck disable=SC2016
caps="$(node -e '
const v = require(process.argv[1]);
const g = 1024 ** 3, w = v.class_values.worker, c = v.profiles.station.values["OP-7"]["cronie.service"];
console.log(`worker ${w.MemoryHigh / g}G/${w.MemoryMax / g}G cronie ${c.MemoryHigh}/${c.MemoryMax}/${c.MemorySwapMax}`);
' "$repo/scripts/station-ops/cgroup/values.json")"
echo "   $caps"
[ "$caps" = "worker 12G/16G cronie 12G/16G/4G" ] || bad="$bad caps"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
