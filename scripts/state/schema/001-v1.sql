-- writer_min_version: 1
-- Schema v1 (spec D3). Applied by db.mjs migrate(); every later change is a new NNN-*.sql.
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
  -- migration-derived: schema_version, writer_min_version
  -- event-derived: created, enabled, generation, lifecycle_seq, source ('files' until 8527), clock_start,
  --                clean_since, roster_confirmed, roster_dirty, status_log_generation
CREATE TABLE event_kinds(kind TEXT PRIMARY KEY, since_schema INTEGER NOT NULL, owner TEXT NOT NULL, doc TEXT NOT NULL);
CREATE TABLE events(
  id INTEGER PRIMARY KEY,                               -- commit order
  ts TEXT NOT NULL,                                     -- observation time (UTC, ms); may precede an earlier id's ts
  kind TEXT NOT NULL REFERENCES event_kinds(kind),
  subject TEXT NOT NULL, actor TEXT NOT NULL,
  actor_role TEXT NOT NULL CHECK (actor_role IN ('ingest','operator','chief','worker','cron','cp','system')),
  trust TEXT NOT NULL CHECK (trust IN ('signed','system','exec','claim','text')),
  source TEXT NOT NULL, source_key TEXT UNIQUE, writer_head TEXT, pid INTEGER, host TEXT NOT NULL,
  body TEXT NOT NULL CHECK (json_valid(body)), prev TEXT NOT NULL, hash TEXT NOT NULL UNIQUE);
CREATE INDEX events_subject ON events(subject, id);
CREATE INDEX events_kind ON events(kind, id);
CREATE TRIGGER events_no_update BEFORE UPDATE ON events BEGIN SELECT RAISE(ABORT, 'events are append-only'); END;
CREATE TRIGGER events_no_delete BEFORE DELETE ON events BEGIN SELECT RAISE(ABORT, 'events are append-only'); END;

-- Owned, fed in Phase 1.
CREATE TABLE tickets(key TEXT PRIMARY KEY, leg TEXT, doc TEXT,
  state TEXT NOT NULL CHECK (state IN ('live','idle','IDLE-HELD','parked','wrapped','unknown','none')),
  raw_state TEXT, malformed INTEGER NOT NULL DEFAULT 0 CHECK (malformed IN (0,1)),
  lock_seen INTEGER CHECK (lock_seen IN (0,1)), lock_gone_sweeps INTEGER,
  record_present INTEGER NOT NULL CHECK (record_present IN (0,1)),
  event_id INTEGER NOT NULL REFERENCES events(id));
CREATE TABLE ticket_holds(ticket TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('chain-order','gate','file-collision','operator','date','unspecified')),
  on_key TEXT, thread TEXT, reason TEXT NOT NULL CHECK (length(trim(reason)) > 0), owner TEXT NOT NULL,
  set_at TEXT NOT NULL, until_date TEXT, review_by TEXT NOT NULL,
  review_synthetic INTEGER NOT NULL CHECK (review_synthetic IN (0,1)),
  released_event INTEGER REFERENCES events(id), event_id INTEGER NOT NULL REFERENCES events(id),
  PRIMARY KEY (ticket, event_id));
CREATE INDEX ticket_holds_open ON ticket_holds(ticket) WHERE released_event IS NULL;
CREATE TABLE holds(slug TEXT NOT NULL, name TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('row','grant','bad')),
  ticket TEXT, label TEXT, doc TEXT, source TEXT CHECK (source IN ('brief','claim','pr')),
  pr TEXT,                                              -- field five as written; NULL when empty
  granted_at TEXT, grantor TEXT, session TEXT, bytes_sha TEXT,
  event_id INTEGER NOT NULL REFERENCES events(id), PRIMARY KEY (slug, name),
  CHECK ((kind = 'row' AND ticket IS NOT NULL AND source IS NOT NULL)
      OR (kind = 'grant' AND ticket IS NOT NULL AND granted_at IS NOT NULL AND grantor IS NOT NULL)
      OR (kind = 'bad' AND bytes_sha IS NOT NULL)));
