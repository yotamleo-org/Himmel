#!/usr/bin/env bash
# verify: feature
# evidence: the storage foundation creates himmel-state.db, review.db and himmel-telemetry.db from the canonical plus staged spec schemas (the default openers read the canonical ones alone) in WAL with foreign keys on and each database's busy_timeout; all three pass integrity_check with no foreign-key violation, refuse an orphan row, re-open without migrating again, open read-only without writing, and share no table but their own meta and imports
# mutate: scripts/lib/sqlite-store.mjs::db.exec('PRAGMA journal_mode = WAL');
# not-shown: any live station database or caller, schema activation, migrate-all.sh, cutovers, imports, and the Bun binding (https://bun.sh/docs/api/sqlite), which the suite runs and this driver does not
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

[ -f scripts/lib/sqlite-store.mjs ] || fail "there is no storage opener at scripts/lib/sqlite-store.mjs"
command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT

echo "create the three databases, then re-open, verify and probe each one"
out="$(node --input-type=module - "$PWD/scripts/lib/sqlite-store.mjs" "$w" <<'JS' 2>&1
import { pathToFileURL } from 'node:url';
import { join } from 'node:path';
import { mkdirSync, writeFileSync } from 'node:fs';
const [store, dir] = process.argv.slice(2);
const { SCHEMAS, openStore, migrate, migrations, verifyStore } = await import(pathToFileURL(store).href);
const standIn = join(dir, 'authority');
mkdirSync(standIn);
writeFileSync(join(standIn, '002-authority.sql'), '-- writer_min_version: 2\n-- min_reader: 2\n-- min_writer: 2\n');
const dirsOf = (s) => [...SCHEMAS[s].dirs, `storage/schema-staged/${s}`, ...(s === 'state' ? [standIn] : [])];
const files = { state: 'himmel-state.db', review: 'review.db', telemetry: 'himmel-telemetry.db' };
const one = (db, sql) => Object.values(db.prepare(sql).get())[0];
const names = {};
for (const [schema, file] of Object.entries(files)) {
  const dirs = dirsOf(schema);
  console.log(`${file} default-opener versions=[${migrations(schema).map((m) => m.n)}]`);
  const db = openStore(join(dir, file), { schema, mode: 'create', dirs });
  db.close();
  const again = openStore(join(dir, file), { schema, mode: 'create', dirs });
  names[schema] = again.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'").all().map((r) => r.name);
  const v = verifyStore(again);
  let orphan = 'none';
  try {
    if (schema === 'state') again.exec("INSERT INTO imports(store, epoch, source_sha256, rows, equal, archive, station, at, kind, event_id) VALUES ('owed:b', 1, 'none', 0, 1, 'none', 'st', 'now', 'empty', 999)");
    if (schema === 'telemetry') again.exec("INSERT INTO hook_run_members(run_id, ord) VALUES (999, 0)");
    if (schema === 'review') again.exec("INSERT INTO round_history_heads(history_id, ord, head) VALUES (999, 0, '0000000000000000000000000000000000000000')");
    orphan = 'accepted';
  } catch (e) { orphan = /FOREIGN KEY/.test(e.message) ? 'refused-fk' : /CHECK/.test(e.message) ? 'refused-check' : `error ${e.message}`; }
  console.log(`${file} tables=${names[schema].length} journal=${one(again, 'PRAGMA journal_mode')} foreign_keys=${one(again, 'PRAGMA foreign_keys')} busy_timeout=${one(again, 'PRAGMA busy_timeout')} version=${one(again, 'PRAGMA user_version')} integrity=${v.integrity.join(',')} fk_violations=${v.foreignKeyViolations.length} orphan=${orphan} reapplied=${migrate(again, schema, dirs).length}`);
  again.close();
  const ro = openStore(join(dir, file), { schema, mode: 'read', dirs: dirsOf(schema) });
  let write = 'accepted';
  try { ro.exec("INSERT INTO meta(key, value) VALUES ('probe', 'x')"); } catch { write = 'refused'; }
  console.log(`${file} read-only query_only=${one(ro, 'PRAGMA query_only')} integrity=${verifyStore(ro).ok ? 'ok' : 'bad'} write=${write}`);
  ro.close();
}
const shared = (a, b) => names[a].filter((t) => names[b].includes(t) && t !== 'meta' && t !== 'imports');
console.log(`shared-mutable state/review=[${shared('state', 'review')}] state/telemetry=[${shared('state', 'telemetry')}] review/telemetry=[${shared('review', 'telemetry')}]`);
JS
)"; rc=$?
printf '%s\n' "$out" | sed "s|$w/||g" | sed 's/^/  /'
[ "$rc" = 0 ] || fail "the probe exited $rc"

expect() { printf '%s\n' "$out" | grep -qF -- "$1" || fail "$2"; }
expect "himmel-state.db tables=39 journal=wal foreign_keys=1 busy_timeout=10000 version=5 integrity=ok fk_violations=0 orphan=refused-fk reapplied=0" "himmel-state.db is not as the spec sets it"
expect "review.db tables=11 journal=wal foreign_keys=1 busy_timeout=5000 version=2 integrity=ok fk_violations=0 orphan=refused-fk reapplied=0" "review.db is not as the spec sets it"
expect "himmel-telemetry.db tables=35 journal=wal foreign_keys=1 busy_timeout=3000 version=9 integrity=ok fk_violations=0 orphan=refused-fk reapplied=0" "himmel-telemetry.db is not as the spec sets it"
expect "himmel-state.db default-opener versions=[1]" "a default opener reads a staged state schema"
expect "review.db default-opener versions=[1]" "a default opener reads a staged review schema"
expect "himmel-telemetry.db default-opener versions=[1,2,3,4,5]" "a default opener reads a staged telemetry schema"
for f in himmel-state.db review.db himmel-telemetry.db; do
    expect "$f read-only query_only=1 integrity=ok write=refused" "$f read-only open is not read-only and clean"
done
expect "shared-mutable state/review=[] state/telemetry=[] review/telemetry=[]" "two databases share a mutable table"
echo "EVIDENCE-CLAIM holds"
exit 0
