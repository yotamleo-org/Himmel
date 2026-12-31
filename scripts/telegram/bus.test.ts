import { expect, test, afterAll } from "bun:test";
import { mkdtempSync, existsSync, writeFileSync, readFileSync, truncateSync, symlinkSync, lstatSync, statSync, mkdirSync, chmodSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { sessionDir, ensureSession, readMeta, writeMeta, atomicWrite } from "./bus";
import { appendLine, readNewLines, sessionDir as _sd, ensureSession as _es, sendToSession } from "./bus";
import { appendContext, readContext, truncateFullyConsumed } from "./bus";
import { repairCursorBeyondEof } from "./bus";
import { appendIfExists } from "./bus";
import { appendOutboxLine, chatSession, defaultRoot, openChat, settleModes } from "./bus";
import { homedir } from "node:os";

function root() { return scratch("telegram-bus-"); }

test("defaultRoot: an empty BRIDGE_ROOT is unset, so nothing is written under the current folder", () => {
  const prior = process.env.BRIDGE_ROOT;
  try {
    process.env.BRIDGE_ROOT = "";
    expect(defaultRoot()).toBe(join(homedir(), ".claude", "handover", "bridge"));
    process.env.BRIDGE_ROOT = "made-up";
    expect(defaultRoot()).toBe("made-up");
  } finally {
    if (prior === undefined) delete process.env.BRIDGE_ROOT; else process.env.BRIDGE_ROOT = prior;
  }
});

test("appendOutboxLine: the first call for a new chat writes meta with chat_id and appends one line", async () => {
  const r = root();
  await appendOutboxLine(r, 4242, { text: "hello" });
  const meta = JSON.parse(readFileSync(join(r, "sessions", "__chat__", "meta.json"), "utf8"));
  expect(meta.chat_id).toBe(4242);
  const lines = readFileSync(join(r, "sessions", "__chat__", "outbox.jsonl"), "utf8").trim().split("\n");
  expect(lines.map((l) => JSON.parse(l))).toEqual([{ text: "hello" }]);
});

test("appendOutboxLine: a group chat routes to group_<id>, and a second call keeps existing meta", async () => {
  const r = root();
  await appendOutboxLine(r, -100123, { text: "one" });
  const metaFile = join(r, "sessions", "group_-100123", "meta.json");
  writeFileSync(metaFile, JSON.stringify({ ...JSON.parse(readFileSync(metaFile, "utf8")), status: "running" }));
  await appendOutboxLine(r, -100123, { text: "two" });
  expect(JSON.parse(readFileSync(metaFile, "utf8")).status).toBe("running");
  expect(readFileSync(join(r, "sessions", "group_-100123", "outbox.jsonl"), "utf8").trim().split("\n")).toHaveLength(2);
});

test("two private chats each have a folder of their own, also when both write first at the same time", async () => {
  const r = root();
  await Promise.all([appendOutboxLine(r, 11, { text: "for 11" }), appendOutboxLine(r, 22, { text: "for 22" })]);
  await appendOutboxLine(r, 11, { text: "more for 11" });
  const [a, b] = [await chatSession(r, 11), await chatSession(r, 22)];
  expect(a).not.toBe(b);
  expect([(await readMeta(r, a))!.chat_id, (await readMeta(r, b))!.chat_id]).toEqual([11, 22]);
  const texts = (s: string) => readFileSync(join(sessionDir(r, s), "outbox.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l).text);
  expect(texts(a)).toEqual(["for 11", "more for 11"]);
  expect(texts(b)).toEqual(["for 22"]);
});

test("a first folder whose chat cannot be read is given to nobody new", async () => {
  const r = root();
  await appendOutboxLine(r, 11, { text: "for 11" });
  writeFileSync(join(sessionDir(r, "__chat__"), "meta.json"), "{");
  expect((await openChat(r, 22)).session).toBe("chat_22");
});

test("settleModes: one run sets the modes, a second run changes nothing", async () => {
  const r = root();
  await appendOutboxLine(r, 11, { text: "x" });
  mkdirSync(join(r, "consoles", "a-chief"), { recursive: true });
  mkdirSync(join(r, "peers", "a-seat"), { recursive: true });
  const files = [["inbound.jsonl"], ["consoles", "a-chief", "inbox.jsonl"], ["peers", "ledger.jsonl"], ["peers", "a-seat", "inbox.jsonl"], ["sessions", "__chat__", "outbox.jsonl"]].map((p) => join(r, ...p));
  for (const f of files) { writeFileSync(f, "x\n"); chmodSync(f, 0o644); }
  chmodSync(r, 0o755);
  const modes = () => [r, ...files].map((f) => (statSync(f).mode & 0o777).toString(8));
  await settleModes(r);
  expect(modes()).toEqual(["700", "600", "600", "600", "600", "600"]);
  const before = files.map((f) => statSync(f, { bigint: true }).ctimeNs);
  await settleModes(r);
  expect(modes()).toEqual(["700", "600", "600", "600", "600", "600"]);
  expect(files.map((f) => statSync(f, { bigint: true }).ctimeNs)).toEqual(before);
});

test("ensureSession atomically creates dir + returns created flag", async () => {
  const r = root();
  const a = await ensureSession(r, "ACME-1");
  const b = await ensureSession(r, "ACME-1");
  expect(a.created).toBe(true);
  expect(b.created).toBe(false);
  expect(sessionDir(r, "ACME-1")).toBe(join(r, "sessions", "ACME-1"));
});

test("meta write/read round-trips; poller is sole writer", async () => {
  const r = root(); await ensureSession(r, "ACME-1");
  await writeMeta(r, "ACME-1", { chat_id: 42, status: "idle", task_name: "t", last_run_pid: null, last_run_at: null, retry_at: null });
  const m = await readMeta(r, "ACME-1");
  expect(m?.chat_id).toBe(42);
});

test("append + cursor reads only complete lines; partial held until newline", async () => {
  const r = root(); await _es(r, "S");
  const f = join(_sd(r,"S"), "inbox.jsonl"); const cur = f + ".cursor";
  await appendLine(f, JSON.stringify({ n: 1 }));
  await appendLine(f, JSON.stringify({ n: 2 }));
  let got = await readNewLines(f, cur);
  expect(got.map((o:any)=>o.n)).toEqual([1,2]);
  got = await readNewLines(f, cur);
  expect(got.length).toBe(0);
  await Bun.write(f, (await Bun.file(f).text()) + '{"n":3}');
  got = await readNewLines(f, cur);
  expect(got.length).toBe(0);
});

test("appendIfExists appends to a file that already exists and returns true", async () => {
  const r = root(); const f = join(r, "opsdesk.md");
  writeFileSync(f, "");
  const delivered = await appendIfExists(f, "- line one");
  expect(delivered).toBe(true);
  expect(readFileSync(f, "utf8")).toBe("- line one\n");
});

test("appendIfExists never creates a missing file, returns false", async () => {
  const r = root(); const f = join(r, "opsdesk.md");
  const delivered = await appendIfExists(f, "- line one");
  expect(delivered).toBe(false);
  expect(existsSync(f)).toBe(false);
});

test("context append then compaction keeps head + recent under budget", async () => {
  const r = root(); await ensureSession(r, "S");
  for (let i=0;i<50;i++) await appendContext(r, "S", `note ${i}`, 200);
  const c = await readContext(r, "S");
  expect(c.length).toBeLessThanOrEqual(400);
  expect(c).toContain("note 49");
});

test("sendToSession creates target dir and appends text record to inbox.jsonl", async () => {
  const r = root();
  await sendToSession(r, "ACME-30", "hi from A");
  const inbox = join(_sd(r, "ACME-30"), "inbox.jsonl");
  const raw = await Bun.file(inbox).text();
  const rec = JSON.parse(raw.trim());
  expect(rec.text).toBe("hi from A");
  expect(rec.origin).toBe("sendToSession");
});

test("truncateFullyConsumed resets file+cursor only when cursor reached EOF; preserves a half-read log + later reads start fresh", async () => {
  const r = root();
  const f = join(r, "outbox.jsonl"); const cur = f + ".cursor";
  await appendLine(f, JSON.stringify({ n: 1 }));
  await appendLine(f, JSON.stringify({ n: 2 }));
  const full = Buffer.byteLength(await Bun.file(f).text(), "utf8");
  await atomicWrite(cur, "5");
  expect(await truncateFullyConsumed(f, cur)).toBe(false);
  expect(Buffer.byteLength(await Bun.file(f).text(), "utf8")).toBe(full);
  await atomicWrite(cur, String(full));
  expect(await truncateFullyConsumed(f, cur)).toBe(true);
  expect(await Bun.file(f).text()).toBe("");
  expect(await Bun.file(cur).text()).toBe("0");
  expect(await truncateFullyConsumed(f, cur)).toBe(false);
  await appendLine(f, JSON.stringify({ n: 3 }));
  const got = await readNewLines(f, cur);
  expect(got.map((o:any)=>o.n)).toEqual([3]);
});

test("truncateFullyConsumed no-ops on missing files / zero cursor", async () => {
  const r = root();
  const f = join(r, "nope.jsonl"); const cur = f + ".cursor";
  expect(await truncateFullyConsumed(f, cur)).toBe(false);
  await appendLine(f, "x"); await atomicWrite(cur, "0");
  expect(await truncateFullyConsumed(f, cur)).toBe(false);
});

test("atomicWrite writes content and leaves no .tmp file behind", async () => {
  const r = root();
  const p = join(r, "cursor");
  await atomicWrite(p, "123");
  expect(await Bun.file(p).text()).toBe("123");
  expect(existsSync(p + ".tmp")).toBe(false);
});

test("readNewLines: a cursor beyond EOF is invalid — reset to EOF, log loudly, notify once", async () => {
  const r = root();
  const f = join(r, "inbound.jsonl"); const cur = f + ".cursor";
  await appendLine(f, JSON.stringify({ n: 1 }));
  const size = Buffer.byteLength(await Bun.file(f).text(), "utf8");
  await atomicWrite(cur, String(size + 7000));

  const seen: any[] = [];
  const logs: string[] = [];
  const origErr = console.error;
  console.error = (...a: any[]) => { logs.push(a.join(" ")); };
  let got: any[];
  try { got = await readNewLines(f, cur, (info) => { seen.push(info); }); }
  finally { console.error = origErr; }

  expect(got).toEqual([]);
  expect(await Bun.file(cur).text()).toBe(String(size));
  expect(logs.some(l => l.includes("[bus] cursor") && l.includes("beyond EOF"))).toBe(true);
  expect(seen).toEqual([{ file: f, cursor: size + 7000, size }]);
  const logs2: string[] = []; const seen2: any[] = [];
  console.error = (...a: any[]) => { logs2.push(a.join(" ")); };
  try { expect(await readNewLines(f, cur, (i) => { seen2.push(i); })).toEqual([]); }
  finally { console.error = origErr; }
  expect(logs2).toEqual([]);
  expect(seen2).toEqual([]);
});

test("readNewLines: cursor exactly at EOF stays silent (no log, no notice)", async () => {
  const r = root();
  const f = join(r, "inbound.jsonl"); const cur = f + ".cursor";
  await appendLine(f, JSON.stringify({ n: 1 }));
  const size = Buffer.byteLength(await Bun.file(f).text(), "utf8");
  await atomicWrite(cur, String(size));

  const seen: any[] = [];
  const logs: string[] = [];
  const origErr = console.error;
  console.error = (...a: any[]) => { logs.push(a.join(" ")); };
  try { expect(await readNewLines(f, cur, (i) => { seen.push(i); })).toEqual([]); }
  finally { console.error = origErr; }
  expect(logs).toEqual([]);
  expect(seen).toEqual([]);
  expect(await Bun.file(cur).text()).toBe(String(size));
});

test("readNewLines: a failing reset notice still leaves the cursor repaired", async () => {
  const r = root();
  const f = join(r, "inbound.jsonl"); const cur = f + ".cursor";
  await appendLine(f, JSON.stringify({ n: 1 }));
  const size = Buffer.byteLength(await Bun.file(f).text(), "utf8");
  await atomicWrite(cur, String(size + 1));

  const logs: string[] = [];
  const origErr = console.error;
  console.error = (...a: any[]) => { logs.push(a.join(" ")); };
  try { expect(await readNewLines(f, cur, async () => { throw new Error("telegram down"); })).toEqual([]); }
  finally { console.error = origErr; }
  expect(await Bun.file(cur).text()).toBe(String(size));
  expect(logs.some(l => l.includes("[bus]") && l.includes("notice failed"))).toBe(true);
});

test("repairCursorBeyondEof: a stale cursor over a MISSING inbox file is still repaired", async () => {
  const r = root();
  const f = join(r, "inbound.jsonl"); const cur = f + ".cursor";
  await atomicWrite(cur, "5000");

  const seen: any[] = [];
  const logs: string[] = [];
  const origErr = console.error;
  console.error = (...a: any[]) => { logs.push(a.join(" ")); };
  let repaired: boolean;
  try { repaired = await repairCursorBeyondEof(f, cur, (info) => { seen.push(info); }); }
  finally { console.error = origErr; }

  expect(repaired).toBe(true);
  expect(await Bun.file(cur).text()).toBe("0");
  expect(logs.some(l => l.includes("[bus] cursor") && l.includes("beyond EOF"))).toBe(true);
  expect(seen).toEqual([{ file: f, cursor: 5000, size: 0 }]);
});

test("repairCursorBeyondEof: sizes the inbox with stat, never loading it", async () => {
  const r = root();
  const f = join(r, "inbound.jsonl"); const cur = f + ".cursor";
  const big = 2.5 * 1024 * 1024 * 1024;
  writeFileSync(f, ""); truncateSync(f, big);
  await atomicWrite(cur, String(big + 1000));
  const seen: any[] = [];
  const origErr = console.error;
  console.error = () => {};
  let repaired: boolean;
  try { repaired = await repairCursorBeyondEof(f, cur, (info) => { seen.push(info); }); }
  finally { console.error = origErr; }

  expect(repaired).toBe(true);
  expect(await Bun.file(cur).text()).toBe(String(big));
  expect(seen).toEqual([{ file: f, cursor: big + 1000, size: big }]);
});

test("repairCursorBeyondEof before the tick's own append preserves that append", async () => {
  const r = root();
  const f = join(r, "inbound.jsonl"); const cur = f + ".cursor";
  await appendLine(f, JSON.stringify({ n: 1 }));
  const staleSize = Buffer.byteLength(await Bun.file(f).text(), "utf8");
  await atomicWrite(cur, String(staleSize + 7000));

  const origErr = console.error;
  console.error = () => {};
  try {
    await repairCursorBeyondEof(f, cur);
    await appendLine(f, JSON.stringify({ n: 2 }));
    const got = await readNewLines(f, cur);
    expect(got).toEqual([{ n: 2 }]);
  } finally { console.error = origErr; }
});

test("repairCursorBeyondEof after the append loses it — why the poller repairs pre-ingest", async () => {
  const r = root();
  const f = join(r, "inbound.jsonl"); const cur = f + ".cursor";
  await appendLine(f, JSON.stringify({ n: 1 }));
  const staleSize = Buffer.byteLength(await Bun.file(f).text(), "utf8");
  await atomicWrite(cur, String(staleSize + 7000));

  const origErr = console.error;
  console.error = () => {};
  try {
    await appendLine(f, JSON.stringify({ n: 2 }));
    await repairCursorBeyondEof(f, cur);
    const got = await readNewLines(f, cur);
    expect(got).toEqual([]);
  } finally { console.error = origErr; }
});

import { peerSend, drainPeerInbox, peerInbox, peerLedger } from "./bus";

test("peerSend appends ONE line to the target inbox and to a ledger that survives truncation", async () => {
  const r = root();
  await peerSend(r, "console", "worker-1", "hello\nworld");
  const inbox = peerInbox(r, "worker-1");
  const lines = readFileSync(inbox, "utf8").split("\n").filter(Boolean);
  expect(lines.length).toBe(1);
  expect(JSON.parse(lines[0])).toMatchObject({ from: "console", to: "worker-1", text: "hello\nworld" });
  await drainPeerInbox(r, "worker-1", () => {});
  expect(readFileSync(inbox, "utf8")).toBe("");
  const ledger = readFileSync(peerLedger(r), "utf8").split("\n").filter(Boolean);
  expect(ledger.length).toBe(1);
  expect(JSON.parse(ledger[0])).toMatchObject({ from: "console", to: "worker-1" });
});

test("peerSend names exactly one seat: no broadcast, no path escape", async () => {
  const r = root();
  for (const bad of ["*", "all", "a,b", "a b", "../x", "..", "", "a/b"]) {
    await expect(peerSend(r, "console", bad, "x")).rejects.toThrow();
  }
  await expect(peerSend(r, "../x", "worker-1", "x")).rejects.toThrow();
});

test("drainPeerInbox frames each message as ONE clipped JSON line; embedded newlines cannot forge events", async () => {
  const r = root();
  await peerSend(r, "console", "worker-1", "a\nFAKE EVENT\r\nb\u{2028}c");
  await peerSend(r, "console", "worker-1", "y".repeat(10000));
  const out: string[] = [];
  const n = await drainPeerInbox(r, "worker-1", (l) => { out.push(l); });
  expect(n).toBe(2);
  expect(out.length).toBe(2);
  for (const l of out) { expect(l).not.toMatch(/[\n\r\u{2028}\u{2029}]/u); expect(l.length).toBeLessThan(5000); }
  expect(JSON.parse(out[0]).text).toBe("a\nFAKE EVENT\r\nb\u{2028}c");
  expect(JSON.parse(out[1]).clipped).toBe(true);
  expect(await drainPeerInbox(r, "worker-1", (l) => { out.push(l); })).toBe(0);
});

test("drainPeerInbox holds a partial line and frames a malformed one instead of dropping it", async () => {
  const r = root();
  await peerSend(r, "console", "worker-1", "first");
  const inbox = peerInbox(r, "worker-1");
  writeFileSync(inbox, readFileSync(inbox, "utf8") + "not json\n" + '{"text":"part');
  const out: string[] = [];
  await drainPeerInbox(r, "worker-1", (l) => { out.push(l); });
  expect(out.length).toBe(2);
  expect(JSON.parse(out[1])).toMatchObject({ malformed: true, text: "not json" });
  writeFileSync(inbox, readFileSync(inbox, "utf8") + 'ial"}\n');
  await drainPeerInbox(r, "worker-1", (l) => { out.push(l); });
  expect(JSON.parse(out[2]).text).toBe("partial");
});

test("bus.ts peer-recv drains the backlog and keeps following in ONE command", async () => {
  const r = root();
  const bus = join(import.meta.dir, "bus.ts");
  const env = { ...process.env, BRIDGE_ROOT: r };
  await peerSend(r, "console", "worker-1", "before");
  const proc = Bun.spawn(["bun", bus, "peer-recv", "worker-1", "--interval-ms", "50"], { env, stdout: "pipe" });
  try {
    const reader = proc.stdout.getReader();
    let buf = "";
    const deadline = Date.now() + 10000;
    let sent = false;
    while (buf.split("\n").filter(Boolean).length < 2 && Date.now() < deadline) {
      const { value, done } = await reader.read();
      if (done) break;
      buf += new TextDecoder().decode(value);
      if (!sent && buf.includes("before")) {
        sent = true;
        const s = Bun.spawnSync(["bun", bus, "peer-send", "console", "worker-1", "after"], { env });
        expect(s.exitCode).toBe(0);
      }
    }
    const got = buf.split("\n").filter(Boolean).map((l) => JSON.parse(l).text);
    expect(got).toEqual(["before", "after"]);
  } finally { proc.kill(); }
}, 15000);

import { streamEmit } from "./bus";
test("streamEmit: drainPeerInbox commits the cursor only after the stream write callback fires", async () => {
  const r = root(); await peerSend(r, "console", "worker-1", "hi");
  const cbs: Array<(e?: Error | null) => void> = [];
  const fake = { write: (_s: string, cb: (e?: Error | null) => void) => { cbs.push(cb); return false; } };
  const cursor = peerInbox(r, "worker-1") + ".cursor";
  const p = drainPeerInbox(r, "worker-1", streamEmit(fake));
  await new Promise((res) => setTimeout(res, 50));
  expect(cbs.length).toBe(1);
  expect(existsSync(cursor)).toBe(false);
  cbs[0](null);
  expect(await p).toBe(1);
});

test("framePeerLine bounds ts so a hostile timestamp cannot inflate the event line", async () => {
  const { framePeerLine } = await import("./bus");
  const line = framePeerLine(JSON.stringify({ from: "a", to: "b", ts: "9".repeat(50000), text: "x" }));
  expect(line.length).toBeLessThan(500);
});

test("framePeerLine frames a record whose fields cannot be coerced as malformed instead of throwing", async () => {
  const { framePeerLine } = await import("./bus");
  const poison = '{"from":"a","to":"b","text":{"toString":null}}';
  const o = JSON.parse(framePeerLine(poison));
  expect(o.malformed).toBe(true);
  expect(JSON.parse(framePeerLine("not json")).malformed).toBe(true);
});

test("framePeerLine bounds the ESCAPED text: a raw-fitting run of escapable chars cannot exceed the bound", async () => {
  const { framePeerLine, PEER_TEXT_MAX } = await import("./bus");
  const line = framePeerLine(JSON.stringify({ from: "a", to: "b", ts: "t", text: '"'.repeat(PEER_TEXT_MAX) }));
  const o = JSON.parse(line);
  expect(JSON.stringify(o.text).length - 2).toBeLessThanOrEqual(PEER_TEXT_MAX);
  expect(o.clipped).toBe(true);
  expect(line.length).toBeLessThan(PEER_TEXT_MAX + 200);
  const mal = framePeerLine("\n".repeat(PEER_TEXT_MAX) + "{");
  expect(mal.length).toBeLessThan(PEER_TEXT_MAX + 200);
});

test("peekNewLines does not advance the cursor; ends are per-record commit offsets", async () => {
  const { peekNewLines, commitCursorPos } = await import("./bus");
  const r = root(); await _es(r, "S");
  const f = join(_sd(r, "S"), "inbox.jsonl"); const cur = f + ".cursor";
  await appendLine(f, JSON.stringify({ n: 1 }));
  await appendLine(f, "not json");
  await appendLine(f, JSON.stringify({ n: 2 }));
  const first = await peekNewLines<any>(f, cur);
  expect(first.records.map((o: any) => o.n)).toEqual([1, 2]);
  expect(existsSync(cur)).toBe(false);
  const text = readFileSync(f, "utf8");
  expect(first.ends[0]).toBe(text.indexOf("\n") + 1);
  expect(first.ends[1]).toBe(text.length);
  expect(first.consumed).toBe(text.length);
  await commitCursorPos(cur, first.ends[0]);
  const second = await peekNewLines<any>(f, cur);
  expect(second.records.map((o: any) => o.n)).toEqual([2]);
});

import { rotateConsumedLedger, LEDGER_ROTATE_BYTES } from "./bus";

const scratchDirs: string[] = [];
afterAll(() => { for (const d of scratchDirs) rmSync(d, { recursive: true, force: true }); });
const scratch = (prefix: string) => {
  const d = mkdtempSync(join(tmpdir(), prefix));
  scratchDirs.push(d);
  return d;
};

test("rotateConsumedLedger rotates to .1 at the threshold only once fully consumed, and resets the cursor", async () => {
  const r = root();
  const f = join(r, "inbound.jsonl"); const cur = f + ".cursor";
  const big = (JSON.stringify({ n: 1, pad: "x".repeat(200) }) + "\n").repeat(5);
  const size = Buffer.byteLength(big, "utf8");
  writeFileSync(f, big);
  writeFileSync(f + ".1", "old");
  await atomicWrite(cur, String(size));
  expect(await rotateConsumedLedger(f, cur, size + 1)).toBe(false);
  expect(readFileSync(f + ".1", "utf8")).toBe("old");
  await atomicWrite(cur, "10");
  expect(await rotateConsumedLedger(f, cur, size)).toBe(false);
  expect(readFileSync(f, "utf8")).toBe(big);
  await atomicWrite(cur, String(size));
  expect(await rotateConsumedLedger(f, cur, size)).toBe(true);
  expect(readFileSync(f + ".1", "utf8")).toBe(big);
  expect(existsSync(f)).toBe(false);
  expect(readFileSync(cur, "utf8")).toBe("0");
  await appendLine(f, JSON.stringify({ n: 2 }));
  expect((await readNewLines(f, cur)).map((o: any) => o.n)).toEqual([2]);
  expect(LEDGER_ROTATE_BYTES).toBe(10 * 1024 * 1024);
});

test("ingestUpdates creates inbound.jsonl 0600 under a 0700 root (raw text kept: the gate reads it back)", async () => {
  const { ingestUpdates } = await import("./poller");
  const { statSync } = await import("node:fs");
  const r = join(root(), "bridge");
  await ingestUpdates(r, [{ update_id: 1, message: { message_id: 1, from: { id: 42 }, chat: { id: 42, type: "private" }, date: 1, text: "123456" } }]);
  expect((statSync(join(r, "inbound.jsonl")).mode & 0o777).toString(8)).toBe("600");
  expect((statSync(r).mode & 0o777).toString(8)).toBe("700");
});

test("atomicWrite, writeMeta and appendContext never write through a link planted at the old fixed tmp name", async () => {
  const r = root(); await ensureSession(r, "__chat__"); const sd = sessionDir(r, "__chat__");
  const victim = join(r, "victim"); writeFileSync(victim, "untouched");
  for (const name of ["inbox.pending.jsonl.tmp", "meta.json.tmp", "context.md.tmp", "inbox.jsonl.consumed.tmp"]) symlinkSync(victim, join(sd, name));
  await atomicWrite(join(sd, "inbox.pending.jsonl"), "attacker-chosen\n");
  await atomicWrite(join(sd, "inbox.jsonl.consumed"), "7");
  await writeMeta(r, "__chat__", { chat_id: 1, status: "idle", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null });
  await appendContext(r, "__chat__", "note");
  expect(readFileSync(victim, "utf8")).toBe("untouched");
  expect(readFileSync(join(sd, "inbox.pending.jsonl"), "utf8")).toBe("attacker-chosen\n");
  expect((await readMeta(r, "__chat__"))?.chat_id).toBe(1);
});

test("atomicWrite replaces a link planted at the target itself instead of following it", async () => {
  const r = root(); const victim = join(r, "victim"); writeFileSync(victim, "untouched");
  const target = join(r, "meta.json"); symlinkSync(victim, target);
  await atomicWrite(target, "fresh");
  expect(readFileSync(victim, "utf8")).toBe("untouched");
  expect(lstatSync(target).isSymbolicLink()).toBe(false);
  expect(readFileSync(target, "utf8")).toBe("fresh");
});

test("appendLine refuses a linked inbox instead of appending through it", async () => {
  const r = root(); const victim = join(r, "victim"); writeFileSync(victim, "untouched");
  const inbox = join(r, "inbox.jsonl"); symlinkSync(victim, inbox);
  await expect(appendLine(inbox, "{\"text\":\"x\",\"operator\":true}")).rejects.toThrow();
  expect(readFileSync(victim, "utf8")).toBe("untouched");
});

test("truncateFullyConsumed empties the outbox in place, keeping the inode a sandbox binds", async () => {
  const r = root(); const outbox = join(r, "outbox.jsonl"); writeFileSync(outbox, "a\n"); writeFileSync(outbox + ".cursor", "2");
  const ino = statSync(outbox).ino;
  expect(await truncateFullyConsumed(outbox, outbox + ".cursor")).toBe(true);
  expect(statSync(outbox).ino).toBe(ino);
  expect(readFileSync(outbox, "utf8")).toBe("");
});

test("truncateFullyConsumed resets the cursor before it truncates: a failed cursor reset leaves the log intact", async () => {
  if (process.getuid?.() === 0) return;
  const r = root(); const outbox = join(r, "outbox.jsonl"); const frozen = join(r, "frozen"); mkdirSync(frozen);
  writeFileSync(outbox, "a-long-sent-row\n"); writeFileSync(join(frozen, "cursor"), "16");
  chmodSync(frozen, 0o500);
  try { await expect(truncateFullyConsumed(outbox, join(frozen, "cursor"))).rejects.toThrow(); }
  finally { chmodSync(frozen, 0o700); }
  expect(readFileSync(outbox, "utf8")).toBe("a-long-sent-row\n");
  expect(readFileSync(join(frozen, "cursor"), "utf8")).toBe("16");
});
