// Promise: the Judges page shows each pull request's newest paper in plain words with its open points, and only a paper the database holds can be read.
import { test, expect, afterEach } from "bun:test";
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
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

test("GET /api/judges needs the token, serves the list and one paper's text", async () => {
  const dir = mkdtempSync(join(tmpdir(), "judges-"));
  dirs.push(dir);
  const cli = join(dir, "reader.mjs");
  writeFileSync(cli, [
    "const [op, id] = process.argv.slice(2);",
    'if (op === "list") console.log(' + JSON.stringify(JSON.stringify([paper()])) + ");",
    'else if (id === "known") process.stdout.write("the whole paper");',
    "else process.exitCode = 1;",
  ].join("\n"));
  chmodSync(cli, 0o644);
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN,
    env: { PATH: process.env.PATH, HOME: dir, HANDOVER_DIR: dir, CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_JUDGES_CLI: cli } });
  stops.push(() => s.stop());
  const get = (path: string, headers: Record<string, string> = { "X-Himmel-Token": TOKEN }) => fetch("http://127.0.0.1:" + s.port + path, { headers });
  expect((await get("/api/judges", {})).status).toBe(401);
  const list = await (await get("/api/judges")).json();
  expect(list.state).toBe("ok");
  expect(list.papers[0].pr).toBe(7);
  expect(await (await get("/api/judges/paper?id=known")).json()).toEqual({ text: "the whole paper" });
  expect((await get("/api/judges/paper?id=unknown")).status).toBe(404);
  expect((await get("/judges.js")).status).toBe(200);
});
