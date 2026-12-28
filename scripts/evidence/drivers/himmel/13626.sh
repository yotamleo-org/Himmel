#!/usr/bin/env bash
# evidence: a wake-up that arrives late on either side of the archive reader no longer loses or corrupts rows, every row of an archived ledger is read back once and in order
# verify: fix
# mutate: scripts/observability/ledger-archive.mjs::while (Atomics.load(control, 0) === 0) Atomics.wait
# not-shown: the 2M-line row of the ticket, which the archive suite runs (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="${EVIDENCE_REPO:-$PWD}"
. "$src/scripts/lib/timeout-bin.sh" || exit 2
[ -n "$_TIMEOUT_BIN" ] || exit 2
w="$(mktemp -d "${TMPDIR:?}/ev-archive.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/tmp" "$w/t3" || fail "no made-up home"

cat >"$w/read.mjs" <<'EOF'
import { writeFileSync } from 'node:fs';
const [src, dir, side] = process.argv.slice(2);
const { compactLedger, readLogicalLedger } = await import(`${src}/scripts/observability/ledger-archive.mjs`);
const path = `${dir}/${side}.jsonl`;
writeFileSync(path, Array.from({ length: 40000 }, (_, n) => JSON.stringify({ n }) + '\n').join(''), { mode: 0o640 });
const writer = 'scripts/usage/usage-compute.sh';
const id = 'fixture';
const f = { path, id, writer, registry: { ledgers: [{ id, rotation_active: true, default_path: path, writer, format: 'jsonl', rotation: 'key-latest-plus-window-zst' }] } };
compactLedger({ ...f, policyOverride: () => false });
const { wait, notify } = Atomics;
const sleep = () => wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 20);
let late = 0;
Atomics.wait = (control, index, value, timeout) => {
  if (index !== 0) return wait(control, index, value, timeout);
  if (side === 'receiver' && !late && !Atomics.load(control, 0)) { late++; return 'ok'; }
  const woke = wait(control, index, value, timeout);
  if (side === 'sender' && !late && Atomics.load(control, 0) > 0) {
    sleep();
    late += notify(control, 0);
    if (late) sleep();
  }
  return woke;
};
let next = 0;
for (const entry of readLogicalLedger(f)) if (entry.record.n !== next++) throw new Error('rows out of order or wrong');
console.log(late > 0 && next === 40000 ? 'all rows' : `rows ${next}, late wake-ups ${late}`);
EOF

for side in sender receiver; do
  d="$w/$side"
  mkdir -p "$d" || fail "no directory"
  out="$(env HOME="$w/home" TMPDIR="$w/tmp" SQLITE_TMPDIR="$w/tmp" HIMMEL_TMP_ROOT="$w" HIMMEL_TELEMETRY_DB_DIR="$w/store" T3CODE_HOME="$w/t3" HIMMEL_LEDGER_REGISTRY="$w/registry.json" "$_TIMEOUT_BIN" 120 node "$w/read.mjs" "$src" "$d" "$side" 2>"$w/err")" || out="exit $?"
  [ "$out" = "all rows" ] || fail "a late wake-up of the $side loses or corrupts rows"
  echo "ok   a late wake-up of the $side loses nothing"
done
echo "EVIDENCE-CLAIM holds"
