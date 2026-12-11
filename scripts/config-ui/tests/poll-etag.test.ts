// the fleet and board polls over the real server: a repeat poll answers 304, the ETag is keyed on what
// redacts the body, and the doctor feed never runs without a request.
import { test, expect, afterEach } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer, type ServerOpts } from "../server";

const TOKEN = "t".repeat(64);
const H = { "X-Himmel-Token": TOKEN };
const STUB = join(import.meta.dir, "stub-himmelctl.js");
const CHIEF = "HIMMEL-nextleg-2026-10-16BE-roadmap-chief";
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });
const lines = (f: string) => { try { return readFileSync(f, "utf8").split("\n").filter(Boolean).length; } catch { return 0; } };

function station() {
  const dir = mkdtempSync(join(tmpdir(), "cfgui-etag-"));
  const home = join(dir, "home"), root = join(dir, "root"), handovers = join(dir, "handovers");
  const bucket = join(handovers, "op", "himmel"), sessions = join(home, ".claude", "sessions");
  for (const d of [root, bucket, sessions]) mkdirSync(d, { recursive: true });
  const census = join(dir, "census.json"), count = join(dir, "census-count"), script = join(dir, "fleet.sh");
  writeFileSync(census, '{"census":"ok","sessions":[]}');
  writeFileSync(script, `#!/bin/sh\necho run >> '${count}'\ncat '${census}'\n`);
  chmodSync(script, 0o755);
  writeFileSync(join(bucket, `${CHIEF}.md`), "# console\n");
  writeFileSync(join(bucket, `${CHIEF}.board.json`), JSON.stringify({ schema: "himmel.board/1", console: { name: CHIEF }, workers: [] }));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  return { dir, home, root, handovers, bucket, sessions, census, script, censusRuns: () => lines(count) };
}
function boot(st: ReturnType<typeof station>, x: Partial<ServerOpts> = {}) {
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: st.root, fleetScript: st.script, fleetTtlMs: 0,
    env: { PATH: process.env.PATH, HOME: st.home, HANDOVER_DIR: st.handovers, CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: STUB, HIMMEL_SECRETS_KEYRING: "off" }, ...x });
  cleanups.push(() => s.stop());
  const base = `http://127.0.0.1:${s.port}`;
  const get = (path: string, etag?: string, headers: Record<string, string> = H) => fetch(base + path, { headers: { ...headers, ...(etag ? { "If-None-Match": etag } : {}) } });
  return { s, base, get };
}
const FLEET = "/api/agui/fleet";
const BOARD = `/api/agui/board?console=${CHIEF}`;

test("a repeat poll with no change answers 304 with no body, and reads no census to build one", async () => {
  const st = station();
  const { get } = boot(st);
  const first = await get(FLEET);
  expect(first.status).toBe(200);
  const etag = first.headers.get("etag")!;
  expect(etag).toStartWith('W/"');
  await first.text();
  const again = await get(FLEET, etag);
  expect(again.status).toBe(304);
  expect(again.headers.get("etag")).toBe(etag);
  expect(await again.text()).toBe("");
  expect(st.censusRuns()).toBe(1);
});

test("the ETag is stable across requests with no data change, and changes when the data does", async () => {
  const st = station();
  const { get } = boot(st, { fleetMaxAgeMs: 0 });
  const etag = (await get(FLEET)).headers.get("etag")!;
  await sleep(20);
  const same = await get(FLEET);
  expect(same.headers.get("etag")).toBe(etag);
  expect(st.censusRuns()).toBe(2);
  writeFileSync(st.census, '{"census":"degraded","sessions":[]}');
  const changed = await get(FLEET, etag);
  expect(changed.status).toBe(200);
  expect(changed.headers.get("etag")).not.toBe(etag);
});

test("a new session file on the station is picked up before the snapshot's age limit", async () => {
  const st = station();
  const { get } = boot(st);
  const etag = (await get(FLEET)).headers.get("etag")!;
  await sleep(20);
  writeFileSync(st.census, '{"census":"degraded","sessions":[]}');
  writeFileSync(join(st.sessions, "1.json"), "{}");
  expect((await get(FLEET, etag)).status).toBe(200);
});

test("the ETag changes with the redaction mode and with literalsEpoch, so a 304 never keeps an older redaction", async () => {
  const st = station();
  const rw = boot(st), ro = boot(st, { readOnly: true });
  const etag = (await rw.get(FLEET)).headers.get("etag")!;
  const boardTag = (await rw.get(BOARD)).headers.get("etag")!;
  expect((await ro.get(FLEET, etag)).status).toBe(200);
  const write = await fetch(`${rw.base}/api/setup/secret`, { method: "POST", headers: { ...H, "content-type": "application/json", origin: rw.base },
    body: JSON.stringify({ name: "JIRA_API_TOKEN", value: "e2e-canary-" + "a1b2".repeat(4), op: "set" }) });
  expect(write.status).toBe(200);
  const after = await rw.get(FLEET, etag);
  expect(after.status).toBe(200);
  expect(after.headers.get("etag")).not.toBe(etag);
  expect((await rw.get(BOARD, boardTag)).status).toBe(200);
});

test("If-None-Match is read only after auth, and the query string keys the ETag", async () => {
  const st = station();
  const { get } = boot(st);
  const etag = (await get(FLEET)).headers.get("etag")!;
  expect((await get(FLEET, etag, {})).status).toBe(401);
  expect((await get(`${FLEET}?x=1`, etag)).status).toBe(200);
});

test("board: a repeat poll answers 304 until the board file changes", async () => {
  const st = station();
  const { get } = boot(st);
  const first = await get(BOARD);
  expect(first.status).toBe(200);
  const etag = first.headers.get("etag")!;
  expect((await get(BOARD, etag)).status).toBe(304);
  await sleep(20);
  writeFileSync(join(st.bucket, `${CHIEF}.board.json`), JSON.stringify({ schema: "himmel.board/1", console: { name: CHIEF }, workers: [], note: "moved" }));
  const changed = await get(BOARD, etag);
  expect(changed.status).toBe(200);
  expect((await changed.json()).note).toBe("moved");
});

test("the real entry point runs no doctor report until the page asks for one", async () => {
  const st = station();
  const count = join(st.dir, "feed-count");
  const child = Bun.spawn(["bun", join(import.meta.dir, "../server.ts"), "--port", "0"], { stdout: "pipe", stderr: "ignore",
    env: { PATH: process.env.PATH, HOME: st.home, CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: STUB, STUB_FEED_COUNT: count, HIMMEL_SECRETS_KEYRING: "off" } });
  cleanups.push(() => child.kill());
  const url = new TextDecoder().decode((await child.stdout.getReader().read()).value).trim().split("\n")[0];
  await sleep(1500);
  expect(lines(count)).toBe(0);
  const base = url.slice(0, url.indexOf("/", "http://".length));
  const token = new URLSearchParams(url.slice(url.indexOf("#") + 1)).get("t")!;
  expect((await fetch(`${base}/api/feed`, { headers: { "X-Himmel-Token": token } })).status).toBe(200);
  expect(lines(count)).toBe(1);
});
