import { lstatSync } from "node:fs";
import { join } from "node:path";
import { firstRoot } from "./bots";

export function lockdownEnabled(root: string): boolean {
  for (const r of new Set([root, firstRoot(root)])) {
    try { lstatSync(join(r, "lockdown")); return true; }
    catch (e) { if ((e as NodeJS.ErrnoException).code !== "ENOENT") throw e; }
  }
  return false;
}
