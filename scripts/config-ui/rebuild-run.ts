import { spawnSync } from "node:child_process";
import { appendAudit } from "./audit";
import { releaseLock } from "./lock";

const [script, auditPath, lockPath, lockToken] = process.argv.slice(2);
const argv = ["bash", script, "--rebuild-stale"];
const record = (rc: number | null, failed: boolean) => {
  try {
    appendAudit(auditPath, { time: new Date().toISOString(), action: "rebuild-stale", target: "himmel", value: null, argv, rc, before: null, after: null, ...(failed ? { outcome: "error" as const } : {}) });
  } catch { process.exitCode = 1; }
};
record(null, false);
if (process.exitCode) process.exit();
process.stdout.write("started\n");
const rc = spawnSync(argv[0], argv.slice(1), { stdio: "ignore", env: { ...process.env, HIMMEL_RS_OWN_GROUP: String(process.pid) } }).status;
record(rc, rc !== 0);
if (lockPath) releaseLock(lockPath, lockToken);
process.exitCode ||= rc ?? 1;
