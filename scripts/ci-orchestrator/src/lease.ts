// scripts/ci-orchestrator/src/lease.ts
// VM-internal claim/lease grant: grantClaim runs only in the VM daemon's /claim handler and appends at most one winning `claim` per pass.
// LOAD-BEARING INVARIANT: readState + appendEvent are SYNCHRONOUS, so grantClaim's read→check→append is one critical section;
// it MUST stay fully synchronous (no await between read-state and append) or two /claim handlers could both see the job free.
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
