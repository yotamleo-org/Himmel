import { spawnSync } from "node:child_process";
import { appendAudit } from "./audit";

const [script, auditPath] = process.argv.slice(2);
const argv = ["bash", script, "--rebuild-stale"];
const rc = spawnSync(argv[0], argv.slice(1), { stdio: "ignore" }).status;
try {
  appendAudit(auditPath, { time: new Date().toISOString(), action: "rebuild-stale", target: "himmel", value: null, argv, rc, before: null, after: null, ...(rc === 0 ? {} : { outcome: "error" as const }) });
} catch { process.exitCode = 1; }
process.exitCode ||= rc ?? 1;
