import { expect, test } from "bun:test";
import { lunarIllumination, lunarPhaseSeries } from "../src/lunar";

const DAY = 86_400_000;
const dayAfter = (date: string, n: number) => new Date(Date.parse(date) + n * DAY).toISOString().slice(0, 10);

// Published dates (UTC), independent of the formula under test.
const NEW_MOONS = ["2000-01-06", "2017-08-21", "2024-04-08", "2026-08-12"];
const FULL_MOONS = ["2000-01-21", "2018-07-27", "2022-11-08", "2025-03-14", "2026-03-03"];

test("law: it is dark at every published new moon and bright at every published full moon", () => {
  for (const d of NEW_MOONS) expect(lunarIllumination(d), d).toBeLessThan(0.06);
  for (const d of FULL_MOONS) expect(lunarIllumination(d), d).toBeGreaterThan(0.94);
});

test("law: from 1996 to 2036 every date stays in [0,1] and every 30-day cycle has a dark and a bright end", () => {
  const values = Array.from({ length: 41 * 366 }, (_, i) => lunarIllumination(dayAfter("1996-01-01", i)));
  expect(values.filter((v) => !(v >= 0 && v <= 1))).toEqual([]);
  for (let i = 0; i + 30 <= values.length; i++) {
    const cycle = values.slice(i, i + 30);
    expect(Math.min(...cycle)).toBeLessThan(0.02);
    expect(Math.max(...cycle)).toBeGreaterThan(0.98);
  }
});

test("law: a series keeps its dates in the order given, repeats included", () => {
  const cycle = Array.from({ length: 60 }, (_, i) => dayAfter("2025-12-15", i));
  for (const dates of [[], cycle, [...cycle].reverse(), ["2026-06-18", "2026-06-17", "2026-06-18"]]) {
    expect(lunarPhaseSeries(dates)).toEqual(dates.map((date) => ({ date, value: lunarIllumination(date) })));
  }
});
