// Promise: GET /api/status joins its eight sources without changing one, keeps the last good read of a source that fails, and never names a file.
import { test, expect, afterEach } from "bun:test";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, statSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, parse } from "node:path";
import { startServer } from "../server";
import { readMainCi } from "../status-reader";
import type { Closed, StatusModel } from "../status-types";
// @ts-ignore the fixture is plain ESM
import { addEvents, ghPr, HEAD, issue, seedGithub, seedSources, seedStatusDb } from "../../state/tests/status-fixture.mjs";

const TOKEN = "t".repeat(64), HOUR = 3_600_000;
const undo: (() => void)[] = [];
afterEach(() => { while (undo.length) undo.pop()!(); });
const scratch = () => { const d = mkdtempSync(join(realpathSync(tmpdir()), "status-route-")); undo.push(() => rmSync(d, { recursive: true, force: true })); return d; };

type Opts = { sources?: boolean; env?: Record<string, string>; db?: Record<string, unknown> };
function boot(o: Opts = {}) {
  const dir = scratch(), db = seedStatusDb(dir, o.db ?? {}), src = o.sources === false ? null : seedSources(dir);
  const clock = { ahead: 0 };
  mkdirSync(join(dir, "handover"));
  const env: Record<string, string | undefined> = {
    PATH: process.env.PATH, HANDOVER_DIR: join(dir, "handover"), CONFIG_UI_IDLE_MS: "60000", HIMMEL_STATUS_OPERATOR_VIEW: "on", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), HIMMEL_SECRETS_KEYRING: "off", HIMMEL_CONFIG_DIR: join(dir, "conf"),
    HIMMEL_FLEET_T3_DB_TTL_MS: "0", ...db.env, ...(src ? src.env : { HIMMEL_JIRA_MIRROR: join(dir, "none"), HIMMEL_REPO: join(dir, "none"), T3CODE_HOME: join(dir, "none"), GH_REPO: "o/n" }), ...o.env,
  };
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env, now: () => Date.now() + clock.ahead });
  undo.push(() => s.stop());
  const raw = (query = "", headers: Record<string, string> = {}, init: RequestInit = {}) => fetch(`http://127.0.0.1:${s.port}/api/status${query}`, { headers: { "x-himmel-token": TOKEN, ...headers }, ...init });
  const ask: typeof raw = async (...request) => {
    for (let i = 0; i < 300 && ((await (await raw("?part=needs")).json()) as Pick<StatusModel, "owed">).owed?.reading; i++) await Bun.sleep(50);
    return raw(...request);
  };
  const model = async (query = "") => (await ask(query)).json() as Promise<StatusModel>;
  return { dir, db, src, clock, env, port: s.port, ask, model };
}
const steps = (m: StatusModel) => Object.fromEntries(m.tickets.map((t) => [t.key, t.step]));

test("the answer joins the sources, with Jira first", async () => {
  const { model, ask } = boot(), m = await model();
  expect(m.version).toEqual({ name: "v1.9.1", released: false });
  expect(steps(m)).toEqual({ "PROJ-2": "checks/running", "PROJ-3": "review/open", "PROJ-4": "todo/held", "PROJ-5": "todo/part", "PROJ-6": "todo/waits", "PROJ-7": "todo/backlog", "PROJ-9": "todo/design", "PROJ-11": "agent/building" });
  expect(m.counts).toEqual({ total: 9, done: 1, dropped: 1, open: 8, remainder: 0, residual: 0, owed: 2, openPrs: 2, ciUnknown: 0, elsewhere: { prs: 0, sessions: 0 } });
  expect(m.openPullRequests!.map((p) => p.number)).toEqual([12, 13, 14]);
  expect(Object.values(m.sources).map((s) => [s.state, s.stale])).toEqual(Array(8).fill(["ok", false]));
  expect(m.promises.map((p) => [p.n, p.shown])).toEqual([[1, false], [2, true]]);
  expect(m.tickets.find((t) => t.key === "PROJ-5")).toMatchObject({ promise: 1, owed: 1, merged: [102], openSubtasks: 1, parent: "PROJ-20" });
  expect(m.tickets.find((t) => t.key === "PROJ-2")!.sessions.map((s) => [s.threadId, s.kind])).toEqual([["t-review", "review"]]);
  expect(Object.keys(m.outside).sort()).toEqual(["PROJ-20", "PROJ-21", "PROJ-22", "PROJ-23"]);
  expect(m.asks).toEqual([]);
  expect(m.notReady).toEqual([{ id: "owed-3", key: "PROJ-4", text: "Confirm that the old reports still open", reason: "action next-step" }]);
  expect([m.prBase, m.jiraBase]).toEqual(["https://github.com/o/n", null]);
  const closed = await (await ask("?part=closed")).json() as { tag: string; tickets: Closed[] };
  expect(closed.tag).toBe(m.closedTag);
  expect(closed.tickets.map((t) => [t.key, t.step, t.merged])).toEqual([["PROJ-1", "done/merged", [101]], ["PROJ-8", "done/dropped", []]]);
});

const put = (file: string, text: string) => { mkdirSync(dirname(file), { recursive: true }); writeFileSync(file, text); };
const NINE = ["todo/held", "todo/locked", "todo/sign", "checks/parked", "go/signed", "agent/blocked", "todo/proof", "todo/decide"];
const PROG = { status: "In Progress", cat: "In Progress" };
const AT = [31, 32, 33, 34, 35, 37, 38, 39];
function withRecords() {
  const b = boot(), src = b.src!, acks = join(b.db.home, ".himmel/state/denial-acks"), at = {
    ack: (name: string) => join(acks, name),
    claim: (name: string) => join(src.state, "proof-launch", `${name}.json`), design: (name: string) => join(src.bucket, "specs/designs", name),
  };
  const page = (ts: number) => `leg=x\ncount=2\nclass=SHIP-STEP\nts=${ts}\n`, claim = (key: string, x = {}) => JSON.stringify({ key, outcome: "launched", ...x });
  const files: [number, object][] = [[31, {}], [32, {}], [33, { labels: ["phase:design"] }], [34, {}], [35, {}], [36, PROG], [37, PROG], [38, { labels: ["phase:build"] }], [39, { labels: ["phase:build"] }], [40, PROG], [41, PROG], [42, PROG], [43, PROG], [44, {}]];
  for (const [n, x] of files) put(join(src.mirror, `PROJ-${n}.md`), issue(n, `Row ${n}`, x));
  seedGithub(dirname(b.db.env.GH_CMD), [34, 35].map((n) => ghPr(n, `feat/proj-${n}-x`, `feat: [PROJ-${n}] row`, { headRefOid: HEAD })));
  addEvents(b.dir, ({ pr, hold }: any) => [
    ["ticket.held", "PROJ-31", hold("PROJ-31", "gate", "2030-01-01T00:00:00Z")], ["ticket.held", "PROJ-32", hold("PROJ-32", "file-collision", "2030-01-01T00:00:00Z")],
    ...[34, 35].map((n) => ["pr.seen", `o/n#${n}`, pr("o/n", n, `feat/proj-${n}-x`, { head: HEAD })]),
    ["row.open", "pull-34", { id: "pull-34", type: "pull", data: { repo: "o/n", number: 34, ticket: "PROJ-34", head: HEAD, step: "On hold", since: "2026-01-15T11:00:00Z", waits_for: "chief", hold_reason: "Held for review", checks: "none", conflict: "no", queued: "no", merged_at: "" } }],
    ["pr.go_step", "PROJ-35", { number: 35, head_sha: HEAD, step: "go-signed", note: "not for the page" }],
  ]);
  put(at.design("PROJ-33-plan.md"), "# Plan\n");
  put(at.design("PROJ-33-plan.md.critic-spec-r1.md"), "# round 1\n\n- **o1** (minor; operator-critical: spend-grant) the step buys a paid seat\n\nSPEC CLEAN\n");
  execFileSync(process.execPath, [join(import.meta.dir, "../../telegram/chief-route.ts"), "round-seed", "--all", join(src.bucket, "specs")], { env: { PATH: process.env.PATH, HOME: b.db.home }, stdio: "ignore" });
  for (const n of [37, 42, 43]) put(at.ack(`feat+proj-${n}-x.page`), page(1000));
  put(at.ack("feat+proj-42-x.ack"), page(1000));
  put(at.ack("feat+proj-43-x.1000.wack"), page(1000));
  put(at.claim("PROJ-38-0123456789ab-1"), claim("PROJ-38"));
  put(at.claim("PROJ-44-0123456789ab-1"), claim("PROJ-44", { ended: 5 }));
  put(at.claim("archive/PROJ-44-0123456789ab-2"), claim("PROJ-44"));
  writeFileSync(join(src.bucket, "owed.jsonl"), JSON.stringify({ op: "add", id: "v1", kind: "proof", key: "PROJ-39", actor: "chief", action: "validate-proof", text: "Close it" }) + "\n");
  return { ...b, at };
}
const counted = (m: StatusModel) => Object.fromEntries(NINE.map((id) => [id, m.stages.flatMap((s) => s.steps).find((s) => s.id === id)?.count]));

