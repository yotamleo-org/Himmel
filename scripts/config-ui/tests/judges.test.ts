// Promise: the Judges page shows each pull request's newest paper in plain words with its open points, and only a paper the database holds can be read.
import { test, expect, afterEach, spyOn } from "bun:test";
import { Database } from "bun:sqlite";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync, readFileSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { judgesT3Stamp } from "../judges";
import { renderJudges, ticketOf } from "../public/judges.js";
import { startServer } from "../server";
import { judgesDbFile } from "../../state/verdicts.mjs";

const TOKEN = "a".repeat(64);
const dirs: string[] = [];
const stops: (() => void)[] = [];
const restores: (() => void)[] = [];
afterEach(() => { while (restores.length) restores.pop()!(); while (stops.length) stops.pop()!(); while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true }); });

const paper = (o: Record<string, unknown> = {}) => ({ id: "/made-up/u/demo/verdicts/q1/judge.md", repo: "demo", pr: 7, branch: "feat/acme-7-made-up", verdict: "NO-GO", cause: "defect", model: "made-up-model", writtenAt: "2026-01-02T03:04:05Z",
  points: [{ kind: "why", text: "the list <is> empty", state: "open" }, { kind: "leftover", text: "ACME-12 the second list", state: "filed" }], ...o });
const view = (o: Record<string, unknown> = {}) => ({ err: false, open: new Set<string>(), texts: new Map<string, string>(), shown: { no: 5, yes: 5 }, ...o });

test("cards split into NO and YES columns newest first, link to Status and Jira, and escape markup", () => {
  const papers = [
    paper({ id: "no-old", pr: 10, branch: "feat/acme-10-old", verdict: "NO-GO", writtenAt: "2026-01-01T03:00:00Z" }),
    paper({ id: "no-new", pr: 11, branch: "fix/acme-11-new", verdict: "NO-GO", writtenAt: "2026-01-03T03:00:00Z" }),
    paper({ id: "yes-old", pr: 8, branch: "feat/acme-8-yes", verdict: "GO", cause: null, points: [], writtenAt: "2026-01-01T01:00:00Z" }),
    paper({ id: "yes-new", pr: 9, branch: "feat/acme-9-yes", verdict: "GO", cause: null, points: [], writtenAt: "2026-01-04T01:00:00Z" }),
  ];
  const html = renderJudges({ state: "ok", papers, jiraBase: "https://jira.example.test" }, view());
  expect(html).toContain('data-col="no"');
  expect(html).toContain('data-col="yes"');
  expect(html.indexOf('data-col="no"')).toBeLessThan(html.indexOf('data-col="yes"'));
  expect(html.indexOf("demo #11")).toBeLessThan(html.indexOf("demo #10"));
  expect(html.indexOf("demo #9")).toBeLessThan(html.indexOf("demo #8"));
  expect(html).toContain("The judge said no: something in the change has to be fixed.");
  expect(html).toContain("The judge said yes.");
  expect(html).toContain("<strong>Why:</strong> the list &lt;is&gt; empty");
  expect(html).toContain("ticket filed");
  expect(html).toContain("The paper lists no open point.");
  expect(html).toContain('href="#/status?t=ACME-11"');
  expect(html).toContain('href="https://jira.example.test/browse/ACME-11"');
  expect(html).toContain('href="#/status?t=ACME-9"');
  expect(html).toContain('href="https://jira.example.test/browse/ACME-9"');
  expect(html).not.toContain("<table");
  expect(html).not.toMatch(/\bstyle=/);
  expect(renderJudges({ state: "ok", papers: [paper({ points: [] })], jiraBase: null }, view())).toContain("The reason is in the whole paper.");
  expect(renderJudges({ state: "ok", papers: [paper()], jiraBase: null }, view())).not.toContain("/browse/");
});

test("each column shows only the latest answers with a more button for the rest", () => {
  const many = Array.from({ length: 7 }, (_, i) => paper({ id: `no-${i}`, pr: 100 + i, branch: `fix/acme-${100 + i}`, verdict: "NO-GO", writtenAt: `2026-01-0${i + 1}T10:00:00Z` }));
  const html = renderJudges({ state: "ok", papers: many }, view());
  expect(html).toContain("demo #106");
  expect(html).toContain("demo #102");
  expect(html).not.toContain("demo #101");
  expect(html).not.toContain("demo #100");
  expect(html).toContain('data-jp-more="no"');
  expect(html).toContain("2 more");
  const expanded = renderJudges({ state: "ok", papers: many }, view({ shown: { no: 15, yes: 5 } }));
  expect(expanded).toContain("demo #100");
  expect(expanded).not.toContain('data-jp-more="no"');
});

test("the page says why it has nothing to show", () => {
  expect(renderJudges({ state: "absent" }, view())).toContain("No judge has handed in an answer on this computer yet.");
  expect(renderJudges({ state: "ok", papers: [] }, view())).toContain("No paper is in the database yet.");
  expect(renderJudges(null, view({ err: true }))).toContain("could not be read");
});

const numbers = { go: 30, nogo: 10, weeks: [{ from: "2026-01-12", go: 3, nogo: 1 }, { from: "2026-01-05", go: 7, nogo: 2 }], reasons: [{ cause: "defect", nogo: 6, flipped: 1 }, { cause: null, nogo: 4, flipped: 0 }], models: [{ model: "made-up-model", go: 30, nogo: 10 }, { model: null, go: 0, nogo: 0 }] };
const faults = { note: "made-up reading, 2 January 2026", rows: [{ kind: "A <made-up> fault", share: "40 %", catch: "the reader" }] };

test("the numbers render as visible SVG drawings without tables or inline styles", () => {
  const html = renderJudges({ state: "ok", papers: [], numbers, faults }, view());
  expect(html).not.toContain("<table");
  expect(html).not.toContain("data-numbers");
  expect(html).not.toMatch(/\bstyle=/);
  expect(html).toContain('<svg class="jn-split"');
  expect(html).toContain('<svg class="jn-weeks"');
  expect(html).toContain('<svg class="jn-hbar"');
  expect(html.indexOf("5 Jan")).toBeLessThan(html.indexOf("12 Jan"));
  expect(html).toContain("Fix in the change");
  expect(html).toContain("No reason recorded");
  expect(html).toContain("not recorded");
  expect(html).toContain("made-up reading, 2 January 2026");
  expect(html).toContain("A &lt;made-up&gt; fault");
  expect(renderJudges({ state: "ok", papers: [], numbers, faults: null }, view())).not.toContain("Kinds of faults");
  expect(renderJudges({ state: "ok", papers: [], numbers: null }, view())).toContain("The numbers could not be read just now.");
});

const TK = "HIMMEL-";
test("an answer read from a judge session shows no paper, no points, and links its ticket to Status and Jira", () => {
  const row = { id: "t3:thread:made-up#1", repo: "himmel", pr: null, branch: TK + "77", verdict: "NO-GO", cause: null, model: "made-up-model", writtenAt: "2026-01-02T03:04:05Z", points: [] };
  const html = renderJudges({ state: "ok", papers: [row], numbers: null, faults: null, jiraBase: "https://jira.example.test" }, view());
  expect(html).toContain(TK + "77");
  expect(html).toContain(`href="#/status?t=${TK}77"`);
  expect(html).toContain(`href="https://jira.example.test/browse/${TK}77"`);
  expect(html).toContain("the text is not copied here");
  expect(html).not.toContain("Read the whole paper");
  expect(html).not.toContain("#null");
});

