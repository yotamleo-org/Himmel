// Promise: a slow view that was read before shows its last known answer at once, also after a restart of the page's server, and then the fresh one.
import { afterEach, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { toolHealthLoader } from "../public/tool-health.js";
import { startServer } from "../server";

const TOKEN = "t".repeat(64), LAST = { "x-himmel-last-known": "1" };
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

/** A reader of the judges' papers that says what stands in the file, and waits while the file "wait" is there. */
function home() {
  const dir = mkdtempSync(join(tmpdir(), "last-known-")), cli = join(dir, "reader.mjs"), none = join(dir, "none"), wait = join(dir, "wait");
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const says = (pr: number, numbers = true) => writeFileSync(cli, `import { existsSync } from "node:fs";
    if (process.argv[2] !== "list" && !${numbers}) process.exit(1);
    while (existsSync(${JSON.stringify(wait)})) await new Promise((r) => setTimeout(r, 20));
    console.log(process.argv[2] === "list" ? '[{"id":"p","pr":${pr},"branch":"quiet-harbour-77","points":[]}]' : '{"go":1,"nogo":0,"weeks":[],"reasons":[],"models":[]}');`);
  const start = (more: Record<string, string> = {}) => {
    const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: dir, projectRoot: dir, env: { PATH: process.env.PATH, HOME: dir, HANDOVER_DIR: none, T3CODE_HOME: none, HIMMEL_JIRA_MIRROR: none, CONFIG_UI_IDLE_MS: "60000", HIMMEL_SECRETS_KEYRING: "off", CONFIG_UI_JUDGES_CLI: cli, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), ...more } });
    cleanups.push(() => s.stop());
    return async (path: string, headers: Record<string, string> = {}) => {
      const r = await fetch(`http://127.0.0.1:${s.port}${path}`, { headers: { "x-himmel-token": TOKEN, ...headers } });
      return { kept: r.headers.get("x-himmel-last-known"), pr: ((await r.json()) as { papers?: { pr: number }[] }).papers?.[0].pr };
    };
  };
  return { dir, start, says, hold: () => writeFileSync(wait, ""), go: () => rmSync(wait, { force: true }) };
}

test("after a restart an empty page gets the last known answer while the fresh one is read, and the next question gets the fresh one", async () => {
  const h = home(), file = join(h.dir, ".himmel/state/ui-judges-last");
  h.says(7);
  expect(await h.start()("/api/judges", LAST)).toEqual({ kept: null, pr: 7 });
  expect(statSync(file).mode & 0o777).toBe(0o600);
  h.says(8);
  h.hold();
  const ask = h.start(), known = await ask("/api/judges", LAST);
  expect([Number.isFinite(Date.parse(known.kept!)), known.pr]).toEqual([true, 7]);
  const fresh = ask("/api/judges");
  h.go();
  expect(await fresh).toEqual({ kept: null, pr: 8 });
});

test("a last known answer with a value that is secret now is not given out", async () => {
  const h = home();
  h.says(7);
  await h.start()("/api/judges");
  h.hold();
  const guarded = h.start({ SHOP_PASSWORD: "quiet-harbour-77" }), plain = h.start();
  await guarded("/api/projects");
  const ask = guarded("/api/judges", LAST);
  /** Asked later and not told about the secret: once it has the last known answer, the first one would have it too. */
  expect((await plain("/api/judges", LAST)).pr).toBe(7);
  h.go();
  expect((await ask).kept).toBe(null);
  await plain("/api/judges");
});

test("an answer for which one reading failed does not replace the last whole one", async () => {
  const h = home();
  h.says(7);
  await h.start()("/api/judges");
  h.says(8, false);
  expect((await h.start()("/api/judges")).pr).toBe(8);
  h.hold();
  const last = h.start();
  expect((await last("/api/judges", LAST)).pr).toBe(7);
  h.go();
  await last("/api/judges");
});

test("a question with a choice of its own is never kept", async () => {
  const h = home();
  await h.start()("/api/cost?day=2026-01-02", LAST);
  expect(existsSync(join(h.dir, ".himmel/state/ui-cost-last"))).toBe(false);
});

test("Tool health shows the last known answer as being refreshed and then the fresh one", async () => {
  const asked: boolean[] = [], seen: unknown[] = [], answers = [{ n: 1, keptAt: "2026-01-02T03:04:05.000Z" }, { n: 2 }];
  const loader = toolHealthLoader({ get: async (_q: string, empty: boolean) => { asked.push(empty); return answers.shift(); }, now: () => 5, onChange: () => seen.push([loader.state.data?.n ?? null, loader.state.loading, loader.state.loadedAt]) });
  await loader.load("");
  const then = Date.parse("2026-01-02T03:04:05.000Z");
  expect(asked).toEqual([true, false]);
  expect(seen).toEqual([[null, true, null], [1, true, then], [1, true, then], [2, false, 5]]);
});

