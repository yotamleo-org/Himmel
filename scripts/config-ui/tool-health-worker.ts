// tool-health-worker.ts — the child process that builds the /api/tool-health body, so the server neither blocks on the
// scan nor keeps its memory. It answers one job at a time and ends when the server goes or after IDLE_MS without a job.
import { chainWindow } from "../eval/worker-digest/chain-incidents.mjs";
import { readToolHealthAsync } from "./health-sources";
import { mayExist } from "../state/open-readonly.mjs";
import { uiReadsTelemetry } from "../telemetry/read.mjs";
import { readT3ToolRowsAsync, t3File } from "./t3-tool-health";
import { eligibleFromInventory, scanToolInventory } from "./tool-inventory";

type Env = Record<string, string | undefined>;
export type Job = { id: number; env: Env; repoRoot: string; query: string; now: number };

export async function buildToolHealth({ env, repoRoot, query, now }: Omit<Job, "id">) {
  const params = new URLSearchParams(query), since = chainWindow(params, now).firstDay;
  const t3 = await readT3ToolRowsAsync(env, { stale: true, since });
  const eligible = eligibleFromInventory(scanToolInventory({ ...env, HIMMEL_REPO: repoRoot }, now, { clis: false }));
  const out: any = await readToolHealthAsync(env, params, now, { eligible, repoRoot, t3 });
  const file = t3File(env);
  if (t3 === null && !uiReadsTelemetry(env) && file && mayExist(file) && out.coverage) out.coverage.t3 = { state: "error" };
  return out;
}

const IDLE_MS = 5 * 60_000;
if (import.meta.main && process.send) {
  let idle: ReturnType<typeof setTimeout> | undefined;
  const rest = () => { clearTimeout(idle); idle = setTimeout(() => process.exit(0), IDLE_MS); };
  process.on("disconnect", () => process.exit(0));
  process.on("message", async (job: Job) => {
    clearTimeout(idle);
    const t = performance.now();
    try {
      const out: any = await buildToolHealth(job);
      const failedRead = out.state === "error" || out.state === "incomplete";
      process.send!({ id: job.id, body: JSON.stringify(out), ms: failedRead ? 0 : performance.now() - t });
    }
    catch (e) { process.send!({ id: job.id, error: String((e as Error)?.message || e) }); }
    rest();
  });
  rest();
}
