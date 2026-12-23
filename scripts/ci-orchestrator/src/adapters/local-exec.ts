// scripts/ci-orchestrator/src/adapters/local-exec.ts
// The local-exec adapter (dispatched, last resort): available() is "up" only when resolveProfile says shared/drain AND load is below threshold; `exec` is injected for hermetic tests.
import { type JobAttrs } from "../ledger.js";
import { type LaneAdapter, type ExecFn, type PollStatus } from "./types.js";
import { resolveProfile, type LoadSample } from "../workprofile.js";

export type LocalExecOptions = {
  exec: ExecFn;
  runnerPath: string;
  sample: () => LoadSample;
  threshold: number;
  now?: () => Date;
  manualToggle?: () => "focus" | "shared" | "drain" | null;
  cap?: number;
};

export function makeLocalExecAdapter(opts: LocalExecOptions): LaneAdapter {
  const cap = opts.cap ?? 1;
  return {
    name: "local-exec",
    async available() {
      const { profile } = resolveProfile({
        manualToggle: opts.manualToggle ? opts.manualToggle() : null,
        now: opts.now ? opts.now() : new Date(),
        sample: opts.sample(),
        threshold: opts.threshold,
      });
      const up = profile === "shared" || profile === "drain";
      return { up, inFlight: 0, cap };
    },
    async dispatch(job: JobAttrs): Promise<{ runId: string }> {
      const { code } = await opts.exec(opts.runnerPath, [job.job, "--os", job.os]);
      if (code !== 0) throw new Error(`local runner failed to launch ${job.job}`);
      return { runId: `local-${job.id}` };
    },
    async poll(runId: string): Promise<{ status: PollStatus }> {
      const { stdout } = await opts.exec(opts.runnerPath, ["--status", runId]);
      const last = stdout.trim().split("\n").filter(Boolean).pop() ?? "";
      if (last === "success" || last === "failure" || last === "cancelled" || last === "running" || last === "queued") {
        return { status: last };
      }
      return { status: "failure" };
    },
  };
}
