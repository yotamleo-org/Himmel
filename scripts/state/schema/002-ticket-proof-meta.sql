-- writer_min_version: 1
CREATE TABLE ticket_proof_meta(
  ticket TEXT PRIMARY KEY NOT NULL,
  needs_model_call INTEGER NOT NULL DEFAULT 0 CHECK (needs_model_call IN (0,1)),
  proof_target TEXT NOT NULL DEFAULT 'sandbox' CHECK (proof_target IN ('sandbox','container','microvm','full_vm')),
  event_id INTEGER NOT NULL REFERENCES events(id));

INSERT INTO event_kinds(kind,since_schema,owner,doc) VALUES
  ('ticket.proof_meta.set', 2, 'state', 'live model requirement and proof execution target');