function fleetHome() {
  const dir = mkdtempSync(join(tmpdir(), "last-fleet-")), script = join(dir, "fleet.sh"), rows = join(dir, "rows.json"), wait = join(dir, "wait"), count = join(dir, "count"), past = join(dir, "past"), none = join(dir, "none");
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const started = () => readFileSync(count, "utf8").length, ended = () => readFile(past, "utf8").then((t) => t.length);
  const runs = (name: string) => writeFileSync(rows, JSON.stringify({ census: "ok", sessions: [{ pid: "4101", name, model: "opus", doc: "", status: "" }] }));
  writeFileSync(script, `#!/bin/sh\nprintf x >> '${count}'\nwhile [ -e '${wait}' ]; do sleep 0.02; done\nprintf x >> '${past}'\ncat '${rows}'\n`);
  chmodSync(script, 0o755);
  let clock = Date.parse("2026-01-02T03:00:00Z");
  const start = () => {
    const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: dir, projectRoot: dir, now: () => clock, fleetScript: script, fleetTtlMs: 0, fleetMaxAgeMs: 0, env: { PATH: process.env.PATH, HOME: dir, HANDOVER_DIR: none, T3CODE_HOME: none, HIMMEL_JIRA_MIRROR: none, CONFIG_UI_IDLE_MS: "60000", HIMMEL_SECRETS_KEYRING: "off", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js") } });
    cleanups.push(() => s.stop());
    return async () => {
      const r = await fetch(`http://127.0.0.1:${s.port}/api/agui/fleet`, { headers: { "x-himmel-token": TOKEN } });
      return { age: Number(r.headers.get("x-himmel-age-ms")), names: ((await r.json()) as { sessions: { name: string }[] }).sessions.map((x) => x.name) };
    };
  };
  return { dir, runs, started, ended, start, hold: () => writeFileSync(wait, ""), go: () => rmSync(wait, { force: true }), pass: (ms: number) => { clock += ms; } };
}

test("after a restart Fleet shows the last known sessions with their age while the logs are read, and then the running ones", async () => {
  const h = fleetHome();
  h.runs("harbour");
  expect(await h.start()()).toEqual({ age: 0, names: ["harbour"] });
  expect(statSync(join(h.dir, ".himmel/state/ui-fleet-last")).mode & 0o777).toBe(0o600);
  h.runs("lantern");
  h.hold();
  h.pass(3_600_000);
  const ask = h.start();
  expect(await ask()).toEqual({ age: 3_600_000, names: ["harbour"] });
  h.go();
  while ((await ask()).age);
  expect(await ask()).toEqual({ age: 0, names: ["lantern"] });
});

/** What a server answers while its second reading is held and nobody waited for the end of its first one; null if the question still met the first one. */
async function secondReading() {
  const h = fleetHome(), other = fleetHome();
  h.runs("harbour");
  await h.start()();
  h.runs("lantern");
  h.hold();
  const again = h.start();
  expect((await again()).names).toEqual(["harbour"]);
  h.go();
  while (await h.ended() < h.started());
  /** A whole reading of another home, begun after the script of the first one ended: by now the first one is through as well. */
  other.runs("meadow");
  await other.start()();
  const before = h.started();
  h.hold();
  const held = again();
  /** One just started is held too. Once it gives the last known sessions, the other would have given them as well. */
  const plain = h.start();
  await plain();
  const second = h.started() === before + 2;
  h.go();
  const seen = await held;
  await plain();
  return second ? seen : null;
}

test("once the logs were read, a slow reading no longer brings the last known sessions back, also when nobody waited for the first one", async () => {
  let seen = null;
  while (!seen) seen = await secondReading();
  expect(seen).toEqual({ age: 0, names: ["lantern"] });
});

test("when the fresh answer failed, Tool health keeps the last known one marked as such", async () => {
  const answers = [async () => ({ n: 1, keptAt: "2026-01-02T03:04:05.000Z" }), async () => { throw new Error("504"); }];
  const loader = toolHealthLoader({ get: () => answers.shift()!() });
  await loader.load("");
  expect([loader.state.data?.n, loader.state.error, loader.state.loading, !!loader.state.data?.keptAt]).toEqual([1, "504", false, true]);
});
