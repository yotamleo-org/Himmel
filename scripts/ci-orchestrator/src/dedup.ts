// scripts/ci-orchestrator/src/dedup.ts
// Submit-time reductions (resolves B5).
//
// The two trivially-safe reductions the spec §Guard explicitly allows. These are
// ROUTING, not skips: a reduced job is either not-enqueued (its check reuses a
// prior verdict) or replaced by the doc-check subset — never dropped silently.
//   (1) doc-only diff → keep only the doc-safe light gate, drop the code matrix.
//   (2) content-hash dedup: a `deterministic` job whose treeHash matches a prior
//       success verdict is reused, not re-run. `deterministic:false` is ALWAYS
//       enqueued (never reused).
import { type JobAttrs, type JobState } from "./ledger.js";

export const DOC_SAFE_JOBS = new Set<string>(["ci-quick", "lint"]);
export const CODE_MATRIX_JOBS = new Set<string>(["node-suites", "bun-suites", "security-scan", "shell-unit-shard"]);

export type SubmissionPlan = {
  enqueue: JobAttrs[];
  reused: { job: JobAttrs; fromTreeHash: string }[];
};

function isDocFile(f: string): boolean {
  return /\.md$/i.test(f) || f.startsWith("docs/");
}

function isDocOnly(changedFiles: string[]): boolean {
  return changedFiles.length > 0 && changedFiles.every(isDocFile);
}

function priorSuccess(prior: Map<string, JobState>, job: JobAttrs): boolean {
  for (const js of prior.values()) {
    if (
      js.attrs.job === job.job &&
      js.attrs.os === job.os &&
      js.attrs.treeHash === job.treeHash &&
      js.conclusion === "success"
    ) {
      return true;
    }
  }
  return false;
}

export function planSubmission(
  candidates: JobAttrs[],
  changedFiles: string[],
  prior: Map<string, JobState>,
): SubmissionPlan {
  const docOnly = isDocOnly(changedFiles);
  const pool = docOnly ? candidates.filter((c) => DOC_SAFE_JOBS.has(c.job)) : candidates;

  const enqueue: JobAttrs[] = [];
  const reused: { job: JobAttrs; fromTreeHash: string }[] = [];
  for (const job of pool) {
    if (job.deterministic && priorSuccess(prior, job)) {
      reused.push({ job, fromTreeHash: job.treeHash });
      continue;
    }
    enqueue.push(job);
  }
  return { enqueue, reused };
}
