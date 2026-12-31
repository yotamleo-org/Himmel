import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";

type Env = Record<string, string | undefined>;
export type JudgesRead = (args: string[]) => Promise<{ ok: true; out: string } | { ok: false; reason: string }>;
export type JudgePoint = { kind: string; text: string; state: "open" | "filed" | "closed" };
export type JudgePaper = { id: string; repo: string; pr: number | null; branch: string | null; ticket?: string | null; verdict: "GO" | "NO-GO"; cause: string | null; model: string | null; writtenAt: string | null; points: JudgePoint[] };

const CLI_TIMEOUT_MS = 8000;
const MAX_OUTPUT = 4 * 1024 * 1024;

export function spawnJudges(cli: string, env: Env, timeoutMs = CLI_TIMEOUT_MS): JudgesRead {
  return (args) => new Promise((resolve) => {
    let out = "", done = false;
    const child = spawn("node", ["--no-warnings", cli, ...args], { env: env as NodeJS.ProcessEnv, stdio: ["ignore", "pipe", "ignore"] });
    const finish = (r: Awaited<ReturnType<JudgesRead>>) => { if (!done) { done = true; clearTimeout(timer); resolve(r); } };
    const timer = setTimeout(() => { child.kill("SIGKILL"); finish({ ok: false, reason: "the database took too long to answer" }); }, timeoutMs);
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (d) => {
      out += d;
      if (out.length > MAX_OUTPUT) { child.kill("SIGKILL"); finish({ ok: false, reason: "the answer was too large" }); }
    });
    child.on("error", () => finish({ ok: false, reason: "the database reader did not start" }));
    child.on("close", (rc) => finish(rc === 0 ? { ok: true, out } : { ok: false, reason: `the database reader ended with ${rc}` }));
  });
}

type Count = { go: number; nogo: number };
export type JudgeNumbers = Count & { weeks: (Count & { from: string })[]; reasons: { cause: string | null; nogo: number; flipped: number }[]; models: (Count & { model: string | null })[] };
export type JudgeFaults = { note: string; rows: { kind: string; share: string; catch: string }[] };

export function readFaults(file: string): JudgeFaults | null {
  try {
    const r = JSON.parse(readFileSync(file, "utf8")) as { note?: unknown; rows?: unknown };
    if (typeof r.note !== "string" || !Array.isArray(r.rows)) return null;
    return { note: r.note, rows: r.rows.map((x: Record<string, unknown>) => ({ kind: String(x?.kind ?? ""), share: String(x?.share ?? ""), catch: String(x?.catch ?? "") })) };
  } catch {
    return null;
  }
}

async function readNumbers(run: JudgesRead): Promise<JudgeNumbers | null> {
  const r = await run(["numbers"]);
  if (!r.ok) return null;
  try { return JSON.parse(r.out); } catch { return null; }
}

export async function readJudges(run: JudgesRead): Promise<{ state: "ok"; papers: JudgePaper[]; numbers: JudgeNumbers | null } | { state: "absent" } | { state: "error"; reason: string }> {
  const [r, numbers] = await Promise.all([run(["list"]), readNumbers(run)]);
  if (!r.ok) return { state: "error", reason: r.reason };
  let papers: JudgePaper[] | null;
  try { papers = JSON.parse(r.out); } catch { return { state: "error", reason: "the database reader printed no answer" }; }
  return papers ? { state: "ok", papers, numbers } : { state: "absent" };
}

export async function readJudgePaper(run: JudgesRead, id: string): Promise<{ text: string } | null> {
  const r = await run(["text", id]);
  return r.ok && r.out ? { text: r.out } : null;
}
