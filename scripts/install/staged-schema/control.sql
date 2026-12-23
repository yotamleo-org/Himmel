-- control.db, profiles slice (S3). Go-owned. STRICT needs SQLite 3.37+.
-- Every writer connection opens with PRAGMA foreign_keys = ON and PRAGMA recursive_triggers = ON;
-- the BEFORE INSERT guards below hold even with recursive_triggers off. The four composite-key tables
-- are WITHOUT ROWID (r5, C4r F2): no implicit rowid exists, so INSERT OR REPLACE naming a rowid cannot
-- delete an older version under either pragma setting; profile_projection's rowid is seq itself.
-- One event per row across all five tables (authority_event_ids); the event carries the row's
-- canonical payload and row_sha256, which covers every column except row_sha256 and event_id (6.3).
-- r6: tool_decisions gains op_id and copies, item_updates gains copies (C5r F4, F10; 6.5b).
-- r7: a copy entry is exactly {copy, from_sha256, to_sha256, to_ref}; no stored record (C6r F1, F4).
CREATE TABLE profile_versions(                 -- append-only; current state = highest version per target
  target TEXT NOT NULL,                        -- builtin:<harness>:<name> | custom:<name> | global:* | station:limits
  kind TEXT NOT NULL CHECK (kind IN ('builtin-delta','custom','global','station')),
  harness TEXT NOT NULL CHECK (harness IN ('claude','antigravity','codex','*')),
  name TEXT NOT NULL,
  version INTEGER NOT NULL CHECK (version > 0),
  op TEXT NOT NULL CHECK (op IN ('save','delete','reset','hide','unhide','rollback')),
  class TEXT,                                  -- custom only: a customAllowed class id
  compose TEXT CHECK (compose IS NULL OR (json_valid(compose) AND json_type(compose) = 'object')),
  harnesses TEXT CHECK (harnesses IS NULL OR (json_valid(harnesses) AND json_type(harnesses) = 'array')),
  incarnation TEXT CHECK (incarnation IS NULL OR length(incarnation) = 8),  -- custom only (6.4.7)
  body TEXT NOT NULL CHECK (json_valid(body) AND json_type(body) = 'object'),
  hidden INTEGER NOT NULL DEFAULT 0 CHECK (hidden IN (0,1)),
  rollback_of INTEGER CHECK (rollback_of IS NULL OR rollback_of > 0),
  row_sha256 TEXT NOT NULL CHECK (length(row_sha256) = 64),
  event_id INTEGER NOT NULL UNIQUE REFERENCES events(id),
  PRIMARY KEY (target, version),
  CHECK (target = CASE kind
           WHEN 'builtin-delta' THEN 'builtin:' || harness || ':' || name
           WHEN 'custom' THEN 'custom:' || name
           WHEN 'global' THEN 'global:*'
           ELSE 'station:limits' END),
  CHECK ((kind = 'custom' AND class IS NOT NULL AND compose IS NOT NULL AND harnesses IS NOT NULL
          AND incarnation IS NOT NULL AND harness = '*')
      OR (kind = 'builtin-delta' AND class IS NULL AND compose IS NULL AND harnesses IS NULL
          AND incarnation IS NULL AND harness <> '*')
      OR (kind = 'global' AND class IS NULL AND compose IS NULL AND harnesses IS NULL AND incarnation IS NULL
          AND harness = '*' AND name = '*' AND hidden = 0)
      OR (kind = 'station' AND class IS NULL AND compose IS NULL AND harnesses IS NULL AND incarnation IS NULL
          AND harness = '*' AND name = 'limits' AND hidden = 0)),
  CHECK ((op = 'rollback') = (rollback_of IS NOT NULL)),
  CHECK (rollback_of IS NULL OR rollback_of < version)) STRICT, WITHOUT ROWID;

