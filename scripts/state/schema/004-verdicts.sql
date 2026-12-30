-- writer_min_version: 1
-- additive: 1
-- One row per judge paper. A cache of the verdict folders, filled by scripts/state/verdicts.mjs: the files stay the record.
CREATE TABLE verdicts(path TEXT PRIMARY KEY, qid TEXT NOT NULL, name TEXT NOT NULL, stamp TEXT NOT NULL,
  pr INTEGER, repo TEXT, branch TEXT, head TEXT, verdict TEXT CHECK (verdict IN ('GO','NO-GO')),
  model TEXT, written_at TEXT, cause TEXT, points TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(points)));
CREATE INDEX verdicts_head ON verdicts(head);
CREATE INDEX verdicts_pr ON verdicts(pr);
