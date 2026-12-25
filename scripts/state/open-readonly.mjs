import { existsSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const CANTOPEN = 14;
const cantOpen = (e) => ((e?.errcode ?? e?.errno) & 0xff) === CANTOPEN;

function probed(db) {
  db.exec('PRAGMA busy_timeout=2000');
  try { db.prepare('PRAGMA schema_version').get(); } catch (e) {
    if (cantOpen(e)) { db.close(); throw e; }
  }
  db.exec('PRAGMA busy_timeout=0');
  return db;
}

export function openReadOnly(Database, file) {
  const bun = typeof Database.prototype.query === 'function';
  const readOnly = () => probed(new Database(file, bun ? { readonly: true } : { readOnly: true }));
  try { return readOnly(); } catch (e) {
    if (!cantOpen(e) || !existsSync(file)) throw e;
    // Apple's SQLite, which bun uses on macOS, cannot open a WAL database read-only without its -wal and -shm files: https://sqlite.org/wal.html#read_only_databases
    const rw = pathToFileURL(file);
    rw.searchParams.set('mode', 'rw');
    const primer = bun ? new Database(file, { readwrite: true }) : new Database(rw);
    try {
      primer.exec('PRAGMA query_only=1');
      primer.exec('PRAGMA busy_timeout=2000');
      primer.prepare('PRAGMA schema_version').get();
      return readOnly();
    } finally { primer.close(); }
  }
}
