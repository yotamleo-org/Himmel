import { chmod, link, lstat, mkdir, readFile, rename, open, stat, unlink } from "node:fs/promises";
import { constants } from "node:fs";
import { join } from "node:path";
import { homedir } from "node:os";
import { createHash, randomUUID } from "node:crypto";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";

export type ChainCursor = { k: number; off: number; n: number; h: string; halted?: number };
export type ChainRecord = Record<string, any> & { n: number; h: string };

export function chainHash(previous: string, record: Record<string, any>): string {
  function canonical(value: any): any {
    if (Array.isArray(value)) return value.map(canonical);
    if (value && typeof value === "object") return Object.fromEntries(Object.keys(value).sort().map(key => [key, canonical(value[key])]));
    return value;
  }
  const { h, ...plain } = record;
  return createHash("sha256").update(previous).update(JSON.stringify(canonical(plain))).digest("hex");
}

export async function openChainFile(file: string, flags: number) {
  // oxlint-disable-next-line oxc/bad-bitwise-operator -- combine integer open(2) flags, not boolean conditions
  const handle = await open(file, flags | constants.O_NOFOLLOW, 0o600);
  try {
    const info = await handle.stat();
    if (!info.isFile() || info.uid !== process.getuid!() || (info.mode & 0o777) !== 0o600) throw new Error(`unsafe file permissions: ${file}`);
    return handle;
  } catch (error) { await handle.close(); throw error; }
}

export function flockEnv(env: NodeJS.ProcessEnv = process.env): NodeJS.ProcessEnv {
  return { ...env, PATH: `${env.PATH || "/usr/bin:/bin"}:${fileURLToPath(new URL("../lib/flock-fallback", import.meta.url))}` };
}

export async function withChainLock<T>(lockFile: string, action: () => Promise<T>): Promise<T> {
  const handle = await openChainFile(lockFile, constants.O_RDWR | constants.O_CREAT);
  try {
    const child = spawn("flock", ["-x", "3"], { env: flockEnv(), stdio: ["ignore", "ignore", "pipe", handle.fd] });
    let stderr = "";
    child.stderr.on("data", chunk => { stderr += chunk; });
    await new Promise<void>((resolve, reject) => {
      child.once("error", reject);
      child.once("close", code => code === 0 ? resolve() : reject(new Error(`flock failed: ${code}: ${stderr}`)));
    });
    return await action();
  } finally { await handle.close(); }
}

export async function readPast<T extends ChainRecord = ChainRecord>(file: string | Buffer, cur: ChainCursor, limit = Infinity): Promise<{ records: T[]; next: ChainCursor; cursors: ChainCursor[] }> {
  if (!Number.isSafeInteger(cur.off) || cur.off < 0) throw new Error("invalid cursor offset");
  let buf: Buffer;
  if (Buffer.isBuffer(file)) buf = file;
  else {
    const handle = await openChainFile(file, constants.O_RDONLY);
    try { buf = await handle.readFile(); } finally { await handle.close(); }
  }
  if (cur.off > buf.length) throw new Error("cursor beyond EOF");
  if (cur.off > 0 && buf[cur.off - 1] !== 10) throw new Error("cursor not on record boundary");
  const records: T[] = [], cursors: ChainCursor[] = [];
  let next = { ...cur }, off = cur.off;
  while (off < buf.length && records.length < limit) {
    const end = buf.indexOf(10, off);
    if (end < 0) break;
    const record = JSON.parse(buf.subarray(off, end).toString("utf8")) as T;
    off = end + 1;
    next = { ...cur, off, n: record.n, h: record.h };
    records.push(record); cursors.push(next);
  }
  return { records, next, cursors };
}

export async function appendChained(file: string, record: Record<string, any>, lockFile: string, prepare?: () => Promise<{ n: number; h: string }>): Promise<ChainRecord> {
  return withChainLock(lockFile, async () => {
    let previous = prepare ? await prepare() : { n: 0, h: "" };
    const handle = await openChainFile(file, constants.O_RDWR | constants.O_APPEND);
    try {
      const buf = await handle.readFile();
      if (buf.length) {
        if (buf[buf.length - 1] !== 10) throw new Error("incomplete log tail");
        previous = JSON.parse(buf.subarray(buf.lastIndexOf(10, buf.length - 2) + 1, buf.length - 1).toString("utf8"));
      }
      const plain = { ...record, n: previous.n + 1 };
      const stamped = { ...plain, h: chainHash(previous.h, plain) };
      const line = Buffer.from(JSON.stringify(stamped) + "\n");
      const { bytesWritten } = await handle.write(line);
      if (bytesWritten !== line.length) throw new Error("short chained append");
      return stamped;
    } finally { await handle.close(); }
  });
}

