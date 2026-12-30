import { test, expect } from "bun:test";
import { formatSignalsNote } from "../src/signalsNote";
import type { Signal } from "../src/correlate";

const signal = (series: string, n: number, belowMinN: boolean, caveats: string[]): Signal => ({
  series, factor: "Kp-index", lagDays: 1,
  n, nHigh: 5, nLow: Math.max(n - 5, 0),
  rateHigh: 0.6, rateLow: 0.2, rateRatio: 3,
  correlation: n / 1000, caveats, belowMinN,
});

const CAVEATS = [
  [],
  ["Candidate signal only — correlation does not imply causation."],
  ["Device data.", "Confounders not controlled.", "Split at median 3."],
];

test("law: every note rules out a diagnosis, and every signal states its size, its caveats and whether it is too small to read", () => {
  const all: Signal[] = [];
  for (const n of [0, 1, 3, 19, 20, 25, 400]) {
    for (const belowMinN of [true, false]) {
      for (const caveats of CAVEATS) all.push(signal(`series-${all.length}`, n, belowMinN, caveats));
    }
  }
  for (const signals of [[], ...all.map((s) => [s]), all]) {
    const [head, ...sections] = formatSignalsNote(signals).split("\n## ");
    expect(head).toContain("This is not a diagnosis");
    expect(head).toContain("Correlation does not imply causation");
    expect(sections).toHaveLength(signals.length);
    for (const s of signals) {
      const section = sections.find((x) => x.startsWith(`${s.series} × Kp-index (lag 1d)\n`)) ?? "";
      expect(section).toContain(`- n=${s.n} (`);
      for (const word of ["below min-n", "not interpretable"]) expect(section.includes(word), section).toBe(s.belowMinN);
      expect(section.split("Caveats:\n")[1].trim()).toBe(s.caveats.map((c) => `- ${c}`).join("\n"));
    }
  }
});
