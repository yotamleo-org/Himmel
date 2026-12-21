import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { openWriter, migrate, transact, acquireLease } from '../db.mjs';

const ev = (kind, subject, body, ts) => ({ ts, kind, subject, actor: 'seed', actor_role: 'ingest', trust: 'claim', source: 'status-fixture', pid: 1, host: 'h', body });
const pr = (repo, number, branch, extra = {}) => ({ repo, number, branch, author: 'human', is_draft: 0, is_fork: 0, created_at: '2026-12-01T00:00:00Z', ...extra });
const rec = (key, state, extra = {}) => ({ key, state, record_present: 1, doc: 'wave-a.md', ...extra });
const hold = (ticket, kind, reviewBy) => ({ ticket, kind, reason: `${kind} hold`, owner: 'chief', set_at: '2026-12-01T00:00:00Z', review_by: reviewBy, review_synthetic: 0 });

export function dirs(scratch) {
  return { home: path.join(scratch, 'home'), root: path.join(scratch, 'db'), dbPath: path.join(scratch, 'db', 'himmel-state.db') };
}

export function seedStatusDb(scratch, { populated = true, enabled = true, absent = false, multi = false, now = new Date() } = {}) {
  const d = dirs(scratch);
  fs.chmodSync(scratch, 0o700);
  fs.mkdirSync(d.home, { recursive: true, mode: 0o700 });
  fs.mkdirSync(d.root, { recursive: true, mode: 0o700 });
  for (const sub of ['spool', 'snap']) fs.mkdirSync(path.join(d.root, sub), { mode: 0o700 });
  if (absent) return { ...d, env: { HOME: d.home, HIMMEL_TMP_ROOT: scratch, HIMMEL_STATE_DB_DIR: d.root } };
  const db = openWriter(d.dbPath, { create: true });
  migrate(db);
  const ts = now.toISOString();
  const past = new Date(now.getTime() - 86_400_000).toISOString();
  const future = new Date(now.getTime() + 86_400_000).toISOString();
  if (enabled) {
    transact(db, (tx) => tx.append(ev('state.enable', 'state', { generation: 1, scopes: [] }, ts)), { lifecycle: true });
    acquireLease(db, 'seed-run');
  }
  if (populated) {
    transact(db, (tx) => {
      for (const e of [
        ev('ticket.record', 'PROJ-1', rec('PROJ-1', 'live'), ts),
        ev('ticket.record', 'PROJ-2', rec('PROJ-2', 'live'), ts),
        ev('ticket.record', 'PROJ-3', rec('PROJ-3', 'live'), ts),
        ev('ticket.record', 'PROJ-4', rec('PROJ-4', 'IDLE-HELD'), ts),
        ev('ticket.record', 'PROJ-5', rec('PROJ-5', 'wrapped'), ts),
        ev('ticket.record', 'PROJ-6', rec('PROJ-6', 'parked'), ts),
        ev('ticket.record', 'PROJ-7', { key: 'PROJ-7', state: 'none', record_present: 0 }, ts),
        ev('ticket.held', 'PROJ-4', hold('PROJ-4', 'operator', future), ts),
        ev('ticket.held', 'PROJ-6', hold('PROJ-6', 'chain-order', past), ts),
        ev('queue.doc', 'wave-a.md', { doc: 'wave-a.md', repo: 'o/n', state: 'active' }, ts),
        ev('queue.held', 'wave-a.md', { doc: 'wave-a.md', name: '77' }, ts),
        ev('pr.seen', 'o/n#12', pr('o/n', 12, 'proj-2-review'), ts),
        ev('pr.seen', 'o/n#13', pr('o/n', 13, 'proj-3-draft', { is_draft: 1 }), ts),
        ev('pr.seen', 'o/n#14', pr('o/n', 14, 'stray-branch-no-ticket'), ts),
      ]) tx.append(e);
      if (multi) {
        for (const e of [
          ev('ticket.record', 'PROJ-8', rec('PROJ-8', 'live', { doc: 'wave-b.md' }), ts),
          ev('queue.doc', 'wave-b.md', { doc: 'wave-b.md', repo: 'o/n', state: 'active' }, ts),
          ev('pr.seen', 'o/n#15', pr('o/n', 15, 'proj-8-work'), ts),
        ]) tx.append(e);
      }
    }, { fence: { generation: 1, run: 'seed-run' } });
  }
  db.close();
  return { ...d, env: { HOME: d.home, HIMMEL_TMP_ROOT: scratch, HIMMEL_STATE_DB_DIR: d.root } };
}

export function addTicket(scratch, key, now = new Date()) {
  const db = openWriter(dirs(scratch).dbPath);
  transact(db, (tx) => tx.append(ev('ticket.record', key, rec(key, 'live'), now.toISOString())), { fence: { generation: 1, run: 'seed-run' } });
  db.close();
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [scratch, mode] = process.argv.slice(2);
  process.stdout.write(JSON.stringify(seedStatusDb(scratch, { populated: mode !== 'empty' && mode !== 'absent', enabled: mode !== 'disabled', absent: mode === 'absent', multi: mode === 'multi' })));
}
