// Promise: Fleet and the run stream agree on which journals are unique and inside the project roots.
import { test, expect, afterEach } from "bun:test";
import { appendFileSync, chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { mapFile, mapJournal } from "../agui/journal-mapper.ts";
import { journalStream, resolveJournal, resolveJournals } from "../agui/sse.ts";
import { readFleet } from "../agui/fleet.ts";
import { customConfig, fleetFixture, FLEET } from "./agui-fleet-fixture";
import { KEYRING_TOOL, stubKeychain, stubKeyring } from "./keyring-stub";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const FIX = join(import.meta.dir, "fixtures", "agui");
const TOKEN = "t".repeat(64);
const RUN = "0b6e1c2a-3f4d-4e5f-8a9b-0c1d2e3f4a5b";
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

let cleanup: (() => void)[] = [];
afterEach(() => { for (const f of cleanup.reverse()) f(); cleanup = []; });

function home(): string {
  const h = mkdtempSync(join(realpathSync(tmpdir()), "agui-sse-"));
  cleanup.push(() => rmSync(h, { recursive: true, force: true }));
  mkdirSync(join(h, ".claude", "projects"), { recursive: true });
  return h;
}
function journal(h: string, slug: string, run: string, body: string): string {
  mkdirSync(join(h, ".claude", "projects", slug), { recursive: true });
  const p = join(h, ".claude", "projects", slug, `${run}.jsonl`);
  writeFileSync(p, body);
  return p;
}
type Extra = { root?: string; now?: () => number; aguiIdleMs?: number; aguiMaxMs?: number; aguiPollMs?: number; onIdle?: () => void; idleMs?: string; env?: Record<string, string> };
function boot(h: string, extra: Extra = {}) {
  const s = startServer({
    port: 0, token: TOKEN, root: extra.root, now: extra.now, env: { PATH: process.env.PATH, HOME: h, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: extra.idleMs ?? "60000", ...extra.env },
    aguiPollMs: extra.aguiPollMs ?? 20, aguiIdleMs: extra.aguiIdleMs ?? 200, aguiMaxMs: extra.aguiMaxMs ?? 10_000, onIdle: extra.onIdle ?? (() => {}),
  });
  cleanup.push(() => s.stop());
  return s;
}
test("one census keeps distinct runs, aliases, collisions and escaped journals separate", async () => {
  const h = home(), other = RUN.replace(/^0/, "1"), escaped = RUN.replace(/^0/, "2");
  const unique = journal(h, "a", RUN, ""), second = journal(h, "b", other, "");
  const outside = join(h, "outside");
  writeFileSync(outside, "");
  symlinkSync(outside, join(h, ".claude/projects/a", escaped + ".jsonl"));
  symlinkSync(unique, join(h, ".claude/projects/b", RUN + ".jsonl"));
  const runs = [RUN, other, escaped, RUN, "../bad", null];
  const first = await resolveJournals(h, runs);
  expect(first.size).toBe(2);
  expect(first.get(RUN)).toEqual({ path: unique });
  expect(first.get(other)).toEqual({ path: second });
  journal(h, "a", other, "");
  const next = await resolveJournals(h, runs);
  expect(next.get(other)).toEqual({ status: 409 });
  expect(next.get(RUN)).toEqual({ path: unique });
});

const get = (port: number, run: string, headers: Record<string, string> = { "X-Himmel-Token": TOKEN }, signal?: AbortSignal) =>
  fetch(`http://127.0.0.1:${port}/api/agui/${run}`, { headers: { Accept: "text/event-stream", ...headers }, signal });

function parse(text: string): Record<string, unknown>[] {
  return text.split("\n\n").filter((b) => b.startsWith("data: ")).map((b) => JSON.parse(b.slice(6)));
}
async function readUntil(r: Response, done: (events: Record<string, unknown>[]) => boolean, ms = 5000) {
  const reader = r.body!.getReader();
  const dec = new TextDecoder();
  let text = "";
  const deadline = Date.now() + ms;
  while (Date.now() < deadline) {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const expired = new Promise<"expired">((r) => { timer = setTimeout(r, deadline - Date.now(), "expired"); });
    const next = await Promise.race([reader.read(), expired]).finally(() => clearTimeout(timer));
    if (next === "expired") { await reader.cancel(); break; }
    const { value, done: end } = next;
    if (end) break;
    text += dec.decode(value, { stream: true });
    if (done(parse(text))) break;
  }
  return { reader, events: parse(text), text };
}

test("no token is 401", async () => {
  const { port } = boot(home());
  expect((await get(port, RUN, {})).status).toBe(401);
});

test("a wrong token is 401", async () => {
  const { port } = boot(home());
  expect((await get(port, RUN, { "X-Himmel-Token": "x".repeat(64) })).status).toBe(401);
});

test("a foreign Host is 403", async () => {
  const { port } = boot(home());
  expect((await get(port, RUN, { "X-Himmel-Token": TOKEN, Host: "evil.test" })).status).toBe(403);
});

for (const bad of ["not-a-uuid", "%2e%2e%2f%2e%2e%2fetc%2fpasswd", "..%2fsecret", `${RUN}.jsonl`, `${RUN}%2f..`, RUN.toUpperCase(), `${RUN}x`, ""]) {
  test(`a non-UUID run is 400: ${JSON.stringify(bad)}`, async () => {
    const { port } = boot(home());
    expect((await get(port, bad)).status).toBe(400);
  });
}

function customRoot(seams = false) {
  const fx = fleetFixture(join(home(), "fleet"));
  const config = customConfig(fx), s = boot(fx.home, seams ? { env: fx.env } : {});
  const census = () => readFleet({ script: join(import.meta.dir, "../fleet.sh"), env: { PATH: process.env.PATH, ...fx.env }, home: fx.home, now: Date.now(), redact: (v) => v });
  return { ...fx, ...s, config, census };
}

test("a custom config run streams only after the live census discovers its root", async () => {
  const s = customRoot();
  expect((await get(s.port, FLEET.worker.run)).status).toBe(404);
  for (const query of [`?root=${encodeURIComponent(s.config)}`, ""]) {
    expect((await get(s.port, FLEET.worker.run + query, { "X-Himmel-Token": TOKEN, "X-Claude-Config-Dir": s.config })).status).toBe(404);
  }
  expect((await get(s.port, encodeURIComponent(join(s.config, FLEET.worker.run)))).status).toBe(400);
  expect((await get(s.port, `..%2f${FLEET.worker.run}`)).status).toBe(400);
  await s.census();
  expect((await get(s.port, FLEET.worker.run, {})).status).toBe(401);
  const r = await get(s.port, FLEET.worker.run);
  expect(r.status).toBe(200);
  expect(r.headers.get("content-type")).toBe("text/event-stream");
  const { reader, events } = await readUntil(r, (ev) => ev.some((e) => e.type === "TOOL_CALL_START"));
  await reader.cancel();
  expect(events.some((e) => e.type === "TOOL_CALL_START")).toBe(true);
});

test("a run link to a custom config session opens with no Fleet poll first", async () => {
  const s = customRoot(true);
  const r = await get(s.port, FLEET.worker.run);
  expect(r.status).toBe(200);
  const { reader, events } = await readUntil(r, (ev) => ev.some((e) => e.type === "TOOL_CALL_START"));
  await reader.cancel();
  expect(events.some((e) => e.type === "TOOL_CALL_START")).toBe(true);
});

test("a run id outside every live root still 404s after the census retry", async () => {
  const s = customRoot(true);
  expect((await get(s.port, "0b6e1c2a-3f4d-4e5f-8a9b-0c1d2e3f4a5c")).status).toBe(404);
});

test("a failing fleet census returns 503 instead of no such run for an undiscovered run", async () => {
  const s = customRoot(true);
  const originalPgrep = readFileSync(s.pgrep, "utf8");
  writeFileSync(s.pgrep, "#!/bin/sh\nexit 2\n");
  chmodSync(s.pgrep, 0o755);
  const failed = await get(s.port, FLEET.worker.run);
  expect(failed.status).toBe(503);
  const body = await failed.text();
  expect(body).toContain("census");
  expect(body).not.toContain("no such run");
  writeFileSync(s.pgrep, originalPgrep);
  chmodSync(s.pgrep, 0o755);
  const recovered = await get(s.port, FLEET.worker.run);
  expect(recovered.status).toBe(200);
  await recovered.body?.cancel();
});

test("a degraded fleet census returns 503 for an undiscovered run while a confirmed miss stays 404", async () => {
  const s = customRoot(true);
  const cmdline = join(s.dir, "proc", String(FLEET.worker.pid), "cmdline");
  chmodSync(cmdline, 0o000);
  cleanup.push(() => chmodSync(cmdline, 0o644));
  const degraded = await get(s.port, FLEET.worker.run);
  expect(degraded.status).toBe(503);
  const body = await degraded.text();
  expect(body).toContain("degraded");
  expect(body).not.toContain("no such run");
  const nativeRun = await get(s.port, FLEET.console.run);
  expect(nativeRun.status).toBe(200);
  await nativeRun.body?.cancel();
  chmodSync(cmdline, 0o644);
  const miss = await get(s.port, "0b6e1c2a-3f4d-4e5f-8a9b-0c1d2e3f4a5d");
  expect(miss.status).toBe(404);
  expect(await miss.text()).toBe("no such run");
});

test("a custom config projects symlink escaping the root is not served on the retry either", async () => {
  const s = customRoot(true);
  const projects = join(s.config, "projects"), outside = join(s.dir, "outside");
  renameSync(projects, outside);
  symlinkSync(outside, projects);
  expect((await get(s.port, FLEET.worker.run)).status).toBe(404);
});

test("a custom config UUID colliding with the native root is ambiguous", async () => {
  const s = customRoot();
  journal(s.home, "-collision", FLEET.worker.run, "");
  await s.census();
  expect((await get(s.port, FLEET.worker.run)).status).toBe(409);
});

for (const target of ["journal", "project", "projects"]) {
  test(`a custom config ${target} symlink escaping projects is not served`, async () => {
    const s = customRoot();
    await s.census();
    const r = await get(s.port, FLEET.worker.run);
    expect(r.status).toBe(200);
    await r.body?.cancel();
    const path = join(s.config, "projects", ...(target === "projects" ? [] : ["fleet-project"]), ...(target === "journal" ? [`${FLEET.worker.run}.jsonl`] : []));
    const outside = join(s.dir, "outside");
    renameSync(path, outside);
    symlinkSync(outside, path);
    expect((await get(s.port, FLEET.worker.run)).status).toBe(404);
  });
}

for (const kind of ["relative", "empty", "dotdot", "missing-projects"]) {
  test(`a custom config ${kind} launch root registers nothing`, async () => {
    const s = customRoot();
    const config = kind === "relative" ? "custom-config" : kind === "empty" ? "" : kind === "dotdot" ? `${s.config}/../custom-config` : s.config;
    if (kind === "missing-projects") renameSync(join(s.config, "projects"), join(s.dir, "saved-projects"));
    writeFileSync(join(s.dir, "proc", String(FLEET.worker.pid), "environ"), `CLAUDE_CONFIG_DIR=${config}\0`);
    await s.census();
    if (kind === "missing-projects") renameSync(join(s.dir, "saved-projects"), join(s.config, "projects"));
    expect((await get(s.port, FLEET.worker.run)).status).toBe(404);
  });
}

test("the custom config registry drops the oldest root past 32 and deduplicates repeats", async () => {
  const api = await import("../agui/sse.ts");
  expect(typeof api.registerConfigRoot).toBe("function");
  const h = home(), configs: string[] = [];
  const run = (i: number) => `2a000000-0000-4000-8000-${String(i).padStart(12, "0")}`;
  for (let i = 0; i < 33; i++) {
    const config = join(h, `config-${i}`);
    mkdirSync(join(config, "projects", "-proj"), { recursive: true });
    writeFileSync(join(config, "projects", "-proj", `${run(i)}.jsonl`), "");
    configs.push(config);
    await api.registerConfigRoot(config);
    await api.registerConfigRoot(config);
  }
  expect(api.configRoots()).toEqual(configs.slice(1));
  expect(await resolveJournal(h, run(0))).toEqual({ status: 404 });
  expect(await resolveJournal(h, run(1))).toEqual({ path: join(configs[1], "projects", "-proj", `${run(1)}.jsonl`) });
  expect(await resolveJournal(h, run(32))).toEqual({ path: join(configs[32], "projects", "-proj", `${run(32)}.jsonl`) });
});

test("a non-GET is 405", async () => {
  const h = home();
  journal(h, "-proj", RUN, "");
  const { port } = boot(h);
  const r = await fetch(`http://127.0.0.1:${port}/api/agui/${RUN}`, { method: "POST", headers: { "X-Himmel-Token": TOKEN } });
  expect(r.status).toBe(405);
});

test("an unknown run is 404", async () => {
  const { port } = boot(home());
  expect((await get(port, RUN)).status).toBe(404);
});

test("a run present in two projects is 409", async () => {
  const h = home();
  journal(h, "-a", RUN, "");
  journal(h, "-b", RUN, "");
  const { port } = boot(h);
  expect((await get(port, RUN)).status).toBe(409);
});

test("a journal symlinked out of ~/.claude/projects is not served", async () => {
  const h = home();
  const outside = join(h, "outside.jsonl");
  writeFileSync(outside, readFileSync(join(FIX, "happy-path.jsonl")));
  mkdirSync(join(h, ".claude", "projects", "-proj"), { recursive: true });
  symlinkSync(outside, join(h, ".claude", "projects", "-proj", `${RUN}.jsonl`));
  const { port } = boot(h);
  expect((await get(port, RUN)).status).toBe(404);
});

test("a project directory symlinked out of ~/.claude/projects is not served", async () => {
  const h = home();
  mkdirSync(join(h, "elsewhere"));
  writeFileSync(join(h, "elsewhere", `${RUN}.jsonl`), readFileSync(join(FIX, "happy-path.jsonl")));
  symlinkSync(join(h, "elsewhere"), join(h, ".claude", "projects", "-linked"));
  const { port } = boot(h);
  expect((await get(port, RUN)).status).toBe(404);
});

const direct = { threadId: RUN, pollMs: 20, idleMs: 200, maxMs: 5000, redact: (v: unknown) => v, onClose: () => {} };
async function resolved(h: string): Promise<string> {
  const found = await resolveJournal(h, RUN);
  if (!("path" in found)) throw new Error(`not resolved: ${found.status}`);
  return found.path;
}

test("a journal swapped for an outside symlink after it was resolved is not streamed", async () => {
  const h = home();
  journal(h, "-proj", RUN, "");
  const p = await resolved(h);
  const outside = join(h, "outside.jsonl");
  writeFileSync(outside, readFileSync(join(FIX, "happy-path.jsonl")));
  rmSync(p);
  symlinkSync(outside, p);
  await expect(new Response(journalStream(p, direct)).text()).rejects.toThrow();
});

test("a project directory swapped for an outside symlink after it was resolved is not streamed", async () => {
  if (!existsSync("/proc/self/fd")) return;
  const h = home();
  journal(h, "-proj", RUN, "");
  const p = await resolved(h);
  mkdirSync(join(h, "elsewhere"));
  writeFileSync(join(h, "elsewhere", `${RUN}.jsonl`), readFileSync(join(FIX, "happy-path.jsonl")));
  const dir = join(h, ".claude", "projects", "-proj");
  renameSync(dir, join(h, "moved"));
  symlinkSync(join(h, "elsewhere"), dir);
  await expect(new Response(journalStream(p, direct)).text()).rejects.toThrow();
});

test("readUntil gives up on a stalled stream at its own deadline and cancels the reader", async () => {
  let cancelled = false;
  const stalled = new Response(new ReadableStream({ pull: () => new Promise<void>(() => {}), cancel: () => { cancelled = true; } }));
  const t0 = Date.now();
  const { events } = await readUntil(stalled, () => false, 100);
  expect(Date.now() - t0).toBeLessThan(1000);
  expect(events).toEqual([]);
  expect(cancelled).toBe(true);
});

test("a fixture journal streams the mapper's AG-UI events as SSE, then closes once the run ended and the file idles", async () => {
  const h = home();
  const src = join(FIX, "happy-path.jsonl");
  journal(h, "-proj", RUN, readFileSync(src, "utf8"));
  const { port } = boot(h);
  const r = await get(port, RUN);
  expect(r.status).toBe(200);
  expect(r.headers.get("content-type")).toBe("text/event-stream");
  const text = await r.text();
  expect(parse(text)).toEqual(JSON.parse(JSON.stringify(mapFile(src, { threadId: RUN }).events)));
  expect(parse(text).map((e) => e.type)).toEqual([
    "RUN_STARTED",
    "TEXT_MESSAGE_START", "TEXT_MESSAGE_CONTENT", "TEXT_MESSAGE_END",
    "TEXT_MESSAGE_START", "TEXT_MESSAGE_CONTENT", "TEXT_MESSAGE_END",
    "TOOL_CALL_START", "TOOL_CALL_ARGS", "TOOL_CALL_END",
    "TOOL_CALL_RESULT",
    "TEXT_MESSAGE_START", "TEXT_MESSAGE_CONTENT", "TEXT_MESSAGE_END",
    "RUN_FINISHED",
  ]);
});

test("lines appended to a live journal arrive as new events, a split line once complete", async () => {
  const h = home();
  const lines = readFileSync(join(FIX, "happy-path.jsonl"), "utf8").split("\n").filter(Boolean);
  const turnEnd = lines.pop()!;
  const p = journal(h, "-proj", RUN, lines.join("\n") + "\n");
  const { port } = boot(h, { aguiIdleMs: 100 });
  const r = await get(port, RUN);
  const first = await readUntil(r, (ev) => ev.some((e) => e.type === "TOOL_CALL_RESULT") && ev.at(-1)?.type === "TEXT_MESSAGE_END");
  expect(first.events.map((e) => e.type)).not.toContain("RUN_FINISHED");
  await sleep(300);
  appendFileSync(p, turnEnd.slice(0, 40));
  await sleep(100);
  appendFileSync(p, turnEnd.slice(40) + "\n");
  const dec = new TextDecoder();
  let rest = "";
  for (;;) { const { value, done } = await first.reader.read(); if (done) break; rest += dec.decode(value, { stream: true }); }
  expect(parse(rest).map((e) => e.type)).toEqual(["RUN_FINISHED"]);
});

test("the stream closes at the max duration even while the run is open", async () => {
  const h = home();
  const lines = readFileSync(join(FIX, "happy-path.jsonl"), "utf8").split("\n").filter(Boolean);
  journal(h, "-proj", RUN, lines.slice(0, -1).join("\n") + "\n");
  const { port } = boot(h, { aguiMaxMs: 400 });
  const t0 = Date.now();
  const text = await (await get(port, RUN)).text();
  expect(Date.now() - t0).toBeLessThan(4000);
  expect(parse(text).map((e) => e.type)).not.toContain("RUN_FINISHED");
});

test("a client abort ends the stream: the idle window, deferred while it streamed, fires after", async () => {
  const h = home();
  const lines = readFileSync(join(FIX, "happy-path.jsonl"), "utf8").split("\n").filter(Boolean);
  journal(h, "-proj", RUN, lines.slice(0, -1).join("\n") + "\n");
  let idled = 0;
  const s = boot(h, { idleMs: "300", onIdle: () => { idled++; } });
  const ac = new AbortController();
  const r = await get(s.port, RUN, undefined, ac.signal);
  await readUntil(r, (ev) => ev.length > 0);
  idled = 0;
  await sleep(800);
  expect(idled).toBe(0);
  ac.abort();
  await sleep(1200);
  expect(idled).toBe(1);
});

test("secret-shaped strings in the journal are redacted before they leave the server", async () => {
  const h = home();
  const canary = "ghp_" + "A1b2".repeat(8);
  const body = readFileSync(join(FIX, "happy-path.jsonl"), "utf8").replace("List the files in the repo root.", `List ${canary} files.`);
  journal(h, "-proj", RUN, body);
  const { port } = boot(h);
  const text = await (await get(port, RUN)).text();
  expect(text).toContain("List ");
  expect(text).not.toContain(canary);
});

test("a value only the keyring holds is masked in the stream", async () => {
  const h = home();
  const kr = "kr-only-" + "q7x2".repeat(2);
  const k = stubKeyring(h);
  stubKeychain(h);
  k.put("FIRECRAWL_API_KEY", kr);
  const body = readFileSync(join(FIX, "happy-path.jsonl"), "utf8").replace("List the files in the repo root.", `List ${kr} files.`);
  journal(h, "-proj", RUN, body);
  const { port } = boot(h, { env: { ...k.env, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "", HOME: h } });
  const text = await (await get(port, RUN)).text();
  expect(text).toContain("List ‹redacted› files.");
  expect(text).not.toContain(kr);
});

async function readOn(reader: ReadableStreamDefaultReader<Uint8Array>, dec: TextDecoder, sofar: string): Promise<string> {
  const { value, done } = await reader.read();
  if (done) throw new Error(`the stream ended early: ${sofar}`);
  return sofar + dec.decode(value, { stream: true });
}

function keyed(secretTool: string) {
  const h = home(), kr = "kr-only-" + "q7x2".repeat(2), k = stubKeyring(h), bin = join(h, "kbin");
  k.put("FIRECRAWL_API_KEY", kr);
  const tool = join(bin, KEYRING_TOOL);
  writeFileSync(tool, readFileSync(tool, "utf8").replace("\n", () => `\nop=$1; [ "$1" = find-generic-password ] && op=lookup\n${secretTool}\n`));
  if (process.platform === "darwin") stubKeychain(h);
  const body = readFileSync(join(FIX, "happy-path.jsonl"), "utf8").replace("List the files in the repo root.", `List ${kr} files.`);
  const path = journal(h, "-proj", RUN, body);
  const env = { ...k.env, HOME: h, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "" };
  return { h, kr, k, path, env };
}
const NOT_CURRENT = "the key list could not be read again; nothing is sent";
const lateRecord = (content: string) => JSON.stringify({ parentUuid: null, isSidechain: false, promptId: "p-late", type: "user", message: { role: "user", content },
  uuid: "u-late", timestamp: "2026-10-06T11:00:00.000Z", sessionId: "sess-happy" }) + "\n";

async function openRun(port: number) {
  const open = await get(port, RUN);
  expect(open.status).toBe(200);
  const reader = open.body!.getReader(), dec = new TextDecoder();
  let text = "";
  while (!text.includes("TOOL_CALL_START")) text = await readOn(reader, dec, text);
  return { reader, dec, text };
}

test("after a later read fails the live view sends nothing, and answers again once the list is read", async () => {
  const s = keyed('[ "$op" = lookup ] && [ -e "$KSTUB_STORE.broken" ] && { echo "the store failed" >&2; exit 1; }');
  let t = Date.now();
  const { port } = boot(s.h, { root: s.h, env: s.env, now: () => t, aguiIdleMs: 30_000 });
  const run = await openRun(port);
  writeFileSync(`${s.env.KSTUB_STORE}.broken`, "");
  t += 10_000;
  const refused = await get(port, RUN);
  expect(refused.status).toBe(503);
  expect(await refused.json()).toEqual({ error: NOT_CURRENT });
  expect((await get(port, "fleet")).status).toBe(503);
  appendFileSync(s.path, lateRecord("after-the-change"));
  let text = run.text;
  while (!text.includes("RUN_ERROR") && !text.includes("after-the-change")) text = await readOn(run.reader, run.dec, text);
  await run.reader.cancel();
  expect(parse(text).at(-1)).toEqual({ type: "RUN_ERROR", message: NOT_CURRENT });
  expect(text).not.toContain("after-the-change");
  rmSync(`${s.env.KSTUB_STORE}.broken`);
  t += 10_000;
  expect((await get(port, "fleet")).status).toBe(200);
});

test("a key changed while the list is being read again is masked in an open stream", async () => {
  const s = keyed('if [ "$op" = lookup ] && [ -e "$KSTUB_STORE.slow" ]; then rm -f "$KSTUB_STORE.slow"; sleep 2; fi');
  let t = Date.now();
  const { port } = boot(s.h, { root: s.h, env: s.env, now: () => t, aguiIdleMs: 30_000 });
  const run = await openRun(port);
  const next = "kr-next-" + "z9w4".repeat(2);
  writeFileSync(s.k.store, s.k.raw().replace(s.kr, next));
  writeFileSync(`${s.env.KSTUB_STORE}.slow`, "");
  t += 10_000;
  appendFileSync(s.path, lateRecord(`after ${next} end`));
  let text = run.text;
  while (!text.includes(" end")) text = await readOn(run.reader, run.dec, text);
  await run.reader.cancel();
  expect(text).not.toContain(next);
  expect(text).toContain("after ‹redacted› end");
});

for (const other of [false, true]) test(`an open stream sends nothing more once the key store locks${other ? ", also when another request saw it first" : ""}`, async () => {
  const s = keyed("");
  let t = Date.now();
  const { port } = boot(s.h, { root: s.h, env: s.env, now: () => t, aguiIdleMs: 30_000 });
  const run = await openRun(port);
  s.k.lock();
  t += 10_000;
  if (other) expect((await get(port, "fleet")).status).toBe(200);
  appendFileSync(s.path, lateRecord("after-the-lock"));
  let text = run.text;
  while (!text.includes("RUN_ERROR") && !text.includes("after-the-lock")) text = await readOn(run.reader, run.dec, text);
  await run.reader.cancel();
  expect(parse(text).at(-1)).toEqual({ type: "RUN_ERROR", message: NOT_CURRENT });
  expect(text).not.toContain("after-the-lock");
});

test("a stream opened on a locked store ends once the store unlocks and locks again, seen by other requests", async () => {
  const s = keyed("");
  s.k.lock();
  let t = Date.now();
  const { port } = boot(s.h, { root: s.h, env: s.env, now: () => t, aguiIdleMs: 30_000 });
  const run = await openRun(port);
  for (const turn of [s.k.unlock, s.k.lock]) {
    turn();
    t += 10_000;
    expect((await get(port, "fleet")).status).toBe(200);
  }
  appendFileSync(s.path, lateRecord("after-the-relock"));
  let text = run.text;
  while (!text.includes("RUN_ERROR") && !text.includes("after-the-relock")) text = await readOn(run.reader, run.dec, text);
  await run.reader.cancel();
  expect(parse(text).at(-1)).toEqual({ type: "RUN_ERROR", message: NOT_CURRENT });
  expect(text).not.toContain("after-the-relock");
});

test("a new live view waits for a slow later read before it sends", async () => {
  const s = keyed('if [ "$op" = lookup ] && [ -e "$KSTUB_STORE.slow" ]; then rm -f "$KSTUB_STORE.slow"; sleep 2; fi');
  let t = Date.now();
  const { port } = boot(s.h, { root: s.h, env: s.env, now: () => t });
  await (await get(port, RUN)).text();
  const next = "kr-next-" + "z9w4".repeat(2);
  writeFileSync(s.k.store, s.k.raw().replace(s.kr, next));
  writeFileSync(s.path, readFileSync(s.path, "utf8").replace(s.kr, next));
  writeFileSync(`${s.env.KSTUB_STORE}.slow`, "");
  t += 10_000;
  const text = await (await get(port, RUN)).text();
  expect(text).not.toContain(next);
  expect(text).toContain("List ‹redacted› files.");
});

test("a machine with no keyring: the live view answers and nothing is called unread", async () => {
  const s = keyed("");
  writeFileSync(join(s.h, "kbin", "busctl"), "#!/bin/sh\nexit 1\n");
  rmSync(join(s.h, "Library", "Keychains", "login.keychain-db"), { force: true });
  const { port } = boot(s.h, { root: s.h, env: s.env });
  const r = await get(port, RUN);
  expect(r.status).toBe(200);
  expect(r.headers.get("x-himmel-key-store")).toBe("read");
  expect(parse(await r.text()).at(-1)?.type).toBe("RUN_FINISHED");
});

test("a keyring that is there but fails its check is called unread, not absent", async () => {
  const s = keyed("");
  writeFileSync(join(s.h, "kbin", "busctl"), '#!/bin/sh\ncase "$*" in *list) echo "org.freedesktop.secrets 1 x";; *) exit 1;; esac\n');
  writeFileSync(join(s.h, "kbin", "security"), "#!/bin/sh\nexit 51\n", { mode: 0o755 });
  const { port } = boot(s.h, { root: s.h, env: s.env });
  const r = await get(port, RUN);
  expect(r.status).toBe(200);
  expect(r.headers.get("x-himmel-key-store")).toBe("unread");
});

test("a keyring value holding a quote and a backslash is masked in a tool call's arguments", async () => {
  const h = home();
  const kr = 'kr"only\\q7x2';
  const k = stubKeyring(h);
  stubKeychain(h);
  k.put("FIRECRAWL_API_KEY", kr);
  const body = readFileSync(join(FIX, "happy-path.jsonl"), "utf8").replace('"command":"ls"', `"command":${JSON.stringify("echo " + kr)}`);
  journal(h, "-proj", RUN, body);
  const { port } = boot(h, { env: { ...k.env, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "", HOME: h } });
  const text = await (await get(port, RUN)).text();
  const args = parse(text).find((e) => e.type === "TOOL_CALL_ARGS" && (e as any).toolCallId === "toolu_ls") as any;
  expect(JSON.parse(args.delta).command).toBe("echo ‹redacted›");
  expect(text).not.toContain("q7x2");
});

test.each(process.platform === "darwin" ? ["credentials file"] : ["keyring", "credentials file"])("a %s value on two lines is masked whole and line by line", async (from) => {
  const h = home(), creds = join(h, "creds");
  const lines = ["kr-first-q7x2", "kr-second-q7x2"], kr = lines.join("\n");
  const k = stubKeyring(h);
  stubKeychain(h);
  mkdirSync(creds);
  if (from === "keyring") k.put("FIRECRAWL_API_KEY", kr);
  else writeFileSync(join(creds, "FIRECRAWL_API_KEY"), kr);
  const body = readFileSync(join(FIX, "happy-path.jsonl"), "utf8").replace("List the files in the repo root.", `List ${lines[1]} files.`)
    .replace('"command":"ls"', `"command":${JSON.stringify("echo " + kr)}`);
  journal(h, "-proj", RUN, body);
  const { port } = boot(h, { env: { ...k.env, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "", CREDENTIALS_DIRECTORY: creds, HOME: h } });
  const text = await (await get(port, RUN)).text();
  const args = parse(text).find((e) => e.type === "TOOL_CALL_ARGS" && (e as any).toolCallId === "toolu_ls") as any;
  expect(JSON.parse(args.delta).command).toBe("echo ‹redacted›");
  expect(text).toContain("List ‹redacted› files.");
  expect(text).not.toContain("q7x2");
});

test("a Keychain value printed as hex is masked decoded, line by line and as hex, and a real hex secret stays masked", async () => {
  const h = home(), k = stubKeyring(h), bin = join(h, "kbin"), chains = join(h, "Library", "Keychains");
  const lines = ["kc-first-q7x2", "kc-second-q7x2"], kr = lines.join("\n"), hex = Buffer.from(kr).toString("hex"), real = "9f86d081884c7d65";
  mkdirSync(chains, { recursive: true });
  writeFileSync(join(chains, "login.keychain-db"), "");
  writeFileSync(join(bin, "uname"), "#!/bin/sh\necho Darwin\n", { mode: 0o755 });
  writeFileSync(join(bin, "security"), `#!/bin/sh\ncase "$*" in\n  show-keychain-info*|dump-keychain*) exit 0 ;;\n  "find-generic-password -s himmel -a FIRECRAWL_API_KEY -w "*) echo ${hex} ;;\n  "find-generic-password -s himmel -a JIRA_API_TOKEN -w "*) echo ${real} ;;\n  *) exit 44 ;;\nesac\n`, { mode: 0o755 });
  const body = readFileSync(join(FIX, "happy-path.jsonl"), "utf8").replace("List the files in the repo root.", `List ${lines[1]} then ${hex} then ${real} files.`)
    .replace('"command":"ls"', `"command":${JSON.stringify("echo " + kr)}`);
  journal(h, "-proj", RUN, body);
  const { port } = boot(h, { env: { ...k.env, HIMMEL_SECRETS_KEYRING: "", FIRECRAWL_API_KEY: "", JIRA_API_TOKEN: "", HOME: h } });
  const text = await (await get(port, RUN)).text();
  const args = parse(text).find((e) => e.type === "TOOL_CALL_ARGS" && (e as any).toolCallId === "toolu_ls") as any;
  expect(JSON.parse(args.delta).command).toBe("echo ‹redacted›");
  expect(text).toContain("List ‹redacted› then ‹redacted› then ‹redacted› files.");
  for (const shown of ["q7x2", hex, real]) expect(text).not.toContain(shown);
});

test("a server env secret holding a quote, a backslash and a newline is masked in a tool call's arguments", async () => {
  const h = home();
  const kr = 'kr"only\\q7x2\nq7x2-tail';
  const body = readFileSync(join(FIX, "happy-path.jsonl"), "utf8").replace('"command":"ls"', `"command":${JSON.stringify("echo " + kr)}`);
  journal(h, "-proj", RUN, body);
  const { port } = boot(h, { env: { HIMMEL_TEST_SECRET: kr } });
  const text = await (await get(port, RUN)).text();
  const args = parse(text).find((e) => e.type === "TOOL_CALL_ARGS" && (e as any).toolCallId === "toolu_ls") as any;
  expect(JSON.parse(args.delta).command).toBe("echo ‹redacted›");
  expect(text).not.toContain("q7x2");
});

test("the mapper masks a tool call's argument holding a quote, a backslash and a newline as a parsed value", () => {
  const kr = 'kr"only\\q7x2\nq7x2-tail';
  const line = JSON.stringify({ type: "assistant", uuid: "a-1", timestamp: "2026-10-06T10:00:00.000Z", sessionId: "s",
    message: { id: "m1", role: "assistant", content: [{ type: "tool_use", id: "toolu_x", name: "Bash", input: { command: "echo " + kr, nested: [kr] } }] } });
  const redact = (v: unknown) => (typeof v === "string" ? v.split(kr).join("‹redacted›") : v);
  const args = mapJournal(line + "\n", { threadId: RUN, redact }).events.find((e) => e.type === "TOOL_CALL_ARGS") as any;
  expect(JSON.parse(args.delta)).toEqual({ command: "echo ‹redacted›", nested: ["‹redacted›"] });
  expect(args.delta).not.toContain("q7x2");
});

test("the mapper keeps the non-string arguments of a tool call as they are", () => {
  const line = JSON.stringify({ type: "assistant", uuid: "a-1", timestamp: "2026-10-06T10:00:00.000Z", sessionId: "s",
    message: { id: "m1", role: "assistant", content: [{ type: "tool_use", id: "toolu_x", name: "Bash", input: { command: "echo kr", timeout: 5, flag: true, none: null } }] } });
  const redact = (v: unknown) => (typeof v === "string" ? v.split("kr").join("‹redacted›") : v);
  const args = mapJournal(line + "\n", { threadId: RUN, redact }).events.find((e) => e.type === "TOOL_CALL_ARGS") as any;
  expect(JSON.parse(args.delta)).toEqual({ command: "echo ‹redacted›", timeout: 5, flag: true, none: null });
});

test("a long branch name with no slash keeps its name when the mapper masks the prompt", () => {
  const branch = "fixhimmel8907agentnamestreammaskedlongbranch";
  const line = JSON.stringify({ type: "user", uuid: "u1", sessionId: "s", timestamp: "2026-10-06T10:00:00.000Z", gitBranch: branch, message: { role: "user", content: "hello" } });
  const redact = (v: unknown) => (typeof v === "string" && /\w{32,}/.test(v) ? "‹redacted›" : v);
  const ev = mapJournal(line + "\n", { threadId: RUN, redact }).events.find((e: any) => e.agent?.id === "main") as any;
  expect(ev.agent.name).toBe(branch);
});

test.each([
  ["straddles column 40 of the prompt", "x".repeat(30) + " {kr} tail", "kr-only-q7x2q7x2"],
  ["holds a tab", "see {kr} here", "kr-tab\tq7x2"],
])("a keyring-style value that %s is masked in the agent name", async (_n, tmpl, kr) => {
  const h = home();
  const body = readFileSync(join(FIX, "happy-path.jsonl"), "utf8").replace("List the files in the repo root.", JSON.stringify(tmpl.replace("{kr}", kr)).slice(1, -1));
  journal(h, "-proj", RUN, body);
  const { port } = boot(h, { env: { HIMMEL_TEST_SECRET: kr } });
  const text = await (await get(port, RUN)).text();
  expect(parse(text).some((e: any) => e.agent?.id === "main" && String(e.agent.name).includes("‹redacted"))).toBe(true);
  expect(text).not.toContain("q7x2");
  expect(text).not.toContain("kr-o");
  expect(text).not.toContain("kr-tab");
});

test("a server env secret holding a tab and a carriage return is masked in a tool call's arguments", async () => {
  const h = home();
  const kr = "kr\tonly\rq7x2";
  const body = readFileSync(join(FIX, "happy-path.jsonl"), "utf8").replace('"command":"ls"', `"command":${JSON.stringify("echo " + kr)}`);
  journal(h, "-proj", RUN, body);
  const { port } = boot(h, { env: { HIMMEL_TEST_SECRET: kr } });
  const text = await (await get(port, RUN)).text();
  const args = parse(text).find((e) => e.type === "TOOL_CALL_ARGS" && (e as any).toolCallId === "toolu_ls") as any;
  expect(JSON.parse(args.delta).command).toBe("echo ‹redacted›");
  expect(text).not.toContain("q7x2");
});

test("a secret that is an object key of a tool call's input is masked", async () => {
  const h = home();
  const kr = 'kr"key\\q7x2\nq7x2-tail';
  const body = readFileSync(join(FIX, "happy-path.jsonl"), "utf8").replace('"command":"ls"', `${JSON.stringify(kr)}:1,"command":"ls"`);
  journal(h, "-proj", RUN, body);
  const { port } = boot(h, { env: { HIMMEL_TEST_SECRET: kr } });
  const text = await (await get(port, RUN)).text();
  expect(text).not.toContain("q7x2");
});

function splitAgents(): { mainBody: string; subBody: string } {
  const lines = readFileSync(join(FIX, "agents.jsonl"), "utf8").split("\n").filter(Boolean);
  const side = (l: string) => JSON.parse(l).isSidechain === true;
  return { mainBody: lines.filter((l) => !side(l)).join("\n") + "\n", subBody: lines.filter(side).join("\n") + "\n" };
}
function subagentFile(h: string, body: string, name = "agent-a1b2c3.jsonl"): string {
  const dir = join(h, ".claude", "projects", "-proj", RUN, "subagents");
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, name), body);
  return join(dir, name);
}

