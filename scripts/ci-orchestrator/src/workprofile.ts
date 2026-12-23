// scripts/ci-orchestrator/src/workprofile.ts
// Host work-profile resolver (resolves OQ4): `focus` (never run local CI), `shared` (spare cycles) or `drain` (idle window).
// FAIL TO `focus` when the signal is unknown; idle-detect is advisory, off by default, and NEVER the sole basis for opening `drain`.
export type WorkProfile = "focus" | "shared" | "drain";
export type LoadSample = { procCount: number; load1: number };

export function resolveProfile(opts: {
  manualToggle?: WorkProfile | null;
  now: Date;
  scheduleDrain?: [number, number];
  sample: LoadSample;
  threshold: number;
  idleAdvisory?: boolean;
}): { profile: WorkProfile; reason: string } {
  if (opts.manualToggle) {
    return { profile: opts.manualToggle, reason: `manual toggle: ${opts.manualToggle}` };
  }

  const below = opts.sample.load1 < opts.threshold;
  const [start, end] = opts.scheduleDrain ?? [1, 7];
  const h = opts.now.getHours();
  const inWindow = start <= end ? h >= start && h < end : h >= start || h < end;

  if (inWindow && below) {
    return { profile: "drain", reason: "schedule drain window + load below threshold" };
  }
  if (below) {
    return { profile: "shared", reason: "load below threshold, outside drain window" };
  }
  return { profile: "focus", reason: "load at/above threshold (or unknown) → protect local" };
}