CREATE TABLE tool_decisions(                   -- append-only; current decision = highest version per tool
  tool TEXT NOT NULL,                          -- id from scripts/install/optional-tools.json
  version INTEGER NOT NULL CHECK (version > 0),
  state TEXT NOT NULL CHECK (state IN ('off','staged','on')),   -- staged counts as off in every projection
  source TEXT NOT NULL CHECK (source IN ('setup-scan','operator')),
  scan_doc_sha256 TEXT CHECK (scan_doc_sha256 IS NULL OR length(scan_doc_sha256) = 64),
  decisions_sha256 TEXT CHECK (decisions_sha256 IS NULL OR length(decisions_sha256) = 64),
  probe_state TEXT CHECK (probe_state IS NULL OR probe_state IN ('present','absent','error','unknown','skipped')),
  reason TEXT,
  op_id TEXT NOT NULL CHECK (length(op_id) = 64),               -- r6 (C5r F4): the operation that wrote the decision
  copies TEXT NOT NULL CHECK (json_valid(copies) AND json_type(copies) = 'array'),  -- per-copy switch (6.5b)
  row_sha256 TEXT NOT NULL CHECK (length(row_sha256) = 64),
  event_id INTEGER NOT NULL UNIQUE REFERENCES events(id),
  PRIMARY KEY (tool, version),
  CHECK ((source = 'setup-scan') = (scan_doc_sha256 IS NOT NULL AND decisions_sha256 IS NOT NULL
                                    AND probe_state IS NOT NULL)),
  CHECK (source = 'operator' OR state <> 'on' OR probe_state = 'present'),
  CHECK (state <> 'staged' OR json_array_length(copies) = 0)) STRICT, WITHOUT ROWID;

CREATE TABLE skill_label_versions(             -- append-only; current label = highest version per item
  item_id TEXT NOT NULL,
  version INTEGER NOT NULL CHECK (version > 0),
  description TEXT NOT NULL CHECK (length(description) BETWEEN 1 AND 500),
  usage TEXT CHECK (usage IS NULL OR length(usage) <= 4000),
  row_sha256 TEXT NOT NULL CHECK (length(row_sha256) = 64),
  event_id INTEGER NOT NULL UNIQUE REFERENCES events(id),
  PRIMARY KEY (item_id, version)) STRICT, WITHOUT ROWID;

CREATE TABLE item_updates(                     -- append-only; current phase = highest version per unit (6.2a)
  unit_id TEXT NOT NULL,                       -- plugin:<id>@<marketplace> | pin:<repo-name>@<path or .> | release:himmel
  version INTEGER NOT NULL CHECK (version > 0),
  op_id TEXT NOT NULL CHECK (length(op_id) = 64),               -- stable operation id (6.4.5), never a manifest digest;
                                                                -- applied and abandoned carry the approval's
  phase TEXT NOT NULL CHECK (phase IN ('approved','applied','abandoned')),
  action TEXT NOT NULL CHECK (action IN ('update','admit')),  -- admit (r9): a core pinned copy the head does not name;
                                                                -- r10 (C9r F3): no restore row; a modified copy is head repair
  from_ref TEXT, to_ref TEXT NOT NULL,                          -- comparable refs: resolved commits or plugin versions
  from_artifact_sha256 TEXT CHECK (from_artifact_sha256 IS NULL OR length(from_artifact_sha256) = 64),
  to_artifact_sha256 TEXT CHECK (to_artifact_sha256 IS NULL OR length(to_artifact_sha256) = 64),
  copies TEXT NOT NULL CHECK (json_valid(copies) AND json_type(copies) = 'array'),  -- the unit's copies (6.5b)
  row_sha256 TEXT NOT NULL CHECK (length(row_sha256) = 64),
  event_id INTEGER NOT NULL UNIQUE REFERENCES events(id),
  PRIMARY KEY (unit_id, version),
  CHECK ((action = 'admit') = (from_ref IS NULL) AND (action = 'admit') = (from_artifact_sha256 IS NULL)),
  CHECK ((action = 'update') = (from_ref <> to_ref)),
  CHECK ((phase = 'applied') = (to_artifact_sha256 IS NOT NULL))) STRICT, WITHOUT ROWID;

