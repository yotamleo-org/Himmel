// Promise: the Soaks & Rollouts page classifies every soak as running, errored, ready-to-flip or promoted from read-only sources, counts the alerts, and degrades without a state database.
import { test, expect, afterEach } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { classify, readSoaks, type StateRun } from "../soaks";
import { renderSoaks } from "../public/soaks.js";
import { PAGES, navLinks } from "../public/nav.js";
import { startServer } from "../server";

const HOUR = 3_600_000;
const NOW = Date.parse("2026-12-17T12:00:00Z");
const ago = (h: number) => new Date(NOW - h * HOUR).toISOString();
const TOKEN = "t".repeat(64);
const dirs: string[] = [];
const stops: (() => void)[] = [];
afterEach(() => { while (stops.length) stops.pop()!(); while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true }); });
const scratch = () => { const d = mkdtempSync(join(tmpdir(), "soaks-")); dirs.push(d); return d; };

const status = (spool: Record<string, number> = {}, extra: Record<string, unknown> = {}) =>
  ({ enabled: true, generation: 3, active: "ok", schema_version: 4, writer_min_version: 1, pending_migrations: 0, spool: { obs: 9, tmp: 0, drop: 0, skip: 0, overflow: 0, ...spool }, ...extra });
const shadow = (extra: Record<string, unknown> = {}) => {
  const s: Record<string, any> = { state: "running", generation: 3, clean_since: ago(2), roster_confirmed: ago(5), roster_dirty: 0, pairs: [{ class: "q", scope: "queue", last_ok: ago(1), fresh: true }], open: [], gaps: [], pending_losses: [], active: "ok", ...extra };
  if (!("clean_days" in extra) && typeof s.clean_since === "string") s.clean_days = Math.floor((NOW - Date.parse(s.clean_since)) / (24 * HOUR));
  return s;
};
const runner = (st: unknown, sh: unknown): StateRun => async (verb) => {
  const v = verb === "status" ? st : sh;
  return v === null ? { state: "absent" } : { state: "ok", json: v as Record<string, any> };
};
const env = (extra: Record<string, string> = {}) => ({ HOME: scratch(), ...extra });

test("a clean shadow rollout below the default 24h target is running", async () => {
  const f = await readSoaks(env(), runner(status(), shadow({ clean_since: ago(2) })), NOW);
  expect(f.items).toHaveLength(1);
  expect(f.items[0]).toMatchObject({ id: "himmel-state", state: "running", errors: 0, diffs: 0, targetMs: 24 * HOUR, elapsedMs: 2 * HOUR });
  expect(f.items[0].nextAction).toContain("ready to flip in 22h");
  expect(f.summary).toEqual({ total: 1, erroredCount: 0, readyToFlipCount: 0, runningCount: 1, promotedCount: 0 });
});

test("an unexplained shadow difference, a spool drop and a spool overflow each make it errored with the exact cause", async () => {
  const diff = await readSoaks(env(), runner(status(), shadow({ open: [{ class: "a", subject: "queue:x", since: ago(1), state: "open" }, { class: "a", subject: "queue:y", since: ago(1), state: "explained" }] })), NOW);
  expect(diff.items[0]).toMatchObject({ state: "errored", diffs: 1, errors: 0 });
  expect(diff.items[0].nextAction).toContain("1 unexplained shadow difference");
  expect(diff.items[0].nextAction).toContain("himmel-state shadow explain");
  const drop = await readSoaks(env(), runner(status({ drop: 2 }), shadow({ pending_losses: ["3-a.drop", "3-b.drop"] })), NOW);
  expect(drop.items[0]).toMatchObject({ state: "errored", errors: 2 });
  expect(drop.items[0].nextAction).toContain("2 dropped or overflowed spool records");
  const over = await readSoaks(env(), runner(status({ overflow: 1 }), shadow({ pending_losses: ["overflow"] })), NOW);
  expect(over.items[0]).toMatchObject({ state: "errored", errors: 1 });
  expect(over.summary).toMatchObject({ erroredCount: 1, readyToFlipCount: 0 });
});

