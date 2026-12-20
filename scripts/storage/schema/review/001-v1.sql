-- scripts/review/schema/001-v1.sql (R2). min_reader 1, min_writer 1.
-- Spec himmel-3db-sqlite-storage r24, verbatim; staged here by the storage foundation so that no live
-- opener applies it before its switch slice. Opened only through scripts/lib/sqlite-store.mjs.
-- min_reader: 1
-- min_writer: 1
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE imports(store TEXT PRIMARY KEY, epoch INTEGER NOT NULL CHECK (epoch > 0),
  source_sha256 TEXT NOT NULL, rows INTEGER NOT NULL,
  equal INTEGER NOT NULL CHECK (equal = 1), archive TEXT NOT NULL, station TEXT NOT NULL, at TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'open' CHECK (state IN ('open','closing')));
CREATE TABLE ledger(
  id INTEGER PRIMARY KEY, kind TEXT NOT NULL, ts TEXT CHECK (ts IS NOT NULL OR kind = 'lineage'),  -- R15-F16
  branch TEXT, head TEXT CHECK (head IS NULL OR length(head) = 40), head_abbrev TEXT,
  pr INTEGER, artifact TEXT, model TEXT, perspective TEXT, finding_id TEXT,
  body TEXT NOT NULL CHECK (json_valid(body)));
CREATE INDEX ledger_branch ON ledger(branch, kind, id);
CREATE INDEX ledger_finding_key ON ledger(head, finding_id, artifact, perspective) WHERE kind IN ('finding','amend');
CREATE INDEX ledger_finding ON ledger(finding_id, artifact, perspective) WHERE kind IN ('finding','amend');  -- re-keys across heads (R2-S10)
CREATE INDEX ledger_model_key ON ledger(head, model, kind);
CREATE INDEX ledger_pr ON ledger(pr, kind) WHERE pr IS NOT NULL;
CREATE VIEW v_findings AS SELECT * FROM ledger WHERE kind = 'finding';
CREATE VIEW v_amends AS SELECT * FROM ledger WHERE kind = 'amend';
CREATE VIEW v_comment_reviews AS SELECT * FROM ledger WHERE kind = 'comments';
CREATE TABLE ledger_archive(file TEXT NOT NULL, seq INTEGER NOT NULL CHECK (seq > 0), kind TEXT,
  body TEXT NOT NULL CHECK (json_valid(body)), PRIMARY KEY (file, seq)) WITHOUT ROWID;  -- R17-F23: never a gate input
CREATE TABLE ledger_archive_files(file TEXT PRIMARY KEY, sha256 TEXT NOT NULL, lines INTEGER NOT NULL);

-- scripts/storage/schema/review/001-v1.sql, appended after r24 D3's 001 text (amendment 1, section 3).
-- RVG r22 section 5, verbatim. Typed tables (MP lock; X1: rebuildable review history).
CREATE TABLE round_decisions(
  id INTEGER PRIMARY KEY,
  ledger_id INTEGER UNIQUE REFERENCES ledger(id),
  ts TEXT NOT NULL, key_type TEXT NOT NULL CHECK (key_type IN ('branch','outside')), branch TEXT NOT NULL,
  head TEXT NOT NULL CHECK (typeof(head) = 'text' AND instr(head, char(0)) = 0
    AND length(head) = 40 AND head NOT GLOB '*[^0-9a-f]*'),
  pr INTEGER CHECK (pr IS NULL OR (typeof(pr) = 'integer' AND pr > 0)),
  mode TEXT NOT NULL CHECK (mode IN ('record','gate')),
  round INTEGER NOT NULL CHECK (typeof(round) = 'integer' AND round >= 0),
  decision TEXT NOT NULL CHECK (decision IN ('open','skip','hold','release')),
  rule TEXT NOT NULL CHECK (rule IN ('first','full','rewrite','anchor','off','carried','trust-path','pair',
    'floor','rv1','repeat-stop','growth','cap','ceiling','release','reuse','outside')),
  carried_from TEXT CHECK ((decision = 'skip') = (carried_from IS NOT NULL)),
  prev_head TEXT CHECK (prev_head IS NULL OR (typeof(prev_head) = 'text' AND instr(prev_head, char(0)) = 0
    AND length(prev_head) = 40 AND prev_head NOT GLOB '*[^0-9a-f]*')),
  r_scope TEXT CHECK (r_scope IS NULL OR r_scope IN ('full','delta','none')),
  accepted_blocking INTEGER CHECK (accepted_blocking IS NULL
    OR (typeof(accepted_blocking) = 'integer' AND accepted_blocking >= 0)),
  nogo_at_prev INTEGER CHECK (nogo_at_prev IN (0, 1)),
  increment_class TEXT CHECK (increment_class IS NULL OR increment_class IN
    ('carried','tests','comments','docs','merge-resolution','fix','work')),
  production_code INTEGER CHECK (production_code IN (0, 1)),
  exclusions TEXT CHECK (exclusions IS NULL OR json_valid(exclusions)),
  requires TEXT CHECK (requires IS NULL OR json_valid(requires)),
  ceiling INTEGER CHECK (ceiling IS NULL OR (typeof(ceiling) = 'integer' AND ceiling >= 0)), qid TEXT,
  phase TEXT CHECK (phase IS NULL OR phase IN ('attempt','confirmed')),
  CHECK (decision <> 'skip' OR (prev_head IS NOT NULL AND carried_from = prev_head)),
  CHECK ((decision = 'release') = (phase IS NOT NULL)),
  CHECK (decision <> 'release' OR rule = 'ceiling'),
  CHECK (rule <> 'release' OR decision = 'open'),
  CHECK ((qid IS NOT NULL) = (decision = 'release' OR rule = 'release')),
  CHECK ((key_type = 'outside') = (rule = 'outside')),
  CHECK (key_type = 'branch' OR (pr IS NOT NULL AND branch = 'outside-' || pr)));