test("GET /api/judges needs the token, serves jiraBase and ETag with 304, and serves one paper's text", async () => {
  const dir = mkdtempSync(join(tmpdir(), "judges-"));
  dirs.push(dir);
  const cli = join(dir, "reader.mjs");
  const calls = join(dir, "calls");
  writeFileSync(cli, [
    'import { appendFileSync } from "node:fs";',
    "const [op, id] = process.argv.slice(2);",
    'appendFileSync(' + JSON.stringify(calls) + ', op + " " + (op === "threads" ? id : "") + "\\n");',
    'if (op === "threads") console.log("{\\"written\\":0}");',
    'else if (op === "list") console.log(' + JSON.stringify(JSON.stringify([paper()])) + ");",
    'else if (op === "numbers") console.log(' + JSON.stringify(JSON.stringify(numbers)) + ");",
    'else if (op === "text" && id === "known") process.stdout.write("the whole paper");',
    "else process.exitCode = 1;",
  ].join("\n"));
  chmodSync(cli, 0o644);
  mkdirSync(join(dir, ".himmel", "state", "config-ui"), { recursive: true });
  writeFileSync(join(dir, ".himmel", "state", "config-ui", "judge-faults.json"), JSON.stringify(faults));
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN,
    env: { PATH: process.env.PATH, HOME: dir, HANDOVER_DIR: dir, JIRA_BASE_URL: "https://jira.example.test", CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_JUDGES_CLI: cli } });
  stops.push(() => s.stop());
  const get = (path: string, headers: Record<string, string> = { "X-Himmel-Token": TOKEN }) => fetch("http://127.0.0.1:" + s.port + path, { headers });
  expect((await get("/api/judges", {})).status).toBe(401);
  const first = await get("/api/judges");
  expect(first.status).toBe(200);
  const etag = first.headers.get("etag");
  expect(etag).toBeTruthy();
  const list = await first.json();
  expect(list.state).toBe("ok");
  expect(list.jiraBase).toBe("https://jira.example.test");
  const ran = readFileSync(calls, "utf8").split("\n").filter(Boolean);
  expect(ran[0]).toBe("threads " + join(dir, ".t3", "userdata", "statev2.sqlite"));
  expect(ran).toContain("list ");
  expect(ran.length).toBe(3);
  expect(list.papers[0].pr).toBe(7);
  expect(list.numbers).toEqual(numbers);
  expect(list.faults).toEqual(faults);
  const second = await get("/api/judges", { "X-Himmel-Token": TOKEN, "If-None-Match": etag! });
  expect(second.status).toBe(304);
  expect(await second.text()).toBe("");
  expect(readFileSync(calls, "utf8").split("\n").filter(Boolean).length).toBe(3);
  expect(await (await get("/api/judges/paper?id=known")).json()).toEqual({ text: "the whole paper" });
  expect((await get("/api/judges/paper?id=unknown")).status).toBe(404);
  expect((await get("/judges.js")).status).toBe(200);
});

test("repeated unchanged /api/judges polls do not re-run the CLI until a source file changes, and errors are not cached", async () => {
  const dir = mkdtempSync(join(tmpdir(), "judges-cache-"));
  dirs.push(dir);
  const dbDir = join(dir, ".himmel", "state", "db");
  const cfgDir = join(dir, ".himmel", "state", "config-ui");
  mkdirSync(dbDir, { recursive: true });
  mkdirSync(cfgDir, { recursive: true });
  const dbFile = judgesDbFile({ HOME: dir });
  const walFile = `${dbFile}-wal`;
  const faultsFile = join(cfgDir, "judge-faults.json");
  const modeFile = join(dir, "mode.json");
  const calls = join(dir, "calls");
  const cli = join(dir, "reader.mjs");
  writeFileSync(dbFile, "v1");
  writeFileSync(faultsFile, JSON.stringify(faults));
  writeFileSync(modeFile, JSON.stringify({ fail: false, papers: [paper({ pr: 7 })] }));
  writeFileSync(cli, [
    'import { appendFileSync, readFileSync } from "node:fs";',
    "const [op] = process.argv.slice(2);",
    'appendFileSync(' + JSON.stringify(calls) + ', op + "\\n");',
    'const cfg = JSON.parse(readFileSync(' + JSON.stringify(modeFile) + ', "utf8"));',
    'if (cfg.fail && op === "list") { process.exitCode = 1; }',
    'else if (op === "list") console.log(JSON.stringify(cfg.papers));',
    'else if (op === "numbers") console.log(' + JSON.stringify(JSON.stringify(numbers)) + ");",
  ].join("\n"));
  chmodSync(cli, 0o644);
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN,
    env: { PATH: process.env.PATH, HOME: dir, HANDOVER_DIR: dir, JIRA_BASE_URL: "https://jira.example.test", CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_JUDGES_CLI: cli } });
  stops.push(() => s.stop());
  const get = (headers: Record<string, string> = { "X-Himmel-Token": TOKEN }) => fetch("http://127.0.0.1:" + s.port + "/api/judges", { headers });
  const count = () => readFileSync(calls, "utf8").split("\n").filter(Boolean).length;

  const r1 = await get();
  expect(r1.status).toBe(200);
  const etag1 = r1.headers.get("etag")!;
  expect(count()).toBe(3);

  const r2 = await get({ "X-Himmel-Token": TOKEN, "If-None-Match": etag1 });
  expect(r2.status).toBe(304);
  const r3 = await get({ "X-Himmel-Token": TOKEN, "If-None-Match": etag1 });
  expect(r3.status).toBe(304);
  const r4 = await get();
  expect(r4.status).toBe(200);
  expect(count()).toBe(3);

  writeFileSync(modeFile, JSON.stringify({ fail: false, papers: [paper({ pr: 8 })] }));
  writeFileSync(walFile, "wal-change-1");
  const r5 = await get({ "X-Himmel-Token": TOKEN, "If-None-Match": etag1 });
  expect(r5.status).toBe(200);
  const etag2 = r5.headers.get("etag")!;
  expect(etag2).not.toBe(etag1);
  expect((await r5.json()).papers[0].pr).toBe(8);
  expect(count()).toBe(6);

  writeFileSync(faultsFile, JSON.stringify({ ...faults, note: "updated faults note" }));
  const r6 = await get({ "X-Himmel-Token": TOKEN, "If-None-Match": etag2 });
  expect(r6.status).toBe(200);
  expect((await r6.json()).faults.note).toBe("updated faults note");
  expect(count()).toBe(9);

  writeFileSync(modeFile, JSON.stringify({ fail: true, papers: [] }));
  writeFileSync(walFile, "wal-change-2-error");
  const r7 = await get();
  expect(r7.status).toBe(200);
  expect((await r7.json()).state).toBe("error");
  const afterErr = count();
  expect(afterErr).toBe(12);

  writeFileSync(modeFile, JSON.stringify({ fail: false, papers: [paper({ pr: 9 })] }));
  const r8 = await get();
  expect(r8.status).toBe(200);
  const body8 = await r8.json();
  expect(body8.state).toBe("ok");
  expect(body8.papers[0].pr).toBe(9);
  expect(count()).toBe(15);
});

