-- writer_min_version: 1
-- additive: 1
-- A migration marked additive holds back only the writers of its own kinds (row.*); the feed and the GO steps run on.
CREATE TABLE rows(type TEXT NOT NULL, id TEXT PRIMARY KEY, state TEXT NOT NULL, owner TEXT, claim_until TEXT,
  level INTEGER, opened TEXT NOT NULL, changed TEXT NOT NULL, body TEXT NOT NULL CHECK (json_valid(body)),
  event_id INTEGER NOT NULL REFERENCES events(id));
CREATE INDEX rows_state ON rows(type, state);
INSERT INTO event_kinds(kind, since_schema, owner, doc) VALUES
  ('row.open', 2, 'state', 'a row was opened'),
  ('row.claim', 2, 'state', 'a row was taken'),
  ('row.set', 2, 'state', 'a row changed state or content'),
  ('row.close', 2, 'state', 'a row ended');