CREATE TABLE profile_projection(               -- append-only and gapless, as TG's telegram_projection
  seq INTEGER PRIMARY KEY CHECK (seq >= 1),
  doc TEXT NOT NULL, doc_sha256 TEXT NOT NULL CHECK (length(doc_sha256) = 64),
  prev_sha256 TEXT CHECK (prev_sha256 IS NULL OR length(prev_sha256) = 64),
  registry_rev TEXT NOT NULL CHECK (length(registry_rev) = 64),
  op_id TEXT NOT NULL CHECK (length(op_id) = 64),
  challenge_sha256 TEXT NOT NULL CHECK (length(challenge_sha256) = 64),
  sig TEXT NOT NULL, key_id TEXT NOT NULL CHECK (length(key_id) = 16),
  row_sha256 TEXT NOT NULL CHECK (length(row_sha256) = 64),
  event_id INTEGER NOT NULL UNIQUE REFERENCES events(id),
  CHECK ((seq = 1) = (prev_sha256 IS NULL))) STRICT;

CREATE VIEW authority_event_ids(event_id) AS
  SELECT event_id FROM profile_versions UNION ALL SELECT event_id FROM tool_decisions
  UNION ALL SELECT event_id FROM skill_label_versions UNION ALL SELECT event_id FROM item_updates
  UNION ALL SELECT event_id FROM profile_projection;

-- A BEFORE INSERT trigger runs before conflict resolution, so INSERT OR REPLACE and REPLACE INTO
-- abort here instead of deleting the old row (the DELETE trigger alone needs recursive_triggers).
CREATE TRIGGER profile_versions_next BEFORE INSERT ON profile_versions
  WHEN NEW.version <> (SELECT coalesce(max(version), 0) + 1 FROM profile_versions WHERE target = NEW.target)
    OR EXISTS (SELECT 1 FROM authority_event_ids WHERE event_id = NEW.event_id)
  BEGIN SELECT RAISE(ABORT, 'profile_versions: not the next version, or event already backs a row'); END;
CREATE TRIGGER profile_versions_rollback_target BEFORE INSERT ON profile_versions
  WHEN NEW.rollback_of IS NOT NULL AND NOT EXISTS (SELECT 1 FROM profile_versions
       WHERE target = NEW.target AND version = NEW.rollback_of AND op = 'save')
  BEGIN SELECT RAISE(ABORT, 'profile_versions: rollback_of names no saved version of this target'); END;
CREATE TRIGGER profile_versions_incarnation BEFORE INSERT ON profile_versions
  WHEN NEW.kind = 'custom' AND EXISTS (SELECT 1 FROM profile_versions p WHERE p.target = NEW.target
       AND p.version = NEW.version - 1 AND p.op <> 'delete' AND p.incarnation <> NEW.incarnation)
  BEGIN SELECT RAISE(ABORT, 'profile_versions: a live custom keeps its incarnation'); END;
CREATE TRIGGER profile_versions_incarnation_fresh BEFORE INSERT ON profile_versions
  WHEN NEW.kind = 'custom' AND (NEW.version = 1 OR EXISTS (SELECT 1 FROM profile_versions p
       WHERE p.target = NEW.target AND p.version = NEW.version - 1 AND p.op = 'delete'))
   AND EXISTS (SELECT 1 FROM profile_versions WHERE incarnation = NEW.incarnation)
  BEGIN SELECT RAISE(ABORT, 'profile_versions: a new custom incarnation was used before'); END;
CREATE TRIGGER tool_decisions_next BEFORE INSERT ON tool_decisions
  WHEN NEW.version <> (SELECT coalesce(max(version), 0) + 1 FROM tool_decisions WHERE tool = NEW.tool)
    OR EXISTS (SELECT 1 FROM authority_event_ids WHERE event_id = NEW.event_id)
  BEGIN SELECT RAISE(ABORT, 'tool_decisions: not the next version, or event already backs a row'); END;
CREATE TRIGGER skill_label_versions_next BEFORE INSERT ON skill_label_versions
  WHEN NEW.version <> (SELECT coalesce(max(version), 0) + 1 FROM skill_label_versions WHERE item_id = NEW.item_id)
    OR EXISTS (SELECT 1 FROM authority_event_ids WHERE event_id = NEW.event_id)
  BEGIN SELECT RAISE(ABORT, 'skill_label_versions: not the next version, or event already backs a row'); END;
