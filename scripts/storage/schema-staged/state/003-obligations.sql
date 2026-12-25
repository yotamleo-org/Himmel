-- 003-obligations.sql (S1). Additive; sets meta min_reader and min_writer to 8527's values (A21).
-- writer_min_version: 2
-- min_reader: 2
-- min_writer: 2
-- Spec himmel-3db-sqlite-storage r24, verbatim; staged here by the storage foundation so that no live
-- opener applies it before its switch slice. Opened only through scripts/lib/sqlite-store.mjs.
-- event kinds owed.add, owed.close, owed.correct, owed.import, owed.import-abort, owed.reset, import.done, import.fence
CREATE TABLE imports(store TEXT PRIMARY KEY, epoch INTEGER NOT NULL CHECK (epoch > 0),
  source_sha256 TEXT NOT NULL, rows INTEGER NOT NULL,
  equal INTEGER NOT NULL CHECK (equal = 1), archive TEXT NOT NULL, station TEXT NOT NULL, at TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'open' CHECK (state IN ('open','closing')),   -- import.fence sets 'closing' (D9)
  kind TEXT NOT NULL CHECK (kind IN ('import','empty','non-owner')),   -- from the import.done body (R9-F5)
  event_id INTEGER NOT NULL REFERENCES events(id));
CREATE TABLE obligation_seq(bucket TEXT PRIMARY KEY, next INTEGER NOT NULL CHECK (next > 0));
CREATE TABLE obligation_payloads(sha256 TEXT PRIMARY KEY, body TEXT NOT NULL CHECK (json_valid(body)));
CREATE TABLE obligations(
  bucket TEXT NOT NULL,
  id TEXT NOT NULL CHECK (id GLOB 'o[1-9]*' AND substr(id, 2) NOT GLOB '*[^0-9]*'),
  kind TEXT NOT NULL, ticket TEXT, title TEXT NOT NULL, actor TEXT, due TEXT, identity TEXT,
  state TEXT NOT NULL CHECK (state IN ('open','closed')),
  opened_at TEXT NOT NULL, closed_at TEXT, close_key TEXT, outcome TEXT, superseded_by TEXT,
  rewake_of TEXT, payload_sha256 TEXT REFERENCES obligation_payloads(sha256),
  row_json TEXT NOT NULL CHECK (json_valid(row_json)),
  import_source TEXT,                      -- the import attempt that wrote the row (D2 step 3), else NULL
  event_id INTEGER NOT NULL REFERENCES events(id),
  PRIMARY KEY (bucket, id), UNIQUE (bucket, identity));
CREATE INDEX obligations_open ON obligations(bucket, due) WHERE state = 'open';
CREATE INDEX obligations_ticket ON obligations(bucket, ticket);
CREATE TABLE obligation_corrections(bucket TEXT NOT NULL, id TEXT NOT NULL, seq INTEGER NOT NULL,
  row_json TEXT NOT NULL CHECK (json_valid(row_json)), import_source TEXT,
  event_id INTEGER NOT NULL REFERENCES events(id),
  PRIMARY KEY (bucket, id, seq), FOREIGN KEY (bucket, id) REFERENCES obligations(bucket, id));
-- Amendment 1 section 1.2: the floor keys, raised and never lowered.
INSERT INTO meta(key, value) VALUES ('min_reader', '2'), ('min_writer', '2') ON CONFLICT(key) DO UPDATE SET
  value = CAST(max(CAST(value AS INTEGER), CAST(excluded.value AS INTEGER)) AS TEXT);