test("subagent transcripts merge into the stream in timestamp order, attributed to the subagent", async () => {
  const h = home();
  const { mainBody, subBody } = splitAgents();
  journal(h, "-proj", RUN, mainBody);
  subagentFile(h, subBody);
  const { port } = boot(h);
  const events = parse(await (await get(port, RUN)).text());
  expect(events).toEqual(JSON.parse(JSON.stringify(mapFile(join(FIX, "agents.jsonl"), { threadId: RUN }).events)));
  const read = events.find((e) => e.type === "TOOL_CALL_START" && e.toolCallId === "toolu_s1") as any;
  expect(read.agent).toMatchObject({ id: "a1b2c3", name: "Review the diff", role: "critic" });
});

test("a subagent transcript appended while streaming arrives live", async () => {
  const h = home();
  const { mainBody, subBody } = splitAgents();
  const lines = mainBody.split("\n").filter(Boolean);
  journal(h, "-proj", RUN, lines.slice(0, 5).join("\n") + "\n");
  const { port } = boot(h, { aguiIdleMs: 100 });
  const r = await get(port, RUN);
  const first = await readUntil(r, (ev) => ev.some((e) => e.type === "TOOL_CALL_START" && e.toolCallId === "toolu_suite"));
  await sleep(200);
  subagentFile(h, subBody);
  const more = await readUntil({ body: { getReader: () => first.reader } } as any, (ev) => ev.some((e) => e.type === "TOOL_CALL_START" && e.toolCallId === "toolu_s1"));
  expect((more.events.find((e) => e.type === "TOOL_CALL_START") as any).agent.id).toBe("a1b2c3");
  await first.reader.cancel();
});

