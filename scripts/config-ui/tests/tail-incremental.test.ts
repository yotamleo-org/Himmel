// Promise: a steady config-ui reads only the bytes a journal gained, restarts cleanly on rotation, and never respawns fleet.sh for a T3 WAL tick or an idle server
import { test, expect, afterEach } from "bun:test";
import { appendFileSync, chmodSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, truncateSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fold, foldStats, newTail, resetFolds, tailRead } from "../agui/fleet";
import { startServer } from "../server";

const TOKEN = "t".repeat(64);
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); resetFolds(); });
const tmp = (p: string) => {
  const d = mkdtempSync(join(tmpdir(), p));
  cleanups.push(() => rmSync(d, { recursive: true, force: true }));
  return d;
};
const turn = (id: string, ts: string) => JSON.stringify({ type: "assistant", timestamp: ts, message: { id, role: "assistant", usage: { input_tokens: 1, output_tokens: 2 } } }) + "\n";

test("an append reads only the new bytes", async () => {
  const f = join(tmp("tail-"), "j.jsonl");
  writeFileSync(f, "aaa\nbbb\n");
  const st = newTail();
  expect((await tailRead(f, st))!.lines).toEqual(["aaa", "bbb"]);
  appendFileSync(f, "cc\n");
  const got = (await tailRead(f, st))!;
  expect(got.lines).toEqual(["cc"]);
  expect(got.bytes).toBe(3);
  expect((await tailRead(f, st))!.bytes).toBe(0);
});

test("a truncated file restarts at offset 0", async () => {
  const f = join(tmp("tail-"), "j.jsonl");
  writeFileSync(f, "one\ntwo\nthree\n");
  const st = newTail();
  await tailRead(f, st);
  truncateSync(f, 0);
  appendFileSync(f, "new\n");
  const got = (await tailRead(f, st))!;
  expect(got.reset).toBe(true);
  expect(got.lines).toEqual(["new"]);
});

test("a rotated file (new inode, same or larger size) restarts at offset 0", async () => {
  const d = tmp("tail-"), f = join(d, "j.jsonl");
  writeFileSync(f, "old1\n");
  const st = newTail();
  await tailRead(f, st);
  writeFileSync(join(d, "next"), "fresh-a\nfresh-b\nfresh-c\n");
  renameSync(join(d, "next"), f);
  const got = (await tailRead(f, st))!;
  expect(got.reset).toBe(true);
  expect(got.lines).toEqual(["fresh-a", "fresh-b", "fresh-c"]);
});

test("a partial trailing line waits for its newline, also across a multibyte split", async () => {
  const f = join(tmp("tail-"), "j.jsonl");
  const line = Buffer.from('{"k":"é"}\n');
  writeFileSync(f, Buffer.concat([Buffer.from("full\n"), line.subarray(0, 7)]));
  const st = newTail();
  expect((await tailRead(f, st))!.lines).toEqual(["full"]);
  appendFileSync(f, line.subarray(7));
  expect((await tailRead(f, st))!.lines).toEqual(['{"k":"é"}']);
});

test("fold reads only appended bytes and matches a from-scratch fold", async () => {
  const f = join(tmp("fold-"), "s.jsonl");
  writeFileSync(f, turn("m1", "2026-01-01T00:00:01Z") + turn("m2", "2026-01-01T00:00:02Z"));
  expect((await fold(f)).tally?.calls).toBe(2);
  const before = foldStats.bytes;
  const add = turn("m3", "2026-01-01T00:00:03Z");
  appendFileSync(f, add);
  const inc = await fold(f);
  expect(foldStats.bytes - before).toBe(Buffer.byteLength(add));
  expect(inc.tally?.calls).toBe(3);
  resetFolds();
  expect((await fold(f)).tally).toEqual(inc.tally);
});

test("fold buffers a half-written JSON line and counts it once it completes", async () => {
  const f = join(tmp("fold-"), "s.jsonl");
  const full = turn("m2", "2026-01-01T00:00:02Z");
  writeFileSync(f, turn("m1", "2026-01-01T00:00:01Z") + full.slice(0, 40));
  expect((await fold(f)).tally?.calls).toBe(1);
  appendFileSync(f, full.slice(40));
  expect((await fold(f)).tally?.calls).toBe(2);
});

test("two overlapping folds of one journal count each turn once", async () => {
  const f = join(tmp("fold-"), "s.jsonl");
  writeFileSync(f, turn("m1", "2026-01-01T00:00:01Z"));
  await fold(f);
  appendFileSync(f, turn("m2", "2026-01-01T00:00:02Z") + turn("m3", "2026-01-01T00:00:03Z"));
  const [a, b] = await Promise.all([fold(f), fold(f)]);
  expect(a.tally?.calls).toBe(3);
  expect(b.tally?.calls).toBe(3);
  appendFileSync(f, turn("m4", "2026-01-01T00:00:04Z"));
  expect((await fold(f)).tally?.calls).toBe(4);
});

test("fold starts clean when the journal is truncated or replaced", async () => {
  const d = tmp("fold-"), f = join(d, "s.jsonl");
  writeFileSync(f, turn("m1", "2026-01-01T00:00:01Z") + turn("m2", "2026-01-01T00:00:02Z"));
  expect((await fold(f)).tally?.calls).toBe(2);
  writeFileSync(join(d, "n"), turn("x1", "2026-01-02T00:00:00Z"));
  renameSync(join(d, "n"), f);
  const out = await fold(f);
  expect(out.tally?.calls).toBe(1);
});

