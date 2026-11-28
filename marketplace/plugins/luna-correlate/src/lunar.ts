import type { FactorPoint } from "./correlate";

const SYNODIC_DAYS = 29.530588853;
const NEW_MOON_ANCHOR_MS = Date.UTC(2000, 0, 6, 18, 14, 0);

export function lunarIllumination(date: string): number {
  const t = new Date(date + "T00:00:00Z").getTime();
  const days = (t - NEW_MOON_ANCHOR_MS) / 86_400_000;
  const phase = (((days % SYNODIC_DAYS) + SYNODIC_DAYS) % SYNODIC_DAYS) / SYNODIC_DAYS;
  return (1 - Math.cos(2 * Math.PI * phase)) / 2;
}

export function lunarPhaseSeries(dates: string[]): FactorPoint[] {
  return dates.map(d => ({ date: d, value: lunarIllumination(d) }));
}
