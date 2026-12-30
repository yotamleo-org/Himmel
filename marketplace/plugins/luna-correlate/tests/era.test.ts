import { expect, test } from "bun:test";
import { splitEra, GALAXY_BOUNDARY } from "../src/era";

const DAY = 86_400_000;
const dayAfter = (date: string, n: number) => new Date(Date.parse(date) + n * DAY).toISOString().slice(0, 10);

test("law: a split keeps every sample exactly once, in the order given and on the right side of the boundary, with no empty period", () => {
  for (const boundary of [undefined, "2024-02-29", "2026-01-01"]) {
    const at = boundary ?? GALAXY_BOUNDARY;
    for (const start of [-400, -2, -1, 0, 1, 400]) {
      for (const count of [0, 1, 2, 3, 60]) {
        for (const step of [1, 7]) {
          const ascending = Array.from({ length: count }, (_, i) => ({ date: dayAfter(at, start + i * step), value: i }));
          for (const [name, points] of [["sleep_hours", ascending], ["hrv_ms", [...ascending].reverse()]] as const) {
            const before = points.filter((p) => Date.parse(p.date) < Date.parse(at));
            const after = points.filter((p) => Date.parse(p.date) >= Date.parse(at));
            expect(splitEra(name, points, boundary)).toEqual([
              { name: `${name} (pre ${at})`, points: before },
              { name: `${name} (${at}+)`, points: after },
            ].filter((e) => e.points.length > 0));
          }
        }
      }
    }
  }
});
