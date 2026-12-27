import { join } from "node:path";

/** Environment for a server whose health report is the stub, which counts its runs in `dir`. */
export const countedReport = (dir: string) => ({ CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), STUB_FEED_COUNT: join(dir, "reports") });

/** The number of the report the page gets before and after a save. */
export async function reportsAround(base: string, token: string, save: () => Promise<{ status: number }>): Promise<{ status: number; reports: number[] }> {
  const report = async (): Promise<number> => {
    for (;;) { const r = await fetch(`${base}/api/feed`, { headers: { "X-Himmel-Token": token } }); if (r.status !== 202) return (await r.json()).stubRun; }
  };
  const before = await report(), { status } = await save();
  return { status, reports: [before, await report()] };
}
