// GET /api/rollup — the weekly roll-up (scripts/eval/weekly-rollup.py) as three trend cards, read-only; and the Health page's Trends section.
import { test, expect, afterEach } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { renderHealth } from "../public/health.js";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const TOKEN = "t".repeat(64);
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

type Row = Record<string, unknown>;
const week = (key: string, v: Row, delta: Row, partial = false): Row => ({ kind: "week", key, partial, since: key, until: key, delta, ...v });
const version = (key: string, v: Row, delta: Row): Row => ({ kind: "version", key, partial: false, since: key, until: key, delta, ...v });
const ROWS: Row[] = [
  week("2026-W40", { merges: 10, cost_eq_per_ticket: 100, red_main: 1 }, { merges: null, cost_eq_per_ticket: null, red_main: null }),
  week("2026-W41", { merges: 14, cost_eq_per_ticket: 100, red_main: 0 }, { merges: 4, cost_eq_per_ticket: 0, red_main: -1 }),
  week("2026-W42", { merges: 12, cost_eq_per_ticket: 120, red_main: 2 }, { merges: -2, cost_eq_per_ticket: 20, red_main: 2 }),
  week("2026-W43", { merges: 18, cost_eq_per_ticket: 150, red_main: 1 }, { merges: 6, cost_eq_per_ticket: 30, red_main: -1 }),
  week("2026-W44", { merges: 3, cost_eq_per_ticket: 10, red_main: 0 }, { merges: -15, cost_eq_per_ticket: -140, red_main: -1 }, true),
  version("v1.0.0", { merges: 40, cost_eq_per_ticket: 200, red_main: 3 }, { merges: null, cost_eq_per_ticket: null, red_main: null }),
  version("v1.1.0", { merges: 30, cost_eq_per_ticket: 150, red_main: 1 }, { merges: -10, cost_eq_per_ticket: -50, red_main: -2 }),
];

function boot(rows?: Row[], stubStatusBody?: string, view = "on") {
  const dir = mkdtempSync(join(tmpdir(), "rollup-route-"));
  const home = join(dir, "home"), root = join(dir, "root"), cad = join(dir, "cad");
  mkdirSync(home); mkdirSync(root);
  const file = join(dir, "weekly.jsonl");
  if (rows) writeFileSync(file, rows.map((r) => JSON.stringify(r)).join("\n") + "\n");
  if (stubStatusBody !== undefined) {
    mkdirSync(join(cad, "scripts", "eval"), { recursive: true });
    writeFileSync(join(cad, "scripts", "eval", "rollup-cadence.sh"), `#!/usr/bin/env bash\n${stubStatusBody}\n`);
  }
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000", HOME: home, HANDOVER_DIR: root, WEEKLY_ROLLUP_FILE: file, HIMMEL_REPORT_CADENCE_ROOT: cad, HIMMEL_STATUS_OPERATOR_VIEW: view } });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  return Object.assign(s, { dir });
}
const get = (port: number, headers: Record<string, string> = { "X-Himmel-Token": TOKEN }, method = "GET") =>
  fetch(`http://127.0.0.1:${port}/api/rollup`, { headers, method });

test("rollup: three cards with the by-week series, both deltas and one plain sentence, taken from the stored rows", async () => {
  const s = boot(ROWS);
  const r = await (await get(s.port)).json();
  expect(r.state).toBe("ok");
  const [velocity, cost, health] = r.cards;
  expect([velocity.id, cost.id, health.id]).toEqual(["velocity", "cost", "health"]);
  expect(velocity.spark.map((p: { value: number }) => p.value)).toEqual([10, 14, 12, 18]);
  expect(velocity.week).toMatchObject({ key: "2026-W43", value: 18, delta: 6 });
  expect(velocity.version).toMatchObject({ key: "v1.1.0", value: 30, delta: -10 });
  expect(velocity.sentence).toBe("Faster than last week and slower than last version");
  expect(cost.sentence).toBe("Costlier than last week and cheaper than last version");
  expect(cost.week.delta).toBe(30);
  expect(health.sentence).toBe("Healthier than last week and healthier than last version");
});

