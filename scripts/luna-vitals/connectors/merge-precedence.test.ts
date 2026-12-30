import { test, expect } from "bun:test";
import { join } from "node:path";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";

// The order of the `--det` artifacts is the operator's only say in a disagreement: pass the
// connector's artifact before the ones made from notes and the measured value wins.

const ROOT = join(import.meta.dir, "..");
const SOURCES = [
  { name: "connector", value: 7.5, source: "google-health:sleep:HEALTH_CONNECT" },
  { name: "note", value: 6, source: "daily note: felt like 6h" },
  { name: "table", value: 8.25, source: "sleep table" },
];
const orders = SOURCES.flatMap((a) =>
  SOURCES.filter((b) => b !== a).flatMap((b) => [[a, b], [a, b, ...SOURCES.filter((c) => c !== a && c !== b)]]));

test("law: in every order of the --det artifacts the first one wins and the conflict keeps every value", async () => {
  const dir = mkdtempSync(join(tmpdir(), "luna-vitals-prec-"));
  const at = { metric: "sleep_hours", date: "2026-06-28" };
  for (const s of SOURCES) {
    await Bun.write(join(dir, `${s.name}.json`), JSON.stringify({
      bucket: `${s.name}:2026-06-28`,
      rows: [{ ...at, value: s.value, source: s.source }],
      conflicts: [],
    }));
  }
  expect(orders).toHaveLength(12);
  for (const [i, order] of orders.entries()) {
    const out = join(dir, `merged-${i}.json`);
    const p = Bun.spawn(
      ["bun", "run", "cli.ts", "merge", ...order.flatMap((s) => ["--det", join(dir, `${s.name}.json`)]), "--out", out],
      { cwd: ROOT, stderr: "pipe" },
    );
    expect(await p.exited).toBe(0);
    const merged = JSON.parse(await Bun.file(out).text());
    const values = order.map(({ value, source }) => ({ value, source }));
    expect(merged.rows).toEqual([{ ...at, ...values[0] }]);
    expect(merged.conflicts).toEqual([{ ...at, values, chosen: values[0] }]);
  }
}, 60_000);
