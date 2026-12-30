import { afterEach, expect, spyOn, test } from "bun:test";
import { spawnSync } from "node:child_process";
import * as fs from "node:fs";
import { appendFileSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { readToolHealth } from "../../eval/worker-digest/tool-health.mjs";

const dirs: string[] = [];
afterEach(() => { for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true }); });
const OBS = resolve(import.meta.dir, "../../observability");
const NOW = Date.parse("2026-10-07T23:59:00Z");

function world() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "tool-health-archive-"))); dirs.push(root);
  mkdirSync(join(root, "home"));
  const ledger = join(root, "eval-runs.jsonl");
  const registry = join(root, "registry.json");
  const shipped = JSON.parse(readFileSync(join(OBS, "ledgers.json"), "utf8")) as { ledgers: Array<Record<string, unknown>> };
  writeFileSync(registry, JSON.stringify({ ledgers: shipped.ledgers.filter((r) => r.id === "eval-runs").map((r) => ({ ...r, rotation_active: true })) }));
  const leg = (n: number, day: string, calls: number) => JSON.stringify({ kind: "eval-run", eval: "leg-trajectory", run_id: `leg-${n}`, status: "ok",
    ts: `${day}T12:00:00Z`, lane: "native", model: "m", config: {},
    meta: { leg: true, started_ts: Date.parse(`${day}T12:00:00Z`), tool_health: [{ agent: { id: "main" }, tool: "Bash", calls, failures: 1, errors: 1, denials: 0, day }] } });
  writeFileSync(ledger, [leg(1, "2026-10-03", 10), leg(2, "2026-10-06", 20)].join("\n") + "\n");
  const env = { PATH: process.env.PATH, HOME: join(root, "home"), HIMMEL_EVAL_RUNS_LEDGER: ledger,
    HIMMEL_WORKER_SESSION_FAILURES_LEDGER: join(root, "none.jsonl"), CLAUDE_CONFIG_DIR: join(root, "cfg") };
  const read = () => readToolHealth(env, new URLSearchParams(), NOW, { rtk: () => ({ state: "absent" }) });
  const compact = () => {
    const script = `
      const { compactLedger } = await import(${JSON.stringify(join(OBS, "ledger-archive.mjs"))});
      const registry = JSON.parse((await import('node:fs')).readFileSync(${JSON.stringify(registry)}, 'utf8'));
      compactLedger({ registry, id: 'eval-runs', writer: registry.ledgers[0].writer, policyOverride: (r) => r.ts >= '2026-10-05' });`;
    const out = spawnSync("node", ["--input-type=module", "-e", script], { encoding: "utf8", env: { ...env, HIMMEL_TMP_ROOT: root, NODE_OPTIONS: "--disable-warning=ExperimentalWarning" } });
    expect(out.stderr).toBe("");
    expect(out.status).toBe(0);
    expect(readFileSync(ledger, "utf8")).not.toContain('"run_id":"leg-1"');
  };
  const listing = () => readdirSync(root).sort().map((n) => `${n} ${statSync(join(root, n)).size} ${statSync(join(root, n)).mtimeMs}`);
  const archive = () => join(root, readdirSync(root).find((n) => n.endsWith(".jsonl.zst")) as string);
  return { root, ledger, env, read, compact, listing, archive };
}

test("legacy eval denominators are identical after a compaction and the read writes nothing", () => {
  const w = world();
  const before = w.read();
  expect(before.state).toBe("ok");
  expect(before.tools.find((t: any) => t.tool === "Bash")).toMatchObject({ calls: 30, failures: 2 });
  w.compact();
  const files = w.listing();
  expect(w.read()).toEqual(before);
  expect(w.listing()).toEqual(files);
});

for (const [name, damage] of [
  ["corrupt archive", (w: ReturnType<typeof world>) => appendFileSync(w.archive(), "x")],
  ["missing archive", (w: ReturnType<typeof world>) => rmSync(w.archive())],
  ["missing manifest", (w: ReturnType<typeof world>) => rmSync(w.ledger + ".manifest.json")],
  ["missing hot file", (w: ReturnType<typeof world>) => rmSync(w.ledger)],
] as const) {
  test(`a ${name} is incomplete, never an empty success`, () => {
    const w = world();
    w.compact();
    damage(w);
    const data = w.read();
    expect(data.state).toBe("incomplete");
    expect(data.reason).toContain("eval-runs");
    expect(data.tools).toEqual([]);
  });
}

test("a first compaction landing during the hot read loses no rows", () => {
  const w = world();
  const before = w.read();
  const original = fs.openSync;
  let raced = false;
  const spy = spyOn(fs, "openSync").mockImplementation(((path: any, ...rest: any[]) => {
    if (path === w.ledger && !raced) { raced = true; w.compact(); }
    return (original as any)(path, ...rest);
  }) as any);
  try { expect(w.read()).toEqual(before); } finally { spy.mockRestore(); }
  expect(raced).toBe(true);
});

test("a symlinked ledger whose archived target lost its hot file is incomplete", () => {
  const w = world();
  w.compact();
  const alias = join(w.root, "home", "eval-runs.jsonl");
  symlinkSync(w.ledger, join(w.root, "home", "shared.jsonl"));
  symlinkSync("shared.jsonl", alias);
  rmSync(w.ledger);
  const data = readToolHealth({ ...w.env, HIMMEL_EVAL_RUNS_LEDGER: alias }, new URLSearchParams(), NOW, { rtk: () => ({ state: "absent" }) });
  expect(data.state).toBe("incomplete");
  expect(data.reason).toContain("eval-runs");
});
