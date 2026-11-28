// scripts/ci-orchestrator/src/ledger.ts
// The CI queue event ledger.
//
// A single-writer, append-only JSONL event log, reduced to current state. Mirrors
// the quota-gauge.jsonl model the codebase already ships and hardened on Windows
// (atomic single-line O_APPEND). Leases are events in the SAME log (claim /
// lease-renew / lease-expire / complete) — no lockfile, no sqlite.
//
// The single writer is the VM daemon (OQ1 B2/B3): the local daemon never appends
// directly; all mutations go through the VM's HTTP API (P3.3), whose single Node
// event loop serializes them. The path resolver has a byte-identical bash twin at
// scripts/lib/ci-queue-ledger-path.sh (parity-tested).
import { appendFileSync, existsSync, mkdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { homedir } from "node:os";

export type JobAttrs = {
  id: string;
  headSha: string;
  runSha: string;
  workflow: string;
  job: string;
  required: boolean;
  needsSecrets: boolean;
  publicSafe: boolean;
  os: "linux" | "windows" | "macos";
  heavy: boolean;
  deterministic: boolean;
  treeHash: string;
  enqueuedAt: string;
};

export type CiEvent =
  | { t: "submit"; ts: string; job: JobAttrs }
  | { t: "claim"; ts: string; jobId: string; daemon: string; lease: string } // t13b-ok: event field name, not a background service
  | { t: "lease-renew"; ts: string; jobId: string; lease: string }
  | { t: "lease-expire"; ts: string; jobId: string }
  | { t: "dispatch"; ts: string; jobId: string; lane: string; runId: string }
  | { t: "verdict"; ts: string; jobId: string; conclusion: "success" | "failure" | "cancelled" }
  | { t: "status-posted"; ts: string; jobId: string }
  | { t: "complete"; ts: string; jobId: string };

export type JobStatus = "queued" | "claimed" | "running" | "verdict-known" | "done";

export type JobState = {
  attrs: JobAttrs;
  status: JobStatus;
  lane?: string;
  runId?: string;
  lease?: string;
  claimant?: string;
  conclusion?: string;
  statusPosted?: boolean;
};

export function ledgerPath(env: Record<string, string | undefined> = process.env): string {
  const override = env.HIMMEL_CI_QUEUE_LEDGER;
  if (override && override.trim()) return override;
  const home = env.HOME && env.HOME.trim() ? env.HOME : homedir();
  return join(home, ".himmel", "ci-queue.jsonl");
}

export function appendEvent(e: CiEvent, env: Record<string, string | undefined> = process.env, path?: string): void {
  const p = path ?? ledgerPath(env);
  const dir = dirname(p);
  if (!existsSync(dir)) mkdirSync(dir, { recursive: true });
  appendFileSync(p, JSON.stringify(e) + "\n", "utf8");
}

export function reduce(events: CiEvent[]): Map<string, JobState> {
  const state = new Map<string, JobState>();
  for (const e of events) {
    if (e.t === "submit") {
      state.set(e.job.id, { attrs: e.job, status: "queued", statusPosted: false });
      continue;
    }
    const js = state.get(e.jobId);
    if (!js) continue;
    switch (e.t) {
      case "claim":
        js.status = "claimed";
        js.lease = e.lease;
        js.claimant = e.daemon;
        break;
      case "lease-renew":
        if (js.status === "claimed") js.lease = e.lease;
        break;
      case "lease-expire":
        if (js.status === "claimed") {
          js.status = "queued";
          js.lease = undefined;
          js.claimant = undefined;
        }
        break;
      case "dispatch":
        if (js.status !== "queued" && js.status !== "claimed") break;
        js.status = "running";
        js.lane = e.lane;
        js.runId = e.runId;
        break;
      case "verdict":
        js.status = "verdict-known";
        js.conclusion = e.conclusion;
        break;
      case "status-posted":
        js.statusPosted = true;
        break;
      case "complete":
        js.status = "done";
        break;
    }
  }
  return state;
}

export function readState(env: Record<string, string | undefined> = process.env, path?: string): Map<string, JobState> {
  const p = path ?? ledgerPath(env);
  if (!existsSync(p)) return new Map();
  const raw = readFileSync(p, "utf8");
  const events: CiEvent[] = [];
  for (const line of raw.split("\n")) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    events.push(JSON.parse(trimmed) as CiEvent);
  }
  return reduce(events);
}
