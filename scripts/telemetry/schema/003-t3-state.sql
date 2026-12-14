CREATE TABLE t3_source_state (
  source TEXT PRIMARY KEY,
  source_path TEXT NOT NULL,
  dev INTEGER NOT NULL,
  ino INTEGER NOT NULL,
  user_version INTEGER NOT NULL,
  metadata_schema_version INTEGER NOT NULL,
  log_high_water INTEGER NOT NULL,
  anchor_sequence INTEGER NOT NULL,
  anchor_digest TEXT NOT NULL,
  generation_id TEXT NOT NULL,
  canary_at TEXT NOT NULL,
  canary_due_at INTEGER NOT NULL,
  canary_mismatches INTEGER NOT NULL,
  canary_threads INTEGER NOT NULL,
  next_verify_due_at INTEGER NOT NULL,
  pending_reconcile INTEGER NOT NULL,
  conflicts INTEGER NOT NULL,
  open_cache_rows INTEGER NOT NULL,
  bound_ingested_at TEXT NOT NULL,
  baseline_at TEXT NOT NULL,
  state_version INTEGER NOT NULL,
  pass_gaps TEXT NOT NULL
);
-- A baseline may commit facts in several transactions before publishing its cursor.
CREATE TABLE t3_baseline_work (
  source TEXT PRIMARY KEY,
  generation_id TEXT NOT NULL,
  snapshot_json TEXT NOT NULL
);
CREATE TABLE t3_thread_verify (
  thread_id TEXT PRIMARY KEY,
  generation_id TEXT,
  live_item_count INTEGER,
  verified_at INTEGER,
  due_at INTEGER NOT NULL DEFAULT 0,
  pending_since INTEGER,
  failures INTEGER NOT NULL DEFAULT 0,
  last_failed_at INTEGER,
  reason TEXT
);
CREATE INDEX t3_thread_verify_due_idx ON t3_thread_verify(due_at);
CREATE INDEX t3_thread_verify_pending_idx ON t3_thread_verify(pending_since) WHERE pending_since IS NOT NULL;
CREATE TABLE t3_conflicts (
  thread_id TEXT NOT NULL,
  generation_id TEXT NOT NULL,
  detected_at TEXT NOT NULL,
  reason TEXT NOT NULL,
  PRIMARY KEY (thread_id, generation_id)
);
PRAGMA user_version=3;
