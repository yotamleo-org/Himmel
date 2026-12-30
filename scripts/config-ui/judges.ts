import { spawn } from "node:child_process";

type Env = Record<string, string | undefined>;
export type JudgesRead = (args: string[]) => Promise<{ ok: true; out: string } | { ok: false; reason: string }>;
export type JudgePoint = { kind: string; text: string; state: "open" | "filed" | "closed" };
export type JudgePaper = { id: string; repo: string; pr: number; branch: string | null; verdict: "GO" | "NO-GO"; cause: string | null; model: string | null; writtenAt: string | null; points: JudgePoint[] };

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

export async function readJudges(run: JudgesRead): Promise<{ state: "ok"; papers: JudgePaper[] } | { state: "absent" } | { state: "error"; reason: string }> {
  const r = await run(["list"]);
  if (!r.ok) return { state: "error", reason: r.reason };
  let papers: JudgePaper[] | null;
  try { papers = JSON.parse(r.out); } catch { return { state: "error", reason: "the database reader printed no answer" }; }
  return papers ? { state: "ok", papers } : { state: "absent" };
}

export async function readJudgePaper(run: JudgesRead, id: string): Promise<{ text: string } | null> {
  const r = await run(["text", id]);
  return r.ok && r.out ? { text: r.out } : null;
}
