// the feed's probe progress, background loading and stale-while-revalidate, over the real server
// with the stub reports (stub-himmelctl.js for the feed, stub-recorder.js + stub-cadence.sh for an action).
import { test, expect, afterEach } from "bun:test";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, unlinkSync, watch, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer, type ServerOpts } from "../server";
import { stubKeychain, stubKeyring } from "./keyring-stub";

const TOKEN = "t".repeat(64);
const H = { "X-Himmel-Token": TOKEN };
const STUB = join(import.meta.dir, "stub-himmelctl.js");
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const dirs: string[] = [];
const stops: (() => void)[] = [];
afterEach(() => { while (stops.length) stops.pop()!(); while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true }); });

function boot(env: Record<string, string>, x: Partial<ServerOpts> & Record<string, unknown> = {}) {
  const dir = mkdtempSync(join(tmpdir(), "cfgui-bg-"));
  dirs.push(dir);
  mkdirSync(join(dir, "home"), { recursive: true });
  const count = join(dir, "count");
  stubKeychain(join(dir, "home"));
  const own = { PATH: process.env.PATH!, CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: STUB, STUB_FEED_COUNT: count, ...env, HOME: join(dir, "home") };
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { ...own }, ...x } as never);
  stops.push(() => s.stop());
  const runs = () => { try { return readFileSync(count, "utf8").split("\n").filter(Boolean).length; } catch { return 0; } };
  return { port: s.port, runs, home: join(dir, "home"), env: own };
}
const feed = (port: number) => fetch(`http://127.0.0.1:${port}/api/feed`, { headers: H });
async function timed(port: number) {
  const t0 = Date.now();
  const r = await feed(port);
  return { r, ms: Date.now() - t0, j: await r.json() };
}
async function untilFeed(port: number) {
  for (;;) { const x = await timed(port); if (x.r.status !== 202) return x; }
}

test("the service reads the report at its start, and the first visitor gets that one", async () => {
  const dir = mkdtempSync(join(tmpdir(), "cfgui-warm-"));
  dirs.push(dir);
  const started = new Promise<void>((done) => { const w = watch(dir, () => { w.close(); done(); }); });
  const { port } = boot({ STUB_FEED_COUNT: join(dir, "count") }, { warm: true });
  await started;
  expect((await untilFeed(port)).r.status).toBe(200);
  expect(readFileSync(join(dir, "count"), "utf8").split("\n").filter(Boolean).length).toBe(1);
});

test("a 202 names the step being probed, n of N, and comes back as soon as the step changes", async () => {
  const { port } = boot({ STUB_FEED_SLEEP: "3000", STUB_FEED_STEPS: "3", STUB_FEED_JUNK: "1" }, { feedWaitMs: 6000 });
  const seen: { i: number; n: number; source: string }[] = [];
  for (;;) {
    const { r, j, ms } = await timed(port);
    if (r.status !== 202) { expect(r.status).toBe(200); break; }
    expect(ms).toBeLessThan(5000);
    expect(j.state).toBe("running");
    expect("progress" in j).toBe(true);
    if (j.progress) seen.push(j.progress);
  }
  expect(seen.length).toBeGreaterThanOrEqual(2);
  for (const p of seen) {
    expect(p.n).toBe(3);
    expect(p.source).toBe(`stub step ${p.i}`);
  }
  const is = seen.map((p) => p.i);
  expect(is).toEqual([...is].sort((a, b) => a - b));
  expect(new Set(is).size).toBeGreaterThanOrEqual(2);
}, 20_000);

test("nothing runs until the console asks, and nothing refreshes on its own afterwards", async () => {
  const { port, runs } = boot({ STUB_FEED_SLEEP: "50" });
  await sleep(900);
  expect(runs()).toBe(0);
  await untilFeed(port);
  await sleep(900);
  expect(runs()).toBe(1);
});

test("stale-while-revalidate: an expired cache answers the last report at once while a new one runs", async () => {
  let t = 1_000_000;
  const { port, runs } = boot({ STUB_FEED_SLEEP: "1500" }, { now: () => t });
  expect((await untilFeed(port)).j.stubRun).toBe(1);
  t += 901_000;
  const stale = await timed(port);
  expect(stale.r.status).toBe(200);
  expect(stale.j.stubRun).toBe(1);
  expect(stale.ms).toBeLessThan(1000);
  await sleep(300);
  expect(runs()).toBe(2);
  await sleep(1600);
  expect((await timed(port)).j.stubRun).toBe(2);
}, 20_000);

/** A second server on the same home, as another copy of the page. */
function beside(first: ReturnType<typeof boot>, x: Partial<ServerOpts> & Record<string, unknown> = {}) {
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { ...first.env }, ...x } as never);
  stops.push(() => s.stop());
  return s.port;
}

test("two servers that are asked at once start one doctor run, and both show its report", async () => {
  const one = boot({ STUB_FEED_SLEEP: "1500" }), two = beside(one);
  const [a, b] = await Promise.all([untilFeed(one.port), untilFeed(two)]);
  expect([a.r.status, b.r.status, a.j.stubRun, b.j.stubRun, one.runs()]).toEqual([200, 200, 1, 1, 1]);
});

