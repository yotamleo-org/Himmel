-- 004-leases.sql (S2). Additive. Not event-sourced: a cache-class table, like cache_meta's 'lease' row today.
-- writer_min_version: 2
-- min_reader: 2
-- min_writer: 2
-- Spec himmel-3db-sqlite-storage r24, verbatim; staged here by the storage foundation so that no live
-- opener applies it before its switch slice. Opened only through scripts/lib/sqlite-store.mjs.
CREATE TABLE leases(ns TEXT NOT NULL, key TEXT NOT NULL, holder TEXT NOT NULL, host TEXT NOT NULL,
  pid INTEGER NOT NULL, boot_id TEXT NOT NULL, proc_start TEXT NOT NULL,
  acquired_at TEXT NOT NULL, renewed_at TEXT NOT NULL, expires_at TEXT NOT NULL,
  paused_ms INTEGER CHECK (paused_ms IS NULL OR (typeof(paused_ms) = 'integer' AND paused_ms > 0)),  -- R10-F4, R11-F4
  PRIMARY KEY (ns, key));