test("eight steps get their tickets from records that are already on the machine", async () => {
  const { ask } = withRecords(), text = await (await ask()).text(), m = JSON.parse(text) as StatusModel, of = steps(m);
  expect(Object.fromEntries(NINE.map((id, i) => [id, of[`PROJ-${AT[i]}`]]))).toEqual(Object.fromEntries(NINE.map((id) => [id, id])));
  expect(counted(m)).toEqual({ ...Object.fromEntries(NINE.map((id) => [id, 1])), "todo/held": 2 });
  expect([40, 41, 42, 43, 44].map((n) => of[`PROJ-${n}`])).toEqual([...Array(4).fill("agent/building"), "todo/ready"]);
  for (const word of ["not for the page", HEAD, "SHIP-STEP"]) expect([word, text.includes(word)]).toEqual([word, false]);
});

test("a record that cannot be read leaves its step without a number, not with a zero", async () => {
  const { at, db, src, model } = withRecords();
  writeFileSync(db.dbPath, "this is no database");
  writeFileSync(at.ack("feat+proj-37-x.page"), "class=SHIP-STEP\n");
  writeFileSync(at.claim("PROJ-38-0123456789ab-1"), "{");
  writeFileSync(join(src!.bucket, "owed.jsonl"), "{");
  put(join(src!.bucket, "specs/ledgers/spec-rounds/PROJ-33.jsonl"), "{ half\n");
  expect(counted(await model())).toEqual(Object.fromEntries(NINE.map((id) => [id, null])));
});

test("the database comes from the server's own env, not from process.env", async () => {
  const other = seedStatusDb(scratch(), { populated: false }), saved = { ...process.env };
  undo.push(() => { for (const k of Object.keys(process.env)) if (!(k in saved)) delete process.env[k]; Object.assign(process.env, saved); });
  Object.assign(process.env, other.env);
  const m = await boot().model();
  expect(m.sources.db.state).toBe("ok");
  expect(m.tickets.find((t) => t.key === "PROJ-2")!.prs.map((p) => p.number)).toEqual([12]);
});

test("without a Jira copy the page runs on the database alone", async () => {
  const { model, ask } = boot({ sources: false }), m = await model("?version=v1.9.1");
  expect([m.version, m.versions]).toEqual([null, []]);
  expect(m.sources.jira).toEqual({ state: "absent", reason: "there is no local Jira copy on this machine", stale: false });
  expect(steps(m)).toEqual({ "PROJ-1": "agent/building", "PROJ-2": "review/open", "PROJ-3": "review/open", "PROJ-4": "todo/held", "PROJ-6": "todo/waits", "PROJ-7": "todo/ready" });
  expect(m.counts).toMatchObject({ total: 7, done: 1, openPrs: 2 });
  expect(m.openPullRequests!.map((p) => p.number)).toEqual([12, 13, 14, 15]);
  expect(m.notes.map((n) => n.id)).toEqual(["unowned-prs", "expired-holds", "chief-decision"]);
  expect((await (await ask("?part=ticket&t=PROJ-5")).json() as { done: boolean }).done).toBe(true);
});

test("no source at all is an empty page that says why, not an error", async () => {
  const { ask } = boot({ sources: false, db: { absent: true } }), r = await ask();
  expect(r.status).toBe(200);
  const m = await r.json() as StatusModel;
  expect(m.sources.db).toMatchObject({ state: "absent", reason: "there is no state database on this machine yet" });
  expect(Object.values(m.sources).map((s) => s.state === "absent" && !!s.reason)).toEqual(Array(8).fill(true));
  expect([m.tickets, m.notes, m.counts.total]).toEqual([[], [], 0]);
});

test("a failed read keeps the last good data", async () => {
  const { model, db, src } = boot(), before = await model();
  writeFileSync(db.dbPath, "this is no database");
  writeFileSync(src!.store, "this is no database either");
  rmSync(join(src!.repo, ".git"), { recursive: true });
  const m = await model();
  for (const id of ["db", "git", "t3"] as const) {
    expect([id, m.sources[id].state, typeof m.sources[id].reason, m.sources[id].at]).toEqual([id, "error", "string", before.sources[id].at]);
  }
  expect(steps(m)).toEqual(steps(before));
  expect(m.tickets.map((t) => [t.prs, t.sessions, t.merged])).toEqual(before.tickets.map((t) => [t.prs, t.sessions, t.merged]));
  expect(m.notes.find((n) => n.id === "sources")!.refs).toEqual(["db", "git", "t3"]);
  expect(JSON.stringify(m.sources)).not.toContain(db.dbPath);
});

test("a Jira copy that stopped syncing is stale", async () => {
  const { model, clock } = boot();
  expect((await model()).sources.jira.stale).toBe(false);
  clock.ahead = 61 * 60_000;
  const m = await model();
  expect([m.sources.jira.state, m.sources.jira.stale, m.sources.db.stale, m.sources.git.stale]).toEqual(["ok", true, true, false]);
  expect(m.notes.find((n) => n.id === "sources")!.refs).toEqual(["jira", "db"]);
  clock.ahead = 25 * HOUR;
  expect((await model()).sources.git.stale).toBe(true);
});

test("with work rows in the database the answer has the work, today's merges, and exactly the operator's own list", async () => {
  const { model, ask } = boot({ db: { work: true } }), m = await model();
  expect(Object.keys(m.work!.lists)).toEqual(["ledger", "needs", "order"]);
  expect([m.work!.running, m.work!.waiting, m.work!.faster].map((l) => l.map((r) => r.text))).toEqual([["Draw the month faster", "Mail the weekly report"], ["Import events from a phone"], ["Cheaper checks"]]);
  expect(m.work!.dropped.map((r) => [r.text, r.why])).toEqual([["Print the calendar", "nobody"]]);
  expect(m.work!.merged.map((p) => p.number)).toEqual([102, 101]);
  expect(m.asks.map((a) => [a.no, a.text, a.now])).toEqual([["1", "Swap the account", true], ["2", "Try the new command", true], ["3", "Read the short text", false]]);
  const needs = await (await ask("?part=needs")).json() as StatusModel;
  expect(needs.asks).toEqual(m.asks);
  expect((await boot().model()).work).toBeNull();
});

