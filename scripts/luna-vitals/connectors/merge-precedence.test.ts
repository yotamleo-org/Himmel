import { beforeAll, test, expect } from "bun:test";
import { join } from "node:path";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";

const ROOT = join(import.meta.dir, "..");
const SOURCES = [
  { name: "connector", value: 7.5, source: "google-health:sleep:HEALTH_CONNECT" },
  { name: "note", value: 6, source: "daily note: felt like 6h" },
  { name: "table", value: 8.25, source: "sleep table" },
];
const orders = SOURCES.flatMap((a) =>
  SOURCES.filter((b) => b !== a).flatMap((b) => [[a, b], [a, b, ...SOURCES.filter((c) => c !== a && c !== b)]]));

const at = { metric: "sleep_hours", date: "2026-06-28" };
const dir = mkdtempSync(join(tmpdir(), "luna-vitals-prec-"));

beforeAll(async () => {
  for (const s of SOURCES) {
    await Bun.write(join(dir, `${s.name}.json`), JSON.stringify({
      bucket: `${s.name}:2026-06-28`,
      rows: [{ ...at, value: s.value, source: s.source }],
      conflicts: [],
    }));
  }
});

test("every order of two or three artifacts is tried", () => {
  expect(new Set(orders.map((order) => order.map((s) => s.name).join())).size).toBe(12);
});

for (const order of orders) {
  const names = order.map((s) => s.name);
  test(`law: in every order of the --det artifacts the first one wins and the conflict keeps every value: ${names}`, async () => {
    const out = join(dir, `merged-${names.join("-")}.json`);
    const p = Bun.spawn(
      ["bun", "run", "cli.ts", "merge", ...names.flatMap((name) => ["--det", join(dir, `${name}.json`)]), "--out", out],
      { cwd: ROOT, stderr: "pipe" },
    );
    expect(await p.exited).toBe(0);
    const merged = JSON.parse(await Bun.file(out).text());
    const values = order.map(({ value, source }) => ({ value, source }));
    expect(merged.rows).toEqual([{ ...at, ...values[0] }]);
    expect(merged.conflicts).toEqual([{ ...at, values, chosen: values[0] }]);
  });
}
