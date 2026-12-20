-- 005-hook-runs.sql (T1): creates meta (min_reader 1, min_writer 1) and imports; the HK§5.3 contract
-- Spec himmel-3db-sqlite-storage r24, verbatim; staged here by the storage foundation so that no live
-- opener applies it before its switch slice. Opened only through scripts/lib/sqlite-store.mjs.
-- min_reader: 1
-- min_writer: 1
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE imports(store TEXT PRIMARY KEY, epoch INTEGER NOT NULL CHECK (epoch > 0),
  source_sha256 TEXT NOT NULL, rows INTEGER NOT NULL,
  equal INTEGER NOT NULL CHECK (equal = 1), archive TEXT NOT NULL, station TEXT NOT NULL, at TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'open' CHECK (state IN ('open','closing')));
CREATE TABLE hook_chains(chain_sha TEXT PRIMARY KEY, members TEXT NOT NULL CHECK (json_valid(members)));
CREATE TABLE hook_runs(
  id INTEGER PRIMARY KEY, ts TEXT NOT NULL, day TEXT NOT NULL,
  harness TEXT NOT NULL, event TEXT NOT NULL, tool TEXT, session TEXT, repo TEXT,
  engine TEXT NOT NULL CHECK (engine IN ('node','himmel-core')), engine_version TEXT NOT NULL,
  verdict TEXT NOT NULL CHECK (verdict IN ('allow','deny','ask','error')), deny_member TEXT,
  exit_code INTEGER NOT NULL, elapsed_ms INTEGER NOT NULL, slow INTEGER NOT NULL CHECK (slow IN (0,1)),
  chain_sha TEXT NOT NULL REFERENCES hook_chains(chain_sha),
  member_ms TEXT NOT NULL CHECK (json_valid(member_ms)),        -- [ms, …] in chain order, every run
  member_outcome TEXT NOT NULL,                                  -- one letter per member, every run
  -- Amendment 1 section 3.8: RVG section 5's four nullable columns.
  fail_class TEXT CHECK (fail_class IS NULL OR fail_class IN ('interrupted','timeout','killed','not-found',
    'permission','no-such-file','syntax','usage','network','git','no-match','other')),
  fail_exit INTEGER,
  fail_program TEXT CHECK (fail_program IS NULL OR (length(fail_program) BETWEEN 1 AND 40
    AND fail_program NOT GLOB '*[^A-Za-z0-9._+-]*' AND fail_program GLOB '[A-Za-z0-9]*')),
  fail_excerpt TEXT CHECK (fail_excerpt IS NULL OR length(fail_excerpt) <= 200));
CREATE INDEX hook_runs_fail ON hook_runs(day, fail_class) WHERE fail_class IS NOT NULL;
CREATE INDEX hook_runs_day ON hook_runs(day, event, verdict);
CREATE TABLE hook_run_members(run_id INTEGER NOT NULL REFERENCES hook_runs(id) ON DELETE CASCADE,
  ord INTEGER NOT NULL, budget INTEGER, occurrence INTEGER, reason TEXT, deny_line TEXT,
  PRIMARY KEY (run_id, ord));                                    -- heavy fields: deny or slow runs only
CREATE TABLE guard_events(id INTEGER PRIMARY KEY, ts TEXT NOT NULL, day TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('classifier-denial','chain-skip','launch-refusal')),
  session TEXT, hook TEXT, detail TEXT NOT NULL CHECK (json_valid(detail)));
CREATE INDEX guard_events_day ON guard_events(day, kind);
-- 'integrity-bypass' joins the CHECK only through OR-1's chosen option, in its own additive migration.
