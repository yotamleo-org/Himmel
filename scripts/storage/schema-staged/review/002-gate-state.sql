-- scripts/review/schema/002-gate-state.sql (R3). Additive.
-- Spec himmel-3db-sqlite-storage r24, verbatim; staged here by the storage foundation so that no live
-- opener applies it before its switch slice. Opened only through scripts/lib/sqlite-store.mjs.
CREATE TABLE marker_clears(id INTEGER PRIMARY KEY, branch TEXT NOT NULL,
  head TEXT CHECK (head IS NULL OR length(head) = 40), pr INTEGER,   -- R19-F32: NULL when base's line names no head
  decision TEXT NOT NULL CHECK (decision IN ('cleared','refused')),
  reasons TEXT NOT NULL CHECK (json_valid(reasons)), ts TEXT NOT NULL, line TEXT NOT NULL,
  CHECK (head IS NOT NULL OR decision = 'refused'));
CREATE INDEX marker_clears_head ON marker_clears(branch, head);
-- r24: merge-block alert sentinels and check 26 stay base files (A38); no alert_sentinels or verify_checks table.
