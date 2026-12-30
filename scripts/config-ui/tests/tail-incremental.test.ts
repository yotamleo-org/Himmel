// Promise: a steady config-ui reads only the bytes a journal gained, restarts cleanly on rotation, and never respawns fleet.sh for a T3 WAL tick or an idle server
import { test, expect, afterEach } from "bun:test";
import { appendFileSync, chmodSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, truncateSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fold, foldStats, newTail, readFleet, realFs, realTail, resetFolds, tailRead } from "../agui/fleet";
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

test("an unfinished line survives a reader reusing the same buffer", async () => {
  const st = newTail(), chunk = Buffer.from("abc");
  const read = async () => ({ ino: 1, size: 6, chunk });
  expect((await tailRead("j", st, read))!.lines).toEqual([]);
  chunk.write("de\n");
  expect((await tailRead("j", st, read))!.lines).toEqual(["abcde"]);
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

const stamp = (minute: number) => new Date(Date.UTC(2026, 0, 1, 0, minute)).toISOString();
const said = (id: string, minute: number) => JSON.stringify({ type: "assistant", timestamp: stamp(minute), uuid: `u-${id}`, message: { id, role: "assistant", content: [{ type: "text", text: `${id} ${"y".repeat(5000)}` }], usage: { input_tokens: 1, output_tokens: 2 } } }) + "\n";
const herd = (n: number) => {
  const d = tmp("herd-");
  const files = Array.from({ length: n }, (_, i) => join(d, `s${i}.jsonl`));
  files.forEach((f, i) => writeFileSync(f, said(`a${i}`, i) + said(`b${i}`, i)));
  return files;
};
const taken = async (run: () => Promise<unknown>) => { const at = foldStats.bytes; await run(); return foldStats.bytes - at; };
const weigh = async (f: string) => {
  resetFolds();
  await fold(f);
  const full = foldStats.held;
  resetFolds();
  await fold(f, realTail, 0);
  const lean = foldStats.held;
  resetFolds();
  return { full, lean };
};

test("replacing a published tool does not change the next fold", async () => {
  const f = join(tmp("fold-"), "j.jsonl");
  writeFileSync(f, JSON.stringify({ type: "assistant", timestamp: stamp(1), message: {
    role: "assistant", content: [{ type: "tool_use", id: "tool", name: "Bash", input: { command: "pwd" } }],
  } }) + "\n");
  const { view } = await fold(f);
  expect(view.tools.tool.name).toBe("Bash");
  view.tools.tool = { ...view.tools.tool, name: "changed" };
  appendFileSync(f, said("later", 2));
  expect((await fold(f)).view.tools.tool.name).toBe("Bash");
});

test("a large fold keeps duplicate IDs and pending tools across idle and growing reads", async () => {
  const f = join(tmp("fold-"), "j.jsonl"), timestamp = "2026-01-01T00:00:00Z";
  const call = (n: number) => JSON.stringify({ type: "assistant", uuid: "a" + n, timestamp, message: {
    role: "assistant", id: "m" + n, usage: { input_tokens: 1 }, content: [
      { type: "text", text: "go" }, { type: "tool_use", id: "t" + n, name: "Bash", input: { command: "pwd" } },
    ],
  } }) + "\n";
  writeFileSync(f, Array.from({ length: 1600 }, (_, i) => call(i)).join(""));
  const first = await fold(f);
  const before = foldStats.bytes;
  expect((await fold(f)).view.eventCount).toBe(first.view.eventCount);
  expect(foldStats.bytes).toBe(before);
  const result = JSON.stringify({ type: "user", timestamp, message: { role: "user", content: [
    { type: "tool_result", tool_use_id: "t0", content: "ok" },
  ] } }) + "\n";
  const add = call(0) + result + call(1600);
  appendFileSync(f, add);
  const next = await fold(f);
  expect(foldStats.bytes - before).toBe(Buffer.byteLength(add));
  expect(next.tally?.calls).toBe(1601);
  expect(next.view.tools.t0.status).toBe("done");
  expect(first.view.tools.t0.status).toBe("running");
  resetFolds();
  const cold = await fold(f);
  expect(next.view.eventCount).toBe(cold.view.eventCount);
  expect(next.view.tools.t1600).toEqual(cold.view.tools.t1600);
});

test("twenty sessions with nothing new: the second round reads no byte", async () => {
  const files = herd(20), round = () => Promise.all(files.map((f) => fold(f)));
  expect(await taken(round)).toBeGreaterThan(0);
  expect(await taken(round)).toBe(0);
});

test("sixty tool histories above the raw replay budget keep their offsets", async () => {
  const files = herd(60);
  const input = { command: "git diff " + "x".repeat(3000) };
  const journal = Array.from({ length: 240 }, (_, n) => JSON.stringify({
    type: "assistant", timestamp: stamp(n), message: { id: `m${n}`, role: "assistant",
      content: [{ type: "tool_use", id: `t${n}`, name: "Bash", input }] },
  }) + "\n").join("");
  for (const f of files) writeFileSync(f, journal);
  const round = async () => { for (const f of files) await fold(f); };
  expect(await taken(round)).toBe(files.length * Buffer.byteLength(journal));
  expect(foldStats.held).toBeGreaterThan(80 * 1024 * 1024);
  expect(await taken(round)).toBe(0);
});

test("twenty sessions and one new line: the second round reads exactly that line", async () => {
  const files = herd(20), round = () => Promise.all(files.map((f) => fold(f)));
  await round();
  const add = said("new", 30);
  appendFileSync(files[3], add);
  expect(await taken(round)).toBe(Buffer.byteLength(add));
});

test("over the limit the raw lines of the sessions that changed longest ago go first, and nothing is read again", async () => {
  const files = herd(12), { full, lean } = await weigh(files[11]);
  expect(full).toBeGreaterThan(lean);
  const limit = 9 * lean + 3 * full + 1000, round = () => Promise.all(files.toReversed().map((f) => fold(f, realTail, limit)));
  await round();
  expect(foldStats.held).toBeLessThanOrEqual(limit);
  expect(await taken(round)).toBe(0);
  const late = (f: string) => {
    mkdirSync(join(f.slice(0, -6), "subagents"), { recursive: true });
    writeFileSync(join(f.slice(0, -6), "subagents", "agent-late.jsonl"), said("late", -1));
    return taken(() => fold(f, realTail, limit));
  };
  const before = foldStats.rereads;
  expect(await late(files[11])).toBe(Buffer.byteLength(said("late", -1)));
  expect(foldStats.rereads).toBe(before);
  expect(await late(files[0])).toBeGreaterThan(readFileSync(files[0]).length);
  expect(foldStats.rereads).toBe(before + 1);
});

test("after a large first read, an older subagent turn gives the same view as a cold read", async () => {
  const dir = tmp("late-"), journal = join(dir, "j.jsonl"), sub = join(dir, "j", "subagents");
  mkdirSync(sub, { recursive: true });
  writeFileSync(journal, Array.from({ length: 240 }, (_, n) => said(String(n), 10)).join(""));
  const agent = join(sub, "agent-late.jsonl");
  writeFileSync(agent, "");
  await fold(journal);
  const before = foldStats.rereads;
  appendFileSync(agent, said("late", 1));
  const result = await fold(journal);
  expect(foldStats.rereads).toBe(before + 1);
  expect(result.tally?.calls).toBe(241);
  resetFolds();
  expect(result).toEqual(await fold(journal));
});

test("after a late turn, replay uses spare budget instead of rereading a large journal each time", async () => {
  const dir = tmp("late-"), journal = join(dir, "j.jsonl"), sub = join(dir, "j", "subagents");
  mkdirSync(sub, { recursive: true });
  writeFileSync(journal, Array.from({ length: 240 }, (_, n) => said(String(n), 10)).join(""));
  await fold(journal);
  const agent = join(sub, "agent-late.jsonl");
  writeFileSync(agent, said("late", 1));
  await fold(journal);
  const add = said("later", 2);
  appendFileSync(agent, add);
  const before = foldStats.bytes;
  const result = await fold(journal);
  expect(foldStats.bytes - before).toBe(Buffer.byteLength(add));
  expect(result.tally?.calls).toBe(242);
  resetFolds();
  expect(result).toEqual(await fold(journal));
});

test("with more sessions than the limit holds, only those that changed longest ago are read again", async () => {
  const files = herd(12), { lean } = await weigh(files[11]);
  const limit = 8 * lean + 1000, round = () => Promise.all(files.toReversed().map((f) => fold(f, realTail, limit)));
  await round();
  expect(foldStats.held).toBeLessThanOrEqual(limit);
  const oldest = files.slice(0, 4).reduce((n, f) => n + readFileSync(f).length, 0);
  for (let i = 0; i < 3; i++) {
    expect(await taken(round)).toBe(oldest);
    expect(foldStats.held).toBeLessThanOrEqual(limit);
  }
  for (const f of files.slice(4)) expect(await taken(() => fold(f, realTail, limit))).toBe(0);
});

test("a session without its raw lines reads only the new line and equals a fold from scratch", async () => {
  const f = herd(1)[0];
  const { full, lean } = await weigh(f);
  await fold(f, realTail, 0);
  expect(foldStats.held).toBe(lean);
  expect(lean).toBeLessThan(full);
  const add = said("c0", 5), at = foldStats.bytes;
  appendFileSync(f, add);
  const inc = await fold(f, realTail, 0);
  expect(foldStats.bytes - at).toBe(Buffer.byteLength(add));
  expect(inc.tally?.calls).toBe(3);
  resetFolds();
  expect(await fold(f)).toEqual(inc);
});

test("the first build of twenty sessions has at most two transcripts open at a time", async () => {
  const d = tmp("start-"), slug = join(d, ".claude", "projects", "p"), sessions = join(d, ".claude", "sessions"), census = join(d, "census.json"), script = join(d, "fleet.sh");
  for (const p of [slug, sessions]) mkdirSync(p, { recursive: true });
  const ns = Array.from({ length: 20 }, (_, i) => i + 1), run = (n: number) => `1a000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
  for (const n of ns) {
    writeFileSync(join(slug, `${run(n)}.jsonl`), said(`m${n}`, n));
    writeFileSync(join(sessions, `${n}.json`), JSON.stringify({ sessionId: run(n), status: "busy" }));
  }
  writeFileSync(census, JSON.stringify({ census: "ok", sessions: ns.map((n) => ({ pid: String(n), name: `s${n}`, model: "opus", doc: "", status: "" })) }));
  writeFileSync(script, `#!/bin/sh\ncat '${census}'\n`);
  let open = 0, most = 0, reads = 0;
  const tail: typeof realTail = async (path, from) => {
    reads++;
    most = Math.max(most, ++open);
    try { return await realTail(path, from); } finally { open--; }
  };
  const env = { PATH: process.env.PATH, HOME: d, XDG_STATE_HOME: join(d, "state"), CLAUDE_SESSIONS_PROC: join(d, "proc") };
  const fleet = await readFleet({ script, env, home: d, now: Date.now(), redact: (s) => s, fsx: { ...realFs, tail } });
  expect(fleet.sessions.map((s) => s.name)).toEqual(ns.map((n) => `s${n}`));
  expect(fleet.sessions.every((s) => s.usage)).toBe(true);
  expect(reads).toBe(ns.length);
  expect(most).toBeLessThanOrEqual(2);
});

test("a big log is read in pieces and gives the same fold as in one piece", async () => {
  const f = join(tmp("pieces-"), "s.jsonl"), sub = join(f.slice(0, -6), "subagents");
  mkdirSync(sub, { recursive: true });
  const call = (id: string, at: number, side: boolean) => JSON.stringify({ type: "assistant", timestamp: new Date(at).toISOString(), uuid: `u-${id}`, ...(side ? { isSidechain: true, agentId: "one" } : {}),
    message: { id, role: "assistant", content: [{ type: "tool_use", id: `t-${id}`, name: "Bash", input: { command: `echo ${"é".repeat(20_000)}` } }], usage: { input_tokens: 1, output_tokens: 2 } } }) + "\n";
  const t0 = Date.UTC(2026, 0, 1), ns = Array.from({ length: 220 }, (_, i) => i);
  writeFileSync(f, ns.map((i) => call(`m${i}`, t0 + i * 1000, false)).join(""));
  writeFileSync(join(sub, "agent-one.jsonl"), ns.map((i) => call(`s${i}`, t0 + i * 1000 + (i % 3) * 500, true)).join(""));
  let biggest = 0;
  const pieces: typeof realTail = async (path, from) => { const r = await realTail(path, from); biggest = Math.max(biggest, r?.chunk.length ?? 0); return r; };
  const whole: typeof realTail = async (path, from) => { const b = readFileSync(path); return { ino: 1, size: b.length, chunk: b.subarray(from) }; };
  const got = await fold(f, pieces);
  expect(biggest).toBeLessThanOrEqual(4 * 1024 * 1024);
  expect(got.tally?.calls).toBe(440);
  resetFolds();
  expect(got).toEqual(await fold(f, whole));
});

test("late records and equal times across a piece border give the same fold as in one piece, also after a rebuild", async () => {
  const f = join(tmp("pieces-"), "s.jsonl"), sub = join(f.slice(0, -6), "subagents");
  mkdirSync(sub, { recursive: true });
  writeFileSync(f, "");
  const row = (o: object, s: number) => JSON.stringify({ timestamp: new Date(Date.UTC(2026, 0, 1, 0, 0, s)).toISOString(), ...o }) + "\n";
  const use = (id: string, s: number) => row({ type: "assistant", message: { id: `m-${id}`, role: "assistant", content: [{ type: "tool_use", id, name: "Bash", input: { command: id } }], usage: { input_tokens: 1, output_tokens: 2 } } }, s);
  const done = (id: string, s: number) => row({ type: "user", message: { role: "user", content: [{ type: "tool_result", tool_use_id: id, content: "ok" }] } }, s);
  const main = [use("a", 10), use("b", 20), done("a", 5), use("c", 20), use("d", 20), done("c", 12), use("e", 30)], side = join(sub, "agent-one.jsonl");
  writeFileSync(side, use("s1", 20) + use("s2", 20));
  const log = Buffer.from(main.join(""));
  const of = (piece: number): typeof realTail => async (path, from) => (path === f
    ? { ino: 1, size: log.length, chunk: log.subarray(from, from + piece) } : realTail(path, from));
  const both = async (piece: number) => {
    resetFolds();
    writeFileSync(side, use("s1", 20) + use("s2", 20));
    const first = JSON.stringify(await fold(f, of(piece)));
    appendFileSync(side, use("s3", 21));
    const rebuilds = foldStats.rebuilds, later = JSON.stringify(await fold(f, of(piece)));
    expect(foldStats.rebuilds).toBe(rebuilds + 1);
    return { first, later };
  };
  const whole = await both(log.length);
  for (const cut of [main[0].length, main[0].length + main[1].length, 97]) expect(await both(cut)).toEqual(whole);
});

test("an answer that is still being put together keeps its view while the same log is read again", async () => {
  const f = join(tmp("view-"), "s.jsonl");
  const row = (o: object, s: number) => JSON.stringify({ timestamp: `2026-01-01T00:00:0${s}Z`, ...o }) + "\n";
  const use = (id: string, s: number) => row({ type: "assistant", message: { id: `m-${id}`, role: "assistant", content: [{ type: "text", text: "x" }, { type: "tool_use", id, name: "Bash", input: { command: id } }] } }, s);
  const done = (id: string, s: number, bad: boolean) => row({ type: "user", message: { role: "user", content: [{ type: "tool_result", tool_use_id: id, is_error: bad, content: "x" }] } }, s);
  writeFileSync(f, use("a", 1) + use("b", 1));
  const { view } = await fold(f), before = JSON.stringify(view);
  appendFileSync(f, use("c", 2) + done("a", 3, true) + done("b", 4, false));
  const next = (await fold(f)).view;
  expect([next.tools.a.status, next.failures.length, Object.keys(next.tools).length]).toEqual(["error", 1, 3]);
  expect(JSON.stringify(view)).toBe(before);
});

test("a log that is replaced between two pieces is read again from its start", async () => {
  const f = join(tmp("pieces-"), "s.jsonl");
  writeFileSync(f, "");
  const old = Buffer.from(turn("a1", "2026-01-01T00:00:01Z") + turn("a2", "2026-01-01T00:00:02Z")), next = Buffer.from(turn("b1", "2026-01-02T00:00:00Z"));
  let reads = 0;
  const seam: typeof realTail = async (_p, from) => {
    const first = ++reads === 1, data = first ? old : next;
    return { ino: first ? 1 : 2, size: data.length, chunk: data.subarray(from, first ? old.length / 2 : undefined) };
  };
  expect((await fold(f, seam)).tally?.calls).toBe(1);
});

test("a piece that cannot be read ends this read, and the next refresh goes on from there", async () => {
  const f = join(tmp("pieces-"), "s.jsonl");
  writeFileSync(f, "");
  const log = Buffer.from(turn("a1", "2026-01-01T00:00:01Z") + turn("a2", "2026-01-01T00:00:02Z")), half = log.length / 2;
  let broken = true, failed = 0;
  const seam: typeof realTail = async (_p, from) => {
    if (from && broken) { if (++failed > 5) throw new Error("the same piece is asked for again and again"); return null; }
    return { ino: 1, size: log.length, chunk: log.subarray(from, from ? undefined : half) };
  };
  expect((await fold(f, seam)).tally?.calls).toBe(1);
  expect(failed).toBe(1);
  broken = false;
  expect((await fold(f, seam)).tally?.calls).toBe(2);
});

test("a session whose raw lines go while it is read again keeps its calls", async () => {
  const d = tmp("pieces-"), f = join(d, "s.jsonl"), other = join(d, "other.jsonl");
  writeFileSync(f, "");
  writeFileSync(other, said("o", 1));
  let data = Buffer.from(turn("a1", "2026-01-02T00:00:00Z")), ino = 1, begun = false, shed = 0;
  const seam: typeof realTail = async (_p, from) => {
    if (begun && from && !shed++) await fold(other, realTail, 0);
    begun = ino === 2 && !from;
    return { ino, size: data.length, chunk: data.subarray(from, ino === 2 && !from ? data.length / 2 : undefined) };
  };
  expect((await fold(f, seam)).tally?.calls).toBe(1);
  data = Buffer.from(turn("b1", "2026-01-01T00:00:01Z") + turn("b2", "2026-01-01T00:00:02Z")); ino = 2;
  expect((await fold(f, seam)).tally?.calls).toBe(2);
  expect(shed).toBeGreaterThan(0);
});

test("a fold keeps what the Fleet shows of a call and not the texts around it", async () => {
  const f = join(tmp("kept-"), "s.jsonl"), long = "z".repeat(50_000);
  const row = (o: object, s: number) => JSON.stringify({ timestamp: `2026-01-01T00:00:0${s}Z`, ...o }) + "\n";
  const use = (id: string, name: string, input: object, s: number) => row({ type: "assistant", message: { id: `m-${id}`, role: "assistant", content: [{ type: "tool_use", id, name, input }] } }, s);
  writeFileSync(f, row({ type: "user", uuid: "p1", message: { role: "user", content: long } }, 0)
    + use("t1", "Bash", { description: "Runs the tests", command: `cd x && bun test ${long}` }, 1)
    + row({ type: "user", message: { role: "user", content: [{ type: "tool_result", tool_use_id: "t1", is_error: true, content: long }] } }, 2)
    + use("t2", "Write", { file_path: "/a/b", content: long }, 3));
  const { view } = await fold(f), { t1, t2 } = view.tools;
  expect(view.entries).toEqual([]);
  expect([t1.status, t1.failure]).toEqual(["error", "suite"]);
  expect(JSON.parse(t1.args)).toEqual({ description: "Runs the tests", command: "bun test" });
  expect(JSON.parse(t2.args)).toEqual({ file_path: "/a/b" });
  expect(JSON.stringify(view).length).toBeLessThan(5_000);
});

test("a session that ended is dropped after the next rebuild", async () => {
  const d = tmp("ended-"), slug = join(d, ".claude", "projects", "p"), sessions = join(d, ".claude", "sessions"), census = join(d, "census.json"), script = join(d, "fleet.sh");
  for (const p of [slug, sessions]) mkdirSync(p, { recursive: true });
  const run = (n: number) => `1a000000-0000-4000-8000-00000000000${n}`;
  for (const n of [1, 2]) {
    writeFileSync(join(slug, `${run(n)}.jsonl`), said(`m${n}`, n));
    writeFileSync(join(sessions, `${n}.json`), JSON.stringify({ sessionId: run(n), status: "busy" }));
  }
  writeFileSync(script, `#!/bin/sh\ncat '${census}'\n`);
  const read = (...ns: number[]) => taken(async () => {
    writeFileSync(census, JSON.stringify({ census: "ok", sessions: ns.map((n) => ({ pid: String(n), name: `s${n}`, model: "opus", doc: "", status: "" })) }));
    const env = { PATH: process.env.PATH, HOME: d, XDG_STATE_HOME: join(d, "state"), CLAUDE_SESSIONS_PROC: join(d, "proc") };
    expect((await readFleet({ script, env, home: d, now: Date.now(), redact: (s) => s })).sessions.map((s) => s.name)).toEqual(ns.map((n) => `s${n}`));
  });
  const size = (n: number) => Buffer.byteLength(said(`m${n}`, n));
  expect(await read(1, 2)).toBe(size(1) + size(2));
  expect(await read(1, 2)).toBe(0);
  expect(await read(1)).toBe(0);
  expect(await read(1, 2)).toBe(size(2));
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
    env: { PATH: process.env.PATH, HOME: home, HANDOVER_DIR: handovers, CONFIG_UI_IDLE_MS: "60000", HIMMEL_SECRETS_KEYRING: "off" } });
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
