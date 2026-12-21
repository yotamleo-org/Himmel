// Promise: the Status page reads the state database read-only and shows exactly what the database holds: stage counts, tickets, pull requests, holds, waves and what needs the operator, in the operator's UI names; a missing, empty or switched-off database gives an honest empty page.
import { test, expect, afterEach } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, statSync } from "node:fs";
import { createHash } from "node:crypto";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { buildModel, readStatus, uiStep } from "../status-db";
import { renderStatus, STATUS_VIEWS } from "../public/status.js";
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
  expect(Object.fromEntries(m.breakdown.stages.map((x) => [x.id, x.count]))).toEqual({ todo: 3, agent: 1, built: 0, review: 2, go: 0, done: 1 });
  const step = (k: string) => m.tickets.find((t) => t.key === k)!.step;
  expect(["PROJ-1", "PROJ-2", "PROJ-3", "PROJ-4", "PROJ-5", "PROJ-6", "PROJ-7"].map(step))
    .toEqual(["agent/building", "review/open", "review/draft", "todo/chief", "done/merged", "todo/waits", "todo/notstarted"]);
  expect(m.tickets.find((t) => t.key === "PROJ-2")!.pr).toEqual({ repo: "o/n", number: 12, draft: false, state: "open" });
  expect(m.breakdown.base.map((b) => [b.label, b.count])).toEqual([["To do", 3], ["In progress, no PR", 1], ["In progress, PR open", 2], ["Done", 1]]);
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
  expect(readStatus(Date.now(), join(broken, "db", "missing.db")).source.state).toBe("absent");
});

test("reading changes nothing: the database bytes and its event count are the same after a read", () => {
  const s = seed();
  const before = { sha: sha(s.dbPath), mtime: statSync(s.dbPath).mtimeMs };
  for (let i = 0; i < 3; i++) readStatus(Date.now(), s.dbPath);
  expect({ sha: sha(s.dbPath), mtime: statSync(s.dbPath).mtimeMs }).toEqual(before);
});

type Rows = Record<string, unknown[]>;
const fake = (rows: Rows, log: string[] = []) => ({
  prepare: (sql: string) => ({
    all: () => { log.push("READ"); const t = /FROM (\w+)/.exec(sql)?.[1] ?? ""; if (!(t in rows)) throw new Error(`no such table: ${t}`); return rows[t].filter((r: any) => !sql.includes("outcome = 'complete'") || r.outcome === "complete"); },
    get: () => undefined,
  }),
  exec: (sql: string) => { log.push(sql); },
  close() {},
});
const T = (key: string, state: string, extra: Record<string, unknown> = {}) => ({ key, leg: null, doc: "d.md", state, raw_state: null, malformed: 0, record_present: 1, ...extra });
const PR = (number: number, ticket: string, extra: Record<string, unknown> = {}) => ({ repo: "o/n", number, branch: `${ticket.toLowerCase()}-x`, ticket, author: "a", head: null, gh_state: "open", is_draft: 0, is_fork: 0, created_at: "", slice: null, ...extra });
const base = { meta: [{ key: "enabled", value: "1" }], tickets: [], prs: [], ticket_holds: [] } as Rows;

test("a draft pull request is an open pull request: it counts under PR open, not under no PR", () => {
  const m = buildModel(fake({ ...base, tickets: [T("P-1", "live")], prs: [PR(1, "P-1", { is_draft: 1 })] }), Date.now());
  expect(m.tickets[0].step).toBe("review/draft");
  expect(m.breakdown.base.map((b) => b.count)).toEqual([0, 0, 1, 0]);
});

test("a merged subtask does not finish a ticket that still has an open subtask or a partial merge", () => {
  const merged = [PR(2, "P-2", { gh_state: "merged" })];
  const open = buildModel(fake({ ...base, tickets: [T("P-2", "live")], prs: merged, slices: [{ ticket: "P-2", state: "open", n: 1 }] }), Date.now());
  expect(open.tickets[0].stage).toBe("agent");
  const part = buildModel(fake({ ...base, tickets: [T("P-2", "live")], prs: merged, v_partial_merges: [{ ticket: "P-2", repo: "o/n", number: 2, slice: null, remaining: "proof still owed here" }] }), Date.now());
  expect(part.tickets[0].stage).toBe("agent");
  expect(part.needs.items.map((i) => i.kind)).toContain("owed-proof");
  expect(buildModel(fake({ ...base, tickets: [T("P-2", "live")], prs: merged }), Date.now()).tickets[0].stage).toBe("done");
});