test("what is owed has the time of its ledger, not of the read of it, and is not called old because nobody changed it", async () => {
  const { model, src } = boot(), file = join(src!.bucket, "owed.jsonl"), old = new Date("2026-01-02T03:04:05.000Z");
  utimesSync(file, old, old);
  expect((await model()).sources.owed).toMatchObject({ state: "ok", stale: false, at: old.toISOString() });
});

test("13711: the list of promises has the time of its file, and is not called old because nobody changed it", async () => {
  for (const hours of [48, 1]) {
    const { model, src } = boot(), at = new Date(Date.now() - hours * HOUR);
    utimesSync(join(src!.bucket, "specs/versions/v1.9.1-promise.tsv"), at, at);
    const { sources } = await model();
    expect([hours, sources.promises.state, sources.promises.stale, Math.round((Date.now() - Date.parse(sources.promises.at!)) / HOUR)]).toEqual([hours, "ok", false, hours]);
  }
});

test("localhost is sent to the address that holds the sign-in, and only for a page", async () => {
  const { ask } = boot(), port = new URL((await ask()).url).port;
  const get = (path: string, init: RequestInit = {}, host = `localhost:${port}`) => fetch(`http://127.0.0.1:${port}${path}`, { redirect: "manual", ...init, headers: { host, ...init.headers } });
  const sent = await get("/?a=1");
  expect([sent.status, sent.headers.get("location")]).toEqual([307, `http://127.0.0.1:${port}/?a=1`]);
  expect((await get("/api/status", { headers: { "x-himmel-token": TOKEN } })).status).toBe(403);
  expect((await get("/", { method: "POST" })).status).toBe(403);
  for (const host of ["localhost", `localhost:${Number(port) + 1}`, `example.com:${port}`]) expect((await get("/", {}, host)).status).toBe(403);
});

const hashes = (dir: string): Record<string, string> => Object.fromEntries((readdirSync(dir, { recursive: true }) as string[]).filter((f) => statSync(join(dir, f)).isFile())
  .map((f) => [f, createHash("sha256").update(readFileSync(join(dir, f))).digest("hex")]));

test("every source has the same bytes after the reads", async () => {
  const { ask, src, db } = boot(), dirs = [db.root, src!.mirror, src!.repo, src!.t3, src!.state, src!.bucket];
  const files = () => Object.fromEntries(dirs.map((d) => [d, Object.fromEntries(Object.entries(hashes(d)).filter(([f]) => !/-(wal|shm)$/.test(f)))]));
  const before = files();
  for (const q of ["", "?part=closed", "?part=needs", "?part=ticket&t=PROJ-1", "?version=none"]) await (await ask(q)).arrayBuffer();
  expect(files()).toEqual(before);
});

test("the answer holds no file path and no queue document", async () => {
  const { ask, dir, src, db } = boot();
  writeFileSync(join(src!.bucket, "owed.jsonl"), JSON.stringify({ op: "add", id: "p1", kind: "step", key: "PROJ-4", actor: "operator", text: `Read ${dir}/notes/plan.md, ~/x/y.txt and wave-a.md, then /api/status` }) + "\n");
  writeFileSync(join(src!.state, "workers", "PROJ-3.json"), "{");
  let all = "";
  for (const q of ["", "?part=closed", "?part=needs", "?part=ticket&t=PROJ-1"]) all += await (await ask(q)).text();
  expect(all).toContain("Read (file), (file) and (file), then /api/status");
  for (const word of [dir, tmpdir() + "/", "wave-a", ".sqlite", parse(db.dbPath).name, "owed.jsonl", process.env.HOME!]) expect([word, all.includes(word)]).toEqual([word, false]);
});

test("the version is chosen by name, No version is one of them, and an unknown one is refused", async () => {
  const { ask, model } = boot();
  const none = await model("?version=none");
  expect([none.version, none.tickets.map((t) => t.key)]).toEqual([{ name: "none", released: false }, ["PROJ-22"]]);
  expect(none.sources.promises.state).toBe("absent");
  expect((await model("?version=v1.9.0")).counts).toMatchObject({ total: 1, done: 1 });
  for (const q of ["?version=v7", "?version=", "?version=..%2F..", "?part=closed&version=v7", "?part=wrong"]) expect([q, (await ask(q)).status]).toEqual([q, 400]);
});

test("part=follow gives what a pull request went through, and no events for one that nobody knows", async () => {
  const { ask } = boot();
  expect(await (await ask("?part=follow&pr=o%2Fn%2312")).json()).toMatchObject({ events: [{ step: "upload", text: "Uploaded, the pull request is open" }] });
  for (const pr of ["o%2Fn%23999", "..%2Fx", ""]) expect(await (await ask(`?part=follow&pr=${pr}`)).json()).toEqual({ events: null });
});

test("part=ticket gives a ticket of any version, and 404 for a key nobody knows", async () => {
  const { ask } = boot();
  expect(await (await ask("?part=ticket&t=PROJ-1")).json()).toMatchObject({ key: "PROJ-1", version: "v1.9.1", done: true, merged: [{ number: 101, title: "feat(calendar): [PROJ-1] open on today" }] });
  expect(await (await ask("?part=ticket&t=PROJ-21")).json()).toMatchObject({ version: "v1.9.2", done: false, merged: [] });
  for (const t of ["PROJ-999", "", "../x"]) expect((await ask(`?part=ticket&t=${encodeURIComponent(t)}`)).status).toBe(404);
});

type Needs = Pick<StatusModel, "notes" | "asks" | "notReady" | "owed">;
const stepRow = (id: string, x = {}) => JSON.stringify({ op: "add", id, kind: "step", actor: "operator", action: "next-step", next_action: "Send the message", capability: "own-account", due: "2027-02-01", key: "PROJ-4", text: `Check ${id}`, ...x }) + "\n";
function withLedger(o: Opts = {}, rows = stepRow("o1")) {
  const b = boot(o), file = join(b.src!.bucket, "owed.jsonl");
  writeFileSync(file, rows);
  const needs = async () => (await b.ask("?part=needs")).json() as Promise<Needs>;
  return { ...b, file, needs };
}
const ids = (n: Needs) => n.asks.map((a) => a.id);

