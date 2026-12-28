import { join } from "node:path";
import { startServer } from "../../server";
import { foldStats } from "../../agui/fleet";

const home = process.env.HOME!;
const s = startServer({ port: 0, readOnly: true, fleetScript: join(home, "fleet.sh"), projectRoot: home, fleetTtlMs: 0, fleetMaxAgeMs: 0 });
try {
  const calls: number[][] = [], bytes: number[] = [];
  for (const path of ["agui/fleet", "status", "status?part=needs", "status?part=closed", "status?part=chain",
    "status?part=ticket&t=PROJ-1", "shift", "phase-stats", "roadmap", "agui/fleet"]) {
    const before = foldStats.bytes;
    const r = await fetch(`http://127.0.0.1:${s.port}/api/${path}`, { headers: { "X-Himmel-Token": s.token } });
    if (!r.ok) throw new Error(`${path} returned ${r.status}`);
    if (path === "agui/fleet") {
      const { sessions } = await r.json();
      const counts = sessions.map((row: { usage: { calls: number } }) => row.usage.calls);
      calls.push(counts);
      bytes.push(foldStats.bytes - before);
    } else await r.text();
  }
  await Bun.sleep(2000);
  console.log(JSON.stringify({ calls, bytes, peak: process.resourceUsage().maxRSS * 1024, rest: process.memoryUsage().rss }));
} finally { s.stop(); }
