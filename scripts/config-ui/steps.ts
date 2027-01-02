// steps.ts — what a page's button may start: a fixed list of `himmelctl` calls, each shown first and run only after the click.
// A step checks its arguments and builds its own words; nothing from the browser is run as it came.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";

import { VAULT_STEPS } from "./vault-steps";

export type Step = { id: string; argv: (args: Record<string, unknown>) => string[] | { error: string } };
export type StepRun = { state: "running" | "done" | "failed"; lines: string[]; result: unknown; error: string | null };
type Plan = { argv: string[]; cwd: string; expires: number };
type Answer = { status: number; body: Record<string, unknown> };

export const STEPS: Step[] = [...VAULT_STEPS];

const PLAN_TTL_MS = 5 * 60_000;
const LINES_KEPT = 20;
const uniq = () => Buffer.from(crypto.getRandomValues(new Uint8Array(16))).toString("hex");
const parsed = (line: string | undefined): Record<string, unknown> | null => {
  try { const v = JSON.parse(line ?? ""); return v && typeof v === "object" ? v : null; } catch { return null; }
};

export function createSteps(o: { steps: Step[]; himmelctl: string; env: Record<string, string | undefined>; now: () => number; onEnd: (argv: string[], rc: number | null) => void }) {
  const plans = new Map<string, Plan>();
  const runs = new Map<string, StepRun>();
  const working = () => [...runs.values()].some((r) => r.state === "running");

  function start(argv: string[], cwd: string, ended: (run: StepRun, rc: number | null) => void): StepRun {
    const run: StepRun = { state: "running", lines: [], result: null, error: null };
    const child = spawn("node", [o.himmelctl, ...argv], { cwd, env: o.env as NodeJS.ProcessEnv, stdio: ["ignore", "pipe", "pipe"] });
    let last = "", wrong = "";
    createInterface({ input: child.stdout }).on("line", (l) => { last = l; if (!parsed(l)) run.lines = [...run.lines, l].slice(-LINES_KEPT); });
    createInterface({ input: child.stderr }).on("line", (l) => { wrong ||= l.replace(/^himmelctl: /, ""); });
    const finish = (rc: number | null, why = "") => {
      if (run.state !== "running") return;
      run.result = parsed(last);
      const said = (run.result as { error?: unknown } | null)?.error;
      run.error = typeof said === "string" ? said : rc === 0 ? null : wrong || why || `The step ended with ${rc}.`;
      run.state = rc === 0 && run.error === null ? "done" : "failed";
      ended(run, rc);
    };
    child.on("error", (e) => finish(null, e.message));
    child.on("close", (rc) => finish(rc));
    return run;
  }

  return {
    working,
    async preview(b: Record<string, unknown>, cwd: string): Promise<Answer> {
      const step = o.steps.find((s) => s.id === b.step);
      if (!step) return { status: 400, body: { error: "this page does not offer that step" } };
      const args = b.args ?? {};
      if (typeof args !== "object" || Array.isArray(args)) return { status: 400, body: { error: "the choices of the step could not be read" } };
      const argv = step.argv(args as Record<string, unknown>);
      if (!Array.isArray(argv)) return { status: 400, body: { error: argv.error } };
      const r = await new Promise<StepRun>((done) => start([...argv, "--dry-run", "--json"], cwd, done));
      if (r.state !== "done") return { status: 422, body: { error: r.error } };
      for (const [k, p] of plans) if (p.expires <= o.now()) plans.delete(k);
      const previewId = uniq();
      plans.set(previewId, { argv, cwd, expires: o.now() + PLAN_TTL_MS });
      return { status: 200, body: { previewId, plan: r.result } };
    },
    run(previewId: unknown): Answer {
      const plan = typeof previewId === "string" ? plans.get(previewId) : undefined;
      if (!plan || plan.expires <= o.now()) return { status: 409, body: { error: "the preview is too old, look at it again" } };
      if (working()) return { status: 409, body: { error: "another step is still running" } };
      plans.delete(previewId as string);
      runs.clear();
      const runId = uniq();
      runs.set(runId, start([...plan.argv, "--json"], plan.cwd, (_run, rc) => o.onEnd(plan.argv, rc)));
      return { status: 202, body: { runId } };
    },
    read(runId: string | null): Answer {
      const run = runs.get(runId ?? "");
      return run ? { status: 200, body: { ...run } } : { status: 404, body: { error: "this step is not known any more" } };
    },
  };
}
