// the config UI's read of the fleet cap (HIMMEL_FLEET_CAP). It is gate policy: the preflight reads ~/.himmel/config.json .policy,
// then the station checkout's legacy .env, then 4, and ignores the launching shell. The UI only shows it; there is no policy
// writer, so the operator edits config.json by hand.
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { accountHome } from "../lib/policy-home.cjs";
import { parseDotEnv } from "../himmelctl/lib/probes.js";

type Env = Record<string, string | undefined>;
export type CapResult = { status: number; body: Record<string, unknown> };

const CAP_SETTING = "HIMMEL_FLEET_CAP";
const DEFAULT_CAP = 4;
const HAND_EDIT = `~/.himmel/config.json .policy.${CAP_SETTING}`;

const asCap = (v: unknown): number | null => {
  if (v === undefined || v === null || v === "") return null;
  const s = String(v);
  return /^[0-9]+$/.test(s) ? Number(s) : DEFAULT_CAP;
};

const configFileOf = (env: Env): string => join(env.HIMMEL_POLICY_FOLLOWS_HOME === "1" && env.HOME ? env.HOME : accountHome(), ".himmel", "config.json");

const WORKTREE_LIMITS = { ceiling: { key: "HIMMEL_WORKTREE_CEILING", default: 100 }, alarm: { key: "HIMMEL_WORKTREE_ALARM", default: 70 } } as const;
type WorktreeLimit = { value: number; default: number; source: "config.json" | "env" | "default" };

const asCount = (v: unknown): number | null => (typeof v === "number" || typeof v === "string") && /^[0-9]+$/.test(String(v)) ? Number(v) : null;

const CEILING_LIB = fileURLToPath(new URL("../lib/worktree-ceiling.sh", import.meta.url));

function liveWorktrees(envFile: string, env: Env): number | undefined {
  const r = spawnSync("bash", [CEILING_LIB, "count", "--primary", dirname(envFile)], { env: { ...process.env, ...env } as Record<string, string>, encoding: "utf8", timeout: 5000 });
  const n = r.status === 0 ? r.stdout.trim() : "";
  return /^[0-9]+$/.test(n) ? Number(n) : undefined;
}

function readWorktreeLimits(envFile: string, env: Env): Record<keyof typeof WORKTREE_LIMITS, WorktreeLimit> & { live?: number } {
  const dir = env.HIMMEL_CONFIG_DIR || join(env.HOME || accountHome(), ".himmel");
  let policy: Record<string, unknown> = {};
  try {
    const parsed = JSON.parse(readFileSync(join(dir, "config.json"), "utf8"))?.policy;
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) policy = parsed;
  } catch { }
  const one = ({ key, default: dflt }: { key: string; default: number }): WorktreeLimit => {
    const fromConfig = asCount(policy[key]);
    if (fromConfig !== null) return { value: fromConfig, default: dflt, source: "config.json" };
    const fromEnv = asCount(env[key]);
    if (fromEnv !== null) return { value: fromEnv, default: dflt, source: "env" };
    return { value: dflt, default: dflt, source: "default" };
  };
  const live = liveWorktrees(envFile, env);
  return { ceiling: one(WORKTREE_LIMITS.ceiling), alarm: one(WORKTREE_LIMITS.alarm), ...(live === undefined ? {} : { live }) };
}

export function readCap(envFile: string, env: Env): CapResult {
  const configFile = configFileOf(env);
  const body = { default: DEFAULT_CAP, configFile, envFile, edit: HAND_EDIT, worktree: readWorktreeLimits(envFile, env) };
  const failed: CapResult = { status: 200, body: { ...body, cap: DEFAULT_CAP, source: "default" } };
  let raw: string | null = null;
  try { raw = readFileSync(configFile, "utf8"); } catch (e) {
    const code = (e as NodeJS.ErrnoException).code;
    if (code !== "ENOENT" && code !== "EISDIR") return failed;
  }
  if (raw !== null) {
    let policy;
    try { policy = JSON.parse(raw)?.policy ?? {}; } catch { return failed; }
    if (typeof policy !== "object" || Array.isArray(policy)) return failed;
    const v: unknown = policy[CAP_SETTING];
    if (typeof v === "object" && v !== null) return failed;
    const fromConfig = v === "" ? DEFAULT_CAP : asCap(v);
    if (fromConfig !== null) return { status: 200, body: { ...body, cap: fromConfig, source: "config.json" } };
  }
  let fromFile: number | null = null;
  try { fromFile = asCap(parseDotEnv(readFileSync(envFile, "utf8"))[CAP_SETTING]); } catch { }
  return { status: 200, body: { ...body, cap: fromFile ?? DEFAULT_CAP, source: fromFile !== null ? ".env" : "default" } };
}

export function writeCap(_envFile: string, _env: Env, _b: Record<string, unknown>): CapResult {
  return { status: 405, body: { error: `the fleet cap is gate policy and the UI does not write it; edit ${HAND_EDIT} by hand` } };
}

export const envFileOf = (root: string): string => join(root, ".env");
