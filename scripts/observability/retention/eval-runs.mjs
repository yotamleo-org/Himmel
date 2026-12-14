export const rotation = 'baseline-preserving-zst';

export function retention(db, now) {
  const cutoff = now - 90 * 86400000;
  db.exec(`CREATE TABLE latest(name TEXT PRIMARY KEY, ordinal INTEGER) WITHOUT ROWID;
    CREATE TABLE ok(group_key TEXT, ordinal INTEGER, PRIMARY KEY(group_key, ordinal DESC)) WITHOUT ROWID`);
  const latest = db.prepare('INSERT OR REPLACE INTO latest VALUES (?, ?)');
  const ok = db.prepare('INSERT INTO ok VALUES (?, ?)');
  const keep = db.prepare('INSERT INTO keep VALUES (?)');
  return {
    add(r, ordinal) {
      const ts = typeof r.ts === 'string' ? Date.parse(r.ts) : NaN;
      if (!(ts < cutoff) || r.meta?.baseline === true || r.eval === 'retrieval-eval' || r.eval === 'answer-ab') keep.run(ordinal);
      if (typeof r.eval === 'string') latest.run(r.eval, ordinal);
      if (r.status === 'ok') ok.run(JSON.stringify([r.eval, r.confighash]), ordinal);
    },
    finish() {
      db.exec(`INSERT OR IGNORE INTO keep SELECT ordinal FROM latest;
        INSERT OR IGNORE INTO keep SELECT ordinal FROM (
          SELECT ordinal, ROW_NUMBER() OVER (PARTITION BY group_key ORDER BY ordinal DESC) AS rank FROM ok
        ) WHERE rank <= 10`);
    },
  };
}
