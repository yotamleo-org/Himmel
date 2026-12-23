#!/usr/bin/env bash
# evidence: the cgroup stage gate passes, aborts and fails on the sampler history, print and precheck refuse unsafe enforce, and a torn ledger line does not hide an abort.
# not-shown: the live systemd units, a real out-of-memory kill, Telegram delivery and the VM rehearsal
# tools: bun
set -u

cli="$PWD/scripts/himmelctl/bin.js"
sampler="$PWD/scripts/station-ops/cgroup-sampler.ts"
[ -f "$cli" ] || { echo "setup: no himmelctl"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
command -v flock >/dev/null 2>&1 || { echo "setup: no flock"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-12721.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""

use() {
    box="$1"
    mkdir -p "$w/$box"
    export HIMMEL_CGROUP_STATE_DIR="$w/$box/state" HIMMEL_CGROUP_SAMPLES="$w/$box/samples.jsonl" HIMMEL_CGROUP_EVENTS_LEDGER="$w/$box/events.jsonl"
}
cg() { node "$cli" cgroup "$@" >"$w/out" 2>&1; }
want() {
    local label="$1" code="$2" got
    shift 2
    cg "$@"
    got=$?
    echo "   $label: exit $got"
    [ "$got" = "$code" ] || bad="$bad $label"
}

if [ ! -f "$sampler" ]; then
    echo "== gate --stage 1a"
    HOME="$w" node "$cli" cgroup gate --stage 1a >"$w/out" 2>&1
    echo "   exit $?"
    echo "   the sampler is absent"
    echo "EVIDENCE-CLAIM fails: no-sampler"
    exit 1
fi

cat >"$w/history.js" <<'JS'
const fs = require('fs');
const [shape, sampleFile, eventFile] = process.argv.slice(2);
const cfg = require(`${process.cwd()}/scripts/station-ops/cgroup/values.json`).class_values.gate;
const now = Date.now();
const at = (ms) => new Date(ms).toISOString();
const step = Math.floor(cfg.max_gap_s * 1000 / 2);
const samples = [];
for (let t = now - cfg.window_s * 1000 + 1000; t < now; t += step) samples.push({ ts: at(t), boot_id: 'b', psi: { memory: { full: 0 } }, groups: { 'himmel-batch.slice': { cgroup_id: 1, current: 1000 } } });
const events = Array.from({ length: cfg.min_scoped }, () => ({ ts: at(now - 60000), cause: 'scoped', unit: 'himmel-batch-suite-1-2.scope', peak_bytes: 1000 }));
if (shape === 'gap') samples.splice(2, 6);
if (shape === 'abort') events.push({ ts: at(Date.now()), cause: 'abort', unit: 'station', reason: 'PSI memory full' });
const jsonl = (rows) => rows.map((r) => `${JSON.stringify(r)}\n`).join('');
fs.writeFileSync(sampleFile, jsonl(samples));
fs.writeFileSync(eventFile, jsonl(events));
JS

rehearsed() {
    cg plan --stage 1a --profile station || return 1
    local sha
    sha="$(sed -n 's/.*"shape_sha": "\([0-9a-f]*\)".*/\1/p' "$w/out")"
    cg record --stage 1a --vm fixture --shape-sha "$sha" --systemd-version 255 --forward-ok true --rollback-ok true
}

echo "== gate and print over three sampler histories"
for shape in pass:0 abort:3 gap:1; do
    use "${shape%:*}"
    rehearsed || bad="$bad no-rehearsal-record"
    node "$w/history.js" "$box" "$HIMMEL_CGROUP_SAMPLES" "$HIMMEL_CGROUP_EVENTS_LEDGER" || { echo "setup: no history"; exit 2; }
    want "gate-$box" "${shape#*:}" gate --stage 1a
    head -n 1 "$w/out" | cut -c1-20
    if [ "$box" = pass ]; then
        want "print-$box" 0 print --stage 1a --step OP-2e
    else
        want "print-$box" 1 print --stage 1a --step OP-2e
        grep -q "REFUSED: gate --stage 1a" "$w/out" || bad="$bad print-$box-reason"
    fi
done

echo "== precheck with no headroom under the new limit"
use pass
printf 'Id=himmel-batch.slice\nMemoryCurrent=999999999999\nMemorySwapCurrent=0\n' >"$w/show.txt"
want precheck-full 1 precheck --stage 1a --show-from "$w/show.txt" himmel-batch.slice
grep -q "^REFUSED: himmel-batch.slice MemoryCurrent" "$w/out" || bad="$bad precheck-reason"

echo "== three hot samples appended after a half-written ledger line"
use torn
rehearsed || bad="$bad no-rehearsal-record"
printf '{"v":1,"ts":"20' >"$HIMMEL_CGROUP_EVENTS_LEDGER"
cat >"$w/tick.ts" <<'TS'
const sampler = await import(process.argv[2]);
const { defaultProbes } = await import(process.argv[2].replace("station-ops/cgroup-sampler.ts", "config-ui/station-pressure.ts"));
const real = defaultProbes();
let t = Date.now() - 120_000;
const probes = { ...real, now: () => t, readText: (p: string) => (p === "/proc/pressure/memory" ? "full avg10=50.00 avg60=0 avg300=0 total=0\n" : real.readText(p)) };
for (let i = 0; i < 3; i++, t += 60_000) sampler.tick({ env: process.env, probes, notify: () => {}, journal: () => "" });
TS
bun "$w/tick.ts" "$sampler" >"$w/tick.log" 2>&1 || { sed -n 1,5p "$w/tick.log"; bad="$bad sampler-failed"; }
want gate-torn 3 gate --stage 1a
head -n 1 "$w/out" | cut -c1-20
if [ -n "$(find "$HIMMEL_CGROUP_EVENTS_LEDGER" -perm 600)" ]; then
    echo "   events ledger mode: 600"
else
    bad="$bad ledger-mode"
fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