test("a subagent file symlinked out of the session directory is not followed", async () => {
  const h = home();
  const { mainBody, subBody } = splitAgents();
  journal(h, "-proj", RUN, mainBody);
  mkdirSync(join(h, "elsewhere"));
  writeFileSync(join(h, "elsewhere", "agent-zz.jsonl"), subBody);
  mkdirSync(join(h, ".claude", "projects", "-proj", RUN, "subagents"), { recursive: true });
  symlinkSync(join(h, "elsewhere", "agent-zz.jsonl"), join(h, ".claude", "projects", "-proj", RUN, "subagents", "agent-zz.jsonl"));
  const { port } = boot(h);
  const events = parse(await (await get(port, RUN)).text());
  expect(events.some((e) => (e as any).toolCallId === "toolu_s1")).toBe(false);
});

test("a subagent transcript longer than one read chunk still lands before the journal's later lines", async () => {
  const h = home();
  const { mainBody, subBody } = splitAgents();
  const filler = Array.from({ length: 1600 }, (_, i) => JSON.stringify({
    type: "assistant", isSidechain: true, agentId: "a1b2c3", uuid: `f-${i}`, sessionId: "sess-agents",
    timestamp: `2026-10-06T12:00:02.${String(500 + Math.floor(i / 4)).padStart(3, "0")}Z`,
    message: { id: `mf-${i}`, role: "assistant", model: "claude-sonnet-5-5", content: [{ type: "text", text: "x".repeat(220) }] },
  })).join("\n") + "\n";
  journal(h, "-proj", RUN, mainBody);
  subagentFile(h, subBody + filler);
  const { port } = boot(h);
  const events = parse(await (await get(port, RUN)).text());
  const runs = events.filter((e) => String(e.type).startsWith("RUN_"));
  expect(runs.map((e) => e.type)).toEqual(["RUN_STARTED", "RUN_FINISHED"]);
  const lastFiller = events.findLastIndex((e) => e.messageId === "f-1599");
  const agentResult = events.findIndex((e) => e.type === "TOOL_CALL_RESULT" && e.toolCallId === "toolu_agent");
  expect(lastFiller).toBeGreaterThan(-1);
  expect(lastFiller).toBeLessThan(agentResult);
});

