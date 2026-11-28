import type { SeriesPoint } from "./correlate";

export const GALAXY_BOUNDARY = "2025-01-01";

export type EraSeries = { name: string; points: SeriesPoint[] };

export function splitEra(
  name: string, points: SeriesPoint[], boundary = GALAXY_BOUNDARY,
): EraSeries[] {
  const before = points.filter(p => p.date < boundary);
  const after = points.filter(p => p.date >= boundary);
  const out: EraSeries[] = [];
  if (before.length) out.push({ name: `${name} (pre ${boundary})`, points: before });
  if (after.length) out.push({ name: `${name} (${boundary}+)`, points: after });
  return out;
}
