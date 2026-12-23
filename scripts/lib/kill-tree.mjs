// scripts/lib/kill-tree.mjs -- the ONE process-tree kill for the JS/TS side of
// the harness.
//

export const SPAWN_OWN_GROUP = { detached: true };

export function killTree(pid, kill, opts = {}) {
  const problems = [];
  try {
    process.kill(-pid, "SIGKILL");
  } catch (e) {
    if (e?.code !== "ESRCH") problems.push(`group kill failed: ${e?.code ?? String(e)}`);
  }
  try { kill("SIGKILL"); } catch {}
  if (problems.length) return { ok: false, detail: problems.join("; ") };
  return { ok: true };
}