export async function commitCursor(curFile: string, next: ChainCursor): Promise<void> {
  try { const existing = await openChainFile(curFile, constants.O_RDONLY); await existing.close(); }
  catch (error: any) { if (error.code !== "ENOENT") throw error; }
  const staging = curFile + ".commit-" + randomUUID();
  const temp = await openChainFile(staging + ".tmp", constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL);
  await temp.close();
  try {
    await atomicWrite(staging, JSON.stringify(next));
    await rename(staging, curFile);
  } finally {
    const { unlink } = await import("node:fs/promises");
    await unlink(staging + ".tmp").catch(() => {});
    await unlink(staging).catch(() => {});
  }
}

export const defaultRoot = () => process.env.BRIDGE_ROOT || join(homedir(), ".claude", "handover", "bridge");
export const bridgeRoot = defaultRoot;
export const sessionDir = (root: string, s: string) => join(root, "sessions", s);

export async function atomicWrite(path: string, data: string): Promise<void> {
  const tmp = `${path}.${randomUUID()}.tmp`;
  // oxlint-disable-next-line oxc/bad-bitwise-operator -- combine integer open(2) flags, not boolean conditions
  const handle = await open(tmp, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL | constants.O_NOFOLLOW, 0o600);
  try { await handle.writeFile(data, "utf8"); } finally { await handle.close(); }
  try { await rename(tmp, path); } catch (error) { await unlink(tmp).catch(() => {}); throw error; }
}

export type Meta = { chat_id: number; status: "idle"|"running"|"done"|"capped"|"failed";
  last_run_pid: number|null; last_run_at: string|null; task_name: string|null; retry_at: string|null;
  fail_count?: number|null };

export async function ensureSession(root: string, s: string): Promise<{created: boolean}> {
  await mkdir(join(root, "sessions"), { recursive: true });
  try { await mkdir(sessionDir(root, s)); return { created: true }; }
  catch (e: any) { if (e?.code === "EEXIST") return { created: false }; throw e; }
}

export async function readMeta(root: string, s: string): Promise<Meta|null> {
  try { return JSON.parse(await readFile(join(sessionDir(root, s), "meta.json"), "utf8")); }
  catch { return null; }
}
export async function writeMeta(root: string, s: string, m: Meta): Promise<void> {
  await atomicWrite(join(sessionDir(root, s), "meta.json"), JSON.stringify(m));
}

const FIRST_PRIVATE = "__chat__";

export async function chatSession(root: string, chat_id: number): Promise<string> {
  if (chat_id < 0) return `group_${chat_id}`;
  const known = await readMeta(root, FIRST_PRIVATE);
  const free = !known && await stat(join(sessionDir(root, FIRST_PRIVATE), "meta.json")).then(() => false, (e) => e?.code === "ENOENT");
  const first = known ?? (free ? null : await readMeta(root, FIRST_PRIVATE));
  return free || first?.chat_id === chat_id ? FIRST_PRIVATE : `chat_${chat_id}`;
}

export async function openChat(root: string, chat_id: number): Promise<{ session: string; meta: Meta }> {
  const meta: Meta = { chat_id, status: "idle", last_run_pid: null, last_run_at: null, task_name: null, retry_at: null };
  let session = await chatSession(root, chat_id);
  await ensureSession(root, session);
  if (session === FIRST_PRIVATE) {
    if (!await readMeta(root, session)) {
      const dir = sessionDir(root, session), own = join(dir, `meta.json.${randomUUID()}.tmp`);
      await atomicWrite(own, JSON.stringify(meta));
      try { await link(own, join(dir, "meta.json")); } catch (e: any) { if (e?.code !== "EEXIST") throw e; } finally { await unlink(own); }
    }
    session = await chatSession(root, chat_id);
    await ensureSession(root, session);
  }
  const known = await readMeta(root, session);
  if (known) return { session, meta: known };
  await writeMeta(root, session, meta);
  return { session, meta };
}