test("a fold over the retention cap keeps its state and reads only what was appended", async () => {
  const f = join(tmp("fold-"), "s.jsonl");
  writeFileSync(f, "");
  const big = Buffer.from(JSON.stringify({ type: "assistant", timestamp: "2026-01-01T00:00:01Z", pad: "x".repeat(65 * 1024 * 1024), message: { id: "mbig", role: "assistant", usage: { input_tokens: 1, output_tokens: 2 } } }) + "\n");
  let data = big;
  const seam = async (_p: string, from: number) => ({ ino: 1, size: data.length, chunk: from < data.length ? data.subarray(from) : Buffer.alloc(0) });
  expect((await fold(f, seam)).tally?.calls).toBe(1);
  const afterFirst = foldStats.bytes;
  expect((await fold(f, seam)).tally?.calls).toBe(1);
  expect(foldStats.bytes - afterFirst).toBe(0);
  data = Buffer.concat([data, Buffer.from(turn("m2", "2026-01-01T00:00:02Z"))]);
  expect((await fold(f, seam)).tally?.calls).toBe(2);
  expect(foldStats.bytes - afterFirst).toBe(Buffer.byteLength(turn("m2", "2026-01-01T00:00:02Z")));
  data = Buffer.concat([data, Buffer.from(turn("m3", "2026-01-01T00:00:00Z"))]);
  expect((await fold(f, seam)).tally?.calls).toBe(3);
});

async function station(opts: { fleetMaxAgeMs: number }) {
  const dir = tmp("cfgui-tail-");
  const home = join(dir, "home"), handovers = join(dir, "handovers"), spawns = join(dir, "spawns");
  const userdata = join(home, ".t3", "userdata");
  for (const d of [join(home, ".claude", "sessions"), handovers, userdata]) mkdirSync(d, { recursive: true });
  const wal = join(userdata, "statev2.sqlite-wal");
  writeFileSync(join(userdata, "statev2.sqlite"), "");
  writeFileSync(wal, "w");
  const script = join(dir, "fleet.sh");
  writeFileSync(script, `#!/bin/sh\necho x >> '${spawns}'\necho '{"census":"ok","sessions":[]}'\n`);
  chmodSync(script, 0o755);
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: dir, fleetScript: script, fleetTtlMs: 0, fleetMaxAgeMs: opts.fleetMaxAgeMs,
    env: { PATH: process.env.PATH, HOME: home, HANDOVER_DIR: handovers, CONFIG_UI_IDLE_MS: "60000", HIMMEL_SECRETS_KEYRING: "off", HIMMEL_FLEET_BUS_WAIT_MS: "5000" } });
  cleanups.push(() => s.stop());
  const get = () => fetch(`http://127.0.0.1:${s.port}/api/agui/fleet`, { headers: { "X-Himmel-Token": TOKEN } }).then((r) => r.text());
  const count = () => { try { return readFileSync(spawns, "utf8").split("\n").filter(Boolean).length; } catch { return 0; } };
  return { wal, get, count };
}

test("a T3 WAL mtime tick does not respawn fleet.sh", async () => {
  const st = await station({ fleetMaxAgeMs: 60_000 });
  await st.get();
  expect(st.count()).toBe(1);
  for (let i = 0; i < 4; i++) {
    const t = new Date(Date.now() + (i + 1) * 5000);
    writeFileSync(st.wal, "w"); utimesSync(st.wal, t, t);

    await st.get();
  }
  expect(st.count()).toBe(1);
});

test("fleet.sh walks the handover root once and still lists routes, manifests and console docs", () => {
  const d = tmp("fleetsh-"), root = join(d, "h"), bin = join(d, "bin"), log = join(d, "finds");
  mkdirSync(join(root, "a"), { recursive: true });
  mkdirSync(bin);
  for (const f of ["a/cloud-route.jsonl", "a/y.fleet.json", "a/x-chief.md", "a/z-console.md", "a/other.md"]) writeFileSync(join(root, f), "");
  writeFileSync(join(bin, "find"), `#!/bin/sh\necho x >> '${log}'\nexec '${Bun.which("find")}' "$@"\n`);
  chmodSync(join(bin, "find"), 0o755);
  const r = Bun.spawnSync(["bash", join(import.meta.dir, "..", "fleet.sh")], { env: { PATH: `${bin}:${process.env.PATH}`, HOME: d, HANDOVER_DIR: root }, stdout: "pipe", stderr: "pipe" });
  expect([r.exitCode, r.stderr.toString()]).toEqual([0, expect.any(String)]);
  const out = JSON.parse(r.stdout.toString());
  expect(out.cloudRoutes).toEqual([join(root, "a/cloud-route.jsonl")]);
  expect(out.manifests).toEqual([join(root, "a/y.fleet.json")]);
  expect(out.consoleDocs.sort()).toEqual([join(root, "a/x-chief.md"), join(root, "a/z-console.md")]);
  expect(readFileSync(log, "utf8").split("\n").filter(Boolean).length).toBe(1);
});

test("with no client connected nothing respawns fleet.sh", async () => {
  const st = await station({ fleetMaxAgeMs: 60_000 });
  await st.get();
  const before = st.count();
  writeFileSync(st.wal, "w"); utimesSync(st.wal, new Date(Date.now() + 9000), new Date(Date.now() + 9000));
  await sleep(700);
  expect(st.count()).toBe(before);
});
