// scripts/ci-orchestrator/src/lease.ts
// VM-internal claim/lease grant.
//
// grantClaim runs ONLY inside the VM daemon, called by the HTTP /claim handler
// (P3.3). Because the VM's single Node event loop handles /claim SEQUENTIALLY,
// grantClaim sees a consistent state and appends at most one winning `claim` per
// pass — there is no second writer and no shared-file CAS (OQ1 B2/B3). The real
// two-clients-racing guarantee is tested at the HTTP layer (P3.3); here we unit-
// test the sequential grant logic + deterministic tiebreak.
//
// LOAD-BEARING INVARIANT: readState + appendEvent (P2.1) are SYNCHRONOUS, so
// grantClaim's read→check→append is one synchronous critical section the single
// event loop cannot interleave. grantClaim MUST stay fully synchronous (no await
// between read-state and append) — an async readState would open an interleaving
// hole where two /claim handlers both see the job free. The P3.3 Promise.all race
// test is what would catch a regression here.
import { appendEvent, readState, type JobState } from "./ledger.js";

export type ClaimResult =
  | { ok: true; lease: string }
  | { ok: false; heldBy?: string };

function claimable(js: JobState, now: number): boolean {
  if (js.status === "queued") return true;
  if (js.status === "claimed") {
    if (!js.lease) return true;
    return Date.parse(js.lease) <= now;
  }
  return false;
}

export function grantClaim(
  jobId: string,
  claimant: string,
  ttlMs: number,
  now: number,
  env: Record<string, string | undefined> = process.env,
  path?: string,
): ClaimResult {
  const js = readState(env, path).get(jobId);
  if (!js) return { ok: false };
  if (!claimable(js, now)) {
    return { ok: false, heldBy: js.claimant };
  }
  const lease = new Date(now + ttlMs).toISOString();
  appendEvent({ t: "claim", ts: new Date(now).toISOString(), jobId, daemon: claimant, lease }, env, path);
  return { ok: true, lease };
}

export function holdsLiveClaim(js: JobState | undefined, claimant: string, now: number): boolean {
  return !!js && js.status === "claimed" && js.claimant === claimant && !!js.lease && Date.parse(js.lease) > now;
}

export function renewLease(
  jobId: string,
  claimant: string,
  ttlMs: number,
  now: number,
  env: Record<string, string | undefined> = process.env,
  path?: string,
): ClaimResult {
  const js = readState(env, path).get(jobId);
  if (!holdsLiveClaim(js, claimant, now)) return { ok: false, heldBy: js?.claimant };
  const lease = new Date(now + ttlMs).toISOString();
  appendEvent({ t: "lease-renew", ts: new Date(now).toISOString(), jobId, lease }, env, path);
  return { ok: true, lease };
}
