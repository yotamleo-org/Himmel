#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";

export * from "../handover/claude-floor.mjs";

const isCli = (() => { try { return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url)); } catch { return false; } })();
if (isCli) {
  const target = fileURLToPath(new URL("../handover/claude-floor.mjs", import.meta.url));
  process.exitCode = spawnSync(process.execPath, [target, ...process.argv.slice(2)], { stdio: "inherit" }).status ?? 1;
}
