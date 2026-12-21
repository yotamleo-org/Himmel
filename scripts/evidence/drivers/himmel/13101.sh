#!/usr/bin/env bash
# evidence: Ticket proof metadata persists the live model requirement, defaults to sandbox and separates container proofs in a migrated SQLite database.
# verify: fix
# mutate: scripts/state/reducers.mjs:102
# not-shown: dispatcher and status page integration or actual model and VM execution (https://nodejs.org/api/sqlite.html)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
node --input-type=module <<'JS'
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import * as D from './scripts/state/db.mjs';
const db = new DatabaseSync(':memory:');
D.migrate(db);
const actor = { actor: 'proof', actor_role: 'worker', trust: 'claim' };
D.write(db, [{ ...actor, kind: 'state.enable', subject: 'state', body: { generation: 1 } }], { lifecycle: true });
D.acquireLease(db, 'proof');
const opts = { ...actor, fence: { generation: 1, run: 'proof' } };
try {
  D.setTicketProofMeta(db, { ticket: 'T-1', needs_model_call: false }, opts);
  D.setTicketProofMeta(db, { ticket: 'T-2', needs_model_call: true, proof_target: 'container' }, opts);
  const rows = D.ticketProofMeta(db);
  console.log(JSON.stringify(rows));
  assert.deepEqual(rows.map(r => [r.ticket, r.needs_model_call, r.proof_target]), [['T-1', 0, 'sandbox'], ['T-2', 1, 'container']]);
  assert.deepEqual(D.ticketProofMeta(db, { needs_model_call: true, proof_target: 'container' }), [rows[1]]);
  console.log('EVIDENCE-CLAIM holds');
} catch (e) {
  console.log('EVIDENCE-CLAIM fails: ' + e.message);
  process.exitCode = 1;
}
JS
