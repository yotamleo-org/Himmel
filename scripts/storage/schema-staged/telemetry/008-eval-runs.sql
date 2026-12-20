-- 008-eval-runs.sql (T3b)
-- Spec himmel-3db-sqlite-storage r24, verbatim; staged here by the storage foundation so that no live
-- opener applies it before its switch slice. Opened only through scripts/lib/sqlite-store.mjs.
CREATE TABLE eval_runs(id INTEGER PRIMARY KEY, ts TEXT NOT NULL, day TEXT NOT NULL, eval TEXT NOT NULL,
  confighash TEXT, status TEXT NOT NULL, metrics TEXT NOT NULL CHECK (json_valid(metrics)), meta_ref TEXT);
