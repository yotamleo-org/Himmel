-- JSONL ledger ingestion (B1-S5a). Facts are the durable truth; every rollup is rebuilt from facts.
CREATE TABLE jsonl_ingest_cursors (
  ledger_id TEXT PRIMARY KEY, ledger_uuid TEXT NOT NULL, manifest_generation INTEGER NOT NULL,
  dev INTEGER NOT NULL, ino INTEGER NOT NULL, byte_offset INTEGER NOT NULL, prefix_sha256_4k TEXT NOT NULL,
  last_ordinal INTEGER NOT NULL, complete INTEGER NOT NULL, source_path TEXT NOT NULL,
  updated_at TEXT NOT NULL, ingested_at TEXT NOT NULL
);
-- One row per ledger line occurrence; identity survives rotation and payload equality.
CREATE TABLE jsonl_occurrence_facts (
  ledger_uuid TEXT NOT NULL, origin_generation TEXT NOT NULL, start_offset INTEGER NOT NULL,
  ledger_id TEXT NOT NULL, ordinal INTEGER NOT NULL, line_sha256 TEXT NOT NULL,
  day TEXT, kind TEXT, data_json TEXT NOT NULL,
  PRIMARY KEY (ledger_uuid, origin_generation, start_offset)
);
CREATE INDEX jsonl_facts_ledger_ordinal_idx ON jsonl_occurrence_facts(ledger_id, ordinal);
CREATE TABLE usage_phase_rollups (
  day TEXT NOT NULL, session TEXT NOT NULL, phase TEXT NOT NULL, parent TEXT, lane TEXT, class TEXT, model TEXT,
  phase_rule TEXT, calls INTEGER, tokens_in INTEGER, tokens_out INTEGER, cache_read INTEGER, cc_5m INTEGER, cc_1h INTEGER,
  usd REAL, mark TEXT, ordinal INTEGER NOT NULL, PRIMARY KEY (day, session, phase)
);
CREATE TABLE usage_daily_rollups (
  day TEXT NOT NULL, model TEXT NOT NULL, lane TEXT NOT NULL, phases INTEGER NOT NULL, unpriced INTEGER NOT NULL,
  calls INTEGER NOT NULL, tokens_in INTEGER NOT NULL, tokens_out INTEGER NOT NULL, cache_read INTEGER NOT NULL,
  usd REAL NOT NULL, PRIMARY KEY (day, model, lane)
);
CREATE TABLE usage_ticket_rollups (
  ticket TEXT PRIMARY KEY, day TEXT, kind TEXT, usd REAL, tokens INTEGER, totals_json TEXT NOT NULL, cr_json TEXT NOT NULL, ordinal INTEGER NOT NULL, line_sha256 TEXT NOT NULL
);
CREATE TABLE eval_run_rollups (
  eval TEXT NOT NULL, confighash TEXT NOT NULL, day TEXT NOT NULL, status TEXT NOT NULL, runs INTEGER NOT NULL,
  last_ordinal INTEGER NOT NULL, last_ts TEXT, metrics_json TEXT NOT NULL, PRIMARY KEY (eval, confighash, day, status)
);
CREATE TABLE hook_daily_rollups (
  day TEXT NOT NULL, event TEXT NOT NULL, chains INTEGER NOT NULL, nonzero_exit INTEGER NOT NULL,
  elapsed_ms INTEGER NOT NULL, PRIMARY KEY (day, event)
);
CREATE TABLE hook_incident_rollups (
  day TEXT NOT NULL, member TEXT NOT NULL, outcome TEXT NOT NULL, n INTEGER NOT NULL, last_ts TEXT,
  PRIMARY KEY (day, member, outcome)
);
PRAGMA user_version = 2;
