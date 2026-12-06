// Remote auto-action dispatch for the Telegram bridge (auth model B2).
// The TRUSTED bridge parses a structured `/arm` command and invokes the privileged
// action DIRECTLY. The spawned `claude` agent is never in the trust path. This module
// owns the bridge-side concerns: the closed op allow-list, the per-op enable-list flag,
// the typed/non-forwarded eligibility guard, rc->message mapping, and the audit line.
// The privileged resolution + scheduler invocation live in auto-action.sh (it needs the
// real himmel shell env: .env, handover-path.sh, py-armor).
import { join } from "node:path";
import { appendLine } from "./bus";
import type { Route } from "./router";

export const OPS: Record<string, { script: string | null }> = {
  "arm-resume": { script: "arm-resume" },
  "merge-public": { script: "merge-public" },
  "restart": { script: null },
  "launch-bypass-worker": { script: "launch-bypass-worker" },
  "cr-grant-delta": { script: "cr-grant-delta" },
  "station-status": { script: "station-status" },
  "revert-main": { script: "revert-main" },
  "repin-hooks": { script: "repin-hooks" },
  "launch-worker": { script: "launch-worker" },
  "cr-reset": { script: "cr-reset" },
  "close-wrapped": { script: "close-wrapped" },
  "relaunch-chief": { script: "relaunch-chief" },
  "restart-bridge": { script: "restart-bridge" },
  "allow-rule": { script: "allow-rule" },
};
export const KNOWN_OPS = new Set(Object.keys(OPS));

export const BREAK_GLASS_OPS = new Set(["station-status", "revert-main", "repin-hooks", "launch-worker", "cr-reset", "close-wrapped", "relaunch-chief", "restart-bridge", "allow-rule"]);
export const EXPLICIT_ONLY_OPS = new Set(["merge-public", "launch-bypass-worker", "cr-grant-delta", ...BREAK_GLASS_OPS]);

export const CONFIRM_OPS = new Set([...BREAK_GLASS_OPS].filter((op) => op !== "station-status"));

export const SELF_EXECUTED_OPS = new Set(["restart"]);

export function parseEnabledOps(raw: string | undefined, knownOps: Set<string>): Set<string> {
  const v = (raw ?? "").trim().toLowerCase();
  if (v === "" || v === "0" || v === "off" || v === "no" || v === "false") return new Set();
  if (v === "1" || v === "all" || v === "on" || v === "yes" || v === "true")
    return new Set([...knownOps].filter((op) => !EXPLICIT_ONLY_OPS.has(op)));
  const out = new Set<string>();
  for (const tok of v.split(",")) {
    const t = tok.trim();
    if (knownOps.has(t)) out.add(t);
  }
  return out;
}

const OFF_ALIASES = new Set(["", "0", "off", "no", "false"]);
const ON_ALIASES = new Set(["1", "all", "on", "yes", "true"]);

export function describeEnabledOps(raw: string | undefined, knownOps: Set<string>): { ops: Set<string>; warning?: string } {
  const ops = parseEnabledOps(raw, knownOps);
  const v = (raw ?? "").trim().toLowerCase();
  if (OFF_ALIASES.has(v) || ON_ALIASES.has(v)) return { ops };
  const unknown = v.split(",").map((t) => t.trim()).filter((t) => t && !knownOps.has(t));
  if (ops.size > 0 && unknown.length === 0) return { ops };
  const tail =
    `Valid ops: ${[...knownOps].join(", ")}` +
    ` (${[...EXPLICIT_ONLY_OPS].join(", ")} must be named explicitly — the =1/all/on/yes aliases never enable them).`;
  const dropped = unknown.length ? ` unrecognised token(s): ${unknown.join(", ")}.` : "";
  return {
    ops,
    warning:
      ops.size === 0
        ? `TELEGRAM_AUTO_ACTIONS="${raw}" enables NOTHING —${dropped || " no valid op names in it."} ${tail}`
        : `TELEGRAM_AUTO_ACTIONS="${raw}" enabled ${[...ops].join(",")} but DROPPED${dropped} ${tail}`,
  };
}

export function isExecutableAutoCommand(route: Route, forwarded: boolean, caption: boolean): boolean {
  return route.kind === "auto" && forwarded === false && caption === false;
}

export type RunScriptResult = { code: number; stdout: string; stderr: string };
export type RunScriptFn = (op: string, arg: string, time: string) => Promise<RunScriptResult>;
export type AutoActionRoute = { op: string; arg: string; time: string };
export type AutoResult = { ok: boolean; rc: number; message: string; resolved?: string; backups?: string };

const firstLine = (s: string) => (s || "").split("\n").map((x) => x.trim()).find(Boolean) ?? "";
function parseResolved(stdout: string): string | undefined {
  const m = stdout.match(/^resolved=(.+)$/m);
  const v = m?.[1]?.trim();
  return v && v !== "-" ? v : undefined;
}