test("a merged pull request on a ticket with no record and unfinished work stays open work, not not-started", () => {
  const m = buildModel(fake({ ...base, prs: [PR(6, "P-6", { gh_state: "merged" })], slices: [{ ticket: "P-6", state: "open", n: 1 }] }), Date.now());
  expect(m.tickets.map((t) => [t.key, t.step])).toEqual([["P-6", "agent/idle"]]);
});

test("a step the state database cannot report is shown as not reported, never as a zero", () => {
  const m = buildModel(fake(base), Date.now());
  expect(m.breakdown.stages.flatMap((s) => s.subs).filter((x) => !x.reported).map((x) => x.id)).toEqual(["built/ready"]);
  const html = renderStatus(m, { view: "workflow", mode: "step" });
  expect(html).toContain("not reported");
  const chain = renderStatus(m, { view: "workflow", mode: "chain" });
  expect(/data-stage="built"><div class="st-node-h"><b>[^<]*<\/b><span class="st-node-n">–</.test(chain)).toBe(true);
  expect(renderStatus(m, { view: "breakdown" })).toMatch(/data-stage="built">[\s\S]*?st-bar-n">–</);
});

test("an operator hold needs the chief even when the ticket has an open pull request, and an idle ticket is not working now", () => {
  const hold = { ticket: "P-3", kind: "operator", reason: "r", owner: "o", set_at: "2026-12-01T00:00:00Z", review_by: "2999-01-01T00:00:00Z", on_key: null, thread: null, until_date: null };
  const m = buildModel(fake({ ...base, tickets: [T("P-3", "live"), T("P-4", "idle"), T("P-5", "parked")], prs: [PR(3, "P-3")], ticket_holds: [hold] }), Date.now());
  expect(m.needs.items.map((i) => [i.kind, i.ref])).toEqual([["chief-decision", "P-3"]]);
  expect(m.live.active.map((t) => t.key)).toEqual(["P-3"]);
});

test("a core table that cannot be read is an error, not an empty healthy page; a failed ingest does not make the data fresh", () => {
  const broken = { ...base } as Rows;
  delete broken.tickets;
  expect(() => buildModel(fake(broken), Date.now())).toThrow(/no such table/);
  const now = Date.parse("2026-12-21T12:00:00Z");
  const failed = [{ run: "r2", started: "2026-12-21T11:59:00Z", ended: "2026-12-21T11:59:30Z", kind: "incremental", outcome: "stopped", inputs_complete: 0 }];
  const m = buildModel(fake({ ...base, ingest_runs: failed }), now);
  expect(m.source.stale).toBe(true);
  expect(m.source.lastIngest).toBeNull();
});

test("the read is one snapshot: a read transaction opens before the first query and is closed after", () => {
  const log: string[] = [];
  buildModel(fake(base, log), Date.now());
  expect(log[0]).toBe("BEGIN");
  expect(log.at(-1)).toBe("ROLLBACK");
  expect(log.slice(1, -1).every((x) => x === "READ")).toBe(true);
  expect(log.length).toBeGreaterThan(7);
});

test("buildModel survives a database with only the core tables", () => {
  const m = buildModel(fake(base), Date.now());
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

test("GET /api/status with no database file answers absent and says so, not an error", async () => {
  const s = seed({ populated: false });
  rmSync(s.dbPath, { force: true });
  Object.assign(process.env, s.env);
  const r = await get(boot({}).port, "/api/status");
  expect(r.status).toBe(200);
  const j = await r.json();
  expect(j.source.state).toBe("absent");
  expect(j.source.reason).toContain("no state database");
  expect(j.tickets).toEqual([]);
});

test("the browser test drives every view the page offers", () => {
  const e2e = readFileSync(join(import.meta.dir, "e2e/status.e2e.ts"), "utf8");
  for (const [id] of STATUS_VIEWS) expect(e2e).toMatch(new RegExp(`view\\(page, ["']${id}["']\\)`));
  expect(e2e).not.toMatch(/\b(test|describe)\.(skip|fixme|only)\b/);
});

test("two active queue documents of one repo count each unowned pull request once and render sibling wave sections", () => {
  const m = readStatus(Date.now(), seed({ multi: true }).dbPath);
  expect(m.waves.waves.map((w) => w.doc)).toEqual(["wave-a.md", "wave-b.md"]);
  expect(m.needs.items.filter((i) => i.kind === "unowned-pr").map((i) => i.ref)).toEqual(["o/n#14"]);
  expect(m.needs.count).toBe(3);
  const html = renderStatus(m, { view: "waves" });
  expect((html.match(/<section/g) ?? []).length).toBe((html.match(/<\/section>/g) ?? []).length);
  expect(html).not.toMatch(/data-wave="wave-a\.md"(?:(?!<\/section>).)*data-wave="wave-b\.md"/s);
});