export async function settleModes(root: string): Promise<void> {
  await mkdir(root, { recursive: true });
  await chmod(root, 0o700);
  for (const pattern of ["*", "peers/*", "peers/*/*", "sessions/*/*", "consoles/*/*.jsonl"]) {
    for await (const name of new Bun.Glob(pattern).scan({ cwd: root, dot: true, onlyFiles: true })) {
      const file = join(root, name);
      await lstat(file).then((s) => s.isFile() && (s.mode & 0o077) !== 0 ? chmod(file, 0o600) : undefined).catch((e) => { if (e?.code !== "ENOENT") throw e; });
    }
  }
}

export async function appendLine(file: string, line: string): Promise<void> {
  // oxlint-disable-next-line oxc/bad-bitwise-operator -- combine integer open(2) flags, not boolean conditions
  const handle = await open(file, constants.O_WRONLY | constants.O_CREAT | constants.O_APPEND | constants.O_NOFOLLOW, 0o600);
  try { await handle.writeFile(line + "\n", "utf8"); } finally { await handle.close(); }
}

export async function appendOutboxLine(root: string, chat_id: number, line: object): Promise<void> {
  const { session } = await openChat(root, chat_id);
  await appendLine(join(sessionDir(root, session), "outbox.jsonl"), JSON.stringify(line));
}

export async function appendIfExists(file: string, line: string): Promise<boolean> {
  let handle;
  try {
    handle = await open(file, constants.O_WRONLY | constants.O_APPEND);
  } catch (e: any) {
    if (e?.code === "ENOENT") return false;
    throw e;
  }
  try {
    await handle.appendFile(line + "\n", "utf8");
  } finally {
    await handle.close();
  }
  return true;
}
export async function truncateFullyConsumed(file: string, cursorFile: string): Promise<boolean> {
  let cur = 0;
  try { cur = Number(await readFile(cursorFile, "utf8")) || 0; } catch { return false; }
  if (cur <= 0) return false;
  let len = 0;
  try { len = Buffer.byteLength(await readFile(file, "utf8"), "utf8"); } catch { return false; }
  if (cur < len) return false;
  let len2 = 0;
  try { len2 = Buffer.byteLength(await readFile(file, "utf8"), "utf8"); } catch { return false; }
  if (len2 !== len) return false;
  // oxlint-disable-next-line oxc/bad-bitwise-operator -- combine integer open(2) flags, not boolean conditions
  const handle = await open(file, constants.O_WRONLY | constants.O_NOFOLLOW);
  try {
    await atomicWrite(cursorFile, "0");
    if (process.env.PROBE_PAUSE) await new Promise((r) => setTimeout(r, 400));
    if (!process.env.PROBE_NOTRUNC) await handle.truncate(0);
  } finally { await handle.close(); }
  return true;
}
export const LEDGER_ROTATE_BYTES = 10 * 1024 * 1024;
export async function rotateConsumedLedger(file: string, cursorFile: string, threshold = LEDGER_ROTATE_BYTES): Promise<boolean> {
  let size = 0;
  try { size = (await stat(file)).size; } catch { return false; }
  if (size < threshold) return false;
  let cur = 0;
  try { cur = Number(await readFile(cursorFile, "utf8")) || 0; } catch {}
  if (cur < size) return false;
  try { await rename(file, file + ".1"); }
  catch { return false; }
  await atomicWrite(cursorFile, "0");
  return true;
}
export type CursorResetInfo = { file: string; cursor: number; size: number };
export type OnCursorReset = (info: CursorResetInfo) => void | Promise<void>;