test("/api/judges does not cache stale output when a tracked file changes mid-CLI-run", async () => {
  const dir = mkdtempSync(join(tmpdir(), "judges-race-"));
  dirs.push(dir);
  const dbDir = join(dir, ".himmel", "state", "db");
  mkdirSync(dbDir, { recursive: true });
  const dbFile = judgesDbFile({ HOME: dir });
  const walFile = `${dbFile}-wal`;
  const modeFile = join(dir, "mode.json");
  const calls = join(dir, "calls");
  const cli = join(dir, "reader.mjs");
  writeFileSync(dbFile, "v1");
  writeFileSync(walFile, "v1");
  writeFileSync(modeFile, JSON.stringify({ mutate: true, papers: [paper({ pr: 7 })] }));
  writeFileSync(cli, [
    'import { appendFileSync, readFileSync, writeFileSync } from "node:fs";',
    "const [op] = process.argv.slice(2);",
    'appendFileSync(' + JSON.stringify(calls) + ', op + "\\n");',
    'const cfg = JSON.parse(readFileSync(' + JSON.stringify(modeFile) + ', "utf8"));',
    'if (op === "threads") console.log("{\\"written\\":0}");',
    'else if (op === "list") {',
    "  console.log(JSON.stringify(cfg.papers));",
    "  if (cfg.mutate) {",
    '    writeFileSync(' + JSON.stringify(walFile) + ', "mid-flight-write-v2");',
    '    writeFileSync(' + JSON.stringify(modeFile) + ', JSON.stringify({ mutate: false, papers: [' + JSON.stringify(paper({ pr: 8 })) + "] }));",
    "  }",
    "}",
    'else if (op === "numbers") console.log(' + JSON.stringify(JSON.stringify(numbers)) + ");",
  ].join("\n"));
  chmodSync(cli, 0o644);
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN,
    env: { PATH: process.env.PATH, HOME: dir, HANDOVER_DIR: dir, JIRA_BASE_URL: "https://jira.example.test", CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_JUDGES_CLI: cli } });
  stops.push(() => s.stop());
  const get = (headers: Record<string, string> = { "X-Himmel-Token": TOKEN }) => fetch("http://127.0.0.1:" + s.port + "/api/judges", { headers });
  const count = () => readFileSync(calls, "utf8").split("\n").filter(Boolean).length;

  const r1 = await get();
  expect(r1.status).toBe(200);
  const etag1 = r1.headers.get("etag")!;
  expect((await r1.json()).papers[0].pr).toBe(7);
  expect(count()).toBe(3);

  const r2 = await get({ "X-Himmel-Token": TOKEN, "If-None-Match": etag1 });
  expect(r2.status).toBe(200);
  const etag2 = r2.headers.get("etag")!;
  expect((await r2.json()).papers[0].pr).toBe(8);
  expect(count()).toBe(6);

  const r3 = await get({ "X-Himmel-Token": TOKEN, "If-None-Match": etag2 });
  expect(r3.status).toBe(304);
  expect(count()).toBe(6);
});

test("/api/judges does not cache partial responses when threads or numbers exits non-zero", async () => {
  const dir = mkdtempSync(join(tmpdir(), "judges-partial-"));
  dirs.push(dir);
  const dbDir = join(dir, ".himmel", "state", "db");
  mkdirSync(dbDir, { recursive: true });
  const dbFile = judgesDbFile({ HOME: dir });
  const walFile = `${dbFile}-wal`;
  const modeFile = join(dir, "mode.json");
  const calls = join(dir, "calls");
  const cli = join(dir, "reader.mjs");
  writeFileSync(dbFile, "v1");
  writeFileSync(walFile, "v1");
  writeFileSync(modeFile, JSON.stringify({ failOp: "threads", papers: [paper({ pr: 7 })] }));
  writeFileSync(cli, [
    'import { appendFileSync, readFileSync } from "node:fs";',
    "const [op] = process.argv.slice(2);",
    'appendFileSync(' + JSON.stringify(calls) + ', op + "\\n");',
    'const cfg = JSON.parse(readFileSync(' + JSON.stringify(modeFile) + ', "utf8"));',
    "if (cfg.failOp === op) { process.exitCode = 1; }",
    'else if (op === "threads") console.log("{\\"written\\":0}");',
    'else if (op === "list") console.log(JSON.stringify(cfg.papers));',
    'else if (op === "numbers") console.log(' + JSON.stringify(JSON.stringify(numbers)) + ");",
  ].join("\n"));
  chmodSync(cli, 0o644);
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN,
    env: { PATH: process.env.PATH, HOME: dir, HANDOVER_DIR: dir, JIRA_BASE_URL: "https://jira.example.test", CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_JUDGES_CLI: cli } });
  stops.push(() => s.stop());
  const get = (headers: Record<string, string> = { "X-Himmel-Token": TOKEN }) => fetch("http://127.0.0.1:" + s.port + "/api/judges", { headers });
  const count = () => readFileSync(calls, "utf8").split("\n").filter(Boolean).length;

  const r1 = await get();
  expect(r1.status).toBe(200);
  const b1 = await r1.json();
  expect(b1.state).toBe("ok");
  expect(b1.papers[0].pr).toBe(7);
  expect(count()).toBe(3);

  writeFileSync(modeFile, JSON.stringify({ failOp: null, papers: [paper({ pr: 8 })] }));
  const r2 = await get();
  expect(r2.status).toBe(200);
  const etag2 = r2.headers.get("etag")!;
  expect((await r2.json()).papers[0].pr).toBe(8);
  expect(count()).toBe(6);

  const r3 = await get({ "X-Himmel-Token": TOKEN, "If-None-Match": etag2 });
  expect(r3.status).toBe(304);
  expect(count()).toBe(6);

  writeFileSync(modeFile, JSON.stringify({ failOp: "numbers", papers: [paper({ pr: 8 })] }));
  writeFileSync(walFile, "v2-numbers-fail");
  const r4 = await get();
  expect(r4.status).toBe(200);
  const b4 = await r4.json();
  expect(b4.state).toBe("ok");
  expect(b4.numbers).toBeNull();
  expect(count()).toBe(9);

  writeFileSync(modeFile, JSON.stringify({ failOp: null, papers: [paper({ pr: 8 })] }));
  const r5 = await get();
  expect(r5.status).toBe(200);
  const etag5 = r5.headers.get("etag")!;
  const b5 = await r5.json();
  expect(b5.state).toBe("ok");
  expect(b5.numbers).toEqual(numbers);
  expect(count()).toBe(12);

  const r6 = await get({ "X-Himmel-Token": TOKEN, "If-None-Match": etag5 });
  expect(r6.status).toBe(304);
  expect(count()).toBe(12);
});

test("the page's own thread reads none of the judges' threads: it stays free while T3 Code's store is read", async () => {
  const dir = mkdtempSync(join(tmpdir(), "judges-t3-thread-")), file = join(dir, "statev2.sqlite"), t3 = new Database(file);
  dirs.push(dir);
  t3.exec(`CREATE TABLE orchestration_v2_projection_threads(thread_id TEXT PRIMARY KEY, title TEXT, updated_at TEXT, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_turn_items(thread_id TEXT, ordinal INTEGER, type TEXT, updated_at TEXT, payload_json TEXT);`);
  t3.close();
  const asked = spyOn(Database.prototype, "query");
  stops.push(() => asked.mockRestore());
  expect(await judgesT3Stamp(file)).toMatch(/^t3:sql:0:/);
  expect(asked).toHaveBeenCalledTimes(0);
});

