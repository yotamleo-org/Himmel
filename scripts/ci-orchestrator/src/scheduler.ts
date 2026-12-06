// scripts/ci-orchestrator/src/scheduler.ts
// The scheduler supervisor loop (one scheduling pass = tick()).
//
// One pass: discover git work → planSubmission (doc-only skip + content-hash
// dedup, P2.6) → submit the enqueue set → route each queued job (P2.3) → for a
// DISPATCHED lane grantClaim (P2.2) + adapter.dispatch + append `dispatch`; for a
// NATIVE lane append an observe-only `dispatch` (no real call) → poll running
// jobs → append `verdict` on terminal → post required-check verdicts via the
// reporter for DISPATCHED lanes ONLY (native lanes are already surfaced by the
// native `on: pull_request` run — re-posting would duplicate), then
// reporter.retryUnposted to drain any GitHub-was-down backlog.
//
// All I/O is injected (discover, adapters, clock, reporter, gh) so tick() is
// unit-testable with zero real minutes / VM / GitHub.
import { appendEvent, readState, type JobAttrs, type JobState } from "./ledger.js";
import { grantClaim, holdsLiveClaim, renewLease } from "./lease.js";
import { route, type LaneAvailability, type LaneName } from "./routing.js";
import { planSubmission } from "./dedup.js";
import { type WorkProfile } from "./workprofile.js";
import { type ActMatrix } from "./act-matrix.js";
import { type LaneAdapter, type PollStatus, isTerminal } from "./adapters/types.js";
import { type Reporter, type GhStatusFn } from "./reporter.js";

export const W_REQUIRED = 100;
export const AGE_UNIT_MS = 60_000;

export function score(job: JobAttrs, now: number): number {
  const ageMs = Math.max(0, now - Date.parse(job.enqueuedAt));
  return (job.required ? W_REQUIRED : 0) + ageMs / AGE_UNIT_MS;
}

export type TickReport = {
  submitted: string[];
  reused: string[];
  dispatched: { jobId: string; lane: LaneName }[];
  deferred: string[];
  verdicts: { jobId: string; conclusion: string }[];
  posted: string[];
  deadLettered: string[];
};

export type SchedulerDeps = {
  discover: () => JobAttrs[];
  changedFiles: () => string[];
  adapters: LaneAdapter[];
  actMatrix: ActMatrix;
  reporter: Reporter;
  gh: GhStatusFn;
  workProfile: WorkProfile;
  loadBelowThreshold: boolean;
  privateMinutesHeadroom: boolean;
  githubUp: boolean;
  now: () => number;
  daemonId?: string; // t13b-ok: option name, not a background service
  leaseTtlMs?: number;
  env?: Record<string, string | undefined>;
  ledgerPath?: string;
};

function mapConclusion(s: PollStatus): "success" | "failure" | "cancelled" {
  return s === "success" ? "success" : s === "cancelled" ? "cancelled" : "failure";
}

function countRunning(state: Map<string, JobState>): Record<string, number> {
  const counts: Record<string, number> = {};
  for (const js of state.values()) {
    if (js.status === "running" && js.lane) counts[js.lane] = (counts[js.lane] ?? 0) + 1;
  }
  return counts;
}