test("a backwards timestamp within one transcript is emitted once, in file order, with one warning", async () => {
  const h = home();
  const rec = (text: string, ts: string) => JSON.stringify({
    type: "assistant", isSidechain: false, uuid: `u-${text}`, sessionId: "sess-back", timestamp: ts,
    message: { id: `msg_${text}`, role: "assistant", model: "claude-opus-5-5", content: [{ type: "text", text }] },
  });
  const p = journal(h, "-proj", RUN, [
    rec("one", "2026-10-06T10:00:01.000Z"),
    rec("two", "2026-10-06T10:00:04.000Z"),
    rec("three", "2026-10-06T10:00:02.000Z"),
    rec("four", "2026-10-06T10:00:05.000Z"),
    rec("five", "2026-10-06T10:00:03.000Z"),
  ].join("\n") + "\n");
  const warn = console.warn;
  const warned: string[] = [];
  console.warn = (...a: unknown[]) => { warned.push(a.join(" ")); };
  let events: Record<string, unknown>[];
  try { events = parse(await new Response(journalStream(p, { ...direct, maxMs: 800 })).text()); } finally { console.warn = warn; }
  const texts = events.filter((e) => e.type === "TEXT_MESSAGE_CONTENT").map((e) => e.delta);
  expect(texts).toEqual(["one", "two", "three", "four", "five"]);
  expect(warned.length).toBe(1);
});

