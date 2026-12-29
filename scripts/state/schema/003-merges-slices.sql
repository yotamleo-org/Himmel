-- writer_min_version: 1
-- additive: 1
-- A pending additive migration holds back only the writers of its own kinds (merge.recorded, slice.added).
INSERT INTO event_kinds(kind, since_schema, owner, doc) VALUES
  ('merge.recorded', 3, 'state', 'a merged PR, its contract, what it left and the slice it shipped'),
  ('slice.added', 3, 'state', 'a planned slice, open until a merge names it');
CREATE INDEX merges_ticket ON merges(ticket);
CREATE INDEX slices_state ON slices(state);