test("/api/judges ignores unrelated T3 SQLite WAL writes and invalidates on judge thread updates", async () => {
  const dir = mkdtempSync(join(tmpdir(), "judges-t3-wal-"));
  dirs.push(dir);
  const t3Dir = join(dir, ".t3", "userdata");
  mkdirSync(t3Dir, { recursive: true });
  const t3Path = join(t3Dir, "statev2.sqlite");
  const t3Wal = `${t3Path}-wal`;
  const t3 = new Database(t3Path);
  stops.push(() => t3.close());
  t3.exec(`PRAGMA journal_mode=WAL;
    CREATE TABLE orchestration_v2_projection_threads(thread_id TEXT PRIMARY KEY, title TEXT, updated_at TEXT, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_turn_items(thread_id TEXT, ordinal INTEGER, type TEXT, updated_at TEXT, payload_json TEXT);`);
  t3.prepare("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?)").run(
    "t-worker-1",
    "Worker implementing feature",
    "2026-01-02T10:00:00Z",
    JSON.stringify({ lineage: { relationshipToParent: "root" }, settledAt: null }),
  );
  t3.prepare("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?)").run(
    "t-worker-1",
    0,
    "user_message",
    "2026-01-02T10:00:00Z",
    JSON.stringify({ text: "hello" }),
  );
  const modeFile = join(dir, "mode.json");
  const calls = join(dir, "calls");
  const cli = join(dir, "reader.mjs");
  writeFileSync(modeFile, JSON.stringify({ papers: [paper({ pr: 7 })] }));
  writeFileSync(cli, [
    'import { appendFileSync, readFileSync } from "node:fs";',
    "const [op] = process.argv.slice(2);",
    'appendFileSync(' + JSON.stringify(calls) + ', op + "\\n");',
    'const cfg = JSON.parse(readFileSync(' + JSON.stringify(modeFile) + ', "utf8"));',
    'if (op === "threads") console.log("{\\"written\\":0}");',
    'else if (op === "list") console.log(JSON.stringify(cfg.papers));',
    'else if (op === "numbers") console.log(' + JSON.stringify(JSON.stringify(numbers)) + ");",
  ].join("\n"));
  chmodSync(cli, 0o644);
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN,
    env: { PATH: process.env.PATH, HOME: dir, HANDOVER_DIR: dir, JIRA_BASE_URL: "https://jira.example.test", CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_JUDGES_CLI: cli } });
  stops.push(() => s.stop());
  const get = (headers: Record<string, string> = { "X-Himmel-Token": TOKEN }) => fetch("http://127.0.0.1:" + s.port + "/api/judges", { headers });
  const count = () => readFileSync(calls, "utf8").split("\n").filter(Boolean).length;

  const r1 = await get();
  expect(r1.status).toBe(200);
  const etag1 = r1.headers.get("etag")!;
  expect(count()).toBe(3);

  const walBefore = existsSync(t3Wal) ? statSync(t3Wal).size : 0;
  for (let i = 1; i <= 5; i++) {
    t3.prepare("INSERT OR REPLACE INTO orchestration_v2_projection_threads VALUES (?,?,?,?)").run(
      `t-unrelated-${i}`,
      `Unrelated worker chat ${i}`,
      `2026-01-02T10:0${i}:00Z`,
      JSON.stringify({ lineage: { relationshipToParent: "root" }, settledAt: null }),
    );
    t3.prepare("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?)").run(
      `t-unrelated-${i}`,
      i,
      "assistant_message",
      `2026-01-02T10:0${i}:01Z`,
      JSON.stringify({ text: "x".repeat(4096) }),
    );
  }
  t3.prepare("INSERT OR REPLACE INTO orchestration_v2_projection_threads VALUES (?,?,?,?)").run(
    "t-root-judge",
    "Judges UI discussion",
    "2026-01-02T10:09:00Z",
    JSON.stringify({ lineage: { relationshipToParent: "root" }, settledAt: null }),
  );
  expect(existsSync(t3Wal)).toBe(true);
  expect(statSync(t3Wal).size).toBeGreaterThan(walBefore);

  const r2 = await get({ "X-Himmel-Token": TOKEN, "If-None-Match": etag1 });
  expect(r2.status).toBe(304);
  expect(count()).toBe(3);

  writeFileSync(modeFile, JSON.stringify({ papers: [paper({ pr: 8 })] }));
  t3.prepare("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?)").run(
    "t-judge-1",
    "Judge PR 8",
    "2026-01-02T10:15:00Z",
    JSON.stringify({ lineage: { relationshipToParent: "subagent" }, settledAt: "2026-01-02T10:15:00Z", modelSelection: { model: "made-up-model" } }),
  );
  t3.prepare("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?)").run(
    "t-judge-1",
    0,
    "assistant_message",
    "2026-01-02T10:15:00Z",
    JSON.stringify({ text: "**GO**" }),
  );

  const r3 = await get({ "X-Himmel-Token": TOKEN, "If-None-Match": etag1 });
  expect(r3.status).toBe(200);
  const etag3 = r3.headers.get("etag")!;
  expect(etag3).not.toBe(etag1);
  expect((await r3.json()).papers[0].pr).toBe(8);
  expect(count()).toBe(6);

  t3.prepare("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?)").run(
    "t-unrelated-1",
    99,
    "assistant_message",
    "2026-01-02T10:16:00Z",
    JSON.stringify({ text: "y".repeat(4096) }),
  );
  const r4 = await get({ "X-Himmel-Token": TOKEN, "If-None-Match": etag3 });
  expect(r4.status).toBe(304);
  expect(count()).toBe(6);

  writeFileSync(modeFile, JSON.stringify({ papers: [paper({ pr: 9 })] }));
  t3.prepare("UPDATE orchestration_v2_projection_threads SET updated_at=? WHERE thread_id=?").run(
    "2026-01-02T10:20:00Z",
    "t-judge-1",
  );
  t3.prepare("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?)").run(
    "t-judge-1",
    1,
    "assistant_message",
    "2026-01-02T10:20:00Z",
    JSON.stringify({ text: "**NO-GO** one finding" }),
  );
  const r5 = await get({ "X-Himmel-Token": TOKEN, "If-None-Match": etag3 });
  expect(r5.status).toBe(200);
  expect((await r5.json()).papers[0].pr).toBe(9);
  expect(count()).toBe(9);
});

