-- 005-release-decisions.sql (S3). Additive. event kinds release.request, release.ruling, release.event,
-- writer_min_version: 2
-- min_reader: 2
-- min_writer: 2
-- release.version-write, release.import, release.import-abort, release.reset. Every event-backed table carries
-- import_source and event_id (R6-I6). line is one LF-separated segment of the legacy file as raw bytes, without its LF
-- (prev, mac, a CR and a blank segment included); seq is its order in its file; final_newline says whether the file
-- ended with LF, so a valid last line with no LF is a line row, never a hidden tail (R6-I7). No JSON constraint: a
-- line that does not parse is stored as it is and read as base reads it (R5-I6). The derived columns are NULL for
-- such a line.
-- Spec himmel-3db-sqlite-storage r24, verbatim; staged here by the storage foundation so that no live
-- opener applies it before its switch slice. Opened only through scripts/lib/sqlite-store.mjs.
CREATE TABLE release_chains(version TEXT NOT NULL, file TEXT NOT NULL CHECK (file IN ('requests','rulings','events')),
  final_newline INTEGER NOT NULL DEFAULT 1 CHECK (final_newline IN (0,1)),  -- 0: the last line has no LF
  import_source TEXT, event_id INTEGER NOT NULL REFERENCES events(id), PRIMARY KEY (version, file));
CREATE TABLE release_lines(version TEXT NOT NULL, file TEXT NOT NULL, seq INTEGER NOT NULL, line BLOB NOT NULL,
  id TEXT, ticket TEXT, kind TEXT, state TEXT, ts TEXT,   -- derived from a line that parses, else NULL
  import_source TEXT, event_id INTEGER NOT NULL REFERENCES events(id), PRIMARY KEY (version, file, seq),
  FOREIGN KEY (version, file) REFERENCES release_chains(version, file));
CREATE TABLE version_writes(seq INTEGER PRIMARY KEY, line BLOB NOT NULL,  -- version-writes.jsonl, unsigned, as is
  import_source TEXT, event_id INTEGER NOT NULL REFERENCES events(id));
CREATE TABLE version_writes_file(one INTEGER PRIMARY KEY CHECK (one = 1),
  final_newline INTEGER NOT NULL DEFAULT 1 CHECK (final_newline IN (0,1)),
  import_source TEXT, event_id INTEGER NOT NULL REFERENCES events(id));
-- plus indexes on (version, file, id), (version, file, ticket) and (version, file, state), chosen from the readers'
-- queries in S3
