// scripts/ci-orchestrator/src/adapters/dry-run.ts
// The dry-run adapter (the integration test seam): wraps a real adapter and RECORDS dispatch calls in memory instead of firing them.
// It reuses the wrapped adapter's valid `name`; available() and poll() delegate, only dispatch() is intercepted.
import { type JobAttrs } from "../ledger.js";
import { type LaneAdapter, type PollStatus } from "./types.js";
import { type LaneName } from "../routing.js";

export type DryRunAdapter = LaneAdapter & {
  recorded: { lane: LaneName; jobId: string }[];
};

export function makeDryRunAdapter(inner: LaneAdapter, pollStatus: PollStatus = "success"): DryRunAdapter {
  const recorded: { lane: LaneName; jobId: string }[] = [];
  return {
    name: inner.name,
    native: inner.native,
    recorded,
    available: () => inner.available(),
    async dispatch(job: JobAttrs): Promise<{ runId: string }> {
      recorded.push({ lane: inner.name, jobId: job.id });
      return { runId: `dry-${inner.name}-${job.id}` };
    },
    async poll(_runId: string): Promise<{ status: PollStatus }> {
      return { status: pollStatus };
    },
  };
}