test("rollup: a card with no comparison says so; an empty series says no data yet", async () => {
  const s = boot([week("2026-W40", { merges: 10, cost_eq_per_ticket: null, red_main: 0 }, { merges: null, cost_eq_per_ticket: null, red_main: null })]);
  const r = await (await get(s.port)).json();
  expect(r.cards[0].sentence).toBe("No earlier week or version to compare with yet");
  expect(r.cards[1]).toMatchObject({ state: "nodata", sentence: "no data yet", spark: [] });
});

test("rollup: a running week alone is shown but never compared", async () => {
  const s = boot([week("2026-W44", { merges: 3, cost_eq_per_ticket: 10, red_main: 0 }, { merges: -15, cost_eq_per_ticket: -140, red_main: -1 }, true)]);
  const r = await (await get(s.port)).json();
  expect(r.cards[0].week).toMatchObject({ key: "2026-W44", value: 3, delta: null, partial: true });
  expect(r.cards[0].sentence).toBe("No earlier week or version to compare with yet");
});

test("rollup: each compared value names the row its delta compares against, and the running week is its own field", async () => {
  const s = boot(ROWS);
  const [velocity] = (await (await get(s.port)).json()).cards;
  expect(velocity.week).toMatchObject({ key: "2026-W43", prev_key: "2026-W42" });
  expect(velocity.version).toMatchObject({ key: "v1.1.0", prev_key: "v1.0.0" });
  expect(velocity.running).toEqual({ key: "2026-W44", value: 3 });
});

test("rollup: a first row has no prev_key, and with no running week the field is null", async () => {
  const s = boot([week("2026-W40", { merges: 10, cost_eq_per_ticket: 1, red_main: 0 }, { merges: null, cost_eq_per_ticket: null, red_main: null })]);
  const [velocity] = (await (await get(s.port)).json()).cards;
  expect(velocity.week).toMatchObject({ key: "2026-W40", prev_key: null });
  expect(velocity.running).toBeNull();
});

test("rollup: an absent file is state absent; the route is token-gated and read-only", async () => {
  const s = boot();
  expect(await (await get(s.port)).json()).toMatchObject({ state: "absent" });
  expect((await get(s.port, {})).status).toBe(401);
  expect((await get(s.port, { "X-Himmel-Token": TOKEN }, "POST")).status).toBe(405);
});

test("rollup: without the operator's view there is no answer and no Trends section on Health, whatever the file holds", async () => {
  for (const view of ["off", ""]) {
    const rollup = await (await get(boot(ROWS, undefined, view).port)).json();
    expect(rollup).toEqual({ state: "off" });
    expect(renderHealth(null, { ...{ bank: { state: "absent" }, workers: { state: "absent" }, monitoring: { state: "absent" }, mode: { state: "absent" } }, rollup })).not.toContain("Trends");
  }
});

test("Health page: the Trends section shows the three cards, a sparkline and the sentence", async () => {
  const s = boot(ROWS);
  const rollup = await (await get(s.port)).json();
  const html = renderHealth(null, { bank: { state: "absent" }, workers: { state: "absent" }, monitoring: { state: "absent" }, mode: { state: "absent" }, rollup }, { fleetHref: "/agui/" });
  expect(html).toContain('<h2 id="h-trends"><a href="/agui/#tab=trends"');
  for (const t of ["Velocity", "Cost", "Health"]) expect(html).toContain(`<h3>${t}</h3>`);
  expect(html).toContain("Faster than last week and slower than last version");
  expect(html).toContain("<polyline");
  expect(html).toContain("+6 vs last week");
  expect(html).toContain("-10 vs last version");
});

test("Health page: unknown roll-up job renders a How to fill it link to cadences docs", async () => {
  const unknown = await (await get(boot(undefined, `echo "boom" >&2; exit 1`).port)).json();
  const html = renderHealth(null, { bank: { state: "absent" }, workers: { state: "absent" }, monitoring: { state: "absent" }, mode: { state: "absent" }, rollup: unknown });
  expect(html).toMatch(/<a href="https:\/\/yotamleo-org\.github\.io\/Himmel\/cadences\/"[^>]*>How to fill it<\/a>/);
});