test("errored wins even after the target duration has passed", async () => {
  const f = await readSoaks(env(), runner(status({ drop: 1 }), shadow({ clean_since: ago(100), pending_losses: ["3-a.drop"] })), NOW);
  expect(f.items[0].state).toBe("errored");
});

test("a drop file from an older generation is not a fault, since himmel-state's clock ignores it", async () => {
  const f = await readSoaks(env(), runner(status({ drop: 1 }), shadow({ clean_since: ago(2) })), NOW);
  expect(f.items[0]).toMatchObject({ state: "running", errors: 0 });
});

test("a clean-looking rollout whose himmel-state clean clock is not counting is errored, never ready-to-flip", async () => {
  const stale = await readSoaks(env(), runner(status(), shadow({ clean_since: ago(30), pairs: [{ class: "q", scope: "queue", last_ok: ago(9), fresh: false }] })), NOW);
  expect(stale.items[0]).toMatchObject({ state: "errored", errors: 1 });
  expect(stale.items[0].nextAction).toContain("1 observation pair not fresh");
  const roster = await readSoaks(env(), runner(status(), shadow({ clean_since: ago(30), roster_confirmed: null })), NOW);
  expect(roster.items[0]).toMatchObject({ state: "errored" });
  expect(roster.items[0].nextAction).toContain("the roster is not confirmed");
  const dirty = await readSoaks(env(), runner(status(), shadow({ clean_since: ago(30), roster_dirty: 1 })), NOW);
  expect(dirty.items[0].nextAction).toContain("the roster changed since it was confirmed");
  const hidden = await readSoaks(env(), runner(status(), shadow({ clean_since: ago(30), clean_days: 0 })), NOW);
  expect(hidden.items[0]).toMatchObject({ state: "errored", errors: 1 });
  expect(hidden.items[0].nextAction).toContain("clean clock is not counting");
  const shortWait = await readSoaks(env(), runner(status(), shadow({ clean_since: ago(2), clean_days: 0 })), NOW);
  expect(shortWait.items[0].state).toBe("running");
  const awaiting = await readSoaks(env(), runner(status(), shadow({ state: "awaiting-first-complete", clean_since: ago(100) })), NOW);
  expect(awaiting.items[0]).toMatchObject({ state: "running", elapsedMs: 0 });
});

test("a clean rollout whose clean clock has reached the target is ready-to-flip, and the target is configurable", async () => {
  const done = await readSoaks(env(), runner(status(), shadow({ clean_since: ago(26) })), NOW);
  expect(done.items[0]).toMatchObject({ state: "ready-to-flip", targetMs: 24 * HOUR });
  expect(done.items[0].nextAction).toContain("Clean for 26h (target 24h)");
  expect(done.summary.readyToFlipCount).toBe(1);
  const short = await readSoaks(env({ HIMMEL_SOAK_TARGET_HOURS: "1" }), runner(status(), shadow({ clean_since: ago(2) })), NOW);
  expect(short.items[0]).toMatchObject({ state: "running", targetMs: 24 * HOUR });
  const long = await readSoaks(env({ HIMMEL_SOAK_TARGET_HOURS: "168" }), runner(status(), shadow({ clean_since: ago(26) })), NOW);
  expect(long.items[0]).toMatchObject({ state: "running", targetMs: 168 * HOUR });
  const junk = await readSoaks(env({ HIMMEL_SOAK_TARGET_HOURS: "soon" }), runner(status(), shadow()), NOW);
  expect(junk.defaultTargetHours).toBe(24);
});

