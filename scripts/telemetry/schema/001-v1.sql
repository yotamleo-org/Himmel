-- Rebuildable scan cache. Cursor is committed with durable history.
CREATE TABLE ingest_cursors (
  source TEXT PRIMARY KEY, identity TEXT NOT NULL, last_sequence INTEGER NOT NULL,
  anchor TEXT NOT NULL, watermark_updated_at TEXT NOT NULL, swept_at TEXT NOT NULL,
  ingested_at TEXT NOT NULL
);
CREATE TABLE t3_open_turn_items (
  turn_item_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL
);
CREATE INDEX open_thread_idx ON t3_open_turn_items(thread_id);
CREATE TABLE t3_thread_attrs (
  thread_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, updated_at TEXT NOT NULL,
  settled_at TEXT, deleted_at TEXT, frozen INTEGER NOT NULL DEFAULT 0,
  item_count INTEGER NOT NULL, max_ordinal INTEGER NOT NULL,
  digest TEXT NOT NULL, thread_content_digest TEXT NOT NULL, runs_digest TEXT NOT NULL, instance TEXT, model TEXT
);

-- History retains last observed facts even when the source drops a row.
CREATE TABLE t3_turn_item_facts (
  turn_item_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, run_key TEXT NOT NULL,
  item_type TEXT NOT NULL, tool_name TEXT, status TEXT NOT NULL, error_kind TEXT,
  created_at TEXT, updated_at TEXT NOT NULL, ordinal INTEGER NOT NULL,
  digest TEXT NOT NULL, present INTEGER NOT NULL, eligible INTEGER NOT NULL,
  session TEXT, head TEXT, missing INTEGER NOT NULL, group_key TEXT NOT NULL
);
CREATE INDEX facts_thread_ordinal_idx ON t3_turn_item_facts(thread_id,ordinal);
CREATE TABLE t3_provider_turn_facts (
  provider_turn_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, status TEXT NOT NULL,
  digest TEXT NOT NULL, present INTEGER NOT NULL, model TEXT,
  input_tokens INTEGER, output_tokens INTEGER, cached_input_tokens INTEGER, reasoning_tokens INTEGER,
  usage_status TEXT, provider_thread_id TEXT, run_attempt_id TEXT
);
CREATE INDEX provider_facts_thread_idx ON t3_provider_turn_facts(thread_id);
CREATE TABLE t3_thread_tool_rollups (
  thread TEXT NOT NULL, session TEXT, day TEXT NOT NULL, tool TEXT NOT NULL,
  status TEXT NOT NULL, head TEXT, missing INTEGER NOT NULL, n INTEGER NOT NULL, live_n INTEGER NOT NULL,
  instance TEXT, model TEXT, group_key TEXT NOT NULL
);
CREATE INDEX rollups_thread_idx ON t3_thread_tool_rollups(thread);
CREATE TABLE t3_archived_threads (
  thread_id TEXT PRIMARY KEY, archived_at TEXT NOT NULL, item_count INTEGER NOT NULL,
  items_sha256 TEXT NOT NULL, provider_turns_count INTEGER NOT NULL, settled_at TEXT NOT NULL,
  snapshot_sequence INTEGER NOT NULL, identity TEXT NOT NULL, snapshot_sha256 TEXT NOT NULL, superseded_at TEXT
);
PRAGMA user_version = 1;