test("13213: without the operator's view no answer has what only the operator acts on, and the work stays", async () => {
  const on = boot(), off = boot({ env: { HIMMEL_STATUS_OPERATOR_VIEW: "off" } }), unset = boot({ env: { HIMMEL_STATUS_OPERATOR_VIEW: "" } });
  const full = await on.model(), own = JSON.stringify(full);
  const settled = async (b: typeof off) => { let m = await b.model(); while (m.sources.github.state === "reading") { await Bun.sleep(50); m = await b.model(); } return m; };
  expect(full).toMatchObject({ notReady: [{ id: "owed-3" }], promises: [{ n: 1 }, { n: 2 }], counts: { owed: 2 } });
  expect(own).toContain("Confirm that the old reports still open");
  for (const b of [off, unset]) {
    const m = await settled(b), text = JSON.stringify(m);
    expect(["asks", "notReady", "notes", "owed", "desks"].filter((k) => k in m)).toEqual([]);
    expect([m.userView, m.promises, m.counts.owed]).toEqual([true, [], 0]);
    expect(Object.keys(m.sources).sort()).toEqual(["db", "git", "github", "jira", "t3", "workers"]);
    expect(text).not.toContain("Confirm that the old reports still open");
    for (const p of full.promises) expect(text).not.toContain(p.text);
    expect(m.tickets.map((t) => [t.key, t.title, t.promise, t.owed])).toEqual(full.tickets.map((t) => [t.key, t.title, 0, 0]));
    expect(m.openPullRequests!.map((p) => p.number)).toEqual(full.openPullRequests!.map((p) => p.number));
    expect(m.stages.flatMap((s) => s.steps.map((x) => x.id)).filter((id) => ["todo/sign", "todo/proof", "todo/decide", "agent/blocked"].includes(id))).toEqual([]);
    expect(await (await b.ask("?part=needs")).json()).toEqual({ userView: true });
    const closed = await (await b.ask("?part=closed")).json() as { tickets: Closed[] };
    expect(closed.tickets.map((t) => [t.promise, t.owed])).toEqual(closed.tickets.map(() => [0, 0]));
  }
});

test("13213: without the operator's view the order of work stays, and what the chief noted beside a line does not", async () => {
  const on = await boot({ db: { work: true, top: true } }).model(), off = await boot({ db: { work: true, top: true }, env: { HIMMEL_STATUS_OPERATOR_VIEW: "off" } }).model();
  expect(on.top!.front.some((l) => l.note)).toBe(true);
  expect(on.top!.changed!.why).not.toBe("");
  expect(on.order!.rows.some((r) => r.note)).toBe(true);
  const text = JSON.stringify(off);
  for (const note of [...on.top!.front, ...on.order!.rows].map((l) => l.note).filter(Boolean)) expect(text).not.toContain(note!);
  expect([off.top!.changed, off.top!.front.map((l) => l.title)]).toEqual([null, on.top!.front.map((l) => l.title)]);
  expect(off.order!.rows.map((r) => [r.title, r.state])).toEqual(on.order!.rows.map((r) => [r.title, r.state]));
  expect(off.work!.running.map((r) => r.text)).toEqual(on.work!.running.map((r) => r.text));
  const pieces = await boot({ db: { pieces: true } }).model(), plain = await boot({ db: { pieces: true }, env: { HIMMEL_STATUS_OPERATOR_VIEW: "off" } }).model();
  expect(pieces.work!.audit!.pieces.some((p) => p.state === "letgo" && p.note)).toBe(true);
  expect(plain.work!.audit!.pieces).toEqual(pieces.work!.audit!.pieces.map((p) => (p.state === "letgo" ? { ...p, note: "" } : p)));
});

test("13230: part=needs gives the cards, what is not ready, the notes and how the ledger was read", async () => {
  const { needs, model } = withLedger({}, stepRow("o1") + stepRow("o2", { next_action: undefined })), m = await model();
  const n = await needs();
  expect(n).toEqual({ asks: m.asks, notReady: m.notReady, notes: m.notes, owed: m.owed });
  expect([ids(n), n.notReady.map((x) => x.id), n.owed]).toEqual([["o1"], ["o2"], { state: "ok" }]);
});

test("13230: a half-written last line from the start is a failed read and no list", async () => {
  const { needs } = withLedger({}, `${stepRow("o1")}{"op":"add","id":"o2"`);
  const n = await needs();
  expect([ids(n), n.notReady, n.owed.state]).toEqual([[], [], "failed"]);
  expect(n.owed.reason).toBe("1 line of the owed ledger cannot be read");
});

test("13270: a row without its id, or a close row without its ref, is a failed read that says why", async () => {
  for (const lost of [{ op: "add", kind: "step", actor: "operator", text: "Lost" }, { op: "close", key: "PROJ-1" }]) {
    const n = await withLedger({}, `${stepRow("o1")}${JSON.stringify(lost)}\n`).needs();
    expect([ids(n), n.owed]).toEqual([[], { state: "failed", reason: "1 line of the owed ledger cannot be read" }]);
  }
});

test("13230: a half-written last line after a good read keeps the last good list and says that it failed", async () => {
  const { needs, file } = withLedger();
  expect(ids(await needs())).toEqual(["o1"]);
  writeFileSync(file, `${stepRow("o1")}${stepRow("o2")}{"op":"clo`);
  const n = await needs();
  expect([ids(n), n.owed.state]).toEqual([["o1"], "failed"]);
});

test("13230: a machine with no ledger says so", async () => {
  const { needs, file } = withLedger();
  rmSync(file);
  const n = await needs();
  expect([ids(n), n.owed.state, typeof n.owed.reason]).toEqual([[], "absent", "string"]);
});

test("13230: without a ledger, what waits outside it is still listed as not ready", async () => {
  const { needs, file, src } = withLedger();
  rmSync(file);
  writeFileSync(join(src!.bucket, "x-HANDOFF.md"), "## Open operator items\n\n- PROJ-4: choose the name\n");
  const n = await needs();
  expect([ids(n), n.notReady.map((i) => i.text), n.owed]).toEqual([[], ["Choose the name"], { state: "absent", reason: "there is no owed ledger on this machine" }]);
});

test("13230: places that only do not exist leave the list complete", async () => {
  const chief = join(scratch(), "none-chief.md");
  const { needs } = withLedger({ env: { HIMMEL_CHIEF_DOC: chief } });
  expect((await needs()).owed).toEqual({ state: "ok" });
});

test("13230: an outside read that fails as a whole marks the list, not the ledger", async () => {
  const { dir, ask } = boot({ sources: false, db: { absent: true } }), bucket = join(dir, "handover", "someone", "himmel");
  mkdirSync(bucket, { recursive: true });
  writeFileSync(join(bucket, "owed.jsonl"), stepRow("o1"));
  const n = await (await ask("?part=needs")).json() as Needs;
  expect([ids(n), n.owed]).toEqual([["o1"], { state: "ok", outsideMissing: true }]);
});

test("13230: a review ledger that cannot be read marks the list", async () => {
  const { needs, src } = withLedger();
  mkdirSync(join(src!.bucket, "specs", "designs"), { recursive: true });
  mkdirSync(join(src!.bucket, "specs", "ledgers", "spec-rounds"), { recursive: true });
  writeFileSync(join(src!.bucket, "specs", "ledgers", "spec-rounds", "PROJ-4.jsonl"), "{ half\n");
  expect((await needs()).owed).toEqual({ state: "ok", outsideMissing: true });
});

test("13230: a newest HANDOFF that is not UTF-8 marks the list", async () => {
  const { needs, src } = withLedger();
  writeFileSync(join(src!.bucket, "x-HANDOFF.md"), Buffer.from([0x23, 0x23, 0x20, 0xff, 0xfe, 0x0a]));
  expect((await needs()).owed).toEqual({ state: "ok", outsideMissing: true });
});

test("13638: the step is shown without its path and without a secret", async () => {
  const secret = "s3cr3t-value-0123456789";
  const { needs, model } = withLedger({ env: { SOME_API_TOKEN: secret } }, stepRow("o1", { next_action: `Run ~/x/sign.sh with ${secret}` }));
  for (const todo of [(await needs()).asks[0].todo, (await model()).asks[0].todo]) {
    expect(todo).toStartWith("Run (file) with ");
    expect(todo).not.toContain(secret);
  }
});

