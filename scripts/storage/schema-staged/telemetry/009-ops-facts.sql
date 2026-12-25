-- 009-ops-facts.sql (T3c; T3d and T3e add sources, not tables). Each source is its own store (A37, R6-I1).
-- Spec himmel-3db-sqlite-storage r24, verbatim; staged here by the storage foundation so that no live
-- opener applies it before its switch slice. Opened only through scripts/lib/sqlite-store.mjs.
CREATE TABLE ops_facts(id INTEGER PRIMARY KEY, ts TEXT NOT NULL, day TEXT NOT NULL,
  source TEXT NOT NULL CHECK (source IN ('cadence','flow','session','api-credit','state-reap')),
  kind TEXT, row_sha256 TEXT NOT NULL, body TEXT NOT NULL CHECK (json_valid(body)),
  UNIQUE (source, row_sha256));                                  -- equal payloads in two sources are two rows
CREATE INDEX ops_facts_day ON ops_facts(source, day);
CREATE TABLE route_facts(id INTEGER PRIMARY KEY, ts TEXT NOT NULL, day TEXT NOT NULL,
  row_sha256 TEXT NOT NULL UNIQUE, body TEXT NOT NULL CHECK (json_valid(body)));