CREATE TRIGGER item_updates_next BEFORE INSERT ON item_updates
  WHEN NEW.version <> (SELECT coalesce(max(version), 0) + 1 FROM item_updates WHERE unit_id = NEW.unit_id)
    OR EXISTS (SELECT 1 FROM authority_event_ids WHERE event_id = NEW.event_id)
  BEGIN SELECT RAISE(ABORT, 'item_updates: not the next version, or event already backs a row'); END;
CREATE TRIGGER item_updates_phase BEFORE INSERT ON item_updates
  WHEN (NEW.phase = 'approved' AND EXISTS (SELECT 1 FROM item_updates
         WHERE unit_id = NEW.unit_id AND version = NEW.version - 1 AND phase = 'approved'))
    OR (NEW.phase <> 'approved' AND NOT EXISTS (SELECT 1 FROM item_updates p
         WHERE p.unit_id = NEW.unit_id AND p.version = NEW.version - 1 AND p.phase = 'approved'
           AND p.op_id = NEW.op_id AND p.action = NEW.action AND p.from_ref IS NEW.from_ref AND p.to_ref = NEW.to_ref
           AND p.from_artifact_sha256 IS NEW.from_artifact_sha256))
  BEGIN SELECT RAISE(ABORT, 'item_updates: one open approval per unit; applied or abandoned closes exactly it'); END;
-- r7 (C6r F1, F4): authority names every copy an operation switches (6.5b). A copy entry is exactly
-- {copy, from_sha256, to_sha256, to_ref} (four keys; json_type(...) is NULL for an absent key, so absence
-- fails). No install record is stored: it is rebuilt from the copy id, to_ref and the verified bytes.
-- r8 (C7r F4): the outer element's own json_each type must be 'object'; json_type(c.value) re-parsed a
-- string element's decoded text, so a string holding an object passed.
-- r9 (C8r F3): an admit copy comes from no installation, so its from_sha256 is null exactly when the row's is.
CREATE TRIGGER item_updates_copies BEFORE INSERT ON item_updates
  WHEN json_array_length(NEW.copies) = 0
    OR (SELECT count(DISTINCT json_extract(value, '$.copy')) FROM json_each(NEW.copies)) <> json_array_length(NEW.copies)
    OR EXISTS (SELECT 1 FROM json_each(NEW.copies) c WHERE c.type <> 'object'
         OR (SELECT count(*) FROM json_each(c.value)) <> 4
         OR coalesce(json_type(c.value, '$.copy'), '') <> 'text'
         OR coalesce(json_type(c.value, '$.from_sha256'), '') NOT IN ('null', 'text')
         OR coalesce(json_type(c.value, '$.to_sha256'), '') NOT IN ('null', 'text')
         OR coalesce(json_type(c.value, '$.to_ref'), '') NOT IN ('null', 'text')
         OR json_extract(c.value, '$.from_sha256') IS NOT NEW.from_artifact_sha256
         OR json_extract(c.value, '$.to_sha256') IS NOT NEW.to_artifact_sha256
         OR json_extract(c.value, '$.to_ref') IS NOT (CASE WHEN NEW.phase = 'applied' THEN NEW.to_ref END))
    OR (NEW.phase <> 'approved' AND (json_array_length(NEW.copies) IS NOT (SELECT json_array_length(copies)
         FROM item_updates WHERE unit_id = NEW.unit_id AND version = NEW.version - 1)
      OR EXISTS (SELECT 1 FROM json_each(NEW.copies) c WHERE NOT EXISTS (SELECT 1 FROM item_updates p, json_each(p.copies) q
         WHERE p.unit_id = NEW.unit_id AND p.version = NEW.version - 1
           AND json_extract(q.value, '$.copy') = json_extract(c.value, '$.copy')))))
  BEGIN SELECT RAISE(ABORT, 'item_updates: copies are exactly the four keys with the unit digests, to_ref only when applied, unique ids and the approved copy set'); END;
