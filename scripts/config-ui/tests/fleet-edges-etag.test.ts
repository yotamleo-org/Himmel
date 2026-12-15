// Promise: an idle fleet tab re-downloads the whole fleet body whenever a bus edge changes, because the edges share the rows' ETag
// The bus edges are their own ETagged resource (GET /api/agui/fleet-edges), so a busy station's bus churn
// no longer invalidates the slow-changing fleet rows (GET /api/agui/fleet). An idle fleet tab polls the rows and gets 304.
import { test, expect, afterEach } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { busRoot, append } from "../../../marketplace/plugins/himmel-bus/lib/store.mjs";

const TOKEN = "t".repeat(64);
const H = { "X-Himmel-Token": TOKEN };
const STUB = join(import.meta.dir, "stub-himmelctl.js");
const ROWS = "/api/agui/fleet", EDGES = "/api/agui/fleet-edges";
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

async function stationWithNoSessions() {
  const dir = mkdtempSync(join(tmpdir(), "cfgui-edges-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const home = join(dir, "home"), handovers = join(dir, "handovers"), state = join(dir, "state");
  for (const d of [join(home, ".claude", "sessions"), handovers]) mkdirSync(d, { recursive: true });
  const census = join(dir, "census.json"), script = join(dir, "fleet.sh");
  writeFileSync(census, '{"census":"ok","sessions":[]}');
  writeFileSync(script, `#!/bin/sh\ncat '${census}'\n`);
  chmodSync(script, 0o755);
  const root = await busRoot({ stateHome: state });
  const t = Date.now() - 60_000;
  const send = (i: string, f: string, r: string, kind = "data") => append(root, r, { t: t + Number(i.slice(1)), b: "x", c: 0, i, f, r, kind });
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: dir, fleetScript: script, fleetTtlMs: 0, fleetMaxAgeMs: 0,
    env: { PATH: process.env.PATH, HOME: home, HANDOVER_DIR: handovers, XDG_STATE_HOME: state, HIMMEL_FLEET_BUS_WAIT_MS: "5000",
      CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: STUB, HIMMEL_SECRETS_KEYRING: "off" } });
  cleanups.push(() => s.stop());
  const get = (path: string, etag?: string) => fetch(`http://127.0.0.1:${s.port}${path}`, { headers: { ...H, ...(etag ? { "If-None-Match": etag } : {}) } });
  return { census, send, get, port: s.port };
}

test("the fleet rows carry no edges; the edges answer is its own body", async () => {
  const st = await stationWithNoSessions();
  await st.send("M1", "a", "b");
  const rows = await (await st.get(ROWS)).json();
  expect("edges" in rows).toBe(false);
  expect(rows.sessions).toEqual([]);
  const edges = await (await st.get(EDGES)).json();
  expect(edges).toEqual({ edges: [expect.objectContaining({ from: "a", to: "b", n: 1 })] });
});

test("an edge-only change answers 304 for the fleet rows and a new body for the edges", async () => {
  const st = await stationWithNoSessions();
  await st.send("M1", "a", "b");
  const rows = await st.get(ROWS), edges = await st.get(EDGES);
  const [rowsTag, edgesTag] = [rows.headers.get("etag")!, edges.headers.get("etag")!];
  await rows.text(); await edges.text();
  await sleep(20);
  await st.send("M2", "a", "b", "report");
  const rowsAgain = await st.get(ROWS, rowsTag);
  expect(rowsAgain.status).toBe(304);
  expect(rowsAgain.headers.get("etag")).toBe(rowsTag);
  const edgesAgain = await st.get(EDGES, edgesTag);
  expect(edgesAgain.status).toBe(200);
  expect(edgesAgain.headers.get("etag")).not.toBe(edgesTag);
  expect((await edgesAgain.json()).edges).toMatchObject([{ n: 2 }]);
});

test("a rows-only change keeps the edges' ETag, so the edges answer 304", async () => {
  const st = await stationWithNoSessions();
  await st.send("M1", "a", "b");
  const edgesTag = (await st.get(EDGES)).headers.get("etag")!;
  await sleep(20);
  writeFileSync(st.census, '{"census":"degraded","sessions":[]}');
  const rows = await st.get(ROWS);
  expect((await rows.json()).census).toBe("degraded");
  const edgesAgain = await st.get(EDGES, edgesTag);
  expect(edgesAgain.status).toBe(304);
  expect(await edgesAgain.text()).toBe("");
});

test("the edges route is token-gated and GET only", async () => {
  const st = await stationWithNoSessions();
  expect((await fetch(`http://127.0.0.1:${st.port}${EDGES}`)).status).toBe(401);
  expect((await fetch(`http://127.0.0.1:${st.port}${EDGES}`, { method: "POST", headers: H })).status).toBe(405);
});