test("13638: an address in the step stays as it is", async () => {
  const { needs, model } = withLedger({}, stepRow("o1", { next_action: "Open /api/status and read it" }));
  for (const answer of [await needs(), await model()]) expect(answer.asks[0].todo).toBe("Open /api/status and read it");
});

test("13271: a step that changes only its path is marked as another step", async () => {
  const marks = [];
  for (const file of ["~/x/old.sh", "~/x/new.sh"]) {
    const [card] = (await withLedger({}, stepRow("o1", { next_action: `Run ${file} now` })).needs()).asks;
    expect(card.todo).toBe("Run (file) now");
    expect(card.mark).toMatch(/^[0-9a-f]{16}$/);
    marks.push(card.mark);
  }
  expect(marks[1]).not.toBe(marks[0]);
  const [plain] = (await withLedger({}, stepRow("o1")).needs()).asks;
  expect("mark" in plain).toBe(false);
});

test("13230: a new failing pull request changes neither number", async () => {
  const { needs, dir, clock } = withLedger(), before = await needs();
  expect(before.notes.map((n) => n.id)).not.toContain("failing-checks");
  seedGithub(dir, [ghPr(12, "proj-2-review", "feat: [PROJ-2] count", { statusCheckRollup: [{ name: "unit", status: "COMPLETED", conclusion: "FAILURE" }] })]);
  clock.ahead = 6 * 60_000;
  const after = await needs();
  expect(after.notes.map((n) => n.id)).toContain("failing-checks");
  expect(after.asks).toEqual(before.asks);
});

test("a 304 still brings the new sync time", async () => {
  const { ask, src, clock } = boot(), first = await ask(), etag = first.headers.get("etag")!;
  expect(JSON.parse(first.headers.get("x-himmel-sources-at")!).jira).toBe((await first.json() as StatusModel).sources.jira.at!);
  const later = new Date(Date.now() + 1000).toISOString();
  writeFileSync(join(src!.mirror, ".cursor.json"), JSON.stringify({ lastSync: later }));
  clock.ahead = 60_000;
  const again = await ask("", { "if-none-match": etag });
  expect(again.status).toBe(304);
  expect(JSON.parse(again.headers.get("x-himmel-sources-at")!).jira).toBe(later);
  const closed = await ask("?part=closed");
  expect((await ask("?part=closed", { "if-none-match": closed.headers.get("etag")! })).status).toBe(304);
  clock.ahead = 2 * HOUR;
  expect((await ask("", { "if-none-match": etag })).status).toBe(200);
});

test("a large answer is compressed when the browser accepts it, and not otherwise", async () => {
  const { ask } = boot(), raw = { decompress: false } as RequestInit;
  const zipped = await ask("", { "accept-encoding": "gzip, br" }, raw), plain = await ask("", { "accept-encoding": "identity" }, raw);
  expect([zipped.headers.get("content-encoding"), plain.headers.get("content-encoding")]).toEqual(["gzip", null]);
  const body = JSON.parse(new TextDecoder().decode(Bun.gunzipSync(new Uint8Array(await zipped.arrayBuffer()))));
  expect(body.tickets).toEqual((await plain.json() as StatusModel).tickets);
  expect(zipped.headers.get("content-security-policy")).toBe(plain.headers.get("content-security-policy"));
});

test("the time to merged comes from the state database and the merged history", async () => {
  const b = boot(), created = new Date(Date.now() - 2 * 3_600_000).toISOString();
  addEvents(b.dir, ({ pr }: any) => [["pr.seen", "o/n#101", pr("o/n", 101, "proj-1-open-on-today", { created_at: created })]]);
  addEvents(b.dir, () => [["pr.gone", "o/n#101", { repo: "o/n", number: 101 }]]);
  expect((await b.model()).shipped).toEqual({ minutes: 120, changes: 1 });
});

test("the Jira address is sent without an account, and a private value in a title is masked", async () => {
  const secret = "s3cr3t-value-0123456789", { model, src, dir } = boot({ env: { JIRA_BASE_URL: "https://me:pass@jira.example.com/base/?x=1", SOME_API_TOKEN: "s3cr3t-value-0123456789" } });
  const file = join(src!.mirror, "PROJ-3.md");
  writeFileSync(file, readFileSync(file, "utf8").replace("Repeat an event", `Repeat ${secret}`));
  renameSync(join(src!.mirror, "PROJ-23.md"), join(dir, "gone.md"));
  const m = await model();
  expect(m.jiraBase).toBe("https://jira.example.com/base");
  expect(m.tickets.find((t) => t.key === "PROJ-3")!.title).not.toContain(secret);
  expect(JSON.stringify(m)).not.toContain(secret);
  expect(m.tickets.find((t) => t.key === "PROJ-5")!.openSubtasks).toBe(0);
});

async function orderOf(rows: [title: string, keys: string[]][], o: Opts = {}) {
  const b = boot({ ...o, env: { USER_SLUG: "tester", ...o.env } });
  const overlay = { buckets: rows.map(([title, keys], n) => ({ id: `r${n}`, title, waves: [keys] })), kind: "pivot", opened: "2026-01-15", title: "What hurts most, in this order" };
  const sorted = (v: unknown): unknown => (Array.isArray(v) ? v.map(sorted) : v && typeof v === "object" ? Object.fromEntries(Object.entries(v).sort(([a], [z]) => (a < z ? -1 : 1)).map(([k, x]) => [k, sorted(x)])) : v);
  const cand = { overlay, plan: { buckets: [] } };
  const confirm = createHash("sha256").update("0\n" + JSON.stringify(sorted(cand))).digest("hex").slice(0, 12);
  const dir = join(b.dir, "handover", "tester", "himmel", "specs", "priority");
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "fill-order.jsonl"), JSON.stringify({ rev: 1, prev: "", confirm, at: "2026-01-15T00:00:00Z", by: "t", decision: 1, words: "w", yes: "y", ...cand }) + "\n");
  let order = (await b.model()).order;
  for (let i = 0; i < 300 && !order; i++) { await Bun.sleep(50); order = (await b.model()).order; }
  return order!;
}

test("13824: the time of the last change stays while the answer is the same", async () => {
  const { model, clock } = boot();
  type Changed = StatusModel & { changedAt: string };
  const one = await model() as Changed;
  clock.ahead += 61_000;
  const two = await model() as Changed;
  expect(two.generatedAt).not.toBe(one.generatedAt);
  expect([one.changedAt, two.changedAt]).toEqual([one.generatedAt, one.generatedAt]);
  const named = await model(`?version=${one.version!.name}`) as Changed;
  expect([named.version!.name, named.changedAt]).toEqual([one.version!.name, one.generatedAt]);
});

test("13085: a row with no ticket stays in its place with its title, its state not known", async () => {
  expect((await orderOf([["Counting is wrong", ["PROJ-2"]], ["Filed nowhere yet", []], ["Loading is slow", ["PROJ-11"]]])).rows.map((r) => [r.title, r.state])).toEqual([["Counting is wrong", "in review"], ["Filed nowhere yet", "not known"], ["Loading is slow", "being built"]]);
});

