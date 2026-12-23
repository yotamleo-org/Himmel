// Promise: an open fleet page rebuilds the whole view every few seconds while any running session writes its transcript
import { test, expect, afterEach, spyOn } from "bun:test";
import { appendFileSync, chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";

const TOKEN = "t".repeat(64);
const SLOW_BUILD_MS = 8_000, LONGEST_PAUSE_MS = 30_000;
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

function station() {
  const real = performance.now.bind(performance);
  let ahead = 0;
  const clock = spyOn(performance, "now").mockImplementation(() => real() + ahead);
  cleanups.push(() => clock.mockRestore());
  const dir = mkdtempSync(join(tmpdir(), "cfgui-rate-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const home = join(dir, "home"), handovers = join(dir, "handovers"), spawns = join(dir, "spawns"), census = join(dir, "census.json"), hold = join(dir, "hold");
  const sessions = join(home, ".claude", "sessions"), slug = join(home, ".claude", "projects", "p");
  for (const d of [sessions, slug, handovers]) mkdirSync(d, { recursive: true });
  const run = (n: number) => `1a000000-0000-4000-8000-00000000000${n}`;
  let turns = 0;
  const turn = () => JSON.stringify({ type: "assistant", timestamp: new Date().toISOString(), message: { id: `m${++turns}`, role: "assistant", usage: { input_tokens: 1, output_tokens: 2 } } }) + "\n";
  const setSessions = (...ns: number[]) => {
    for (const n of [1, 2]) rmSync(join(sessions, `${4100 + n}.json`), { force: true });
    for (const n of ns) {
      appendFileSync(join(slug, `${run(n)}.jsonl`), turn());
      writeFileSync(join(sessions, `${4100 + n}.json`), JSON.stringify({ sessionId: run(n), status: "busy" }));
    }
    writeFileSync(census, JSON.stringify({ census: "ok", sessions: ns.map((n) => ({ pid: String(4100 + n), name: `s${n}`, model: "opus", doc: "", status: "" })) }));
  };
  const script = join(dir, "fleet.sh");
  writeFileSync(script, `#!/bin/sh\nrows=$(cat '${census}')\necho x >> '${spawns}'\nwhile [ -e '${hold}' ]; do sleep 0.02; done\nprintf '%s\\n' "$rows"\n`);
  chmodSync(script, 0o755);
  const wall = () => Date.now() + ahead;
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, now: wall, root: dir, fleetScript: script, fleetTtlMs: 0, fleetMaxAgeMs: 60_000,
    env: { PATH: process.env.PATH, HOME: home, HANDOVER_DIR: handovers, XDG_STATE_HOME: join(dir, "state"), CONFIG_UI_IDLE_MS: "600000", HIMMEL_SECRETS_KEYRING: "off", HIMMEL_FLEET_BUS_WAIT_MS: "5000" } });
  cleanups.push(() => s.stop());
  let last = { status: 0, etag: "", age: NaN };
  const ask = async (etag = ""): Promise<Response> => {
    const r = await fetch(`http://127.0.0.1:${s.port}/api/agui/fleet`, { headers: { "X-Himmel-Token": TOKEN, ...(etag ? { "If-None-Match": etag } : {}) } });
    last = { status: r.status, etag: r.headers.get("etag") ?? "", age: wall() - Number(r.headers.get("x-himmel-as-of") ?? NaN) };
    return r;
  };
  const poll = async () => { await ask(last.etag); return last; };
  const names = async (): Promise<string[]> => {
    const r = await ask();
    return ((await r.json()) as { sessions: { name: string }[] }).sessions.map((x) => x.name).sort();
  };
  const grow = () => appendFileSync(join(slug, `${run(1)}.jsonl`), turn());
  const count = () => { try { return readFileSync(spawns, "utf8").split("\n").filter(Boolean).length; } catch { return 0; } };
  const pass = (ms: number) => { ahead += ms; };
  const slowBuild = async (during: () => void = () => {}): Promise<string[]> => {
    const before = count();
    writeFileSync(hold, "");
    cleanups.push(() => rmSync(hold, { force: true }));
    const answer = names();
    while (count() === before) await Bun.sleep(10);
    during();
    pass(SLOW_BUILD_MS);
    rmSync(hold);
    return answer;
  };
  return { setSessions, names, poll, age: () => last.age, grow, count, pass, slowBuild };
}

test("a transcript that grows on every poll does not rebuild the view on every poll", async () => {
  const st = station();
  st.setSessions(1);
  expect(await st.slowBuild()).toEqual(["s1"]);
  for (let i = 0; i < 6; i++) {
    st.grow();
    expect(await st.names()).toEqual(["s1"]);
  }
  expect(st.count()).toBe(1);
});

test("a new and a finished session show up once the longest pause has passed", async () => {
  const st = station();
  st.setSessions(1);
  await st.slowBuild();
  st.setSessions(1, 2);
  st.pass(LONGEST_PAUSE_MS - 1_000);
  expect(await st.names()).toEqual(["s1"]);
  st.pass(1_000);
  expect(await st.slowBuild()).toEqual(["s1", "s2"]);
  st.setSessions(1);
  st.pass(LONGEST_PAUSE_MS);
  expect(await st.names()).toEqual(["s1"]);
});

test("a change made while the view was being built is not taken for unchanged", async () => {
  const st = station();
  st.setSessions(1);
  expect(await st.slowBuild(() => st.setSessions(1, 2))).toEqual(["s1"]);
  st.pass(LONGEST_PAUSE_MS);
  expect(await st.names()).toEqual(["s1", "s2"]);
});

test("during the pause a 304 tells the true age of the rows", async () => {
  const st = station();
  st.setSessions(1);
  await st.slowBuild();
  st.setSessions(1, 2);
  st.pass(2_000);
  const first = await st.poll();
  expect(first.status).toBe(304);
  expect(first.age).toBeGreaterThanOrEqual(SLOW_BUILD_MS + 2_000);
  st.pass(5_000);
  const second = await st.poll();
  expect(second.status).toBe(304);
  expect(second.age).toBeGreaterThanOrEqual(SLOW_BUILD_MS + 7_000);
});

test("rows that stay unchanged past the maximum age keep a fresh age on every 304", async () => {
  const st = station();
  st.setSessions(1);
  await st.slowBuild();
  for (let i = 0; i < 8; i++) {
    st.pass(10_000);
    const p = await st.poll();
    expect(p.status).toBe(304);
    expect(p.age).toBeLessThan(2_000);
  }
});

test("the rows that arrive after the pause are as old as the start of their build", async () => {
  const st = station();
  st.setSessions(1);
  await st.slowBuild();
  st.setSessions(1, 2);
  st.pass(LONGEST_PAUSE_MS);
  expect(await st.slowBuild()).toEqual(["s1", "s2"]);
  expect(st.age()).toBeGreaterThanOrEqual(SLOW_BUILD_MS);
  expect(st.age()).toBeLessThan(SLOW_BUILD_MS + 2_000);
});