export async function repairCursorBeyondEof(file: string, cursorFile: string, onCursorReset?: OnCursorReset): Promise<boolean> {
  let start = 0;
  try { start = Number(await readFile(cursorFile, "utf8")) || 0; } catch {}
  let total = 0;
  try { total = (await stat(file)).size; }
  catch (e) {
    if ((e as any)?.code !== "ENOENT") return false;
  }
  if (start > total) {
    console.error(`[bus] cursor ${start} beyond EOF ${total} for ${file} — file shrank; resetting`);
    await atomicWrite(cursorFile, String(total));
    if (onCursorReset) { try { await onCursorReset({ file, cursor: start, size: total }); } catch (err) { console.error(`[bus] cursor repair for ${file} already succeeded (reset to ${total} above) but the operator notice failed:`, err); } }
    return true;
  }
  return false;
}

export type PeekedLines<T> = { records: T[]; ends: number[]; start: number; consumed: number };
export async function peekNewLines<T = any>(file: string, cursorFile: string, onCursorReset?: OnCursorReset): Promise<PeekedLines<T>> {
  if (await repairCursorBeyondEof(file, cursorFile, onCursorReset)) return { records: [], ends: [], start: 0, consumed: 0 };
  let start = 0;
  try { start = Number(await readFile(cursorFile, "utf8")) || 0; } catch {}
  const none: PeekedLines<T> = { records: [], ends: [], start, consumed: start };
  let buf = "";
  try { buf = await readFile(file, "utf8"); } catch { return none; }
  const total = Buffer.byteLength(buf, "utf8");
  if (start === total) return none;
  const slice = Buffer.from(buf, "utf8").subarray(start).toString("utf8");
  const lastNl = slice.lastIndexOf("\n");
  if (lastNl < 0) return none;
  const complete = slice.slice(0, lastNl);
  const records: T[] = [], ends: number[] = [];
  let pos = start;
  for (const ln of complete.split("\n")) {
    pos += Buffer.byteLength(ln + "\n", "utf8");
    if (!ln.trim()) continue;
    try { records.push(JSON.parse(ln)); ends.push(pos); } catch {}
  }
  return { records, ends, start, consumed: start + Buffer.byteLength(complete + "\n", "utf8") };
}

export async function commitCursorPos(cursorFile: string, pos: number): Promise<void> {
  await atomicWrite(cursorFile, String(pos));
}

export async function readNewLines<T = any>(file: string, cursorFile: string, onCursorReset?: OnCursorReset): Promise<T[]> {
  const { records, start, consumed } = await peekNewLines<T>(file, cursorFile, onCursorReset);
  if (consumed > start) await commitCursorPos(cursorFile, consumed);
  return records;
}

export async function sendToSession(root: string, target: string, text: string): Promise<void> {
  await ensureSession(root, target);
  await appendLine(join(sessionDir(root, target), "inbox.jsonl"), JSON.stringify({ text, from: 0, ts: 0, origin: "sendToSession" }));
}

export async function readContext(root: string, s: string): Promise<string> {
  try { return await readFile(join(sessionDir(root, s), "context.md"), "utf8"); } catch { return ""; }
}
export async function appendContext(root: string, s: string, note: string, budget = 8000): Promise<void> {
  const p = join(sessionDir(root, s), "context.md");
  let cur = await readContext(root, s);
  cur += (cur ? "\n" : "") + `- ${note}`;
  if (cur.length > budget) {
    const head = cur.slice(0, Math.floor(budget * 0.25));
    const tail = cur.slice(-Math.floor(budget * 0.5));
    cur = head + "\n…(compacted)…\n" + tail;
  }
  await atomicWrite(p, cur);
}

export const peerInbox = (root: string, seat: string) => join(root, "peers", seat, "inbox.jsonl");
export const peerLedger = (root: string) => join(root, "peers", "ledger.jsonl");
export const PEER_TEXT_MAX = 2000;
const PEER_SEAT_MAX = 64;

function checkSeat(seat: string): void {
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(seat) || ["all", "everyone", "broadcast"].includes(seat.toLowerCase()))
    throw new Error(`invalid seat name: ${JSON.stringify(seat)}`);
}

export async function peerSend(root: string, from: string, to: string, text: string): Promise<void> {
  checkSeat(from); checkSeat(to);
  const rec = { from, to, ts: new Date().toISOString(), text };
  await mkdir(join(root, "peers", to), { recursive: true });
  const line = JSON.stringify(rec);
  await appendLine(peerLedger(root), line);
  await appendLine(peerInbox(root, to), line);
}

