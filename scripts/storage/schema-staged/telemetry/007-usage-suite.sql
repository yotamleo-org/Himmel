-- 007-usage-suite.sql (T3a)
-- Spec himmel-3db-sqlite-storage r24, verbatim; staged here by the storage foundation so that no live
-- opener applies it before its switch slice. Opened only through scripts/lib/sqlite-store.mjs.
CREATE TABLE usage_ticket(ticket TEXT PRIMARY KEY, day TEXT NOT NULL, totals TEXT NOT NULL CHECK (json_valid(totals)),
  updated_at TEXT NOT NULL);
CREATE TABLE suite_runs(id INTEGER PRIMARY KEY, ts TEXT NOT NULL, day TEXT NOT NULL, suite TEXT NOT NULL,
  rc INTEGER NOT NULL, ms INTEGER, head TEXT, lane TEXT);
