// scripts/ci-orchestrator/src/ci-coverage.ts
// Structural coverage gate: every job id in ci.yml must be
// modeled in act-matrix.json's `jobs` or listed in its `intentionallyAbsent`,
// or a rename/add in ci.yml drifts the orchestrator's topology model with no
// signal (exactly what happened to `shell-unit`).
import { readFileSync } from "node:fs";

export function extractJobIds(yaml: string): string[] {
  const lines = yaml.split("\n");
  const jobsLine = lines.findIndex((l) => /^jobs:\s*$/.test(l));
  if (jobsLine === -1) throw new Error("no top-level 'jobs:' key found");
  const ids: string[] = [];
  for (const line of lines.slice(jobsLine + 1)) {
    if (/^\s*$/.test(line) || /^\s*#/.test(line)) continue;
    if (/^\S/.test(line)) break;
    const m = line.match(/^ {2}([A-Za-z0-9_-]+):/);
    if (m) ids.push(m[1]);
  }
  return ids;
}

export function loadWorkflowJobIds(path: string): string[] {
  return extractJobIds(readFileSync(path, "utf8"));
}

export function checkCoverage(jobKeys: string[], modeled: Set<string>, intentionallyAbsent: Set<string>): { missing: string[] } {
  return { missing: jobKeys.filter((k) => !modeled.has(k) && !intentionallyAbsent.has(k)) };
}
