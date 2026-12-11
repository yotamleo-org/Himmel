-- writer_min_version: 1
-- Config events: every station config change leaves an event row. Additive only.
-- config_files (001) holds the sha each watched file is expected to have; these columns
-- add what the watcher needs to tell an unrecorded change from a write whose rename
-- never happened, and which drift an operator has acknowledged.
ALTER TABLE config_files ADD COLUMN name TEXT;
ALTER TABLE config_files ADD COLUMN before_sha TEXT;      -- the last config.write's sha before; NULL = the file was absent
ALTER TABLE config_files ADD COLUMN pending_ts TEXT;      -- set by config.write, cleared by config.applied or config.ack
ALTER TABLE config_files ADD COLUMN drift_event INTEGER REFERENCES events(id);
ALTER TABLE config_files ADD COLUMN drift_obs TEXT;       -- the sha the drift saw, or 'absent'

CREATE VIEW v_config_open_drift AS
  SELECT path, name, drift_event, drift_obs FROM config_files
  WHERE drift_event IS NOT NULL AND (acked_event IS NULL OR acked_event < drift_event);

INSERT INTO event_kinds(kind, since_schema, owner, doc) VALUES
  ('config.write', 2, 'config-audit', 'an audited config write is about to happen: sha before, backup, key names'),
  ('config.applied', 2, 'config-audit', 'an audited config write finished: sha after, key names added, removed, changed'),
  ('config.drift', 2, 'config-audit', 'the watcher saw a watched file differ from its record: write-not-applied or unrecorded'),
  ('config.ack', 2, 'config-audit', 'the operator accepted the live config (or the watcher recorded a first baseline)');