CREATE TABLE prs(repo TEXT NOT NULL, number INTEGER NOT NULL, branch TEXT NOT NULL, ticket TEXT,
  author TEXT NOT NULL, head TEXT,
  gh_state TEXT NOT NULL CHECK (gh_state IN ('open','gone','merged','closed')),
  is_draft INTEGER NOT NULL CHECK (is_draft IN (0,1)), is_fork INTEGER NOT NULL CHECK (is_fork IN (0,1)),
  created_at TEXT NOT NULL, slice TEXT, event_id INTEGER NOT NULL REFERENCES events(id), PRIMARY KEY (repo, number));
CREATE INDEX prs_open ON prs(repo, ticket) WHERE gh_state = 'open';
CREATE TABLE queue_docs(doc TEXT PRIMARY KEY, repo TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('active','retired')), event_id INTEGER NOT NULL REFERENCES events(id));
CREATE TABLE queue_holds(doc TEXT NOT NULL REFERENCES queue_docs(doc), name TEXT NOT NULL,
  event_id INTEGER NOT NULL REFERENCES events(id), PRIMARY KEY (doc, name));
-- Owned shadow history (replayed, never reset).
CREATE TABLE roster(scope TEXT PRIMARY KEY, class TEXT NOT NULL CHECK (class IN ('a','b','c','d','g')),
  state TEXT NOT NULL CHECK (state IN ('required','retired')), event_id INTEGER NOT NULL REFERENCES events(id));
CREATE TABLE shadow_open(class TEXT NOT NULL, subject TEXT NOT NULL, since TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('open','explained')), event_id INTEGER NOT NULL REFERENCES events(id),
  PRIMARY KEY (class, subject));
CREATE TABLE open_gaps(scope TEXT PRIMARY KEY REFERENCES roster(scope), since TEXT NOT NULL, why TEXT NOT NULL,
  until TEXT,                     -- a closing sample must be later than this; only grows while open (D8); NULL = any
  until_mono TEXT CHECK (until_mono IS NULL OR json_valid(until_mono)),  -- {boot: largest witness} while open (D8)
  event_id INTEGER NOT NULL REFERENCES events(id));
CREATE TABLE shadow_subjects(class TEXT NOT NULL, subject TEXT NOT NULL,   -- class (c) pending baseline (D7)
  pending_since TEXT NOT NULL, event_id INTEGER NOT NULL REFERENCES events(id), PRIMARY KEY (class, subject));

-- DDL only in Phase 1 (writers after 8524, reconciliation U6); unchanged from r2.
CREATE TABLE merges(repo TEXT NOT NULL, number INTEGER NOT NULL, ticket TEXT NOT NULL, slice TEXT, sha TEXT NOT NULL,
  contract TEXT NOT NULL CHECK (contract IN ('yes','no')), remaining TEXT,
  event_id INTEGER NOT NULL REFERENCES events(id), PRIMARY KEY (repo, number, ticket),
  CHECK (contract = 'yes' OR (remaining IS NOT NULL AND length(trim(remaining)) >= 10)));
CREATE TABLE slices(ticket TEXT NOT NULL, slice TEXT NOT NULL, spec TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('open','merged','dropped')), repo TEXT, pr INTEGER,
  event_id INTEGER NOT NULL REFERENCES events(id), PRIMARY KEY (ticket, slice));
CREATE TABLE config_files(path TEXT PRIMARY KEY, sha TEXT, backup TEXT,
  acked_event INTEGER REFERENCES events(id), event_id INTEGER NOT NULL REFERENCES events(id));
CREATE TABLE tracks(id TEXT PRIMARY KEY, title TEXT NOT NULL, meaning TEXT, scope TEXT,
  floor_pct INTEGER NOT NULL CHECK (floor_pct BETWEEN 0 AND 100), priority INTEGER NOT NULL,
  merge TEXT NOT NULL CHECK (merge IN ('open','hold')), embargo INTEGER NOT NULL DEFAULT 0 CHECK (embargo IN (0,1)),
  focus_until TEXT, generation INTEGER NOT NULL, event_id INTEGER NOT NULL REFERENCES events(id));
