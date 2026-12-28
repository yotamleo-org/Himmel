#!/usr/bin/env bash
# evidence: The speed test of the "is there anything new" check of the usage records passes on a machine whose clock shows every step 20 times slower, and fails when a table scan is put into that check.
# not-shown: a real slow CI runner; see https://github.com/yotamleo-org/Himmel/actions/runs/51448847710/job/158986086890
# verify: fix
# mutate: scripts/telemetry/tests/ingest-t3.test.mjs::assert.ok(gate < GATE_MAX_KEY_READS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
suite=scripts/telemetry/tests/ingest-t3.test.mjs
[ -f "$suite" ] || fail "no T3 ingest suite at this ref"

d="$(mktemp -d "${TMPDIR:?}/13415.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
export HIMMEL_TMP_ROOT="$d"

cat > "$d/slow.mjs" <<'EOF'
const now = performance.now.bind(performance);
performance.now = () => now() * 20;
EOF
cat > "$d/scan.mjs" <<'EOF'
import { registerHooks } from 'node:module';
const anchor = 'const anchor = query(db, T3_ANCHOR_SQL, cursor.last_sequence);';
const scan = `db.prepare("SELECT count(*) FROM orchestration_v2_projection_turn_items WHERE +status='running'").get();`;
registerHooks({ load(url, context, next) {
  const loaded = next(url, context);
  if (!url.endsWith('/telemetry/read.mjs')) return loaded;
  const source = String(loaded.source);
  if (!source.includes(anchor)) throw new Error('the check no longer reads its anchor there');
  console.log('scan put into the check');
  return { ...loaded, source: source.replace(anchor, scan + anchor) };
} });
EOF

run() { node --import "$d/$1" --test-name-pattern='lock-free gate' --test-reporter=tap "$suite" 2>&1; }
show() { printf '%s\n' "$1" | grep -E '^(not )?ok |gate|scan put' | head -8; }

echo "1. the clock shows every step 20 times slower"
out="$(run slow.mjs)"; rc=$?
show "$out"
[ "$rc" -eq 0 ] || fail "the test is red on a slowed machine"

echo "2. the check scans the table"
out="$(run scan.mjs)"; rc=$?
show "$out"
case "$out" in *'scan put into the check'*) ;; *) fail "the scan was not put into the check" ;; esac
[ "$rc" -ne 0 ] || fail "the test passes although the check scans the table"
case "$out" in *'the gate took as long as'*) ;; *) fail "the test is red for another reason than the check's speed" ;; esac
echo "EVIDENCE-CLAIM holds"
