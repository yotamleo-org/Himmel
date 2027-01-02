#!/usr/bin/env bash
# evidence: a changed st_dev with the same inode no longer breaks the status-log cursor while a replaced file still does, a retired scope no longer counts in shadow-status departures, and a transaction reports its lock, body and commit time.
# not-shown: a real btrfs reboot (st_dev is changed through the fstat hook), the live station database, the 7 clean day soak and the 2 s observe.sh bound, which test-state-observe-foreground.sh covers
# not-shown: the tick-pool-stale HOME isolation and the listings moved ahead of the write transaction, each checked by its own suite
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="${TMPDIR:?}/ev-8523.$$"
mkdir -m 700 "$w" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
mkdir -m 700 "$w/db" "$w/home" "$w/fake" "$w/state" "$w/mirror" || fail "setup: directories"

cat > "$w/run.mjs" <<'EOF'
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const [src, w] = process.argv.slice(2);
const load = (f) => import(pathToFileURL(path.join(src, 'scripts/state', f)).href);
const M = await load('db.mjs');
const I = await load('ingest.mjs');
const S = await load('shadow.mjs');
M.hooks.home = () => path.join(w, 'fake');
M.resolveRoot({ create: true });
const db = M.openWriter(path.join(w, 'db', 'evidence.db'), { create: true });
M.migrate(db);
const ev = (kind, subject, body) => ({ kind, subject, actor: 'evidence', actor_role: 'system', trust: 'system', source: 'evidence', body });
const life = (build) => M.transact(db, build, { lifecycle: true });
life((tx) => tx.append(ev('state.enable', 'state', { generation: 1, scopes: [{ scope: 'status-log', class: 'd' }] })));

const log = path.join(w, 'state', 'status-events.jsonl');
const line = (t) => `${JSON.stringify({ ts: '2026-12-01T09:00:00Z', event: 'other', ticket: t })}\n`;
const reasons = () => db.prepare("SELECT body FROM events WHERE kind='ingest.discontinuity'").all().map((r) => JSON.parse(r.body).reason);
const ingest = () => I.run({ db, root: path.join(w, 'db') });
const bad = [];

fs.writeFileSync(log, line('A-1'), { mode: 0o600 });
ingest();
const fstat = M.hooks.fstat;
M.hooks.fstat = (fd) => { const st = fstat(fd); st.dev += 1; return st; };
fs.appendFileSync(log, line('A-2'));
ingest();
console.log(`1. st_dev changed, inode and prefix unchanged: breaks=[${reasons()}] (want none)`);
if (reasons().length) bad.push('dev-change-breaks-cursor');
M.hooks.fstat = fstat;

const bytes = fs.readFileSync(log);
fs.renameSync(log, `${log}.old`);
fs.writeFileSync(log, bytes, { mode: 0o600 });
ingest();
console.log(`2. file replaced by a same-content copy: breaks=[${reasons()}] (want replaced)`);
if (!reasons().includes('replaced')) bad.push('replacement-missed');

life((tx) => {
  for (const [doc, dep] of [['/a/live.md', { other: 2 }], ['/a/gone.md', { other: 20 }]]) {
    tx.append(ev('shadow.scope-add', `queue:${doc}`, { scope: `queue:${doc}`, class: 'a', reason: 'observed' }));
    tx.cache('INSERT INTO cache_meta(key,value) VALUES (?,?)', [`dep:queue:${doc}`, JSON.stringify(dep)]);
  }
  tx.append(ev('shadow.scope-retire', 'queue:/a/gone.md', { scope: 'queue:/a/gone.md', reason: 'chief ended' }));
});
const dep = S.status(db, M.now(), path.join(w, 'db', 'spool')).departures;
console.log(`3. departures with one scope retired: ${JSON.stringify(dep)} (want {"other":2})`);
if (dep.other !== 2) bad.push('retired-scope-counted');

const r = life((tx) => tx.cache("INSERT INTO cache_meta(key,value) VALUES ('t','x')"));
const split = ['lockMs', 'bodyMs', 'commitMs'].filter((k) => typeof r[k] === 'number');
console.log(`4. transaction timing parts reported: ${split.join(' ') || 'none'} (want lockMs bodyMs commitMs)`);
if (split.length !== 3) bad.push('no-timing-split');

console.log('');
console.log(bad.length ? `EVIDENCE-CLAIM fails: ${bad.join(' ')}` : 'EVIDENCE-CLAIM holds');
process.exit(bad.length ? 1 : 0);
EOF

env -u HIMMEL_STATE_NOW -u HIMMEL_STATE_MONO \
    HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/db" TICKET_STATUS_STATE_DIR="$w/state" HIMMEL_JIRA_MIRROR="$w/mirror" \
    node --no-warnings "$w/run.mjs" "$src" "$w" > "$w/state.out"
state_rc=$?
cat "$w/state.out"
[ "$state_rc" -eq 0 ] || grep -q '^EVIDENCE-CLAIM fails' "$w/state.out" || fail "state-checks-crashed"
exit "$state_rc"
