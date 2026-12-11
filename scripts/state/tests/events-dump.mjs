import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';

const [dir, kind] = process.argv.slice(2);
const db = new DatabaseSync(path.join(dir, 'himmel-state.db'), { readOnly: true });
const rows = kind
  ? db.prepare('SELECT id, kind, subject, actor, body FROM events WHERE kind = ? ORDER BY id').all(kind)
  : db.prepare('SELECT id, kind, subject, actor, body FROM events ORDER BY id').all();
for (const r of rows) process.stdout.write(`${r.id}\t${r.kind}\t${r.subject}\t${r.actor}\t${r.body}\n`);
