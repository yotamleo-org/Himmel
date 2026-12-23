-- 006-tool-health.sql (T2)
-- Spec himmel-3db-sqlite-storage r24, verbatim; staged here by the storage foundation so that no live
-- opener applies it before its switch slice. Opened only through scripts/lib/sqlite-store.mjs.
CREATE TABLE leg_failures(id INTEGER PRIMARY KEY, ts TEXT NOT NULL, day TEXT NOT NULL, session TEXT, tool TEXT,
  class TEXT, detail TEXT NOT NULL CHECK (json_valid(detail)));
CREATE TABLE leg_digests(session TEXT PRIMARY KEY, day TEXT NOT NULL, digest TEXT NOT NULL CHECK (json_valid(digest)),
  updated_at TEXT NOT NULL);
CREATE TABLE failure_routes(id INTEGER PRIMARY KEY, ts TEXT NOT NULL, day TEXT NOT NULL,
  detail TEXT NOT NULL CHECK (json_valid(detail)));