CREATE TABLE directives(ticket TEXT NOT NULL, seq INTEGER NOT NULL, min_generation INTEGER NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('pending','acked','superseded')), author TEXT NOT NULL, acked_by TEXT,
  body TEXT NOT NULL CHECK (json_valid(body)), event_id INTEGER NOT NULL REFERENCES events(id),
  PRIMARY KEY (ticket, seq));
CREATE TABLE merge_queue(repo TEXT NOT NULL, base TEXT NOT NULL, pr INTEGER NOT NULL, head TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('intent','in_flight','unknown','merged','released')), domain TEXT,
  event_id INTEGER NOT NULL REFERENCES events(id), PRIMARY KEY (repo, base, pr, head));
CREATE TABLE chief_leases(run_id TEXT PRIMARY KEY, logical_name TEXT NOT NULL, role TEXT NOT NULL,
  generation INTEGER NOT NULL, predecessor_run_id TEXT,
  state TEXT NOT NULL CHECK (state IN ('registered','pending','fenced','retired')), state_reason TEXT,
  epoch INTEGER NOT NULL DEFAULT 0, event_id INTEGER NOT NULL REFERENCES events(id));

-- Cache (CACHE_TABLES): progress and freshness only; empty after replay or cache-reset.
CREATE TABLE cache_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);  -- 'epoch' (caches (re)started), 'lease' (D4, run only)
CREATE TABLE ingest_runs(run TEXT PRIMARY KEY, started TEXT NOT NULL, ended TEXT,
  kind TEXT NOT NULL CHECK (kind IN ('initial','incremental')),
  outcome TEXT CHECK (outcome IN ('complete','budget-hit','empty','stopped')),   -- NULL while running or if killed
  inputs_complete INTEGER CHECK (inputs_complete IN (0,1)),  -- 1 only if every selected scope and source was complete
  ms INTEGER, selected INTEGER, discarded TEXT, drops INTEGER, skips INTEGER, stale_assessments INTEGER,
  max_txn_ms INTEGER, busy_ms INTEGER);
CREATE TABLE ingest_obs(obs TEXT NOT NULL, scope TEXT NOT NULL, run TEXT NOT NULL, lo TEXT NOT NULL,
  phase TEXT NOT NULL CHECK (phase IN ('applied','assessed','discarded')), why TEXT,
  ok INTEGER NOT NULL, complete INTEGER NOT NULL, rows INTEGER NOT NULL, skipped TEXT, ms INTEGER NOT NULL,
  PRIMARY KEY (obs, scope));
CREATE INDEX ingest_obs_scope ON ingest_obs(scope, lo);
CREATE TABLE scope_obs(scope TEXT PRIMARY KEY, obs TEXT NOT NULL, lo INTEGER NOT NULL, hi INTEGER NOT NULL);
CREATE TABLE skip_seen(id TEXT PRIMARY KEY, run TEXT NOT NULL REFERENCES ingest_runs(run), at TEXT NOT NULL);
  -- one row per imported skip token, inserted in the transaction that adds it to ingest_runs.skips (D6 step 4);
  -- pruned with its run as one unit, these rows first (D6 step 7)
CREATE TABLE pending_assess(obs TEXT PRIMARY KEY, doc TEXT NOT NULL, generation INTEGER NOT NULL, lo INTEGER NOT NULL,
  db_unowned TEXT NOT NULL CHECK (json_valid(db_unowned)), snap TEXT NOT NULL, snap_sha TEXT NOT NULL,
  created TEXT NOT NULL);
CREATE TABLE cursor(source TEXT PRIMARY KEY, log_generation INTEGER NOT NULL, dev_ino TEXT NOT NULL,
  offset INTEGER NOT NULL, prefix_sha TEXT NOT NULL, verified TEXT NOT NULL);
CREATE TABLE assessment(class TEXT NOT NULL, scope TEXT NOT NULL, generation INTEGER NOT NULL,
  last_try TEXT NOT NULL, last_ok TEXT, ok INTEGER NOT NULL, sample TEXT,
  ok_boot TEXT, ok_mono INTEGER,  -- the witness of the sample that set last_ok (D8)
  PRIMARY KEY (class, scope));