test("ticketOf prefers real ticket fields and finds lowercase himmel tickets without guessing epoch numbers", () => {
  const low = TK.toLowerCase();
  expect(ticketOf({ ticket: `${TK}14220`, branch: "feat/e20-judges-14220" })).toBe(`${TK}14220`);
  expect(ticketOf({ ticket: `${low}14220`, branch: "feat/e20-judges-14220" })).toBe(`${TK}14220`);
  expect(ticketOf({ title: `feat(config-ui): [${TK}14220] Judges`, branch: "feat/e20-judges-14220" })).toBe(`${TK}14220`);
  expect(ticketOf({ branch: `t3/guards-${low}14298-single-entries` })).toBe(`${TK}14298`);
  expect(ticketOf({ branch: `t3/guards_${low}14298_fix` })).toBe(`${TK}14298`);
  expect(ticketOf({ branch: `${low}14298` })).toBe(`${TK}14298`);
  expect(ticketOf({ branch: "feat/e20-judges-14220" })).toBeNull();
  expect(ticketOf({ branch: "feat/e20-14220" })).toBeNull();
  expect(ticketOf({ branch: `feat/not-${low}14298a` })).toBeNull();
  expect(ticketOf({ branch: `feat/x-pre${low}14298` })).toBeNull();
  expect(ticketOf({ ticket: "T-3", branch: "feat/e20-judges-14220" })).toBe("T-3");
  expect(ticketOf({ ticket: "t-3" })).toBe("T-3");
  expect(ticketOf({ ticket: "TEAM2-42", branch: "feat/e20-judges-14220" })).toBe("TEAM2-42");
  expect(ticketOf({ ticket: "team2-42" })).toBe("TEAM2-42");
  expect(ticketOf({ ticket: "UTF-8" })).toBeNull();
  expect(ticketOf({ ticket: "2TEAM-42" })).toBeNull();
  expect(ticketOf({ branch: "feat/t-3" })).toBeNull();
  expect(ticketOf({ branch: "feat/team2-42" })).toBeNull();
  const fromBranch = paper({ id: "branch-mid", pr: 9100, branch: `t3/guards-${low}14298-single-entries` });
  const fromDb = paper({ id: "db-ticket", pr: 9339, branch: "feat/e20-judges-14220", ticket: `${TK}14220` });
  const html = renderJudges({ state: "ok", papers: [fromBranch, fromDb], jiraBase: "https://jira.example.test" }, view());
  expect(html).toContain(`href="#/status?t=${TK}14298"`);
  expect(html).toContain(`href="https://jira.example.test/browse/${TK}14298"`);
  expect(html).toContain(`href="#/status?t=${TK}14220"`);
  expect(html).toContain(`href="https://jira.example.test/browse/${TK}14220"`);
});

test("weeksChart never draws a visible segment for a zero YES or zero NO count alongside a busy week", () => {
  const skewedWeeks = {
    go: 151,
    nogo: 151,
    weeks: [
      { from: "2026-01-26", go: 0, nogo: 0 },
      { from: "2026-01-19", go: 1, nogo: 0 },
      { from: "2026-01-12", go: 150, nogo: 150 },
      { from: "2026-01-05", go: 0, nogo: 1 },
    ],
    reasons: [],
    models: [],
  };
  const html = renderJudges({ state: "ok", papers: [], numbers: skewedWeeks, faults: null }, view());
  const weeksSvg = html.match(/<svg class="jn-weeks"[\s\S]*?<\/svg>/)?.[0] ?? "";
  const groups = [...weeksSvg.matchAll(/<g>[\s\S]*?<\/g>/g)].map((m) => m[0]);
  expect(groups.length).toBe(4);
  expect(groups[0]).toContain("5 Jan");
  expect(groups[0]).toContain('class="jn-bar-no"');
  expect(groups[0]).not.toContain('class="jn-bar-yes"');
  expect(groups[1]).toContain("12 Jan");
  expect(groups[1]).toContain('class="jn-bar-no"');
  expect(groups[1]).toContain('class="jn-bar-yes"');
  expect(groups[2]).toContain("19 Jan");
  expect(groups[2]).toContain('class="jn-bar-yes"');
  expect(groups[2]).not.toContain('class="jn-bar-no"');
  expect(groups[3]).toContain("26 Jan");
  expect(groups[3]).not.toContain('class="jn-bar-no"');
  expect(groups[3]).not.toContain('class="jn-bar-yes"');
});

test("splitBar and modelsChart clamp bar segments within the SVG viewport for 300 NO and 1 YES", () => {
  const skewed = { go: 1, nogo: 300, weeks: [], reasons: [], models: [{ model: "made-up-model", go: 1, nogo: 300 }] };
  const html = renderJudges({ state: "ok", papers: [], numbers: skewed, faults: null }, view());
  const splitSvg = html.match(/<svg class="jn-split"[\s\S]*?<\/svg>/)?.[0] ?? "";
  const noSplit = splitSvg.match(/<rect class="jn-bar-no"[^>]*width="([^"]+)"/)?.[1];
  const yesSplit = splitSvg.match(/<rect class="jn-bar-yes"[^>]*x="([^"]+)"[^>]*width="([^"]+)"/);
  expect(Number(noSplit)).toBeGreaterThan(0);
  expect(Number(yesSplit?.[2])).toBeGreaterThanOrEqual(6);
  expect(Number(yesSplit?.[1]) + Number(yesSplit?.[2])).toBeLessThanOrEqual(400);
  const hbarSvg = html.match(/<svg class="jn-hbar"[\s\S]*?<\/svg>/)?.[0] ?? "";
  const yesModel = hbarSvg.match(/<rect class="jn-bar-yes"[^>]*x="([^"]+)"[^>]*width="([^"]+)"/);
  expect(Number(yesModel?.[2])).toBeGreaterThanOrEqual(3);
  expect(Number(yesModel?.[1]) + Number(yesModel?.[2])).toBeLessThanOrEqual(240);
  const reverse = renderJudges({ state: "ok", papers: [], numbers: { ...skewed, go: 300, nogo: 1, models: [] }, faults: null }, view());
  const revSvg = reverse.match(/<svg class="jn-split"[\s\S]*?<\/svg>/)?.[0] ?? "";
  const revNo = revSvg.match(/<rect class="jn-bar-no"[^>]*width="([^"]+)"/)?.[1];
  const revYes = revSvg.match(/<rect class="jn-bar-yes"[^>]*x="([^"]+)"[^>]*width="([^"]+)"/);
  expect(Number(revNo)).toBeGreaterThanOrEqual(6);
  expect(Number(revYes?.[1]) + Number(revYes?.[2])).toBeLessThanOrEqual(400);
});

