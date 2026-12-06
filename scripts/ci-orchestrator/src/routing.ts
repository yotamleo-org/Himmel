// scripts/ci-orchestrator/src/routing.ts
// The pure routing decision function (the heart of the system).
//
// PURE: no I/O. Given a job, live lane availability, host work-profile, private-
// minute headroom, the act matrix, and github reachability, it returns the chosen
// lane or `defer`. There is NO "skip" return — the never-skip constraint is
// enforced at the type level (a job is only ever routed or deferred).
import { type JobAttrs } from "./ledger.js";
import { type ActMatrix } from "./act-matrix.js";

export type LaneName =
  | "self-hosted-runner"
  | "private-gha-hosted"
  | "act-exec"
  | "public-fork"
  | "local-exec";

export type LaneAvailability = Record<LaneName, { up: boolean; inFlight: number; cap: number; native?: boolean }>;

export type RoutingInputs = {
  job: JobAttrs;
  lanes: LaneAvailability;
  workProfile: "focus" | "shared" | "drain";
  loadBelowThreshold: boolean;
  privateMinutesHeadroom: boolean;
  actMatrix: ActMatrix;
  githubUp: boolean;
};

export type RoutingDecision = { lane: LaneName; reason: string } | { lane: "defer"; reason: string };

function actEligible(inp: RoutingInputs): boolean {
  const { job, lanes, actMatrix } = inp;
  if (job.os !== "linux") return false;
  const entry = actMatrix[`${job.workflow}:${job.job}`];
  if (!entry || entry.fidelity === "gha-only") return false;
  const lane = lanes["act-exec"];
  return lane.up && lane.inFlight < lane.cap;
}

function underCap(l: { up: boolean; inFlight: number; cap: number }): boolean {
  return l.up && l.inFlight < l.cap;
}

export function route(inp: RoutingInputs): RoutingDecision {
  const { job, lanes, workProfile, loadBelowThreshold, privateMinutesHeadroom, githubUp } = inp;

  if (job.required && !job.heavy) {
    if (lanes["self-hosted-runner"].up) {
      return { lane: "self-hosted-runner", reason: "required light gate → self-hosted runner (up)" };
    }
    if (githubUp && lanes["private-gha-hosted"].up) {
      return { lane: "private-gha-hosted", reason: "required light gate → hosted GHA (runner down)" };
    }
    if (!githubUp && actEligible(inp)) {
      return { lane: "act-exec", reason: "required light gate → act backbone (github down)" };
    }
  }

  if (actEligible(inp)) {
    return { lane: "act-exec", reason: "linux, act-faithful, under cap → act backbone" };
  }

  if (job.publicSafe && !job.required && githubUp && underCap(lanes["public-fork"])) {
    return { lane: "public-fork", reason: "public-safe non-required, github up → public fork" };
  }

  if (job.required && job.needsSecrets && privateMinutesHeadroom && lanes["private-gha-hosted"].up) {
    return { lane: "private-gha-hosted", reason: "required+secrets, backbone unavailable, headroom → hosted GHA" };
  }

  if (
    (workProfile === "shared" || workProfile === "drain") &&
    loadBelowThreshold &&
    underCap(lanes["local-exec"])
  ) {
    return { lane: "local-exec", reason: `local-exec (workProfile=${workProfile}, load below threshold)` };
  }

  return { lane: "defer", reason: "no eligible lane under cap → defer (never skipped)" };
}
