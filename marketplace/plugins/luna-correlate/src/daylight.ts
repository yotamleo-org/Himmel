import type { FactorPoint } from "./correlate";
import type { LocationDay } from "./proximity";
import { parseBbox } from "./fetchFactors";

export function daylightHours(date: string, latDeg: number): number {
  const d = new Date(date + "T00:00:00Z");
  const yearStart = Date.UTC(d.getUTCFullYear(), 0, 0);
  const dayOfYear = Math.floor((d.getTime() - yearStart) / 86_400_000);
  const lat = (latDeg * Math.PI) / 180;
  const decl = 0.409 * Math.sin((2 * Math.PI / 365) * dayOfYear - 1.39);
  const cosH = -Math.tan(lat) * Math.tan(decl);
  if (cosH >= 1) return 0;
  if (cosH <= -1) return 24;
  const halfDay = Math.acos(cosH);
  return (2 * halfDay * 24) / (2 * Math.PI);
}

export function daylightSeries(dates: string[], latDeg: number): FactorPoint[] {
  return dates.map(d => ({ date: d, value: daylightHours(d, latDeg) }));
}

export function daylightSeriesFromLocation(location: LocationDay[]): FactorPoint[] {
  return location.map(l => ({ date: l.date, value: daylightHours(l.date, l.lat) }));
}

/** Region-centroid latitude of a "lat_min,lon_min,lat_max,lon_max" bbox. */
export function bboxCentroidLat(bbox: string): number {
  const b = parseBbox(bbox);
  return (b.latMin + b.latMax) / 2;
}
