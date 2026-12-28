#!/usr/bin/env bash
# evidence: a second open of the state database in one process keeps the first connection's locks, so another process cannot cut the shared file under the reader, and a linked database file is still refused
# verify: fix
# mutate: scripts/state/db.mjs::st.isSymbolicLink()) throw contain(`${dbPath
# not-shown: the early-exit message printed by the shadow suite (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
abort() { echo "Cannot run the database check: $1" >&2; exit 2; }

src="${EVIDENCE_REPO:-$PWD}"
w="$(mktemp -d "${TMPDIR:?}/ev-state.XXXXXX")" || abort "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat >"$w/cut.py" <<'EOF'
import fcntl, os, sys
fd = os.open(sys.argv[1], os.O_RDWR)
try:
    fcntl.lockf(fd, fcntl.LOCK_EX | fcntl.LOCK_NB, 1, 128, 0)
except (BlockingIOError, PermissionError):
    print("held")
else:
    os.ftruncate(fd, 3)
    print("cut")
EOF
cat >"$w/open.mjs" <<'EOF'
import fs from 'node:fs';
import { spawnSync } from 'node:child_process';
const [src, dir] = process.argv.slice(2);
const M = await import(`${src}/scripts/state/db.mjs`);
const p = `${dir}/x.db`;
const db = M.openWriter(p, { create: true });
db.exec('CREATE TABLE t(x); INSERT INTO t VALUES (1)');
const second = M.openWriter(p);
const r = spawnSync('python3', ['-I', `${dir}/cut.py`, `${p}-shm`], { encoding: 'utf8' });
if (r.status !== 0) throw new Error('lock probe failed');
// Reading after a cut can kill this process with SIGBUS. Record the result first.
fs.writeSync(1, `lock ${r.stdout.trim()}\n`);
console.log(`rows ${second.prepare('SELECT count(*) c FROM t').get().c}`);
fs.symlinkSync(p, `${dir}/link.db`);
try { M.openReader(`${dir}/link.db`); console.log('link opened'); } catch (e) { console.log(`link refused: ${e.message}`); }
EOF

node "$w/open.mjs" "$src" "$w" >"$w/out" 2>"$w/err"
rc=$?
grep -qx 'lock cut' "$w/out" && fail "another process got the lock after the second open and cut the shared file (exit $rc)"
if ! grep -qx 'lock held' "$w/out"; then
    grep -q 'No such built-in module: node:sqlite' "$w/err" && abort "node:sqlite is unavailable in $(node --version)"
    abort "no lock result (exit $rc)"
fi
grep -qx 'rows 1' "$w/out" || fail "the reader did not survive (exit $rc)"
[ "$rc" = 0 ] || abort "the link check did not finish (exit $rc)"
echo "ok   the locks stay held after a second open, and the reader reads on"
grep -q '^link refused: .*ELOOP' "$w/out" || fail "a linked database file is not refused as a link"
echo "ok   a linked database file is refused"
echo "EVIDENCE-CLAIM holds"