type MockReply = { kept?: string; status: number; etag?: string; json?: unknown; throwErr?: boolean };
function mountJudgesApp(onJudges: (headers: Record<string, string>) => MockReply, onPaper: (id: string) => MockReply | Promise<MockReply>) {
  const src = readFileSync(join(import.meta.dir, "../public/app.js"), "utf8")
    .replace(/^import .*$/gm, "")
    .concat("\nglobalThis.__jLoad = loadJudges;\nglobalThis.__jPaper = loadPaper;\nglobalThis.__jView = judgesView;\nglobalThis.__jPaint = paint;\nglobalThis.__jGen = judgesPaperGen;\n");
  type Node = { kind: string; id?: string; col?: string; open?: boolean; textContent: string; dataset: Record<string, string>; parentNode?: Node; article?: Node; matches(s: string): boolean; closest(s: string): Node | null; querySelector?(s: string): Node | null; focus(): void };
  let mainHtml = "";
  let paints = 0;
  let statusEl: { textContent: string } | null = null;
  const cards = new Map<string, { article: Node; board?: Node; jira?: Node; details?: Node; summary?: Node; pre?: Node }>();
  const mores = new Map<string, Node>();
  const listeners = new Map<string, ((e: unknown) => void)[]>();
  const unescHtml = (s: string) => s.replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&#39;/g, "'");
  const unescSel = (s: string) => s.replace(/\\(.)/g, "$1");
  let active: Node | null = null;
  const doc = {
    visibilityState: "visible",
    get activeElement() { return active; },
    set activeElement(v: Node | null) { active = v; },
    querySelector: (q: string) => {
      if (q === "#main") return main;
      if (q === "[data-jp-status]") return statusEl;
      let m = /^details\[data-paper="(.+)"\] > summary$/.exec(q);
      if (m) return cards.get(unescSel(m[1]))?.summary ?? null;
      m = /^details\[data-paper="(.+)"\]\[open\] pre$/.exec(q);
      if (m) { const c = cards.get(unescSel(m[1])); return c?.details?.open ? c.pre ?? null : null; }
      m = /^details\[data-paper="(.+)"\] pre$/.exec(q);
      if (m) return cards.get(unescSel(m[1]))?.pre ?? null;
      m = /^article\[data-paper-id="(.+)"\] a\[(data-jp-board|data-jp-jira)\]$/.exec(q);
      if (m) { const c = cards.get(unescSel(m[1])); return m[2] === "data-jp-board" ? c?.board ?? null : c?.jira ?? null; }
      m = /^button\[data-jp-more="(no|yes)"\]$/.exec(q);
      if (m) return mores.get(m[1]) ?? null;
      if (q === "#top" || q === "#nav" || q === "#pages" || q === "#where") return dummy();
      return null;
    },
    querySelectorAll: () => [],
    getElementById: () => dummy(),
    addEventListener(type: string, fn: (e: unknown) => void) {
      const list = listeners.get(type) ?? [];
      list.push(fn);
      listeners.set(type, list);
    },
    removeEventListener(type: string, fn: (e: unknown) => void) {
      const list = listeners.get(type);
      if (list) listeners.set(type, list.filter((x) => x !== fn));
    },
  };
  const dummy = () => ({ textContent: "", innerHTML: "", hidden: false, focus() {}, setSelectionRange() {} });
  const mkNode = (opts: Partial<Node> & { kind: string; sel: string[] }): Node => {
    const node: Node = {
      kind: opts.kind, id: opts.id, col: opts.col, open: opts.open, textContent: opts.textContent ?? "",
      dataset: opts.dataset ?? {}, parentNode: opts.parentNode, article: opts.article, querySelector: opts.querySelector,
      matches: (s: string) => s.split(",").map((x) => x.trim()).some((p) => opts.sel.includes(p)),
      closest: (s: string) => (s === "details[data-paper]" ? (opts.parentNode ?? null) : s === "article[data-paper-id]" ? (opts.article ?? null) : null),
      focus() { active = node; },
    };
    return node;
  };
  const main = {
    get innerHTML() { return mainHtml; },
    set innerHTML(v: string) {
      mainHtml = v;
      paints++;
      active = null;
      cards.clear();
      mores.clear();
      const sm = v.match(/<span\b[^>]*\sdata-jp-status(?=[\s=>])[^>]*>([^<]*)<\/span>/);
      statusEl = sm ? { textContent: unescHtml(sm[1]) } : null;
      for (const m of v.matchAll(/<article class="card jp [^"]*" data-paper-id="([^"]+)"[^>]*>([\s\S]*?)<\/article>/g)) {
        const id = unescHtml(m[1]), body = m[2];
        const article = mkNode({ kind: "article", id, dataset: { paperId: id }, sel: ["article[data-paper-id]"] });
        const entry: { article: Node; board?: Node; jira?: Node; details?: Node; summary?: Node; pre?: Node } = { article };
        if (body.includes("data-jp-board")) entry.board = mkNode({ kind: "board", id, article, sel: ["a[data-jp-board]"] });
        if (body.includes("data-jp-jira")) entry.jira = mkNode({ kind: "jira", id, article, sel: ["a[data-jp-jira]"] });
        const dm = body.match(/<details data-paper="([^"]+)"( open)?><summary>[^<]*<\/summary><pre class="jp-text">([\s\S]*?)<\/pre><\/details>/);
        if (dm) {
          const pre = mkNode({ kind: "pre", id, textContent: unescHtml(dm[3]), sel: ["pre"] });
          const details = mkNode({ kind: "details", id, open: Boolean(dm[2]), dataset: { paper: id }, sel: ["details[data-paper]"], querySelector: (s) => (s === "pre" ? pre : null) });
          entry.details = details;
          entry.summary = mkNode({ kind: "summary", id, parentNode: details, article, sel: ["details[data-paper] > summary"] });
          entry.pre = pre;
        }
        cards.set(id, entry);
      }
      for (const m of v.matchAll(/<button[^>]*data-jp-more="(no|yes)"[^>]*>/g)) {
        const col = m[1];
        mores.set(col, mkNode({ kind: "more", col, dataset: { jpMore: col }, sel: ["button[data-jp-more]"] }));
      }
    },
  };
  let started = false;
  const paperPending: Promise<unknown>[] = [];
  const g = globalThis as Record<string, unknown>;
  const stubs: Record<string, unknown> = {
    renderInventory: () => "", renderTriage: () => "", renderHeader: () => "", renderProbe: () => "", reviewGateDraft: () => [],
    renderHealth: () => "", verdict: () => ({ cls: "off", word: "No data" }), parseView: () => ({ mode: "project", project: null, tab: "broken", row: null }), projectVerdict: () => ({ word: "All clear" }), chiefLiveFor: () => undefined,
    renderToolHealth: () => "", toolHealthLoader: () => ({}), toolHealthHref: () => "",
    boardAddress: () => "",
    renderWorkflow: () => "", parseWorkflowRoute: () => null, renderCost: () => "", renderChecks: () => "", renderJudges,
    statusPage: () => ({ render: () => "", mount: () => () => {}, load: async () => {} }), newAsks: () => [], loadNeeds: async () => null, bellPanel: () => null, settingsPanel: () => null, sizeBars: () => {}, barControls: () => ({ set() {}, read() {}, stop() {} }), openArea: () => {}, shareKey: () => {}, scrollLinks: () => {}, renderAgentSetup: () => "",
    lunaPage: () => ({}), addressOf: () => "", settingsPage: () => ({ html: () => "", drawn() {}, load: async () => {}, route() {}, tracker: () => null }), apiRolesDraft: () => null, render: () => "",
    fleetDot: () => ({ cls: "off", title: "" }), healthDot: () => ({ cls: "off", title: "" }), navLinks: () => [], parseLanding: () => null, railMarkup: () => "",
    STALE_LINK: "", applyTheme: () => "dark", storedTheme: () => "dark", themeStorage: () => null, toggleTheme: () => "dark", landingPage: (p: string) => p,
    document: doc,
    location: { hash: "#/judges", pathname: "/", search: "", host: "x" },
    history: { replaceState() {} },
    addEventListener() {},
    fetch: (url: string, init?: { headers?: Record<string, string> }) => {
      if (!started) return new Promise(() => {});
      if (url === "/api/judges") {
        const rep = onJudges(init?.headers ?? {});
        if (rep.throwErr) return Promise.reject(new Error("offline"));
        return Promise.resolve({
          ok: rep.status >= 200 && rep.status < 300,
          status: rep.status,
          headers: new Headers({ ...(rep.etag ? { ETag: rep.etag } : {}), ...(rep.kept ? { "X-Himmel-Last-Known": rep.kept } : {}) }),
          json: async () => rep.json,
        });
      }
      if (url.startsWith("/api/judges/paper?id=")) {
        const id = decodeURIComponent(url.slice("/api/judges/paper?id=".length));
        const p = Promise.resolve(onPaper(id)).then((rep) => {
          if (rep.throwErr) throw new Error("offline");
          return { ok: rep.status >= 200 && rep.status < 300, status: rep.status, json: async () => rep.json };
        });
        paperPending.push(p.catch(() => {}));
        return p;
      }
      return new Promise(() => {});
    },
  };
  const before = Object.keys({ ...stubs, __jLoad: 0, __jPaper: 0, __jView: 0, __jPaint: 0, __jGen: 0 }).map((n) => [n, n in g, g[n]] as const);
  restores.push(() => { for (const [n, had, v] of before) { if (had) g[n] = v; else delete g[n]; } });
  Object.assign(g, stubs);
  new Function("setInterval", src)(() => 0);
  started = true;
  return {
    loadJudges: () => (g.__jLoad as () => Promise<void>)(),
    loadPaper: (id: string) => (g.__jPaper as (id: string) => Promise<void>)(id),
    paperGen: g.__jGen as Map<string, number>,
    view: g.__jView as { err: boolean; open: Set<string>; texts: Map<string, string>; shown: { no: number; yes: number } },
    html: () => mainHtml,
    paints: () => paints,
    status: () => statusEl?.textContent ?? null,
    card: (id: string) => cards.get(id),
    more: (col: string) => mores.get(col),
    active: () => active,
    toggle: (id: string, open: boolean) => {
      const d = cards.get(id)?.details;
      if (!d) throw new Error(`missing details for ${id}`);
      d.open = open;
      for (const fn of listeners.get("toggle") ?? []) fn({ target: d });
    },
    settlePapers: async () => {
      await Promise.all(paperPending.splice(0));
      for (let i = 0; i < 6; i++) await Promise.resolve();
    },
  };
}

