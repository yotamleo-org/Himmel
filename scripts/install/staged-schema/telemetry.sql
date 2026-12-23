-- himmel-telemetry.db, next free migration (A2). Additive; every table bounded.
CREATE TABLE station_scans(
  id INTEGER PRIMARY KEY, ts TEXT NOT NULL, day TEXT NOT NULL, station TEXT NOT NULL,
  trigger TEXT NOT NULL CHECK (trigger IN ('setup','update','manual','ui')),
  scanner_version TEXT NOT NULL, duration_ms INTEGER NOT NULL CHECK (duration_ms >= 0),
  complete INTEGER NOT NULL CHECK (complete IN (0,1)),
  isolation TEXT NOT NULL CHECK (isolation IN ('bwrap','sandbox-exec','none')),   -- 6.6 sandbox kinds
  hardware TEXT NOT NULL CHECK (json_valid(hardware)),          -- cores, ram, disk, os, arch
  skipped TEXT NOT NULL CHECK (json_valid(skipped)),
  doc_sha256 TEXT NOT NULL UNIQUE CHECK (length(doc_sha256) = 64));
CREATE TABLE station_inventory(
  scan_id INTEGER NOT NULL REFERENCES station_scans(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('harness','provider','cli','runtime','vm-backend','optional-tool')),
  name TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('present','absent','error','unknown','skipped')),
  probe TEXT NOT NULL CHECK (probe IN ('path','file','version-sandboxed','none')),
  version TEXT, path TEXT,
  detail TEXT NOT NULL CHECK (json_valid(detail)),
  PRIMARY KEY (scan_id, kind, name),
  CHECK (state NOT IN ('present') OR probe <> 'none')) STRICT;
CREATE TRIGGER station_inventory_sandboxed BEFORE INSERT ON station_inventory
  WHEN NEW.probe = 'version-sandboxed'
   AND coalesce((SELECT isolation FROM station_scans WHERE id = NEW.scan_id), 'none') = 'none'
  BEGIN SELECT RAISE(ABORT, 'station_inventory: an executed probe needs a sandboxed scan'); END;
-- A stored scan is immutable (r5, C4r F10): the writer stores a new scan, reaping deletes whole scans.
-- These are consistency checks on a derived, user-writable database, not integrity (6.6).
CREATE TRIGGER station_scans_no_update BEFORE UPDATE ON station_scans
  BEGIN SELECT RAISE(ABORT, 'station_scans: a stored scan is immutable'); END;
CREATE TRIGGER station_inventory_no_update BEFORE UPDATE ON station_inventory
  BEGIN SELECT RAISE(ABORT, 'station_inventory: rows of a stored scan are immutable'); END;
CREATE TABLE skill_registry(
  scan_id INTEGER NOT NULL REFERENCES station_scans(id) ON DELETE CASCADE,
  item_id TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('plugin','skill','command','agent','mcp-server','cli-tool')),
  name TEXT NOT NULL,
  provenance TEXT NOT NULL CHECK (provenance IN ('himmel-builtin','user-system','plugin','repo-local')),
  vendored INTEGER NOT NULL CHECK (vendored IN (0,1)),          -- 1 = upstream code Himmel pins or carries
  origin TEXT NOT NULL, harness TEXT NOT NULL, path TEXT, parent_item TEXT,
  unit_id TEXT,                                                 -- installable unit (6.2a); NULL = none
  content_sha256 TEXT, description TEXT,
  description_source TEXT NOT NULL CHECK (description_source IN ('operator','frontmatter','manifest','registry','none')),
  usage TEXT,
  usage_source TEXT NOT NULL CHECK (usage_source IN ('operator','item-metadata','skill-body','none')),
  upstream_url TEXT,
  update_channel TEXT NOT NULL CHECK (update_channel IN ('himmel-pin','himmel-release','marketplace','none')),
  install_state TEXT NOT NULL CHECK (install_state IN
    ('current','behind-pin','ahead-of-pin','not-installed','not-applicable','unknown')),   -- r10: pin status only
  installed_version TEXT, installed_ref TEXT,
  pinned_version TEXT,                                          -- the declared pin: a tag, a commit or a plugin version
  pinned_ref TEXT,                                              -- the resolved commit; NULL until Check for updates
  routing_chars INTEGER, est_tokens INTEGER, found_in TEXT NOT NULL CHECK (json_valid(found_in)),
  copy_id TEXT,                                                 -- r10 (C9r F6): the governed copy the row is read from
  copy_state TEXT CHECK (copy_state IS NULL OR copy_state IN ('intact','modified','pointer-mismatch','unverified')),
  PRIMARY KEY (scan_id, item_id),
  CHECK (vendored = 0 OR upstream_url IS NOT NULL),
  CHECK (update_channel <> 'himmel-pin' OR (vendored = 1 AND (pinned_ref IS NOT NULL OR pinned_version IS NOT NULL))),
  CHECK ((update_channel = 'none') = (unit_id IS NULL)),
  CHECK (update_channel IN ('himmel-pin','himmel-release') OR install_state IN ('not-applicable','not-installed','unknown')),
  CHECK (install_state NOT IN ('behind-pin','ahead-of-pin')
         OR (installed_ref IS NOT NULL AND pinned_ref IS NOT NULL AND installed_ref <> pinned_ref)),
  CHECK (install_state <> 'current'
         OR (installed_ref IS NOT NULL AND pinned_ref IS NOT NULL AND installed_ref = pinned_ref)),
  CHECK (installed_ref IS NULL OR trim(installed_ref, ' ' || char(9, 10, 13)) <> ''),   -- r7 (C6r F11)
  CHECK (pinned_ref IS NULL OR trim(pinned_ref, ' ' || char(9, 10, 13)) <> ''),
  CHECK ((copy_id IS NULL) = (copy_state IS NULL))) STRICT;