test("an unreadable subagent transcript is dropped; the journal still streams to its end", async () => {
  const h = home();
  const { mainBody, subBody } = splitAgents();
  journal(h, "-proj", RUN, mainBody);
  chmodSync(subagentFile(h, subBody), 0o000);
  const { port } = boot(h);
  const events = parse(await (await get(port, RUN)).text());
  expect(events.at(-1)?.type).toBe("RUN_FINISHED");
  expect(events.some((e) => e.toolCallId === "toolu_push")).toBe(true);
  expect(events.some((e) => e.toolCallId === "toolu_s1")).toBe(false);
});

test("a half-written subagent line holds the journal's newer lines until it completes", async () => {
  const h = home();
  const { mainBody, subBody } = splitAgents();
  const mainLines = mainBody.split("\n").filter(Boolean);
  const subLines = subBody.split("\n").filter(Boolean);
  const p = journal(h, "-proj", RUN, mainLines.slice(0, 5).join("\n") + "\n");
  const sub = subagentFile(h, subLines[0].slice(0, 60));
  const stream = journalStream(p, { threadId: RUN, pollMs: 20, idleMs: 300, maxMs: 5000, redact: (v) => v, onClose: () => {} });
  setTimeout(() => appendFileSync(p, mainLines.slice(5).join("\n") + "\n"), 150);
  setTimeout(() => appendFileSync(sub, subLines[0].slice(60) + "\n" + subLines.slice(1).join("\n") + "\n"), 300);
  const events = parse(await new Response(stream).text());
  const brief = events.findIndex((e) => e.type === "TEXT_MESSAGE_START" && (e as any).agent?.id === "a1b2c3");
  const finished = events.findIndex((e) => e.type === "RUN_FINISHED");
  expect(brief).toBeGreaterThan(-1);
  expect(brief).toBeLessThan(finished);
  expect(events.filter((e) => e.type === "RUN_STARTED").length).toBe(1);
});

