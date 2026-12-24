// Test helper: compiles control-schema.sql and checks a database against it. No live
// bridge or plugin runtime opens control.db directly (Telegram spec r24 §5.1 rule 1).
import { Database } from "bun:sqlite";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const DDL = readFileSync(join(import.meta.dir, "control-schema.sql"), "utf8");

export const EVENTS_STUB_DDL = "CREATE TABLE IF NOT EXISTS events(id INTEGER PRIMARY KEY, kind TEXT NOT NULL) STRICT;";

function schemaObjects(db: Database): string {
  return JSON.stringify(
    db.query("SELECT type, name, sql FROM sqlite_master WHERE sql IS NOT NULL AND name <> 'events' ORDER BY type, name").all(),
  );
}

function expectedObjects(): string {
  const db = new Database(":memory:");
  try {
    db.exec(EVENTS_STUB_DDL);
    db.exec(DDL);
    return schemaObjects(db);
  } finally {
    db.close();
  }
}

export function checkControlDb(db: Database): void {
  if ((db.query("PRAGMA foreign_keys").get() as { foreign_keys: number }).foreign_keys !== 1) throw new Error("foreign_keys is off");
  const integrity = db.query("PRAGMA integrity_check").all() as { integrity_check: string }[];
  if (integrity.length !== 1 || integrity[0].integrity_check !== "ok") throw new Error("integrity_check failed");
  if (db.query("PRAGMA foreign_key_check").all().length !== 0) throw new Error("foreign_key_check failed");
  if (schemaObjects(db) !== expectedObjects()) throw new Error("schema does not match control-schema.sql");
}

export function openControlDb(path: string): Database {
  const db = new Database(path, { create: true });
  try {
    db.exec("PRAGMA foreign_keys = ON");
    const mode = db.query("PRAGMA journal_mode = WAL").get() as { journal_mode: string };
    if (mode.journal_mode !== "wal") throw new Error("WAL is unavailable");
    db.transaction(() => {
      if (db.query("SELECT 1 FROM sqlite_master WHERE name <> 'events' LIMIT 1").get()) return;
      db.exec(EVENTS_STUB_DDL);
      db.exec(DDL);
    }).immediate();
    checkControlDb(db);
    return db;
  } catch (error) {
    db.close();
    throw error;
  }
}