test("13085: the order of work is the record's overlay, in its order, each row with the state of its tickets", async () => {
  expect(await orderOf([["Counting is wrong", ["PROJ-2", "PROJ-4"]], ["Loading is slow", ["PROJ-11"]], ["The calendar opens late", ["PROJ-1"]], ["Reports wait", ["PROJ-6", "PROJ-8"]]])).toEqual({ title: "What hurts most, in this order", rows: [
    { title: "Counting is wrong", state: "in review", keys: ["PROJ-2", "PROJ-4"] }, { title: "Loading is slow", state: "being built", keys: ["PROJ-11"] },
    { title: "The calendar opens late", state: "merged", keys: ["PROJ-1"] }, { title: "Reports wait", state: "waits", wait: "PROJ-21 to be on main", keys: ["PROJ-6", "PROJ-8"] },
  ] });
});

test("14220: a row says 'not known' when the page knows no reason for it to wait", async () => {
  const quiet: [string, string[], string][] = [["No sign of anything", ["PROJ-7"], "no sign of work on it"], ["Not in the Jira copy", ["PROJ-999"], "its ticket was not found in the Jira copy"],
    ["A design is being written", ["PROJ-9"], "a session is on it, but nothing is being built yet"], ["One blocked, one without a sign", ["PROJ-6", "PROJ-21"], "no sign of work on it"]];
  expect((await orderOf(quiet.map(([title, keys]) => [title, keys]))).rows).toStrictEqual(quiet.map(([title, keys, why]) => ({ title, keys, state: "not known", why })));
});

test("14220: a blocked row is 'not known' when the sessions or the database cannot be read", async () => {
  for (const [missing, source] of [[{ env: { T3CODE_HOME: join(tmpdir(), "no-such-t3") } }, "the live sessions"], [{ db: { absent: true } }, "the state database and GitHub"]] as const) {
    expect((await orderOf([["Reports wait", ["PROJ-6"]]], missing)).rows).toEqual([{ title: "Reports wait", keys: ["PROJ-6"], state: "not known", why: `no sign of work on it, and ${source} cannot be seen here` }]);
  }
});

test("14220: a row with one ticket on main and a silent one says part on main, and counts them", async () => {
  expect((await orderOf([["Counting is wrong", ["PROJ-1", "PROJ-7"]]])).rows).toStrictEqual([{ title: "Counting is wrong", keys: ["PROJ-1", "PROJ-7"], state: "part on main", onMain: "1 of 2 on main" }]);
});

test("GET /ui-names.json serves the shared glossary from scripts/lib/ui-names.json", async () => {
  const { port } = boot();
  const res = await fetch(`http://127.0.0.1:${port}/ui-names.json`);
  expect(res.status).toBe(200);
  expect(res.headers.get("content-type")).toContain("application/json");
  const canonical = JSON.parse(readFileSync(join(import.meta.dir, "../../lib/ui-names.json"), "utf8"));
  expect(await res.json()).toEqual(canonical);
});

async function waitMainCi(b: ReturnType<typeof boot>, ready = (m: StatusModel) => m.mainCi !== null) {
  let raw = await (await b.ask()).text();
  let m = JSON.parse(raw) as StatusModel;
  for (let i = 0; i < 80 && !ready(m); i++) {
    await Bun.sleep(25);
    raw = await (await b.ask()).text();
    m = JSON.parse(raw) as StatusModel;
  }
  return { raw, m };
}

test("GET /api/status reads active ci.yml runs on main and reconciles red-main without leaking SHAs or paths", async () => {
  const b = boot();
  const cpDir = join(b.db.home, ".himmel/state/cp");
  const cadence = join(b.db.home, ".himmel/state/ci-cadence.cache");
  mkdirSync(cpDir, { recursive: true });
  writeFileSync(cadence, "1768478400\nmain-full.yml\tcompleted\tsuccess\t1768478000\t9001\n");
  seedGithub(b.dir, [ghPr(12, "proj-2-review", "feat: [PROJ-2] count")], [
    { databaseId: 9050, status: "in_progress", conclusion: "", createdAt: "2026-01-15T11:55:00.000Z", headSha: HEAD, event: "workflow_dispatch" },
    { databaseId: 8810, status: "completed", conclusion: "failure", createdAt: "2026-01-15T11:00:00.000Z", headSha: HEAD, event: "workflow_dispatch" },
  ]);
  writeFileSync(join(cpDir, "red-main.json"), JSON.stringify({
    v: 1, seq: 2, repo: "o/n",
    episodes: [
      { id: "e1", first: HEAD, runs: [{ id: 8800, attempt: 1, wf: "ci.yml" }], checks: ["old"], state: "past" },
      { id: "e2", first: HEAD, runs: [{ id: 8810, attempt: 1, wf: "ci.yml" }], checks: [`fail at ${b.dir}/secret.sh`, "scripts/calendar/test-month.sh", `${b.dir}/test-week.sh`, "suites (week, ubuntu)"], state: "open" },
    ],
  }));
  const { raw, m } = await waitMainCi(b);
  expect(m.mainCi?.running).toEqual([{ id: 9050, workflow: "ci.yml", status: "in_progress", at: "2026-01-15T11:55:00.000Z" }]);
  expect(m.mainCi?.red).toEqual([{ id: "e2", runId: 8810, workflow: "ci.yml", commit: HEAD.slice(0, 9), checks: ["fail at (file)", "test-month.sh", "test-week.sh", "suites (week, ubuntu)"] }]);
  expect(raw).not.toContain(HEAD);
  expect(raw).not.toContain(b.dir);

  seedGithub(b.dir, [ghPr(12, "proj-2-review", "feat: [PROJ-2] count")], [
    { databaseId: 9060, status: "completed", conclusion: "success", createdAt: "2026-01-15T12:05:00.000Z", headSha: HEAD, event: "workflow_dispatch" },
    { databaseId: 8810, status: "completed", conclusion: "failure", createdAt: "2026-01-15T11:00:00.000Z", headSha: HEAD, event: "workflow_dispatch" },
  ]);
  b.clock.ahead = 6 * 60_000;
  const { m: repaired } = await waitMainCi(b);
  expect(repaired.mainCi?.running).toEqual([]);
  expect(repaired.mainCi?.red).toEqual([]);

  writeFileSync(join(cpDir, "red-main.json"), "{ bad json");
  const corrupt = await b.model();
  expect(corrupt.mainCi).toBeNull();
});