CREATE TRIGGER tool_decisions_copies BEFORE INSERT ON tool_decisions
  WHEN (SELECT count(DISTINCT json_extract(value, '$.copy')) FROM json_each(NEW.copies)) <> json_array_length(NEW.copies)
    OR EXISTS (SELECT 1 FROM json_each(NEW.copies) c WHERE c.type <> 'object'
         OR (SELECT count(*) FROM json_each(c.value)) <> 4
         OR coalesce(json_type(c.value, '$.copy'), '') <> 'text'
         OR coalesce(json_type(c.value, '$.from_sha256'), '') NOT IN ('null', 'text')
         OR coalesce(json_type(c.value, '$.to_sha256'), '') NOT IN ('null', 'text')
         OR coalesce(json_type(c.value, '$.to_ref'), '') NOT IN ('null', 'text')
         OR (json_type(c.value, '$.from_sha256') = 'text' AND length(json_extract(c.value, '$.from_sha256')) <> 64)
         OR (json_type(c.value, '$.to_sha256') = 'text' AND length(json_extract(c.value, '$.to_sha256')) <> 64)
         OR (json_type(c.value, '$.to_sha256') = 'text') <> (json_type(c.value, '$.to_ref') = 'text')
         OR (json_type(c.value, '$.to_ref') = 'text' AND trim(json_extract(c.value, '$.to_ref')) = '')
         OR (NEW.state = 'on' AND json_type(c.value, '$.to_sha256') <> 'text')
         OR (NEW.state = 'off' AND (json_type(c.value, '$.to_sha256') <> 'null'
                                    OR json_type(c.value, '$.from_sha256') <> 'text')))
  BEGIN SELECT RAISE(ABORT, 'tool_decisions: copies are exactly the four keys, unique; on switches every copy in with a ref, off switches every active copy out'); END;
CREATE TRIGGER profile_projection_next BEFORE INSERT ON profile_projection
  WHEN NEW.seq <> (SELECT coalesce(max(seq), 0) + 1 FROM profile_projection)
    OR NEW.prev_sha256 IS NOT (SELECT doc_sha256 FROM profile_projection WHERE seq = NEW.seq - 1)
    OR EXISTS (SELECT 1 FROM authority_event_ids WHERE event_id = NEW.event_id)
  BEGIN SELECT RAISE(ABORT, 'profile_projection: not the next seq, broken chain, or event already backs a row'); END;
CREATE TRIGGER profile_versions_no_update BEFORE UPDATE ON profile_versions
  BEGIN SELECT RAISE(ABORT, 'profile_versions is append-only'); END;
CREATE TRIGGER profile_versions_no_delete BEFORE DELETE ON profile_versions
  BEGIN SELECT RAISE(ABORT, 'profile_versions is append-only'); END;
CREATE TRIGGER tool_decisions_no_update BEFORE UPDATE ON tool_decisions
  BEGIN SELECT RAISE(ABORT, 'tool_decisions is append-only'); END;
CREATE TRIGGER tool_decisions_no_delete BEFORE DELETE ON tool_decisions
  BEGIN SELECT RAISE(ABORT, 'tool_decisions is append-only'); END;
CREATE TRIGGER skill_label_versions_no_update BEFORE UPDATE ON skill_label_versions
  BEGIN SELECT RAISE(ABORT, 'skill_label_versions is append-only'); END;
CREATE TRIGGER skill_label_versions_no_delete BEFORE DELETE ON skill_label_versions
  BEGIN SELECT RAISE(ABORT, 'skill_label_versions is append-only'); END;
CREATE TRIGGER item_updates_no_update BEFORE UPDATE ON item_updates
  BEGIN SELECT RAISE(ABORT, 'item_updates is append-only'); END;
CREATE TRIGGER item_updates_no_delete BEFORE DELETE ON item_updates
  BEGIN SELECT RAISE(ABORT, 'item_updates is append-only'); END;
CREATE TRIGGER profile_projection_no_update BEFORE UPDATE ON profile_projection
  BEGIN SELECT RAISE(ABORT, 'profile_projection is append-only'); END;
CREATE TRIGGER profile_projection_no_delete BEFORE DELETE ON profile_projection
  BEGIN SELECT RAISE(ABORT, 'profile_projection is append-only'); END;