test("an absent state database, a disabled shadow and an unreadable one degrade without throwing", async () => {
  const absent = await readSoaks(env(), runner(null, null), NOW);
  expect(absent.items).toEqual([]);
  expect(absent.sources.stateDb).toMatchObject({ state: "absent" });
  expect(absent.summary.total).toBe(0);
  const off = await readSoaks(env(), runner(status({}, { enabled: false }), shadow({ state: "disabled" })), NOW);
  expect(off.items).toEqual([]);
  const half = await readSoaks(env(), async (verb) => (verb === "status" ? { state: "error", reason: "status timed out" } : { state: "absent" }), NOW);
  expect(half.sources.stateDb).toMatchObject({ state: "error", reason: "status timed out" });
  expect(half.items[0]).toMatchObject({ state: "errored", targetMs: 24 * HOUR });
  const halfShort = await readSoaks(env({ HIMMEL_SOAK_TARGET_HOURS: "1" }), async () => ({ state: "error", reason: "x" }), NOW);
  expect(halfShort.items[0].targetMs).toBe(24 * HOUR);
  const broke = await readSoaks(env(), async () => ({ state: "error", reason: "status exited 2" }), NOW);
  expect(broke.items[0]).toMatchObject({ state: "errored", id: "himmel-state" });
  expect(broke.sources.stateDb).toMatchObject({ state: "error", reason: "status exited 2" });
  expect(broke.summary.erroredCount).toBe(1);
});

test("registry entries plug in as extra soaks and can mark the shadow rollout promoted", async () => {
  const e = env();
  mkdirSync(join(e.HOME, ".himmel", "state"), { recursive: true });
  writeFileSync(join(e.HOME, ".himmel", "state", "soaks.json"), JSON.stringify({ soaks: [
    { id: "jira-mirror", name: "Jira mirror", startedAt: ago(30), targetHours: 24, flipAction: "Run the mirror flip." },
    { id: "queue-shadow", startedAt: ago(3), targetHours: 12, diffs: 2 },
    { id: "old-move", startedAt: ago(500), promoted: true },
    { id: "bad id", startedAt: ago(1) },
    { id: "bad-target", targetHours: -1 },
  ] }));
  const f = await readSoaks(e, runner(null, null), NOW);
  expect(f.items.map((i) => [i.id, i.state])).toEqual([["jira-mirror", "ready-to-flip"], ["queue-shadow", "errored"], ["old-move", "promoted"]]);
  expect(f.items[0].nextAction).toContain("Run the mirror flip.");
  expect(f.sources.registry).toEqual({ state: "ok", skipped: 2 });
  expect(f.summary).toEqual({ total: 3, erroredCount: 1, readyToFlipCount: 1, runningCount: 0, promotedCount: 1 });
  writeFileSync(join(e.HOME, ".himmel", "state", "soaks.json"), JSON.stringify({ soaks: [{ id: "himmel-state", promoted: true }] }));
  const p = await readSoaks(e, runner(status(), shadow()), NOW);
  expect(p.items).toHaveLength(1);
  expect(p.items[0]).toMatchObject({ id: "himmel-state", state: "promoted" });
  writeFileSync(join(e.HOME, ".himmel", "state", "soaks.json"), "{not json");
  expect((await readSoaks(e, runner(null, null), NOW)).sources.registry).toMatchObject({ state: "error" });
});

test("classify orders promoted, errored, ready-to-flip, running", () => {
  const base = { promoted: false, errors: 0, elapsedMs: 5, targetMs: 10 };
  expect(classify(base)).toBe("running");
  expect(classify({ ...base, elapsedMs: 10 })).toBe("ready-to-flip");
  expect(classify({ ...base, elapsedMs: 10, errors: 1 })).toBe("errored");
  expect(classify({ ...base, elapsedMs: 10, errors: 1, promoted: true })).toBe("promoted");
});

