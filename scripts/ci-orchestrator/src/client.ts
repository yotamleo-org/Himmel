// scripts/ci-orchestrator/src/client.ts
// The local claiming client + degrade-to-direct fallback.
// It never appends to the ledger; it claims via the VM's HTTP API and, when the VM is down, dispatches the required light gate itself and defers heavy jobs.
// WORK-PROFILE OWNERSHIP: the local daemon decides `local-exec` routing itself (the VM never routes to local-exec) and PUBLISHES its workProfile on each /claim.
import { type JobAttrs } from "./ledger.js";
import { route, type LaneAvailability } from "./routing.js";
import { type WorkProfile } from "./workprofile.js";
import { type ActMatrix } from "./act-matrix.js";

export type HttpPostFn = (
  url: string,
  token: string,
  body: unknown,
) => Promise<unknown>;

export type ClaimOutcome =
  | { kind: "claimed"; job: JobAttrs; lease?: string }
  | { kind: "empty" }
  | { kind: "degraded" };

export async function claimFromVm(
  vmUrl: string,
  token: string,
  workProfile: WorkProfile,
  post: HttpPostFn,
  daemon = "local",
): Promise<ClaimOutcome> {
  let body: unknown;
  try {
    body = await post(`${vmUrl}/claim`, token, { daemon, workProfile });
  } catch {
    return { kind: "degraded" };
  }
  const job = (body as { job?: JobAttrs | null }).job;
  if (!job) return { kind: "empty" };
  const lease = (body as { lease?: string }).lease;
  return { kind: "claimed", job, lease };
}

export async function completeOnVm(
  vmUrl: string,
  token: string,
  jobId: string,
  conclusion: "success" | "failure" | "cancelled",
  post: HttpPostFn,
  claimant = "local",
): Promise<"completed" | "refused" | "unreachable"> {
  let body: unknown;
  try {
    body = await post(`${vmUrl}/complete`, token, { jobId, conclusion, daemon: claimant }); // t13b-ok: daemon is the wire field name for the claimant id
  } catch {
    return "unreachable";
  }
  return (body as { ok?: boolean }).ok ? "completed" : "refused";
}

export function holdLease(
  vmUrl: string,
  token: string,
  jobId: string,
  post: HttpPostFn,
  intervalMs: number,
  claimant = "local",
): () => void {
  const timer = setInterval(() => { // t13b-ok: bounded renew loop, stopped by the returned stop()
    post(`${vmUrl}/renew`, token, { jobId, daemon: claimant }).catch(() => {}); // t13b-ok: daemon is the wire field name for the claimant id
  }, intervalMs);
  return () => clearInterval(timer);
}

export type DegradePlan = { dispatch: JobAttrs[]; defer: JobAttrs[] };

export function degradeToDirect(candidates: JobAttrs[]): DegradePlan {
  const dispatch: JobAttrs[] = [];
  const defer: JobAttrs[] = [];
  for (const job of candidates) {
    if (job.required && !job.heavy) dispatch.push(job);
    else defer.push(job);
  }
  return { dispatch, defer };
}

export function localRoute(opts: {
  job: JobAttrs;
  workProfile: WorkProfile;
  loadBelowThreshold: boolean;
  lanes: LaneAvailability;
  actMatrix: ActMatrix;
  privateMinutesHeadroom: boolean;
  githubUp: boolean;
}) {
  return route({
    job: opts.job,
    lanes: opts.lanes,
    workProfile: opts.workProfile,
    loadBelowThreshold: opts.loadBelowThreshold,
    privateMinutesHeadroom: opts.privateMinutesHeadroom,
    actMatrix: opts.actMatrix,
    githubUp: opts.githubUp,
  });
}