function mapMergePublicResult(pr: string, sha: string, code: number, stdout: string, stderr: string): AutoResult {
  const detail = firstLine(stderr) || firstLine(stdout);
  switch (code) {
    case 0:  return { ok: true, rc: 0, message: `✅ merged PR #${pr} @ ${sha}` };
    case 12: return { ok: false, rc: 12, message: `⚠️ PR #${pr} is not open — nothing to merge` };
    case 15: return { ok: false, rc: 15, message: `⚠️ head moved — PR #${pr}'s head no longer matches ${sha}; request a fresh ready report` };
    case 16: return { ok: false, rc: 16, message: `⚠️ PR #${pr} isn't green yet (CI/CR gate not passed) — try again once it's clean` };
    default: return { ok: false, rc: code, message: `⚠️ couldn't merge PR #${pr}: ${detail || `exit ${code}`}` };
  }
}

export async function dispatchAutoAction(deps: { runScript: RunScriptFn }, route: AutoActionRoute): Promise<AutoResult> {
  if (!KNOWN_OPS.has(route.op)) return { ok: false, rc: 2, message: `⚠️ unknown op: ${route.op}` };
  if (SELF_EXECUTED_OPS.has(route.op)) return { ok: false, rc: 2, message: `⚠️ ${route.op} is not script-dispatched` };
  if (route.op === "launch-bypass-worker") return { ok: false, rc: 19, message: "Telegram hook-bypass launch refused — start hook workers at the station." };
  const { code, stdout, stderr } = await deps.runScript(route.op, route.arg, route.time);
  if (route.op === "merge-public") return mapMergePublicResult(route.arg, route.time, code, stdout, stderr);
  if (route.op === "cr-grant-delta") {
    const log = stdout.match(/^log=(.+)$/m)?.[1];
    const backups = [...stdout.matchAll(/^backup=(.+)$/gm)].map((m) => m[1]).join(",") || undefined;
    const action = `granted fix delta for PR #${route.arg}`;
    return {
      ok: code === 0, rc: code, backups,
      message: code === 0
        ? `✅ ${action} (rc=0)${log ? `; log: ${log}` : ""}`
        : `⚠️ ${route.op} refused/failed (rc=${code}): ${firstLine(stderr) || firstLine(stdout) || `exit ${code}`}${log ? `; log: ${log}` : ""}`,
    };
  }
  if (BREAK_GLASS_OPS.has(route.op)) {
    const out = (stdout || "").trim().slice(0, 3500);
    const what = `${route.op}${route.arg !== "-" ? ` ${route.arg}` : ""}${route.time === "bypass" ? " --hook-bypass" : ""}`;
    return {
      ok: code === 0, rc: code,
      message: code === 0
        ? `✅ ${what} (rc=0)${out ? `\n${out}` : ""}`
        : `⚠️ ${what} refused/failed (rc=${code}): ${firstLine(stderr) || firstLine(stdout) || `exit ${code}`}`,
    };
  }
  const resolved = parseResolved(stdout);
  switch (code) {
    case 0:  return { ok: true, rc: 0, resolved, message: `✅ armed: ${resolved ?? route.arg} (${route.time})` };
    case 3:  return { ok: false, rc: 3, message: `⚠️ no resume handover for ${route.arg}` };
    case 4:  return { ok: false, rc: 4, message: `⚠️ ambiguous: ${firstLine(stderr)} — re-send /arm <full-path>` };
    case 5:  return { ok: false, rc: 5, message: `ℹ️ already armed for that handover — use the terminal to --force/replace` };
    default: return { ok: false, rc: code, message: `⚠️ couldn't arm ${route.arg}: ${firstLine(stderr) || `exit ${code}`}` };
  }
}

export type AuditResult = "armed" | "already-armed" | "ambiguous" | "refused-forwarded" | "no-match" | "error"
  | "merged" | "not-green" | "head-moved" | "no-open-pr"
  | "restarting" | "restart-unsupported" | "delta-granted"
  | "break-glass-ok" | "refused-agent" | "confirm-issued" | "confirm-refused" | "refused-group";
export type AuditFields = {
  chat_id: number; user: number; forwarded: boolean; op: string;
  arg: string; resolved?: string; backups?: string; time: string; rc: number; result: string;
};

function sanitize(s: string): string {
  return Array.from(s ?? "", (c) => ((c.codePointAt(0) ?? 0) < 0x20 ? " " : c))
    .join("")
    .replace(/\s+/g, " ")
    .trim();
}

export function formatAuditLine(f: AuditFields, now: string): string {
  return [
    now,
    `chat=${f.chat_id}`,
    `user=${f.user}`,
    `fwd=${f.forwarded ? 1 : 0}`,
    `op=${sanitize(f.op)}`,
    `arg=${sanitize(f.arg)}`,
    `resolved=${sanitize(f.resolved ?? "-") || "-"}`,
    `time=${sanitize(f.time)}`,
    `rc=${f.rc}`,
    `result=${sanitize(f.result)}`,
    ...(f.backups ? [`backups=${sanitize(f.backups)}`] : []),
  ].join(" ");
}

export function appendAuditLine(
  root: string,
  deps: { write?: (file: string, line: string) => Promise<void>; now?: () => string } = {},
) {
  const write = deps.write ?? appendLine;
  const now = deps.now ?? (() => new Date().toISOString());
  return async (f: AuditFields): Promise<void> => {
    try { await write(join(root, "auto-action-audit.log"), formatAuditLine(f, now())); }
    catch (e) { console.error(`[auto-action] audit write failed: ${e}`); }
  };
}
