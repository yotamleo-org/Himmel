import { cpSync, mkdirSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";

const REPO = join(import.meta.dir, "..", "..");

const BASE = ["scripts/peer-bridge", "bunfig.toml", "scripts/jira/vitest.setup.ts", "scripts/jira/bun-test-preload.ts", "scripts/jira/live/project-guard.ts"];

export function makeRedCopy(extra: string[] = []): string {
  const root = mkdtempSync(join(tmpdir(), "peer-red-"));
  for (const rel of [...BASE, ...extra]) {
    mkdirSync(dirname(join(root, rel)), { recursive: true });
    cpSync(join(REPO, rel), join(root, rel), { recursive: true });
  }
  return root;
}

export function failedTests(output: string): string[] {
  const names = output.split("\n").map(l => l.replace(/^\s+/, "")).filter(l => l.startsWith("(fail) ")).map(l => l.slice(7).replace(/ \[[0-9.]+m?s\]$/, ""));
  return [...new Set(names)];
}
