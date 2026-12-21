// Promise: the Status page reads himmel-state.db read-only and shows exactly what the database holds: stage counts, tickets, pull requests, holds, waves and what needs the operator, in the operator's UI names; a missing, empty or switched-off database gives an honest empty page.
import { test, expect, afterEach } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, statSync } from "node:fs";
import { createHash } from "node:crypto";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { buildModel, readStatus, uiStep } from "../status-db";
import { renderStatus } from "../public/status.js";
import { PAGES } from "../public/nav.js";
import { startServer } from "../server";
// @ts-ignore the fixture is plain ESM
import { seedStatusDb } from "../../state/tests/status-fixture.mjs";

const TOKEN = "t".repeat(64);
const dirs: string[] = [];
const stops: (() => void)[] = [];
const saved = { ...process.env };
afterEach(() => {
  while (stops.length) stops.pop()!();
  for (const k of Object.keys(process.env)) if (!(k in saved)) delete process.env[k];
  Object.assign(process.env, saved);
  while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true });
});
const scratch = () => { const d = mkdtempSync(join(realpathSync(tmpdir()), "status-")); dirs.push(d); return d; };
const seed = (o: Record<string, unknown> = {}) => seedStatusDb(scratch(), o);
const sha = (f: string) => createHash("sha256").update(readFileSync(f)).digest("hex");

test("a populated database gives exact stage counts, steps, pull requests, holds and the Needs you list", () => {
  const s = seed();
  const m = readStatus(Date.now(), s.dbPath);
  expect(m.source.state).toBe("ok");
  expect(m.counts).toMatchObject({ total: 7, open: 6, openPrs: 3, activeHolds: 2 });
  expect(Object.fromEntries(m.breakdown.stages.map((x) => [x.id, x.count]))).toEqual({ todo: 3, agent: 1, built: 1, review: 1, go: 0, done: 1 });
  const step = (k: string) => m.tickets.find((t) => t.key === k)!.step;
  expect(["PROJ-1", "PROJ-2", "PROJ-3", "PROJ-4", "PROJ-5", "PROJ-6", "PROJ-7"].map(step))
    .toEqual(["agent/building", "review/open", "built/draft", "todo/chief", "done/merged", "todo/waits", "todo/notstarted"]);
  expect(m.tickets.find((t) => t.key === "PROJ-2")!.pr).toEqual({ repo: "o/n", number: 12, draft: false, state: "open" });
  expect(m.breakdown.base.map((b) => [b.label, b.count])).toEqual([["To do", 3], ["In progress, no PR", 2], ["In progress, PR open", 1], ["Done", 1]]);
  expect(m.live.active.map((t) => t.key)).toEqual(["PROJ-1", "PROJ-2", "PROJ-3"]);
  expect(m.live.active[0].role).toBe("assigned agent");
  expect(m.live.prs.map((p) => p.number)).toEqual([12, 13, 14]);
  expect(m.live.holds.map((h) => [h.ticket, h.kind, h.expired, h.how])).toEqual([["PROJ-4", "operator", false, "instructions only"], ["PROJ-6", "chain-order", true, "instructions only"]]);
  expect(m.waves.waves).toMatchObject([{ doc: "wave-a.md", total: 6, done: 1, inFlight: 3, held: ["77"], blocked: true }]);
  expect(m.needs.items.map((i) => i.kind).sort()).toEqual(["chief-decision", "expired-hold", "unowned-pr"]);
  expect(m.needs.count).toBe(3);
});

test("the chain steps carry the operator's UI names", () => {
  const m = readStatus(Date.now(), seed().dbPath);
  const labels = m.breakdown.stages.flatMap((x) => x.subs.map((y) => y.label));
  expect(labels).toContain("Waiting for the chief’s decision");
  expect(labels).toContain("Waiting for another change to merge");
  expect(labels).toContain("Waiting for test capacity");
  expect(uiStep("Closed out")).toBe("Agent finished, workspace cleared");
  expect(m.words).toMatchObject({ agent: "assigned agent", station: "local machine", enforced: "enforced automatically", written: "instructions only", slice: "subtask" });
  expect(JSON.parse(readFileSync(join(import.meta.dir, "../public/ui-names.json"), "utf8")).steps).toHaveLength(11);
});

test("a missing database is absent, an empty one is switched off, and neither crashes or shows a ticket", () => {
  const absent = readStatus(Date.now(), join(scratch(), "nowhere.db"));
  expect(absent.source.state).toBe("absent");
  expect(absent.tickets).toEqual([]);
  expect(absent.breakdown.stages.map((x) => x.count)).toEqual([0, 0, 0, 0, 0, 0]);
  const off = readStatus(Date.now(), seed({ populated: false, enabled: false }).dbPath);
  expect(off.source.state).toBe("disabled");
  expect(off.source.reason).toContain("switched off");
  expect(off.tickets).toEqual([]);
  expect(off.needs.count).toBe(0);
  const broken = scratch();
  mkdirSync(join(broken, "db"));
  expect(readStatus(Date.now(), join(broken, "db", "himmel-state.db")).source.state).toBe("absent");
});

