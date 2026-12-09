// scripts/ci-orchestrator/src/adapters/types.ts
// The lane adapter interface: one seam for all five lanes, 1:1 with the LaneNames (I3), so `name` stays a single LaneName.
// A `native` adapter (self-hosted-runner) is GitHub-SCHEDULED: its dispatch() is an observe-only no-op and it only observes via poll.
import { type JobAttrs } from "../ledger.js";
import { type LaneName } from "../routing.js";

export type PollStatus = "queued" | "running" | "success" | "failure" | "cancelled";

export function isTerminal(s: PollStatus): boolean {
  return s === "success" || s === "failure" || s === "cancelled";
}

export interface LaneAdapter {
  name: LaneName;
  native?: boolean;
  available(): Promise<{ up: boolean; inFlight: number; cap: number }>;
  dispatch(job: JobAttrs): Promise<{ runId: string }>;
  poll(runId: string): Promise<{ status: PollStatus }>;
}

export type ExecFn = (
  file: string,
  args: string[],
) => Promise<{ stdout: string; stderr: string; code: number }>;