test("an empty page shows the last known papers, says so, and then shows the fresh ones", async () => {
  const body = (pr: number) => ({ state: "ok", papers: [paper({ id: "p1", pr })], numbers, faults: null, jiraBase: "https://jira.example.test" });
  const asked: unknown[] = [], words: unknown[] = [];
  const replies: MockReply[] = [{ status: 200, kept: "2026-01-02T03:04:05.000Z", json: body(7) }, { status: 200, etag: 'W/"v2"', json: body(8) }];
  const app = mountJudgesApp((h) => { asked.push(h["X-Himmel-Last-Known"]); words.push(app.status()); return replies.shift()!; }, () => ({ status: 404 }));
  await app.loadJudges();
  expect(asked).toEqual(["1", undefined]);
  expect(words[1]).toBe("Last known · reading the newest");
  expect([app.status(), app.html().includes("demo #8")]).toEqual(["Auto-refreshes", true]);
});

test("polling invalidates cached paper text when summary points change with the same writtenAt", async () => {
  const firstPaper = paper({ id: "p1", writtenAt: "2026-01-02T03:04:05Z", points: [{ kind: "why", text: "first reason", state: "open" }] });
  const editedPaper = paper({ id: "p1", writtenAt: "2026-01-02T03:04:05Z", points: [{ kind: "why", text: "edited reason", state: "open" }] });
  const replies: MockReply[] = [
    { status: 200, etag: 'W/"v1"', json: { state: "ok", papers: [firstPaper], numbers, faults: null, jiraBase: "https://jira.example.test" } },
    { status: 200, etag: 'W/"v2"', json: { state: "ok", papers: [editedPaper], numbers, faults: null, jiraBase: "https://jira.example.test" } },
  ];
  const texts = ["original body", "edited body"];
  let paperCalls = 0;
  const app = mountJudgesApp(() => replies.shift()!, () => ({ status: 200, json: { text: texts[paperCalls++] } }));
  await app.loadJudges();
  app.view.open.add("p1");
  app.card("p1")!.details!.open = true;
  await app.loadPaper("p1");
  expect(app.view.texts.get("p1")).toBe("original body");
  expect(app.card("p1")?.pre?.textContent).toBe("original body");
  expect(paperCalls).toBe(1);
  await app.loadJudges();
  await app.settlePapers();
  expect(paperCalls).toBe(2);
  expect(app.view.texts.get("p1")).toBe("edited body");
  expect(app.card("p1")?.pre?.textContent).toBe("edited body");
});

test("transient HTTP 200 reader error preserves the last good dashboard and 304 recovery clears the retrying banner", async () => {
  const seenEtags: (string | undefined)[] = [];
  const replies: MockReply[] = [
    { status: 200, etag: 'W/"good-1"', json: { state: "ok", papers: [paper({ id: "p1", pr: 7 })], numbers, faults: null, jiraBase: "https://jira.example.test" } },
    { status: 200, etag: 'W/"err-1"', json: { state: "error", reason: "database is locked", faults: null, jiraBase: "https://jira.example.test" } },
    { status: 304 },
    { status: 500 },
    { status: 304 },
  ];
  const app = mountJudgesApp((h) => { seenEtags.push(h["If-None-Match"]); return replies.shift()!; }, () => ({ status: 404 }));
  await app.loadJudges();
  expect(app.html()).toContain("demo #7");
  expect(app.html()).toMatch(/<span\b[^>]*\sdata-jp-status(?=[\s=>])/);
  expect(app.status()).toBe("Auto-refreshes");
  const paintsAfterLoad = app.paints();
  await app.loadJudges();
  expect(app.paints()).toBe(paintsAfterLoad);
  expect(app.html()).toContain("demo #7");
  expect(app.html()).not.toContain("The papers could not be read");
  expect(app.status()).toBe("Last good read · retrying");
  await app.loadJudges();
  expect(app.paints()).toBe(paintsAfterLoad);
  expect(seenEtags[2]).toBe('W/"good-1"');
  expect(app.status()).toBe("Auto-refreshes");
  expect(app.html()).toContain("demo #7");
  await app.loadJudges();
  expect(app.paints()).toBe(paintsAfterLoad);
  expect(app.status()).toBe("Last good read · retrying");
  expect(app.html()).toContain("demo #7");
  await app.loadJudges();
  expect(app.paints()).toBe(paintsAfterLoad);
  expect(app.status()).toBe("Auto-refreshes");
  expect(app.html()).toContain("demo #7");
});

test("closing a paper while its text fetch is pending does not cache stale text after a poll changes summary points", async () => {
  const firstPaper = paper({ id: "p1", writtenAt: "2026-01-02T03:04:05Z", points: [{ kind: "why", text: "first reason", state: "open" }] });
  const editedPaper = paper({ id: "p1", writtenAt: "2026-01-02T03:04:05Z", points: [{ kind: "why", text: "edited reason", state: "open" }] });
  const replies: MockReply[] = [
    { status: 200, etag: 'W/"v1"', json: { state: "ok", papers: [firstPaper], numbers, faults: null, jiraBase: "https://jira.example.test" } },
    { status: 200, etag: 'W/"v2"', json: { state: "ok", papers: [editedPaper], numbers, faults: null, jiraBase: "https://jira.example.test" } },
  ];
  let resolveFirst!: (rep: MockReply) => void;
  const firstPending = new Promise<MockReply>((resolve) => { resolveFirst = resolve; });
  let paperCalls = 0;
  const app = mountJudgesApp(() => replies.shift()!, () => {
    paperCalls++;
    if (paperCalls === 1) return firstPending;
    return { status: 200, json: { text: "edited body" } };
  });
  await app.loadJudges();
  app.toggle("p1", true);
  expect(paperCalls).toBe(1);
  app.toggle("p1", false);
  expect(app.view.open.has("p1")).toBe(false);
  await app.loadJudges();
  expect(paperCalls).toBe(1);
  resolveFirst({ status: 200, json: { text: "stale body" } });
  await app.settlePapers();
  expect(app.view.texts.has("p1")).toBe(false);
  app.toggle("p1", true);
  await app.settlePapers();
  expect(paperCalls).toBe(2);
  expect(app.view.texts.get("p1")).toBe("edited body");
  expect(app.card("p1")?.pre?.textContent).toBe("edited body");
});

