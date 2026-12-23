// scripts/ci-orchestrator/src/act-matrix.ts
// The type + data surface the routing core depends on: the `act` compatibility matrix classifies each ci.yml job
// by whether nektos/act runs it faithfully in Docker, its OS set and heavy-worker status; consumed by routing.ts and dedup.ts.
// The `fidelity` values are STATIC best-effort pending live VM verification; loadMatrix and the shape test validate structure, not the verdict.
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