test("a server that starts later shows the saved report at once and starts no run while it is recent", async () => {
  const one = boot({});
  await untilFeed(one.port);
  const got = await timed(beside(one));
  expect([got.r.status, got.j.stubRun, one.runs()]).toEqual([200, 1, 1]);
});

test("a read-only copy starts no doctor run: without a report it says so, with one it shows it, however old", async () => {
  const one = boot({}), port = beside(one, { readOnly: true });
  const none = await timed(port);
  expect([none.r.status, none.j.state, none.j.reason.includes("read-only"), one.runs()]).toEqual([502, "read-only", true, 0]);
  await untilFeed(one.port);
  /** A run takes the lock before the server answers, so a missing lock right after the answer means that none began. */
  const began = () => existsSync(join(one.home, ".himmel/state/config-ui/doctor.lock"));
  const later = beside(one, { readOnly: true, now: () => Date.now() + 3_600_000 });
  for (const p of [port, later]) expect([(await timed(p)).j.stubRun, began()]).toEqual([1, false]);
  const again = await fetch(`http://127.0.0.1:${later}/api/feed?refresh=1`, { headers: H });
  expect([again.status, (await again.json()).stubRun, began(), one.runs()]).toEqual([200, 1, false, 1]);
});

test("14316: twenty asks within fifteen minutes start one report, a refresh starts the next at once", async () => {
  let t = 1_000_000;
  const { port, runs } = boot({}, { feedWaitMs: 5000, now: () => t });
  expect((await untilFeed(port)).j.stubRun).toBe(1);
  for (let i = 1; i < 20; i++) {
    t += 47_000;
    expect((await timed(port)).j.stubRun).toBe(1);
  }
  await sleep(500);
  expect(runs()).toBe(1);
  await fetch(`http://127.0.0.1:${port}/api/feed?refresh=1`, { headers: H });
  expect(runs()).toBe(2);
});

