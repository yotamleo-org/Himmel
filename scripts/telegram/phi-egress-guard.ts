// scripts/telegram/phi-egress-guard.ts — PHI/egress guard for env-injected worker spawns (spec D2): the same semantics as the launcher's wrapper guards, against the same config files. KEEP IN SYNC with scripts/claude-openrouter path_under_any.
// Fail-closed (unreadable guard config refuses, no --force on this path); the `cfgDir` default is a deployed on-disk path shared with scripts/claude-glm and the egress matrix, so rename the module, never the config contract.
import { accessSync, constants, lstatSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve, sep } from "node:path";

type GuardResult = { ok: true } | { ok: false; reason: string };

function dirProvable(d: string): boolean {
  for (;;) {
    try { lstatSync(d); break; } catch (e) { if ((e as NodeJS.ErrnoException).code !== "ENOENT") return false; }
    if (dirname(d) === d) return true;
    d = dirname(d);
  }
  try {
    if (!statSync(d).isDirectory()) return false;
    accessSync(d, constants.X_OK);
    return true;
  } catch { return false; }
}

function pathUnderAny(target: string, listFile: string): "hit" | "miss" | "unreadable" {
  if (!dirProvable(dirname(listFile))) return "unreadable";
  try { lstatSync(listFile); } catch (e) {
    return (e as NodeJS.ErrnoException).code === "ENOENT" ? "miss" : "unreadable";
  }
  let lines: string[];
  try {
    if (!statSync(listFile).isFile()) return "unreadable";
    lines = readFileSync(listFile, "utf8").split("\n");
  } catch { return "unreadable"; }
  const t = resolve(target) + sep;
  for (let root of lines) {
    root = root.replace(/\r$/, "").replace(/[\\/]+$/, "");
    if (!root) continue;
    const r = resolve(root) + sep;
    if (t === r || t.startsWith(r)) return "hit";
  }
  return "miss";
}

export function checkPhiEgressGuards(cwd: string, cfgDir: string = join(homedir(), ".config", "claude-glm")): GuardResult {
  for (const marker of [".salus", ".salus-profile"]) {
    try {
      statSync(join(cwd, marker));
      return { ok: false, reason: `phi-egress-guard: REFUSED — ${cwd} is PHI-marked (${marker}). No override exists.` };
    } catch (e) {
      const code = (e as NodeJS.ErrnoException | undefined)?.code;
      if (code !== "ENOENT")
        return { ok: false, reason: `phi-egress-guard: ${marker} at ${cwd} is not a readable stat target (stat code ${code ?? "?"}) — failing closed.` };
    }
  }
  for (const [file, label] of [["phi-roots", "PHI-marked (phi-roots)"], ["egress-denylist", "on the egress denylist"]] as const) {
    const rc = pathUnderAny(cwd, join(cfgDir, file));
    if (rc === "unreadable")
      return { ok: false, reason: `phi-egress-guard: guard config ${join(cfgDir, file)} is not a readable file, or its folder cannot be proven — failing closed.` };
    if (rc === "hit")
      return { ok: false, reason: `phi-egress-guard: REFUSED — ${cwd} is ${label}. No override on the unattended spawn path.` };
  }
  return { ok: true };
}
