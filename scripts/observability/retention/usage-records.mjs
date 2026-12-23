export const rotation = 'key-latest-plus-window-zst';

export function retention(db, now) {
  const cutoff = now - 30 * 86400000;
  const day = new Date(cutoff).toISOString().slice(0, 10);
  db.exec('CREATE TABLE latest(key TEXT PRIMARY KEY, ordinal INTEGER) WITHOUT ROWID');
  const latest = db.prepare('INSERT OR REPLACE INTO latest VALUES (?, ?)');
  const keep = db.prepare('INSERT INTO keep VALUES (?)');
  return {
    add(r, ordinal) {
      if (typeof r.ticket === 'string') latest.run('t' + r.ticket, ordinal);
      if (r.kind === 'phase-cost' && typeof r.day === 'string') {
        latest.run('p' + JSON.stringify([r.day, r.session, r.phase, r.account ?? 'unknown']), ordinal);
      }
      if (r.kind === 'route-call') latest.run('r' + JSON.stringify([r.session, r.tool_use_id]), ordinal);
      const ts = typeof r.ts === 'string' ? Date.parse(r.ts) : NaN;
      if (ts >= cutoff || (typeof r.day === 'string' ? r.day >= day : Number.isNaN(ts))) keep.run(ordinal);
    },
    finish() { db.exec('INSERT OR IGNORE INTO keep SELECT ordinal FROM latest'); },
  };
}
