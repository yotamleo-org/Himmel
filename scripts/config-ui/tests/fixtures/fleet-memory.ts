import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { startServer } from "../../server";

const status = "/proc/self/status";
const ownPeakKiB = () => existsSync(status) ? Number(/^VmHWM:\s+(\d+) kB$/m.exec(readFileSync(status, "utf8"))![1]) : process.resourceUsage().maxRSS;

const s = startServer({ port: 0, readOnly: true, fleetScript: join(process.env.HOME!, "fleet.sh") });
try {
  const r = await fetch(`http://127.0.0.1:${s.port}/api/agui/fleet`, { headers: { "X-Himmel-Token": s.token } });
  if (!r.ok) throw new Error(`Fleet returned ${r.status}`);
  const { sessions } = await r.json();
  const calls = sessions.map((row: { usage: { calls: number } }) => row.usage.calls);
  console.log(JSON.stringify({ calls, peak: ownPeakKiB() * 1024 }));
} finally { s.stop(); }
