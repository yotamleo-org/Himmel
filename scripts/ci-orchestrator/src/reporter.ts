// scripts/ci-orchestrator/src/reporter.ts
// The required-check reporter (resolves OQ3).
//
// Writes a job's verdict to the GitHub Checks / commit-status API at
// `job.headSha` — ALWAYS the PR head, NEVER `runSha` (M2). Because a public-fork
// verdict has runSha = the propagated commit ≠ headSha, posting to headSha means
// a fork verdict can never masquerade as a private required check BY
// CONSTRUCTION (no verbal contract needed). Compute never waits on GitHub: when
// the status writer throws the verdict is kept `verdict-known, status-unposted`
// and re-attempted on a later scheduler pass (OQ3).
//
// P3 hardening wires the error classification + bounded backoff +
// dead-letter the P3 V1 boundary deferred:
//   - classifyGhError: a PERMANENT gh error (4xx — bad sha, auth, not-found) can
//     never be fixed by retrying, so it dead-letters immediately and is surfaced
//     rather than re-attempted every pass forever. TRANSIENT (5xx / network /
//     429 rate-limit / unknown shape) retries with bounded exponential backoff.
//   - dead-letter after `maxAttempts` transient failures so a poison verdict
//     cannot wedge the scheduler re-attempting a required check indefinitely.
// The attempt/backoff/dead-letter state is IN-MEMORY in the reporter closure
// (never the append-only ledger — the single ledger writer is the VM daemon).
// INVARIANT: the caller MUST construct the reporter ONCE and reuse the instance
// across passes (the scheduler injects it as a persistent dep) — a per-pass
// reporter would reset the counters and defeat backoff + dead-letter.
import { type JobAttrs, type JobState } from "./ledger.js";

export type GhStatusFn = (args: {
  sha: string;
  conclusion: string;
  context: string;
}) => Promise<void>;

export type PostResult = { posted: boolean; deadLettered?: boolean };

export type Reporter = {
  postVerdict(job: JobAttrs, conclusion: string, gh: GhStatusFn): Promise<PostResult>;
  retryUnposted(state: Map<string, JobState>, gh: GhStatusFn): Promise<{ posted: string[]; deadLettered: string[] }>;
};

export type ReporterOptions = {
  now?: () => number;
  maxAttempts?: number;
  baseBackoffMs?: number;
  maxBackoffMs?: number;
};

export type ErrorClass = "transient" | "permanent";

function extractStatus(err: unknown): number | undefined {
  if (err && typeof err === "object") {
    const o = err as Record<string, unknown>;
    if (typeof o.status === "number") return o.status;
    if (typeof o.httpStatus === "number") return o.httpStatus;
  }
  return undefined;
}

export function classifyGhError(err: unknown): ErrorClass {
  if (err && typeof err === "object") {
    const p = (err as Record<string, unknown>).permanent;
    if (p === true) return "permanent";
    if (p === false) return "transient";
  }
  const status = extractStatus(err);
  if (status === undefined) return "transient";
  if (status === 429) return "transient";
  if (status >= 400 && status < 500) return "permanent";
  return "transient";
}

export function checkContext(job: JobAttrs): string {
  return `ci-orch/${job.workflow}:${job.job} (${job.os})`;
}

type AttemptRec = { attempts: number; nextRetryAt: number; deadLettered: boolean };

export function makeReporter(opts: ReporterOptions = {}): Reporter {
  const now = opts.now ?? Date.now;
  const maxAttempts = opts.maxAttempts ?? 5;
  const baseBackoffMs = opts.baseBackoffMs ?? 1000;
  const maxBackoffMs = opts.maxBackoffMs ?? 5 * 60_000;
  const attempts = new Map<string, AttemptRec>();

  function backoffMs(attempt: number): number {
    return Math.min(baseBackoffMs * 2 ** (attempt - 1), maxBackoffMs);
  }

  async function postVerdict(job: JobAttrs, conclusion: string, gh: GhStatusFn): Promise<PostResult> {
    const rec = attempts.get(job.id);
    if (rec?.deadLettered) return { posted: false, deadLettered: true };
    if (rec && rec.nextRetryAt > now()) return { posted: false };
    try {
      await gh({ sha: job.headSha, conclusion, context: checkContext(job) });
      attempts.delete(job.id);
      return { posted: true };
    } catch (err) {
      const cur = rec ?? { attempts: 0, nextRetryAt: 0, deadLettered: false };
      if (classifyGhError(err) === "permanent") {
        cur.deadLettered = true;
        attempts.set(job.id, cur);
        return { posted: false, deadLettered: true };
      }
      cur.attempts += 1;
      if (cur.attempts >= maxAttempts) {
        cur.deadLettered = true;
        attempts.set(job.id, cur);
        return { posted: false, deadLettered: true };
      }
      cur.nextRetryAt = now() + backoffMs(cur.attempts);
      attempts.set(job.id, cur);
      return { posted: false };
    }
  }

  async function retryUnposted(
    state: Map<string, JobState>,
    gh: GhStatusFn,
  ): Promise<{ posted: string[]; deadLettered: string[] }> {
    const posted: string[] = [];
    const deadLettered: string[] = [];
    for (const js of state.values()) {
      if (js.status !== "verdict-known") continue;
      if (!js.attrs.required || js.statusPosted) continue;
      const res = await postVerdict(js.attrs, js.conclusion ?? "failure", gh);
      if (res.posted) posted.push(js.attrs.id);
      else if (res.deadLettered) deadLettered.push(js.attrs.id);
    }
    return { posted, deadLettered };
  }

  return { postVerdict, retryUnposted };
}
