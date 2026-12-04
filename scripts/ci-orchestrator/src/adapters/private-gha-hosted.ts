// scripts/ci-orchestrator/src/adapters/private-gha-hosted.ts
// The private-gha-hosted adapter (dispatched, sparing).
//
// The only PRE-MERGE win/mac path (act/VM are Linux-only) — used sparingly under
// the private-minute cap. dispatch() first checks for an EXISTING native
// `on: pull_request` run for (headSha, job): if present it OBSERVES that run
// (no new spend); else it issues a `workflow_dispatch`. `exec` (a `gh` shell-out)
// is injected for hermetic tests.
import { type JobAttrs } from "../ledger.js";
import { type LaneAdapter, type ExecFn, type PollStatus } from "./types.js";
import { parseGhRunStatus } from "./private-gha-native.js";

export type PrivateGhaHostedOptions = {
  exec: ExecFn;
  repo: string;
  workflowFile?: string;
  cap?: number;
};

export function makePrivateGhaHostedAdapter(opts: PrivateGhaHostedOptions): LaneAdapter {
  const cap = opts.cap ?? 2;
  const workflow = opts.workflowFile ?? "ci.yml";
  return {
    name: "private-gha-hosted",
    async available() {
      const { code } = await opts.exec("gh", ["api", `/repos/${opts.repo}`, "--jq", ".id"]);
      return { up: code === 0, inFlight: 0, cap };
    },
    async dispatch(job: JobAttrs): Promise<{ runId: string }> {
      const existing = await opts.exec("gh", [
        "run",
        "list",
        "--repo",
        opts.repo,
        "--workflow",
        workflow,
        "--json",
        "databaseId,headSha,workflowName,status",
        "--jq",
        `[.[] | select(.headSha=="${job.headSha}")] | .[0].databaseId // empty`,
      ]);
      const nativeRunId = existing.stdout.trim();
      if (existing.code === 0 && nativeRunId) {
        return { runId: nativeRunId };
      }
      const { code } = await opts.exec("gh", [
        "workflow",
        "run",
        workflow,
        "--repo",
        opts.repo,
        "--ref",
        job.headSha,
        "-f",
        `job=${job.job}`,
        "-f",
        `os=${job.os}`,
      ]);
      if (code !== 0) throw new Error(`workflow_dispatch failed for ${job.job} (${job.os})`);
      return { runId: `dispatch-${job.headSha}-${job.job}-${job.os}` };
    },
    async poll(runId: string): Promise<{ status: PollStatus }> {
      const { stdout, code } = await opts.exec("gh", ["run", "view", runId, "--json", "status,conclusion"]);
      if (code !== 0) return { status: "running" };
      return { status: parseGhRunStatus(stdout) };
    },
  };
}
