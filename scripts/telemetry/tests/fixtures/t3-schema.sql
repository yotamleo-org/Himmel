-- T3 Code a6e1515eac. Only tables and indexes used by the telemetry fixture.
-- The legacy table is kept to prove that a divergent row cannot bind the cursor.

-- 001_OrchestrationEvents.ts
CREATE TABLE IF NOT EXISTS orchestration_events (
  sequence INTEGER PRIMARY KEY AUTOINCREMENT,
  event_id TEXT NOT NULL UNIQUE,
  aggregate_kind TEXT NOT NULL,
  stream_id TEXT NOT NULL,
  stream_version INTEGER NOT NULL,
  event_type TEXT NOT NULL,
  occurred_at TEXT NOT NULL,
  command_id TEXT,
  causation_event_id TEXT,
  correlation_id TEXT,
  actor_kind TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  metadata_json TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_orch_events_stream_version
ON orchestration_events(aggregate_kind, stream_id, stream_version);
CREATE INDEX IF NOT EXISTS idx_orch_events_stream_sequence
ON orchestration_events(aggregate_kind, stream_id, sequence);
CREATE INDEX IF NOT EXISTS idx_orch_events_command_id
ON orchestration_events(command_id);
CREATE INDEX IF NOT EXISTS idx_orch_events_correlation_id
ON orchestration_events(correlation_id);

-- OrchestrationV2/ApplicationEventSource.ts
ALTER TABLE orchestration_events
ADD COLUMN application_event_version INTEGER NOT NULL DEFAULT 1;
CREATE INDEX idx_orchestration_events_application_sequence
ON orchestration_events(application_event_version, sequence);

-- OrchestrationV2/ApplicationEventSequenceIndexes.ts
CREATE INDEX idx_orchestration_events_application_high_water
ON orchestration_events(sequence)
WHERE aggregate_kind = 'project'
  OR (application_event_version = 2 AND aggregate_kind = 'thread');
CREATE INDEX idx_orchestration_events_agent_stream_sequence
ON orchestration_events(stream_id, sequence)
WHERE application_event_version = 2 AND aggregate_kind = 'thread';

-- 055_OrchestrationV2.ts
CREATE TABLE orchestration_v2_events (
  sequence INTEGER PRIMARY KEY AUTOINCREMENT,
  event_id TEXT NOT NULL UNIQUE,
  command_id TEXT,
  thread_id TEXT NOT NULL,
  run_id TEXT,
  node_id TEXT,
  provider TEXT,
  raw_event_id TEXT,
  event_type TEXT NOT NULL,
  occurred_at TEXT NOT NULL,
  payload_json TEXT NOT NULL
);
CREATE TABLE orchestration_v2_projection_threads (
  thread_id TEXT PRIMARY KEY,
  project_id TEXT NOT NULL,
  title TEXT NOT NULL,
  default_provider TEXT NOT NULL,
  runtime_mode TEXT NOT NULL,
  interaction_mode TEXT NOT NULL,
  active_provider_thread_id TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  archived_at TEXT,
  deleted_at TEXT,
  payload_json TEXT NOT NULL
);
CREATE INDEX orchestration_v2_projection_threads_project_updated_idx ON orchestration_v2_projection_threads(project_id, updated_at);
CREATE TABLE orchestration_v2_projection_runs (
  run_id TEXT PRIMARY KEY,
  thread_id TEXT NOT NULL,
  ordinal INTEGER NOT NULL,
  provider TEXT NOT NULL,
  provider_thread_id TEXT,
  status TEXT NOT NULL,
  requested_at TEXT NOT NULL,
  completed_at TEXT,
  payload_json TEXT NOT NULL
);
CREATE UNIQUE INDEX orchestration_v2_projection_runs_thread_ordinal_idx ON orchestration_v2_projection_runs(thread_id, ordinal);
CREATE INDEX orchestration_v2_projection_runs_provider_thread_idx ON orchestration_v2_projection_runs(provider_thread_id);
CREATE INDEX orchestration_v2_projection_runs_thread_status_idx ON orchestration_v2_projection_runs(thread_id, status);
CREATE TABLE orchestration_v2_projection_provider_threads (
  provider_thread_id TEXT PRIMARY KEY,
  thread_id TEXT,
  owner_node_id TEXT,
  provider TEXT NOT NULL,
  provider_session_id TEXT,
  status TEXT NOT NULL,
  first_run_ordinal INTEGER,
  last_run_ordinal INTEGER,
  updated_at TEXT NOT NULL,
  payload_json TEXT NOT NULL
);
CREATE INDEX orchestration_v2_projection_provider_threads_thread_idx ON orchestration_v2_projection_provider_threads(thread_id);
CREATE INDEX orchestration_v2_projection_provider_threads_session_idx ON orchestration_v2_projection_provider_threads(provider_session_id);
CREATE INDEX orchestration_v2_projection_provider_threads_owner_idx ON orchestration_v2_projection_provider_threads(owner_node_id);
CREATE TABLE orchestration_v2_projection_provider_turns (
  provider_turn_id TEXT PRIMARY KEY,
  thread_id TEXT NOT NULL,
  provider_thread_id TEXT NOT NULL,
  node_id TEXT NOT NULL,
  run_attempt_id TEXT,
  ordinal INTEGER NOT NULL,
  status TEXT NOT NULL,
  started_at TEXT,
  completed_at TEXT,
  payload_json TEXT NOT NULL
);
CREATE INDEX orchestration_v2_projection_provider_turns_thread_idx ON orchestration_v2_projection_provider_turns(thread_id);
CREATE UNIQUE INDEX orchestration_v2_projection_provider_turns_thread_ordinal_idx ON orchestration_v2_projection_provider_turns(provider_thread_id, ordinal);
CREATE TABLE orchestration_v2_projection_turn_items (
  turn_item_id TEXT PRIMARY KEY,
  thread_id TEXT NOT NULL,
  run_id TEXT,
  node_id TEXT,
  provider_thread_id TEXT,
  provider_turn_id TEXT,
  parent_item_id TEXT,
  ordinal INTEGER NOT NULL,
  type TEXT NOT NULL,
  status TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  payload_json TEXT NOT NULL
);
CREATE INDEX orchestration_v2_projection_turn_items_thread_ordinal_idx ON orchestration_v2_projection_turn_items(thread_id, ordinal, turn_item_id);
CREATE INDEX orchestration_v2_projection_turn_items_run_ordinal_idx ON orchestration_v2_projection_turn_items(run_id, ordinal);
CREATE INDEX orchestration_v2_projection_turn_items_node_ordinal_idx ON orchestration_v2_projection_turn_items(node_id, ordinal);
CREATE INDEX orchestration_v2_projection_turn_items_provider_turn_idx ON orchestration_v2_projection_turn_items(provider_turn_id);

-- OrchestrationV2/Foundation.ts
ALTER TABLE orchestration_v2_projection_threads ADD COLUMN provider_instance_id TEXT;
ALTER TABLE orchestration_v2_projection_runs ADD COLUMN provider_instance_id TEXT;
ALTER TABLE orchestration_v2_projection_provider_threads ADD COLUMN driver TEXT;
ALTER TABLE orchestration_v2_projection_provider_threads ADD COLUMN provider_instance_id TEXT;
CREATE TABLE orchestration_v2_projection_metadata (
  projection_name TEXT PRIMARY KEY,
  schema_version INTEGER NOT NULL,
  last_sequence INTEGER NOT NULL,
  updated_at TEXT NOT NULL
);

-- 085_TurnItemCounts.ts
CREATE TABLE orchestration_v2_projection_turn_item_counts (
  thread_id TEXT NOT NULL,
  run_key TEXT NOT NULL,
  item_count INTEGER NOT NULL,
  PRIMARY KEY (thread_id, run_key)
) WITHOUT ROWID;
CREATE TRIGGER orchestration_v2_turn_item_counts_insert
AFTER INSERT ON orchestration_v2_projection_turn_items
BEGIN
  INSERT INTO orchestration_v2_projection_turn_item_counts (thread_id, run_key, item_count)
  VALUES (new.thread_id, COALESCE(new.run_id, ''), 1)
  ON CONFLICT (thread_id, run_key) DO UPDATE SET item_count = item_count + 1;
END;
CREATE TRIGGER orchestration_v2_turn_item_counts_update
AFTER UPDATE OF thread_id, run_id ON orchestration_v2_projection_turn_items
WHEN old.thread_id IS NOT new.thread_id OR old.run_id IS NOT new.run_id
BEGIN
  UPDATE orchestration_v2_projection_turn_item_counts SET item_count = item_count - 1
  WHERE thread_id = old.thread_id AND run_key = COALESCE(old.run_id, '');
  DELETE FROM orchestration_v2_projection_turn_item_counts
  WHERE thread_id = old.thread_id AND run_key = COALESCE(old.run_id, '') AND item_count <= 0;
  INSERT INTO orchestration_v2_projection_turn_item_counts (thread_id, run_key, item_count)
  VALUES (new.thread_id, COALESCE(new.run_id, ''), 1)
  ON CONFLICT (thread_id, run_key) DO UPDATE SET item_count = item_count + 1;
END;
CREATE TRIGGER orchestration_v2_turn_item_counts_delete
AFTER DELETE ON orchestration_v2_projection_turn_items
BEGIN
  UPDATE orchestration_v2_projection_turn_item_counts SET item_count = item_count - 1
  WHERE thread_id = old.thread_id AND run_key = COALESCE(old.run_id, '');
  DELETE FROM orchestration_v2_projection_turn_item_counts
  WHERE thread_id = old.thread_id AND run_key = COALESCE(old.run_id, '') AND item_count <= 0;
END;

-- 102_ThreadItemCounts.ts
CREATE TABLE orchestration_v2_projection_thread_item_counts (
  thread_id TEXT PRIMARY KEY,
  item_count INTEGER NOT NULL
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS orchestration_v2_projection_runs_hidden_items_idx
ON orchestration_v2_projection_runs(thread_id, status, run_id)
WHERE status IN ('rolled_back', 'queued', 'cancelled');
CREATE TRIGGER orchestration_v2_thread_item_counts_count_insert
AFTER INSERT ON orchestration_v2_projection_turn_item_counts
WHEN new.run_key = ''
  OR EXISTS (SELECT 1 FROM orchestration_v2_projection_runs WHERE run_id = new.run_key)
BEGIN
  INSERT INTO orchestration_v2_projection_thread_item_counts (thread_id, item_count)
  VALUES (new.thread_id, new.item_count)
  ON CONFLICT (thread_id) DO UPDATE SET item_count = item_count + excluded.item_count;
END;
CREATE TRIGGER orchestration_v2_thread_item_counts_count_update
AFTER UPDATE ON orchestration_v2_projection_turn_item_counts
BEGIN
  UPDATE orchestration_v2_projection_thread_item_counts
  SET item_count = item_count - old.item_count
  WHERE thread_id = old.thread_id
    AND (old.run_key = ''
      OR EXISTS (SELECT 1 FROM orchestration_v2_projection_runs WHERE run_id = old.run_key));
  INSERT INTO orchestration_v2_projection_thread_item_counts (thread_id, item_count)
  SELECT new.thread_id, new.item_count
  WHERE new.run_key = ''
    OR EXISTS (SELECT 1 FROM orchestration_v2_projection_runs WHERE run_id = new.run_key)
  ON CONFLICT (thread_id) DO UPDATE SET item_count = item_count + excluded.item_count;
  DELETE FROM orchestration_v2_projection_thread_item_counts
  WHERE thread_id = old.thread_id AND item_count <= 0;
END;
CREATE TRIGGER orchestration_v2_thread_item_counts_count_delete
AFTER DELETE ON orchestration_v2_projection_turn_item_counts
WHEN old.run_key = ''
  OR EXISTS (SELECT 1 FROM orchestration_v2_projection_runs WHERE run_id = old.run_key)
BEGIN
  UPDATE orchestration_v2_projection_thread_item_counts
  SET item_count = item_count - old.item_count
  WHERE thread_id = old.thread_id;
  DELETE FROM orchestration_v2_projection_thread_item_counts
  WHERE thread_id = old.thread_id AND item_count <= 0;
END;
CREATE TRIGGER orchestration_v2_thread_item_counts_run_insert
AFTER INSERT ON orchestration_v2_projection_runs
BEGIN
  INSERT INTO orchestration_v2_projection_thread_item_counts (thread_id, item_count)
  SELECT thread_id, COUNT(*)
  FROM orchestration_v2_projection_turn_items
  WHERE run_id = new.run_id
  GROUP BY thread_id
  ON CONFLICT (thread_id) DO UPDATE SET item_count = item_count + excluded.item_count;
END;
CREATE TRIGGER orchestration_v2_thread_item_counts_run_delete
AFTER DELETE ON orchestration_v2_projection_runs
BEGIN
  UPDATE orchestration_v2_projection_thread_item_counts
  SET item_count = item_count - (
    SELECT COUNT(*)
    FROM orchestration_v2_projection_turn_items item
    WHERE item.run_id = old.run_id
      AND item.thread_id = orchestration_v2_projection_thread_item_counts.thread_id
  )
  WHERE thread_id IN (
    SELECT thread_id FROM orchestration_v2_projection_turn_items WHERE run_id = old.run_id
  );
  DELETE FROM orchestration_v2_projection_thread_item_counts
  WHERE item_count <= 0 AND thread_id IN (
    SELECT thread_id FROM orchestration_v2_projection_turn_items WHERE run_id = old.run_id
  );
END;

CREATE TABLE projection_projects(project_id TEXT PRIMARY KEY);