-- r10 (C9r F6): copy integrity is its own column, never folded into the pin status; a copy the scan could not
-- read through its expected generation contributes no child item.
CREATE TRIGGER skill_registry_unread_copy BEFORE INSERT ON skill_registry
  WHEN NEW.parent_item IS NOT NULL AND EXISTS (SELECT 1 FROM skill_registry p WHERE p.scan_id = NEW.scan_id
       AND p.item_id = NEW.parent_item AND p.copy_state IN ('pointer-mismatch','unverified'))
  BEGIN SELECT RAISE(ABORT, 'skill_registry: a copy that was not read through its generation has no child items'); END;
-- r11 (C10r F5): the same rule from the parent's side, so it holds in either insert order (INSERT OR REPLACE of the
-- parent fires it too), and a stored row is never updated, so no later write can undo it.
CREATE TRIGGER skill_registry_unread_parent BEFORE INSERT ON skill_registry
  WHEN NEW.copy_state IN ('pointer-mismatch','unverified') AND EXISTS (SELECT 1 FROM skill_registry ch
       WHERE ch.scan_id = NEW.scan_id AND ch.parent_item = NEW.item_id)
  BEGIN SELECT RAISE(ABORT, 'skill_registry: a copy that was not read through its generation has no child items'); END;
CREATE TRIGGER skill_registry_no_update BEFORE UPDATE ON skill_registry
  BEGIN SELECT RAISE(ABORT, 'skill_registry: rows of a stored scan are immutable'); END;
CREATE INDEX skill_registry_prov ON skill_registry(scan_id, provenance, kind);
CREATE TABLE item_update_checks(                               -- latest explicit check per item; networked
  station TEXT NOT NULL, item_id TEXT NOT NULL, unit_id TEXT NOT NULL,
  checked_at TEXT NOT NULL,
  channel TEXT NOT NULL CHECK (channel IN ('himmel-pin','himmel-release','marketplace')),
  installed_ref TEXT, pinned_ref TEXT, upstream_latest TEXT,
  install_state TEXT NOT NULL CHECK (install_state IN
    ('current','behind-pin','ahead-of-pin','not-installed','not-applicable','unknown')),   -- r10: pin status only
  upstream_state TEXT NOT NULL CHECK (upstream_state IN
    ('at-pin','upstream-ahead','current','marketplace-differs','not-applicable','unknown','error')),
  detail TEXT NOT NULL CHECK (json_valid(detail)),
  PRIMARY KEY (station, item_id),
  CHECK (install_state NOT IN ('behind-pin','ahead-of-pin')
         OR (installed_ref IS NOT NULL AND pinned_ref IS NOT NULL AND installed_ref <> pinned_ref)),
  CHECK (install_state <> 'current'
         OR (installed_ref IS NOT NULL AND pinned_ref IS NOT NULL AND installed_ref = pinned_ref)),
  CHECK (channel <> 'marketplace' OR install_state IN ('not-applicable','not-installed','unknown')),
  CHECK (upstream_state NOT IN ('at-pin','upstream-ahead') OR channel = 'himmel-pin'),
  CHECK (upstream_state NOT IN ('at-pin','upstream-ahead') OR (pinned_ref IS NOT NULL AND upstream_latest IS NOT NULL)),
  CHECK (upstream_state NOT IN ('current','marketplace-differs') OR channel = 'marketplace'),
  CHECK ((upstream_state = 'not-applicable') = (channel = 'himmel-release')),
  CHECK (upstream_state <> 'upstream-ahead' OR upstream_latest IS NOT NULL),
  -- r7 (C6r F11): the writer stores a missing or blank observation as NULL and the schema refuses blanks;
  -- a marketplace outcome compares the installed version with the listed one, both known, and states only
  -- equality or difference (marketplace-differs), never a direction.
  CHECK (installed_ref IS NULL OR trim(installed_ref, ' ' || char(9, 10, 13)) <> ''),
  CHECK (pinned_ref IS NULL OR trim(pinned_ref, ' ' || char(9, 10, 13)) <> ''),
  CHECK (upstream_latest IS NULL OR trim(upstream_latest, ' ' || char(9, 10, 13)) <> ''),
  CHECK (upstream_state NOT IN ('current','marketplace-differs')
         OR (installed_ref IS NOT NULL AND upstream_latest IS NOT NULL)),
  CHECK (upstream_state <> 'current' OR installed_ref = upstream_latest),
  CHECK (upstream_state <> 'marketplace-differs' OR installed_ref <> upstream_latest)) STRICT;
CREATE TABLE profile_catalog(                                   -- display projection, replaced on every sync
  target TEXT NOT NULL,                                         -- builtin:<harness>:<name> | custom:<name>
  harness TEXT NOT NULL CHECK (harness IN ('claude','antigravity','codex')),
  origin TEXT NOT NULL CHECK (origin IN ('builtin','custom')),
  envelope_class TEXT NOT NULL, locked INTEGER NOT NULL CHECK (locked IN (0,1)),
  projection_seq INTEGER, override_version INTEGER,
  title TEXT NOT NULL, purpose TEXT NOT NULL, plain TEXT NOT NULL,
  effective TEXT NOT NULL CHECK (json_valid(effective)),
  estimate TEXT NOT NULL CHECK (json_valid(estimate)),          -- 6.8
  budget INTEGER,
  state TEXT NOT NULL CHECK (state IN ('ok','reduced','unavailable','hidden')),
  reasons TEXT NOT NULL CHECK (json_valid(reasons)),
  computed_at TEXT NOT NULL,
  PRIMARY KEY (target, harness)) STRICT;