test("at most 64 subagent transcripts are followed, beside the journal", async () => {
  const h = home();
  const { mainBody } = splitAgents();
  journal(h, "-proj", RUN, mainBody);
  for (let i = 0; i < 70; i++) {
    const id = `s${String(i).padStart(2, "0")}`;
    subagentFile(h, JSON.stringify({ type: "assistant", isSidechain: true, agentId: id, uuid: `x-${id}`, sessionId: "sess-agents",
      timestamp: "2026-10-06T12:00:01.300Z", message: { id: `m-${id}`, role: "assistant", content: [{ type: "text", text: "hi" }] } }) + "\n", `agent-${id}.jsonl`);
  }
  const { port } = boot(h);
  const events = parse(await (await get(port, RUN)).text());
  const ids = new Set(events.filter((e) => e.type === "TEXT_MESSAGE_START").map((e) => (e as any).agent?.id).filter((id) => /^s\d\d$/.test(id)));
  expect(ids.size).toBe(64);
});

test("a subagent's name, model and kind come from free-form Agent input: they pass the redactor", async () => {
  const h = home();
  const canary = "ghp_" + "A1b2".repeat(8);
  const canary2 = "ghp_" + "C3d4".repeat(8);
  journal(h, "-proj", RUN, readFileSync(join(FIX, "agents.jsonl"), "utf8")
    .replace('"description":"Review the diff"', `"description":"Review ${canary}"`)
    .replace('"subagent_type":"code-critic"', `"subagent_type":"critic-${canary2}"`));
  const { port } = boot(h);
  const text = await (await get(port, RUN)).text();
  expect(text).not.toContain(canary);
  expect(text).not.toContain(canary2);
  const read = parse(text).find((e) => e.type === "TOOL_CALL_START" && e.toolCallId === "toolu_s1") as any;
  expect(read.agent).toMatchObject({ id: "a1b2c3", role: "critic" });
});