function clipEscaped(s: string): { text: string; clipped: boolean } {
  let used = 0, end = 0;
  for (const ch of s) {
    used += ch === "\u2028" || ch === "\u2029" ? 6 : JSON.stringify(ch).length - 2;
    if (used > PEER_TEXT_MAX) return { text: s.slice(0, end), clipped: true };
    end += ch.length;
  }
  return { text: s, clipped: false };
}

export function framePeerLine(raw: string): string {
  let o: any;
  try { o = JSON.parse(raw); } catch { o = undefined; }
  let out: Record<string, unknown>;
  if (o && typeof o === "object" && !Array.isArray(o)) {
    try {
      const { text, clipped } = clipEscaped(String(o.text ?? ""));
      out = { from: String(o.from ?? "").slice(0, PEER_SEAT_MAX), to: String(o.to ?? "").slice(0, PEER_SEAT_MAX),
        ts: String(o.ts ?? "").slice(0, PEER_SEAT_MAX), text };
      if (clipped) out.clipped = true;
    } catch {
      out = { malformed: true, text: clipEscaped(raw).text };
    }
  } else {
    out = { malformed: true, text: clipEscaped(raw).text };
  }
  return JSON.stringify(out).replace(/\u{2028}/gu, "\\" + "u2028").replace(/\u{2029}/gu, "\\" + "u2029");
}

export async function drainPeerInbox(root: string, seat: string, emit: (line: string) => void | Promise<void>): Promise<number> {
  checkSeat(seat);
  const inbox = peerInbox(root, seat), cursor = inbox + ".cursor";
  await repairCursorBeyondEof(inbox, cursor);
  let start = 0;
  try { start = Number(await readFile(cursor, "utf8")) || 0; } catch {}
  let bytes: Buffer;
  try { bytes = await readFile(inbox); } catch { return 0; }
  const slice = bytes.subarray(start);
  const lastNl = slice.lastIndexOf(10);
  if (lastNl < 0) return 0;
  const complete = slice.subarray(0, lastNl).toString("utf8");
  let n = 0;
  for (const ln of complete.split("\n")) if (ln.trim()) { await emit(framePeerLine(ln)); n++; }
  await atomicWrite(cursor, String(start + lastNl + 1));
  await truncateFullyConsumed(inbox, cursor);
  return n;
}

export const streamEmit = (out: { write(s: string, cb: (e?: Error | null) => void): unknown }) =>
  (line: string) => new Promise<void>((res, rej) => { out.write(line + "\n", (e) => (e ? rej(e) : res())); });

export async function followPeerInbox(root: string, seat: string, emit: (line: string) => void | Promise<void>,
    intervalMs = 1000, signal?: AbortSignal): Promise<void> {
  // oxlint-disable-next-line eslint/no-unmodified-loop-condition -- signal.aborted is flipped by the caller's AbortController
  while (!signal?.aborted) {
    await drainPeerInbox(root, seat, emit);
    await Bun.sleep(intervalMs);
  }
}

if (import.meta.main) {
  const argv = process.argv.slice(2);
  const [verb, target, ...rest] = argv;
  if (verb === "send" && target && rest.length) {
    await sendToSession(defaultRoot(), target, rest.join(" "));
  } else if (verb === "peer-send" && target && rest.length >= 2) {
    try { await peerSend(defaultRoot(), target, rest[0], rest.slice(1).join(" ")); }
    catch (e: any) { console.error(e?.message ?? String(e)); process.exit(1); }
  } else if (verb === "peer-recv" && target) {
    const once = rest.includes("--once");
    const i = rest.indexOf("--interval-ms");
    const ms = i >= 0 ? Number(rest[i + 1]) : 1000;
    const emit = streamEmit(process.stdout);
    try {
      if (once) await drainPeerInbox(defaultRoot(), target, emit);
      else await followPeerInbox(defaultRoot(), target, emit, Number.isFinite(ms) && ms > 0 ? ms : 1000);
    } catch (e: any) { console.error(e?.message ?? String(e)); process.exit(1); }
  } else {
    console.error("usage: bun bus.ts send <target> <text>\n       bun bus.ts peer-send <from> <to> <text...>\n       bun bus.ts peer-recv <seat> [--once] [--interval-ms N]");
    process.exit(1);
  }
}
