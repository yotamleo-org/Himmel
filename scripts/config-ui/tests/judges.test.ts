// Promise: the Judges page shows each pull request's newest paper in plain words with its open points, and only a paper the database holds can be read.
import { test, expect, afterEach } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { renderJudges } from "../public/judges.js";
import { startServer } from "../server";

const TOKEN = "a".repeat(64);
const dirs: string[] = [];
const stops: (() => void)[] = [];
afterEach(() => { while (stops.length) stops.pop()!(); while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true }); });

const paper = (o: Record<string, unknown> = {}) => ({ id: "/made-up/u/demo/verdicts/q1/judge.md", repo: "demo", pr: 7, branch: "feat/acme-7-made-up", verdict: "NO-GO", cause: "defect", model: "made-up-model", writtenAt: "2026-01-02T03:04:05Z",
  points: [{ kind: "why", text: "the list <is> empty", state: "open" }, { kind: "leftover", text: "ACME-12 the second list", state: "filed" }], ...o });
const view = (o: Record<string, unknown> = {}) => ({ err: false, open: new Set<string>(), texts: new Map<string, string>(), shown: { no: 5, yes: 5 }, ...o });

test("cards split into NO and YES columns newest first, link to Board and Jira, and escape markup", () => {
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
  expect(renderJudges({ state: "absent" }, view())).toContain("no paper table yet");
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
test("an answer read from a judge session shows no paper, no points, and links its ticket to Board and Jira", () => {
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
    'if (op === "list") console.log(' + JSON.stringify(JSON.stringify([paper()])) + ");",
    'else if (op === "numbers") console.log(' + JSON.stringify(JSON.stringify(numbers)) + ");",
    'else if (id === "known") process.stdout.write("the whole paper");',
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
  const ran = readFileSync(calls, "utf8").split("\n");
  expect(ran[0]).toBe("threads " + join(dir, ".t3", "userdata", "statev2.sqlite"));
  expect(ran).toContain("list ");
  expect(list.papers[0].pr).toBe(7);
  expect(list.numbers).toEqual(numbers);
  expect(list.faults).toEqual(faults);
  const second = await get("/api/judges", { "X-Himmel-Token": TOKEN, "If-None-Match": etag! });
  expect(second.status).toBe(304);
  expect(await second.text()).toBe("");
  expect(await (await get("/api/judges/paper?id=known")).json()).toEqual({ text: "the whole paper" });
  expect((await get("/api/judges/paper?id=unknown")).status).toBe(404);
  expect((await get("/judges.js")).status).toBe(200);
});
