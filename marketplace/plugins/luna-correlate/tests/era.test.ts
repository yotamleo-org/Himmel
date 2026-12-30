import { expect, test } from "bun:test";
import { splitEra, GALAXY_BOUNDARY } from "../src/era";

const DAY = 86_400_000;
const dayAfter = (date: string, n: number) => new Date(Date.parse(date) + n * DAY).toISOString().slice(0, 10);

test("law: a split keeps every sample exactly once, on the right side of the boundary, with no empty period", () => {
  for (const boundary of [undefined, "2024-02-29", "2026-01-01"]) {
    const at = boundary ?? GALAXY_BOUNDARY;
    for (const start of [-400, -2, -1, 0, 1, 400]) {
      for (const count of [0, 1, 2, 3, 60]) {
        for (const step of [1, 7]) {
          const points = Array.from({ length: count }, (_, i) => ({ date: dayAfter(at, start + i * step), value: i })).reverse();
          const before = points.filter((p) => Date.parse(p.date) < Date.parse(at));
          const after = points.filter((p) => Date.parse(p.date) >= Date.parse(at));
          expect(splitEra("sleep_hours", points, boundary)).toEqual([
            { name: `sleep_hours (pre ${at})`, points: before },
            { name: `sleep_hours (${at}+)`, points: after },
          ].filter((e) => e.points.length > 0));
        }
      }
    }
  }
});
