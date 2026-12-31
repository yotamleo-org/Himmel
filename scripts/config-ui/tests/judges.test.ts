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

const paper = (o: Record<string, unknown> = {}) => ({ id: "/made-up/u/demo/verdicts/q1/judge.md", repo: "demo", pr: 7, branch: "feat/made-up", verdict: "NO-GO", cause: "defect", model: "made-up-model", writtenAt: "2026-01-02T03:04:05Z",
  points: [{ kind: "why", text: "the list <is> empty", state: "open" }, { kind: "leftover", text: "ACME-12 the second list", state: "filed" }], ...o });
const view = () => ({ err: false, open: new Set<string>(), texts: new Map<string, string>() });

test("a card says the answer in plain words, lists its points and keeps markup as text", () => {
  const html = renderJudges({ state: "ok", papers: [paper(), paper({ pr: 8, verdict: "GO", cause: null, points: [] })] }, view());
  expect(html).toContain("The judge said no: something in the change has to be fixed.");
  expect(html).toContain("The judge said yes.");
  expect(html).toContain("<strong>Why:</strong> the list &lt;is&gt; empty");
  expect(html).toContain("ticket filed");
  expect(html).toContain("The paper lists no open point.");
  expect(html).not.toContain("<table");
  expect(renderJudges({ state: "ok", papers: [paper({ points: [] })] }, view())).toContain("The reason is in the whole paper.");
});

test("the page says why it has nothing to show", () => {
  expect(renderJudges({ state: "absent" }, view())).toContain("no paper table yet");
  expect(renderJudges({ state: "ok", papers: [] }, view())).toContain("No paper is in the database yet.");
  expect(renderJudges(null, { ...view(), err: true })).toContain("could not be read");
});

const numbers = { go: 30, nogo: 10, weeks: [{ from: "2026-01-12", go: 3, nogo: 1 }], reasons: [{ cause: "defect", nogo: 6, flipped: 1 }, { cause: null, nogo: 4, flipped: 0 }], models: [{ model: "made-up-model", go: 30, nogo: 10 }, { model: null, go: 0, nogo: 0 }] };
const faults = { note: "made-up reading, 2 January 2026", rows: [{ kind: "A <made-up> fault", share: "40 %", catch: "the reader" }] };

test("the numbers are plain counts, say what they do not compare, and show the hand reading only when there is one", () => {
  const html = renderJudges({ state: "ok", papers: [], numbers, faults }, view());
  expect(html).toContain("10 no in 40 answers");
  expect(html).toContain("12 Jan");
  expect(html).toContain("something in the change has to be fixed");
  expect(html).toContain("no reason recorded");
  expect(html).toContain("1 of 10 noes later became a yes on the same commit.");
  expect(html).toContain("This does not compare the models");
  expect(html).toContain("not recorded");
  expect(html).toContain("made-up reading, 2 January 2026");
  expect(html).toContain("A &lt;made-up&gt; fault");
  expect(renderJudges({ state: "ok", papers: [], numbers, faults: null }, view())).not.toContain("Kinds of faults");
  expect(renderJudges({ state: "ok", papers: [], numbers: null }, view())).toContain("The numbers could not be read just now.");
});

const TK = "HIMMEL-";
test("an answer read from a judge session shows no paper and no points", () => {
  const paper = { id: "t3:thread:made-up#1", repo: "himmel", pr: null, branch: TK + "77", verdict: "NO-GO", cause: null, model: "made-up-model", writtenAt: "2026-01-02T03:04:05Z", points: [] };
  const html = renderJudges({ state: "ok", papers: [paper], numbers: null, faults: null }, view());
  expect(html).toContain(TK + "77");
  expect(html).toContain("the text is not copied here");
  expect(html).not.toContain("Read the whole paper");
  expect(html).not.toContain("#null");
});

test("GET /api/judges needs the token, serves the list and one paper's text", async () => {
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
    env: { PATH: process.env.PATH, HOME: dir, HANDOVER_DIR: dir, CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_JUDGES_CLI: cli } });
  stops.push(() => s.stop());
  const get = (path: string, headers: Record<string, string> = { "X-Himmel-Token": TOKEN }) => fetch("http://127.0.0.1:" + s.port + path, { headers });
  expect((await get("/api/judges", {})).status).toBe(401);
  const list = await (await get("/api/judges")).json();
  expect(list.state).toBe("ok");
  const ran = readFileSync(calls, "utf8").split("\n");
  expect(ran[0]).toBe("threads " + join(dir, ".t3", "userdata", "statev2.sqlite"));
  expect(ran).toContain("list ");
  expect(list.papers[0].pr).toBe(7);
  expect(list.numbers).toEqual(numbers);
  expect(list.faults).toEqual(faults);
  expect(await (await get("/api/judges/paper?id=known")).json()).toEqual({ text: "the whole paper" });
  expect((await get("/api/judges/paper?id=unknown")).status).toBe(404);
  expect((await get("/judges.js")).status).toBe(200);
});
