import { readFileSync } from "node:fs";

export type StepTime = { name: string; before: number | null; now: number | null };
export type StepTimes = { written: string; note: string; steps: StepTime[] };

const minutes = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) && v >= 0 ? v : null);

export function readStepTimes(file: string): StepTimes | null {
  try {
    const r = JSON.parse(readFileSync(file, "utf8")) as { written?: unknown; note?: unknown; steps?: unknown };
    if (typeof r.written !== "string" || typeof r.note !== "string" || !Array.isArray(r.steps)) return null;
    const steps = r.steps.flatMap((s: { name?: unknown; before?: unknown; now?: unknown }) =>
      typeof s?.name === "string" ? [{ name: s.name, before: minutes(s.before), now: minutes(s.now) }] : []);
    return { written: r.written, note: r.note, steps };
  } catch {
    return null;
  }
}