export async function tick(deps: SchedulerDeps): Promise<TickReport> {
  const env = deps.env ?? {};
  const path = deps.ledgerPath;
  const now = deps.now();
  const nowIso = new Date(now).toISOString();
  const daemon = deps.daemonId ?? "vm";
  const owner = daemon; // t13b-ok: the claimant id every claim in this tick is made under
  const ttl = deps.leaseTtlMs ?? 15 * 60_000;
  const byName = new Map<LaneName, LaneAdapter>(deps.adapters.map((a) => [a.name, a]));
  const report: TickReport = { submitted: [], reused: [], dispatched: [], deferred: [], verdicts: [], posted: [], deadLettered: [] };

  const priorState = readState(env, path);
  const candidates = deps.discover();
  const { enqueue, reused } = planSubmission(candidates, deps.changedFiles(), priorState);
  for (const job of enqueue) {
    if (priorState.has(job.id)) continue;
    appendEvent({ t: "submit", ts: nowIso, job }, env, path);
    report.submitted.push(job.id);
  }
  for (const r of reused) report.reused.push(r.job.id);

  const laneAvail = await buildLaneAvailability(deps.adapters, readState(env, path));

  const queued = [...readState(env, path).values()].filter((js) => js.status === "queued");
  queued.sort((a, b) => score(b.attrs, now) - score(a.attrs, now));
  for (const js of queued) {
    const decision = route({
      job: js.attrs,
      lanes: laneAvail,
      workProfile: deps.workProfile,
      loadBelowThreshold: deps.loadBelowThreshold,
      privateMinutesHeadroom: deps.privateMinutesHeadroom,
      actMatrix: deps.actMatrix,
      githubUp: deps.githubUp,
    });
    if (decision.lane === "defer") {
      report.deferred.push(js.attrs.id);
      continue;
    }
    const adapter = byName.get(decision.lane);
    if (!adapter) {
      report.deferred.push(js.attrs.id);
      continue;
    }
    if (adapter.native) {
      const nativeClaim = grantClaim(js.attrs.id, owner, ttl, deps.now(), env, path);
      if (!nativeClaim.ok) continue;
      const runId = `native-${decision.lane}-${js.attrs.id}`;
      appendEvent({ t: "dispatch", ts: nowIso, jobId: js.attrs.id, lane: decision.lane, runId }, env, path);
      report.dispatched.push({ jobId: js.attrs.id, lane: decision.lane });
      laneAvail[decision.lane].inFlight += 1;
      continue;
    }
    const claim = grantClaim(js.attrs.id, owner, ttl, deps.now(), env, path);
    if (!claim.ok) continue;
    const keepalive = setInterval( // t13b-ok: renew timer, cleared in the finally below
      () => {
        try {
          renewLease(js.attrs.id, owner, ttl, deps.now(), env, path);
        } catch {
        }
      },
      Math.max(1, Math.floor(ttl / 3)),
    );
    let runId: string;
    try {
      ({ runId } = await adapter.dispatch(js.attrs));
    } finally {
      clearInterval(keepalive);
    }
    if (!holdsLiveClaim(readState(env, path).get(js.attrs.id), owner, deps.now())) continue;
    appendEvent({ t: "dispatch", ts: nowIso, jobId: js.attrs.id, lane: decision.lane, runId }, env, path);
    report.dispatched.push({ jobId: js.attrs.id, lane: decision.lane });
    laneAvail[decision.lane].inFlight += 1;
  }

  for (const js of readState(env, path).values()) {
    if (js.status !== "running" || !js.runId || !js.lane) continue;
    const adapter = byName.get(js.lane as LaneName);
    if (!adapter) continue;
    const { status } = await adapter.poll(js.runId);
    if (!isTerminal(status)) continue;
    const conclusion = mapConclusion(status);
    appendEvent({ t: "verdict", ts: nowIso, jobId: js.attrs.id, conclusion }, env, path);
    report.verdicts.push({ jobId: js.attrs.id, conclusion });
  }

  for (const js of readState(env, path).values()) {
    if (js.status !== "verdict-known") continue;
    const adapter = js.lane ? byName.get(js.lane as LaneName) : undefined;
    const native = !!adapter?.native;
    let posted = js.statusPosted ?? false;
    if (js.attrs.required && !native && !posted) {
      const res = await deps.reporter.postVerdict(js.attrs, js.conclusion ?? "failure", deps.gh);
      if (res.posted) {
        appendEvent({ t: "status-posted", ts: nowIso, jobId: js.attrs.id }, env, path);
        report.posted.push(js.attrs.id);
        posted = true;
      }
    }
    if (native || !js.attrs.required || posted) {
      appendEvent({ t: "complete", ts: nowIso, jobId: js.attrs.id }, env, path);
    }
  }

  const drain = await deps.reporter.retryUnposted(readState(env, path), deps.gh);
  report.deadLettered = drain.deadLettered;

  return report;
}

async function buildLaneAvailability(
  adapters: LaneAdapter[],
  state: Map<string, JobState>,
): Promise<LaneAvailability> {
  const running = countRunning(state);
  const all: LaneName[] = ["self-hosted-runner", "private-gha-hosted", "act-exec", "public-fork", "local-exec"];
  const byName = new Map<LaneName, LaneAdapter>(adapters.map((a) => [a.name, a]));
  const out = {} as LaneAvailability;
  for (const name of all) {
    const adapter = byName.get(name);
    if (!adapter) {
      out[name] = { up: false, inFlight: running[name] ?? 0, cap: 0, native: false };
      continue;
    }
    const a = await adapter.available();
    out[name] = { up: a.up, inFlight: running[name] ?? 0, cap: a.cap, native: adapter.native };
  }
  return out;
}