test("Health page: no roll-up shows 'no data yet' in the Trends section; strings are escaped", () => {
  expect(renderHealth(null, { bank: { state: "absent" }, workers: { state: "absent" }, monitoring: { state: "absent" }, mode: { state: "absent" } })).toContain("no data yet");
  const evil = `<img src=x onerror=alert(1)>`;
  const html = renderHealth(null, { bank: { state: "absent" }, workers: { state: "absent" }, monitoring: { state: "absent" }, mode: { state: "absent" }, rollup: { state: "ok", cards: [{ id: "velocity", title: evil, metric: evil, unit: evil, state: "ok", spark: [], week: null, version: null, sentence: evil }] } });
  expect(html).not.toContain("<img");
});

test("rollup job: a stub status gives off, on and unknown, and the absent reason says which", async () => {
  const off = await (await get(boot(undefined, `echo "not armed  HIMMEL-WeeklyRollup"`).port)).json();
  expect(off).toMatchObject({ state: "absent", job: "off" });
  expect(off.reason).toContain("job is off");
  const on = await (await get(boot(undefined, `echo "ARMED      HIMMEL-WeeklyRollup (0 6 * * 1)"`).port)).json();
  expect(on).toMatchObject({ state: "absent", job: "on" });
  expect(on.reason).toContain("is on and has not run yet");
  const unknown = await (await get(boot(undefined, `echo "boom" >&2; exit 1`).port)).json();
  expect(unknown).toMatchObject({ state: "absent", job: "unknown" });
  expect(unknown.reason).toContain("How to fill it");
  expect(unknown.reason).not.toContain("job is");
});

test("rollup job: a non-zero exit is unknown even when an ARMED line printed; a missing script is unknown", async () => {
  const s = boot(undefined, `echo "ARMED      HIMMEL-WeeklyRollup"; exit 1`);
  expect((await (await get(s.port)).json()).job).toBe("unknown");
  expect((await (await get(boot().port)).json()).job).toBe("unknown");
});

test("rollup job: a roll-up that exists still carries the job state, and the cards are untouched", async () => {
  const r = await (await get(boot(ROWS, `echo "ARMED      HIMMEL-WeeklyRollup"`).port)).json();
  expect(r).toMatchObject({ state: "ok", job: "on" });
  expect(r.cards).toHaveLength(3);
});

test("rollup job: the status read is cached and shared, so two requests, even at once, run it once", async () => {
  const s = boot(undefined, `exit 0`);
  const counter = join(s.dir, "runs");
  writeFileSync(join(s.dir, "cad", "scripts", "eval", "rollup-cadence.sh"), `#!/usr/bin/env bash\necho run >> "${counter}"\nsleep 0.3\necho "not armed  HIMMEL-WeeklyRollup"\n`);
  const [a, b] = await Promise.all([get(s.port), get(s.port)]);
  expect([(await a.json()).job, (await b.json()).job]).toEqual(["off", "off"]);
  expect((await (await get(s.port)).json()).job).toBe("off");
  expect(readFileSync(counter, "utf8").trim().split("\n")).toEqual(["run"]);
});

test("rollup job: the read runs off the request thread, so another route answers while status sleeps", async () => {
  const s = boot(undefined, `sleep 2; echo "not armed  HIMMEL-WeeklyRollup"`);
  const slow = get(s.port);
  const t0 = Date.now();
  expect((await fetch(`http://127.0.0.1:${s.port}/api/cost`, { headers: { "X-Himmel-Token": TOKEN } })).status).toBe(200);
  expect(Date.now() - t0).toBeLessThan(1000);
  expect((await (await slow).json()).job).toBe("off");
});

test("rollup job: the status read runs with the server's env, not the process's", async () => {
  const s = boot(undefined, `case "$HOME" in */rollup-route-*/home) echo "ARMED  HIMMEL-WeeklyRollup (cron: 0 6 * * 1)";; *) echo "not armed";; esac`);
  expect((await (await get(s.port)).json()).job).toBe("on");
});

test("rollup job: a status that outlasts its timeout is unknown", async () => {
  const s = boot(undefined, `exec sleep 30`);
  const { rollupJob } = await import("../rollup");
  expect(await rollupJob(join(s.dir, "cad", "scripts", "eval", "rollup-cadence.sh"), process.env, 300)).toBe("unknown");
});