test("reading changes nothing: the database bytes and its event count are the same after a read", () => {
  const s = seed();
  const before = { sha: sha(s.dbPath), mtime: statSync(s.dbPath).mtimeMs };
  for (let i = 0; i < 3; i++) readStatus(Date.now(), s.dbPath);
  expect({ sha: sha(s.dbPath), mtime: statSync(s.dbPath).mtimeMs }).toEqual(before);
});

test("buildModel survives a database with no optional tables", () => {
  const rows = { meta: [{ key: "enabled", value: "1" }] } as Record<string, unknown[]>;
  const db = { prepare: (sql: string) => ({ all: () => { const t = /FROM (\w+)/.exec(sql)?.[1] ?? ""; if (!(t in rows)) throw new Error(`no such table: ${t}`); return rows[t]; }, get: () => undefined }), close() {} };
  const m = buildModel(db, Date.now());
  expect(m.source.state).toBe("ok");
  expect(m.tickets).toEqual([]);
});

test("I6: the feed opens the database only through the read-only reader and carries no write statement", () => {
  const src = readFileSync(join(import.meta.dir, "../status-db.ts"), "utf8");
  expect(src).toContain("openReader");
  expect(src).not.toMatch(/openWriter|DatabaseSync|new Database|\b(INSERT|UPDATE|DELETE|DROP|ALTER|CREATE|PRAGMA)\b|writeFile|appendFile|unlink|rename/);
});

test("the page renders every view from the model, in UI names, and escapes what the database holds", () => {
  const m = readStatus(Date.now(), seed().dbPath);
  const b = renderStatus(m, { view: "breakdown" });
  for (const k of ["PROJ-1", "PROJ-7"]) expect(b).toContain(`data-ticket="${k}"`);
  expect(b).toContain("Waiting for the chief’s decision");
  expect(b).toContain('data-bell-count>3<');
  expect(renderStatus(m, { view: "live" })).toContain('data-pr="o/n#14"');
  const w = renderStatus(m, { view: "waves" });
  expect(w).toContain('data-wave="wave-a.md"');
  expect(w).toContain("blocked by 1");
  const chain = renderStatus(m, { view: "workflow", mode: "chain" });
  expect(chain).toContain('data-step="todo/chief"');
  expect(renderStatus(m, { view: "workflow", mode: "main" })).not.toContain('data-stage="built"');
  expect(renderStatus(m, { view: "workflow", mode: "step" })).toContain("Short step");
  expect(renderStatus(m, { view: "breakdown", bell: true })).toContain('data-need="unowned-pr"');
  const hostile = { ...m, tickets: [{ ...m.tickets[0], key: "<img src=x onerror=1>" }] };
  expect(renderStatus(hostile, { view: "breakdown" })).not.toContain("<img");
  expect(renderStatus(null, {})).toContain("loading");
  expect(PAGES.map((p: { id: string }) => p.id)).toContain("status");
});

function boot(env: Record<string, string>) {
  const dir = scratch();
  const home = join(dir, "home"), root = join(dir, "root");
  mkdirSync(home); mkdirSync(root);
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN,
    env: { PATH: process.env.PATH, HOME: home, HANDOVER_DIR: root, CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), ...env } });
  stops.push(() => s.stop());
  return s;
}
const get = (port: number, path: string, headers: Record<string, string> = { "X-Himmel-Token": TOKEN }, method = "GET") => fetch(`http://127.0.0.1:${port}${path}`, { method, headers });

test("GET /api/status serves the database's feed, needs the token, refuses a write method and ships its script and names", async () => {
  const s = seed();
  Object.assign(process.env, s.env);
  const srv = boot({});
  expect((await get(srv.port, "/api/status", {})).status).toBe(401);
  expect((await get(srv.port, "/api/status", { "X-Himmel-Token": TOKEN }, "POST")).status).toBe(405);
  const j = await (await get(srv.port, "/api/status")).json();
  expect(j.source.state).toBe("ok");
  expect(j.counts.total).toBe(7);
  expect(j.needs.count).toBe(3);
  expect(j.tickets.map((t: { key: string }) => t.key)).toContain("PROJ-4");
  expect((await get(srv.port, "/status.js")).status).toBe(200);
  const names = await (await get(srv.port, "/ui-names.json")).json();
  expect(names.steps.map((x: { ui: string }) => x.ui)).toContain("Waiting for the chief’s decision");
});

test("GET /api/status with no database answers an honest empty page, not an error", async () => {
  const dir = scratch();
  mkdirSync(join(dir, "home"));
  Object.assign(process.env, { HOME: join(dir, "home"), HIMMEL_TMP_ROOT: dir });
  delete process.env.HIMMEL_STATE_DB_DIR;
  const r = await get(boot({}).port, "/api/status");
  expect(r.status).toBe(200);
  const j = await r.json();
  expect(["absent", "error"]).toContain(j.source.state);
  expect(j.tickets).toEqual([]);
});