test("polling keeps an open or focused card visible when new verdicts push it past the column limit", async () => {
  const baseNo = Array.from({ length: 6 }, (_, i) => paper({ id: `no-${i}`, pr: 100 + i, branch: `fix/acme-${100 + i}`, verdict: "NO-GO", writtenAt: `2026-01-0${i + 1}T10:00:00Z` }));
  const baseYes = Array.from({ length: 6 }, (_, i) => paper({ id: `yes-${i}`, pr: 200 + i, branch: `fix/acme-${200 + i}`, verdict: "GO", cause: null, points: [], writtenAt: `2026-01-0${i + 1}T10:00:00Z` }));
  let rev = 0;
  const app = mountJudgesApp(() => {
    rev++;
    const extraNo = rev > 1 ? Array.from({ length: rev - 1 }, (_, i) => paper({ id: `live-no-${i}`, pr: 300 + i, branch: `fix/acme-${300 + i}`, verdict: "NO-GO", writtenAt: `2026-01-1${i + 1}T10:00:00Z` })) : [];
    const extraYes = rev > 1 ? Array.from({ length: rev - 1 }, (_, i) => paper({ id: `live-yes-${i}`, pr: 400 + i, branch: `fix/acme-${400 + i}`, verdict: "GO", cause: null, points: [], writtenAt: `2026-01-1${i + 1}T10:00:00Z` })) : [];
    return { status: 200, etag: `W/"r${rev}"`, json: { state: "ok", papers: [...extraNo, ...baseNo, ...extraYes, ...baseYes], numbers, faults: null, jiraBase: "https://jira.example.test" } };
  }, () => ({ status: 200, json: { text: "body" } }));
  await app.loadJudges();
  expect(app.card("no-1")).toBeDefined();
  expect(app.card("no-0")).toBeUndefined();
  app.toggle("yes-1", true);
  await app.settlePapers();
  app.card("no-1")!.board!.focus();
  await app.loadJudges();
  expect(app.card("no-1")).toBeDefined();
  expect(app.active()).toBe(app.card("no-1")?.board);
  expect(app.card("yes-1")).toBeDefined();
  expect(app.card("yes-1")?.details?.open).toBe(true);
  app.card("no-1")!.summary!.focus();
  await app.loadJudges();
  expect(app.card("no-1")).toBeDefined();
  expect(app.active()).toBe(app.card("no-1")?.summary);
  expect(app.card("yes-1")).toBeDefined();
  expect(app.card("yes-1")?.details?.open).toBe(true);
});

test("polling repaint preserves keyboard focus on paper summary, ticket links, and Show more button", async () => {
  const base = Array.from({ length: 7 }, (_, i) => paper({ id: `no-${i}`, pr: 100 + i, branch: `fix/acme-${100 + i}`, verdict: "NO-GO", writtenAt: `2026-01-0${i + 1}T10:00:00Z` }));
  let rev = 0;
  const app = mountJudgesApp(() => {
    rev++;
    const extra = rev > 1 ? [paper({ id: `live-${rev}`, pr: 200 + rev, branch: `fix/acme-${200 + rev}`, verdict: "NO-GO", writtenAt: `2026-01-1${rev}T10:00:00Z` })] : [];
    return { status: 200, etag: `W/"r${rev}"`, json: { state: "ok", papers: [...extra, ...base], numbers, faults: null, jiraBase: "https://jira.example.test" } };
  }, () => ({ status: 200, json: { text: "body" } }));
  await app.loadJudges();
  app.view.open.add("no-6");
  app.view.texts.set("no-6", "cached body");
  app.card("no-6")!.summary!.focus();
  await app.loadJudges();
  expect(app.active()).toBe(app.card("no-6")?.summary);
  expect(app.card("no-6")?.details?.open).toBe(true);
  app.card("no-6")!.board!.focus();
  await app.loadJudges();
  expect(app.active()).toBe(app.card("no-6")?.board);
  app.card("no-6")!.jira!.focus();
  await app.loadJudges();
  expect(app.active()).toBe(app.card("no-6")?.jira);
  app.more("no")!.focus();
  await app.loadJudges();
  expect(app.active()).toBe(app.more("no"));
});

test("polling prunes replaced and removed paper IDs from maps and blocks stale in-flight fetches", async () => {
  const unopenedOld = paper({ id: "unopened-old", pr: 7, writtenAt: "2026-01-01T01:00:00Z" });
  const openedCached = paper({ id: "opened-cached", pr: 8, writtenAt: "2026-01-01T02:00:00Z" });
  const inFlightRemoved = paper({ id: "inflight-removed", pr: 9, writtenAt: "2026-01-01T03:00:00Z" });
  const replacedPr7 = paper({ id: "replaced-pr7", pr: 7, writtenAt: "2026-01-02T01:00:00Z" });
  const newestPr7 = paper({ id: "newest-pr7", pr: 7, writtenAt: "2026-01-03T01:00:00Z" });
  const replies: MockReply[] = [
    { status: 200, etag: 'W/"p1"', json: { state: "ok", papers: [unopenedOld, openedCached, inFlightRemoved], numbers, faults: null, jiraBase: "https://jira.example.test" } },
    { status: 200, etag: 'W/"p2"', json: { state: "ok", papers: [replacedPr7], numbers, faults: null, jiraBase: "https://jira.example.test" } },
    { status: 200, etag: 'W/"p3"', json: { state: "ok", papers: [newestPr7], numbers, faults: null, jiraBase: "https://jira.example.test" } },
  ];
  let resolveRemoved!: (rep: MockReply) => void;
  const pendingRemoved = new Promise<MockReply>((resolve) => { resolveRemoved = resolve; });
  const app = mountJudgesApp(() => replies.shift()!, (id) => {
    if (id === "opened-cached") return { status: 200, json: { text: "cached old body" } };
    if (id === "inflight-removed") return pendingRemoved;
    return { status: 200, json: { text: `body ${id}` } };
  });
  await app.loadJudges();
  app.toggle("opened-cached", true);
  await app.settlePapers();
  expect(app.view.texts.get("opened-cached")).toBe("cached old body");
  app.toggle("inflight-removed", true);
  expect(app.paperGen.has("inflight-removed")).toBe(true);
  await app.loadJudges();
  expect(app.paperGen.size).toBe(0);
  expect(app.view.texts.size).toBe(0);
  expect(app.view.open.size).toBe(0);
  resolveRemoved({ status: 200, json: { text: "stale removed body" } });
  await app.settlePapers();
  expect(app.view.texts.has("inflight-removed")).toBe(false);
  expect(app.view.texts.size).toBe(0);
  expect(app.paperGen.size).toBe(0);
  await app.loadJudges();
  expect(app.paperGen.size).toBe(0);
  expect(app.view.texts.size).toBe(0);
  expect(app.view.open.size).toBe(0);
  expect(app.card("newest-pr7")).toBeDefined();
  expect(app.card("unopened-old")).toBeUndefined();
  expect(app.card("replaced-pr7")).toBeUndefined();
});