CREATE TABLE pr_seen(repo TEXT NOT NULL, number INTEGER NOT NULL, last_seen TEXT NOT NULL, PRIMARY KEY (repo, number));

-- Views.
CREATE VIEW v_pr_owner AS SELECT p.repo, p.number, p.ticket, t.state AS owner_state, t.leg
  FROM prs p LEFT JOIN tickets t ON t.key = p.ticket WHERE p.gh_state = 'open';
CREATE VIEW v_unowned_open_prs AS                       -- orphan-pr-check.sh's rule, per chief doc (I9)
  SELECT d.doc, p.repo, p.number, p.branch, p.ticket, p.is_draft
  FROM queue_docs d JOIN prs p ON p.repo = d.repo
  WHERE d.state = 'active' AND p.gh_state = 'open' AND p.is_fork = 0
    AND instr(lower(p.author), 'dependabot') = 0
    AND substr(p.branch, 1, 11) <> 'dependabot/'        -- case-sensitive, as jq startswith
    AND NOT EXISTS (SELECT 1 FROM tickets t WHERE t.key = p.ticket AND t.record_present = 1
                    AND t.state NOT IN ('wrapped','none'))
    AND NOT EXISTS (SELECT 1 FROM queue_holds q WHERE q.doc = d.doc
                    AND (q.name = CAST(p.number AS TEXT) OR q.name = p.ticket));
CREATE VIEW v_hold_review_due AS SELECT * FROM ticket_holds
  WHERE released_event IS NULL AND review_by <= strftime('%Y-%m-%dT%H:%M:%SZ','now');
CREATE VIEW v_partial_merges AS SELECT ticket, repo, number, slice, remaining FROM merges WHERE contract = 'no';
CREATE VIEW v_dispatch_blocked AS
  SELECT s.ticket, s.slice, 'slice merged in #' || s.pr AS why FROM slices s WHERE s.state = 'merged';

-- Phase 1 kinds (28).
INSERT INTO event_kinds(kind, since_schema, owner, doc) VALUES
  ('state.enable', 1, 'state', 'generation up, enabled, freshness caches emptied'),
  ('state.disable', 1, 'state', 'enabled off'),
  ('state.migrate', 1, 'state', 'one schema migration applied'),
  ('state.cache-reset', 1, 'state', 'every cache table emptied'),
  ('ticket.record', 1, 'state', 'worker record transition'),
  ('ticket.held', 1, 'state', 'hold row from the status log'),
  ('ticket.hold-released', 1, 'state', 'hold-release row from the status log'),
  ('pr.seen', 1, 'state', 'open PR first seen or changed'),
  ('pr.gone', 1, 'state', 'PR absent from a complete read'),
  ('hold.row', 1, 'state', 'holds register row, grant or bad file'),
  ('hold.gone', 1, 'state', 'holds register entry removed'),
  ('queue.doc', 1, 'state', 'chief doc seen or retired'),
  ('queue.held', 1, 'state', 'queue hold appeared'),
  ('queue.unheld', 1, 'state', 'queue hold disappeared'),
  ('ingest.cursor-generation', 1, 'state', 'status-log cursor generation started'),
  ('ingest.discontinuity', 1, 'state', 'status-log continuity lost'),
  ('ingest.rebase', 1, 'state', 'operator status-log rebase'),
  ('ingest.dropped', 1, 'state', 'spool loss marker imported'),
  ('shadow.scope-add', 1, 'state', 'roster scope added'),
  ('shadow.scope-retire', 1, 'state', 'roster scope retired'),
  ('shadow.roster-confirm', 1, 'state', 'operator confirmed the roster'),
  ('shadow.pending', 1, 'state', 'class (c) pending baseline'),
  ('shadow.diff', 1, 'state', 'counted difference opened'),
  ('shadow.clear', 1, 'state', 'counted difference cleared by a match'),
  ('shadow.explain', 1, 'state', 'counted difference explained by the operator'),
  ('shadow.gap-open', 1, 'state', 'coverage gap opened or extended'),
  ('shadow.gap-close', 1, 'state', 'coverage gap closed'),
  ('shadow.clock-start', 1, 'state', 'shadow clock started');
