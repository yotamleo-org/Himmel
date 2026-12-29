// layers.ts — GET /api/layers (spec 5.10, Q11): for every Chief and Maintainer page, whether the files that page reads
// exist. nav.js shows such an entry only when it is present, and a group only when one of its entries is. Every page
// load asks, so this never reads or rolls up a source. A10 replaces this data-source test with channel and module state.
import { mayExist } from "../state/open-readonly.mjs";
import { homedir } from "node:os";
import { join } from "node:path";
// @ts-ignore plain ES module, no types
import { telemetryPath, uiReadsTelemetry } from "../telemetry/read.mjs";
import { hasStore } from "./cost";
import { statusEventsFile } from "./phase-stats";
import { t3File } from "./t3-tool-health";

type Env = Record<string, string | undefined>;
export type Layers = { shift: boolean; report: boolean; fleet: boolean; toolhealth: boolean; workflow: boolean; cost: boolean };

export const chiefPresent = (env: Env): boolean => !!env.HANDOVER_DIR;

const there = (file: string) => !!file && mayExist(file);
function telemetryThere(env: Env): boolean {
  try { return there(telemetryPath(env)); } catch { return false; }
}
function storeThere(env: Env): boolean {
  try { return hasStore(env); } catch { return false; }
}

export function layersOf(env: Env, roundsDir: string): Layers {
  const chief = chiefPresent(env);
  const telemetry = uiReadsTelemetry(env) ? telemetryThere(env) : null;
  const evals = env.HIMMEL_EVAL_RUNS_LEDGER || join(env.HOME || homedir(), ".himmel", "eval-runs.jsonl");
  return {
    shift: chief, report: chief, fleet: chief,
    toolhealth: telemetry ?? (there(evals) || there(`${evals}.manifest.json`) || there(t3File(env))),
    workflow: there(statusEventsFile(env)) || there(roundsDir),
    cost: telemetry ?? (storeThere(env) || there(t3File(env))),
  };
}