test("readMainCi reconciles open episodes against green runs and falls back from empty episode files to station checks or failed runs", () => {
  const dir = scratch();
  const cpDir = join(dir, "cp");
  const stDir = join(dir, "station-checks");
  mkdirSync(cpDir, { recursive: true });
  mkdirSync(stDir, { recursive: true });
  const env = { HOME: dir, CP_STATE_DIR: cpDir, STATION_CHECK_STATE_DIR: stDir };
  const plain = (s: unknown) => String(s);

  writeFileSync(join(cpDir, "red-main.json"), JSON.stringify({
    v: 1, seq: 1, repo: "o/n",
    episodes: [{ id: "e1", first: HEAD, runs: [{ id: 8810, wf: "ci.yml" }], checks: ["unit"], state: "open" }],
  }));
  const clearedByGreenRun = readMainCi(env, "o/n", plain, [
    { id: 8850, workflow: "ci.yml", status: "completed", conclusion: "success", at: "2026-01-15T12:00:00Z", headSha: HEAD, event: "workflow_dispatch" },
  ]);
  expect(clearedByGreenRun?.red).toEqual([]);

  writeFileSync(join(stDir, "red-main.tsv"), "main\tred\t1\t2\t1768478000\t0\t1\tMain is red: CI run 8810 failed.\n");
  const clearedByStation = readMainCi(env, "o/n", plain, null);
  expect(clearedByStation?.red).toEqual([]);

  writeFileSync(join(cpDir, "red-main.json"), JSON.stringify({ v: 1, seq: 1, repo: "o/n", episodes: [] }));
  writeFileSync(join(stDir, "red-main.tsv"), "main\tred\t1\t1\t1768478000\t0\t1\tMain is red: CI run 8990 failed at commit deadbeef1.\n");
  const fromStation = readMainCi(env, "o/n", plain, []);
  expect(fromStation?.red).toEqual([{ id: "main", runId: 8990, workflow: "ci.yml", commit: "deadbeef1", checks: ["Main is red: CI run 8990 failed at commit deadbeef1."] }]);

  rmSync(join(stDir, "red-main.tsv"));
  const fromLatestFail = readMainCi(env, "o/n", plain, [
    { id: 9100, workflow: "ci.yml", status: "completed", conclusion: "failure", at: "2026-01-15T12:10:00Z", headSha: HEAD, event: "workflow_dispatch" },
  ]);
  expect(fromLatestFail?.red).toEqual([{ id: "run-9100", runId: 9100, workflow: "ci.yml", commit: HEAD.slice(0, 9), checks: ["failure"] }]);

  writeFileSync(join(cpDir, "red-main.json"), JSON.stringify({
    v: 1, seq: 3, repo: "o/n",
    episodes: [
      { id: "e-tree", first: HEAD, runs: [{ id: 8811, wf: "main-tree-checks.yml" }], checks: ["main-tree"], state: "open" },
      { id: "e-guard", first: HEAD, runs: [{ id: 8812, wf: "ci.yml" }], guard: 8813, checks: ["guard-corpus-full"], state: "open" },
      { id: "e-ci", first: HEAD, runs: [{ id: 8810, wf: "ci.yml" }], checks: ["unit"], state: "open" },
    ],
  }));
  const afterCiGreen = readMainCi(env, "o/n", plain, [
    { id: 8850, workflow: "ci.yml", status: "completed", conclusion: "success", at: "2026-01-15T12:20:00Z", headSha: HEAD, event: "workflow_dispatch" },
  ]);
  expect(afterCiGreen?.red.map((r) => r.id)).toEqual(["e-tree", "e-guard"]);

  writeFileSync(join(cpDir, "red-main.json"), JSON.stringify({
    v: 1, seq: 4, repo: "o/n",
    episodes: [{ id: "e-rerun", first: HEAD, runs: [{ id: 8810, wf: "ci.yml" }], checks: ["unit"], state: "open" }],
  }));
  writeFileSync(join(stDir, "red-main.tsv"), "main\tred\t1\t1\t1768478000\t0\t1\tMain is red: CI run 8810 failed at commit deadbeef1.\n");
  const afterSameIdRerun = readMainCi(env, "o/n", plain, [
    { id: 8810, workflow: "ci.yml", status: "completed", conclusion: "success", at: "2026-01-15T12:25:00Z", headSha: HEAD, event: "workflow_dispatch" },
  ]);
  expect(afterSameIdRerun?.red).toEqual([]);
});

test("readMainCi keeps a newer live ci.yml failure when an older mixed episode is still open", () => {
  const dir = scratch();
  const cpDir = join(dir, "cp");
  const stDir = join(dir, "station-checks");
  mkdirSync(cpDir, { recursive: true });
  mkdirSync(stDir, { recursive: true });
  const env = { HOME: dir, CP_STATE_DIR: cpDir, STATION_CHECK_STATE_DIR: stDir };
  const plain = (s: unknown) => String(s);

  writeFileSync(join(cpDir, "red-main.json"), JSON.stringify({
    v: 1, seq: 5, repo: "o/n",
    episodes: [{
      id: "e-mixed",
      first: HEAD,
      runs: [{ id: 8810, wf: "ci.yml" }, { id: 8950, wf: "main-tree-checks.yml" }],
      checks: ["unit", "main-tree"],
      state: "open",
    }],
  }));

  const withNewCiFail = readMainCi(env, "o/n", plain, [
    { id: 8900, workflow: "ci.yml", status: "completed", conclusion: "failure", at: "2026-01-15T12:40:00Z", headSha: "b".repeat(40), event: "push" },
    { id: 8850, workflow: "ci.yml", status: "completed", conclusion: "success", at: "2026-01-15T12:20:00Z", headSha: HEAD, event: "push" },
    { id: 8810, workflow: "ci.yml", status: "completed", conclusion: "failure", at: "2026-01-15T12:00:00Z", headSha: HEAD, event: "push" },
  ]);
  expect(withNewCiFail?.red).toEqual([
    { id: "e-mixed", runId: 8950, workflow: "main-tree-checks.yml", commit: HEAD.slice(0, 9), checks: ["unit", "main-tree"] },
    { id: "run-8900", runId: 8900, workflow: "ci.yml", commit: "bbbbbbbbb", checks: ["failure"] },
  ]);

  const sameCiFailInMixed = readMainCi(env, "o/n", plain, [
    { id: 8810, workflow: "ci.yml", status: "completed", conclusion: "failure", at: "2026-01-15T12:00:00Z", headSha: HEAD, event: "push" },
  ]);
  expect(sameCiFailInMixed?.red).toEqual([
    { id: "e-mixed", runId: 8950, workflow: "main-tree-checks.yml", commit: HEAD.slice(0, 9), checks: ["unit", "main-tree"] },
    { id: "run-8810", runId: 8810, workflow: "ci.yml", commit: HEAD.slice(0, 9), checks: ["failure"] },
  ]);

  writeFileSync(join(stDir, "red-main.tsv"), "main\tred\t1\t1\t1768479000\t0\t1\tMain is red: CI run 8900 failed at commit bbbbbbbbb.\n");
  const withStationAndLive = readMainCi(env, "o/n", plain, [
    { id: 8900, workflow: "ci.yml", status: "completed", conclusion: "failure", at: "2026-01-15T12:40:00Z", headSha: "b".repeat(40), event: "push" },
    { id: 8850, workflow: "ci.yml", status: "completed", conclusion: "success", at: "2026-01-15T12:20:00Z", headSha: HEAD, event: "push" },
  ]);
  expect(withStationAndLive?.red.map((r) => [r.id, r.runId])).toEqual([["e-mixed", 8950], ["main", 8900]]);

  rmSync(join(stDir, "red-main.tsv"));
  writeFileSync(join(cpDir, "red-main.json"), JSON.stringify({
    v: 1, seq: 6, repo: "o/n",
    episodes: [{
      id: "e-ci",
      first: HEAD,
      runs: [{ id: 8810, wf: "ci.yml" }],
      checks: ["unit"],
      state: "open",
    }],
  }));
  const sameCiFailInPlain = readMainCi(env, "o/n", plain, [
    { id: 8810, workflow: "ci.yml", status: "completed", conclusion: "failure", at: "2026-01-15T12:00:00Z", headSha: HEAD, event: "push" },
  ]);
  expect(sameCiFailInPlain?.red).toEqual([
    { id: "e-ci", runId: 8810, workflow: "ci.yml", commit: HEAD.slice(0, 9), checks: ["unit"] },
  ]);
});

