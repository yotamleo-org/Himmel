-- JSONL lineage cursor and consumed raw-byte segments (Cursor class). No History table is altered.
CREATE TABLE jsonl_ledger_state (
  ledger_id TEXT PRIMARY KEY, ledger_uuid TEXT, generation_id TEXT, hot_dev INTEGER, hot_ino INTEGER,
  byte_offset INTEGER, logical_next_ordinal INTEGER, normalize_version INTEGER, backfill_through_ordinal INTEGER,
  audit_next_seg INTEGER NOT NULL DEFAULT 0, last_full_audit_at TEXT, coverage_reason TEXT
);
CREATE TABLE jsonl_consumed_segments (
  ledger_id TEXT NOT NULL, generation_id TEXT NOT NULL, seg_no INTEGER NOT NULL, start_offset INTEGER NOT NULL,
  end_offset INTEGER NOT NULL, sha256 TEXT NOT NULL, audited_at TEXT, PRIMARY KEY (ledger_id, generation_id, seg_no)
);
CREATE INDEX jsonl_facts_ledger_day_idx ON jsonl_occurrence_facts(ledger_id, day);
CREATE INDEX jsonl_facts_ticket_idx ON jsonl_occurrence_facts(ledger_id, json_extract(data_json,'$.ticket')) WHERE kind='ticket';
PRAGMA user_version = 4;