function bootRun(x: Record<string, unknown> = {}) {
  const dir = mkdtempSync(join(tmpdir(), "cfgui-bgrun-"));
  dirs.push(dir);
  const [home, cad, state] = ["home", "cad", "state"].map((d) => { mkdirSync(join(dir, d), { recursive: true }); return join(dir, d); });
  mkdirSync(join(cad, "scripts/luna"), { recursive: true });
  copyFileSync(join(import.meta.dir, "stub-cadence.sh"), join(cad, "scripts/luna/qmd-cadence.sh"));
  const repo = join(dir, "repo");
  mkdirSync(repo);
  const argv = join(dir, "argv");
  writeFileSync(argv, "");
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: repo, env: { PATH: process.env.PATH, HOME: home, CONFIG_UI_IDLE_MS: "60000",
    CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-recorder.js"), HIMMEL_REPORT_CADENCE_ROOT: cad, STUB_ARGV: argv, STUB_STATE: state }, ...x } as never);
  stops.push(() => s.stop());
  const post = (path: string, body: unknown) => fetch(`http://127.0.0.1:${s.port}${path}`, { method: "POST", body: JSON.stringify(body),
    headers: { ...H, Origin: `http://127.0.0.1:${s.port}`, "Content-Type": "application/json" } });
  const ARM = { action: "cadence.arm", target: "qmd" };
  const act = async () => {
    const pv = await (await post("/api/preview", ARM)).json();
    const r = await post("/api/run", { previewId: pv.previewId, ...ARM, consent: "qmd" });
    expect(r.status).toBe(200);
  };
  const actedAt = () => readFileSync(argv, "utf8").split("\n").filter(Boolean).indexOf("qmd-cadence.sh arm") + 1;
  return { port: s.port, act, actedAt, sleepFile: join(state, "feed-sleep") };
}

test("after an action, the feed never answers the pre-action report", async () => {
  const { port, act, actedAt } = bootRun();
  const before = (await untilFeed(port)).j;
  await act();
  const after = await untilFeed(port);
  expect(after.r.status).toBe(200);
  expect(after.j.seq).toBeGreaterThan(actedAt());
  expect(after.j.seq).not.toBe(before.seq);
}, 20_000);

test("a refresh started before an action never becomes the cached report after it", async () => {
  let t = 1_000_000;
  const { port, act, actedAt, sleepFile } = bootRun({ now: () => t });
  expect((await untilFeed(port)).r.status).toBe(200);
  writeFileSync(sleepFile, "1500");
  t += 901_000;
  expect((await timed(port)).r.status).toBe(200);
  await act();
  await sleep(1800);
  unlinkSync(sleepFile);
  const after = await untilFeed(port);
  expect(after.j.seq).toBeGreaterThan(actedAt());
}, 20_000);

test("?refresh=1 re-probes past the cache and answers the new report; a plain GET inside it still gets the cached one", async () => {
  const { port, runs } = boot({}, { feedWaitMs: 5000 });
  const get = async (q = "") => (await fetch(`http://127.0.0.1:${port}/api/feed${q}`, { headers: H })).json();
  expect((await get()).stubRun).toBe(1);
  expect((await get()).stubRun).toBe(1);
  expect((await get("?refresh=1")).stubRun).toBe(2);
  expect(runs()).toBe(2);
  expect((await get()).stubRun).toBe(2);
});

test("13824: a failed report is not started again inside five minutes, unless asked to refresh", async () => {
  let t = 1_000_000;
  const { port, runs } = boot({ STUB_FEED_FAIL: "1" }, { feedWaitMs: 5000, now: () => t });
  expect((await feed(port)).status).toBe(502);
  t += 299_000;
  expect((await feed(port)).status).toBe(502);
  expect(runs()).toBe(1);
  t += 2_000;
  expect((await feed(port)).status).toBe(502);
  expect(runs()).toBe(2);
  await fetch(`http://127.0.0.1:${port}/api/feed?refresh=1`, { headers: H });
  expect(runs()).toBe(3);
});

test("?refresh=1 never joins a probe already in flight: it starts its own and the older run does not become the cached report", async () => {
  const { port, runs } = boot({ STUB_FEED_SLEEP_FIRST: "2500", STUB_FEED_SLEEP: "100" }, { feedWaitMs: 200 });
  const get = (q = "") => fetch(`http://127.0.0.1:${port}/api/feed${q}`, { headers: H });
  expect((await get()).status).toBe(202);
  const until = async (q: string) => { for (;;) { const r = await get(q); if (r.status !== 202) return r.json(); q = ""; } };
  expect((await until("?refresh=1")).stubRun).toBe(2);
  expect(runs()).toBe(2);
  await sleep(2600);
  expect((await get()).status).toBe(200);
  expect((await (await get()).json()).stubRun).toBe(2);
}, 20_000);

test("a keyring-only value in a report is masked in the body served and in the cache file saved", async () => {
  const kr = "kr-only-" + "q7x2".repeat(2);
  const kdir = mkdtempSync(join(tmpdir(), "cfgui-bg-kr-"));
  dirs.push(kdir);
  const k = stubKeyring(kdir);
  k.put("FIRECRAWL_API_KEY", kr);
  const { port, home } = boot({ ...k.env, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "", STUB_LEAK: kr }, { feedWaitMs: 5000 });
  const served = JSON.stringify((await untilFeed(port)).j);
  expect(served).toContain("stub-row-one");
  expect(served).not.toContain(kr);
  const feeds = join(home, ".himmel", "state", "config-ui", "feeds");
  const files = readdirSync(feeds);
  expect(files.length).toBe(1);
  expect(readFileSync(join(feeds, files[0]), "utf8")).not.toContain(kr);
});

test("the report read at the start of the service is masked in the cache file before any request", async () => {
  const kr = "kr-only-" + "q7x2".repeat(2);
  const kdir = mkdtempSync(join(tmpdir(), "cfgui-bg-kr-"));
  dirs.push(kdir);
  const k = stubKeyring(kdir);
  k.put("FIRECRAWL_API_KEY", kr);
  const { home } = boot({ ...k.env, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "", STUB_LEAK: kr }, { warm: true });
  const feeds = join(home, ".himmel", "state", "config-ui", "feeds");
  const saved = () => existsSync(feeds) ? readdirSync(feeds).filter((f) => f.endsWith(".json")) : [];
  while (!saved().length) await sleep(50);
  const text = readFileSync(join(feeds, saved()[0]), "utf8");
  expect(text).toContain("stub-row-one");
  expect(text).not.toContain(kr);
}, 20_000);

test("a secret the Setup page stores is masked from the next report, not after the reused list expires", async () => {
  const kr = "kr-only-" + "q7x2".repeat(2);
  const kdir = mkdtempSync(join(tmpdir(), "cfgui-bg-kr-"));
  dirs.push(kdir);
  const root = join(kdir, "root"), project = join(kdir, "project");
  for (const d of [root, project]) mkdirSync(d);
  const k = stubKeyring(kdir);
  const { port } = boot({ ...k.env, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "", HIMMELCTL_SUDO_PASSWORD: "", STUB_LEAK: kr }, { feedWaitMs: 5000, root, projectRoot: project });
  expect(JSON.stringify((await untilFeed(port)).j)).toContain("stub-row-one");
  k.put("HIMMELCTL_SUDO_PASSWORD", kr);
  const w = await fetch(`http://127.0.0.1:${port}/api/setup/secret`, {
    method: "POST", headers: { ...H, "content-type": "application/json", origin: `http://127.0.0.1:${port}` },
    body: JSON.stringify({ name: "BITBUCKET_API_TOKEN", value: "e2e-canary-" + "a1b2".repeat(4), op: "set" }),
  });
  expect(w.status).toBe(200);
  const after = JSON.stringify((await untilFeed(port)).j);
  expect(after).toContain("stub-row-one");
  expect(after).not.toContain(kr);
});
