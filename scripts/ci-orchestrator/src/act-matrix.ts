// scripts/ci-orchestrator/src/act-matrix.ts
// The type + data surface the routing core depends on.
//
// The `act` compatibility matrix classifies every job in .github/workflows/ci.yml
// by whether nektos/act can run it faithfully in Docker, its OS set, and whether
// it's a heavy worker. Consumed by routing.ts (act-exec eligibility) and dedup.ts.
//
// SCOPE (this P2 slice): the TYPES, the committed `act-matrix.json` (authored
// from static analysis of ci.yml), and `loadMatrix()` (reads the committed JSON,
// zero-dep). The empirical fidelity classification (run each job under `act` on
// the VM — plan P1.1 Step 4) and the YAML `jobsInWorkflows()` discovery helper
// are the P1 infra chunk (they need the live VM / a YAML parser) and are NOT in
// this slice. The `fidelity` values below are STATIC best-effort, pending that
// live verification — loadMatrix + the shape test validate structure, not the
// fidelity verdict.
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

export type ActFidelity = "act-faithful" | "needs-shim" | "gha-only";
export type OsName = "linux" | "windows" | "macos";

export type ActMatrixEntry = { fidelity: ActFidelity; os: OsName[]; heavy: boolean; shim?: string };
export type ActMatrix = Record<string, ActMatrixEntry>;

export type ActMatrixFile = { jobs: ActMatrix; intentionallyAbsent: Record<string, string> };

function matrixPath(): string {
  const here = dirname(fileURLToPath(import.meta.url));
  return join(here, "..", "act-matrix.json");
}

function loadFile(path: string): ActMatrixFile {
  const raw = readFileSync(path, "utf8");
  return JSON.parse(raw) as ActMatrixFile;
}

export function loadMatrix(path: string = matrixPath()): ActMatrix {
  return loadFile(path).jobs;
}

export function loadIntentionallyAbsent(path: string = matrixPath()): Record<string, string> {
  return loadFile(path).intentionallyAbsent;
}