test("failed PR lookup on a cold load still preserves live main CI runs and station-check failures", async () => {
  const b = boot();
  const stDir = join(b.db.home, ".himmel/state/station-checks");
  mkdirSync(stDir, { recursive: true });
  writeFileSync(join(stDir, "red-main.tsv"), "main\tred\t1\t1\t1768478000\t0\t1\tMain is red: CI run 8991 failed at commit deadbeef1.\n");
  const runRows = join(b.dir, "gh-runs-only.json");
  writeFileSync(runRows, JSON.stringify([
    { databaseId: 9055, status: "in_progress", conclusion: "", createdAt: "2026-01-15T11:55:00.000Z", headSha: HEAD, event: "workflow_dispatch" },
  ]));
  writeFileSync(b.db.env.GH_CMD, `#!/bin/sh\nif [ "$1" = "run" ]; then cat '${runRows}'; exit 0; fi\necho 'HTTP 502: bad gateway' >&2\nexit 1\n`, { mode: 0o755 });
  const { m } = await waitMainCi(b, (x) => x.mainCi !== null && x.sources.github.state !== "reading");
  expect(m.sources.github.state).toBe("error");
  expect(m.openPullRequests).toBeNull();
  expect(m.mainCi?.running).toEqual([{ id: 9055, workflow: "ci.yml", status: "in_progress", at: "2026-01-15T11:55:00.000Z" }]);
  expect(m.mainCi?.red).toEqual([{ id: "main", runId: 8991, workflow: "ci.yml", commit: "deadbeef1", checks: ["Main is red: CI run 8991 failed at commit deadbeef1."] }]);
});

test("failed main-CI refresh clears stale running and failed runs instead of keeping them fresh forever", async () => {
  const b = boot();
  const prRows = join(b.dir, "gh-prs-refresh.json");
  const runRows = join(b.dir, "gh-runs-refresh.json");
  writeFileSync(prRows, JSON.stringify([ghPr(12, "proj-2-review", "feat: [PROJ-2] count")]));
  writeFileSync(runRows, JSON.stringify([
    { databaseId: 9200, status: "in_progress", conclusion: "", createdAt: "2026-01-15T11:55:00.000Z", headSha: HEAD, event: "workflow_dispatch" },
    { databaseId: 9190, status: "completed", conclusion: "failure", createdAt: "2026-01-15T11:00:00.000Z", headSha: HEAD, event: "push" },
  ]));
  writeFileSync(b.db.env.GH_CMD, `#!/bin/sh\nif [ "$1" = "run" ]; then cat '${runRows}'; else cat '${prRows}'; fi\n`, { mode: 0o755 });

  const { m: initial } = await waitMainCi(b, (x) => x.mainCi !== null && x.sources.github.state !== "reading");
  expect(initial.sources.github.state).toBe("ok");
  expect(initial.mainCi?.running).toEqual([{ id: 9200, workflow: "ci.yml", status: "in_progress", at: "2026-01-15T11:55:00.000Z" }]);
  expect(initial.mainCi?.red).toEqual([{ id: "run-9190", runId: 9190, workflow: "ci.yml", commit: HEAD.slice(0, 9), checks: ["failure"] }]);

  const failed = join(b.dir, "run-lookup-failed");
  writeFileSync(b.db.env.GH_CMD, `#!/bin/sh\nif [ "$1" = "run" ]; then touch '${failed}'; echo 'HTTP 502: bad gateway' >&2; exit 1; fi\ncat '${prRows}'\n`, { mode: 0o755 });
  b.clock.ahead = 2 * 60_000;
  const { m: failedRefresh } = await waitMainCi(b, (x) => x.mainCi === null);
  expect(existsSync(failed)).toBe(true);
  expect(failedRefresh.sources.github.state).toBe("ok");
  expect(failedRefresh.openPullRequests?.map((p) => p.number)).toEqual([12]);
  expect(failedRefresh.mainCi).toBeNull();

  writeFileSync(runRows, JSON.stringify([
    { databaseId: 9210, status: "completed", conclusion: "success", createdAt: "2026-01-15T12:15:00.000Z", headSha: HEAD, event: "push" },
  ]));
  writeFileSync(b.db.env.GH_CMD, `#!/bin/sh\nif [ "$1" = "run" ]; then cat '${runRows}'; else cat '${prRows}'; fi\n`, { mode: 0o755 });
  b.clock.ahead += 6 * 60_000;
  const { m: recovered } = await waitMainCi(b);
  expect(recovered.mainCi?.running).toEqual([]);
  expect(recovered.mainCi?.red).toEqual([]);
});

test("pull row hold_reason is redacted and path-filtered in the /api/status answer", async () => {
  const secret = "s3cr3t-hold-0123456789";
  const b = boot({ env: { SOME_API_TOKEN: secret } });
  seedGithub(b.dir, [ghPr(12, "proj-2-review", "feat: [PROJ-2] count", { headRefOid: HEAD })]);
  addEvents(b.dir, () => [[
    "row.open", "pull-12",
    { id: "pull-12", type: "pull", data: { repo: "o/n", number: 12, ticket: "PROJ-2", head: HEAD, step: "On hold", since: "2026-01-15T11:00:00Z", waits_for: "chief", hold_reason: `See ${b.dir}/notes/plan.md and ~/priv.txt for ${secret}`, checks: "passed", conflict: "no", queued: "no", merged_at: "" } },
  ]]);
  const text = await (await b.ask()).text(), m = JSON.parse(text) as StatusModel;
  expect(text).not.toContain(secret);
  expect(text).not.toContain(b.dir);
  expect(text).not.toContain("~/priv.txt");
  const prRow = m.way!.groups.flatMap((g) => g.rows).find((r) => r.number === 12);
  expect(prRow?.note).toStartWith("See (file) and (file) for ");
});

test("slow main-CI run polling does not delay publishing GitHub pull requests", async () => {
  const b = boot();
  const gate = join(b.dir, "release-runs");
  const prRows = join(b.dir, "gh-prs-fast.json");
  const runRows = join(b.dir, "gh-runs-slow.json");
  writeFileSync(prRows, JSON.stringify([ghPr(12, "proj-2-review", "feat: [PROJ-2] count")]));
  writeFileSync(runRows, JSON.stringify([
    { databaseId: 9301, status: "in_progress", conclusion: "", createdAt: "2026-01-15T11:55:00.000Z", headSha: HEAD, event: "workflow_dispatch" },
  ]));
  writeFileSync(
    b.db.env.GH_CMD,
    `#!/bin/sh\nif [ "$1" = "run" ]; then\n  while [ ! -e '${gate}' ]; do [ -d '${b.dir}' ] || exit 1; sleep 0.05; done\n  cat '${runRows}'\nelse\n  cat '${prRows}'\nfi\n`,
    { mode: 0o755 },
  );
  const { m: published } = await waitMainCi(b, (x) => x.sources.github.state === "ok");
  expect(published.sources.github.state).toBe("ok");
  expect(published.openPullRequests?.map((p) => p.number)).toEqual([12]);
  expect(typeof published.sources.github.at).toBe("string");
  expect(published.mainCi).toBeNull();

  const ghAt = published.sources.github.at;
  writeFileSync(gate, "");
  const { m: withMainCi } = await waitMainCi(b);
  expect(withMainCi.mainCi).not.toBeNull();
  expect(withMainCi.mainCi?.running).toEqual([{ id: 9301, workflow: "ci.yml", status: "in_progress", at: "2026-01-15T11:55:00.000Z" }]);
  expect(withMainCi.sources.github.at).toBe(ghAt);
});