test("a long agent name is an identifier, not a secret: it is not redacted", async () => {
  const h = home();
  const name = "ACME-4669-N1363-agui-agent-design-and-more";
  journal(h, "-proj", RUN, readFileSync(join(FIX, "agents.jsonl"), "utf8").replace("ACME-4669-roadmap-console", name));
  const { port } = boot(h);
  const events = parse(await (await get(port, RUN)).text());
  expect((events.find((e) => e.type === "TOOL_CALL_START") as any).agent).toMatchObject({ name, role: "worker" });
});

test("a cancel that lands while the journal is still opening closes the handle once it opens", async () => {
  if (!existsSync("/proc/self/fd")) return;
  const h = home();
  const p = journal(h, "-proj", RUN, readFileSync(join(FIX, "happy-path.jsonl"), "utf8"));
  const fds = () => readdirSync("/proc/self/fd").length;
  const before = fds();
  for (let i = 0; i < 20; i++) {
    const reader = journalStream(p, { threadId: RUN, pollMs: 20, idleMs: 200, maxMs: 10_000, redact: (v) => v, onClose: () => {} }).getReader();
    await Promise.resolve();
    await reader.cancel();
  }
  await sleep(200);
  expect(fds() - before).toBeLessThan(5);
});

test("the max duration releases the stream even when the client stops reading", async () => {
  const h = home();
  const line = (i: number) => JSON.stringify({ type: "assistant", uuid: `a-${i}`, sessionId: "s", timestamp: "2026-10-06T10:00:00.000Z",
    message: { id: `msg_${i}`, role: "assistant", content: [{ type: "text", text: "x".repeat(1000) }] } });
  const p = journal(h, "-proj", RUN, Array.from({ length: 1200 }, (_, i) => line(i)).join("\n") + "\n");
  let closed = 0;
  const reader = journalStream(p, { threadId: RUN, pollMs: 20, idleMs: 60_000, maxMs: 150, redact: (v) => v, onClose: () => { closed++; } }).getReader();
  await reader.read();
  await sleep(500);
  expect(closed).toBe(1);
});