test("the page shows summary badges and one row per soak with its target, elapsed, errors, state and next action", async () => {
  const f = await readSoaks(env(), runner(status({ drop: 1 }), shadow({ clean_since: ago(5), pending_losses: ["3-a.drop"] })), NOW);
  const html = renderSoaks(f);
  expect(html).toContain("Soaks &amp; Rollouts");
  for (const k of ["errored", "ready-to-flip", "running", "promoted"]) expect(html).toContain(`data-summary="${k}"`);
  expect(html).toContain('data-summary="errored">errored 1');
  expect(html).toContain('data-soak="himmel-state"');
  expect(html).toContain('data-state="errored"');
  expect(html).toContain("5.0h / 24.0h");
  expect(html).toContain("1 / 0");
  expect(html).toContain("1 dropped or overflowed spool record");
  expect(renderSoaks(await readSoaks(env(), runner(null, null), NOW))).toContain("No soak or rollout is running.");
  expect(renderSoaks(null)).toContain("loading");
  const hostile = renderSoaks({ ...f, items: [{ ...f.items[0], name: "<img src=x onerror=1>", nextAction: "<b>go</b>" }] });
  expect(hostile).not.toContain("<img");
  expect(hostile).not.toContain("<b>go");
});

test("Soaks & Rollouts is off the rail on both documents (spec 5.10 W4); its page still answers until A10 deletes it", () => {
  expect(PAGES.map((p: { id: string }) => p.id)).not.toContain("soaks");
  const all = { shift: true, report: true, fleet: true, toolhealth: true, workflow: true, cost: true };
  for (const here of ["console", "agui"] as const)
    expect(navLinks({ here, token: TOKEN, current: "soaks", layers: all }).map((l: { label: string }) => l.label)).not.toContain("Soaks & Rollouts");
  expect(readFileSync(join(import.meta.dir, "../public/app.js"), "utf8")).toContain('id: "soaks"');
});

function boot(extra: Record<string, string> = {}) {
  const dir = scratch();
  const home = join(dir, "home"), root = join(dir, "root");
  mkdirSync(home); mkdirSync(root);
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN,
    env: { PATH: process.env.PATH, HOME: home, HANDOVER_DIR: root, CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), ...extra } });
  stops.push(() => s.stop());
  return { ...s, dir, home };
}
const get = (port: number, headers: Record<string, string> = { "X-Himmel-Token": TOKEN }, method = "GET") => fetch(`http://127.0.0.1:${port}/api/soaks`, { method, headers });

test("GET /api/soaks serves the feed from the state CLI, needs the token, and refuses a write method", async () => {
  const dir = scratch();
  const cli = join(dir, "state-cli.mjs");
  writeFileSync(cli, `const v = process.argv[2];
console.log(JSON.stringify(v === "status" ? ${JSON.stringify(status({ overflow: 1 }))} : ${JSON.stringify(shadow({ pending_losses: ["overflow"], clean_days: 1 }))}));\n`);
  chmodSync(cli, 0o644);
  const s = boot({ CONFIG_UI_STATE_CLI: cli });
  expect((await get(s.port, {})).status).toBe(401);
  expect((await get(s.port, { "X-Himmel-Token": TOKEN }, "POST")).status).toBe(405);
  const j = await (await get(s.port)).json();
  expect(j.items[0]).toMatchObject({ id: "himmel-state", state: "errored", errors: 1 });
  expect(j.summary.erroredCount).toBe(1);
  const page = await fetch(`http://127.0.0.1:${s.port}/soaks.js`, { headers: { "X-Himmel-Token": TOKEN } });
  expect(page.status).toBe(200);
});

test("GET /api/soaks with no state CLI output is absent, not an error", async () => {
  const dir = scratch();
  const cli = join(dir, "empty.mjs");
  writeFileSync(cli, "process.exit(0);\n");
  const j = await (await get(boot({ CONFIG_UI_STATE_CLI: cli }).port)).json();
  expect(j.items).toEqual([]);
  expect(j.sources.stateDb.state).toBe("absent");
});

test("I6: the soaks feed opens no SQLite database and writes no file", () => {
  const src = readFileSync(join(import.meta.dir, "../soaks.ts"), "utf8");
  expect(src).not.toMatch(/sqlite|Database\(|openWriter|writeFile|appendFile|mkdirSync|rmSync|unlink|rename/i);
  expect([...src.matchAll(/run\("([a-z-]+)"\)/g)].map((m) => m[1])).toEqual(["status", "shadow-status"]);
});