CREATE INDEX round_decisions_head ON round_decisions(head, id);
CREATE INDEX round_decisions_ts ON round_decisions(ts);
CREATE INDEX round_decisions_release ON round_decisions(branch, qid) WHERE decision = 'release';

CREATE TABLE judge_verdicts(
  id INTEGER PRIMARY KEY,
  record_sha256 TEXT NOT NULL UNIQUE CHECK (length(record_sha256) = 64),
  ts TEXT NOT NULL CHECK (typeof(ts) = 'text' AND instr(ts, char(0)) = 0
    AND ts GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z'),
  repo TEXT NOT NULL, branch TEXT, head TEXT NOT NULL,
  pr INTEGER CHECK (pr IS NULL OR (typeof(pr) = 'integer' AND pr > 0)),
  qid TEXT NOT NULL, name TEXT NOT NULL,
  verdict TEXT NOT NULL CHECK (verdict IN ('GO','NO-GO')),
  model TEXT, effort TEXT, cause TEXT, prior TEXT,
  flipped INTEGER CHECK (flipped IN (0, 1)), lane TEXT,
  delta_noop INTEGER CHECK (delta_noop IN (0, 1)));
CREATE INDEX judge_verdicts_model ON judge_verdicts(model, ts);
CREATE INDEX judge_verdicts_head ON judge_verdicts(repo, head, verdict, ts);

CREATE TABLE round_history(
  id INTEGER PRIMARY KEY,
  source TEXT NOT NULL CHECK (source IN ('emp-2.3','ledger')),
  branch TEXT NOT NULL, round INTEGER NOT NULL CHECK (round >= 1), ts TEXT NOT NULL,
  prev_round INTEGER NOT NULL CHECK (prev_round >= 1 AND prev_round < round),
  prev_head TEXT NOT NULL CHECK (length(prev_head) = 40),
  head TEXT NOT NULL CHECK (length(head) = 40),
  emp_change TEXT CHECK (emp_change IS NULL OR emp_change IN ('docs/comments-only','tests/ci-only',
    'tests+docs/comments','merge-main-only','code','code+merge-main','not-descendant','same-head','unknown')),
  emp_prev_held TEXT CHECK (emp_prev_held IS NULL OR emp_prev_held IN
    ('clean','sug-only','accepted-blocking','false-positive','blocking-other')),
  emp_acc INTEGER, emp_acc_crit INTEGER,
  emp_rule_e_skip INTEGER CHECK (emp_rule_e_skip IS NULL OR emp_rule_e_skip IN (0, 1)),
  increment_class TEXT CHECK (increment_class IS NULL OR increment_class IN
    ('carried','tests','comments','docs','merge-resolution','fix','work')),
  production_code INTEGER CHECK (production_code IS NULL OR production_code IN (0, 1)),
  prev_accepted_blocking INTEGER,
  shipped_step_a TEXT CHECK (shipped_step_a IS NULL OR shipped_step_a IN ('open','skip')),
  shipped_rule TEXT,
  missing_inputs TEXT NOT NULL CHECK (json_valid(missing_inputs)),
  CHECK ((source = 'emp-2.3') = (emp_change IS NOT NULL AND emp_rule_e_skip IS NOT NULL
                                 AND emp_acc IS NOT NULL AND emp_acc_crit IS NOT NULL)),
  CHECK ((shipped_step_a IS NULL) = (increment_class IS NULL)),
  UNIQUE (source, branch, round));
CREATE INDEX round_history_ts ON round_history(ts);
CREATE TABLE round_history_heads(
  history_id INTEGER NOT NULL REFERENCES round_history(id) ON DELETE CASCADE,
  ord INTEGER NOT NULL CHECK (ord >= 0),
  head TEXT NOT NULL CHECK (length(head) = 40),
  PRIMARY KEY (history_id, ord), UNIQUE (history_id, head));
CREATE TABLE round_history_findings(
  history_id INTEGER NOT NULL,
  head TEXT NOT NULL,
  finding_key TEXT NOT NULL,
  ledger_id INTEGER REFERENCES ledger(id),
  model TEXT NOT NULL,
  severity TEXT NOT NULL CHECK (severity IN ('crit','imp','sug','none')),
  mp_severity TEXT NOT NULL CHECK (mp_severity IN ('crit','imp','sug','none')),
  emp_local INTEGER NOT NULL CHECK (emp_local = (model IN ('codex','claude','claude-floor'))),
  emp_accepted INTEGER NOT NULL CHECK (emp_accepted IN (0, 1) AND emp_accepted <= emp_local),
  mp_accepted INTEGER NOT NULL CHECK (mp_accepted IN (0, 1)
                                      AND (mp_accepted = 0 OR mp_severity IN ('crit','imp'))),
  PRIMARY KEY (history_id, finding_key),
  FOREIGN KEY (history_id, head) REFERENCES round_history_heads(history_id, head) ON DELETE CASCADE);
