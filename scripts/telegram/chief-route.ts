import { selectDecisionNames, pinnedRead, boundedDirectoryNames, reviewedSpecHashes, optionalReturnAgreement, validateCappedFoldProofShape, PINNED_READ_VERSION, returnSha,
  SIGNATURE_DIRS, KEY_FOLDER, CRITIC_FILE, CRITIC_NAME, specsRootOf, keyOf, canonicalDirectoryNames, returnDirectories, checkLatestReturns,
  ledgerDirOf, ledgerEntryNames, ledgerKeyOfFile, parseManifest, memberLedgerState, declaredTickets, FRONT_MATTER, validateCappedLedgerProofShape, LEDGER_READ_VERSION,
  FINDING_LINE, FINDING_SEVERITIES, findingTags, criticRounds, parseResidualLines, decisionName, latestReturnName, memberLedgerName, type Keep,
  type CappedFoldProof, type CappedLedgerProof, type EvidencePin, type EvidenceFilePin, type HistoryPin, type MemberAbsencePin, type ReturnPin } from "../jira/src/release/pinned.ts";
import { isShort, namesKeyToken, normText, parseQuestion, shortAnswer } from "../jira/src/release/verbatim.ts";
import { estimateLine, planOf, traceLint, type Lint } from "../jira/src/release/sign-lint.ts";
import { readOperatorRecords, readSignerState, type ReleaseRecord } from "../jira/src/release/engine-core.ts";
import { specCheck } from "../jira/src/release/spec-sign.ts";
import { loadKey, macOf, mintKey, sign, verify } from "../jira/src/release/ledger.ts";
import { releaseKeyPath } from "../jira/src/release/paths.ts";
import type { SignerState } from "../jira/src/release/signer.ts";
import { join, dirname, basename, resolve, isAbsolute } from "node:path";
import { randomUUID, createHash } from "node:crypto";
import { hostname, homedir } from "node:os";
import { briefTextCounted, knownProject, protectedRanges } from "./key-brief";
import { killTree, SPAWN_OWN_GROUP } from "../lib/kill-tree.mjs";
import { readdir, readFile, stat, lstat, mkdir, open, unlink, copyFile, chmod, rename, rm, rmdir, realpath, appendFile, link, writeFile } from "node:fs/promises";
import { constants } from "node:fs";
import { appendIfExists, atomicWrite, defaultRoot } from "./bus";
import { loadAccess, operatorChatId, type Access } from "./gate";
import { groupChat, isRouteGroup, readKindGroupKeys, readRoutes, routeRows, showText, type GroupState, type RouteGroup, type Routes } from "./routes";
import { BASH_BIN } from "./run";

export type ConsoleReplyFn = (chat_id: number, text: string, consoleName?: string, replyToMessageId?: number) => Promise<void>;
export type ConsoleRouteGate = {
  authorize: (from: number, chat_id: number) => boolean;
  reply: ConsoleReplyFn;
};
export type ConsoleRoute = { kind: "console"; name: string; text: string; thread?: boolean } | { kind: "consoles" };

export type LiveConsole = { name: string; hb: number; bucket: string; project: string };

export type ArmedConsole = LiveConsole & { busy: boolean };

const LIVE_MAX_AGE_MS = 300_000;
const BUSY_MAX_AGE_MS = 1_800_000;
export const BUSY_NOTE = "chief is busy, will pick up on next wait";

export async function liveConsoles(root: string, now = Date.now()): Promise<LiveConsole[]> {
  return (await armedConsoles(root, now)).filter(c => !c.busy).map(({ busy: _busy, ...c }) => c);
}

export async function armedConsoles(root: string, now = Date.now()): Promise<ArmedConsole[]> {
  const dir = join(root, "consoles");
  let files: string[];
  try { files = await readdir(dir); } catch { return []; }
  const live: ArmedConsole[] = [];
  for (const f of files.sort()) {
    if (!f.endsWith(".md.wait")) continue;
    const name = f.slice(0, -8);
    const inbox = consoleInboxPath(root, name);
    if (!inbox) continue;
    let raw: string;
    try { raw = await readFile(inbox + ".wait", "utf8"); } catch { continue; }
    const match = /^hb=(\d+) pid=\d+ key=\S+ tick=(?:ok|fail|-) state=(waiting|sampling|exited)(?: exit=(\S+))?$/.exec(raw.trim());
    if (!match) continue;
    const hb = Number(match[1]);
    const age = now - hb * 1000;
    if (!Number.isSafeInteger(hb) || age < 0 || age >= BUSY_MAX_AGE_MS) continue;
    const exited = match[2] === "exited";
    if (exited && !match[3]?.startsWith("wake-")) continue;
    try { if (!(await stat(inbox)).isFile()) continue; } catch { continue; }
    let meta: { bucket?: string; project?: string } = {};
    try { meta = JSON.parse(await readFile(inbox + ".meta.json", "utf8")); } catch {}
    live.push({ name, hb, busy: exited || age >= LIVE_MAX_AGE_MS, bucket: typeof meta?.bucket === "string" ? meta.bucket : "unknown", project: typeof meta?.project === "string" ? meta.project : "unknown" });
  }
  return live;
}

export function chiefLineage(name: string): { prefix: string; key: string; rank: string } {
  const m = /^([A-Za-z0-9]+)-nextleg-(\d{4}-\d{2}-\d{2})([A-Z]{1,2})-(.+)$/.exec(name);
  if (!m) return { prefix: "", key: `singleton:${name}`, rank: "" };
  return { prefix: m[1], key: `lineage:${m[1]}-${m[4]}`, rank: `${m[2]}${m[3].length}${m[3]}` };
}

export function newestChief<T extends { name: string }>(chiefs: T[]): T | undefined {
  if (new Set(chiefs.map(c => chiefLineage(c.name).key)).size !== 1) return undefined;
  return chiefs.reduce((a, b) => chiefLineage(b.name).rank > chiefLineage(a.name).rank ? b : a);
}

const CHIEF_ALIAS = /^chief:([A-Za-z0-9_.-]+)$/i;

const describeConsoles = (live: (LiveConsole & { busy?: boolean })[]) => live.map(c => `${c.name} — hb=${c.hb} (${new Date(c.hb * 1000).toISOString()}) bucket=${c.bucket} project=${c.project}${c.busy ? " (busy)" : ""}`).join("\n");

export function consoleInboxPath(root: string, name: string): string | null {
  if (name === "" || /[\\/\s]/.test(name) || name.includes("..")) return null;
  return join(root, "consoles", `${name}.md`);
}

async function handoverMarker(inbox: string): Promise<string | null> {
  try { return (await readFile(inbox + ".handover", "utf8")).split("\n", 1)[0].trim(); } catch { return null; }
}

const HANDOVER_MAX_HOPS = 1000;
export async function handoverPath(root: string, name: string): Promise<string[]> {
  const path = [name];
  for (let hop = 0; hop < HANDOVER_MAX_HOPS; hop++) {
    const inbox = consoleInboxPath(root, path.at(-1)!);
    const next = inbox ? await handoverMarker(inbox) : null;
    const nextInbox = next ? consoleInboxPath(root, next) : null;
    if (!next || !nextInbox || path.includes(next) || !(await isFile(nextInbox))) break;
    path.push(next);
  }
  return path;
}

async function handoverSources(root: string, path: string[]): Promise<string[]> {
  const to = path.at(-1)!;
  const sources = new Set(path.slice(0, -1));
  let files: string[] = [];
  try { files = await readdir(join(root, "consoles")); } catch {}
  for (const f of files) {
    if (!f.endsWith(".md.handover")) continue;
    const name = f.slice(0, -".md.handover".length);
    const inbox = consoleInboxPath(root, name);
    if (inbox && await handoverMarker(inbox) === to) sources.add(name);
  }
  sources.delete(to);
  return [...sources];
}

function handoverWindowMs(): number {
  const min = Number(process.env.CHIEF_WAIT_HANDOVER_MIN ?? 60);
  return (Number.isFinite(min) && min > 0 ? min : 60) * 60_000;
}

async function writtenAfterRecentMarker(inbox: string, now: number): Promise<boolean> {
  const [marker, box] = await Promise.all([stat(inbox + ".handover"), stat(inbox)]);
  return box.isFile() && box.mtimeMs >= marker.mtimeMs && now - marker.mtimeMs < handoverWindowMs();
}

const CONFIG_AUDIT_BROADCAST = "[config-audit] ";

async function inboxFollowCursor(inbox: string, size: number): Promise<number> {
  try {
    const raw = (await readFile(inbox + ".cursor", "utf8")).trim();
    if (/^(0|[1-9][0-9]{0,14})$/.test(raw) && Number(raw) <= size) return Number(raw);
  } catch {}
  return 0;
}

async function unreadCompleteLines(inbox: string): Promise<{ text: string; end: number } | null> {
  const buf = await readFile(inbox);
  const start = await inboxFollowCursor(inbox, buf.length);
  const end = buf.lastIndexOf(0x0a) + 1;
  if (end <= start) return null;
  const lines = buf.subarray(start, end - 1).toString("utf8").split("\n").filter(l => !l.startsWith(CONFIG_AUDIT_BROADCAST));
  return lines.length ? { text: lines.join("\n"), end } : null;
}

export async function forwardAfterHandover(root: string, path: string[], now = Date.now()): Promise<void> {
  const to = path.at(-1)!;
  const target = consoleInboxPath(root, to);
  if (!target) return;
  for (const from of await handoverSources(root, path)) {
    const inbox = consoleInboxPath(root, from);
    if (!inbox) continue;
    try {
      const unread = await writtenAfterRecentMarker(inbox, now) ? await unreadCompleteLines(inbox) : null;
      if (!unread) continue;
      if (!(await appendIfExists(target, unread.text))) return;
      await atomicWrite(inbox + ".cursor", `${unread.end}\n`);
    } catch (e) { console.error(`[chief-route] could not forward ${from}'s unread lines to ${to}: ${e}`); }
  }
}

export const foldLine = (text: string): string => text.trim().replace(/\r?\n/g, " ⏎ ");

const hhmm = (d = new Date()) => `${String(d.getUTCHours()).padStart(2, "0")}:${String(d.getUTCMinutes()).padStart(2, "0")}Z`;

const ASK_TEXT = /^\s*(?:\(\d+\/\d+\)\s*)?(?:\d+[.)]\s*)?Needs you:/m;
const asksFile = (root: string) => join(root, "consoles", "asks.ndjson");
type AskRow = { ask: string; id: number; chat: number; group?: number; console?: string; at: string; quote: string };
const askQuote = (text: string): string => text.split("\n", 1)[0].trim().slice(0, 200);
const askKey = (s: string): string => s.replace(/[^\p{L}\p{N}]+/gu, "").toLowerCase();
const sameQuote = (a: string, b: string): boolean => { const x = askKey(a), y = askKey(b); return x.length > 0 && y.length > 0 && (x.startsWith(y) || y.startsWith(x)); };

async function readAskRows(root: string): Promise<{ asks: AskRow[]; answered: Set<number> }> {
  const asks: AskRow[] = []; const answered = new Set<number>();
  const raw = await readFile(asksFile(root), "utf8").catch((e: NodeJS.ErrnoException) => { if (e.code === "ENOENT") return ""; throw e; });
  for (const line of raw.split("\n")) {
    try {
      const row = JSON.parse(line);
      if (typeof row?.ask === "string" && Number.isSafeInteger(row.chat) && typeof row.quote === "string") asks.push({ ...row, id: asks.length + 1 });
      else if (Number.isSafeInteger(row?.answered)) answered.add(row.answered);
    } catch {}
  }
  return { asks, answered };
}

export async function recordAsk(root: string, chat: number, text: string, consoleName?: string, group?: number): Promise<void> {
  if (!ASK_TEXT.test(text)) return;
  try {
    await mkdir(join(root, "consoles"), { recursive: true });
    await appendFile(asksFile(root), JSON.stringify({ ask: randomUUID(), chat, ...(group !== undefined ? { group } : {}), ...(consoleName ? { console: consoleName } : {}), at: new Date().toISOString(), quote: askQuote(text) }) + "\n");
  } catch (e) { console.error(`[chief-route] ask not recorded: ${e instanceof Error ? e.message : e}`); }
}

async function bindAsk(root: string, msg: { chat_id: number; reply_to_message_id?: number; reply_to_text?: string }, consoles: string[]): Promise<{ tag: string; close: () => Promise<void> }> {
  const none = { tag: "", close: async () => {} };
  try {
    const { asks, answered } = await readAskRows(root);
    const here = asks.filter(a => a.chat === msg.chat_id || a.group === msg.chat_id);
    const isOpen = (a: AskRow) => !answered.has(a.id) && (a.console === undefined || consoles.includes(a.console));
    const replyText = msg.chat_id > 0 ? msg.reply_to_text?.replace(/^\(the [a-z][a-z0-9-]* group did not take this\)\s*/, "") : msg.reply_to_text;
    const quoted = replyText ? here.filter(a => sameQuote(a.quote, replyText)) : [];
    const pool = msg.reply_to_message_id != null ? (quoted.some(a => answered.has(a.id)) ? [] : quoted.filter(isOpen)) : here.filter(isOpen);
    if (pool.length === 1) {
      const id = pool[0].id;
      return { tag: ` answers=${id}`, close: () => appendFile(asksFile(root), JSON.stringify({ answered: id, at: new Date().toISOString() }) + "\n") };
    }
    return pool.length > 1 ? { tag: ` ambiguous-answer=${pool.map(a => a.id).join(",")}`, close: async () => {} } : none;
  } catch (e) { console.error(`[chief-route] ask binding skipped: ${e instanceof Error ? e.message : e}`); return none; }
}

export function staleConsoleCommand(ts?: number): boolean {
  const configured = Number(process.env.TELEGRAM_VERB_MAX_AGE_S ?? 300);
  const maxAge = Number.isSafeInteger(configured) && configured > 0 ? configured : 300;
  const age = Date.now() / 1000 - (ts ?? 0);
  return !Number.isSafeInteger(ts) || age < -5 || age > maxAge;
}

export async function routeFleetCommand(
  root: string,
  msg: { from: number; chat_id: number; ts?: number; message_id?: number; reply_to_message_id?: number },
  route: Extract<import("./router").Route, { kind: "fleet" }>,
  gate: ConsoleRouteGate,
): Promise<void> {
  if (!gate.authorize(msg.from, msg.chat_id)) return;
  const reply: ConsoleReplyFn = (chat, text, name) => gate.reply(chat, text, name, msg.message_id);
  if (staleConsoleCommand(msg.ts)) {
    await reply(msg.chat_id, "⚠️ stale, resend — nothing was queued.");
    return;
  }
  const pinned = msg.reply_to_message_id == null ? null : await consoleReplyTarget(root, msg.chat_id, msg.reply_to_message_id);
  const live = await armedConsoles(root);
  const target = pinned ? live.find(c => c.name === pinned) : live.length === 1 ? live[0] : undefined;
  if (!target) {
    await reply(msg.chat_id, pinned ? `⚠️ chief ${pinned} is stale or not live — nothing was queued.` : live.length > 1 ? `More than one chief is live; reply to its announcement or answer:\n${describeConsoles(live)}` : "⚠️ no live chief — nothing was queued.");
    return;
  }
  const text = route.verb === "status" ? "fleet status" : `${route.verb}${route.worker ? ` ${route.worker}` : ""}`;
  await routeToConsole(root, msg, { kind: "console", name: target.name, text, thread: true }, (chat, ack, name) => reply(chat, name ? `queued ${text} → chief ${name}${ack.includes(BUSY_NOTE) ? ` — ${BUSY_NOTE}` : ""}` : ack, name));
}

export type ApproveRoute = Extract<import("./router").Route, { kind: "approve" }>;
export type ApproveMsg = { from: number; chat_id: number; message_id?: number; reply_to_message_id?: number; reply_to_bot?: boolean; reply_to_text?: string; forwarded?: boolean; caption?: boolean };
const APPROVE_REQUEST = /^outside-approve-request ([1-9][0-9]{0,5}) ([0-9a-f]{40})$/;
export const APPROVE_GH_TIMEOUT_MS = 20_000;
const APPROVALS_FILE = "outside-pr-approvals.jsonl";

async function livePr(pr: number, timeoutMs: number): Promise<{ state: string; head: string } | null> {
  try {
    const p = Bun.spawn(["gh", "pr", "view", String(pr), "--json", "state,headRefOid"], { ...SPAWN_OWN_GROUP, cwd: join(import.meta.dir, "../.."), stdin: "ignore", stdout: "pipe", stderr: "ignore" });
    let timer: ReturnType<typeof setTimeout> | undefined;
    const timedOut = new Promise<null>(done => { timer = setTimeout(() => { killTree(p.pid, (s: string) => p.kill(s as any)); done(null); }, timeoutMs); });
    const out = await Promise.race([Promise.all([new Response(p.stdout).text(), p.exited]), timedOut]).finally(() => clearTimeout(timer));
    if (!out || out[1] !== 0) return null;
    const j = JSON.parse(out[0]);
    return j && typeof j === "object" && typeof j.state === "string" && typeof j.headRefOid === "string" && /^[0-9a-f]{40}$/.test(j.headRefOid) ? { state: j.state, head: j.headRefOid } : null;
  } catch { return null; }
}

export async function routeApprove(msg: ApproveMsg, route: ApproveRoute, gate: ConsoleRouteGate, opts: { ghTimeoutMs?: number; replyChat?: boolean } = {}): Promise<void> {
  if (!gate.authorize(msg.from, msg.chat_id)) return;
  if (msg.forwarded === true || msg.caption !== false) return;
  const say = async (text: string) => {
    try { await gate.reply(msg.chat_id, text, undefined, msg.message_id); }
    catch (e) { console.error(`[chief-route] approve reply could not be delivered for chat ${msg.chat_id}: ${e}`); }
  };
  const refuse = (why: string) => say(`⚠️ approve: ${why} — nothing stored.`);
  if (!opts.replyChat && msg.chat_id !== operatorChatId(await loadAccess())) return refuse("it works only in the operator's own chat or a reply group");
  const asked = typeof msg.reply_to_text === "string" ? APPROVE_REQUEST.exec(msg.reply_to_text.split("\n", 1)[0]) : null;
  if (msg.reply_to_message_id == null || msg.reply_to_bot !== true || !asked) return refuse("reply to the outside-approve-request message from the bot");
  const [, askedPr, sha] = asked;
  if (Number(askedPr) !== route.pr) return refuse(`that request is for PR ${askedPr}, not PR ${route.pr}`);
  if (route.prefix.length < 7) return refuse("the sha prefix must be at least 7 hex");
  if (!sha.startsWith(route.prefix)) return refuse(`${route.prefix} is not a prefix of the requested sha ${sha.slice(0, 7)}`);
  if (!Number.isSafeInteger(msg.message_id) || (msg.message_id as number) <= 0) return refuse("this message has no message id, so the approval cannot be recorded");
  const live = await livePr(route.pr, opts.ghTimeoutMs ?? APPROVE_GH_TIMEOUT_MS);
  if (!live) return say(`⚠️ approve: cannot read PR ${route.pr}; nothing stored`);
  if (live.state !== "OPEN") return refuse(`PR ${route.pr} is not open (${live.state})`);
  if (live.head !== sha) return refuse(`PR ${route.pr}'s head changed since the request (now ${live.head.slice(0, 7)}, requested ${sha.slice(0, 7)}); ask the chief for a new request`);
  const home = process.env.HOME;
  if (!home || !isAbsolute(home)) return refuse("HOME is not set");
  const store = join(home, ".himmel", APPROVALS_FILE);
  let prior = "";
  try { prior = await readFile(store, "utf8"); }
  catch (e) { if ((e as NodeJS.ErrnoException).code !== "ENOENT") { console.error(`[chief-route] approve could not read ${store}: ${e}`); return refuse("cannot read the approval file"); } }
  for (const line of prior.split("\n")) {
    let row: any; try { row = JSON.parse(line); } catch { continue; }
    if (row && row.pr === route.pr && row.head === sha && row.stage === "review" && row.message_id != null) return say(`PR ${route.pr} at ${sha.slice(0, 7)} is already approved (message ${row.message_id}); nothing new stored.`);
  }
  const row = { v: 1, ts: new Date().toISOString(), host: hostname(), source: "telegram-approve", kind: "approval", pr: route.pr, head: sha, stage: "review", from: msg.from, chat: msg.chat_id, message_id: msg.message_id };
  try {
    await mkdir(dirname(store), { recursive: true, mode: 0o700 });
    const fh = await open(store, "a", 0o600);
    try { await fh.write(JSON.stringify(row) + "\n"); } finally { await fh.close(); }
  } catch (e) { console.error(`[chief-route] approve could not write ${store}: ${e}`); return refuse("the approval could not be written"); }
  await say(`✅ approved PR ${route.pr} at ${sha.slice(0, 7)} (review stage); the review may now run at this exact head.`);
}

const T3_THREAD_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const T3_CHIEF_NAME = /^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$/;
const T3_SEND_SH = join(import.meta.dir, "../t3/t3-send.sh");
const T3_SEND_KILL_MS = 60_000;
export type T3Send = (threadId: string, text: string) => Promise<{ ok: boolean; detail: string }>;

function t3ChiefPath(root: string, name: string): string | null {
  return T3_CHIEF_NAME.test(name) && !name.includes("..") && consoleInboxPath(root, name) ? join(root, "consoles", `${name}.t3.json`) : null;
}

export async function readT3Chief(root: string, name: string): Promise<string | null> {
  const file = t3ChiefPath(root, name);
  if (!file) return null;
  try {
    const { thread } = JSON.parse(await readFile(file, "utf8"));
    return typeof thread === "string" && T3_THREAD_ID.test(thread) ? thread : null;
  } catch { return null; }
}

export async function registerT3Chief(root: string, name: string, thread: string): Promise<void> {
  const file = t3ChiefPath(root, name);
  if (!file) throw new Error(`not a chief name: ${name}`);
  if (!T3_THREAD_ID.test(thread)) throw new Error(`not a T3 thread id: ${thread}`);
  await mkdir(dirname(file), { recursive: true });
  await atomicWrite(file, JSON.stringify({ thread }));
}

export async function unregisterT3Chief(root: string, name: string): Promise<void> {
  const file = t3ChiefPath(root, name);
  if (!file) throw new Error(`not a chief name: ${name}`);
  await rm(file, { force: true });
}

export const spawnT3Send = async (threadId: string, text: string, killMs = T3_SEND_KILL_MS): ReturnType<T3Send> => {
  if (!T3_THREAD_ID.test(threadId)) return { ok: false, detail: "not a T3 thread id" };
  try {
    const p = Bun.spawn([BASH_BIN, T3_SEND_SH, threadId, "-"], { ...SPAWN_OWN_GROUP, stdin: Buffer.from(text), stdout: "ignore", stderr: "pipe", env: { ...process.env, T3_SEND_TIMEOUT: process.env.T3_SEND_TIMEOUT ?? "45" } });
    let timer: ReturnType<typeof setTimeout> | undefined;
    const timedOut = new Promise<null>(done => { timer = setTimeout(() => { killTree(p.pid, (s: string) => p.kill(s as any)); done(null); }, killMs); });
    const out = await Promise.race([Promise.all([new Response(p.stderr).text(), p.exited]), timedOut]).finally(() => clearTimeout(timer));
    if (!out) return { ok: false, detail: "the T3 send timed out; WRITE_STATE: unknown" };
    const [err, code] = out;
    if (code === 0) return { ok: true, detail: "" };
    const shown = err.split("\n").map(l => l.trim()).filter(Boolean).join(" | ").slice(0, 300) || `t3-send exited ${code}`;
    return { ok: false, detail: /WRITE_STATE: unknown/.test(err) && !shown.includes("WRITE_STATE: unknown") ? `${shown} | WRITE_STATE: unknown` : shown };
  } catch (e) { return { ok: false, detail: e instanceof Error ? e.message : String(e) }; }
};

const SCOPE_LINT = join(import.meta.dir, "../lint/check-chief-scope-pushback.sh");
const scopeAskDir = (root: string) => join(root, "consoles", "scope-asks");
const scopeAskPath = (root: string, chat: number, name: string) => join(scopeAskDir(root), `${chat}_${name}.txt`);

async function noteScopeAsk(root: string, chat: number, name: string, text: string): Promise<void> {
  try {
    await mkdir(scopeAskDir(root), { recursive: true });
    await appendFile(scopeAskPath(root, chat, name), `${text}\n`, { mode: 0o600 });
  } catch (e) { console.error(`[chief-route] scope ask not recorded: ${e instanceof Error ? e.message : e}`); }
}

async function pendingScopeAsk(root: string, chat: number, name?: string): Promise<string | undefined> {
  if (name) return scopeAskPath(root, chat, name);
  const all = (await readdir(scopeAskDir(root)).catch(e => { if (e.code === "ENOENT") return []; throw e; })).filter(f => f.startsWith(`${chat}_`) && f.endsWith(".txt"));
  if (all.length > 1) console.error("[chief-route] scope pushback not checked: more than one chief has a pending ask in this chat; reply with --chief <name>");
  return all.length === 1 ? join(scopeAskDir(root), all[0]) : undefined;
}

async function checkScopePushback(root: string, chat: number, reply: string, name?: string, kind?: string, receiptOnly?: boolean): Promise<void> {
  if (kind !== "chief-reply" || receiptOnly) return;
  const claimed = join(scopeAskDir(root), `claim-${randomUUID()}`);
  const answer = `${claimed}.reply`;
  try {
    const ask = await pendingScopeAsk(root, chat, name);
    if (!ask || !await rename(ask, claimed).then(() => true, e => { if (e.code === "ENOENT") return false; throw e; })) return;
    await atomicWrite(answer, reply);
    const p = Bun.spawn([BASH_BIN, SCOPE_LINT, claimed, answer], { stdout: "pipe", stderr: "pipe" });
    const [out, err, rc] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text(), p.exited]);
    if (rc === 1) console.error(`[chief-route] scope pushback: ${out.trim().replace(`${answer}: `, "")}`);
    else if (rc !== 0) console.error(`[chief-route] scope pushback not checked (rc=${rc}): ${err.trim()}`);
  } catch (e) { console.error(`[chief-route] scope pushback not checked: ${e instanceof Error ? e.message : e}`); }
  finally { await Promise.all([claimed, answer].map(f => rm(f, { force: true }).catch(() => {}))); }
}

async function bridgeQuote(root: string, msg: { chat_id: number; reply_to_message_id?: number; reply_to_text?: string }): Promise<string | undefined> {
  if (!msg.reply_to_text || msg.reply_to_message_id == null) return undefined;
  return await sentRecord(root, msg.chat_id, msg.reply_to_message_id) ? msg.reply_to_text : undefined;
}

export async function routeToConsole(
  root: string,
  msg: { from: number; chat_id: number; reply_to_message_id?: number; reply_to_text?: string },
  route: ConsoleRoute,
  reply: ConsoleReplyFn,
  t3Send: T3Send = spawnT3Send,
): Promise<void> {
  const say = async (text: string, name?: string) => {
    try { await reply(msg.chat_id, text, name); }
    catch (e) { console.error(`[poller] console reply could not be delivered for chat ${msg.chat_id}: ${e}`); }
  };
  if (route.kind === "consoles") {
    const live = await liveConsoles(root);
    await say(live.length ? describeConsoles(live) : "⚠️ no live chief — nothing was sent.");
    return;
  }
  let name = route.name;
  let text = route.text;
  let file = name ? consoleInboxPath(root, name) : null;
  const named = file && await stat(file).then(s => s.isFile(), () => false);
  const t3Thread = !named && name ? await readT3Chief(root, name) : null;
  if (t3Thread) {
    const quoteText = await bridgeQuote(root, msg);
    const t3Tag = (msg.reply_to_message_id == null ? "" : ` reply_to=${msg.reply_to_message_id}`) + (quoteText ? ` quote=${JSON.stringify(foldLine(quoteText).replace(/\]/g, ")"))}` : "");
    const bound = await bindAsk(root, msg, [name]);
    const sent = await t3Send(t3Thread, `[telegram from=${msg.from} chat=${msg.chat_id}${t3Tag}${bound.tag}] ${foldLine(text)}`);
    if (!sent.ok) { await say(`⚠️ T3 chief "${name}" did not take the message (${sent.detail || "send failed"})${/WRITE_STATE: unknown/.test(sent.detail) ? " — it may have arrived, check the thread" : " — nothing was sent"}.`); return; }
    await noteScopeAsk(root, msg.chat_id, name, text);
    try { await bound.close(); } catch (e) { console.error(`[chief-route] ask not closed: ${e instanceof Error ? e.message : e}`); }
    await say(`→ T3 chief ${name}`, name);
    return;
  }
  if (!named) {
    if (route.thread) { await say(`⚠️ no chief "${name}" has an armed inbox — nothing was sent.`); return; }
    const live = await armedConsoles(root);
    const alias = CHIEF_ALIAS.exec(name || text.split(/\s/, 1)[0]);
    if (alias) {
      if (!name) { name = alias[0]; text = text.slice(alias[0].length).trim(); }
      if (!text) { await say(`⚠️ no message after "${name}" — nothing was sent.`); return; }
      const want = alias[1].toLowerCase();
      const hits = live.filter(c => c.bucket.toLowerCase() === want || chiefLineage(c.name).prefix.toLowerCase() === want);
      const newest = newestChief(hits);
      if (!newest) {
        await say(hits.length ? `More than one chief lineage matches "${name}"; choose /chief <name> <text>:\n${describeConsoles(hits)}` : `⚠️ no live chief for "${name}" — nothing was sent.`);
        return;
      }
      name = newest.name;
    } else if (live.length === 1) {
      text = name ? `${name} ${text}` : text;
      name = live[0].name;
    } else {
      const frag = name && name.length >= 2 ? name.toLowerCase() : "";
      const tiers = frag ? [
        (c: ArmedConsole) => c.name.includes(name!),
        (c: ArmedConsole) => c.name.toLowerCase().startsWith(frag) || c.name.toLowerCase().endsWith(frag),
        (c: ArmedConsole) => c.name.toLowerCase().includes(frag),
      ] : [];
      const hits = tiers.map(t => live.filter(t)).find(h => h.length) ?? [];
      const pinned = hits.length > 1 ? newestChief(hits) : hits[0];
      const newest = newestChief(live);
      if (pinned) {
        if (hits.length > 1) text = name ? `${name} ${text}` : text;
        name = pinned.name;
      } else if (!hits.length && newest) {
        text = name ? `${name} ${text}` : text;
        name = newest.name;
      } else {
        await say(hits.length > 1 ? `More than one chief matches "${name}"; choose /chief <name> <text>:\n${describeConsoles(hits)}` : live.length ? `More than one chief is live; choose /chief <name> <text>:\n${describeConsoles(live)}` : `⚠️ no live chief${name ? ` (requested "${name}")` : ""} — nothing was sent.`);
        return;
      }
    }
    file = consoleInboxPath(root, name);
  }
  if (!file) return;
  const addressed = name;
  const path = await handoverPath(root, name);
  name = path.at(-1)!;
  file = consoleInboxPath(root, name)!;
  await forwardAfterHandover(root, path);
  const quoteText = await bridgeQuote(root, msg);
  const replyTag = (msg.reply_to_message_id == null ? "" : ` reply_to=${msg.reply_to_message_id}`) + (quoteText ? ` quote=${JSON.stringify(foldLine(quoteText).replace(/\]/g, ")"))}` : "");
  const bound = await bindAsk(root, msg, path);
  const delivered = await appendIfExists(file, `- ${hhmm()} [telegram from=${msg.from} chat=${msg.chat_id}${replyTag}${bound.tag}] ${foldLine(text)}`);
  if (!delivered) { await say(`⚠️ no chief "${name}" is listening (it has not armed its inbox) — nothing was sent.`); return; }
  await noteScopeAsk(root, msg.chat_id, name, text);
  try { await bound.close(); } catch (e) { console.error(`[chief-route] ask not closed: ${e instanceof Error ? e.message : e}`); }
  const busy = (await armedConsoles(root)).some(c => c.name === name && c.busy);
  await say(`→ chief ${name}${name !== addressed ? ` (${addressed} handed over)` : ""}${busy ? ` — queued, ${BUSY_NOTE}` : ""}`, name);
}

function replyPath(root: string, chat: number, message: number): string | null {
  if (!Number.isSafeInteger(chat) || chat === 0 || !Number.isSafeInteger(message) || message <= 0) return null;
  return join(root, "consoles", "replies", `${chat}_${message}.json`);
}

export async function rememberConsoleReply(root: string, chat: number, message: number, name: string, requestId?: string, requestHash?: string): Promise<void> {
  const file = replyPath(root, chat, message);
  if (!file || typeof name !== "string" || !consoleInboxPath(root, name)) return;
  await mkdir(dirname(file), { recursive: true });
  await atomicWrite(file, JSON.stringify({ name, ...(requestId ? { request_id: requestId, request_hash: requestHash } : {}) }));
  if (requestId) await indexOwedReceipt(root, chat, message, name, requestId, requestHash);
}

export async function indexOwedReceipt(root: string, chat: number, message: number, name: string, requestId: string, requestHash?: string): Promise<void> {
  if (!/^[a-f0-9]{64}-[0-9]+$/.test(requestId)) return;
  const index = join(root, 'consoles', 'owed-receipts');
  await mkdir(index, { recursive: true });
  await atomicWrite(join(index, `${chat}_${requestId}.json`), JSON.stringify({ name, message, request_id: requestId, request_hash: requestHash }));
}

export const SENT_LEDGER_MAX_RECORDS = 5000;
export const SENT_LEDGER_MAX_AGE_MS = 14 * 24 * 3600 * 1000;
const SENT_TEXT_BYTES = 1024;
const SENT_PRUNE_EVERY = 200;
let sentSincePrune = -1;
export type SentRecord = { at: string; message_id: number; chat: number; kind: string | null; console: string | null; ticket: string | null; pr: number | null; text: string };
export const sentLedgerPath = (root: string): string => join(root, "sent-ledger.jsonl");
function firstBytes(text: string, n: number): string {
  const b = Buffer.from(text, "utf8");
  return b.length <= n ? text : b.subarray(0, n).toString("utf8").replace(/�+$/, "");
}
let sentLedgerChain: Promise<unknown> = Promise.resolve();
function withSentLedgerLock<T>(fn: () => Promise<T>): Promise<T> {
  const run = sentLedgerChain.then(fn, fn);
  sentLedgerChain = run.catch(() => undefined);
  return run;
}
export function pruneSentLedger(root: string, now = Date.now()): Promise<void> {
  return withSentLedgerLock(() => pruneSentLedgerLocked(root, now));
}
async function pruneSentLedgerLocked(root: string, now: number): Promise<void> {
  let raw = "";
  try { raw = await readFile(sentLedgerPath(root), "utf8"); } catch { return; }
  const keep = raw.split("\n").filter((l) => {
    if (!l.trim()) return false;
    try { return now - Date.parse(JSON.parse(l).at) <= SENT_LEDGER_MAX_AGE_MS; } catch { return false; }
  }).slice(-SENT_LEDGER_MAX_RECORDS);
  await atomicWrite(sentLedgerPath(root), keep.length ? keep.join("\n") + "\n" : "");
}
export async function rememberSent(root: string, chat: number, message: number, o: { console?: string; kind?: string; text: string; requestId?: string; requestHash?: string }, now = Date.now()): Promise<void> {
  if (o.console) await rememberConsoleReply(root, chat, message, o.console, o.requestId, o.requestHash);
  if (!Number.isSafeInteger(chat) || chat === 0 || !Number.isSafeInteger(message) || message <= 0) return;
  const pr = /\bPR #?([0-9]{1,7})\b/.exec(o.text)?.[1];
  const rec: SentRecord = {
    at: new Date(now).toISOString(), message_id: message, chat,
    kind: o.kind && KIND_RE.test(o.kind) ? o.kind : null,
    console: o.console && consoleInboxPath(root, o.console) ? o.console : null,
    ticket: /\b[A-Z][A-Z0-9]{1,15}-[0-9]{1,7}\b/.exec(o.text)?.[0] ?? null,
    pr: pr ? Number(pr) : null,
    text: firstBytes(o.text, SENT_TEXT_BYTES),
  };
  await mkdir(root, { recursive: true });
  await withSentLedgerLock(async () => {
    await appendFile(sentLedgerPath(root), JSON.stringify(rec) + "\n", { mode: 0o600 });
    sentSincePrune++;
    if (sentSincePrune === 0 || sentSincePrune >= SENT_PRUNE_EVERY) { sentSincePrune = 1; await pruneSentLedgerLocked(root, now); }
  });
}
export async function sentSince(root: string, chat: number, sinceMs: number): Promise<SentRecord[]> {
  let raw = "";
  try { raw = await readFile(sentLedgerPath(root), "utf8"); } catch { return []; }
  const out: SentRecord[] = [];
  for (const l of raw.split("\n")) {
    try { const r = JSON.parse(l); if (r.chat === chat && Date.parse(r.at) >= sinceMs) out.push(r); } catch {}
  }
  return out;
}
export async function sentRecord(root: string, chat: number, message: number): Promise<SentRecord | null> {
  let raw = "";
  try { raw = await readFile(sentLedgerPath(root), "utf8"); } catch { return null; }
  const lines = raw.split("\n");
  for (let i = lines.length - 1; i >= 0; i--) {
    if (!lines[i].trim()) continue;
    try { const r = JSON.parse(lines[i]); if (r.chat === chat && r.message_id === message) return r; } catch {}
  }
  return null;
}

export async function consoleReplyTarget(root: string, chat: number, message: number): Promise<string | null> {
  const file = replyPath(root, chat, message);
  if (!file) return null;
  try {
    const { name } = JSON.parse(await readFile(file, "utf8"));
    return typeof name === "string" && consoleInboxPath(root, name) ? name : null;
  } catch { return null; }
}

export const CHIEF_KEYBOARD = { inline_keyboard: [[{ text: "Send to chief", callback_data: "chief:send" }, { text: "Choose chief", callback_data: "chief:pick" }]] };

const CHIEF_BUTTON = /^chief:(send|pick|to:([A-Za-z0-9_.-]{1,55}))$/;

export type ChiefTap = { callback_id: string; from: number; chat_id: number; data: string };
export type ChiefTapDeps = {
  root: string;
  authorize: (from: number, chat_id: number) => boolean;
  prompt: (chat_id: number, text: string) => Promise<number | null>;
  picker: (chat_id: number, text: string, markup: object) => Promise<boolean>;
  answer: (callback_id: string, text: string) => Promise<void>;
};

export function makeChiefTap(deps: ChiefTapDeps): ((tap: ChiefTap) => boolean) & { idle: () => Promise<void> } {
  const inflight = new Set<Promise<void>>();
  const answer = (id: string, text: string) => deps.answer(id, text).catch(() => {});
  const ask = async (tap: ChiefTap, name: string) => {
    const mid = await deps.prompt(tap.chat_id, `Message for chief ${name}:`);
    if (mid != null) await rememberConsoleReply(deps.root, tap.chat_id, mid, name);
    await answer(tap.callback_id, mid != null ? "Reply with your message" : "Could not ask for the message");
  };
  const handle = async (tap: ChiefTap, m: RegExpExecArray) => {
    if (!deps.authorize(tap.from, tap.chat_id)) { await answer(tap.callback_id, "Not authorized."); return; }
    const live = (await armedConsoles(deps.root)).sort((a, b) => chiefLineage(b.name).rank.localeCompare(chiefLineage(a.name).rank) || a.name.localeCompare(b.name));
    if (!live.length) { await answer(tap.callback_id, "No live chief."); return; }
    if (m[1] === "send" && newestChief(live)) { await ask(tap, newestChief(live)!.name); return; }
    if (m[1].startsWith("to:")) {
      if (!live.some(c => c.name === m[2])) { await answer(tap.callback_id, "That chief is no longer live."); return; }
      await ask(tap, m[2]);
      return;
    }
    const buttons = live.filter(c => CHIEF_BUTTON.test(`chief:to:${c.name}`)).map(c => [{ text: c.name, callback_data: `chief:to:${c.name}` }]);
    const ok = buttons.length > 0 && await deps.picker(tap.chat_id, "Which chief? Newest first.", { inline_keyboard: buttons });
    await answer(tap.callback_id, ok ? "Pick a chief" : "Could not list the chiefs");
  };
  const tap = (t: ChiefTap): boolean => {
    const m = CHIEF_BUTTON.exec(t.data);
    if (!m) return false;
    const run: Promise<void> = handle(t, m).catch(e => console.error(`[chief-route] chief button failed: ${e}`)).finally(() => inflight.delete(run));
    inflight.add(run);
    return true;
  };
  return Object.assign(tap, { idle: async () => { while (inflight.size) await Promise.all([...inflight]); } });
}

function inboxIdentity(inbox: string): { root: string; name: string } {
  const path = resolve(inbox);
  const root = dirname(dirname(path));
  const name = basename(path).replace(/\.md$/, "");
  if (consoleInboxPath(root, name) !== path) throw new Error("not a console inbox path");
  return { root, name };
}

export async function registerConsole(inbox: string, bucket: string, project: string): Promise<void> {
  inboxIdentity(inbox);
  await mkdir(dirname(inbox), { recursive: true });
  await atomicWrite(inbox + ".meta.json", JSON.stringify({ bucket, project }));
}

export async function announceConsole(inbox: string): Promise<void> {
  const { root, name } = inboxIdentity(inbox);
  if (!(await liveConsoles(root)).some(c => c.name === name)) return;
  const chat = operatorChatId(await loadAccess());
  if (chat === null) return;
  const marker = inbox + ".announced";
  let claim;
  try { claim = await open(marker, "wx"); }
  catch (e: any) { if (e.code === "EEXIST") return; throw e; }
  await claim.close();
  try {
    const { replyViaOutbox } = await import("./poller");
    await replyViaOutbox(root, chat, `Chief ${name} is live — just send /chief <text>`, name, undefined, CHIEF_KEYBOARD);
  } catch (e) { await unlink(marker); throw e; }
}

async function currentConsoleName(root: string): Promise<string | undefined> {
  try {
    const p = Bun.spawn([BASH_BIN, "-c", '. "$1"; current_session_name', "chief-reply", join(import.meta.dir, "../lib/session-name.sh")], { stdout: "pipe", stderr: "ignore" });
    const name = (await new Response(p.stdout).text()).trim();
    const file = consoleInboxPath(root, name);
    if (await p.exited === 0 && file && await stat(file).then(s => s.isFile(), () => false)) return name;
  } catch {}
  return undefined;
}

export const SATELLITE_ID = /^assist_satellite\.[a-z0-9_]+$/;

export async function speakOnSatellite(satellite: string, text: string, env: Record<string, string | undefined> = process.env, fetchFn: typeof fetch = fetch): Promise<void> {
  if (!SATELLITE_ID.test(satellite)) throw new Error(`not an assist_satellite entity id: ${satellite}`);
  const base = env.HA_URL?.replace(/\/+$/, "");
  if (!base || !env.HA_TOKEN) throw new Error("HA_URL and HA_TOKEN are required to speak on a satellite");
  const res = await fetchFn(`${base}/api/services/assist_satellite/announce`, {
    method: "POST",
    headers: { authorization: `Bearer ${env.HA_TOKEN}`, "content-type": "application/json" },
    body: JSON.stringify({ entity_id: satellite, message: foldLine(text) }),
  });
  if (!res.ok) throw new Error(`Home Assistant announce failed: HTTP ${res.status}`);
}

export const MAX_SEND_BYTES = 50 * 1024 * 1024;
const esc = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

const NOT_FOR_SIGNATURE = "Not for signature";
const CLEAN = { spec: "SPEC CLEAN", plan: "PLAN CLEAN" } as const;
const FINDINGS = { spec: /^SPEC FINDINGS \d+$/, plan: /^PLAN FINDINGS \d+$/ } as const;
export const CRITIC_ROUND_CAP = 5;
const LEGACY_ROUND_CAP = 3;
export const ROUND_CAPS = {
  S: 3,
  M: 5,
  L: 6,
  XL: 6,
} as const;
export const MICRO_DIFF_CAP = 15;
const BANDS = ["XS", "S", "M", "L", "XL"];
type Kind = "spec" | "plan";
type Rule = { cap: number; legacy: boolean };
const LEGACY_RULE: Rule = { cap: CRITIC_ROUND_CAP, legacy: true };
const floorOf = (r: Rule) => r.legacy ? LEGACY_ROUND_CAP : r.cap;
const tableCap = (size: unknown): number => typeof size === "string" && Object.hasOwn(ROUND_CAPS, size) ? ROUND_CAPS[size as keyof typeof ROUND_CAPS] : CRITIC_ROUND_CAP;
const PIN_FIELDS = ["cap", "cap_size", "cap_reason", "estimate_path", "estimate_sha", "spec_sha", "mac"];
const verdictKind = (line: string): Kind | undefined => /^(SPEC|PLAN) (CLEAN|FINDINGS \d+)$/.exec(line)?.[1].toLowerCase() as Kind | undefined;
const sha256 = (b: Uint8Array) => createHash("sha256").update(b).digest("hex");
const lastLine = (text: string) => text.split("\n").map(l => l.trim()).filter(Boolean).at(-1) ?? "";
const sealsOf = (text: string) => [...text.matchAll(/^CONTENT-SHA256 ([0-9a-f]{64}) (\S.*)$/gm)].map(m => ({ sha: m[1], rel: m[2] }));
const READ_SHA_FIRST = /^READ(?:-SHA256)? ([0-9a-f]{64}) {1,2}(\S.*)$/;
const READ_PATH_FIRST = /^READ(?:-SHA256)? (\S(?:.*\S)?) ([0-9a-f]{64})$/;
export function readQuotesOf(text: string): { sha: string; path: string }[] {
  return text.split("\n").filter(line => /^READ(?:-[A-Z0-9]+)?(?:\s|$)/.test(line)).map(line => {
    const shaFirst = READ_SHA_FIRST.exec(line);
    if (shaFirst) return { sha: shaFirst[1], path: shaFirst[2] };
    const pathFirst = READ_PATH_FIRST.exec(line);
    if (pathFirst && isAbsolute(pathFirst[1])) return { sha: pathFirst[2], path: pathFirst[1] };
    throw new Error("capped-fold: malformed seal or READ quote");
  });
}

const underSignaturePath = (p: string) => {
  const parts = p.split("/");
  return parts.some((d, i) => d === "specs" && i + 2 < parts.length && (SIGNATURE_DIRS.has(parts[i + 1]) || /^HIMMEL-\d+$/.test(parts[i + 1])));
};

async function listDir(dir: string): Promise<string[]> {
  try { return (await readdir(dir)).sort(); }
  catch (e) {
    const code = (e as NodeJS.ErrnoException).code;
    if (code === "ENOENT" || code === "ENOTDIR") return [];
    throw new Error(`${dir}: cannot read the folder (${e instanceof Error ? e.message : e}); the page is not sent`);
  }
}

function planDirs(path: string): string[] {
  const parts = path.split("/");
  const dirs = new Set<string>();
  parts.forEach((d, i) => { if (d === "specs") for (const s of ["plan", "plans"]) dirs.add([...parts.slice(0, i + 1), s].join("/")); });
  return [...dirs];
}

type CriticFile = { path: string; round: number; tied: string[] };
async function latestCritics(spec: string): Promise<Record<"spec" | "plan", CriticFile | null>> {
  const out: Record<"spec" | "plan", CriticFile | null> = { spec: null, plan: null };
  const base = basename(spec);
  const scan = async (dir: string, kinds: string[]) => {
    for (const n of await listDir(dir)) {
      const m = n.startsWith(base + ".") ? /^\.critic-(spec|plan)-r(\d+)\.md$/.exec(n.slice(base.length)) : null;
      if (!m || !kinds.includes(m[1])) continue;
      const kind = m[1] as "spec" | "plan"; const round = Number(m[2]);
      if (!out[kind] || round > out[kind]!.round) out[kind] = { path: join(dir, n), round, tied: [] };
      else if (round === out[kind]!.round) out[kind]!.tied.push(join(dir, n));
    }
  };
  await scan(dirname(spec), ["spec", "plan"]);
  for (const d of planDirs(spec)) if (d !== dirname(spec)) await scan(d, ["plan"]);
  return out;
}

function criticDirs(page: string): string[] {
  const parts = page.split("/");
  const dirs = new Set([dirname(page)]);
  parts.forEach((d, i) => { if (d === "specs") for (const s of SIGNATURE_DIRS) dirs.add([...parts.slice(0, i + 1), s].join("/")); });
  return [...dirs];
}

type Role = "spec" | "render" | "plan" | "companion";
const siblingMd = (page: string) => (/\.html?$/i.test(page) ? page.replace(/\.html?$/i, ".md") : null);
const isFile = (p: string) => stat(p).then(s => s.isFile(), () => false);

const readCritic = (file: string) => readFile(file, "utf8").catch((e) => { throw new Error(`${file}: cannot read the critic file (${e instanceof Error ? e.message : e}); the page is not sent`); });

const isJudgeReturn = (name: string) => /(^|[.-])judge[^.]*\.md$/.test(name);

async function sealSpecs(v: string, page: string): Promise<{ read: string; named?: string; namedExists: boolean }> {
  const source = await markedSource(page);
  const md = siblingMd(page);
  const read = source ?? (await governingSpec(page))?.spec ?? (md && await isFile(md) ? md : page);
  const name = /^(.+?)\.critic/.exec(basename(v))?.[1];
  const named = name ? join(dirname(v), name) : undefined;
  return { read, named, namedExists: named ? await isFile(named) : false };
}

export const OPERATOR_CRITICAL_CLASSES = ["spend-grant", "account-or-terms", "public-policy", "reverses-ruling"] as const;
type Finding = { id: string; severity: "major" | "medium" | "minor"; critical?: string; critical_refused?: string; reopens?: string; regression?: boolean; rulings?: string[]; class?: "reopens" | "regression" | "regression-unverified" | "out-of-closure" };
type SeededReturn = { return_sha: string; verdict_path: string; seals: { read_path: string; read_sha: string }[]; findings: Finding[]; unrated_ids: string[]; verdict: string };
type LedgerRow = { row: string; [field: string]: any };

const ANSWER_LINE = /^RESTORE-(HOLDS|BREAKS) ([A-Za-z][\w.-]*) decision (\d+) ([0-9a-f]{12})$/;
const NAMED_LINE = /^NAMED-(FIXED|OPEN) ([A-Za-z][\w.-]*) ([0-9a-f]{12})(?: -> ([A-Za-z][\w.-]*))?$/;
type NamedAnswer = { open: boolean; id: string; token: string; to?: string };
const namedLinesOf = (text: string) => text.split("\n").filter(l => /^NAMED-(?:FIXED|OPEN)\b/.test(l));
const namedAnswersOf = (text: string): NamedAnswer[] => text.split("\n").flatMap(l => { const m = NAMED_LINE.exec(l); return m ? [{ open: m[1] === "OPEN", id: m[2], token: m[3], ...(m[4] ? { to: m[4] } : {}) }] : []; });

export { returnSha, keyOf } from "../jira/src/release/pinned.ts";

type Parsed = { findings: Finding[]; unrated_ids: string[]; restore_holds?: string[]; restore_breaks?: string[]; named_fixed?: string[]; named_open?: string[] };
export function parseFindings(returnText: string, kind: Kind, round: number): Parsed {
  const findings: Finding[] = [];
  for (const line of returnText.split("\n")) {
    const m = FINDING_LINE.exec(line);
    if (!m) continue;
    const [severity, ...tags] = findingTags(m[2]);
    if (!(FINDING_SEVERITIES as readonly string[]).includes(severity)) continue;
    const f: Finding = { id: m[1], severity: severity as Finding["severity"] };
    for (const tag of tags) {
      const cls = /^operator-critical:\s*(.*)$/.exec(tag)?.[1];
      if (cls !== undefined) { if ((OPERATOR_CRITICAL_CLASSES as readonly string[]).includes(cls)) f.critical = cls; else f.critical_refused = cls; }
      const reopens = /^reopens\s+(\S+)$/.exec(tag)?.[1];
      if (reopens) f.reopens = reopens;
      if (tag === "regression") f.regression = true;
    }
    if (f.critical === "reverses-ruling") {
      const rulings = [...new Set([...(findingBlock(returnText, f.id) ?? "").matchAll(/\breverses (?:verbatim-)?decision[ -](\d+)(?!\d)/gi)].map(x => x[1]))];
      if (rulings.length) f.rulings = rulings;
    }
    findings.push(f);
  }
  const counted = Number(/^(?:SPEC|PLAN) FINDINGS (\d+)$/.exec(lastLine(returnText))?.[1] ?? 0);
  const out: Parsed = { findings, unrated_ids: Array.from({ length: Math.max(0, counted - findings.length) }, (_, i) => `${kind}-r${round}-U${i + 1}`) };
  const answers = returnText.split("\n").flatMap(l => { const m = ANSWER_LINE.exec(l); return m ? [{ holds: m[1] === "HOLDS", tag: `${m[2]}@${m[3]}@${m[4]}` }] : []; });
  if (answers.some(a => a.holds)) out.restore_holds = answers.filter(a => a.holds).map(a => a.tag);
  if (answers.some(a => !a.holds)) out.restore_breaks = answers.filter(a => !a.holds).map(a => a.tag);
  const named = namedAnswersOf(returnText);
  if (named.some(a => !a.open)) out.named_fixed = named.filter(a => !a.open).map(a => `${a.id}@${a.token}`);
  if (named.some(a => a.open)) out.named_open = named.filter(a => a.open).map(a => `${a.id}@${a.token}->${a.to ?? ""}`);
  return out;
}

const isCount = (n: unknown, min: number) => Number.isInteger(n) && (n as number) >= min;
const isText = (s: unknown) => typeof s === "string" && s !== "";
const hasFindings = (r: Record<string, unknown>) => Array.isArray(r.findings) && Array.isArray(r.unrated_ids);
function wellFormed(r: Record<string, unknown>): boolean {
  if (r.row === "round") return KINDS.includes(r.critic as Kind) && isCount(r.round, 1) && isText(r.return_sha) && isText(r.verdict_path) && isText(r.read_path) && isText(r.read_sha) && hasFindings(r);
  if (r.row === "seal") return isText(r.return_sha) && isText(r.read_path) && isText(r.read_sha);
  if (r.row === "seed") {
    const latest = r.latest as Record<string, unknown> | undefined;
    return isCount(r.spec, 0) && isCount(r.plan, 0) && !!latest && KINDS.every(k => Array.isArray(latest[k])
      && (latest[k] as Record<string, unknown>[]).every(x => isText(x?.return_sha) && isText(x?.verdict_path) && Array.isArray(x?.seals) && hasFindings(x)));
  }
  return isText(r.row);
}

type Filter = { id: string; keep: Keep };
const decisionFilter = (d: string): Filter => ({ id: `decision:${d}`, keep: decisionName(d) });
type RoundReader = {
  read(path: string): Promise<{ bytes: Buffer; mtime_ms: number }>;
  names(directory: string, filter: Filter): Promise<string[]>;
};
const readBytes = (path: string, reader?: RoundReader): Promise<Buffer> => reader ? reader.read(path).then(r => r.bytes) : readFile(path);

export type SizeCap = { cap: number; cap_size: string | null; cap_reason: string; estimate_path: string | null; estimate_sha: string };
export async function sizeCapOf(specBytes: Uint8Array, specPath: string, read: (path: string) => Promise<Buffer> = p => readFile(p)): Promise<SizeCap> {
  const text = Buffer.from(specBytes).toString("utf8");
  const none = { cap: CRITIC_ROUND_CAP, cap_size: null };
  if (!estimateLine(text)) return { ...none, cap_reason: "no-line", estimate_path: null, estimate_sha: "absent" };
  const line = text.split("\n").find(l => /^[ \t\r\f\v]*estimate record:/i.test(l))!;
  const path = resolve(dirname(specPath), line.slice(line.indexOf(":") + 1).trim().replace(/^`/, "").replace(/`$/, ""));
  const bytes = await read(path).catch(() => null);
  if (bytes === null) throw new Error(`Estimate record names ${path}, which is missing or unreadable`);
  const out = { estimate_path: path, estimate_sha: sha256(bytes) };
  let range: unknown;
  try { range = JSON.parse(bytes.toString("utf8"))?.range; } catch { return { ...none, cap_reason: "bad-json", ...out }; }
  if (!Array.isArray(range) || range.length !== 2 || !range.every(b => BANDS.includes(b)) || BANDS.indexOf(range[1]) < BANDS.indexOf(range[0])) return { ...none, cap_reason: "bad-range", ...out };
  const band = range[1] as string;
  if (!Object.hasOwn(ROUND_CAPS, band)) return { ...none, cap_reason: band === "XS" ? "xs" : "no-entry", ...out };
  return { cap: tableCap(band), cap_size: band, cap_reason: "size", ...out };
}

const roundKeyPath = () => releaseKeyPath("round-ledger", process.env);
function roundKey(): Buffer | null {
  try { return loadKey(roundKeyPath()); } catch { return null; }
}
function roundKeyFault(): string {
  const path = roundKeyPath();
  try { loadKey(path); return ""; } catch (e) {
    const why = (e as Error).message;
    if (why.includes(`no key at ${path}`)) return "no round-ledger key on this station (round-key --mint on the primary station, then copy the key file to this one)";
    if (why.includes("must be mode 600")) return `the round-ledger key at ${path} has the wrong permissions; run chmod 600 on it, and do not mint a new one`;
    return `the round-ledger key at ${path} cannot be used (${why}); restore it from the primary station, and do not mint a new one`;
  }
}
const markerFile = (specs: string) => join(ledgerDirOf(specs), "round-activation.json");
const partFile = (specs: string) => `${markerFile(specs)}.part`;
const stageFile = (specs: string) => join(ledgerDirOf(specs), `round-activation.${hostname()}.stage`);
const cutoverLock = (specs: string) => join(ledgerDirOf(specs), "round-activation.lock");
const rootsFile = () => join(dirname(roundKeyPath()), "round-ledger.roots.json");
type Band = { cap_size: string | null; cap_reason: string; estimate_sha: string | null };
type Marker = { v: 1; ts: number; station: string; bands: Record<string, Band>; mac: string };
type RootEntry = { root: string; activation_sha: string; state: "intent" | "done" };
type Signed = { bytes: Buffer; sha: string; value: Marker | null };
async function readSignedFile(path: string, key: Buffer | null): Promise<Signed | null> {
  const bytes = await readFile(path).catch((e: NodeJS.ErrnoException) => { if (e.code === "ENOENT" || e.code === "ENOTDIR") return null; throw e; });
  if (bytes === null) return null;
  let value: Marker | null = null;
  try {
    const parsed = JSON.parse(bytes.toString("utf8"));
    if (key && parsed && typeof parsed === "object" && verify(key, parsed) && parsed.v === 1 && typeof parsed.station === "string" && parsed.bands) value = parsed as Marker;
  } catch {}
  return { bytes, sha: sha256(bytes), value };
}
async function readRoots(key: Buffer | null): Promise<RootEntry[] | null> {
  const text = await readFile(rootsFile(), "utf8").catch((e: NodeJS.ErrnoException) => { if (e.code === "ENOENT" || e.code === "ENOTDIR") return null; throw e; });
  if (text === null) return [];
  try {
    const parsed = JSON.parse(text);
    if (!Array.isArray(parsed.roots) || (key && !verify(key, parsed))) return null;
    return parsed.roots as RootEntry[];
  } catch { return null; }
}
const signedRowIn = (rows: LedgerRow[]) => rows.some(r => (r.row === "round" && r.mac !== undefined) || r.row === "micro" || r.row === "repin");
export type Activation = { state: "active" | "not-active" | "blocked"; reason: string | null; key: Buffer | null; marker: Marker | null; activation_sha: string | null };
export async function activationOf(specs: string, rows: LedgerRow[], name = "ledger"): Promise<Activation> {
  const key = roundKey();
  const marker = await readSignedFile(markerFile(specs), key);
  const part = await readSignedFile(partFile(specs), key);
  const roots = await readRoots(key);
  const mine = (roots ?? []).filter(r => r.root === specs);
  const out = { key, marker: null as Marker | null, activation_sha: marker?.sha ?? null };
  if (!marker && !part && !mine.length && !(roots === null && key) && !signedRowIn(rows)) return { ...out, state: "not-active", reason: null };
  const block = (reason: string): Activation => ({ ...out, state: "blocked", reason });
  if (!key) return block(`${name}: ${roundKeyFault()}`);
  const restore = `${name}: the activation marker for ${specs} is missing or does not verify; restore round-activation.json from the luna history`;
  if (marker) {
    if (!marker.value || mine.some(r => r.activation_sha !== marker.sha)) return block(restore);
    return { ...out, marker: marker.value, state: "active", reason: null };
  }
  if (part?.value) return block(`${name}: an inventory of ${specs} on ${part.value.station} has a part file but no marker; run round-key --inventory --specs ${specs} again there`);
  return block(restore);
}

async function readLedger(specs: string, key: string, reader?: RoundReader): Promise<LedgerRow[] | null> {
  const path = join(ledgerDirOf(specs), ledgerEntryNames(key).file);
  const refuseLink = async () => {
    if (await lstat(path).then(s => s.isSymbolicLink(), () => false)) throw new Error(`${key} ledger cannot be read (it is a symbolic link); restore it from the state repo history`);
  };
  if (!reader) await refuseLink();
  const text = await readBytes(path, reader).then(b => b.toString("utf8")).catch((e: NodeJS.ErrnoException) => {
    if (e.code === "ENOENT") return null;
    throw new Error(`${key} ledger cannot be read (${e.message}); restore it from the state repo history`);
  });
  if (reader) await refuseLink();
  if (text === null) return null;
  return text.split("\n").flatMap((line, i) => {
    if (line === "") return [];
    let row: unknown;
    try { row = JSON.parse(line); } catch { row = null; }
    if (!row || typeof row !== "object" || Array.isArray(row) || !wellFormed(row as Record<string, unknown>)) throw new Error(`${key} ledger line ${i + 1} does not parse; restore it from the state repo history`);
    return [withLineSha(row as LedgerRow, sha256(Buffer.from(line)))];
  });
}
const withLineSha = (row: LedgerRow, sum: unknown): LedgerRow => isText(sum) ? Object.defineProperty(row, "line_sha", { value: sum, enumerable: false, configurable: true }) : row;
const lineSha = (row: LedgerRow) => (row as { line_sha?: string }).line_sha;

const manifestFile = (specs: string) => join(ledgerDirOf(specs), "manifest.json");
async function readManifest(specs: string, reader?: RoundReader): Promise<{ keys: Record<string, unknown> }> {
  const text = await readBytes(manifestFile(specs), reader).then(b => b.toString("utf8")).catch((e: NodeJS.ErrnoException) => {
    if (e.code === "ENOENT") throw new Error(`no round manifest under ${specs}; run round-seed --all once`);
    throw new Error(`${manifestFile(specs)}: cannot read the round manifest (${e.message}); restore it from the state repo history`);
  });
  const m = parseManifest(text);
  if (!m) throw new Error(`${manifestFile(specs)}: the round manifest does not parse; restore it from the state repo history`);
  return m;
}

async function loadLedger(specs: string, key: string, reader?: RoundReader): Promise<Rows> {
  const manifest = await readManifest(specs, reader);
  const rows = await readLedger(specs, key, reader) ?? [];
  const snapshots = await lstat(join(ledgerDirOf(specs), ledgerEntryNames(key).folder)).then(s => {
    if (s.isSymbolicLink()) throw new Error(`${key}: cannot read its snapshot folder (it is a symbolic link); restore it from the state repo history`);
    return true;
  }, (e: NodeJS.ErrnoException) => {
    if (e.code === "ENOENT") return false;
    throw new Error(`${key}: cannot read its snapshot folder (${e.message}); restore it from the state repo history`);
  });
  const seeded = rows.some(r => r.row === "seed");
  if ((Object.hasOwn(manifest.keys, key) && !seeded) || (snapshots && !seeded && !rows.some(r => r.row === "round"))) throw new Error(`${key} is in the round manifest but has no ledger; restore it from the state repo history`);
  const ledger = await readFile(join(ledgerDirOf(specs), ledgerEntryNames(key).file)).catch(() => Buffer.alloc(0));
  return Object.assign(await replayLedger(specs, key, rows, reader), { ledger_sha: sha256(ledger) });
}

async function replayLedger(specs: string, key: string, rows: LedgerRow[], reader?: RoundReader): Promise<Rows> {
  const f = foldReclass(rows); const checked = await checkRecords(specs, key, f.rows, reader); checked.invalid.push(...f.invalid);
  return Object.assign(f.rows, { checked });
}

const sameButClass = (a: unknown, b: unknown) => {
  if (!a || !b || typeof a !== "object" || typeof b !== "object") return false;
  const { class: _a, ...x } = a as Finding; const { class: _b, ...y } = b as Finding;
  return JSON.stringify(x) === JSON.stringify(y);
};
const reclassMoveOk = (from: Finding, to: Finding) => from.class === to.class || (from.class === "out-of-closure" && to.class !== "out-of-closure" && closureClassesOf(from).has(String(to.class)));
const RECLASS_BARRIERS = ["reset", "critical", "override", "extension", "repin", "micro"];
const reclassBarrier = (y: LedgerRow, critic: unknown) => RECLASS_BARRIERS.includes(y.row) || ((y.row === "round" || y.row === "reclass") && y.critic === critic);
function foldReclass(rows: LedgerRow[]): { rows: LedgerRow[]; invalid: string[] } {
  const out = [...rows]; const invalid: string[] = []; const applied = new Set<number>();
  rows.forEach((r, ri) => {
    if (r.row !== "reclass") return;
    const at = rows.flatMap((x, xi) => xi < ri && x.row === "round" && x.mode === "closure" && x.critic === r.critic && Number(x.round) === Number(r.round)
      && x.return_sha === r.return_sha && (Number(x.epoch) || 0) === (Number(r.epoch) || 0) ? [xi] : []);
    const xi = at.length === 1 ? at[0] : -1; const was = xi < 0 ? [] : rows[xi].findings as Finding[]; const now = r.findings;
    const ok = xi >= 0 && !applied.has(xi) && !rows.slice(xi + 1, ri).some(y => reclassBarrier(y, r.critic))
      && Array.isArray(now) && Array.isArray(was) && now.length === was.length && now.every((f, k) => sameButClass(f, was[k]) && reclassMoveOk(was[k], f))
      && now.some((f, k) => f.class !== was[k].class);
    if (ok) { applied.add(xi); out[xi] = withLineSha({ ...rows[xi], findings: now } as LedgerRow, lineSha(rows[xi])); } else invalid.push("reclass");
  });
  return { rows: out, invalid };
}

let ledgerTurn: Promise<unknown> = Promise.resolve();
function queueLedgerLock<T>(fn: () => Promise<T>): Promise<T> {
  const run = ledgerTurn.then(fn);
  ledgerTurn = run.catch(() => {});
  return run;
}
async function withCutover<T>(specs: string, key: string, fn: () => Promise<T>): Promise<T> {
  if (await lstat(markerFile(specs)).then(() => true, () => false)) return fn();
  await mkdir(ledgerDirOf(specs), { recursive: true });
  return underCutoverLock(specs, key, fn);
}
async function underCutoverLock<T>(specs: string, key: string, fn: () => Promise<T>): Promise<T> {
  const path = cutoverLock(specs);
  for (;;) {
    const got = await flockLedgerPath(path, "a", key, async (fd) => {
      const held = await fstatOf(fd); const now = await stat(path).catch(() => null);
      if (!now || now.ino !== held) return null;
      try { return { value: await fn() }; } finally { await rm(path, { force: true }); }
    });
    if (got) return got.value;
  }
}
const fstatOf = async (fd: number) => (await import("node:fs")).fstatSync(fd).ino;
function withWriteLock<T>(specs: string, key: string, fn: () => Promise<T>): Promise<T> {
  return queueLedgerLock(() => withCutover(specs, key, () => flockedLedger(specs, key, fn)));
}
async function flockedLedger<T>(specs: string, key: string, fn: () => Promise<T>): Promise<T> {
  await mkdir(ledgerDirOf(specs), { recursive: true });
  return flockLedgerPath(join(ledgerDirOf(specs), ledgerEntryNames(key).lock), "a", key, fn);
}
async function flockLedgerPath<T>(path: string, mode: "a" | "r", key: string, fn: (fd: number) => Promise<T>): Promise<T> {
  const { dlopen } = await import("bun:ffi");
  const libc = dlopen(process.platform === "darwin" ? "libSystem.B.dylib" : "libc.so.6", { flock: { args: ["i32", "i32"], returns: "i32" } });
  try {
    const lock = await open(path, mode);
    try {
      if (libc.symbols.flock(lock.fd, 2) !== 0) throw new Error(`${key}: cannot lock its round ledger`);
      return await fn(lock.fd);
    } finally { await lock.close(); }
  } finally { libc.close(); }
}

async function createNew(path: string, data: string | Uint8Array, made: string[]): Promise<boolean> {
  const file = await open(path, "wx").catch((e: NodeJS.ErrnoException) => { if (e.code === "EEXIST") return null; throw e; });
  if (!file) return false;
  made.push(path);
  try { await file.writeFile(data); } finally { await file.close(); }
  return true;
}

async function snapshotBytes(specs: string, key: string, bytes: Uint8Array, sum: string, made: string[] = []): Promise<void> {
  const path = join(ledgerDirOf(specs), ledgerEntryNames(key).folder, sum);
  await mkdir(dirname(path), { recursive: true });
  await createNew(path, bytes, made);
}

const namesTicket = (specText: string, key: string) => {
  const front = /^---\n([\s\S]*?)\n---(?:\n|$)/.exec(specText.replace(/\r\n/g, "\n"))?.[1] ?? "";
  return front.split("\n").some(l => /^tickets:/.test(l) && namesKeyToken(l, key));
};

export type RoundState = {
  key: string; epoch: number; spec: number; plan: number; writer: number; next: "full" | "closure" | "none"; why: string;
  latest: Record<Kind, LedgerRow | SeededReturn[] | null>; overrideUsed: boolean; invalid: string[]; cap: number | null;
  cap_source: CapSource; cap_size: string | null; pin_fault: string | null; micro: string; epochs: EpochInfo[]; ledger_sha: string; activation_sha: string | null;
  critical_open: { id: string; class: string; kind: Kind; round: number; verdict_path: string; restore?: "broken" }[];
  restore_owed: { id: string; class: string; kind: Kind; round: number; decision: string; quote: string; opens: number }[];
};
export type RoundStatus = Omit<RoundState, "next"> & {
  next: RoundState["next"] | "signed" | "edited";
  signed?: { id: string; decision: string | null; release: string; spec_path: string; plan_path: string | null };
  edited?: string[];
  changed_since_seal?: string[];
};
const KINDS = ["spec", "plan"] as const;
type Restore = { row: LedgerRow; state: "owed" | "held" | "broken"; token: string; kind: Kind; round: number };
type Checked = { epoch: number; override: LedgerRow | null; criticals: LedgerRow[]; extensions: LedgerRow[]; openers: Opener[]; restores: Restore[]; invalid: string[]; rowEpoch: number[];
  rule: Rule; act: Activation; current: EpochInfo; epochs: EpochInfo[] };
type Rows = LedgerRow[] & { checked: Checked; ledger_sha?: string };
export type CapSource = "pending" | "pinned" | "repinned" | "listed" | "not-active" | "unknown" | "blocked";
export type EpochOpener = { record: number; ts: number; kinds: Kind[]; round: number; by: string; micro_diff: number | null; consumed: boolean; settled: boolean };
export type EpochInfo = { epoch: number; cap: number | null; cap_source: CapSource; cap_size: string | null; cap_reason: string | null; rule: "size" | "legacy" | null; sampled: Band | null; pin_fault: string | null; first_ts: number | null; openers: EpochOpener[]; fits?: Rule[] };
const ruleOf = (rows: LedgerRow[]): Rule => (rows as Partial<Rows>).checked?.rule ?? LEGACY_RULE;
const capNow = (rows: LedgerRow[]) => ruleOf(rows).cap;
const epochNow = (rows: LedgerRow[]) => (rows as Partial<Rows>).checked?.epoch ?? 0;
const seedOf = (rows: LedgerRow[]) => rows.find(r => r.row === "seed");
const seededReturns = (rows: LedgerRow[], kind: Kind, epoch = epochNow(rows)): SeededReturn[] => epoch > 0 ? [] : (seedOf(rows)?.latest?.[kind] as SeededReturn[] | undefined) ?? [];
const roundRows = (rows: LedgerRow[], kind: Kind, epoch = epochNow(rows)) => rows.filter((r, at) => r.row === "round" && r.critic === kind && (Number(r.epoch) || 0) === epoch && ((rows as Partial<Rows>).checked?.rowEpoch[at] ?? epoch) === epoch);
const kindRound = (rows: LedgerRow[], kind: Kind) => Math.max(epochNow(rows) > 0 ? 0 : Number(seedOf(rows)?.[kind]) || 0, ...roundRows(rows, kind).map(r => Number(r.round) || 0));
const latestRow = (rows: LedgerRow[], kind: Kind) => roundRows(rows, kind).reduce<LedgerRow | null>((top, r) => (!top || Number(r.round) >= Number(top.round) ? r : top), null);
type Returned = { findings?: Finding[]; unrated_ids?: string[]; mode?: string; return_sha?: string };
const isBlocking = (f: Finding, mode?: string) => mode === "closure" ? f.class === "reopens" || f.class === "regression" || f.class === "regression-unverified" :f.severity === "major" || !!f.reopens || !!f.regression;
const blockingOf = (r: Returned) => [...(r.findings ?? []).filter(f => isBlocking(f, r.mode)).map(f => ({ id: f.id, severity: String(f.severity) })), ...(r.unrated_ids ?? []).map(id => ({ id, severity: "unrated" }))];
const leftBlocking = (r: Returned) => blockingOf(r).length > 0;
function blockedAt(rows: LedgerRow[], kind: Kind, round: number): boolean {
  const row = roundRows(rows, kind).filter(r => Number(r.round) === round).at(-1);
  if (row) return leftBlocking(row);
  return Number(seedOf(rows)?.[kind]) === round && seededReturns(rows, kind).some(leftBlocking);
}
type Latest = Returned & { kind: Kind; round: number; return_sha: string; verdict_path: string };
function latestReturns(rows: LedgerRow[], kind: Kind): Latest[] {
  const row = latestRow(rows, kind);
  if (row) return [{ ...row, kind, round: Number(row.round), return_sha: String(row.return_sha), verdict_path: String(row.verdict_path) }];
  return seededReturns(rows, kind).map(s => ({ ...s, kind, round: Number(seedOf(rows)?.[kind]) || 0 }));
}
const openBlocking = (rows: LedgerRow[]) => KINDS.flatMap(kind => latestReturns(rows, kind).flatMap(l => blockingOf(l).map(b => ({ ...b, kind, round: l.round, return_sha: l.return_sha, verdict_path: l.verdict_path }))));
const writerRound = (rows: LedgerRow[]) => Math.max(kindRound(rows, "spec"), kindRound(rows, "plan"));
type LatestReturns = Record<Kind, Returned[]>;
const openFindingsOf = (latest: LatestReturns) => KINDS.flatMap(kind => latest[kind].flatMap(l => blockingOf(l).map(b => ({ id: b.id, severity: b.severity, critic: kind, return_sha: String(l.return_sha) }))));
type Named = { critic: Kind; id: string; return_sha: string; severity: string; verdict_path: string };
const allFindingsOf = (latest: LatestReturns, kinds: readonly Kind[]): Named[] => KINDS.filter(kind => kinds.includes(kind)).flatMap(kind => latest[kind].flatMap(l => [
  ...(l.findings ?? []).map(f => ({ id: f.id, severity: String(f.severity) })), ...(l.unrated_ids ?? []).map(id => ({ id, severity: "unrated" })),
].map(f => ({ critic: kind, ...f, return_sha: String(l.return_sha), verdict_path: String((l as { verdict_path?: unknown }).verdict_path) }))));
const latestOf = (rows: LedgerRow[]): LatestReturns => ({ spec: latestReturns(rows, "spec"), plan: latestReturns(rows, "plan") });
const qualified = (f: { critic: unknown; id: unknown }) => `${f.critic}:${f.id}`;
const namedSetKey = (x: unknown) => Array.isArray(x) ? JSON.stringify(x.map(f => [f?.critic, f?.id, f?.return_sha].map(String)).sort()) : null;
const namedToken = (f: { return_sha: string }) => f.return_sha.slice(0, 12);
const returnsOf = (latest: LatestReturns) => Object.fromEntries(KINDS.map(kind => [kind, latest[kind].map(l => String(l.return_sha)).sort()]));
const findingsKey = (x: any) => Array.isArray(x) ? JSON.stringify(x.map(f => [f?.critic, f?.id, f?.return_sha, f?.severity].map(String)).sort()) : null;
const returnsKey = (x: any) => x && typeof x === "object" ? JSON.stringify(KINDS.map(kind => Array.isArray(x[kind]) ? x[kind].map(String).sort() : null)) : null;
type ExtensionAim = { round: number; kinds: Kind[]; lags: boolean };
function extensionAim(rounds: Record<Kind, number>, latest: LatestReturns): ExtensionAim | { split: string } | null {
  const kinds = KINDS.filter(kind => latest[kind].some(l => blockingOf(l).length > 0));
  if (!kinds.length) return null;
  if (new Set(kinds.map(kind => rounds[kind])).size > 1) return { split: kinds.map(kind => `${kind} round ${rounds[kind] + 1}`).join(", ") };
  return { round: rounds[kinds[0]] + 1, kinds, lags: rounds[kinds[0]] < Math.max(rounds.spec, rounds.plan) };
}
const nextKinds = (maxRound: Record<Kind, number>, n: number): Kind[] => KINDS.filter(kind => maxRound[kind] + 1 === n);
export const GRANDFATHERED_RESETS = new Set([
  "10545 f6ad416eed092f307be1af3d97440231aa1a18b4dca08794729955be41c577de",
  "10756 7f7f9cae3a9182240a268be4817231ad2eec05cbe218f9b8a7da1f88bed1b817",
  "10913 acb338e5dfe792fe8313e9fa2d5ef9a9e00e1016fbdeeec0c1d2f88925fa1257",
  "11041 f430ee4149aa3f509c937d7380e18445739b3c61aa22b2d65a5e8f65d45f07e8",
]);
function namedKinds(entries: unknown, latest: LatestReturns): Kind[] {
  if (!Array.isArray(entries)) return [];
  return KINDS.filter(kind => entries.some(e => !!e && typeof e === "object" && e.critic === kind && latest[kind].some(l => String(l.return_sha) === String(e.return_sha) && blockingOf(l).some(b => b.id === String(e.id)))));
}
type Opener = { row: LedgerRow; epoch: number; round: number; kinds: Kind[]; needsOpenBlocking: boolean; superseded?: boolean };
function extensionLands(opened: unknown, writer: number, aim: ReturnType<typeof extensionAim>, opens: (round: number, kinds: Kind[]) => boolean, kinds: Kind[], floor: number): boolean {
  if (Number(opened) === writer + 1) return !opens(writer + 1, kinds);
  return !!aim && "round" in aim && aim.round > floor + 1 && Number(opened) === aim.round && !opens(aim.round, kinds);
}
const superseding = (r: LedgerRow) => r.row === "override" && r.supersedes_micro === true;
const spendsDecision = (r: LedgerRow) => r.row === "reset" || (r.row === "critical" && r.restore !== true) || r.row === "extension" || r.row === "repin" || superseding(r);
const citesDecision = (r: LedgerRow) => r.decision !== undefined && (["reset", "critical", "extension", "repin"].includes(r.row) || superseding(r));
export function decisionUsed(rows: LedgerRow[], d: string, q?: { path?: string; sha?: string }): boolean {
  return rows.some(r => ["override", "extension", "reset", "critical", "repin"].includes(r.row)
    && (String(r.decision) === d || (!!q?.path && r.decision_path === q.path) || (!!q?.sha && r.decision_sha === q.sha)));
}
function spentByRepin(rows: LedgerRow[], d: string, q?: { path?: string; sha?: string }): string | null {
  if (decisionUsed(rows.filter(r => r.row === "repin"), d, q)) return `decision ${d} was already used by a round-repin`;
  return decisionUsed(rows.filter(superseding), d, q) ? `decision ${d} was already used by a superseding round-override` : null;
}
const approvalSpentByExtension = (rows: LedgerRow[], decision: string, pin?: { path: string; sha: string }) => rows.some(r => r.row === "extension"
  && (String(r.decision) === decision || (pin && (r.decision_path === pin.path || r.decision_sha === pin.sha))));
const latestRoundTs = (rows: LedgerRow[]) => Number(rows.filter(r => r.row === "round").at(-1)?.ts) || 0;
const sealEpoch = (rows: LedgerRow[], at: number): number => {
  const here = (rows as Partial<Rows>).checked?.rowEpoch[at] ?? 0; const stamp = rows[at].epoch;
  return stamp === undefined || stamp === here ? here : -1;
};
const sealsOfReturn = (rows: LedgerRow[], sum: unknown, epoch = epochNow(rows)) => rows.filter((r, at) => r.row === "seal" && r.return_sha === sum && sealEpoch(rows, at) === epoch);

const findingKey = (id: unknown, returnSha: unknown) => `${id}|${returnSha}`;
function closureOf(rows: Rows, id: unknown, returnSha: unknown): "operator" | Restore["state"] | "open" {
  const k = findingKey(id, returnSha);
  if (rows.checked.criticals.some(r => findingKey(r.id, r.return_sha) === k)) return "operator";
  const x = rows.checked.restores.find(x => findingKey(x.row.id, x.row.return_sha) === k);
  if (x?.state === "owed" && roundNeedsRecord(replayStateOf(rows), x.kind, Number(x.row.opens))) return "open";
  return x?.state ?? "open";
}
function criticalOpenOf(rows: Rows): RoundState["critical_open"] {
  const out: RoundState["critical_open"] = [];
  const listed = new Set<string>();
  for (const kind of KINDS) {
    const seen = [...seededReturns(rows, kind).map(s => ({ round: Number(seedOf(rows)?.[kind]) || 0, verdict_path: s.verdict_path, return_sha: s.return_sha, findings: s.findings })), ...roundRows(rows, kind).map(r => ({ round: Number(r.round), verdict_path: String(r.verdict_path), return_sha: String(r.return_sha), findings: r.findings as Finding[] }))];
    for (const s of seen) for (const f of s.findings ?? []) {
      const k = findingKey(f.id, s.return_sha); const state = f.critical ? closureOf(rows, f.id, s.return_sha) : "operator";
      if ((state === "open" || state === "broken") && !listed.has(k)) { listed.add(k); out.push({ id: f.id, class: f.critical!, kind, round: s.round, verdict_path: s.verdict_path, ...(state === "broken" ? { restore: "broken" as const } : {}) }); }
    }
  }
  return out;
}
const owedOf = (rows: Rows) => rows.checked.restores.filter(x => x.state === "owed" && closureOf(rows, x.row.id, x.row.return_sha) === "owed");
const restoreOwedOf = (rows: Rows): RoundState["restore_owed"] => owedOf(rows)
  .map(x => ({ id: String(x.row.id), class: String(x.row.class), kind: x.kind, round: x.round, decision: String(x.row.decision), quote: String(x.row.quote), opens: Number(x.row.opens) }));
const restoreToken = (r: LedgerRow) => sha256(Buffer.from(`${r.decision_sha}\n${r.return_sha}\n${r.quote}`)).slice(0, 12);
const restoreTag = (x: Restore) => `${x.row.id}@${x.row.decision}@${x.token}`;
const restoreCheckBlock = (x: Restore) => {
  const id = String(x.row.id); const d = String(x.row.decision);
  return [`RESTORE-CHECK ${id} (${x.kind} round ${x.round}) decision ${d} check ${x.kind} round ${x.row.opens} token ${x.token}`, String(x.row.quote),
    `Answer on one line directly above your READ-SHA256 lines, exactly \`RESTORE-HOLDS ${id} decision ${d} ${x.token}\` if the quote is the operator's own words in \`specs/decisions/verbatim-decision-${d}-*.txt\` (not a chief reading), it is the ruling finding ${id} says the spec reversed, no later decision in \`specs/decisions/\` changes that ruling, and the files under review now match it; otherwise exactly \`RESTORE-BREAKS ${id} decision ${d} ${x.token}\`. Write one of the two, never both. A return without one is refused at the seal. RESTORE-BREAKS sends ${id} to the operator.`].join("\n");
};
type Hit = { f: Finding; kind: Kind; round: number; return_sha: string; verdict_path: string };
function findingsNamed(rows: Rows, id: string): Hit[] {
  return KINDS.flatMap(kind => [...seededReturns(rows, kind).map(s => ({ ...s, round: Number(seedOf(rows)?.[kind]) || 0 })), ...roundRows(rows, kind)]
    .flatMap(r => ((r.findings as Finding[] | undefined) ?? []).filter(x => x.id === id).map(f => ({ f, kind, round: Number(r.round), return_sha: String(r.return_sha), verdict_path: String(r.verdict_path) }))));
}
function findingOf(rows: Rows, id: string, o: { restores?: boolean; round?: { kind: Kind; round: number } } = {}): Hit | null {
  const all = findingsNamed(rows, id);
  if (o.round) return all.find(h => h.kind === o.round!.kind && h.round === o.round!.round) ?? null;
  if (all.length > 1 && (o.restores || all.some(h => !["open", "operator"].includes(closureOf(rows, id, h.return_sha))))) {
    const sorted = [...all].sort((a, b) => a.round - b.round); const last = sorted.at(-1)!;
    throw new Error(`round-critical: ${id} names findings in ${sorted.slice(0, -1).map(h => `${h.kind} round ${h.round}`).join(", ")} and ${last.kind} round ${last.round}; add --round ${last.kind}:${last.round}`);
  }
  const ruled = new Set(rows.checked.criticals.map(r => findingKey(r.id, r.return_sha)));
  return all.find(h => h.f.critical && !ruled.has(findingKey(id, h.return_sha))) ?? all[0] ?? null;
}

function quoteRefusal(raw: string, key: string, d: string, quote: string): string | null {
  const noHold = `decision ${d} does not hold the quote (20 characters or more, or the answer to a Question block)`;
  const parsed = parseQuestion(raw);
  if ("none" in parsed) return isShort(quote) || !normText(raw).includes(normText(quote)) ? noHold : null;
  if (!parsed.ok) return `decision ${d} has a Question block that does not hold (${parsed.why})`;
  if (!isShort(quote)) return normText(parsed.q.answer ?? "").includes(normText(quote)) ? null : noHold;
  const r = shortAnswer(raw, quote, key);
  return r.ok ? null : `decision ${d} holds no recorded question for ${key} that "${quote}" answers (${r.why})`;
}
async function quoteRule(specs: string, key: string, d: string, quote: string, used: boolean, sinceTs: number, reader?: RoundReader, mode?: "restore"): Promise<{ error: string } | { path: string; sha: string }> {
  try { selectDecisionNames([], d); } catch (e) { return { error: (e as Error).message }; }
  const directory = join(specs, "decisions");
  const names = selectDecisionNames(await (reader ? reader.names(directory, decisionFilter(d)) : listDir(directory)), d);
  if (names.length !== 1) return { error: `${names.length} files match specs/decisions/verbatim-decision-${d}-*.txt, expected exactly one` };
  const path = join(directory, names[0]);
  const pinned = reader ? await reader.read(path) : undefined;
  const bytes = pinned?.bytes ?? await readFile(path);
  if (mode === "restore") return quote.length >= 20 && bytes.toString("utf8").includes(quote) ? { path, sha: sha256(bytes) } : { error: `decision ${d} does not hold the quote byte for byte (20 characters or more)` };
  const raw = bytes.toString("utf8"); const text = normText(raw);
  if (!namesKeyToken(text, key)) return { error: `decision ${d} does not name ${key}` };
  if (used) return { error: `decision ${d} was already used for ${key}` };
  const refusal = quoteRefusal(raw, key, d, quote);
  if (refusal) return { error: refusal };
  if ((pinned?.mtime_ms ?? (await stat(path)).mtimeMs) <= sinceTs) return { error: `decision ${d} is not newer than the latest round of ${key}` };
  return { path, sha: sha256(bytes) };
}

function spendCriticalUse(spent: Set<string>, r: LedgerRow): boolean {
  const d = String(r.decision); const useKey = `${d}|finding|${String(r.id)}`; const openKey = `${d}|opens|${Number(r.opens)}`;
  const opens = Number(r.opens) !== 0;
  const was = spent.has(useKey) || spent.has(`${d}|closure`) || (opens && spent.has(openKey));
  spent.add(useKey); if (opens) spent.add(openKey);
  return was;
}

function claimedKinds(r: LedgerRow, maxRound: Record<Kind, number>, round: number): Kind[] {
  let named: unknown[];
  if (r.row !== "critical") named = Array.isArray(r.findings) ? r.findings.map((f: { critic?: unknown } | null) => f?.critic) : [];
  else if (r.closure === true) named = Array.isArray(r.critics) ? r.critics : [];
  else named = r.restore === true ? [r.critic] : nextKinds(maxRound, round);
  return KINDS.filter(kind => named.includes(kind));
}

type ReplayRun = Omit<Checked, "act" | "current" | "epochs" | "rule"> & { allOpeners: Opener[]; badRows: { at: number; epoch: number; label: string }[]; badRepins: LedgerRow[] };
async function replayRecords(specs: string, key: string, rows: LedgerRow[], reader: RoundReader | undefined, ruleFor: (epoch: number) => Rule, secret: Buffer | null): Promise<ReplayRun> {
  let at = 0; const badRows: ReplayRun["badRows"] = []; const badRepins: LedgerRow[] = [];
  let epoch = 0; let roundTs = 0; let sawReset = false; let sawOverride = false;
  const blocking: Record<Kind, string[]> = { spec: [], plan: [] }; const maxRound: Record<Kind, number> = { spec: 0, plan: 0 }; const classOf = new Map<string, { cls: string; rulings: string[]; kind: Kind; round: number }>();
  const usedCritical = new Set<string>(); const usedReset = new Set<string>(); const ruled = new Set<string>();
  const criticals: { row: LedgerRow; epoch: number }[] = []; let override: { row: LedgerRow; epoch: number } | null = null; const invalid: string[] = [];
  const latest: LatestReturns = { spec: [], plan: [] }; const extensions: { row: LedgerRow; epoch: number }[] = [];
  const spent = { numbers: new Set<string>(), paths: new Set<string>(), shas: new Set<string>() };
  const earlierExtensions: LedgerRow[] = [];
  const spend = (r: LedgerRow) => { spent.numbers.add(String(r.decision)); if (isText(r.decision_path)) spent.paths.add(r.decision_path); if (isText(r.decision_sha)) spent.shas.add(r.decision_sha); };
  const openers: Opener[] = [];
  const consumeReset = (d: string, r: LedgerRow, q: { path: string; sha: string } | { error: string } | null) => {
    for (const v of [d, r.decision_path, r.decision_sha, q && !("error" in q) ? q.path : null, q && !("error" in q) ? q.sha : null]) if (isText(v)) usedReset.add(v);
  };
  const opensRound = (round: number, kinds: Kind[]) => openers.some(o => !o.superseded && o.epoch === epoch && o.round === round && o.kinds.some(k => kinds.includes(k)));
  const restores: (Restore & { epoch: number })[] = []; const capBlocked = new Set<string>();
  const state = (): ReplayState => ({ openers: openers.filter(o => !o.superseded && o.epoch === epoch), capBlocked: (k, cap) => capBlocked.has(`${k}:${cap}`), openBlocking: () => blocking.spec.length + blocking.plan.length > 0 });
  const take = (kind: Kind, round: number, r: Returned[]) => {
    maxRound[kind] = round; latest[kind] = r; blocking[kind] = r.flatMap(x => blockingOf(x).map(b => b.id)); if (r.some(leftBlocking)) capBlocked.add(`${kind}:${round}`); else capBlocked.delete(`${kind}:${round}`);
    for (const x of r) for (const f of x.findings ?? []) if (f.critical) classOf.set(findingKey(f.id, x.return_sha), { cls: f.critical, rulings: f.rulings ?? [], kind, round });
  };
  const label = (r: LedgerRow) => r.decision === undefined ? r.row : `${r.row} ${r.decision}`;
  const claimed = new Set<string>(); const rowEpoch: number[] = [];
  const claim = (kind: string, round: number) => `${epoch}:${kind}:${round}`;
  const bad = (text: string) => { invalid.push(text); badRows.push({ at, epoch, label: text }); };
  const reject = (r: LedgerRow, why = label(r)) => {
    bad(why); const round = Number(r.opens ?? r.round_opened);
    if (Number.isSafeInteger(round)) for (const kind of claimedKinds(r, maxRound, round)) claimed.add(claim(kind, round));
  };
  const flagUnopened = (r: LedgerRow) => { if (roundNeedsRecord(state(), r.critic as Kind, Number(r.round), ruleFor(epoch).cap) && !claimed.has(claim(String(r.critic), Number(r.round)))) bad(`${r.critic} round ${r.round}`); };
  const checkedNow = (): ReplayRun => ({ epoch, override: override && override.epoch === epoch ? override.row : null, criticals: criticals.filter(c => c.epoch === epoch).map(c => c.row), extensions: extensions.filter(e => e.epoch === epoch).map(e => e.row), openers: openers.filter(o => !o.superseded && o.epoch === epoch),
    restores: restores.filter(x => x.epoch === epoch).map(({ epoch: _, ...x }) => x), invalid, rowEpoch, allOpeners: openers, badRows, badRepins });
  const rowsBefore = (n: number) => Object.assign(rows.slice(0, n), { checked: { ...checkedNow(), rule: ruleFor(epoch), act: { state: "active", key: secret } } as unknown as Checked });
  const resetHolds = (q: Awaited<ReturnType<typeof quoteRule>> | null, d: string, r: LedgerRow, at: number) => {
    if (!q || "error" in q) return false;
    const fresh = !spent.numbers.has(d) && !spent.paths.has(q.path) && !spent.shas.has(q.sha);
    return fresh && !approvalSpentByExtension(earlierExtensions, d, q) && !spentByRepin(rows.slice(0, at), d, q) && q.path === r.decision_path && q.sha === r.decision_sha && owedOf(rowsBefore(at)).length === 0 && (GRANDFATHERED_RESETS.has(`${key.replace(/^HIMMEL-/, "")} ${q.sha}`) || criticalOpenOf(rowsBefore(at)).length === 0);
  };
  const restoreOf = (k: string) => restores.find(x => x.epoch === epoch && findingKey(x.row.id, x.row.return_sha) === k);
  const replayRestore = async (r: LedgerRow) => {
    const d = String(r.decision); const k = findingKey(r.id, r.return_sha); const info = classOf.get(k); const critic = r.critic as Kind;
    const q = await quoteRule(specs, key, d, String(r.quote), false, roundTs, reader, "restore");
    const ok = !!info && Number(r.epoch) === epoch && info.cls === "reverses-ruling" && r.class === info.cls && critic === info.kind && info.rulings.includes(d)
      && !("error" in q) && !usedReset.has(d) && !usedReset.has(q.path) && !usedReset.has(q.sha) && q.path === r.decision_path && q.sha === r.decision_sha && Number(r.opens) === maxRound[critic] + 1 && !roundNeedsRecord(state(), critic, Number(r.opens), ruleFor(epoch).cap) && !spentByRepin(rows.slice(0, at), d, q)
      && !restoreOf(k) && !ruled.has(k);
    return ok ? info : null;
  };
  const replayCritical = async (r: LedgerRow) => {
    const d = String(r.decision); const q = await quoteRule(specs, key, d, String(r.quote), spendCriticalUse(usedCritical, r), roundTs, reader); spend(r);
    const k = findingKey(r.id, r.return_sha); const held = restoreOf(k)?.state === "held"; const found = classOf.get(k);
    if (!("error" in q) && !spentByRepin(rows.slice(0, at), d, q) && !usedReset.has(d) && !usedReset.has(q.path) && !usedReset.has(q.sha) && !approvalSpentByExtension(earlierExtensions, d, q) && q.path === r.decision_path && q.sha === r.decision_sha && found !== undefined && found.cls === r.class && !ruled.has(k) && !held && (r.epoch === undefined || Number(r.epoch) === epoch) && [0, Math.max(maxRound.spec, maxRound.plan) + 1].includes(Number(r.opens))) {
      criticals.push({ row: r, epoch }); ruled.add(k);
      if (Number(r.opens) !== 0) openers.push({ row: r, epoch, round: Number(r.opens), kinds: nextKinds(maxRound, Number(r.opens)), needsOpenBlocking: false });
    }
    else reject(r);
  };
  const replayClosure = async (r: LedgerRow) => {
    const d = String(r.decision);
    const q = await quoteRule(specs, key, d, String(r.quote), spent.numbers.has(d), roundTs, reader);
    const kinds = closureKinds(r, state(), maxRound, ruleFor(epoch));
    const named = !Object.hasOwn(r, "findings") || (kinds !== null && Array.isArray(r.findings) && r.findings.length > 0 && namedSetKey(r.findings) === namedSetKey(allFindingsOf(latest, kinds)));
    const ok = !("error" in q) && q.path === r.decision_path && q.sha === r.decision_sha && !spent.paths.has(q.path) && !spent.shas.has(q.sha) && !spentByRepin(rows.slice(0, at), d, q)
      && Number(r.epoch) === epoch && kinds !== null && named;
    spend(r); usedCritical.add(`${d}|closure`);
    if (ok) { criticals.push({ row: r, epoch }); openers.push({ row: r, epoch, round: Number(r.opens), kinds, needsOpenBlocking: false }); } else reject(r);
  };
  const replayReset = async (r: LedgerRow) => {
    const d = String(r.decision); const q = sawReset ? null : await quoteRule(specs, key, d, String(r.quote), usedReset.has(d), roundTs, reader);
    const holds = resetHolds(q, d, r, at);
    sawReset = true; consumeReset(d, r, q); spend(r);
    if (holds) { epoch++; blocking.spec = []; blocking.plan = []; latest.spec = []; latest.plan = []; maxRound.spec = 0; maxRound.plan = 0; capBlocked.clear(); classOf.clear(); ruled.clear(); }
    else reject(r);
  };
  const replayOverride = async (r: LedgerRow) => {
    const ids = Array.isArray(r.findings) ? r.findings.map((f: { id?: unknown }) => String(f?.id)) : [];
    const open = new Set([...blocking.spec, ...blocking.plan]);
    let ok = !sawOverride && ids.length > 0 && ids.every(id => open.has(id)) && isText(r.why) && isText(r.chief) && Math.max(maxRound.spec, maxRound.plan) >= floorOf(ruleFor(epoch)) + 1 && Number(r.round_opened) === Math.max(maxRound.spec, maxRound.plan) + 1;
    const granted = openers.find(o => !o.superseded && o.epoch === epoch && o.row.row === "micro" && o.round === Number(r.round_opened));
    if (superseding(r)) {
      const d = String(r.decision); const q = await quoteRule(specs, key, d, String(r.quote), spent.numbers.has(d), roundTs, reader);
      ok = ok && !!granted && !("error" in q) && q.path === r.decision_path && q.sha === r.decision_sha && !decisionUsed(rows.slice(0, at), d, q)
        && Number(r.epoch) === epoch && findingsKey(r.findings) === findingsKey([granted.row.finding]);
      spend(r);
    } else if (ok) {
      ok = !granted && !(isText(r.decision) && spentByRepin(rows.slice(0, at), r.decision, { path: r.decision_path, sha: r.decision_sha }));
    }
    sawOverride = true;
    if (ok) {
      if (superseding(r)) granted!.superseded = true;
      override = { row: r, epoch };
      const aimed = nextKinds(maxRound, Number(r.round_opened)); const kinds = namedKinds(r.findings, latest).filter(k => aimed.includes(k));
      if (kinds.length) openers.push({ row: r, epoch, round: Number(r.round_opened), kinds, needsOpenBlocking: true });
    } else reject(r);
  };
  const replayExtension = async (r: LedgerRow) => {
    const d = String(r.decision); const writer = Math.max(maxRound.spec, maxRound.plan);
    const q = await quoteRule(specs, key, d, String(r.quote), spent.numbers.has(d), roundTs, reader);
    const named = namedKinds(r.findings, latest);
    const floor = floorOf(ruleFor(epoch));
    const lands = extensionLands(r.round_opened, writer, extensionAim(maxRound, latest), opensRound, named, floor);
    const ok = !("error" in q) && q.path === r.decision_path && q.sha === r.decision_sha && !spent.paths.has(q.path) && !spent.shas.has(q.sha)
      && !spentByRepin(rows.slice(0, at), d, q) && r.epoch === epoch && isText(r.why) && r.why.trim() !== "" && isText(r.chief) && r.chief.trim() !== "" && writer >= floor + 1 && named.length > 0 && lands
      && openFindingsOf(latest).length > 0 && findingsKey(r.findings) === findingsKey(openFindingsOf(latest)) && returnsKey(r.returns) === returnsKey(returnsOf(latest));
    spend(r);
    earlierExtensions.push(r);
    if (ok) { extensions.push({ row: r, epoch }); openers.push({ row: r, epoch, round: Number(r.round_opened), kinds: named, needsOpenBlocking: true }); } else reject(r);
  };
  const replayMicro = (r: LedgerRow) => {
    const f = r.finding as Named | undefined; const writer = Math.max(maxRound.spec, maxRound.plan);
    const why = !secret || !verify(secret, r) ? "mac" : r.key !== key ? "key" : r.epoch !== epoch ? "epoch" : r.round_opened !== writer + 1 ? "round"
      : !isText(r.why) || !r.why.trim() ? "why" : !isText(r.chief) || !r.chief.trim() ? "chief" : !f || !KINDS.includes(f.critic) ? "finding" : microEligible(rowsBefore(at), f);
    if (why === null) openers.push({ row: r, epoch, round: Number(r.round_opened), kinds: [f!.critic], needsOpenBlocking: false });
    else reject(r, `micro ${why}`);
  };
  const replayRepin = async (r: LedgerRow) => {
    const d = String(r.decision); const q = await quoteRule(specs, key, d, String(r.quote), false, roundTs, reader);
    const capOk = r.rule === "legacy" ? r.cap === CRITIC_ROUND_CAP && r.cap_size === null : r.rule === "size" && r.cap === tableCap(r.cap_size);
    const ok = !!secret && verify(secret, r) && r.key === key && r.epoch === epoch && capOk && !("error" in q) && q.path === r.decision_path && q.sha === r.decision_sha && !decisionUsed(rows.slice(0, at), d, q);
    spend(r); consumeReset(d, r, q);
    if (!ok) { reject(r, `repin ${d}`); badRepins.push(r); }
  };
  for (const [index, r] of rows.entries()) {
    at = index;
    rowEpoch.push(epoch);
    if (r.row === "seed") for (const k of KINDS) take(k, Number(r[k]) || 0, (r.latest?.[k] as Returned[] | undefined) ?? []);
    else if (r.row === "round" && (Number(r.epoch) || 0) === epoch) {
      flagUnopened(r);
      roundTs = Number(r.ts) || 0; take(r.critic as Kind, Number(r.round) || 0, [r]); settleRestores(restores.filter(x => x.epoch === epoch), r);
    } else if (r.row === "reset") await replayReset(r);
    else if (r.row === "critical" && r.restore === true) {
      const info = await replayRestore(r);
      if (info) restores.push({ row: r, epoch, state: "owed", token: restoreToken(r), kind: info.kind, round: info.round }); else reject(r);
    } else if (r.row === "critical" && r.closure === true) await replayClosure(r);
    else if (r.row === "critical") await replayCritical(r);
    else if (r.row === "override") await replayOverride(r);
    else if (r.row === "extension") await replayExtension(r);
    else if (r.row === "micro") replayMicro(r);
    else if (r.row === "repin") await replayRepin(r);
  }
  return checkedNow();
}

const firstRowOf = (rows: LedgerRow[], epoch: number) => rows.find(r => (r.row === "seed" && epoch === 0) || (r.row === "round" && (Number(r.epoch) || 0) === epoch));
const hasPin = (r: LedgerRow) => r.row === "round" && PIN_FIELDS.some(f => r[f] !== undefined);
function listingOf(rows: LedgerRow[], key: string, epoch: number, secret: Buffer | null): string {
  const all = rows.filter(r => r.row === "listed" && r.epoch === epoch);
  if (!all.length) return "absent";
  const first = firstRowOf(rows, epoch);
  if (all.length > 1) return "listing duplicate";
  if (!secret || !verify(secret, all[0])) return "listing mac";
  if (all[0].key !== key) return "listing key";
  if (!first) return "listing names a missing first row";
  return lineSha(first) === all[0].first_row_sha ? "ok" : "listing digest";
}
type Known = { rule: Rule; source: CapSource; size: string | null; reason: string | null; kind: "size" | "legacy"; repin?: LedgerRow } | { fault: string } | null;
function knownRule(rows: LedgerRow[], key: string, epoch: number, secret: Buffer | null, dropped: Set<LedgerRow>): Known {
  const first = firstRowOf(rows, epoch);
  const listing = listingOf(rows, key, epoch, secret);
  const repin = rows.filter(r => r.row === "repin" && r.epoch === epoch && !dropped.has(r)).at(-1);
  if (!first) return listing === "absent" ? null : { fault: listing };
  if (repin) {
    if (repin.first_row_sha !== lineSha(first)) return { fault: "the repin's first row changed" };
    const legacy = repin.rule === "legacy";
    return { rule: legacy ? LEGACY_RULE : { cap: Number(repin.cap), legacy: false }, source: "repinned", size: repin.cap_size ?? null, reason: null, kind: legacy ? "legacy" : "size", repin };
  }
  if (listing !== "absent") return listing === "ok" ? { rule: LEGACY_RULE, source: "listed", size: null, reason: null, kind: "legacy" } : { fault: listing };
  const pinned = rows.filter(r => hasPin(r) && (Number(r.epoch) || 0) === epoch);
  if (!pinned.length) return { fault: "no pin and no listing" };
  if (pinned.length > 1) return { fault: "duplicate pin" };
  const p = pinned[0];
  if (p !== first) return { fault: "misplaced pin" };
  if (PIN_FIELDS.some(f => p[f] === undefined) || p.v !== 2) return { fault: "partial pin" };
  if (!secret || !verify(secret, p)) return { fault: "pin mac does not verify" };
  if (p.key !== key) return { fault: "pin names another ledger" };
  if (p.cap !== tableCap(p.cap_size)) return { fault: "off-table pin" };
  return { rule: { cap: p.cap, legacy: false }, source: "pinned", size: p.cap_size ?? null, reason: String(p.cap_reason), kind: "size" };
}
const CANDIDATES: Rule[] = [{ cap: 3, legacy: false }, { cap: 5, legacy: false }, { cap: 6, legacy: false }, LEGACY_RULE];
function unexplained(rows: LedgerRow[], run: ReplayRun, epoch: number, rule: Rule): string[] {
  const modes = rows.flatMap((r, i) => r.row === "round" && (Number(r.epoch) || 0) === epoch && run.rowEpoch[i] === epoch
    && !(r.mode === "full" ? Number(r.round) <= rule.cap : Number(r.round) > floorOf(rule)) ? [`mode ${i}`] : []);
  return [...run.badRows.filter(b => b.epoch === epoch).map(b => `${b.at} ${b.label}`), ...modes];
}
type EpochHead = Pick<EpochInfo, "cap" | "cap_source" | "cap_size" | "cap_reason" | "rule" | "pin_fault" | "fits">;
const headOf = (cap_source: CapSource, cap: number | null, rule: "size" | "legacy" | null, pin_fault: string | null = null): EpochHead => ({ cap, cap_source, cap_size: null, cap_reason: null, rule, pin_fault });

async function checkRecords(specs: string, key: string, rows: LedgerRow[], reader?: RoundReader): Promise<Checked> {
  const act = await activationOf(specs, rows, key);
  const secret = act.key;
  if (act.state !== "active") {
    const run = await replayRecords(specs, key, rows, reader, () => LEGACY_RULE, secret);
    const epochs = epochInfos(key, rows, run, act, () => act.state === "blocked" ? headOf("blocked", null, null) : headOf("not-active", CRITIC_ROUND_CAP, "legacy"));
    return { ...run, rule: LEGACY_RULE, act, epochs, current: epochs[run.epoch] };
  }
  const dropped = new Set<LedgerRow>(); const failed: string[] = [];
  for (;;) {
    const lastEpoch = Math.max(0, ...rows.map(r => r.row === "reset" || r.row === "round" ? Number(r.epoch) || 0 : 0));
    const known = Array.from({ length: lastEpoch + 1 }, (_, e) => knownRule(rows, key, e, secret, dropped));
    const fallback: Rule = { cap: CRITIC_ROUND_CAP, legacy: false };
    const rules = known.map(k => k && "rule" in k ? k.rule : fallback);
    const fits: Record<number, Rule[]> = {};
    const ruleFor = (e: number) => rules[e] ?? fallback;
    const replay = () => replayRecords(specs, key, rows, reader, ruleFor, secret);
    for (const [e, k] of known.entries()) {
      if (!k || !("fault" in k) || !firstRowOf(rows, e)) continue;
      const runs: { rule: Rule; left: string[] }[] = [];
      for (const rule of CANDIDATES) { rules[e] = rule; runs.push({ rule, left: unexplained(rows, await replay(), e, rule) }); }
      const common = runs.map(x => x.left.filter(l => !l.startsWith("mode "))).reduce((a, b) => a.filter(l => b.includes(l)));
      fits[e] = runs.filter(x => x.left.length === common.length && x.left.every(l => common.includes(l))).map(x => x.rule);
      rules[e] = fits[e][0] ?? CANDIDATES[2];
    }
    const run = await replay();
    let again = false;
    for (const [e, k] of known.entries()) {
      if (!k || !("repin" in k) || !k.repin) continue;
      const low = unexplained(rows, run, e, k.rule).some(l => l.startsWith("mode ") || / (spec|plan) round \d+$/.test(l));
      const refused = run.badRepins.includes(k.repin);
      if (!refused && !low) continue;
      dropped.add(k.repin); again = true;
      if (!refused) failed.push(`repin ${k.repin.decision}`);
    }
    if (again) continue;
    run.invalid.push(...failed);
    const epochs = epochInfos(key, rows, run, act, e => {
      const k = known[e];
      if (!k || !firstRowOf(rows, e)) return k && "fault" in k ? headOf("unknown", null, null, k.fault) : headOf("pending", null, null);
      if ("fault" in k) return { ...headOf("unknown", null, null, k.fault), fits: fits[e] };
      return { ...headOf(k.source, k.rule.cap, k.kind), cap_size: k.size, cap_reason: k.reason };
    });
    return { ...run, rule: ruleFor(run.epoch), act, epochs, current: epochs[run.epoch] };
  }
}

function epochInfos(key: string, rows: LedgerRow[], run: ReplayRun, act: Activation, of: (epoch: number) => EpochHead): EpochInfo[] {
  return Array.from({ length: run.epoch + 1 }, (_, epoch) => {
    const first = firstRowOf(rows, epoch); const sampled = act.marker?.bands[`${key}:${epoch}`] ?? null;
    const info = of(epoch);
    if (info.cap_source === "listed") { info.cap_size = sampled?.cap_size ?? null; info.cap_reason = sampled?.cap_reason ?? null; }
    const openers = run.allOpeners.filter(o => o.epoch === epoch).map((o): EpochOpener => {
      const sealed = rows.filter((r, i) => r.row === "round" && run.rowEpoch[i] === epoch && (Number(r.epoch) || 0) === epoch && Number(r.round) === o.round && o.kinds.includes(r.critic));
      const by = o.row.row === "micro" ? o.superseded ? "micro-superseded" : "micro" : o.row.row;
      const consumed = sealed.length > 0 && !o.superseded;
      const micro_diff = o.row.row === "micro" ? sealed.find(r => r.micro_diff !== undefined)?.micro_diff ?? null : null;
      return { record: rows.indexOf(o.row), ts: Number(o.row.ts) || 0, kinds: o.kinds, round: o.round, by, micro_diff, consumed, settled: consumed && sealed.every(r => !leftBlocking(r)) };
    });
    return { epoch, ...info, sampled, first_ts: first ? Number(first.ts) || null : null, openers };
  });
}

function settleRestores(restores: Restore[], r: LedgerRow): void {
  for (const x of restores) if (x.state === "owed" && x.kind === r.critic && Number(x.row.opens) === Number(r.round)) {
    if ((r.restore_holds ?? []).includes(restoreTag(x))) x.state = "held"; else if ((r.restore_breaks ?? []).includes(restoreTag(x))) x.state = "broken";
  }
}

type ReplayState = { openers: Opener[]; capBlocked: (k: Kind, cap: number) => boolean; openBlocking: () => boolean; rule?: Rule };
const openedBy = (s: ReplayState, kind: Kind, round: number) => s.openers.some(o => o.round === round && o.kinds.includes(kind) && (!o.needsOpenBlocking || s.openBlocking()));
function roundNeedsRecord(s: ReplayState, kind: Kind, round: number, cap = s.rule?.cap ?? CRITIC_ROUND_CAP): boolean {
  if (round <= cap) return false;
  if (round === cap + 1) return !(openedBy(s, kind, round) || KINDS.some(k => s.capBlocked(k, cap)));
  return !openedBy(s, kind, round);
}
const replayStateOf = (rows: Rows): ReplayState => ({ rule: ruleOf(rows), openers: rows.checked.openers, capBlocked: (k, cap) => blockedAt(rows, k, cap), openBlocking: () => openBlocking(rows).length > 0 });
function closureTargets(s: ReplayState, maxRound: Record<Kind, number>, cap = s.rule?.cap ?? CRITIC_ROUND_CAP): { kind: Kind; round: number }[] {
  return [...new Set(KINDS.map(k => maxRound[k] + 1))].sort((a, b) => a - b).flatMap(n => nextKinds(maxRound, n).filter(k => roundNeedsRecord(s, k, n, cap)).map(kind => ({ kind, round: n })));
}
function closureKinds(r: LedgerRow, s: ReplayState, maxRound: Record<Kind, number>, rule: Rule): Kind[] | null {
  const writer = Math.max(maxRound.spec, maxRound.plan); const opens = Number(r.opens);
  if (r.critics === undefined) return opens === writer + 1 && writer >= floorOf(rule) ? nextKinds(maxRound, opens) : null;
  const targets = (rule.legacy ? [rule.cap, LEGACY_ROUND_CAP] : [rule.cap]).flatMap(cap => closureTargets(s, maxRound, cap)); const critics: unknown[] = Array.isArray(r.critics) ? r.critics : [];
  const named = critics.length > 0 && new Set(critics).size === critics.length && critics.every(k => targets.some(t => t.kind === k && t.round === opens));
  return named ? critics as Kind[] : null;
}

function capRefusal(key: string, rows: LedgerRow[], kind: Kind, round: number): string | null {
  if (!roundNeedsRecord(replayStateOf(rows as Rows), kind, round)) return null;
  const cap = capNow(rows);
  const base = round === cap + 1 ? `${key} ${kind} round ${round} needs a blocking finding in round ${cap} of either kind; sign it under 848, its minors go to the build`
    : `${key} writer round ${round} needs a round-critical record with the operator's words (--decision and --quote; under decision 1418 a chief decision file quotes them and gives its reason)`;
  const lags = round === kindRound(rows, kind) + 1 && kindRound(rows, kind) < writerRound(rows);
  const text = lags ? `${base} (${kind} lags the writer round: open it with round-critical --closure --round ${kind}:${round}${extensionOffer(rows, kind, round)})` : base;
  const checked = (rows as Partial<Rows>).checked; const info = checked?.current;
  const suffix = info?.cap_source === "pinned" ? info.cap_size ? ` (limit ${cap} for size ${info.cap_size})` : ` (limit ${cap}, no size: ${info.cap_reason})`
    : info?.cap_source === "repinned" ? ` (limit ${cap}, repinned)` : "";
  return `${text}; if its bytes changed after the seal, open it with ${closureRoute(key, rows, kind, round)}${checked?.act?.state === "active" ? microHint(key, rows as Rows) : ""}${suffix}`;
}
function microHint(key: string, rows: Rows): string {
  if (microEligible(rows) !== null) return "";
  const [f] = allFindingsOf(latestOf(rows), KINDS);
  return ` or round-micro ${key} --finding ${qualified(f)} --why <line> --chief <session>`;
}
export function microEligible(rows: Rows, finding?: { critic: Kind; id: string; severity?: string; return_sha?: string }, exclude?: LedgerRow): string | null {
  const c = rows.checked;
  if (c.act.state !== "active" || !c.act.key) return "the ledger is not active";
  if (c.current && c.current.cap === null) return "the epoch's cap is unknown";
  const all = allFindingsOf(latestOf(rows), KINDS);
  const kind = finding?.critic ?? (all.length === 1 ? all[0].critic : undefined);
  const writer = writerRound(rows);
  if (kind) {
    if (kindRound(rows, kind) !== writer) return `${kind} lags the writer round`;
    const without = { ...replayStateOf(rows), openers: c.openers.filter(o => o.row !== exclude) };
    if (!roundNeedsRecord(without, kind, writer + 1)) return `${kind} round ${writer + 1} needs no record, so seal it as it is`;
  }
  if (all.length !== 1) return `the latest returns hold ${all.length} findings, not exactly one`;
  const [f] = all;
  if (!latestReturns(rows, f.critic).some(l => blockingOf(l).some(b => b.id === f.id))) return `${qualified(f)} is not blocking`;
  if (finding && (finding.critic !== f.critic || finding.id !== f.id || (finding.severity !== undefined && finding.severity !== f.severity) || (finding.return_sha !== undefined && finding.return_sha !== f.return_sha))) return `${qualified(finding)} is not the open finding ${qualified(f)}`;
  if (criticalOpenOf(rows).length) return "an operator-critical finding is open";
  if (owedOf(rows).length) return "a restore check is owed";
  if (c.openers.some(o => o.row.row === "micro" && o.row !== exclude) || rows.some(r => superseding(r) && r.epoch === c.epoch)) return "a micro-closure was already used in this epoch";
  return null;
}
function closureRoute(key: string, rows: LedgerRow[], kind: Kind, round: number): string {
  const targets = closureTargets(replayStateOf(rows as Rows), { spec: kindRound(rows, "spec"), plan: kindRound(rows, "plan") });
  const split = !(targets.length && targets.every(t => t.round === round));
  const list = allFindingsOf(latestOf(rows), split ? [kind] : targets.map(t => t.kind)).map(qualified).join(",");
  return `round-critical ${key} --closure${list ? ` --finding ${list}` : ""}${split ? ` --round ${kind}:${round}` : ""} --decision <d> --quote <q>`;
}
function extensionOffer(rows: LedgerRow[], kind: Kind, round: number): string {
  const aim = extensionAim({ spec: kindRound(rows, "spec"), plan: kindRound(rows, "plan") }, { spec: latestReturns(rows, "spec"), plan: latestReturns(rows, "plan") });
  return round > capNow(rows) + 1 && !!aim && "round" in aim && aim.round === round && aim.kinds.includes(kind) ? " or round-extension" : "";
}

function stateOf(key: string, rows: Rows): RoundState {
  const spec = kindRound(rows, "spec"); const plan = kindRound(rows, "plan");
  const latest = (kind: Kind) => latestRow(rows, kind) ?? (seededReturns(rows, kind).length ? seededReturns(rows, kind) : null);
  const modes = KINDS.map(kind => {
    const r = kindRound(rows, kind) + 1; const refusal = capRefusal(key, rows, kind, r);
    return { kind, r, mode: refusal ? "none" : r > capNow(rows) ? "closure" : "full", refusal };
  });
  const next = modes.some(m => m.mode === "full") ? "full" : modes.some(m => m.mode === "closure") ? "closure" : "none";
  return {
    key, epoch: rows.checked.epoch, spec, plan, writer: Math.max(spec, plan), next, why: modes.map(m => `${m.kind} round ${m.r}: ${m.refusal ?? m.mode}`).join("; "),
    latest: { spec: latest("spec"), plan: latest("plan") }, overrideUsed: rows.some(r => r.row === "override"),
    invalid: rows.checked.invalid, cap: rows.checked.current.cap, critical_open: criticalOpenOf(rows), restore_owed: restoreOwedOf(rows),
    cap_source: rows.checked.current.cap_source, cap_size: rows.checked.current.cap_size, pin_fault: rows.checked.current.pin_fault,
    micro: microLine(rows), epochs: rows.checked.epochs.map(({ fits: _, ...e }) => e), ledger_sha: rows.ledger_sha ?? sha256(Buffer.alloc(0)), activation_sha: rows.checked.act.activation_sha,
  };
}

function microLine(rows: Rows): string {
  const used = rows.checked.epochs[rows.checked.epoch]?.openers.find(o => o.by === "micro" || o.by === "micro-superseded");
  if (used) return rows.some(r => r.row === "round" && (Number(r.epoch) || 0) === rows.checked.epoch && Number(r.round) === used.round) ? "used" : `used, round ${used.round} still open`;
  const why = microEligible(rows);
  return why === null ? "available" : `not eligible (${why})`;
}
export function capLine(key: string, rows: Rows): string {
  const info = rows.checked.current;
  if (info.cap_source === "blocked") return `cap blocked (${rows.checked.act.reason})`;
  if (info.cap_source === "not-active") return "cap 5 (size rule not active here)";
  if (info.cap_source === "listed") return "cap 5 (in flight when the size rule began)";
  if (info.cap_source === "pending") return "cap pending (the first seal sets it from the size: S 3, M 5, L 6, XL 6, else 5)";
  if (info.cap_source === "unknown") return `cap unknown (pin fault: ${info.pin_fault}; repair: round-repin ${key} --size …${resetWouldBeAccepted(rows) ? ` or round-reset ${key}` : ""})`;
  if (info.cap_source === "repinned") return `cap ${info.cap} (${info.cap_size ?? info.rule}, repinned by decision ${rows.filter(r => r.row === "repin" && r.epoch === info.epoch).at(-1)?.decision})`;
  return info.cap_size ? `cap ${info.cap} (${info.cap_size}, pinned)` : `cap ${info.cap} (no size: ${info.cap_reason}, pinned)`;
}
export function refuseBlocked(rows: Rows): void {
  if (rows.checked.act.state === "blocked") throw new Error(rows.checked.act.reason!);
}
const resetWouldBeAccepted = (rows: Rows) => !rows.some(r => r.row === "reset") && !criticalOpenOf(rows).length && !owedOf(rows).length;
const faultText = (key: string, rows: Rows) => `${key} epoch ${rows.checked.epoch} has a pin fault (${rows.checked.current.pin_fault}); no round is admitted until the operator repins it (round-repin)${resetWouldBeAccepted(rows) ? " or resets it (round-reset)" : ""}`;
function refuseUnknown(key: string, rows: Rows): void {
  refuseBlocked(rows);
  if (rows.checked.current.cap_source === "unknown") throw new Error(faultText(key, rows));
}

export async function roundState(specsRoot: string, key: string): Promise<RoundState> {
  return stateOf(key, await loadLedger(specsRoot, key));
}
type Signatures = { records: ReleaseRecord[]; signer: SignerState };
function readSignatures(): Signatures | null {
  try { return { records: readOperatorRecords("spec", process.env), signer: readSignerState(process.env, null) }; } catch (e) {
    console.error(`round-status: the release signature records cannot be read (${e instanceof Error ? e.message : e}); a signed key shows its ledger state`);
    return null;
  }
}

async function editedSinceSeal(rows: Rows): Promise<string[]> {
  const out: string[] = [];
  for (const kind of KINDS) for (const s of roundBefore(rows, kind, kindRound(rows, kind) + 1).sealed) {
    const bytes = await readFile(s.read_path).catch(() => null);
    if (bytes !== null && sha256(bytes) !== s.read_sha) out.push(s.read_path);
  }
  return [...new Set(out)];
}

export async function roundStatus(specsRoot: string, key: string, sig: Signatures | null = readSignatures()): Promise<RoundStatus> {
  const rows = await loadLedger(specsRoot, key); const s = stateOf(key, rows);
  const records = (sig?.records ?? []).filter(r => resolve(String(r.spec_path)).startsWith(join(specsRoot, "/")));
  const line = sig ? specCheck(process.env, [key], null, { records, signer: sig.signer, issues: null }).lines[0] : "";
  const rec = line.startsWith(`SPEC ok ${key} `) ? records.find(r => r.id === line.split(" ").at(-1)) : undefined;
  if (rec) {
    const signed = { id: rec.id, decision: rec.decision ?? null, release: rec.release, spec_path: String(rec.spec_path), plan_path: rec.plan_path ?? null };
    return { ...s, next: "signed", why: `signed by ${rec.id}${rec.decision ? `, decision ${rec.decision}` : ""}: the spec${rec.plan_path ? " and plan" : ""} on disk are the signed bytes; ledger: ${s.why}`, signed };
  }
  const changed = s.next === "closure" || s.next === "none" ? await editedSinceSeal(rows) : [];
  const field = s.next === "closure" || s.next === "none" ? { changed_since_seal: changed } : {};
  if (s.next === "closure" && changed.length) return { ...s, next: "edited", why: `${changed.map(p => basename(p)).join(", ")} changed after its seal; ledger: ${s.why}`, edited: changed, ...field };
  return { ...s, ...field };
}
const restoreCheckBlocks = async (specsRoot: string, key: string) => owedOf(await loadLedger(specsRoot, key)).map(restoreCheckBlock);

export type UnsealedRound = { file: string; kind: Kind; round: number; command: string };
export async function unsealedRounds(specsRoot: string, key: string): Promise<{ unsealed: UnsealedRound[]; unread: string[] }> {
  const rows = await loadLedger(specsRoot, key);
  const real = (p: string) => realpath(p).catch(() => p);
  const named = new Set<string>();
  for (const kind of KINDS) for (const r of [...roundRows(rows, kind), ...seededReturns(rows, kind)]) named.add(await real(String(r.verdict_path)));
  const seededThrough = (kind: Kind) => epochNow(rows) > 0 ? 0 : Number(seedOf(rows)?.[kind]) || 0;
  const isAccountedFor = (kind: Kind, round: number, realFile: string) => round <= seededThrough(kind) || named.has(realFile);
  const out: UnsealedRound[] = []; const unread: string[] = [];
  for (const folder of [...SIGNATURE_DIRS, key].map(d => join(specsRoot, d))) {
    const names = await readdir(folder).then(n => n.sort(), (e: NodeJS.ErrnoException) => {
      if (e.code !== "ENOENT" && e.code !== "ENOTDIR") unread.push(`${folder}: ${e.code ?? e.message}`);
      return [] as string[];
    });
    for (const name of names) {
      const m = CRITIC_FILE.exec(name);
      if (!m || keyOf(join(folder, m[1])) !== key) continue;
      const file = join(folder, name);
      if (!await isFile(file)) continue;
      const kind = (m[2] ?? m[5]) as Kind; const round = Number(m[3] ?? m[4]);
      if (isAccountedFor(kind, round, await real(file))) continue;
      out.push({ file, kind, round, command: `bash scripts/handover/chief-kit/critic-seal.sh '${file.replace(/'/g, "'\\''")}' <file the critic read> <sha256 the critic quoted>` });
    }
  }
  return { unsealed: out, unread };
}

export type CriticBudget = { count: number; requestedRound: number; allowed: boolean; why: string | null; cap: number; prospective?: boolean; cap_reason?: string; rounds: { round: number; path: string }[] };
export async function readCriticBudget(specPath: string, kind: Kind, requestedRound?: number): Promise<CriticBudget> {
  const spec = await realpath(specPath); const key = keyOf(spec); const specs = specsRootOf(spec);
  if (!key || !specs) throw new Error(`${spec}: has no ticket key under a specs folder; name the spec <KEY>-<slug>.md or put it in specs/<KEY>/`);
  const rows = await loadLedger(specs, key);
  const count = kindRound(rows, kind); const requested = requestedRound ?? count + 1;
  const fault = rows.checked.act.state === "blocked" ? rows.checked.act.reason : rows.checked.current.cap_source === "unknown" ? faultText(key, rows) : null;
  const why = fault ?? (requested === count + 1 ? capRefusal(key, rows, kind, requested) : `${key} ${kind} round ${requested} is not the next round (${count + 1})`);
  const prospective: { cap: number; prospective?: boolean; cap_reason?: string } = rows.checked.current.cap_source !== "pending" ? { cap: capNow(rows) }
    : await readFile(spec).then(b => sizeCapOf(b, spec)).then(x => ({ cap: x.cap, prospective: true }), () => ({ cap: CRITIC_ROUND_CAP, cap_reason: "missing", prospective: true }));
  const seeded = seededReturns(rows, kind).map(x => ({ round: Number(seedOf(rows)?.[kind]) || 0, path: x.verdict_path }));
  const rounds = [...seeded, ...roundRows(rows, kind).map(r => ({ round: Number(r.round), path: String(r.verdict_path) }))]
    .sort((a, b) => a.round - b.round || (a.path < b.path ? -1 : a.path > b.path ? 1 : 0));
  return { count, requestedRound: requested, allowed: why === null, why, ...prospective, rounds };
}

type SealTarget = { v: string; page: string; text: string; kind: Kind; governing: string; specs: string; key: string };
async function sealTarget(verdict: string, readPath: string): Promise<SealTarget | null> {
  const v = await realpath(verdict); const page = await realpath(readPath);
  const text = await readCritic(v);
  const kind = verdictKind(lastLine(text));
  if (!kind || isJudgeReturn(basename(v))) return null;
  const { read, named, namedExists } = await sealSpecs(v, page);
  const governing = named && namedExists ? named : read;
  const specs = specsRootOf(governing);
  if (!specs) throw new Error(`${governing}: sits under no specs folder, so it has no round ledger; the seal is refused`);
  await readManifest(specs);
  const namedKey = named ? keyOf(named) : null; const readKey = keyOf(read);
  if (namedKey && readKey && namedKey !== readKey) throw new Error(`${basename(v)} is named for ${namedKey} but the file it read belongs to ${readKey}; the seal is refused`);
  const key = namedKey ?? readKey;
  if (!key) throw new Error(`${governing}: has no ticket key; name the spec <KEY>-<slug>.md or put it in specs/<KEY>/`);
  return { v, page, text, kind, governing, specs, key };
}

type SealedFile = { read_path: string; read_sha: string; seeded: boolean };
const sealedFileOf = (x: { read_path: unknown; read_sha: unknown }, seeded: boolean): SealedFile => ({ read_path: String(x.read_path), read_sha: String(x.read_sha), seeded });
const distinctFiles = (files: SealedFile[]) => files.filter((s, i) => files.findIndex(o => o.read_path === s.read_path && o.read_sha === s.read_sha) === i);
export function roundBefore(rows: LedgerRow[], kind: Kind, r: number, epoch = epochNow(rows)): { returns: { return_sha: string }[]; sealed: SealedFile[] } {
  const row = roundRows(rows, kind, epoch).filter(x => Number(x.round) === r - 1).at(-1);
  const seeds = seededReturns(rows, kind, epoch);
  const returns: { return_sha: string }[] = row ? [row as { return_sha: string }] : Number(seedOf(rows)?.[kind]) === r - 1 ? seeds : [];
  const own = row ? [sealedFileOf(row, false)] : seeds.flatMap(s => s.seals.map(x => sealedFileOf(x, true)));
  const later = returns.flatMap(y => sealsOfReturn(rows, y.return_sha, epoch)).map(x => sealedFileOf(x, false));
  return { returns, sealed: distinctFiles([...own, ...later]) };
}
export const closureMarker = (key: string, kind: Kind, r: number, returnSha: string) => `CLOSURE-CHECK ${key} ${kind} r${r - 1} ${returnSha.slice(0, 12)}`;
function parseClosureMarker(line: string): { key: string; kind: string; round: number } {
  const check = /^CLOSURE-CHECK (\S+) (spec|plan) r([1-9]\d*) [a-f0-9]{12}$/.exec(line);
  const marker = check ?? /^CLOSURE-FIX (\S+) (spec|plan) r([1-9]\d*)$/.exec(line);
  const round = Number(marker?.[3]) + (check ? 1 : 0);
  if (!marker || !KEY_FOLDER.test(marker[1]) || !Number.isSafeInteger(round)) throw new Error("marker-parse: invalid closure marker");
  return { key: marker[1], kind: marker[2], round };
}

async function snapshotsOf(specs: string, key: string, sealed: SealedFile[]): Promise<Map<string, string>> {
  const out = new Map<string, string>();
  for (const s of sealed) {
    const path = join(ledgerDirOf(specs), ledgerEntryNames(key).folder, s.read_sha);
    const bytes = await readFile(path).catch((e: NodeJS.ErrnoException) => { if (e.code === "ENOENT") return null; throw e; });
    if (bytes === null) { if (s.seeded) continue; throw new Error(`snapshot ${s.read_sha} was edited`); }
    if (sha256(bytes) !== s.read_sha) throw new Error(`snapshot ${s.read_sha} was edited`);
    out.set(s.read_path, path);
  }
  return out;
}
async function diffOf(snapshot: string, now: string, label: string): Promise<string> {
  const exists = await isFile(now);
  const p = Bun.spawn(["diff", "-u", "-L", `a/${label}`, "-L", `b/${label}`, snapshot, exists ? now : "/dev/null"], { stdout: "pipe", stderr: "pipe" });
  const [out, err] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text()]);
  const code = await p.exited;
  if (code > 1) throw new Error(`diff of ${label} failed (exit ${code}): ${err.trim()}`);
  return out;
}
type ClosureSide = { text: string; changed: boolean[] };
function closureSides(diff: string): ClosureSide[] {
  const lines = diff.split("\n");
  const body = lines[0]?.startsWith("--- ") && lines[1]?.startsWith("+++ ") ? lines.slice(2) : lines;
  const hunks: { old: [string, boolean][]; now: [string, boolean][] }[] = [{ old: [], now: [] }];
  for (const l of body) {
    const h = hunks.at(-1)!;
    if (l.startsWith("@@")) hunks.push({ old: [], now: [] });
    else if (l.startsWith(" ")) { h.old.push([l.slice(1), false]); h.now.push([l.slice(1), false]); }
    else if (l.startsWith("-")) h.old.push([l.slice(1), true]);
    else if (l.startsWith("+")) h.now.push([l.slice(1), true]);
  }
  const sideOf = (side: [string, boolean][]): ClosureSide => {
    let text = ""; const changed: boolean[] = [];
    for (const [line, flag] of side) for (const c of `${line}\n`) {
      if (!/\s/.test(c)) { text += c; for (let i = 0; i < c.length; i++) changed.push(flag); }
      else if (!text.endsWith(" ")) { text += " "; changed.push(false); }
    }
    return { text, changed };
  };
  return hunks.flatMap(h => [h.old, h.now]).filter(side => side.some(([, flag]) => flag)).map(sideOf);
}
function quoteInChange(quote: string, sides: ClosureSide[]): boolean {
  const q = normText(quote);
  if (q.length < 12) return false;
  return sides.some(s => {
    for (let i = s.text.indexOf(q); i !== -1; i = s.text.indexOf(q, i + 1)) if (s.changed.slice(i, i + q.length).includes(true)) return true;
    return false;
  });
}
const closureClassesOf = (f: Finding) => new Set<string>(["out-of-closure", ...(f.reopens ? ["reopens"] : []), ...(f.regression ? ["regression"] : []), ...(f.regression && f.severity === "major" ? ["regression-unverified"] : [])]);

async function inferredBaseline(from: { verdict: string; text: string }): Promise<SealedFile[]> {
  const files: SealedFile[] = [];
  for (const q of readQuotesOf(from.text)) {
    const abs = resolve(dirname(from.verdict), q.path);
    files.push(sealedFileOf({ read_path: await realpath(abs).catch(() => abs), read_sha: q.sha }, true));
  }
  return distinctFiles(files);
}

async function closureCheck(specs: string, key: string, kind: Kind, r: number, rows: LedgerRow[], text: string | null, page: string, from: { verdict: string; text: string }): Promise<{ changed: ClosureSide[]; baseline: SealedFile[] | null }> {
  const prev = roundBefore(rows, kind, r);
  if (text !== null) {
    const markers = prev.returns.map(x => closureMarker(key, kind, r, x.return_sha));
    if (!text.split("\n").map(l => l.trim()).some(l => markers.includes(l))) throw new Error(`${key} ${kind} round ${r} is a closure check of round ${r - 1}; build its input with closure-pack`);
  }
  const baseline = prev.sealed.length || ![capNow(rows) + 1, floorOf(ruleOf(rows)) + 1].includes(r) ? null : await inferredBaseline(from);
  const sealed = baseline ?? prev.sealed;
  const pageSha = baseline ? sha256(await readFile(page)) : null;
  if (!sealed.some(s => s.read_path === page && (pageSha === null || s.read_sha === pageSha))) throw new Error(`${key} ${kind} round ${r} is a closure check of the files round ${r - 1} read: ${[...new Set(sealed.map(s => s.read_path))].join(", ")}`);
  const snaps = await snapshotsOf(specs, key, sealed);
  const changed: ClosureSide[] = [];
  for (const [path, snap] of snaps) changed.push(...closureSides(await diffOf(snap, path, basename(path))));
  const scope = await readClosureScope(specs, key);
  if (scope?.micro && scope.round === r) for (const path of scope.editable.filter(p => !sealed.some(s => s.read_path === p))) {
    const sum = scope.preimage[path];
    if (sum) changed.push(...closureSides(await diffOf(closureSnapshot(specs, key, sum), path, basename(path))));
  }
  const held: SealedFile[] = [];
  for (const s of baseline ?? []) {
    const bytes = await readFile(s.read_path).catch(() => null);
    if (bytes !== null && sha256(bytes) === s.read_sha) held.push(s);
  }
  return { changed, baseline: baseline && held };
}

function sortClosure(text: string, findings: Finding[], openIds: Set<string>, sides: ClosureSide[], inferred: boolean): Finding[] {
  const lines = text.split("\n");
  const bare = (id: string) => id.replace(/^R\d+-(?=\S)/, "");
  const open = new Set([...openIds].map(bare));
  return findings.map(f => {
    const line = (lines.find(l => FINDING_LINE.exec(l)?.[1] === f.id) ?? "").replaceAll("\\`", "`");
    const quoted = [...line.matchAll(/`([^`]{12,})`/g)].map(m => m[1]);
    const allowed = closureClassesOf(f);
    const cls = f.reopens && open.has(bare(f.reopens)) ? "reopens"
      : allowed.has("regression") && (inferred || quoted.some(q => quoteInChange(q, sides))) ? "regression"
      : allowed.has("regression-unverified") ? "regression-unverified"
      : "out-of-closure";
    return { ...f, class: cls };
  });
}

const SHA_FIRST = /^(READ(?:-SHA256)? )[0-9a-f]{64}( {1,2}\S.*)$/;
const PATH_FIRST = /^(READ(?:-SHA256)? \S(?:.*\S)? )[0-9a-f]{64}$/;
const coreSha = (text: string) => returnSha(text.split("\n").map(l => SHA_FIRST.test(l) ? l.replace(SHA_FIRST, `$1${"0".repeat(64)}$2`) : l.replace(PATH_FIRST, `$1${"0".repeat(64)}`)).join("\n"));
const resavedOf = (rows: Rows, round: { return_sha?: unknown; epoch?: unknown }) => sealsOfReturn(rows, round.return_sha, Number(round.epoch) || 0).filter(r => typeof r.resaved_sha === "string").map(r => String(r.resaved_sha));
const returnMatches = (rows: Rows, round: { return_sha?: unknown; epoch?: unknown }, text: string) => { const h = returnSha(text); return h === round.return_sha || resavedOf(rows, round).includes(h); };
type Admission = { round: number; mode: "full" | "closure"; findings?: Finding[]; baseline?: SealedFile[] };
async function priorRound(t: SealTarget, rows: Rows, pageSha: string): Promise<LedgerRow | undefined> {
  const sum = returnSha(t.text); const core = coreSha(t.text);
  const same = rows.find(r => r.row === "round" && (Number(r.epoch) || 0) === rows.checked.epoch && r.return_sha === sum);
  if (same) return same;
  const resealed = (r: LedgerRow) => [r, ...sealsOfReturn(rows, r.return_sha)].some(x => x.read_path === t.page && x.read_sha !== pageSha);
  const last = rows.filter(r => r.row === "round" && (Number(r.epoch) || 0) === rows.checked.epoch && r.core_sha === core && r.critic === t.kind && r.verdict_path === t.v).at(-1);
  return last && !resealed(last) ? last : undefined;
}

async function admit(t: SealTarget, rows: Rows, known?: { prior: LedgerRow | undefined }): Promise<Admission | null> {
  const sum = returnSha(t.text);
  const from = { verdict: t.v, text: t.text };
  const prior = known ? known.prior : await priorRound(t, rows, sha256(await readFile(t.page)));
  if (prior || KINDS.some(k => seededReturns(rows, k).some(x => x.return_sha === sum))) {
    if (prior?.mode === "closure") await closureCheck(t.specs, t.key, prior.critic, Number(prior.round), rows, null, t.page, from);
    return null;
  }
  refuseUnknown(t.key, rows);
  const round = kindRound(rows, t.kind) + 1;
  const refusal = capRefusal(t.key, rows, t.kind, round);
  if (refusal) throw new Error(refusal);
  const owed = owedOf(rows).filter(x => x.kind === t.kind && Number(x.row.opens) === round);
  const parsed = parseFindings(t.text, t.kind, round); const answers = [...(parsed.restore_holds ?? []), ...(parsed.restore_breaks ?? [])];
  const ids = parsed.findings.map(f => f.id); const repeated = ids.find((id, i) => ids.indexOf(id) !== i);
  if (repeated !== undefined) throw new Error(`${t.key} ${basename(t.v)} names finding ${repeated} more than once; give each finding its own id`);
  if (!owed.length && answers.length) throw new Error(`${t.key} ${t.kind} round ${round} owes no restore check: its return carries a RESTORE-HOLDS or RESTORE-BREAKS line; give that block to the round it names`);
  if (owed.length) {
    const tags = owed.map(restoreTag);
    if (tags.some(tag => answers.filter(a => a === tag).length !== 1) || answers.some(a => !tags.includes(a))) {
      const x = owed[0];
      throw new Error(`${t.key} ${t.kind} round ${round} is the restore check of ${x.row.id}: its return needs one RESTORE-HOLDS or RESTORE-BREAKS line for ${x.row.id} decision ${x.row.decision} with the block's token; give the critic the RESTORE-CHECK block`);
    }
  }
  if (round <= capNow(rows)) {
    if (namedLinesOf(t.text).length) throw new Error(`${t.key} ${t.kind} round ${round} is a full round: its return carries a NAMED-FIXED or NAMED-OPEN line, which answers a closure check only`);
    return { round, mode: "full" };
  }
  const { changed, baseline } = await closureCheck(t.specs, t.key, t.kind, round, rows, t.text, t.page, from);
  namedGate(t, round, allFindingsOf(latestOf(rows), [t.kind]), parsed.findings);
  return { round, mode: "closure", findings: sortClosure(t.text, parseFindings(t.text, t.kind, round).findings, new Set(openBlocking(rows).map(b => b.id)), changed, baseline !== null), ...(baseline ? { baseline } : {}) };
}

function namedGate(t: SealTarget, round: number, required: Named[], headings: Finding[]): void {
  const answers = namedAnswersOf(t.text); const where = `${t.key} ${t.kind} round ${round}`;
  const malformed = namedLinesOf(t.text).find(l => !NAMED_LINE.test(l));
  if (malformed !== undefined) throw new Error(`${where}: '${malformed}' is not NAMED-FIXED <id> <token> or NAMED-OPEN <id> <token> -> <new id>`);
  for (const f of required) {
    const token = namedToken(f); const mine = answers.filter(a => a.id === f.id && a.token === token); const other = answers.find(a => a.id === f.id && a.token !== token);
    if (mine.length !== 1) throw new Error(`${where} answers ${f.id} ${mine.length > 1 ? "more than once" : other ? `with token ${other.token}` : "nowhere"}: its return needs exactly one NAMED-FIXED or NAMED-OPEN line for ${f.id} with token ${token}; give the critic the closure-pack`);
  }
  const extra = answers.find(a => !required.some(f => f.id === a.id && namedToken(f) === a.token));
  if (extra) throw new Error(`${where} answers ${extra.id}, which is not a finding the round must answer`);
  const bad = answers.find(a => a.open ? !a.to || !headings.some(h => h.id === a.to) : a.to !== undefined);
  if (bad) throw new Error(bad.open ? `${where}: NAMED-OPEN ${bad.id} points at ${bad.to ?? "nothing"}, which is not a finding heading of this return` : `${where}: NAMED-FIXED ${bad.id} points at ${bad.to}; only NAMED-OPEN names a new finding`);
}

export async function refuseRoundPastCap(verdict: string, readPath: string): Promise<void> {
  const t = await sealTarget(verdict, readPath);
  if (t) await admit(t, await loadLedger(t.specs, t.key));
}

const lintPassed = new Set<string>();

function lintLines(lint: Lint): string[] {
  if ("unavailable" in lint) { console.error(`NOTE: trace lint unavailable (${lint.unavailable}); not checked`); return []; }
  return lint.ok ? [] : lint.lines;
}

export async function sealRound(verdict: string, readPath: string): Promise<void> {
  const t = await sealTarget(verdict, readPath);
  if (!t) return;
  const governing = await readFile(t.governing, "utf8");
  if (estimateLine(governing)) {
    const plan = t.kind === "plan" ? planOf(t.governing) : null;
    const keyOfBytes = async (spec: string) => JSON.stringify([t.governing, sha256(Buffer.from(spec)), plan, plan === null ? null : sha256(await readFile(plan))]);
    const key = await keyOfBytes(governing);
    if (!lintPassed.has(key)) {
      const lint = traceLint(t.governing, plan);
      const lines = lintLines(lint);
      if (lines.length) throw new Error(`${t.v} reads bytes the signer's trace lint refuses; fix them and run the critic again for round ${kindRound(await loadLedger(t.specs, t.key), t.kind) + 1}: ${lines.join("\n")}`);
      const citesNothing = !governing.includes("`");
      if ("ok" in lint && lint.ok && citesNothing && await keyOfBytes(await readFile(t.governing, "utf8")) === key) lintPassed.add(key);
    }
  }
  await withWriteLock(t.specs, t.key, async () => {
    if (await readCritic(t.v) !== t.text) throw new Error(`${t.v} changed before its seal`);
    const bytes = await readFile(t.page); const readSha = sha256(bytes); const sum = returnSha(t.text);
    const rows = await loadLedger(t.specs, t.key);
    refuseBlocked(rows);
    const scope = await readClosureScope(t.specs, t.key);
    const live = scope?.micro && scope.epoch === rows.checked.epoch ? scope : null;
    if (live && live.micro!.kind !== t.kind) throw new Error(`${t.key} has a live micro-closure scope; finish or restore it first`);
    const known = { prior: await priorRound(t, rows, readSha) };
    const admitted = await admit(t, rows, known);
    const file = join(ledgerDirOf(t.specs), ledgerEntryNames(t.key).file);
    if (admitted === null) {
      if (known.prior && microOpener(rows, t.kind, Number(known.prior.round))) await microSealCheck(t, rows, live, Number(known.prior.round), readSha, false);
      await snapshotBytes(t.specs, t.key, bytes, readSha);
      await appendFile(file, `${JSON.stringify({ v: 1, ts: Date.now(), key: t.key, row: "seal", epoch: rows.checked.epoch, return_sha: String(known.prior?.return_sha ?? sum), ...(known.prior && known.prior.return_sha !== sum ? { resaved_sha: sum } : {}), read_path: t.page, read_sha: readSha })}\n`);
      return;
    }
    if (!seedOf(rows) && !rows.some(r => r.row === "round") && !namesTicket(await readFile(t.governing, "utf8"), t.key)) throw new Error(`${t.governing}: front matter has no tickets: line naming ${t.key}`);
    const micro = microOpener(rows, t.kind, admitted.round) ? await microSealCheck(t, rows, live, admitted.round, readSha, true) : {};
    let row: LedgerRow = { v: 1, ts: Date.now(), key: t.key, row: "round", critic: t.kind, round: admitted.round, epoch: rows.checked.epoch, return_sha: sum, core_sha: coreSha(t.text), verdict_path: t.v, read_path: t.page, read_sha: readSha, verdict: lastLine(t.text), mode: admitted.mode, ...parseFindings(t.text, t.kind, admitted.round), ...(admitted.findings ? { findings: admitted.findings } : {}), ...(admitted.baseline ? { baseline: "inferred", baseline_files: admitted.baseline.map(({ read_path, read_sha }) => ({ read_path, read_sha })) } : {}), ...micro };
    if (rows.checked.act.state === "active" && !firstRowOf(rows, rows.checked.epoch)) row = await pinRow(t, rows, row);
    await snapshotBytes(t.specs, t.key, bytes, readSha);
    await appendFile(file, `${JSON.stringify(row)}\n`);
  });
}

async function pinRow(t: SealTarget, rows: Rows, base: LedgerRow): Promise<LedgerRow> {
  const spec = await realpath(t.governing); const specBytes = await readFile(spec);
  const size = await sizeCapOf(specBytes, spec).catch((e: Error) => { throw new Error(`${t.key}: ${e.message}`); });
  const specSha = sha256(specBytes);
  const quotes = await Promise.all(readQuotesOf(t.text).map(async q => { const abs = resolve(dirname(t.v), q.path); return { sha: q.sha, path: await realpath(abs).catch(() => abs) }; }));
  const needed: [string, string][] = [[spec, specSha]];
  if (size.estimate_path) needed.push([await realpath(size.estimate_path), size.estimate_sha]);
  for (const [path, sum] of needed) {
    const shas = new Set(quotes.filter(q => q.path === path).map(q => q.sha));
    const why = !shas.size ? "missing quote" : shas.size > 1 ? "two quotes for one path" : !shas.has(sum) ? "quote differs from the current bytes" : null;
    if (why) throw new Error(`${t.key} round 1 pins the round cap from the files the critic read: ${path}: ${why}`);
  }
  const body = { ...base, v: 2, ...size, spec_sha: specSha };
  const row = { ...body, mac: macOf(rows.checked.act.key!, body) };
  const probe = await checkRecords(t.specs, t.key, [...rows, row]);
  if (probe.current.cap_source !== "pinned" || probe.invalid.length > rows.checked.invalid.length) throw new Error(`${t.key}: the cap pin would not validate on read (${probe.current.pin_fault ?? probe.invalid.at(-1) ?? "unknown"}); nothing was written`);
  await snapshotBytes(t.specs, t.key, specBytes, specSha);
  return row;
}

const microOpener = (rows: Rows, kind: Kind, round: number) => rows.checked.openers.find(o => o.round === round && o.kinds.includes(kind) && (o.row.row === "micro" || superseding(o.row)));
const PACK_LINE = /^MICRO-PACK (\S+) (spec|plan) r([1-9]\d*) ([0-9a-f]{12})$/;
function effectiveOpener(rows: Rows, round: number): { grant: LedgerRow; override: LedgerRow | null; record: number } | null {
  const info = rows.checked.epochs[rows.checked.epoch];
  const granted = info.openers.find(o => o.round === round && (o.by === "micro" || o.by === "micro-superseded"));
  if (!granted) return null;
  const override = rows.find(r => superseding(r) && r.epoch === rows.checked.epoch && Number(r.round_opened) === round && rows.checked.override === r) ?? null;
  return { grant: rows[granted.record], override, record: override ? rows.indexOf(override) : granted.record };
}
const countedDigest = (counted: ClosureHashes, except: string[]) => sha256(Buffer.from(JSON.stringify(Object.entries(counted).filter(([p]) => !except.includes(p)).sort(([a], [b]) => a < b ? -1 : 1))));
const packToken = (kind: Kind, scopeId: string, record: number, digest: string) => sha256(Buffer.from(JSON.stringify([kind, scopeId, record, digest])));
async function microSealCheck(t: SealTarget, rows: Rows, scope: ClosureScope | null, round: number, readSha: string, first: boolean): Promise<Record<string, unknown>> {
  const eff = effectiveOpener(rows, round)!;
  const micro = scope?.micro;
  if (!micro || scope!.round !== round || micro.grant_mac !== eff.grant.mac) throw new Error(`${t.key}: a micro-closure round needs closure-pack --writer after its grant and before its edit`);
  if (eff.override && micro.superseded_by !== eff.record) throw new Error(`${t.key} round ${round} was superseded by an override; build the ${t.kind} pack again`);
  const stored = micro.packs?.[t.kind];
  if (!scope!.counted || !stored) throw new Error(`${t.key} micro-closure: build the ${t.kind} pack for this edit before sealing`);
  verifyClosureHashes(scope!, await closureHashes(t.specs, scope!), scope!.verdicts);
  if (scope!.counted[t.page] !== readSha) throw new Error(`closure-pack: changed since the pack was counted: ${t.page}`);
  if (!first) return {};
  if (stored !== packToken(t.kind, micro.scope_id, eff.record, countedDigest(scope!.counted, scope!.verdicts))) throw new Error(`${t.key} micro-closure: build the ${t.kind} pack for this edit before sealing`);
  const lines = t.text.split("\n").filter(l => l.startsWith("MICRO-PACK"));
  const m = lines.length === 1 ? PACK_LINE.exec(lines[0].trim()) : null;
  if (!m || m[1] !== t.key || m[2] !== t.kind || Number(m[3]) !== round || m[4] !== stored.slice(0, 12)) throw new Error(`${t.key} micro-closure: this return reviewed another pack; give the critic the current ${t.kind} pack`);
  if (eff.override) return {};
  const why = microEligible(rows, eff.grant.finding, eff.grant);
  if (why) throw new Error(`${t.key} micro-closure: no longer eligible (${why})`);
  return { micro_diff: micro.total };
}

export type LedgerVerdict = { key: string; kind: Kind; round: number; mode: string };
export async function ledgerVerify(file: string, opts: { spec?: string; sign?: boolean } = {}): Promise<LedgerVerdict> {
  const abs = await realpath(file).catch(() => { throw new Error(`${file}: not found`); });
  return verifyReturn(abs, await readCritic(abs), opts);
}

export function cappedReader(specs: string, key: string) {
  const files = new Map<string, { bytes: Buffer; sha256: string; mtime_ms: number }>();
  const aliases = new Map<string, string>();
  const directories = new Map<string, { directory: string; keep: Keep; canonical: string | null; names: string[] }>();
  const pins = new Map<string, EvidenceFilePin | HistoryPin>();
  const selections: Extract<EvidencePin, { role: "decision-selection" }>[] = [];
  const fail = (path: string) => { throw new Error(`capped-fold: evidence changed or is unreadable: ${path}`); };
  const canonical = async (path: string) => {
    if (!isAbsolute(path)) throw new Error(`capped-fold: expected an absolute path: ${path}`);
    const abs = await realpath(path);
    if (path !== abs) throw new Error(`capped-fold: evidence lookup must be canonical: ${path}`);
    if (aliases.has(path) && aliases.get(path) !== abs) fail(path);
    aliases.set(path, abs); aliases.set(abs, abs);
    return abs;
  };
  const roleOf = (path: string): EvidenceFilePin["role"] => path === manifestFile(specs) ? "manifest"
    : path === join(ledgerDirOf(specs), ledgerEntryNames(key).file) ? "ledger"
    : dirname(path) === join(ledgerDirOf(specs), ledgerEntryNames(key).folder) ? "snapshot"
    : dirname(path) === join(specs, "decisions") ? "decision" : "artifact";
  const read = async (path: string, role: EvidenceFilePin["role"] | "history" = roleOf(path)) => {
    const abs = await canonical(path);
    if (!files.has(abs)) {
      const got = pinnedRead(abs);
      if (!("bytes" in got)) return fail(abs);
      files.set(abs, got);
    }
    const got = files.get(abs)!;
    if (pins.has(abs) && pins.get(abs)!.role !== role) throw new Error(`capped-fold: conflicting evidence roles: ${abs}`);
    pins.set(abs, { role, path: abs, sha256: got.sha256, ...(role === "decision" ? { mtime_ms: got.mtime_ms } : {}) });
    return got;
  };
  const listingId = (directory: string, filter: Filter) => JSON.stringify([directory, filter.id]);
  const names = async (directory: string, filter: Filter) => {
    const id = listingId(directory, filter);
    if (!directories.has(id)) directories.set(id, { directory, keep: filter.keep, ...canonicalDirectoryNames(directory, filter.keep) });
    return directories.get(id)!.names;
  };
  const decision = async (number: string) => {
    const directory = join(specs, "decisions"); const filter = decisionFilter(number); const selected = selectDecisionNames(await names(directory, filter), number);
    if (selected.length !== 1 || directories.get(listingId(directory, filter))!.canonical !== directory) fail(directory);
    if (!selections.some(s => s.decision === number)) selections.push({ role: "decision-selection", directory, decision: number, names: selected });
  };
  const recheck = async () => {
    for (const [path, pin] of pins) {
      const got = pinnedRead(path);
      if (!("bytes" in got) || got.sha256 !== pin.sha256 || (pin.role === "decision" && got.mtime_ms !== pin.mtime_ms)) fail(path);
    }
    for (const [path, abs] of aliases) if (await realpath(path).catch(() => null) !== abs) fail(path);
    for (const { directory, keep, canonical, names: held } of directories.values()) {
      if (await realpath(directory).catch(() => null) !== canonical) fail(directory);
      if (JSON.stringify(boundedDirectoryNames(directory, keep)) !== JSON.stringify(held)) fail(directory);
    }
  };
  return { read, names, canonical, decision, recheck, pins: () => [...pins.values(), ...selections] };
}

function cappedDeclaredKey(text: string, key: string, frontmatter: boolean): void {
  if (frontmatter) {
    cappedHeadDeclared(text, [key], true);
    const declared = declaredTickets(text);
    if (declared?.length !== 1 || declared[0] !== key) throw new Error(`capped-fold: header must declare only ${key}`);
    return;
  }
  const lines = [...text.matchAll(/^Keys?:\s*(.+)$/gm)];
  if (!lines.length) return;
  if (lines.length !== 1 || !new RegExp(`^(?:${key}|\\[\\s*${key}\\s*\\])$`).test(lines[0][1].trim())) throw new Error(`capped-fold: return must declare only ${key}`);
}

export function cappedHeadDeclared(text: string, keys: readonly string[], frontmatter: boolean): void {
  const wanted = [...keys].sort().join(", ");
  text = text.replace(/\r\n/g, "\n");
  const head = frontmatter ? text.split(/^## /m)[0] : text;
  const lines = [...head.matchAll(frontmatter ? /^(?:Keys?|- Tickets?):[ \t]*(.*)$/gm : /^Keys?:[ \t]*(.*)$/gm)];
  const names = (value: string) => { try { optionalReturnAgreement(`Keys: ${value}`, { keys }); return true; } catch { return false; } };
  if (lines.length > 1 || (lines.length === 1 && !names(lines[0][1]))) throw new Error(`capped-fold: header must declare only ${wanted}`);
  if (!frontmatter || !/^tickets?:/m.test(/^---\n([\s\S]*?)\n---(?:\n|$)/.exec(text)?.[1] ?? "")) return;
  const declared = declaredTickets(text);
  if (!declared || declared.length !== keys.length || !keys.every(key => declared.includes(key))) throw new Error(`capped-fold: tickets must declare only ${wanted}`);
}

export function signShapeProblems(path: string, text: string, spec: boolean): string[] {
  const name = basename(path); const problems: string[] = [];
  if (/^tickets?:/m.test(/^---\n([\s\S]*?)\n---(?:\n|$)/.exec(text)?.[1] ?? "")) {
    const declared = declaredTickets(text);
    if (!declared) problems.push(`${name}: the tickets line does not parse (one key per item; an annotation in parentheses names no key)`);
    else {
      try { cappedHeadDeclared(text, declared, true); } catch (e) { problems.push(`${name}: ${(e as Error).message.replace(/^capped-fold: /, "")}`); }
      const key = keyOf(path);
      if (key && !declared.includes(key)) problems.push(`${name}: the file names ${key}, which its tickets line does not declare`);
    }
  }
  if (spec) {
    const lines = parseResidualLines(criticRounds(text));
    for (const l of lines.idList) problems.push(`${name}: a residual line names several findings; write one 'R<round>-<id>: <disposition>' line each: ${l.trim()}`);
    for (const l of lines.nearMiss) problems.push(`${name}: a residual line at the highest round does not parse as '<R|P><round>-<id>: <disposition>': ${l.trim()}`);
  }
  return problems;
}

const cappedPathKeys = (path: string) => [KEY_FOLDER.test(basename(dirname(path))) ? basename(dirname(path)) : null,
  /^([A-Z][A-Z0-9]+-[0-9]+)(?=[-.])/.exec(basename(path))?.[1]].filter((key): key is string => !!key);

const recapBullet = (line: string) => {
  const parenthetical = /^[ \t]*[-*][ \t]+\*\*[A-Za-z][\w.-]*\*\*[ \t]*\(([^()]*)\)/.exec(line)?.[1];
  return parenthetical !== undefined && /^\s*(?:fixed|assumption|ceiling|ponytail|deferred)(?=$|[\s;,:]|\.(?:\s|$))/i.test(parenthetical)
    && !/\b(?:blocking|blocker|critical|major|medium|minor|nit|unrated)\b/i.test(parenthetical);
};

function cappedFindings(text: string, kind: Kind, round: number, row: LedgerRow, headingOk: (parenthetical: string) => boolean): Finding[] {
  const count = lastLine(text) === CLEAN[kind] ? 0 : Number(new RegExp(`^${kind.toUpperCase()} FINDINGS ([0-9]+)$`).exec(lastLine(text))?.[1]);
  if (!Number.isSafeInteger(count) || count < 0 || count > 4096) throw new Error("capped-fold: invalid finding count");
  const candidates = text.split("\n").filter(l => /^[ \t]*[-*][ \t]+\*\*[A-Za-z][\w.-]*\*\*[ \t]*\(/.test(l) && !recapBullet(l));
  for (const line of candidates) {
    const match = FINDING_LINE.exec(line);
    if (!match || !headingOk(match[2])) throw new Error(`capped-fold: ineligible finding heading: ${line}`);
  }
  const parsed = parseFindings(text, kind, round);
  const findings = parsed.findings;
  if (!Number.isSafeInteger(count) || count !== findings.length || count !== candidates.length || count !== row.findings.length
    || parsed.unrated_ids.length || row.unrated_ids.length || new Set(findings.map(f => f.id)).size !== count) throw new Error("capped-fold: finding count/IDs do not agree");
  const ordered = (fs: Finding[]) => JSON.stringify(fs.map(f => [f.id, f.severity]).sort((a, b) => a[0].localeCompare(b[0])));
  const ledgerFindings = row.findings as Finding[];
  if (ledgerFindings.some(f => Object.keys(f).some(k => !["id", "severity", "class"].includes(k)) || (f.class && (row.mode !== "closure" || f.class !== "out-of-closure")))
    || ordered(findings) !== ordered(ledgerFindings.map(({ class: _class, ...f }) => f))) throw new Error("capped-fold: ledger findings do not agree or are blocking");
  return findings;
}

export async function cappedLatest(spec: string, plan: string, reader: RoundReader, expected: [ReturnPin, ReturnPin], history?: ReadonlySet<string>): Promise<void> {
  const key = keyOf(spec)!;
  for (const directory of returnDirectories(key, spec, plan, expected)) {
    checkLatestReturns(directory, await reader.names(directory, { id: `returns:${key}`, keep: latestReturnName(directory, key) }), key, expected, history);
  }
}

async function cappedLedgerEvidence(rows: Rows, key: string, reader: ReturnType<typeof cappedReader>): Promise<void> {
  let epoch = 0; const rounds = { spec: 0, plan: 0 };
  for (const [index, row] of rows.entries()) {
    if (row.key !== key || !["seed", "round", "seal", "reset", "critical", "override", "extension", "reclass", "listed", "repin", "micro"].includes(row.row)) throw new Error("capped-fold: invalid ledger key/record");
    if (row.row !== "reset" && row.row !== "listed" && row.epoch !== undefined && row.epoch !== epoch) throw new Error("capped-fold: invalid ledger epoch");
    if (row.row === "seed") {
      if (index !== 0) throw new Error("capped-fold: seed must be the first ledger record");
      rounds.spec = Number(row.spec); rounds.plan = Number(row.plan);
    }
    if (row.row === "reset") { epoch++; rounds.spec = rounds.plan = 0; if (row.epoch !== epoch) throw new Error("capped-fold: invalid reset epoch"); }
    if (row.row === "round") {
      const info = rows.checked.epochs[epoch];
      const rule: Rule = info.cap_source === "unknown" ? info.fits?.[0] ?? CANDIDATES[2] : info.rule === "size" ? { cap: info.cap!, legacy: false } : LEGACY_RULE;
      if ((row.epoch ?? 0) !== epoch || row.round !== rounds[row.critic as Kind] + 1 || !(row.mode === "full" ? row.round <= rule.cap : row.mode === "closure" && row.round > floorOf(rule))) throw new Error("capped-fold: invalid round epoch/order/mode");
      rounds[row.critic as Kind] = row.round;
    }
    if (citesDecision(row)) await reader.decision(String(row.decision));
  }
}

type CappedReader = ReturnType<typeof cappedReader>;
type Carried = CappedFoldProof["carried"][number];
type CappedPolicy = {
  declaration(text: string, expectedKey: string): void;
  reviewed(text: string, specSha: string, kind: Kind): void;
  headingOk(parenthetical: string): boolean;
  quotes(text: string): { sha: string; path: string }[];
  closureReads: boolean;
};
type CappedReturnInput = { key: string; kind: Kind; path: string; spec: string; plan: string; specSha: string; planSha: string; rows: Rows; reader: CappedReader };

export const v1Policy: CappedPolicy = {
  closureReads: false,
  declaration: (text, expectedKey) => cappedDeclaredKey(text, expectedKey, false),
  reviewed: (text, specSha, kind) => {
    const reviewed = reviewedSpecHashes(text);
    if (reviewed.length !== 1 || reviewed[0] !== specSha) throw new Error(`capped-fold: ${kind} must review the current spec exactly once`);
  },
  headingOk: parenthetical => /^(minor|medium)$/.test(parenthetical),
  quotes: text => {
    const quotes = [...text.matchAll(/^READ(?:-SHA256)? ([0-9a-f]{64}) (\S.*)$/gm)];
    if (text.split("\n").filter(l => /^READ(?:-SHA256)?(?:\s|$)/.test(l)).length !== quotes.length) throw new Error("capped-fold: malformed seal or READ quote");
    return quotes.map(quote => ({ sha: quote[1], path: quote[2] }));
  },
};

export const v2Policy = (keys: readonly string[]): CappedPolicy => ({
  declaration: text => optionalReturnAgreement(text, { keys }),
  reviewed: (text, specSha) => optionalReturnAgreement(text, { specSha }),
  headingOk: parenthetical => {
    const heading = parseFindings(`- **x** (${parenthetical})`, "spec", 1).findings[0];
    return !!heading && (heading.severity === "minor" || heading.severity === "medium")
      && heading.critical === undefined && heading.critical_refused === undefined && !heading.reopens && !heading.regression;
  },
  quotes: readQuotesOf,
  closureReads: true,
});

export async function cappedLedger(specs: string, key: string, reader: CappedReader): Promise<Rows> {
  const rows = await loadLedger(specs, key, reader);
  refuseUnknown(key, rows);
  if (rows.checked.invalid.length) throw new Error(`capped-fold: invalid ledger records: ${rows.checked.invalid.join(", ")}`);
  await cappedLedgerEvidence(rows, key, reader);
  const owed = owedOf(rows)[0];
  if (owed) throw new Error(`capped-fold: a restore check is owed: ${owed.row.id} (decision ${owed.row.decision}) in ${owed.kind} round ${owed.row.opens}`);
  if (criticalOpenOf(rows).length) throw new Error("capped-fold: open historical operator-critical findings");
  return rows;
}

function requireCarried(carried: readonly Carried[]): void {
  if (!carried.length) throw new Error("capped-fold: requires at least one carried finding");
}

export function closureCarries(rows: Rows, spec: string, older: { sha: string; bytes: Buffer }, current: { sha: string; bytes: Buffer }): boolean {
  const texts = [older.bytes.toString("utf8"), current.bytes.toString("utf8")];
  if (!Buffer.from(texts[0]).equals(older.bytes) || !Buffer.from(texts[1]).equals(current.bytes)) return false;
  const fronts = texts.map(text => FRONT_MATTER.exec(text)); const keys = texts.map(declaredTickets);
  if (!fronts[0] || !fronts[1] || texts[0].slice(fronts[0][0].length) !== texts[1].slice(fronts[1][0].length)) return false;
  if (!keys[0] || !keys[1] || [...keys[0]].sort().join(",") !== [...keys[1]].sort().join(",")) return false;
  const rounds = roundRows(rows, "spec");
  const seals = (r: LedgerRow, sha: string) => roundBefore(rows, "spec", Number(r.round) + 1).sealed.some(s => s.read_path === spec && s.read_sha === sha);
  const last = rounds.findLastIndex(r => seals(r, older.sha));
  const later = rounds.slice(last + 1);
  return last !== -1 && later.length > 0 && later.every(r => r.mode === "closure" && r.verdict === CLEAN.spec && seals(r, current.sha));
}

async function readCoverage(input: CappedReturnInput, policy: CappedPolicy, o: { quotes: { sha: string; path: string }[]; seals: { rel: string }[]; base: string; sum: string }) {
  const { kind, spec, rows, reader } = input; const quoted = new Map<string, string>(); const excused = new Set<string>();
  const first = firstRowOf(rows, rows.checked.epoch);
  const source = rows.checked.current.cap_source;
  const governing = source === "pinned" ? first : source === "repinned" ? rows.filter(r => r.row === "repin" && r.epoch === rows.checked.epoch).at(-1) : undefined;
  const pinning = !policy.closureReads && !!governing && first?.row === "round" && first.return_sha === o.sum;
  for (const quote of o.quotes) {
    const raw = resolve(o.base, quote.path);
    const unsealed = pinning && !o.seals.some(x => resolve(o.base, x.rel) === raw)
      && ((raw === governing!.estimate_path && quote.sha === governing!.estimate_sha) || (kind === "plan" && raw === spec && quote.sha === governing!.spec_sha));
    const artifact = unsealed ? raw : await reader.canonical(raw);
    if (quoted.has(artifact)) throw new Error("capped-fold: duplicate critic READ quotes");
    quoted.set(artifact, quote.sha);
    if (unsealed) excused.add(artifact);
  }
  return { quoted, excused };
}

export async function cappedReturnEvidence(input: CappedReturnInput, policy: CappedPolicy): Promise<{ pin: ReturnPin; carried: Carried[] }> {
  const { key, kind, spec, plan, specSha, planSha, rows, reader } = input; const specs = specsRootOf(spec)!;
  const path = await reader.canonical(input.path); const got = await reader.read(path, "return"); const text = got.bytes.toString("utf8");
  if (cappedPathKeys(path).some(pathKey => pathKey !== key)) throw new Error("capped-fold: return filename/folder key disagrees");
  policy.declaration(text, key);
  const row = latestRow(rows, kind); const sum = returnSha(text);
  const named = basename(path); const prefix = `${basename(spec)}.critic-${kind}-r`;
  const fileRound = named.startsWith(prefix) && named.endsWith(".md") && /^[1-9]\d*$/.test(named.slice(prefix.length, -3)) ? Number(named.slice(prefix.length, -3)) : 0;
  const fileRoundOf = (name: unknown) => Number(/-r([1-9]\d*)\.md$/.exec(basename(String(name)))?.[1] ?? 0);
  const before = row ? roundRows(rows, kind).find(r => Number(r.round) === Number(row.round) - 1) : undefined;
  const expectedRound = before && fileRoundOf(before.verdict_path) ? fileRoundOf(before.verdict_path) + 1 : row?.round;
  if (!row || row.verdict_path !== path || row.return_sha !== sum || row.verdict !== lastLine(text) || fileRound !== expectedRound
    || roundRows(rows, kind).filter(r => r.round === row.round).length !== 1) throw new Error(`capped-fold: not the actual latest real ${kind} round`);
  policy.reviewed(text, specSha, kind);
  const findings = cappedFindings(text, kind, row.round, row, policy.headingOk);
  const reRaised = findings.find(f => namedAnswersOf(text).some(a => a.open && a.to === f.id));
  if (reRaised) throw new Error(`capped-fold: ${reRaised.id} re-raises a finding its round had to answer (NAMED-OPEN), so it is never carried; it signs only with its ruling line`);
  if (findings.length && (row.round < capNow(rows) || !capRefusal(key, rows, kind, row.round + 1))) throw new Error("capped-fold: findings have not reached the refused round cap");
  const recorded = distinctFiles([sealedFileOf(row, false), ...sealsOfReturn(rows, String(row.return_sha)).map(r => sealedFileOf(r, false))]);
  const seals = sealsOf(text); const base = dirname(path);
  const artifactNames = new Set([...seals.map(seal => resolve(base, seal.rel)), spec, plan]);
  const quotes = policy.quotes(text).filter(quote => !policy.closureReads || artifactNames.has(resolve(base, quote.path)));
  if (text.split("\n").filter(l => /^CONTENT-SHA256(?:\s|$)/.test(l)).length !== seals.length) throw new Error("capped-fold: malformed seal or READ quote");
  const { quoted, excused } = await readCoverage(input, policy, { quotes, seals, base, sum });
  const declared = new Map<string, string>(); let specCarried = false;
  for (const seal of seals) {
    const raw = resolve(dirname(path), seal.rel); const artifact = await reader.canonical(raw);
    if (declared.has(artifact)) {
      if (declared.get(artifact) !== seal.sha) throw new Error("capped-fold: conflicting seals");
      continue;
    }
    declared.set(artifact, seal.sha);
    const read = await reader.read(raw, "artifact");
    const snapshotPath = join(ledgerDirOf(specs), ledgerEntryNames(key).folder, seal.sha);
    const carries = policy.closureReads && kind === "plan" && artifact === spec && seal.sha !== specSha && read.sha256 === specSha
      && closureCarries(rows, spec, { sha: seal.sha, bytes: (await reader.read(snapshotPath)).bytes }, { sha: specSha, bytes: read.bytes });
    if ((!carries && read.sha256 !== seal.sha) || !recorded.some(s => s.read_path === artifact && s.read_sha === seal.sha)) throw new Error(`capped-fold: seal provenance disagrees: ${artifact}`);
    if (carries) specCarried = true;
    if (quoted.get(artifact) !== seal.sha) throw new Error(`capped-fold: missing/conflicting critic READ quote: ${artifact}`);
    const snapshot = await reader.read(snapshotPath);
    if (snapshot.sha256 !== seal.sha) throw new Error("capped-fold: content-addressed snapshot changed");
  }
  const unsealed = [...quoted.keys()].filter(artifact => !declared.has(artifact));
  const unsealedOk = policy.closureReads ? unsealed.every(artifact => quoted.get(artifact) === (artifact === spec ? specSha : artifact === plan ? planSha : null)) : quoted.size === declared.size + excused.size;
  const specBound = declared.get(spec) === specSha || ((policy.closureReads ? kind === "plan" : excused.has(spec)) && quoted.get(spec) === specSha) || specCarried;
  if (recorded.length !== declared.size || !unsealedOk || recorded.some(s => declared.get(s.read_path) !== s.read_sha)
    || !specBound || (kind === "plan" && declared.get(plan) !== planSha)) throw new Error("capped-fold: missing/extra ledger seals or review coverage");
  return { pin: { kind, path, sha256: got.sha256, round: fileRound, return_sha: sum, residuals: findings.length },
    carried: findings.map(finding => ({ key, epoch: rows.checked.epoch, kind, round: fileRound, return_path: path, return_sha: sum,
      finding_id: finding.id, severity: finding.severity as "minor" | "medium", status: "open-carried" as const })) };
}

export async function cappedMemberState(specs: string, anchor: string, members: readonly string[], reader: CappedReader): Promise<MemberAbsencePin | null> {
  const others = members.filter(key => key !== anchor).sort();
  if (!others.length) return null;
  const directory = ledgerDirOf(specs);
  const listing = await reader.names(directory, { id: `members:${others.join(",")}`, keep: memberLedgerName(others) });
  const manifest = await readManifest(specs, reader);
  const { present } = memberLedgerState(listing, Object.keys(manifest.keys), others);
  if (present.length) throw new Error(`capped-fold: group member holds ledger state: ${present.join(", ")}`);
  return { role: "member-absence", directory, keys: others };
}

export async function cappedHistory(rows: Rows, current: readonly string[], reader: CappedReader): Promise<{ set: ReadonlySet<string>; pins: HistoryPin[] }> {
  const epoch = rows.checked.epoch;
  const taken = new Set([...current, ...KINDS.flatMap(kind => roundRows(rows, kind).map(row => String(row.verdict_path)))]);
  const recorded = new Map<string, Set<string>>();
  const record = (path: unknown, digest: unknown) => { if (typeof path === "string" && typeof digest === "string") recorded.set(path, (recorded.get(path) ?? new Set<string>()).add(digest)); };
  for (const row of rows) if (row.row === "round" && (Number(row.epoch) || 0) < epoch) { record(row.verdict_path, row.return_sha); for (const h of resavedOf(rows, row)) record(row.verdict_path, h); }
  if (epoch > 0) for (const kind of KINDS) for (const seeded of (seedOf(rows)?.latest?.[kind] ?? []) as SeededReturn[]) record(seeded.verdict_path, seeded.return_sha);
  const pins: HistoryPin[] = [];
  for (const [path, digests] of recorded) {
    if (taken.has(path) || await realpath(path).catch(() => null) !== path) continue;
    const peek = pinnedRead(path);
    if (!("bytes" in peek) || !digests.has(returnSha(peek.bytes.toString("utf8")))) continue;
    const got = await reader.read(path, "history");
    if (got.sha256 !== peek.sha256) throw new Error(`capped-fold: evidence changed or is unreadable: ${path}`);
    pins.push({ role: "history", path, sha256: got.sha256 });
  }
  return { set: new Set(pins.map(pin => pin.path)), pins };
}

export async function cappedFold(o: { key: string; spec: string; plan: string; specReturn: string; planReturn: string }): Promise<CappedFoldProof> {
  if (!KEY_FOLDER.test(o.key)) throw new Error("capped-fold: expected one ticket key");
  for (const path of [o.spec, o.plan, o.specReturn, o.planReturn]) if (!isAbsolute(path)) throw new Error("capped-fold: paths must be absolute");
  const spec = await realpath(o.spec); const specs = specsRootOf(spec);
  if (!specs || !cappedPathKeys(spec).length || cappedPathKeys(spec).some(key => key !== o.key)) throw new Error("capped-fold: spec filename/folder key disagrees");
  const reader = cappedReader(specs, o.key);
  const specRead = await reader.read(o.spec); const plan = await reader.canonical(o.plan); const planRead = await reader.read(o.plan);
  if (spec === plan || cappedPathKeys(plan).some(key => key !== o.key)) throw new Error("capped-fold: expected a distinct plan for this key");
  cappedDeclaredKey(specRead.bytes.toString("utf8"), o.key, true); cappedDeclaredKey(planRead.bytes.toString("utf8"), o.key, true);
  const rows = await cappedLedger(specs, o.key, reader);
  const returns: ReturnPin[] = []; const carried: Carried[] = [];
  for (const kind of KINDS) {
    const evidence = await cappedReturnEvidence({ key: o.key, kind, path: kind === "spec" ? o.specReturn : o.planReturn, spec, plan, specSha: specRead.sha256, planSha: planRead.sha256, rows, reader }, v1Policy);
    returns.push(evidence.pin); carried.push(...evidence.carried);
  }
  requireCarried(carried);
  const tuple = returns as [ReturnPin, ReturnPin]; await cappedLatest(spec, plan, reader, tuple);
  const proof = validateCappedFoldProofShape({ schema: 1, reader_version: PINNED_READ_VERSION, mode: "capped-carry", key: o.key, epoch: rows.checked.epoch,
    spec: { path: spec, sha256: specRead.sha256 }, plan: { path: plan, sha256: planRead.sha256 }, returns: tuple, pins: reader.pins(), carried });
  await reader.recheck();
  return proof;
}

export async function cappedFoldLedger(o: { keys: string[]; spec: string; plan: string; specReturn: string; planReturn: string }): Promise<CappedLedgerProof> {
  const keys = [...o.keys].sort();
  if (!keys.length || keys.some((key, i) => !KEY_FOLDER.test(key) || key === keys[i - 1])) throw new Error("capped-fold: expected one or more distinct ticket keys");
  for (const path of [o.spec, o.plan, o.specReturn, o.planReturn]) if (!isAbsolute(path)) throw new Error("capped-fold: paths must be absolute");
  const spec = await realpath(o.spec); const specs = specsRootOf(spec); const anchor = keyOf(spec);
  if (!specs || !anchor || cappedPathKeys(spec).some(key => key !== anchor)) throw new Error("capped-fold: spec filename/folder key disagrees");
  if (!keys.includes(anchor)) throw new Error(`capped-fold: the anchor ${anchor} is not one of the keys`);
  const reader = cappedReader(specs, anchor);
  const specRead = await reader.read(o.spec); const plan = await reader.canonical(o.plan); const planRead = await reader.read(o.plan);
  if (spec === plan || !cappedPathKeys(plan).includes(anchor) || cappedPathKeys(plan).some(key => key !== anchor)) throw new Error("capped-fold: expected a distinct plan for this key");
  const specText = specRead.bytes.toString("utf8"); const planText = planRead.bytes.toString("utf8"); const declared = declaredTickets(specText);
  if (!declared || declared.length !== keys.length || !keys.every(key => declared.includes(key))) throw new Error(`capped-fold: tickets must declare only ${keys.join(", ")}`);
  cappedHeadDeclared(specText, keys, true); cappedHeadDeclared(planText, keys, true);
  const rows = await cappedLedger(specs, anchor, reader);
  const policy = v2Policy(keys); const returns: ReturnPin[] = []; const carried: Carried[] = [];
  for (const kind of KINDS) {
    const evidence = await cappedReturnEvidence({ key: anchor, kind, path: kind === "spec" ? o.specReturn : o.planReturn, spec, plan, specSha: specRead.sha256, planSha: planRead.sha256, rows, reader }, policy);
    returns.push(evidence.pin); carried.push(...evidence.carried);
  }
  requireCarried(carried);
  const members = await cappedMemberState(specs, anchor, keys, reader);
  const history = await cappedHistory(rows, returns.map(pin => pin.path), reader);
  const tuple = returns as [ReturnPin, ReturnPin]; await cappedLatest(spec, plan, reader, tuple, history.set);
  const proof = validateCappedLedgerProofShape({ schema: 2, reader_version: LEDGER_READ_VERSION, mode: "capped-carry-ledger", anchor, keys, epoch: rows.checked.epoch,
    spec: { path: spec, sha256: specRead.sha256 }, plan: { path: plan, sha256: planRead.sha256 }, returns: tuple, pins: [...reader.pins(), ...(members ? [members] : [])], carried });
  await reader.recheck();
  return proof;
}
async function verifyReturn(abs: string, text: string, opts: { spec?: string; sign?: boolean }): Promise<LedgerVerdict> {
  const spec = opts.spec === undefined ? undefined : await realpath(opts.spec).catch(() => resolve(opts.spec!));
  const specKey = spec ? keyOf(spec) : null;
  if (spec && !specKey) throw new Error(`${spec}: has no ticket key; name the spec <KEY>-<slug>.md or put it in specs/<KEY>/`);
  const stem = /^(.+?)\.critic/.exec(basename(abs))?.[1];
  const key = (stem ? keyOf(join(dirname(abs), stem)) : null) ?? specKey;
  if (!key) throw new Error(`${abs}: names no ticket key; pass --spec <the spec it belongs to>`);
  if (specKey && specKey !== key) throw new Error(`${abs} is named for ${key} but ${spec} belongs to ${specKey}`);
  const specs = specsRootOf(spec ?? abs);
  if (!specs) throw new Error(`${abs}: sits under no specs folder, so it has no round ledger`);
  const rows = await loadLedger(specs, key);
  const sum = returnSha(text);
  const row = rows.filter(r => r.row === "round" && r.return_sha === sum).at(-1) ?? rows.filter(r => r.row === "round" && r.verdict_path === abs && resavedOf(rows, r).includes(sum)).at(-1);
  const rsum = row ? String(row.return_sha) : sum;
  let kind: Kind; let round: number; let mode: string; let sealed: { read_path: string; read_sha: string }[];
  if (row) {
    kind = row.critic; round = Number(row.round); mode = String(row.mode); sealed = [{ read_path: row.read_path, read_sha: row.read_sha }];
  } else {
    const k = KINDS.find(x => seededReturns(rows, x).some(s => s.return_sha === sum));
    if (!k) throw new Error(`${abs}: its return is not in ${key}'s ledger`);
    kind = k; round = Number(seedOf(rows)?.[k]) || 0; mode = "seed"; sealed = [...seededReturns(rows, k).find(s => s.return_sha === sum)!.seals];
  }
  const top = latestRow(rows, kind);
  if ((top && top.return_sha !== rsum) || (row && !top)) throw new Error(`${abs} is not ${key}'s latest ${kind} round (round ${top?.round ?? 0} is ${top?.verdict_path ?? "not sealed yet"})`);
  for (const r of sealsOfReturn(rows, rsum)) sealed.push({ read_path: r.read_path, read_sha: r.read_sha });
  for (const s of sealsOf(text)) {
    const p = await realpath(resolve(dirname(abs), s.rel)).catch(() => resolve(dirname(abs), s.rel));
    if (!sealed.some(x => x.read_path === p && x.read_sha === s.sha)) throw new Error(`${abs}: the CONTENT-SHA256 line for ${p} is not in ${key}'s ledger`);
  }
  if (opts.sign) refuseUnknown(key, rows);
  const open = criticalOpenOf(rows);
  if (opts.sign && open.length) throw new Error(`${key} has open operator-critical findings: ${open.map(o => `${o.id} (${o.class})`).join(", ")}; the operator rules on them first (round-critical)`);
  const owed = owedOf(rows)[0];
  if (opts.sign && owed) throw new Error(`${key} has a restore check owed: ${owed.row.id} (decision ${owed.row.decision}) in ${owed.kind} round ${owed.row.opens}`);
  return { key, kind, round, mode };
}

const appendRow = (specs: string, key: string, row: Record<string, unknown>) => appendFile(join(ledgerDirOf(specs), ledgerEntryNames(key).file), `${JSON.stringify({ v: 1, ts: Date.now(), key, ...row })}\n`);
const needConsole = (verb: string) => { if (process.env.HIMMEL_CONSOLE !== "1") throw new Error(`${verb}: needs HIMMEL_CONSOLE=1, the chief's marker; a worker never writes a record`); };

export async function roundOverride(specs: string, key: string, o: { findings: string[]; why: string; chief: string; decision: string; quote: string }): Promise<void> {
  needConsole("round-override");
  await withWriteLock(specs, key, async () => {
    const rows = await loadLedger(specs, key);
    refuseBlocked(rows);
    if (rows.some(r => r.row === "override")) throw new Error(`round-override: ${key} already used its one override`);
    if (!o.findings.length || !o.why.trim() || !o.chief.trim()) throw new Error("round-override: --findings, --why and --chief are all required");
    const open = openBlocking(rows);
    const writer = writerRound(rows);
    const named = o.findings.flatMap(id => {
      const found = open.filter(x => x.id === id);
      if (!found.length) {
        const critical = criticalOpenOf(rows);
        const hint = critical.length ? `; ${key} has open operator-critical findings: ${critical.map(c => `${c.id} (${c.class})`).join(", ")}; the operator rules on them first (round-critical)`
          : !open.length ? "; for eligible capped nonblocking findings, use normal signing with --spec <canonical spec>, --plan <distinct canonical plan> and both actual latest paired --verdict returns; verified carry is automatic only if accepted; keep frozen bytes unchanged, with no reset or fabricated CLEAN; otherwise stop for the owner" : "";
        throw new Error(`round-override: ${id} is not an open blocking finding of ${key}'s latest round${hint}`);
      }
      return found.map(f => ({ id, severity: f.severity, critic: f.kind, return_sha: f.return_sha, round: f.round }));
    });
    if (writer < capNow(rows) + 1) throw new Error(`round-override: ${key} is at writer round ${writer}; rounds 1 to ${capNow(rows)} are free and round ${capNow(rows) + 1} opens on its own`);
    const lagging = o.findings.find(id => !named.some(f => f.id === id && f.round === writer));
    if (lagging !== undefined) {
      const kinds = named.filter(f => f.id === lagging).map(f => f.critic); const next = kindRound(rows, kinds[0]) + 1;
      const how = roundNeedsRecord(replayStateOf(rows), kinds[0], next) ? `open ${kinds[0]} round ${next} with round-critical --closure --round ${kinds[0]}:${next}${extensionOffer(rows, kinds[0], next)}` : `${kinds[0]} round ${next} needs no record, so seal it as it is`;
      throw new Error(`round-override: ${lagging} is open only in ${kinds.join(" and ")}, which lags the writer round; ${how}, or name a finding of a kind at the writer round`);
    }
    const entries = named.filter(f => f.round === writer).map(({ round: _, ...f }) => f);
    const q = await quoteRule(specs, key, o.decision, o.quote, rows.some(r => spendsDecision(r) && String(r.decision) === o.decision), latestRoundTs(rows));
    if ("error" in q) throw new Error(`round-override: ${q.error}`);
    if (approvalSpentByExtension(rows, o.decision, q)) throw new Error(`round-override: decision ${o.decision} was already used by a round-extension`);
    if (rows.some(r => r.row === "reset" && (r.decision_path === q.path || r.decision_sha === q.sha))) throw new Error(`round-override: decision ${o.decision} repeats an approval file a reset already used for ${key}`);
    const reused = spentByRepin(rows, o.decision, q);
    if (reused) throw new Error(`round-override: ${reused}`);
    const base = { row: "override", epoch: rows.checked.epoch, round_opened: writer + 1, findings: entries, why: o.why, chief: o.chief, decision: o.decision, quote: o.quote, decision_path: q.path, decision_sha: q.sha };
    const grant = rows.checked.openers.find(x => x.row.row === "micro" && x.round === writer + 1);
    if (!grant) {
      if (rows.checked.openers.some(x => x.row.row === "micro" && x.round === writer)) throw new Error(`round-override: ${key} micro-closure round ${writer} is already sealed`);
      await appendRow(specs, key, base);
      return;
    }
    const scope = await readClosureScope(specs, key);
    if (!scope?.micro || scope.micro.grant_mac !== grant.row.mac) throw new Error(`round-override: ${key} run closure-pack --writer for the micro round before superseding it`);
    if (findingsKey(entries) !== findingsKey([grant.row.finding])) throw new Error(`round-override: a superseding override names exactly the micro's finding ${qualified(grant.row.finding)}`);
    if (decisionUsed(rows, o.decision, q)) throw new Error(`round-override: decision ${o.decision} was already used for ${key}`);
    const row = { v: 1, ts: Date.now(), key, ...base, supersedes_micro: true };
    const probe = await checkRecords(specs, key, [...rows, row]);
    if (probe.override !== row) throw new Error(`round-override: the record would not validate on read (${probe.invalid.at(-1) ?? "unknown"}); nothing was written`);
    await appendFile(join(ledgerDirOf(specs), ledgerEntryNames(key).file), `${JSON.stringify(row)}\n`);
  });
}

export async function roundCritical(specs: string, key: string, o: { finding: string; decision: string; quote: string; noRound: boolean; restores?: boolean; round?: string; closure?: boolean }): Promise<void> {
  needConsole("round-critical");
  const at = o.round === undefined ? undefined : /^(spec|plan):([1-9]\d*)$/.exec(o.round);
  if (o.closure) {
    if (o.noRound || o.restores) throw new Error("round-critical: --closure takes no --no-round or --restores");
    if (at === null) throw new Error(`round-critical: --round is <spec|plan>:<round>, not '${o.round}'`);
    const named = o.finding.split(",").map(s => s.trim()).filter(Boolean);
    const bare = named.find(id => !/^(spec|plan):[A-Za-z][\w.-]*$/.test(id));
    if (bare !== undefined) throw new Error(`round-critical: --closure --finding takes kind-qualified ids, spec:<id> or plan:<id>, not '${bare}'`);
    const twice = named.find((id, i) => named.indexOf(id) !== i);
    if (twice !== undefined) throw new Error(`round-critical: ${twice} is named twice`);
    const target = at ? { kind: at[1] as Kind, round: Number(at[2]) } : undefined;
    return withWriteLock(specs, key, async () => { const rows = await loadLedger(specs, key); refuseBlocked(rows); return closureRecord(specs, key, rows, o.decision, o.quote, named, target); });
  }
  const ids = o.finding.split(",").map(s => s.trim()).filter(Boolean);
  if (!ids.length) throw new Error("round-critical: --finding is required");
  const dup = ids.find((id, i) => ids.indexOf(id) !== i);
  if (dup !== undefined) throw new Error(`round-critical: ${dup} is named twice`);
  if (o.restores && ids.length !== 1) throw new Error("round-critical: --restores closes one finding; name it alone in --finding");
  if (o.restores && o.noRound) throw new Error("round-critical: --restores needs a critic round to check it; drop --no-round");
  if (at === null) throw new Error(`round-critical: --round is <spec|plan>:<round>, not '${o.round}'`);
  const round = at ? { kind: at[1] as Kind, round: Number(at[2]) } : undefined;
  await withWriteLock(specs, key, async () => {
    const rows = await loadLedger(specs, key);
    refuseBlocked(rows);
    if (o.restores) return restoreRecord(specs, key, rows, ids[0], o.decision, o.quote, round);
    const opens = o.noRound ? 0 : writerRound(rows) + 1;
    const out: Record<string, unknown>[] = [];
    for (const [i, id] of ids.entries()) {
      const hit = findingOf(rows, id, { round });
      if (!hit) throw new Error(`round-critical: ${id} is not a finding of ${key}'s rounds`);
      if (!hit.f.critical) throw new Error(hit.f.critical_refused !== undefined ? `round-critical: '${hit.f.critical_refused}' is not an operator-critical class (${OPERATOR_CRITICAL_CLASSES.join(", ")})` : `round-critical: ${id} carries no operator-critical class; to open a round on a ruling that orders it fixed, use --closure --finding`);
      const used = rows.some(r => spendsDecision(r) && r.row === "critical" && String(r.decision) === o.decision && (r.closure === true || String(r.id) === id || (opens !== 0 && i === 0 && Number(r.opens) === opens)));
      const q = await quoteRule(specs, key, o.decision, o.quote, used, latestRoundTs(rows));
      if ("error" in q) throw new Error(`round-critical: ${q.error}`);
      if (approvalSpentByExtension(rows, o.decision, q)) throw new Error(`round-critical: decision ${o.decision} was already used by a round-extension`);
      const reused = spentByRepin(rows, o.decision, q);
      if (reused) throw new Error(`round-critical: ${reused}`);
      if (["operator", "held"].includes(closureOf(rows, id, hit.return_sha))) throw new Error(`round-critical: ${id} was already ruled on`);
      out.push({ row: "critical", epoch: rows.checked.epoch, opens: i === 0 ? opens : 0, id, class: hit.f.critical, decision: o.decision, quote: o.quote, decision_path: q.path, decision_sha: q.sha, return_sha: hit.return_sha });
    }
    const probe = await checkRecords(specs, key, [...rows, ...out as LedgerRow[]]);
    if (probe.criticals.length !== rows.checked.criticals.length + out.length) throw new Error(`round-critical: the ruling would not validate on read (${probe.invalid.at(-1) ?? "unknown"}); nothing was written`);
    for (const row of out) await appendRow(specs, key, row);
  });
}

async function closureRecord(specs: string, key: string, rows: Rows, d: string, quote: string, named: string[], at?: { kind: Kind; round: number }): Promise<void> {
  const targets = closureTargets(replayStateOf(rows), { spec: kindRound(rows, "spec"), plan: kindRound(rows, "plan") });
  if (at && !targets.some(t => t.kind === at.kind && t.round === at.round)) throw new Error(`round-critical: ${key} ${at.kind} round ${at.round} is not a closure target`);
  if (!targets.length) throw new Error(`round-critical: ${key} writer round ${writerRound(rows) + 1} needs no record; --closure is for a refused round only`);
  const aimed = at ? [at] : targets;
  const opens = aimed[0].round;
  if (aimed.some(t => t.round !== opens)) throw new Error(`round-critical: ${key} has closure targets at different rounds (${aimed.map(t => `${t.kind} round ${t.round}`).join(", ")}); add ${aimed.map(t => `--round ${t.kind}:${t.round}`).join(" or ")}`);
  const critics = aimed.map(t => t.kind);
  const required = allFindingsOf(latestOf(rows), critics); const list = required.map(qualified);
  const unknown = named.find(n => !list.includes(n));
  if (unknown !== undefined) throw new Error(`round-critical: ${unknown} is not a finding of ${key}'s latest ${critics.join(" or ")} return; name every finding: ${list.join(",") || "(none)"}`);
  const missing = list.filter(n => !named.includes(n));
  if (missing.length) throw new Error(`round-critical: ${key} ${critics.map(k => `${k} round ${opens}`).join(" and ")} answers every finding of the latest returns; name every finding: ${list.join(",")}; also open: ${missing.join(",")}`);
  const early = spentByRepin(rows, d);
  if (early) throw new Error(`round-critical: ${early}`);
  const q = await quoteRule(specs, key, d, quote, rows.some(r => spendsDecision(r) && String(r.decision) === d), latestRoundTs(rows));
  if ("error" in q) throw new Error(`round-critical: ${q.error}`);
  const reused = spentByRepin(rows, d, q);
  if (reused) throw new Error(`round-critical: ${reused}`);
  if (rows.some(r => spendsDecision(r) && (r.decision_path === q.path || r.decision_sha === q.sha))) throw new Error(`round-critical: decision ${d} repeats an approval file already used for ${key}`);
  const row = { v: 1, ts: Date.now(), key, row: "critical", closure: true, epoch: rows.checked.epoch, opens, critics, decision: d, quote, decision_path: q.path, decision_sha: q.sha,
    ...(required.length ? { findings: required.map(f => ({ critic: f.critic, id: f.id, return_sha: f.return_sha })) } : {}) };
  const probe = await checkRecords(specs, key, [...rows, row]);
  if (probe.criticals.length !== rows.checked.criticals.length + 1) throw new Error(`round-critical: the closure record would not validate on read (${probe.invalid.at(-1) ?? "unknown"}); nothing was written`);
  await appendFile(join(ledgerDirOf(specs), ledgerEntryNames(key).file), `${JSON.stringify(row)}\n`);
}

async function restoreRecord(specs: string, key: string, rows: Rows, id: string, d: string, quote: string, round?: { kind: Kind; round: number }): Promise<void> {
  const hit = findingOf(rows, id, { restores: true, round });
  if (!hit) throw new Error(`round-critical: ${id} is not a finding of ${key}'s rounds`);
  if (hit.f.critical !== "reverses-ruling") throw new Error(`round-critical: --restores closes only a reverses-ruling finding; ${id} is ${hit.f.critical ?? "not operator-critical"}`);
  if (!(hit.f.rulings ?? []).includes(d)) throw new Error(`round-critical: ${id} does not say it reverses decision ${d}; the operator rules on it`);
  const q = await quoteRule(specs, key, d, quote, false, 0, undefined, "restore");
  if ("error" in q) throw new Error(`round-critical: ${q.error}`);
  const reused = spentByRepin(rows, d, q);
  if (reused) throw new Error(`round-critical: ${reused}`);
  const state = closureOf(rows, id, hit.return_sha);
  if (state === "operator") throw new Error(`round-critical: ${id} was already ruled on`);
  if (state !== "open") throw new Error(`round-critical: ${id} already had a restore`);
  const opens = kindRound(rows, hit.kind) + 1;
  if (roundNeedsRecord(replayStateOf(rows), hit.kind, opens)) throw new Error(`round-critical: ${hit.kind} round ${opens} needs a record to open and a restore opens none; the operator rules on ${id}`);
  const row = { v: 1, ts: Date.now(), key, row: "critical", restore: true, critic: hit.kind, epoch: rows.checked.epoch, opens, id, class: hit.f.critical, decision: d, quote, decision_path: q.path, decision_sha: q.sha, return_sha: hit.return_sha };
  const probe = await checkRecords(specs, key, [...rows, row]);
  if (probe.restores.length !== rows.checked.restores.length + 1) throw new Error(`round-critical: the restore would not validate on read (${probe.invalid.at(-1) ?? "unknown"}); nothing was written`);
  await appendFile(join(ledgerDirOf(specs), ledgerEntryNames(key).file), `${JSON.stringify(row)}\n`);
}

export async function roundReset(specs: string, key: string, o: { decision: string; quote: string }): Promise<void> {
  needConsole("round-reset");
  await withWriteLock(specs, key, async () => {
    const rows = await loadLedger(specs, key);
    refuseBlocked(rows);
    if ((await readClosureScope(specs, key))?.micro) throw new Error(`${key} has a live micro-closure scope; --restore it before its first seal, or seal every quoted file and run --after-check`);
    if (rows.some(r => r.row === "reset")) throw new Error(`round-reset: ${key} already used its one reset`);
    const open = criticalOpenOf(rows);
    if (open.length) throw new Error(`round-reset: ${key} has open operator-critical findings: ${open.map(o => `${o.id} (${o.class})`).join(", ")}; the operator rules on them first (round-critical)`);
    const owed = owedOf(rows)[0];
    if (owed) throw new Error(`round-reset: ${key} has a restore check owed: ${owed.row.id} (decision ${owed.row.decision}) in ${owed.kind} round ${owed.row.opens}; that round answers it first`);
    const early = spentByRepin(rows, o.decision);
    if (early) throw new Error(`round-reset: ${early}`);
    const q = await quoteRule(specs, key, o.decision, o.quote, false, latestRoundTs(rows));
    if ("error" in q) throw new Error(`round-reset: ${q.error}`);
    const reused = spentByRepin(rows, o.decision, q);
    if (reused) throw new Error(`round-reset: ${reused}`);
    if (approvalSpentByExtension(rows, o.decision, q)) throw new Error(`round-reset: decision ${o.decision} was already used by a round-extension`);
    const row = { v: 1, ts: Date.now(), key, row: "reset", epoch: rows.checked.epoch + 1, decision: o.decision, quote: o.quote, decision_path: q.path, decision_sha: q.sha };
    const probe = await checkRecords(specs, key, [...rows, row]);
    if (probe.epoch !== rows.checked.epoch + 1) throw new Error(`round-reset: the reset would not validate on read (decision ${o.decision} was already spent by an earlier record); nothing was written`);
    for (const rule of rows.checked.current.fits ?? []) {
      const run = await replayRecords(specs, key, [...rows, row], undefined, () => rule, rows.checked.act.key);
      if (run.epoch !== rows.checked.epoch + 1) throw new Error(`round-reset: the reset is not admitted under cap ${rule.cap}${rule.legacy ? " (legacy)" : ""}, which also fits this history; repin first`);
    }
    await appendFile(join(ledgerDirOf(specs), ledgerEntryNames(key).file), `${JSON.stringify(row)}\n`);
  });
}

export async function roundReclass(specs: string, key: string, o: { round: string; why: string; chief: string }): Promise<string> {
  needConsole("round-reclass");
  return withWriteLock(specs, key, async () => {
    try { refuseBlocked(await loadLedger(specs, key)); return await reclassRecord(specs, key, o); }
    catch (e) { const m = e instanceof Error ? e.message : String(e); throw new Error(m.startsWith("round-reclass: ") ? m : `round-reclass: ${m}`); }
  });
}

async function reclassRecord(specs: string, key: string, o: { round: string; why: string; chief: string }): Promise<string> {
  const at = /^(spec|plan):([1-9]\d*)$/.exec(o.round);
  if (!at) throw new Error(`round-reclass: --round is <spec|plan>:<round>, not '${o.round}'`);
  if (!o.why.trim() || !o.chief.trim()) throw new Error("round-reclass: --round, --why and --chief are all required");
  const critic = at[1] as Kind; const n = Number(at[2]); const name = `round-reclass: ${key} ${critic} round ${n}`;
  const raw = await readLedger(specs, key) ?? []; const rows = await loadLedger(specs, key);
  const top = latestRow(rows, critic); const xIndex = top ? rows.indexOf(top) : -1; const x = raw[xIndex];
  if (!x || Number(x.round) !== n || x.mode !== "closure") throw new Error(`${name} is not the latest closure round of ${critic}`);
  if (raw.some(r => r.row === "reclass" && r.return_sha === x.return_sha)) throw new Error(`${name} was already re-classed`);
  const after = raw.slice(xIndex + 1).find(y => reclassBarrier(y, critic));
  if (after) throw new Error(`${name} is followed by ${/^[aeiou]/.test(after.row) ? "an" : "a"} ${after.row} record; re-class only a round no record has used`);
  const prev = roundBefore(rows, critic, n).sealed;
  if (x.baseline === "inferred" || !prev.length) throw new Error(`${name} has an inferred baseline or a round ${n - 1} that sealed no file; nothing to re-class`);
  const text = await readFile(String(x.verdict_path), "utf8");
  if (!returnMatches(rows, x, text)) throw new Error(`${name}'s return changed since it was sealed`);
  const own = distinctFiles([sealedFileOf(x, false), ...sealsOfReturn(rows, x.return_sha).map(y => sealedFileOf(y, false))]);
  for (const list of [prev, own]) {
    const twice = list.find((s, i) => list.findIndex(y => y.read_path === s.read_path) !== i);
    if (twice) throw new Error(`${name} sealed ${twice.read_path} at more than one sha`);
  }
  const prevSnaps = await snapshotsOf(specs, key, prev); const ownSnaps = await snapshotsOf(specs, key, own);
  const sides: ClosureSide[] = [];
  for (const [path, snap] of prevSnaps) { const now = ownSnaps.get(path); if (now) sides.push(...closureSides(await diffOf(snap, now, basename(path)))); }
  const openIds = new Set(openBlocking(await replayLedger(specs, key, raw.slice(0, xIndex))).map(b => b.id));
  const was = x.findings as Finding[];
  const next = sortClosure(text, parseFindings(text, critic, n).findings, openIds, sides, false);
  const moved = next.filter((f, k) => f.class !== was[k]?.class);
  if (!moved.length) throw new Error(`${name} has nothing to re-class`);
  const bad = next.find((f, k) => !was[k] || !reclassMoveOk(was[k], f));
  if (bad) throw new Error(`${name} would move ${bad.id} to ${bad.class}, which the fold refuses; nothing was written`);
  const row = { v: 1, ts: Date.now(), key, row: "reclass", epoch: rows.checked.epoch, critic, round: n, return_sha: x.return_sha, findings: next, why: o.why, chief: o.chief };
  if (foldReclass([...raw, row]).invalid.length !== foldReclass(raw).invalid.length) throw new Error("round-reclass: the record would not validate on read; nothing was written");
  await appendFile(join(ledgerDirOf(specs), ledgerEntryNames(key).file), `${JSON.stringify(row)}\n`);
  return moved.map(f => `round-reclass: ${key} ${critic} round ${n}: ${f.id} out-of-closure to ${f.class}`).join("\n");
}

export async function roundExtension(specs: string, key: string, o: { findings: string[]; decision: string; quote: string; why: string; chief: string }): Promise<string> {
  needConsole("round-extension");
  return withWriteLock(specs, key, async () => {
    const rows = await loadLedger(specs, key);
    refuseBlocked(rows);
    if (!o.findings.length || !o.why.trim() || !o.chief.trim()) throw new Error("round-extension: --findings, --why and --chief are all required");
    const writer = writerRound(rows);
    const refused = writer === capNow(rows) ? KINDS.find(k => kindRound(rows, k) === writer && capRefusal(key, rows, k, writer + 1)) : undefined;
    if (refused) throw new Error(`round-extension: ${key} writer round ${writer + 1} opens only on a closure record: ${closureRoute(key, rows, refused, writer + 1)}`);
    if (writer < capNow(rows) + 1) throw new Error(`round-extension: ${key} is at writer round ${writer}; rounds 1 to ${capNow(rows) + 1} need no extension`);
    const latest = { spec: latestReturns(rows, "spec"), plan: latestReturns(rows, "plan") }; const open = openFindingsOf(latest);
    if (!open.length) throw new Error(`round-extension: ${key} has no open blocking finding in its latest returns; there is nothing to close`);
    const unknown = o.findings.find(id => !open.some(f => f.id === id));
    if (unknown !== undefined) throw new Error(`round-extension: ${unknown} is not an open blocking finding of ${key}'s latest round`);
    const missing = [...new Set(open.map(f => f.id))].filter(id => !o.findings.includes(id));
    if (missing.length) throw new Error(`round-extension: name every open blocking finding of ${key}; also open: ${missing.join(", ")}`);
    const aim = extensionAim({ spec: kindRound(rows, "spec"), plan: kindRound(rows, "plan") }, latest)!;
    if ("split" in aim) throw new Error(`round-extension: ${key}'s open blocking findings sit in kinds at different next rounds (${aim.split}); a grant opens one round, so nothing was written`);
    const round = aim.round; const where = aim.lags ? `${aim.kinds.join("/")} round ${round}` : `writer round ${round}`;
    if (aim.lags && round <= capNow(rows) + 1) throw new Error(`round-extension: ${key} ${where} needs no extension; a grant is for a refused round only`);
    const c = rows.checked;
    if (c.openers.some(o => o.round === round && o.kinds.some(k => aim.kinds.includes(k)))) throw new Error(`round-extension: ${key} ${where} is already open; a grant is for a refused round only`);
    const q = await quoteRule(specs, key, o.decision, o.quote, rows.some(r => spendsDecision(r) && String(r.decision) === o.decision), latestRoundTs(rows));
    if ("error" in q) throw new Error(`round-extension: ${q.error}`);
    const reused = spentByRepin(rows, o.decision, q);
    if (reused) throw new Error(`round-extension: ${reused}`);
    if (rows.some(r => spendsDecision(r) && (r.decision_path === q.path || r.decision_sha === q.sha))) throw new Error(`round-extension: decision ${o.decision} repeats an approval file already used for ${key}`);
    const row = { v: 1, ts: Date.now(), key, row: "extension", epoch: c.epoch, round_opened: round, findings: open, returns: returnsOf(latest), why: o.why, chief: o.chief, decision: o.decision, quote: o.quote, decision_path: q.path, decision_sha: q.sha };
    const probe = await checkRecords(specs, key, [...rows, row]);
    if (probe.extensions.length !== c.extensions.length + 1) throw new Error(`round-extension: the record would not validate on read (${probe.invalid.at(-1) ?? "unknown"}); nothing was written`);
    await appendFile(join(ledgerDirOf(specs), ledgerEntryNames(key).file), `${JSON.stringify(row)}\n`);
    return `round-extension: ${key} epoch ${c.epoch}: ${where} opens as a closure check of ${[...new Set(open.map(f => f.id))].join(", ")} (decision ${o.decision})`;
  });
}

export async function roundMicro(specs: string, key: string, o: { finding: string; why: string; chief: string }): Promise<string> {
  needConsole("round-micro");
  if (!o.why.trim() || !o.chief.trim()) throw new Error("round-micro: --why and --chief are both required");
  const at = /^(spec|plan):([A-Za-z][\w.-]*)$/.exec(o.finding);
  if (!at) throw new Error(`round-micro: --finding is <spec|plan>:<id>, not '${o.finding}'`);
  return withWriteLock(specs, key, async () => {
    const rows = await loadLedger(specs, key);
    refuseBlocked(rows);
    if (await readClosureScope(specs, key)) throw new Error(`round-micro: ${key} has a live closure scope; finish or restore it first`);
    refuseUnknown(key, rows);
    const found = allFindingsOf(latestOf(rows), [at[1] as Kind]).find(f => f.id === at[2]);
    if (!found) throw new Error(`round-micro: ${o.finding} is not a finding of ${key}'s latest ${at[1]} return`);
    const finding = { critic: found.critic, id: found.id, severity: found.severity, return_sha: found.return_sha };
    const why = microEligible(rows, finding);
    if (why) throw new Error(`round-micro: ${key} is not eligible: ${why}`);
    const body = { v: 2, ts: Date.now(), key, row: "micro", epoch: rows.checked.epoch, round_opened: writerRound(rows) + 1, finding, why: o.why, chief: o.chief, station: hostname() };
    const row = { ...body, mac: macOf(rows.checked.act.key!, body) };
    const probe = await checkRecords(specs, key, [...rows, row]);
    if (!probe.openers.some(x => x.row === row)) throw new Error(`round-micro: the record would not validate on read (${probe.invalid.at(-1) ?? "unknown"}); nothing was written`);
    await appendFile(join(ledgerDirOf(specs), ledgerEntryNames(key).file), `${JSON.stringify(row)}\n`);
    return `round-micro: ${key} epoch ${row.epoch}: round ${row.round_opened} opens as a micro-closure of ${qualified(finding)}`;
  });
}

async function repinQuotes(specs: string, key: string, first: LedgerRow): Promise<Record<string, unknown>> {
  const none = { first_return_sha: String(first.return_sha), spec_sha: null, estimate_path: null, estimate_sha: null };
  const verdict = String(first.verdict_path);
  const text = await readFile(verdict, "utf8").catch(() => { throw new Error(`round-repin: cannot read ${verdict}, the epoch's first return`); });
  if (returnSha(text) !== first.return_sha) throw new Error(`round-repin: ${verdict} differs from the return the first row recorded`);
  const at = async (p: string) => { const abs = resolve(dirname(verdict), p); return realpath(abs).catch(() => abs); };
  const quotes = await Promise.all(readQuotesOf(text).map(async q => ({ sha: q.sha, path: await at(q.path) })));
  const sealed = await sealSpecs(verdict, String(first.read_path));
  const governing = sealed.named && sealed.namedExists ? await realpath(sealed.named) : sealed.read;
  const specQuotes = [...new Set(quotes.filter(q => q.path === governing).map(q => q.sha))];
  if (!specQuotes.length) return none;
  if (specQuotes.length > 1) throw new Error(`round-repin: the first return quotes ${governing} twice with different digests`);
  const snapshot = await readFile(join(ledgerDirOf(specs), ledgerEntryNames(key).folder, specQuotes[0])).catch(() => null);
  if (!snapshot || sha256(snapshot) !== specQuotes[0]) throw new Error(`round-repin: the stored snapshot ${specQuotes[0]} of ${governing} is missing or edited`);
  const withSpec = { ...none, spec_sha: specQuotes[0] };
  if (!estimateLine(snapshot.toString("utf8"))) return withSpec;
  let named = "";
  await sizeCapOf(snapshot, governing, async p => { named = p; return Buffer.from("{}"); });
  const estimate = quotes.filter(q => q.path === named || q.path.endsWith(".estimate.json"));
  if (!estimate.length) return withSpec;
  if (estimate.some(q => q.path !== named) || new Set(estimate.map(q => q.sha)).size > 1) throw new Error(`round-repin: the first return's estimate quote does not name ${named} once`);
  return { ...withSpec, estimate_path: named, estimate_sha: estimate[0].sha };
}
export async function roundRepin(specs: string, key: string, o: { size: string; decision: string; quote: string }): Promise<string> {
  needConsole("round-repin");
  if (!["S", "M", "L", "XL", "none", "legacy"].includes(o.size)) throw new Error("round-repin: --size is S, M, L, XL, none or legacy");
  return withWriteLock(specs, key, async () => {
    const rows = await loadLedger(specs, key);
    refuseBlocked(rows);
    const secret = rows.checked.act.key;
    if (rows.checked.act.state !== "active" || !secret) throw new Error(`round-repin: ${key}'s ledger is not active, so it has no pin to repair`);
    if (rows.checked.current.cap_source !== "unknown") throw new Error(`round-repin: ${key} epoch ${rows.checked.epoch} has no pin fault`);
    const epoch = rows.checked.epoch; const first = firstRowOf(rows, epoch)!;
    const early = spentByRepin(rows, o.decision);
    if (early || decisionUsed(rows, o.decision)) throw new Error(`round-repin: ${early ?? `decision ${o.decision} was already used for ${key}`}`);
    const q = await quoteRule(specs, key, o.decision, o.quote, false, latestRoundTs(rows));
    if ("error" in q) throw new Error(`round-repin: ${q.error}`);
    if (decisionUsed(rows, o.decision, q)) throw new Error(`round-repin: decision ${o.decision} was already used for ${key}`);
    const size = o.size === "none" || o.size === "legacy" ? null : o.size;
    const quotes = o.size !== "legacy" && first.row === "round" ? await repinQuotes(specs, key, first) : { first_return_sha: null, spec_sha: null, estimate_path: null, estimate_sha: null };
    const body = { v: 2, ts: Date.now(), key, row: "repin", epoch, first_row_sha: lineSha(first), rule: o.size === "legacy" ? "legacy" : "size", cap: tableCap(size), cap_size: size, ...quotes, decision: o.decision, quote: o.quote, decision_path: q.path, decision_sha: q.sha };
    const row = { ...body, mac: macOf(secret, body) };
    const probe = await checkRecords(specs, key, [...rows, row]);
    if (probe.current.cap_source !== "repinned") throw new Error(`round-repin: ${o.size} does not explain the epoch's history (${probe.invalid.at(-1) ?? "too low"}); nothing was written`);
    await appendFile(join(ledgerDirOf(specs), ledgerEntryNames(key).file), `${JSON.stringify(row)}\n`);
    return `round-repin: ${key} ${capLine(key, await loadLedger(specs, key))}`;
  });
}

const inventoryRefusal = (specs: string) => `restore round-activation.json from the luna history (${specs})`;
export async function roundKeyMint(): Promise<string> {
  needConsole("round-key");
  const path = roundKeyPath();
  try { mintKey(path); } catch (e) {
    if ((e as NodeJS.ErrnoException).code === "EEXIST") throw new Error(`round-key: a key already exists at ${path}; its bytes are unchanged`);
    throw e;
  }
  return path;
}
async function writeRoot(key: Buffer, entry: RootEntry): Promise<void> {
  await mkdir(dirname(rootsFile()), { recursive: true });
  await flockLedgerPath(join(dirname(rootsFile()), "round-ledger.roots.lock"), "a", "round-key", async () => {
    const roots = await readRoots(key);
    if (roots === null) throw new Error(`round-key: ${rootsFile()} does not verify`);
    const next = sign(key, { v: 1, roots: [...roots.filter(r => r.root !== entry.root), entry] });
    await atomicWrite(rootsFile(), `${JSON.stringify(next)}\n`);
  });
}
async function ledgerKeys(specs: string): Promise<string[]> {
  return (await listDir(ledgerDirOf(specs))).flatMap(n => { const key = ledgerKeyOfFile(n); return key !== null ? [key] : []; }).sort();
}
const epochsWithFirstRow = (rows: LedgerRow[]) => [...new Set(rows.flatMap(r => r.row === "seed" ? [0] : r.row === "round" ? [Number(r.epoch) || 0] : []))].sort((a, b) => a - b);
type BandReader = (path: string) => Promise<Buffer>;
export async function sampleBands(ledgers: Map<string, LedgerRow[]>, read: BandReader = p => readFile(p)): Promise<Record<string, Band>> {
  const bands: Record<string, Band> = {};
  for (const [key, rows] of ledgers) for (const epoch of epochsWithFirstRow(rows)) {
    const last = rows.filter(r => r.row === "round" && (Number(r.epoch) || 0) === epoch).at(-1);
    const seeded = !last && epoch === 0 ? KINDS.flatMap(k => (seedOf(rows)?.latest?.[k] ?? []) as SeededReturn[]).at(-1) : undefined;
    const from = last ? { verdict: String(last.verdict_path), page: String(last.read_path) } : seeded?.seals[0] ? { verdict: seeded.verdict_path, page: seeded.seals[0].read_path } : null;
    let band: Band = { cap_size: null, cap_reason: "no-return", estimate_sha: null };
    if (from) {
      try {
        const s = await sealSpecs(from.verdict, from.page);
        const spec = s.named && s.namedExists ? s.named : s.read;
        const size = await sizeCapOf(await readFile(spec), spec, read);
        band = { cap_size: size.cap_size, cap_reason: size.cap_reason, estimate_sha: size.estimate_sha };
      } catch { band = { cap_size: null, cap_reason: "missing", estimate_sha: null }; }
    }
    bands[`${key}:${epoch}`] = band;
  }
  return bands;
}
export async function roundInventory(specsArg: string): Promise<string> {
  needConsole("round-key");
  const secret = roundKey();
  if (!secret) throw new Error(`round-key: ${roundKeyFault()}`);
  const specs = await realpath(specsArg);
  await readManifest(specs);
  return queueLedgerLock(async () => { await mkdir(ledgerDirOf(specs), { recursive: true }); return underCutoverLock(specs, "round-key", () => inventoryLocked(specs, secret)); });
}
async function inventoryLocked(specs: string, secret: Buffer): Promise<string> {
  const station = hostname(); const marker = markerFile(specs); const part = partFile(specs);
  const restore = new Error(`round-key: ${inventoryRefusal(specs)}`);
  const roots = await readRoots(secret);
  if (roots === null) throw new Error(`round-key: ${rootsFile()} does not verify`);
  const entry = roots.find(r => r.root === specs);
  const mark = await readSignedFile(marker, secret); const staged = await readSignedFile(part, secret);
  const keys = await ledgerKeys(specs);
  let signed = false;
  for (const key of keys) signed ||= signedRowIn(await readLedger(specs, key) ?? []);
  const unstage = () => rm(stageFile(specs), { force: true });
  if (mark) {
    if (!mark.value || (entry && entry.activation_sha !== mark.sha)) throw restore;
    if (entry?.state === "done") throw new Error(`${keys[0] ?? "round-key"}: ${specs} is already active on this station`);
    await writeRoot(secret, { root: specs, activation_sha: mark.sha, state: "done" });
    return `0 epochs in flight listed for ${specs}`;
  }
  if (staged) {
    if (!staged.value) throw restore;
    if (staged.value.station !== station) throw new Error(`round-key: an inventory of ${specs} on ${staged.value.station} has a part file but no marker; run it there, nothing was removed`);
    if (entry) {
      if (entry.activation_sha !== staged.sha) throw restore;
      await link(part, marker);
      await writeRoot(secret, { ...entry, state: "done" });
      await unstage();
      return `0 epochs in flight listed for ${specs}`;
    }
    if (signed) throw restore;
    await unlink(part); await unstage();
  } else if (entry || signed) throw restore;
  else await unstage();

  let listed = 0;
  const loaded = new Map<string, LedgerRow[]>();
  for (const key of keys) await flockedLedger(specs, key, async () => {
    const file = join(ledgerDirOf(specs), ledgerEntryNames(key).file);
    const text = await readFile(file, "utf8");
    const bad = new Error(`round-key: restore ${ledgerEntryNames(key).file} from the luna history`);
    if (text !== "" && !text.endsWith("\n")) throw bad;
    const rows = await readLedger(specs, key) ?? [];
    const missing: number[] = [];
    for (const l of rows.filter(r => r.row === "listed")) if (listingOf(rows, key, Number(l.epoch), secret) !== "ok") throw bad;
    for (const epoch of epochsWithFirstRow(rows)) if (listingOf(rows, key, epoch, secret) === "absent") missing.push(epoch);
    if (!missing.length) return;
    await appendFile(file, missing.map(epoch => `${JSON.stringify(sign(secret, { v: 2, ts: Date.now(), key, row: "listed", epoch, first_row_sha: lineSha(firstRowOf(rows, epoch)!) }))}\n`).join(""));
  });
  for (const key of keys) {
    const rows = await readLedger(specs, key) ?? [];
    const epochs = epochsWithFirstRow(rows);
    if (epochs.some(epoch => listingOf(rows, key, epoch, secret) !== "ok")) throw new Error(`round-key: restore ${ledgerEntryNames(key).file} from the luna history`);
    listed += epochs.length; loaded.set(key, rows);
  }
  const bytes = `${JSON.stringify(sign(secret, { v: 1, ts: Date.now(), station, bands: await sampleBands(loaded) }))}\n`;
  const stage = stageFile(specs);
  await writeFile(stage, bytes, { flag: "wx" });
  await link(stage, part);
  await unlink(stage);
  const sum = sha256(Buffer.from(bytes));
  await writeRoot(secret, { root: specs, activation_sha: sum, state: "intent" });
  await link(part, marker);
  await writeRoot(secret, { root: specs, activation_sha: sum, state: "done" });
  return `${listed} epochs in flight listed for ${specs}`;
}
export async function roundKeyStatus(specsArg: string): Promise<{ state: string; activated_ts: number | null; activation_sha: string | null; table: typeof ROUND_CAPS; default: number }> {
  const specs = await realpath(specsArg);
  const act = await activationOf(specs, []);
  return { state: act.state, activated_ts: act.marker?.ts ?? null, activation_sha: act.activation_sha, table: ROUND_CAPS, default: CRITIC_ROUND_CAP };
}

const protocolFinding = (line: string): string | null => { const m = FINDING_LINE.exec(line); return m && ["major", "medium", "minor"].includes(m[2].split(";")[0].trim()) ? m[1] : null; };
export function findingBlock(text: string, id: string, where?: string): string | null {
  const lines = text.split("\n"); const start = lines.findIndex(l => protocolFinding(l) === id);
  if (start < 0) return null;
  if (where !== undefined && lines.some((l, i) => i > start && protocolFinding(l) === id)) throw new Error(`closure-pack: ${id} appears more than once in ${where}; no pack is built`);
  const last = lines.findLastIndex(l => l.trim() !== "");
  let end = start + 1;
  while (end < lines.length && protocolFinding(lines[end]) === null && !ANSWER_LINE.test(lines[end]) && !NAMED_LINE.test(lines[end]) && !/^(?:CONTENT-SHA256|READ(?:-SHA256)?)\s+[0-9a-f]{64}\s+\S/.test(lines[end]) && !READ_PATH_FIRST.test(lines[end]) && !(end === last && /^(?:SPEC|PLAN) (?:CLEAN|FINDINGS \d+)$/.test(lines[end].trim()))) end++;
  while (end > start + 1 && lines[end - 1].trim() === "") end--;
  return lines.slice(start, end).join("\n");
}
async function sealedBlock(b: { id: string; severity: string; verdict_path: string; return_sha: string }, rows: Rows): Promise<string> {
  if (b.severity === "unrated") return `- **${b.id}** (unrated) [no protocol finding block: ${b.verdict_path} has no finding line for it, so the pack claims no text for it]`;
  const text = await readFile(b.verdict_path, "utf8").catch((e: Error) => { throw new Error(`closure-pack: cannot read ${b.verdict_path} (${e.message}); the block of ${b.id} is unavailable, so no pack is built`); });
  const sealed = rows.findLast(r => r.row === "round" && r.return_sha === b.return_sha && r.verdict_path === b.verdict_path && (Number(r.epoch) || 0) === rows.checked.epoch) ?? { return_sha: b.return_sha, epoch: rows.checked.epoch };
  if (!returnMatches(rows, sealed, text)) throw new Error(`closure-pack: ${b.verdict_path} changed since it was sealed; the block of ${b.id} is not the sealed one, so no pack is built`);
  const block = findingBlock(text, b.id, b.verdict_path);
  if (block === null) throw new Error(`closure-pack: ${b.id} has no finding block in ${b.verdict_path}; no pack is built`);
  return block;
}

const CLOSURE_LINE_BUDGET = 40;
type ClosureHashes = Record<string, string>;
type MicroScope = { grant_mac: string; kind: Kind; round: number; scope_id: string; total?: number; packs?: Partial<Record<Kind, string>>; superseded_by?: number };
type ClosureScope = { key: string; round: number; epoch?: number; opened_seq?: number; editable: string[]; verdicts: string[]; preimage: ClosureHashes; counted: ClosureHashes | null; micro?: MicroScope };
const closureSourceDirs = (specs: string, key: string) => [join(specs, "designs"), join(specs, "plans"), join(specs, key)];
const closureScopePath = (specs: string, key: string) => join(ledgerDirOf(specs), key, "closure-scope.json");
const closureSnapshot = (specs: string, key: string, sum: string) => join(ledgerDirOf(specs), key, sum);

function closureRound(key: string, rows: Rows, kind: Kind): number {
  const r = kindRound(rows, kind) + 1;
  const refusal = capRefusal(key, rows, kind, r);
  if (refusal) throw new Error(refusal);
  if (r <= capNow(rows)) throw new Error(`closure-pack: ${key} ${kind} round ${r} is a full round, not a closure check`);
  return r;
}

async function closureFiles(specs: string, key: string, restoring = false, tracked: ClosureHashes = {}): Promise<string[]> {
  const files: string[] = [];
  for (const dir of closureSourceDirs(specs, key)) {
    const names = await listDir(dir);
    if (names.length && await realpath(dir) !== dir) throw new Error(`closure-pack: ${dir} is not canonical`);
    for (const name of names.filter(n => dir === join(specs, key) || n === key || keyOf(n) === key)) {
      const path = join(dir, name);
      const info = await lstat(path);
      if (info.isDirectory() && !Object.hasOwn(tracked, path)) continue;
      if (!info.isFile() && !(restoring && info.isSymbolicLink())) throw new Error(`closure-pack: ${path} is not a regular file`);
      files.push(path);
    }
  }
  return files;
}

async function readClosureScope(specs: string, key: string): Promise<ClosureScope | null> {
  const path = closureScopePath(specs, key);
  const text = await readFile(path, "utf8").catch((e: NodeJS.ErrnoException) => {
    if (e.code === "ENOENT") return null;
    throw e;
  });
  if (text === null) return null;
  if (await realpath(path) !== path) throw new Error(`closure-pack: ${path} is not canonical`);
  const scope = JSON.parse(text);
  const dirs = closureSourceDirs(specs, key);
  const ownPath = (p: unknown): p is string => typeof p === "string" && resolve(p) === p &&
    dirs.includes(dirname(p)) && (dirname(p) === join(specs, key) || basename(p) === key || keyOf(p) === key);
  const paths = (value: unknown) => Array.isArray(value) && value.every(ownPath);
  const hashes = (value: unknown) => !!value && typeof value === "object" && !Array.isArray(value) &&
    Object.entries(value).every(([p, sum]) => ownPath(p) && typeof sum === "string" && /^[a-f0-9]{64}$/.test(sum));
  if (scope?.key !== key || !Number.isSafeInteger(scope.round) || scope.round < 2 ||
      (scope.epoch !== undefined && (!Number.isSafeInteger(scope.epoch) || scope.epoch < 0)) ||
      (scope.opened_seq !== undefined && (!Number.isSafeInteger(scope.opened_seq) || scope.opened_seq < 0)) ||
      !paths(scope.editable) || !paths(scope.verdicts) || !hashes(scope.preimage) || (scope.counted !== null && !hashes(scope.counted))) {
    throw new Error(`closure-pack: invalid scope record ${path}`);
  }
  return scope;
}

async function closureBaseline(specs: string, key: string, sealed: SealedFile[]): Promise<void> {
  const snaps = await snapshotsOf(specs, key, sealed);
  for (const s of sealed) {
    if (!snaps.has(s.read_path)) throw new Error(`closure-pack: ${s.read_path} has no snapshot; use the fold or a full seal`);
    const current = await readFile(s.read_path).catch((e: NodeJS.ErrnoException) => {
      if (e.code === "ENOENT") return null;
      throw e;
    });
    if (!current || sha256(current) !== s.read_sha) throw new Error(`closure-pack: ${s.read_path} changed after its seal`);
  }
}

function closureSourcePaths(files: string[], sealed: SealedFile[]): string[] {
  return [...new Set(sealed.map(s => s.read_path).filter(p => files.includes(p) && p.endsWith(".md") && !basename(p).includes(".critic-")))];
}

function closureWriterPaths(specs: string, key: string, files: string[], rows: Rows, kinds: Kind[], round: number): Pick<ClosureScope, "editable" | "verdicts"> {
  const dirs = closureSourceDirs(specs, key);
  const sealed = kinds.flatMap(k => roundBefore(rows, k, round).sealed);
  const editable = closureSourcePaths(files, sealed);
  if (!editable.length) {
    throw new Error(`closure-pack: round ${round - 1} sealed no spec or plan file; use the fold or a full seal`);
  }
  const estimates = files.filter(p => dirname(p) === dirs[0] && p.endsWith(".estimate.json"));
  const estimateSources = new Set(editable.map(p => basename(p).replace(/(?:-plan)?\.md$/, ".estimate.json")));
  editable.push(...estimates.filter(p => estimates.length === 1 || estimateSources.has(basename(p))));
  const keyEstimate = join(specs, key, "estimate.json");
  if (editable.some(p => dirname(p) === dirname(keyEstimate)) && files.includes(keyEstimate)) editable.push(keyEstimate);
  const verdicts = new Set<string>();
  for (const kind of kinds) for (const { verdict_path: verdict } of latestReturns(rows, kind)) {
    const name = basename(verdict);
    const source = (CRITIC_FILE.exec(name) ?? CRITIC_NAME.exec(name))?.[1];
    if (!source || !dirs.includes(dirname(verdict))) throw new Error(`closure-pack: cannot place a closure verdict for ${verdict}`);
    verdicts.add(join(dirname(verdict), `${source}.critic-${kind}-r${round}.md`));
  }
  return { editable, verdicts: [...verdicts] };
}

function openerFinding(rows: Rows, id: string, sha: unknown, kinds: Kind[]) {
  const hit = findingsNamed(rows, id).find(f => kinds.includes(f.kind) && f.return_sha === sha);
  return hit && { id, severity: String(hit.f.severity), verdict_path: hit.verdict_path, return_sha: hit.return_sha };
}

async function closureWriterBlock(key: string, kind: Kind, rows: Rows, kinds: Kind[], round: number, editable: string[]): Promise<string> {
  const out = [`CLOSURE-FIX ${key} ${kind} r${round}`, "", "## open blocking findings"];
  const findings = openBlocking(rows).filter(b => kinds.includes(b.kind));
  const decisions = rows.checked.openers.filter(o => o.round === round && o.kinds.some(k => kinds.includes(k)));
  const blocks = new Map<string, Parameters<typeof sealedBlock>[0]>(findings.map(f => [`${f.id}@${f.return_sha}`, f]));
  for (const { row } of decisions) {
    const refs = Array.isArray(row.findings) ? row.findings : [row];
    for (const ref of refs) {
      const finding = openerFinding(rows, String(ref.id), ref.return_sha, kinds);
      if (finding) blocks.set(`${finding.id}@${finding.return_sha}`, finding);
    }
  }
  for (const finding of blocks.values()) out.push(await sealedBlock(finding, rows));
  for (const { row } of decisions) {
    if (typeof row.quote === "string") out.push(`Decision ${row.decision}: ${row.quote}`);
  }
  out.push("", "## editable paths", ...editable);
  return `${out.join("\n")}\n`;
}

async function closureWriter(specs: string, key: string, kind: Kind): Promise<string> {
  const dir = ledgerDirOf(specs);
  if (await realpath(dir) !== dir) throw new Error(`closure-pack: ${dir} is not canonical`);
  if (await readClosureScope(specs, key)) throw new Error(`closure-pack: ${key} has a live closure scope; use --restore`);
  const rows = await loadLedger(specs, key);
  const round = closureRound(key, rows, kind);
  const sameRound = KINDS.filter(k => kindRound(rows, k) + 1 === round);
  const kinds = sameRound.filter(k => !capRefusal(key, rows, k, round));
  const files = await closureFiles(specs, key);
  const sealed = distinctFiles(sameRound.flatMap(k => roundBefore(rows, k, round).sealed));
  await closureBaseline(specs, key, sealed);
  const eff = effectiveOpener(rows, round);
  const grantKind: Kind | undefined = eff ? (eff.grant.finding as Named).critic : undefined;
  const { editable, verdicts: allVerdicts } = closureWriterPaths(specs, key, files, rows, grantKind && !kinds.includes(grantKind) ? [...kinds, grantKind] : kinds, round);
  const verdicts = grantKind ? allVerdicts.filter(p => CRITIC_FILE.exec(basename(p))?.[2] === grantKind) : allVerdicts;
  const micro: MicroScope | undefined = eff ? { grant_mac: String(eff.grant.mac), kind: grantKind!, round, scope_id: randomUUID(), ...(eff.override ? { superseded_by: eff.record } : {}) } : undefined;
  const block = await closureWriterBlock(key, kind, rows, kinds, round, editable);
  const preimage: ClosureHashes = {};
  for (const path of files) {
    const bytes = await readFile(path);
    const sum = sha256(bytes);
    if (sealed.some(s => s.read_path === path && s.read_sha !== sum)) throw new Error(`closure-pack: ${path} changed after its seal`);
    await snapshotBytes(specs, key, bytes, sum);
    if (sha256(await readFile(closureSnapshot(specs, key, sum))) !== sum) throw new Error(`snapshot ${sum} was edited`);
    preimage[path] = sum;
  }
  const scope: ClosureScope = { key, round, epoch: epochNow(rows), opened_seq: rows.length, editable, verdicts, preimage, counted: null, ...(micro ? { micro } : {}) };
  await atomicWrite(closureScopePath(specs, key), `${JSON.stringify(scope)}\n`);
  return block;
}

const changedClosurePaths = (before: ClosureHashes, after: ClosureHashes) =>
  [...new Set([...Object.keys(before), ...Object.keys(after)])].filter(path => before[path] !== after[path]);

async function closureHashes(specs: string, scope: ClosureScope): Promise<ClosureHashes> {
  const hashes: ClosureHashes = {};
  for (const p of await closureFiles(specs, scope.key, false, scope.preimage)) hashes[p] = sha256(await readFile(p));
  return hashes;
}

function verifyClosureHashes(scope: ClosureScope, hashes: ClosureHashes, except: string[]): void {
  if (!scope.counted) throw new Error("closure-pack: no counted bytes; build the critic pack first");
  const changed = changedClosurePaths(scope.counted, hashes).filter(p => !except.includes(p));
  if (changed.length) throw new Error(`closure-pack: changed since the pack was counted: ${changed.join(", ")}`);
}

export type CapturedCounted = { dir: string; hashes: ClosureHashes; copy: (path: string) => string };
export async function captureCounted(specs: string, scope: ClosureScope, read: (path: string) => Promise<Buffer> = p => readFile(p)): Promise<CapturedCounted> {
  const dir = join(ledgerDirOf(specs), scope.key, `capture-${randomUUID()}`);
  await mkdir(dir, { recursive: true });
  const hashes: ClosureHashes = {}; const copies = new Map<string, string>();
  for (const [i, path] of (await closureFiles(specs, scope.key, false, scope.preimage)).entries()) {
    const bytes = await read(path); hashes[path] = sha256(bytes);
    const copy = join(dir, String(i)); await writeFile(copy, bytes); copies.set(path, copy);
  }
  return { dir, hashes, copy: path => copies.get(path) ?? path };
}
async function countClosure(specs: string, scope: ClosureScope, captured?: CapturedCounted): Promise<ClosureHashes> {
  const hashes = captured?.hashes ?? await closureHashes(specs, scope);
  if (scope.counted) {
    verifyClosureHashes(scope, hashes, scope.verdicts);
    return scope.counted;
  }
  const changed = changedClosurePaths(scope.preimage, hashes).filter(p => !scope.micro || !scope.verdicts.includes(p));
  const limited = !!scope.micro && scope.micro.superseded_by === undefined;
  let total = 0;
  const pages = scope.editable.filter(p => p.endsWith(".md") && hashes[p] && changed.includes(p)).map(p => p.replace(/\.md$/, ".html"));
  for (const path of changed.filter(p => !pages.includes(p))) {
    const sum = scope.preimage[path];
    const snapshot = sum ? closureSnapshot(specs, scope.key, sum) : "/dev/null";
    if (sum && sha256(await readFile(snapshot)) !== sum) throw new Error(`snapshot ${sum} was edited`);
    const patch = await diffOf(snapshot, hashes[path] && captured ? captured.copy(path) : path, basename(path));
    const lines = patch.split("\n").slice(2).filter(l => l.startsWith("+") || l.startsWith("-")).length;
    if (!scope.editable.includes(path) || lines > CLOSURE_LINE_BUDGET || !lines) {
      throw new Error(`closure-pack: ${path}: ${lines} changed lines; outside closure scope or budget`);
    }
    total += lines;
  }
  if (scope.micro) {
    if (!total) throw new Error(`${scope.key} micro-closure round has no edit to review`);
    if (limited && total > MICRO_DIFF_CAP) throw new Error(`${scope.key} micro-closure edit is ${total} lines, over ${MICRO_DIFF_CAP}. The micro stays used. Shrink the edit, undo it with closure-pack --restore, or open the round with round-override (uses the override)`);
    scope.micro.total = total;
    return hashes;
  }
  verifyClosureHashes({ ...scope, counted: hashes }, await closureHashes(specs, scope), []);
  return hashes;
}

function sealedClosureSources(rows: Rows, scope: ClosureScope, rounds: LedgerRow[]): string[] {
  const kinds = new Set(scope.verdicts.map(path => CRITIC_FILE.exec(basename(path))?.[2]));
  const completed = rounds.filter(r => Number(r.round) === scope.round && kinds.has(r.critic) &&
    (scope.epoch === undefined || (Number(r.epoch) || 0) === scope.epoch));
  const seals = completed.flatMap(r => {
    const epoch = Number(r.epoch) || 0;
    return [scope.round, scope.round + 1].flatMap(n => roundBefore(rows, r.critic, n, epoch).sealed);
  });
  const sources = seals.map(s => s.read_path);
  return [...sources, ...sources.filter(p => p.endsWith(".md") && scope.editable.includes(p)).map(p => p.replace(/\.md$/, ".html"))];
}

async function restoreClosure(specs: string, scope: ClosureScope, rows: Rows): Promise<void> {
  const opened = scope.opened_seq;
  if (opened === undefined) throw new Error(`closure-pack: ${closureScopePath(specs, scope.key)} has no ledger position from when it was opened, so rows made while it was live cannot be told from earlier ones; chief ruling required`);
  const files = await closureFiles(specs, scope.key, true, scope.preimage);
  const rounds = rows.filter(r => r.row === "round");
  const referenced = new Set(rounds.map(r => String(r.verdict_path)));
  const current = rounds.filter(r => (Number(r.epoch) || 0) === rows.checked.epoch);
  const claimed = new Set(current.map(r => String(r.verdict_path)));
  const isReturn = (path: string) => CRITIC_NAME.test(basename(path)) || CRITIC_FILE.test(basename(path));
  const kept = new Set(sealedClosureSources(rows, scope, rounds).filter(path => !isReturn(path) && !referenced.has(path)));
  const later = rows.filter((r, at) => r.row === "round" && at >= opened);
  for (const path of files) {
    if ((!isReturn(path) && !referenced.has(path)) || !(await lstat(path)).isFile()) continue;
    const read = pinnedRead(path);
    if (!("bytes" in read)) continue;
    const tracked = Object.hasOwn(scope.preimage, path);
    if ((tracked || claimed.has(path) ? current : referenced.has(path) ? rounds : [...current, ...later]).some(r => returnMatches(rows, r, read.bytes.toString("utf8")) && ((!tracked && !referenced.has(path)) || r.verdict_path === path))) kept.add(path);
  }
  const newest = new Map<string, string>();
  for (const s of later.flatMap(r => roundBefore(rows, r.critic, Number(r.round) + 1, Number(r.epoch) || 0).sealed)) newest.set(s.read_path, s.read_sha);
  const stale = new Set<string>();
  for (const [path, sum] of newest) {
    if (kept.has(path)) continue;
    const info = await lstat(path).catch((e: NodeJS.ErrnoException) => {
      if (e.code === "ENOENT") return null;
      throw e;
    });
    const read = info?.isFile() ? pinnedRead(path) : null;
    if (!read || !("bytes" in read) || sha256(read.bytes) !== sum) { stale.add(path); continue; }
    kept.add(path);
    if (path.endsWith(".md") && scope.editable.includes(path)) kept.add(path.replace(/\.md$/, ".html"));
  }
  for (const path of stale) {
    if (!kept.has(path)) throw new Error(`closure-pack: ${path} is missing, is not a regular file, or changed after the newest seal made while the scope was live, and has no later snapshot to restore; chief ruling required`);
  }
  for (const row of [...current, ...rounds]) {
    const path = String(row.verdict_path);
    if (!closureSourceDirs(specs, scope.key).includes(dirname(path)) || keyOf(path) !== scope.key || Object.hasOwn(scope.preimage, path) || kept.has(path)) continue;
    throw new Error(`closure-pack: ${path} does not match its ledger row (${row.critic} round ${row.round} epoch ${Number(row.epoch) || 0}, return sha ${row.return_sha}) and has no pre-image; chief ruling required`);
  }
  const originals = new Map<string, Uint8Array>();
  for (const [path, sum] of Object.entries(scope.preimage)) {
    if (kept.has(path)) continue;
    if (await realpath(dirname(path)) !== dirname(path)) throw new Error(`closure-pack: ${dirname(path)} is not canonical`);
    const bytes = await readFile(closureSnapshot(specs, scope.key, sum));
    if (sha256(bytes) !== sum) throw new Error(`snapshot ${sum} was edited`);
    originals.set(path, bytes);
  }
  for (const [path, bytes] of originals) await restoreClosureFile(path, bytes);
  for (const path of files.filter(p => !originals.has(p) && !kept.has(p))) await unlink(path);
}

async function restoreClosureFile(path: string, bytes: Uint8Array): Promise<void> {
  const info = await lstat(path).catch((e: NodeJS.ErrnoException) => {
    if (e.code === "ENOENT") return null;
    throw e;
  });
  if (info?.isFile() && await matchesClosureSnapshot(path, bytes)) return;
  const tmp = `${path}.${randomUUID()}.tmp`;
  const made: string[] = [];
  try {
    if (!await createNew(tmp, bytes, made)) throw new Error(`closure-pack: ${tmp} already exists`);
    if (info?.isFile()) await chmod(tmp, info.mode);
    await rename(tmp, path);
  } finally {
    for (const p of made) await rm(p, { force: true });
  }
}

async function matchesClosureSnapshot(path: string, bytes: Uint8Array): Promise<boolean> {
  try {
    const file = await open(path, constants.O_RDONLY + constants.O_NOFOLLOW + constants.O_NONBLOCK);
    try {
      const read = await file.stat();
      if (!read.isFile() || !(await file.readFile()).equals(bytes)) return false;
      const current = await lstat(path);
      return current.isFile() && current.dev === read.dev && current.ino === read.ino;
    } finally { await file.close(); }
  } catch (e) {
    if (["EACCES", "EPERM", "ELOOP", "ENOENT", "ENXIO"].includes((e as NodeJS.ErrnoException).code ?? "")) return false;
    throw e;
  }
}

async function buildClosurePack(specs: string, key: string, kind: Kind, rows: Rows, r: number, view?: { scope: ClosureScope; captured: CapturedCounted }): Promise<string> {
  const prev = roundBefore(rows, kind, r);
  const snaps = await snapshotsOf(specs, key, prev.sealed);
  const out = [closureMarker(key, kind, r, prev.returns[0].return_sha), "", "## open blocking findings"];
  const named = new Set<string>();
  for (const b of openBlocking(rows).filter(b => b.kind === kind)) { named.add(b.id); out.push(await sealedBlock(b, rows)); }
  for (const c of rows.checked.openers.filter(o => o.round === r && o.kinds.includes(kind) && o.row.row === "critical").map(o => o.row)) {
    const f = openerFinding(rows, String(c.id), c.return_sha, [kind]);
    if (f && !named.has(f.id)) out.push(await sealedBlock(f, rows));
  }
  for (const x of owedOf(rows).filter(x => x.kind === kind && Number(x.row.opens) === r)) {
    const f = findingsNamed(rows, String(x.row.id)).find(h => h.return_sha === x.row.return_sha);
    if (f) out.push(await sealedBlock({ id: String(x.row.id), severity: String(f.f.severity), verdict_path: f.verdict_path, return_sha: f.return_sha }, rows), restoreCheckBlock(x));
  }
  out.push("", `## files round ${r - 1} read (sha256)`, ...(prev.sealed.length || r !== capNow(rows) + 1 ? prev.sealed.map(s => `${s.read_sha}  ${s.read_path}`) : [`(round ${r - 1} sealed no file; the READ-SHA256 lines of the closure return are its baseline)`]), "", `## diff against the round ${r - 1} snapshots`);
  for (const s of prev.sealed) {
    const snap = snaps.get(s.read_path);
    out.push(snap ? (await diffOf(snap, view ? view.captured.copy(s.read_path) : s.read_path, basename(s.read_path))).trimEnd() || `(${basename(s.read_path)} is unchanged)` : `(no snapshot of ${s.read_path}; no diff)`);
  }
  if (view) for (const path of view.scope.editable.filter(p => !prev.sealed.some(s => s.read_path === p))) {
    const sum = view.scope.preimage[path];
    if (!sum || view.captured.hashes[path] === sum) continue;
    out.push("", "## reviewed input (read it; it is never sealed)", (await diffOf(closureSnapshot(specs, key, sum), view.captured.copy(path), basename(path))).trimEnd());
  }
  const required = allFindingsOf(latestOf(rows), [kind]);
  if (required.length) {
    out.push("", "## findings the round must answer", `Answer each one on its own line, exactly \`NAMED-FIXED <id> <token>\` when the files now fix it, or \`NAMED-OPEN <id> <token> -> <new id>\` when it is still open, where <new id> is a finding heading of your return. Answer nothing else; the seal refuses a return that misses one.`);
    for (const f of required) out.push(await sealedBlock(f, rows), `NAMED-CHECK ${f.id} ${namedToken(f)}`);
  }
  return `${out.join("\n")}\n`;
}

export type PackHooks = { read?: (path: string) => Promise<Buffer>; rendered?: () => Promise<void> };
export async function closurePack(specs: string, key: string, kind: Kind, mode?: string, hooks: PackHooks = {}): Promise<string> {
  return queueLedgerLock(() => withCutover(specs, key, () => flockLedgerPath(ledgerDirOf(specs), "r", key, () => flockedLedger(specs, key, async () => {
    refuseBlocked(await loadLedger(specs, key));
    if (mode === "--writer") return closureWriter(specs, key, kind);
    const scope = await readClosureScope(specs, key);
    try {
      if (mode === "--restore" || mode === "--after-check") {
        if (!scope) throw new Error(`closure-pack: ${key} has no live closure scope`);
        const rows = await loadLedger(specs, key);
        if (scope.micro) {
          const sealedRounds = rows.filter(r => r.row === "round" && (Number(r.epoch) || 0) === rows.checked.epoch && Number(r.round) === scope.micro!.round && r.critic === scope.micro!.kind);
          if (mode === "--restore" && sealedRounds.length) throw new Error(`closure-pack: ${key} micro-closure round ${scope.micro.round} is sealed; seal every quoted file and run --after-check`);
          if (mode === "--after-check") {
            const row = sealedRounds.at(-1);
            if (!row) throw new Error(`closure-pack: ${key} micro-closure round ${scope.micro.round} has no sealed return yet`);
            const have = [row, ...sealsOfReturn(rows, row.return_sha)].map(x => x.read_path);
            const prior = roundBefore(rows, scope.micro.kind, scope.micro.round).sealed.map(x => x.read_path);
            for (const q of readQuotesOf(await readFile(String(row.verdict_path), "utf8"))) {
              const abs = resolve(dirname(String(row.verdict_path)), q.path); const path = await realpath(abs).catch(() => abs);
              if (prior.includes(path) && !have.includes(path)) throw new Error(`closure-pack: ${key} seal ${path}, which the return quoted, before --after-check`);
            }
          }
        }
        if (mode === "--restore") await restoreClosure(specs, scope, rows);
        else verifyClosureHashes(scope, await closureHashes(specs, scope), scope.verdicts);
        await unlink(closureScopePath(specs, key));
        return "";
      }
      const rows = await loadLedger(specs, key);
      const next = kindRound(rows, kind) + 1;
      if (scope?.epoch !== undefined && scope.epoch !== epochNow(rows)) throw new Error(`closure-pack: live scope is for epoch ${scope.epoch}, not ${epochNow(rows)}`);
      if (scope && scope.round !== next) throw new Error(`closure-pack: live scope is for round ${scope.round}, not ${next}`);
      const round = closureRound(key, rows, kind);
      refuseUnknown(key, rows);
      if (scope && scope.round <= capNow(rows)) throw new Error(`closure-pack: live scope round ${scope.round} is a full round`);
      const eff = effectiveOpener(rows, round);
      if (eff && scope?.micro?.grant_mac !== eff.grant.mac) throw new Error(`${key}: a micro-closure round needs closure-pack --writer after its grant and before its edit`);
      if (!scope) return buildClosurePack(specs, key, kind, rows, round);
      if (scope.micro) return await microPack(specs, key, kind, rows, round, scope, eff!, hooks);
      const counted = await countClosure(specs, scope);
      const pack = await buildClosurePack(specs, key, kind, rows, round);
      verifyClosureHashes({ ...scope, counted }, await closureHashes(specs, scope), scope.counted ? scope.verdicts : []);
      if (!scope.counted) await atomicWrite(closureScopePath(specs, key), `${JSON.stringify({ ...scope, counted })}\n`);
      return pack;
    } catch (error) {
      if (!scope || mode === "--restore") throw error;
      throw new Error(`${error instanceof Error ? error.message : String(error)}; use --restore`);
    }
  }))));
}
async function microPack(specs: string, key: string, kind: Kind, rows: Rows, round: number, scope: ClosureScope, eff: NonNullable<ReturnType<typeof effectiveOpener>>, hooks: PackHooks): Promise<string> {
  const micro = scope.micro!;
  if (eff.override && micro.superseded_by !== eff.record) {
    micro.superseded_by = eff.record; delete micro.total; micro.packs = {}; scope.counted = null;
    await atomicWrite(closureScopePath(specs, key), `${JSON.stringify(scope)}\n`);
  }
  const captured = await captureCounted(specs, scope, hooks.read);
  try {
    const counted = await countClosure(specs, scope, captured);
    const pack = await buildClosurePack(specs, key, kind, rows, round, { scope, captured });
    await hooks.rendered?.();
    if (changedClosurePaths(captured.hashes, await closureHashes(specs, scope)).filter(p => !scope.verdicts.includes(p)).length) throw new Error(`${key} a counted file changed while the pack was built; build it again`);
    const token = packToken(kind, micro.scope_id, eff.record, countedDigest(counted, scope.verdicts));
    micro.packs = { ...micro.packs, [kind]: token };
    await atomicWrite(closureScopePath(specs, key), `${JSON.stringify({ ...scope, counted })}\n`);
    return `${pack}\n## micro-closure pack\nCopy the next line verbatim into your return, once.\nMICRO-PACK ${key} ${kind} r${round} ${token.slice(0, 12)}\n`;
  } finally { await rm(captured.dir, { recursive: true, force: true }); }
}

export async function foldList(specArg: string, specsArg?: string): Promise<string[]> {
  const spec = await realpath(specArg).catch(() => resolve(specArg));
  const key = keyOf(spec);
  if (!key) throw new Error(`${spec}: has no ticket key; name the spec <KEY>-<slug>.md or put it in specs/<KEY>/`);
  const specs = specsArg ? await realpath(specsArg) : specsRootOf(spec);
  if (!specs) throw new Error(`${spec}: sits under no specs folder, so it has no round ledger`);
  const rows = await loadLedger(specs, key);
  const out: string[] = []; const seen = new Set<string>();
  const add = (f: { id: string; severity: string; tag?: string }, kind: Kind, round: number, path: string) => {
    const key = `${kind}:${f.id}`;
    if (seen.has(key)) return;
    seen.add(key); out.push(`- ${f.id} (${f.severity}${f.tag ? `; ${f.tag}` : ""}) ${kind} r${round} ${path}`);
  };
  const tagOf = (f: Finding) => [f.class === "out-of-closure" || f.class === "regression-unverified" ? f.class : "",f.reopens ? `reopens ${f.reopens}` : "", f.regression ? "regression" : "", f.critical ? `operator-critical: ${f.critical}` : ""].filter(Boolean).join("; ");
  for (const kind of KINDS) {
    const rounds = [...seededReturns(rows, kind).map(s => ({ ...s, round: Number(seedOf(rows)?.[kind]) || 0 })), ...roundRows(rows, kind).map(r => ({ ...r, round: Number(r.round), verdict_path: String(r.verdict_path), findings: r.findings as Finding[], unrated_ids: r.unrated_ids as string[], mode: String(r.mode) }))]
      .sort((a, b) => a.round - b.round);
    const answeredFixed = new Set(rounds.flatMap(r => ((r as { named_fixed?: unknown }).named_fixed as string[] | undefined) ?? []));
    const open = (r: { return_sha: unknown }, id: string) => !answeredFixed.has(`${id}@${String(r.return_sha).slice(0, 12)}`);
    const full = rounds.filter(r => r.mode !== "closure").at(-1);
    for (const f of full?.findings ?? []) if (!isBlocking(f) && open(full!, f.id)) add({ ...f, tag: tagOf(f) }, kind, full!.round, full!.verdict_path);
    for (const c of rounds.filter(r => r.mode === "closure" && (!full || r.round > full.round))) {
      for (const f of c.findings ?? []) if (open(c, f.id)) add({ ...f, tag: tagOf(f) }, kind, c.round, c.verdict_path);
      for (const id of c.unrated_ids ?? []) if (open(c, id)) add({ id, severity: "unrated" }, kind, c.round, c.verdict_path);
    }
    const last = rounds.at(-1);
    if (last) for (const b of blockingOf(last)) { const f = (last.findings ?? []).find(x => x.id === b.id); add({ id: b.id, severity: b.severity, tag: f ? tagOf(f) : "" }, kind, last.round, last.verdict_path); }
  }
  return out;
}

type SeedResult = { keys: Record<string, { spec: number; plan: number }>; skipped: string[] };
export async function roundSeed(rootArg: string): Promise<SeedResult> {
  const given = resolve(rootArg);
  if (!await stat(given).then(s => s.isDirectory(), () => false)) throw new Error(`round-seed: ${given} is not a folder`);
  const specs = await realpath(given);
  if (basename(specs) !== "specs") throw new Error(`round-seed: ${specs} is not a specs root; seals look for the ledger under the last folder named specs`);
  return queueLedgerLock(async () => {
    await mkdir(ledgerDirOf(specs), { recursive: true });
    return underCutoverLock(specs, "round-seed", () => flockedLedger(specs, "round-seed", async () => {
      if (await lstat(markerFile(specs)).then(() => true, () => false)) throw new Error(`round-seed: ${specs} is marked for the size rule; a marked root takes no seed`);
      return seedRoot(specs);
    }));
  });
}
async function seedRoot(specs: string): Promise<SeedResult> {
  const dir = ledgerDirOf(specs);
  for (const n of await listDir(dir)) if (join(dir, n) === manifestFile(specs) || ledgerKeyOfFile(n) !== null || await stat(join(dir, n)).then(s => s.isDirectory(), () => false)) throw new Error(`round-seed: ${dir} already holds a ledger, snapshot or manifest`);
  const folders = [...SIGNATURE_DIRS].map(d => join(specs, d));
  for (const n of await listDir(specs)) if (KEY_FOLDER.test(n) && await stat(join(specs, n)).then(s => s.isDirectory(), () => false)) folders.push(join(specs, n));
  const found = new Map<string, Record<Kind, { round: number; path: string; text: string }[]>>();
  const skipped: string[] = [];
  for (const folder of folders) {
    for (const name of await listDir(folder)) {
      const m = CRITIC_NAME.exec(name);
      if (!m || !await isFile(join(folder, name))) continue;
      const path = join(folder, name); const key = keyOf(join(folder, m[1]));
      if (!key) { skipped.push(`${path} (no ticket key in its name)`); continue; }
      const text = await readFile(path, "utf8");
      const kind = verdictKind(lastLine(text)) ?? (m[2] as Kind | undefined);
      if (!kind) { skipped.push(`${path} (no verdict line, so no kind)`); continue; }
      const k = found.get(key) ?? { spec: [], plan: [] }; found.set(key, k);
      k[kind].push({ round: Number(m[3]), path, text });
    }
  }
  const keys: Record<string, { spec: number; plan: number }> = {}; const seeds = new Map<string, LedgerRow>();
  const snapshots: { key: string; sum: string; bytes: Uint8Array }[] = [];
  for (const [key, byKind] of [...found].sort(([a], [b]) => (a < b ? -1 : 1))) {
    const row: LedgerRow = { v: 1, ts: Date.now(), key, row: "seed", spec: 0, plan: 0, latest: { spec: [], plan: [] } };
    for (const kind of ["spec", "plan"] as const) {
      const top = Math.max(0, ...byKind[kind].map(f => f.round));
      row[kind] = top;
      for (const f of byKind[kind].filter(x => x.round === top).sort((a, b) => (a.path < b.path ? -1 : 1))) {
        const seals: SeededReturn["seals"] = [];
        for (const s of sealsOf(f.text)) {
          const abs = resolve(dirname(f.path), s.rel);
          const read_path = await realpath(abs).catch(() => abs);
          seals.push({ read_path, read_sha: s.sha });
          const bytes = await readFile(read_path).catch(() => null);
          if (bytes && sha256(bytes) === s.sha) snapshots.push({ key, sum: s.sha, bytes });
        }
        const { findings, unrated_ids } = parseFindings(f.text, kind, top);
        row.latest[kind].push({ return_sha: returnSha(f.text), verdict_path: f.path, seals, findings, unrated_ids, verdict: lastLine(f.text) } satisfies SeededReturn);
      }
    }
    keys[key] = { spec: row.spec, plan: row.plan }; seeds.set(key, row);
  }
  const made: string[] = [];
  const write = async (path: string, data: string) => { if (!await createNew(path, data, made)) throw new Error(`round-seed: ${path} appeared while seeding`); };
  try {
    await mkdir(dir, { recursive: true });
    for (const s of snapshots) await snapshotBytes(specs, s.key, s.bytes, s.sum, made);
    for (const [key, row] of seeds) await write(join(dir, ledgerEntryNames(key).file), `${JSON.stringify(row)}\n`);
    await write(manifestFile(specs), `${JSON.stringify({ v: 1, ts: Date.now(), keys })}\n`);
  } catch (e) {
    for (const path of made.reverse()) await rm(path, { force: true });
    for (const key of found.keys()) await rmdir(join(dir, ledgerEntryNames(key).folder)).catch(() => {});
    throw e;
  }
  return { keys, skipped };
}

export async function refuseIfPlanCriticFailed(page: string): Promise<string[]> {
  const open: string[] = [];
  const latest = new Map<string, { round: number; files: string[] }>();
  for (const dir of criticDirs(page)) {
    for (const n of await listDir(dir)) {
      const m = /^(.+)\.critic-plan-r(\d+)\.md$/.exec(n);
      if (!m) continue;
      const round = Number(m[2]); const cur = latest.get(m[1]);
      if (!cur || round > cur.round) latest.set(m[1], { round, files: [join(dir, n)] });
      else if (round === cur.round) cur.files.push(join(dir, n));
    }
  }
  for (const { files } of latest.values()) {
    for (const file of files) {
      const text = await readCritic(file);
      const last = lastLine(text);
      for (const seal of sealsOf(text)) {
        if (await realpath(resolve(dirname(file), seal.rel)).catch(() => "") !== page) continue;
        const spec = join(dirname(file), basename(file).replace(/\.critic-plan-r\d+\.md$/, ""));
        const key = keyOf(spec); const specs = specsRootOf(spec);
        const state = key && specs ? await roundState(specs, key).catch(e => { if (last === CLEAN.plan) return null; throw e; }) : null;
        if (state?.cap_source === "unknown") throw new Error(`${key} has a pin fault (${state.pin_fault}); no round is admitted until the operator repins it (round-repin); the page is not sent`);
        if (last === CLEAN.plan) break;
        if (!FINDINGS.plan.test(last) || (state?.plan ?? 0) < (state?.cap ?? CRITIC_ROUND_CAP)) throw new Error(`${file}: the latest plan critic that seals ${basename(page)} ended '${last}', not '${CLEAN.plan}'; the page is not sent`);
        open.push(file);
        break;
      }
    }
  }
  return open;
}

async function governingSpec(page: string): Promise<{ spec: string; role: Role } | null> {
  const md = siblingMd(page);
  if (md && await isFile(md)) {
    const c = await latestCritics(md);
    if (c.spec || c.plan) return { spec: md, role: "render" };
    const own = await latestCritics(page);
    if (own.spec || own.plan) return { spec: md, role: "render" };
  }
  if (["plan", "plans"].includes(basename(dirname(page)))) {
    for (const d of ["design", "designs", "spec"]) {
      const spec = join(dirname(dirname(page)), d, basename(page));
      if (await isFile(spec) && (await latestCritics(spec)).spec) return { spec, role: "plan" };
    }
  }
  const own = await latestCritics(page);
  if (own.spec || own.plan) return { spec: page, role: "spec" };
  for (const dir of criticDirs(page)) {
    for (const n of await listDir(dir)) {
      const m = /^(.+)\.critic-plan-r\d+\.md$/.exec(n);
      if (!m) continue;
      const file = join(dir, n);
      const text = await readCritic(file);
      for (const seal of sealsOf(text)) if (await realpath(resolve(dir, seal.rel)).catch(() => "") === page) return { spec: join(dir, m[1]), role: "plan" };
    }
  }
  return null;
}

async function markedSource(page: string): Promise<string | null> {
  if (!/\.html?$/i.test(page)) return null;
  let named: string | null = null;
  for (const tag of (await readFile(page)).toString("utf8").matchAll(/<meta\b[^>]*>/gi)) {
    const attrs = new Map<string, string>();
    for (const a of tag[0].matchAll(/([a-z][\w-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/gi)) attrs.set(a[1].toLowerCase(), a[2] ?? a[3] ?? a[4]);
    if (attrs.get("name")?.toLowerCase() === "spec-source") { named = (attrs.get("content") ?? "").replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&"); break; }
  }
  if (named === null) return null;
  if (!isAbsolute(named)) throw new Error(`${basename(page)} names its source as '${named}', which is not an absolute path; the page is not sent`);
  const real = await realpath(named).catch(() => null);
  if (!real || !await isFile(real)) throw new Error(`${basename(page)} names its source as ${named}, which is not there; the page is not sent`);
  return real;
}

export type VerdictLine = { kind: "spec" | "plan" | "page"; round: number; file: string; verdict: string };

const companionParent = async (page: string) => {
  const m = /^(.+)\.[^./]+\.html?$/i.exec(page);
  return m && await isFile(`${m[1]}.md`) ? `${m[1]}.md` : null;
};

const sealCommand = (verdict: string, read: string) => `bash scripts/handover/chief-kit/critic-seal.sh ${verdict} ${read} <sha256 the critic quoted>`;
const PAGE_CLEAN = "PAGE CLEAN";
async function pageCriticOf(page: string, spec: string, bytes: Buffer): Promise<VerdictLine> {
  const base = basename(page); const rounds = new Map<number, { path: string; digits: string }[]>();
  for (const n of await listDir(dirname(page))) {
    const m = n.startsWith(base + ".") ? /^\.critic-page-r(\d+)\.md$/.exec(n.slice(base.length)) : null;
    if (m) rounds.set(Number(m[1]), [...(rounds.get(Number(m[1])) ?? []), { path: join(dirname(page), n), digits: m[1] }]);
  }
  for (const [round, files] of rounds) if (files.length > 1) throw new Error(`${base} has ${files.length} page critic files of round ${round} (${files.map(f => basename(f.path)).join(", ")}); keep one; the page is not sent`);
  for (const [{ path, digits }] of rounds.values()) if (!/^[1-9]\d*$/.test(digits)) throw new Error(`${path}: is not a page critic name send-file reads (<page>.critic-page-r<n>.md, n from 1 with no leading zero); rename or remove it; the page is not sent`);
  const top = Math.max(-1, ...rounds.keys());
  const latest = top < 0 ? null : { path: rounds.get(top)![0].path, round: top };
  const q = (s: string) => `'${s.replace(/'/g, "'\\''")}'`;
  const sealCmd = (v: string) => sealCommand(q(v), q(page));
  if (!latest) throw new Error(`${base} is a companion page of ${basename(spec)} and has no page critic file (${page}.critic-page-r<n>.md); run a page critic on these bytes, save its return there ending '${PAGE_CLEAN}', then seal it: ${sealCmd(`${page}.critic-page-r1.md`)}; the page is not sent`);
  const text = await readCritic(latest.path); const last = lastLine(text);
  if (last !== PAGE_CLEAN) throw new Error(`${latest.path}: the latest page critic ended '${last}', not '${PAGE_CLEAN}'; the page is not sent`);
  const seals = [];
  for (const s of sealsOf(text)) if (await realpath(resolve(dirname(latest.path), s.rel)).catch(() => "") === page) seals.push(s);
  if (!seals.length) throw new Error(`${latest.path} has no CONTENT-SHA256 line naming ${base}, so it does not record the bytes it read; seal it: ${sealCmd(latest.path)}; the page is not sent`);
  if (!seals.every(s => s.sha === sha256(bytes))) throw new Error(`${latest.path}: ${base} changed since the page critic read it; re-run the page critic; the page is not sent`);
  return { kind: "page", round: latest.round, file: basename(latest.path), verdict: last };
}

export async function checkSignaturePage(abs: string): Promise<{ verdicts: VerdictLine[]; bytes: Buffer; lead: string } | null> {
  const page = await realpath(abs).catch(() => abs);
  const open = new Set(await refuseIfPlanCriticFailed(page));
  const source = await markedSource(page);
  let g = source ? { spec: source, role: "render" as Role } : await governingSpec(page);
  if (!g) {
    if (![abs, page].some(underSignaturePath)) return null;
    const md = siblingMd(page); const parent = await companionParent(page);
    g = md && await isFile(md) ? { spec: md, role: "render" } : parent ? { spec: parent, role: "companion" } : { spec: page, role: "spec" };
  }
  const { spec, role } = g;
  const specReal = await realpath(spec).catch(() => spec);
  const bytes = await readFile(page);
  if (new RegExp(NOT_FOR_SIGNATURE, "i").test(bytes.toString("utf8"))) throw new Error(`${basename(page)} still says "Not for signature"; a page a critic passed must not, and the critic must read the final bytes; the page is not sent`);
  const critics = await latestCritics(spec);
  for (const kind of KINDS) if (!critics[kind]) throw new Error(role === "companion"
    ? `${basename(page)} is a companion page of ${basename(spec)}, and its parent seal is missing: ${basename(spec)} has no ${kind} critic file (${spec}.critic-${kind}-r<n>.md); run the ${kind} critic on ${basename(spec)}, then seal its return: ${sealCommand("<that file>", "<file the critic read>")}; the page is not sent`
    : `${basename(page)} is a spec or plan page and has no ${kind} critic file (${spec}.critic-${kind}-r<n>.md); run the ${kind} critic first`);
  const key = keyOf(specReal); const specs = specsRootOf(specReal);
  if (!key || !specs) throw new Error(`${spec}: has no ticket key under a specs folder, so its rounds cannot be read from a ledger; name the spec <KEY>-<slug>.md or put it in specs/<KEY>/; the page is not sent`);
  const state = await roundState(specs, key);
  if (state.cap_source === "unknown") throw new Error(`${key} has a pin fault (${state.pin_fault}); no round is admitted until the operator repins it (round-repin); the page is not sent`);
  const cap = state.cap ?? CRITIC_ROUND_CAP;
  const mayGoOpen = (kind: Kind, line: string) => FINDINGS[kind].test(line) && state[kind] >= cap;
  const verdicts: VerdictLine[] = []; const verified = new Map<string, string>();
  for (const kind of KINDS) {
    const c = critics[kind]!;
    let governing: { path: string; text: string; lv: LedgerVerdict } | null = null; let refusal: unknown = null;
    for (const path of [c.path, ...c.tied]) {
      try {
        const text = await readCritic(path);
        if (!sealsOf(text).length) throw new Error(`${path} has no CONTENT-SHA256 line, so it does not record the bytes it read (chief-kit/critic-seal.sh adds it); the page is not sent`);
        governing = { path, text, lv: await verifyReturn(await realpath(path), text, { spec: specReal }) };
        break;
      } catch (e) { refusal ??= e; }
    }
    if (!governing) throw refusal;
    const text = governing.text;
    const last = lastLine(text);
    if (last !== CLEAN[kind] && !mayGoOpen(kind, last)) throw new Error(`${governing.path}: the latest ${kind} critic ended '${last}', not '${CLEAN[kind]}'; the page is not sent`);
    if (last !== CLEAN[kind]) { open.add(governing.path); verified.set(governing.path, text); }
    for (const other of [c.path, ...c.tied]) if (other !== governing.path && lastLine(await readCritic(other)) !== CLEAN[kind]) open.add(other);
    const seals = sealsOf(text);
    const sealed = new Set<string>();
    for (const seal of seals) {
      const file = await realpath(resolve(dirname(governing.path), seal.rel)).catch(() => null);
      if (!file) throw new Error(`${governing.path}: the file it seals (${seal.rel}) is missing; the page is not sent`);
      if (sha256(file === page ? bytes : await readFile(file)) !== seal.sha) throw new Error(`${governing.path}: ${seal.rel} changed since the ${kind} critic read it; re-run the critic`);
      sealed.add(file);
    }
    if (kind === "spec" && !sealed.has(specReal)) throw new Error(`${governing.path} does not seal ${basename(spec)}`);
    if (kind === "spec" && source && !seals.some(s => s.sha === sha256(bytes))) throw new Error(`${governing.path} has no seal for the bytes of ${basename(page)}: the critic of the latest round never read this page`);
    if (kind === "spec" && role === "render" && !source && !sealed.has(page)) throw new Error(`${governing.path} has no seal naming ${basename(page)}: the critic of the latest round never read this page`);
    if (kind === "plan" && role === "plan" && !sealed.has(page)) throw new Error(`${governing.path} does not seal ${basename(page)}`);
    verdicts.push({ kind, round: governing.lv.round, file: basename(governing.path), verdict: last });
  }
  if (role === "companion") verdicts.push(await pageCriticOf(page, spec, bytes));
  return { verdicts, bytes, lead: open.size || state.critical_open.length ? await openFindingsBlock(open, state, verified, state.critical_open, cap) : "" };
}

async function openFindingsBlock(open: Set<string>, rounds: Record<Kind, number>, verified: Map<string, string>, critical: RoundState["critical_open"] = [], cap: number = CRITIC_ROUND_CAP): Promise<string> {
  const returns = await Promise.all([...open].map(async file => {
    const text = verified.get(file) ?? await readCritic(file);
    return `<h2>${esc(basename(file))}: ${esc(lastLine(text))}</h2>\n<pre style="white-space:pre-wrap">${esc(text.split("\n").filter(l => !l.startsWith("CONTENT-SHA256 ")).join("\n"))}</pre>\n`;
  }));
  return `<section class="open-findings">
<p><strong>Round count: spec ${rounds.spec}, plan ${rounds.plan}. ${open.size} critic${open.size === 1 ? "" : "s"} did not end clean.</strong></p>
${critical.length ? `<p><strong>Open operator-critical findings:</strong> ${critical.map(c => esc(`${c.id} (${c.class})`)).join(", ")}. The signature is refused until you rule on each.</p>\n` : ""}<p><strong>Rule, don't just sign.</strong> These findings are still open. Rule on each one and add what is missing. Minors and mediums go to the build; a critic round past the cap needs a blocking finding in round ${cap}, then a chief override or an operator-critical ruling.</p>
${returns.join("")}</section>
`;
}

const ATTRS = `(?:=\\s*(?:"[^"]*(?:"|$)|'[^']*(?:'|$)|[^\\s>]*)|[^>=])*(?:>|$)`;
const HEAD_TOKENS = new RegExp(`<!--[\\s\\S]*?(?:-->|$)|<[!?][^>]*(?:>|$)|</${ATTRS}|<(title|style|script|noscript)(?=[\\s/>])${ATTRS}[\\s\\S]*?(?:</\\1(?=[\\s/>])${ATTRS}|$)|<([a-z][^\\s/>]*)${ATTRS}`, "gi");

function bodyTagEnd(html: string): number | null {
  for (const t of html.matchAll(HEAD_TOKENS)) {
    if (t[1]?.toLowerCase() === "script" && t[0].includes("<!--")) return null;
    const tag = t[2]?.toLowerCase();
    if (!tag) continue;
    if (tag === "body") { const end = t.index + t[0].length; return end < html.length ? end : null; }
    if (!["html", "head", "meta", "link", "base"].includes(tag)) return null;
  }
  return null;
}

function withLead(page: Buffer, lead: string, name: string): Buffer {
  const html = page.toString("utf8");
  const end = bodyTagEnd(html);
  if (end === null) throw new Error(`${name} has no <body> tag that can be told apart to carry its open findings; the page is not sent`);
  const at = end + /^\r?\n?/.exec(html.slice(end))![0].length;
  return Buffer.from(html.slice(0, at) + lead + html.slice(at));
}

export function renderMarkdownHtml(md: string, title: string, verdicts?: VerdictLine[], lead = ""): string {
  const banner = verdicts?.length
    ? `<p class="verdict">${verdicts.map(v => `<strong>${esc(v.verdict)}</strong> (round ${v.round}, <code>${esc(v.file)}</code>)`).join("<br>")}</p>\n`
    : "";
  const body = lead + banner + Bun.markdown.html(md, { noHtmlBlocks: true, noHtmlSpans: true });
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
<title>${esc(title)}</title>
<style>:root{--bg:#0C1319;--ink:#E1E8EE;--mute:#9DADBA;--code:#121B23;--rule:#60727F;color-scheme:dark}body{background:var(--bg);color:var(--ink);font:16px/1.5 system-ui,sans-serif;max-width:46rem;margin:0 auto;padding:1rem;overflow-wrap:anywhere}pre{background:var(--code);padding:.75rem;overflow-x:auto}code{font-family:ui-monospace,monospace;font-size:.9em}table{border-collapse:collapse;display:block;overflow-x:auto}th,td{border:1px solid var(--rule);padding:.3rem .5rem}blockquote{border-left:4px solid var(--rule);margin-left:0;padding-left:1rem;color:var(--mute)}@media print{:root{--bg:#fff;--ink:#000;--mute:#555;--code:#f4f4f4;--rule:#bbb;color-scheme:light}}</style>
</head><body>
${body}</body></html>
`;
}

const EARLY_CAPTION = "NOT PASSED - not for signature (sent on request)";
function notPassedBlock(abs: string, request: string): string {
  const asked = request.trim();
  if (!asked) throw new Error("--by-request names no request; give the operator's request in words, or send without it (a page that has not passed is then refused)");
  if (!/\.(md|markdown|html?)$/i.test(abs)) throw new Error(`--by-request carries its mark only on a .md or .html page; ${basename(abs)} is neither, send it without --by-request`);
  return `<section class="not-passed"><p><strong>NOT PASSED. ${NOT_FOR_SIGNATURE}.</strong> Critic approval was not checked for this delivery. It is sent early because the operator asked: ${esc(asked)}</p></section>\n`;
}

const DRAFT_CAPTION = "DRAFT, not for signing";
const DRAFT_BLOCK = `<section class="draft"><p><strong>${DRAFT_CAPTION}.</strong> The critics of this page have not passed its current bytes. It is sent to be read.</p></section>\n`;

async function isSpecOrPlanPage(abs: string): Promise<boolean> {
  if (!/\.(md|markdown|html?)$/i.test(abs)) return false;
  if (/^[A-Z][A-Z0-9]+-\d+[-.]/.test(basename(abs))) return true;
  const page = await realpath(abs).catch(() => abs);
  try { return Boolean(await markedSource(page) || await governingSpec(page)); } catch { return true; }
}

async function checkReadPage(abs: string): Promise<{ signed: Awaited<ReturnType<typeof checkSignaturePage>>; draft: boolean }> {
  try { return { signed: await checkSignaturePage(abs), draft: false }; }
  catch { return { signed: null, draft: await isSpecOrPlanPage(abs) }; }
}

const READBACK_GATE = join(import.meta.dir, "../handover/chief-kit/reply-readback.sh");

export async function readbackGate(): Promise<void> {
  const p = Bun.spawn([BASH_BIN, READBACK_GATE, "gate"], { stdin: "ignore", stdout: "ignore", stderr: "pipe" });
  const err = (await new Response(p.stderr).text()).trim();
  if (await p.exited !== 0) throw new Error(`the read-back gate refused signing${err ? `: ${err}` : ""}`);
}

export async function queueFile(root: string, chat: number, path: string, caption?: string, byRequest?: string, sign = false, kind?: string): Promise<string> {
  return (await queueFileRouted(root, chat, path, caption, byRequest, sign, kind)).path;
}

export async function queueFileRouted(root: string, chat: number, path: string, caption?: string, byRequest?: string, sign = false, kind?: string): Promise<{ path: string; group: RouteGroup | null }> {
  if (chat < 0) throw new Error("send-file does not send to a group chat; a sign copy reaches its group only through spec-cc.sh");
  const abs = resolve(path);
  const tooBig = (size: number) => new Error(`file is ${(size / 1048576).toFixed(1)} MB, over the Telegram 50 MB upload limit: ${path}`);
  const st = await stat(abs).catch(() => null);
  if (!st) throw new Error(`file not found: ${path}`);
  if (!st.isFile()) throw new Error(`not a regular file: ${path}`);
  if (st.size > MAX_SEND_BYTES) throw tooBig(st.size);
  if (sign && byRequest !== undefined) throw new Error("--sign and --by-request cannot be combined: a signing send is checked, a by-request send skips the check");
  const early = byRequest === undefined ? null : notPassedBlock(abs, byRequest);
  const read = early || sign ? null : await checkReadPage(abs);
  const signed = early ? null : sign ? await checkSignaturePage(abs) : read!.signed;
  const mark = early ? { block: early, caption: EARLY_CAPTION } : read?.draft ? { block: DRAFT_BLOCK, caption: DRAFT_CAPTION } : null;
  const verdictCaption = mark ? mark.caption : signed?.verdicts.map(v => `${v.verdict} r${v.round}`).join(" | ");
  if (verdictCaption) caption = caption ? `${verdictCaption} - ${caption}` : verdictCaption;
  const isMd = /\.(md|markdown)$/i.test(abs);
  if (signed?.lead && !isMd && !/\.html?$/i.test(abs)) throw new Error(`${basename(abs)} cannot carry its open findings (only .md and .html can); the page is not sent`);
  const sealedPage = signed && !isMd ? (signed.lead ? withLead(signed.bytes, signed.lead, basename(abs)) : signed.bytes) : mark && !isMd ? withLead(await readFile(abs), mark.block, basename(abs)) : null;
  const dir = join(root, "outgoing", randomUUID());
  await mkdir(dir, { recursive: true, mode: 0o700 });
  const send = join(dir, isMd ? `${basename(abs).replace(/\.(md|markdown)$/i, "")}.html` : basename(abs));
  if (isMd) await Bun.write(send, renderMarkdownHtml(signed ? signed.bytes.toString("utf8") : await readFile(abs, "utf8"), basename(abs), signed?.verdicts, signed?.lead ?? mark?.block ?? ""));
  else if (sealedPage) await Bun.write(send, sealedPage);
  else await copyFile(abs, send);
  const size = (await stat(send)).size;
  if (size > MAX_SEND_BYTES) { await rm(dir, { recursive: true, force: true }); throw tooBig(size); }
  const toGroup = sign && kind === "spec-cc";
  const to = toGroup ? kindChat("spec-cc", chat, `${path}\n${abs}\n${await realpath(abs).catch(() => abs)}\n${caption ?? ""}`, { table: await loadClassTable(), access: await loadAccess(), routes: readRoutes() }) : null;
  const { sendFileViaOutbox } = await import("./poller");
  await sendFileViaOutbox(root, to?.group ? to.chat : chat, send, caption, to?.group ? "spec-cc" : undefined);
  return { path: send, group: to?.group ?? null };
}

export type MsgClass = "escalate" | "monitor" | "silent";
type ClassRow = { kind: string; class: MsgClass; group?: string; cap?: number | "none"; copy?: false; "ref-word"?: string };
type ClassTable = { cap: number; rows: ClassRow[] };
const KIND_RE = /^[a-z0-9][a-zA-Z0-9:._-]{0,95}$/;
const FAMILY_RE = /^cadence:[a-z0-9]+-[a-z0-9]+-/;

const classTablePath = () => (process.env.HIMMEL_TEST_FIXTURE === "1" && process.env.HIMMEL_MESSAGE_CLASSES) || join(import.meta.dir, "message-classes.json");
const mirrorRoot = () => (process.env.HIMMEL_JIRA_MIRROR ? dirname(process.env.HIMMEL_JIRA_MIRROR) : join(homedir(), ".himmel", "state", "jira-mirror"));

export async function loadClassTable(path = classTablePath()): Promise<ClassTable | null> {
  try {
    const t = JSON.parse(await readFile(path, "utf8"));
    if (!t || !Array.isArray(t.kinds)) return null;
    const rows = t.kinds.filter((r: ClassRow) => r && typeof r.kind === "string" && (r.class === "escalate" || r.class === "monitor" || r.class === "silent"));
    return { cap: Number.isSafeInteger(t.cap) && t.cap > 0 ? t.cap : 400, rows };
  } catch { return null; }
}

export function resolveKind(table: ClassTable | null, kind: string | undefined): ClassRow | null {
  if (!table || kind === undefined || !KIND_RE.test(kind)) return null;
  const exact = table.rows.find((r) => r.kind === kind);
  if (exact) return exact;
  return table.rows.find((r) => r.kind.endsWith("*") && r.kind.indexOf("*") === r.kind.length - 1 && FAMILY_RE.test(r.kind) && kind.startsWith(r.kind.slice(0, -1))) ?? null;
}

export { readKindGroupKeys, readRoutes };
export type { RouteGroup };

export function kindChat(kind: string | undefined, chatId: number, text: string, deps: { table: ClassTable | null; access: Access | null; routes: Routes }): { chat: number; group: RouteGroup | null; state: GroupState | "n/a" } {
  const stay = (state: GroupState | "n/a") => ({ chat: chatId, group: null, state });
  if (chatId !== operatorChatId(deps.access) || /salus/i.test(text)) return stay("n/a");
  const row = resolveKind(deps.table, kind);
  const group = row?.class === "escalate" && isRouteGroup(row.group) ? row.group : null;
  if (!group) return stay("n/a");
  const to = groupChat(deps.routes.chats[group], deps.access, group);
  return to.chat === null ? stay(to.state) : { chat: to.chat, group, state: "ok" };
}

export async function copyToAlerts(root: string, kind: string | undefined, chatId: number, text: string, deps: { table: ClassTable | null; access: Access | null }, guardText = text): Promise<boolean> {
  const row = resolveKind(deps.table, kind);
  if (!row || row.class !== "escalate" || row.copy === false || row.group === "go-grants" || row.group === "sign-in" || kind === "chief-reply" || kind === "monitor-chat-down") return false;
  if (chatId !== operatorChatId(deps.access) || /salus/i.test(guardText)) return false;
  try { await spoolMonitor(root, text, kind); return true; }
  catch (e) { console.error(`[chief-route] the copy to the alerts chat was not queued: ${e instanceof Error ? e.message : e}`); return false; }
}

const TELEGRAM_PART_LIMIT = 3000;
const PART_BREAKS = [/\n[ \t]*\n/g, /\n/g, /[.!?]["')\]]*[ \t]+/g, /\s+/g];

function partEnd(s: string, budget: number): number {
  const head = s.slice(0, budget);
  const spans = [...protectedRanges(s), ...[...s.matchAll(/https?:\/\/\S+/g)].map((m): [number, number] => [m.index, m.index + m[0].length])];
  const ends = (re: RegExp) => [...head.matchAll(re)].map((m) => m.index + m[0].length);
  for (const re of PART_BREAKS) {
    const free = ends(re).filter((e) => !spans.some(([a, b]) => e > a && e < b));
    if (free.length) return free[free.length - 1];
  }
  const crossing = spans.filter(([a, b]) => a > 0 && a < budget && b > budget).map(([a]) => a);
  if (crossing.length) return Math.min(...crossing);
  const any = ends(/\s+/g);
  if (any.length) return any[any.length - 1];
  return /[\uD800-\uDBFF]/.test(head[budget - 1]) ? budget - 1 : budget;
}

const ASK_LINE_RE = /^\s*(?:\(\d+\/\d+\)\s*)?(?:\d+[.)]\s*)?Needs you:/;
const LIST_ITEM_RE = /^\s*(?:[-*•]|\d+[.)])\s/;
const FENCE_OPEN_RE = /^\s*(`{3,})/;
const BANG_RE = /^\s*!\s+\S/;
const INDENT_RE = /^(?: {4}|\t)\s*\S/;
const SPAN_RE = /^\s*`([^`]+)`\s*$/;
const BARE_RE = /^[A-Za-z0-9._-]{4,64}$/;
const blankLead = (s: string) => s.replace(/^(?:[ \t]*\n)+/, "").trimEnd();
function singleCode(line: string, afterBlank: boolean): string | null {
  if (ASK_LINE_RE.test(line)) return null;
  if (BANG_RE.test(line)) return line.trim();
  const span = SPAN_RE.exec(line);
  if (span) return span[1].trim();
  const t = line.trim();
  if (KEY_FOLDER.test(t)) {
    const project = t.slice(0, t.lastIndexOf("-"));
    if (project === "HIMMEL" || knownProject(mirrorRoot(), project)) return null;
  }
  return afterBlank && BARE_RE.test(t) && (/\d/.test(t) || /^[A-Z]+(?:-[A-Z]+)+$/.test(t)) ? t : null;
}
function asFence(code: string): string {
  const longest = Math.max(0, ...(code.match(/`+/g) ?? []).map((m) => m.length));
  const f = "`".repeat(Math.max(3, longest + 1));
  return `${f}\n${code}\n${f}`;
}
function fenceEnd(lines: string[], open: number, ticks: number): number {
  const close = new RegExp(`^\\s*\`{${ticks},}\\s*$`);
  let j = open + 1;
  while (j < lines.length && !close.test(lines[j])) j++;
  return j;
}
function nextIsCode(lines: string[], from: number): boolean {
  let k = from;
  while (k < lines.length && lines[k].trim() === "") k++;
  return k < lines.length && !ASK_LINE_RE.test(lines[k]) && (singleCode(lines[k], false) !== null || INDENT_RE.test(lines[k]));
}
type AskSegment = { t: string; code: boolean };
export function splitAskCode(text: string): string[] {
  return splitAskSegments(text)?.map((s) => s.t) ?? [text];
}
function splitAskSegments(text: string): AskSegment[] | null {
  const lines = text.split("\n");
  const out: AskSegment[] = []; let ask: string[] = []; let code: string[] = [];
  let seenAsk = false; let inCode = false; let run = false; let prevBlank = false; let extracted = false;
  const flushAsk = () => { const t = blankLead(ask.join("\n")); if (t) out.push({ t, code: false }); ask = []; };
  const openCode = () => { if (!inCode) { flushAsk(); inCode = true; } };
  const closeCode = () => {
    const t = inCode ? blankLead(code.join("\n")) : "";
    if (t) { out.push({ t: asFence(t), code: true }); extracted = true; }
    code = []; inCode = false; run = false;
  };
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const isAsk = ASK_LINE_RE.test(line);
    const cont = seenAsk && !isAsk && run && INDENT_RE.test(line);
    const fence = cont ? null : FENCE_OPEN_RE.exec(line);
    if (fence) {
      const end = fenceEnd(lines, i, fence[1].length);
      if (!seenAsk) { ask.push(...lines.slice(i, end + 1)); }
      else { closeCode(); openCode(); code.push(...lines.slice(i + 1, end)); closeCode(); }
      i = end; prevBlank = false;
      continue;
    }
    if (isAsk) seenAsk = true;
    if (inCode && line.trim() === "") {
      if (nextIsCode(lines, i)) { if (run) code.push(""); prevBlank = true; continue; }
      closeCode(); ask.push(line); prevBlank = true; continue;
    }
    const single = seenAsk && !cont ? singleCode(line, prevBlank) : null;
    const start = seenAsk && !isAsk && single === null && prevBlank && INDENT_RE.test(line) && !LIST_ITEM_RE.test(line);
    if (cont || start || single !== null) {
      openCode(); code.push(single ?? line.replace(/^(?: {4}|\t)/, "")); run = true; prevBlank = false;
      if (single !== null && !BANG_RE.test(line) && !SPAN_RE.test(line)) closeCode();
      continue;
    }
    closeCode(); ask.push(line); prevBlank = line.trim() === "";
  }
  closeCode(); flushAsk();
  return extracted ? out : null;
}

const isAskKind = (kind: string | undefined) => kind === "chief-reply" || kind === "chief-ask";

function replyParts(kind: string | undefined, text: string): string[] {
  return (isAskKind(kind) ? splitAskCode(text) : [text]).flatMap((p) => splitParts(p));
}

function briefReply(kind: string | undefined, text: string, refWord: string): ReturnType<typeof briefTextCounted> {
  const segs = isAskKind(kind) ? splitAskSegments(text) : null;
  if (!segs) return briefTextCounted(text, mirrorRoot(), refWord);
  const done = segs.map((s) => s.code ? { text: s.t, keys: 0, unresolved: [] as string[], timedOut: [] as string[] } : briefTextCounted(s.t, mirrorRoot(), refWord));
  return { text: done.map((d) => d.text).join("\n\n"), keys: done.reduce((n, d) => n + d.keys, 0), unresolved: done.flatMap((d) => d.unresolved), timedOut: done.flatMap((d) => d.timedOut) };
}

export function splitParts(text: string, limit = TELEGRAM_PART_LIMIT): string[] {
  if (text.length <= limit) return [text];
  for (let digits = 1; ; digits++) {
    const budget = limit - (2 * digits + 4);
    const parts: string[] = [];
    let rest = text;
    while (rest.length > budget) { const end = partEnd(rest, budget); parts.push(rest.slice(0, end)); rest = rest.slice(end); }
    parts.push(rest);
    if (String(parts.length).length <= digits) return parts.map((p, i) => `(${i + 1}/${parts.length}) ${p}`);
  }
}

export async function spoolMonitor(root: string, text: string, kind: string | undefined): Promise<void> {
  await mkdir(join(root, "monitor"), { recursive: true });
  await appendFile(join(root, "monitor", "outbox.jsonl"), `${JSON.stringify({ text, kind, at: new Date().toISOString() })}\n`, { mode: 0o600 });
}

const OWED_GROUP_KINDS = new Set(["chief-ask"]);

type Briefed = ReturnType<typeof briefTextCounted>;
async function owedDestination(chatId: number, kind: string | undefined, text: string): Promise<{ chat: number; briefed: Briefed | null }> {
  if (kind === undefined || !OWED_GROUP_KINDS.has(kind)) return { chat: chatId, briefed: null };
  try {
    const table = await loadClassTable();
    const briefed = briefTextCounted(text, mirrorRoot(), resolveKind(table, kind)?.["ref-word"] ?? "PR");
    return { chat: kindChat(kind, chatId, `${text}\n${briefed.text}`, { table, access: await loadAccess(), routes: readRoutes() }).chat, briefed };
  }
  catch (e) { console.error(`[chief-route] kind group not resolved, sending to the addressed chat: ${e instanceof Error ? e.message : e}`); return { chat: chatId, briefed: null }; }
}

const owedPinPath = (root: string, identity: string) => join(root, "consoles", "owed-routes", sha256(Buffer.from(identity)) + ".json");

async function readOwedPin(root: string, identity: string): Promise<number | null> {
  try {
    const chat = JSON.parse(await readFile(owedPinPath(root, identity), "utf8")).chat;
    return Number.isSafeInteger(chat) && chat !== 0 ? chat : null;
  } catch (e) { if ((e as NodeJS.ErrnoException).code === "ENOENT") return null; throw e; }
}

export async function routeReply(root: string, chatId: number, text: string, o: { kind?: string; consoleName?: string; dest: string; owedIdentity?: string; legacyIdentity?: string; receiptOnly?: boolean }): Promise<{ cls: MsgClass; parts: number; requests: string[]; owedChat: number }> {
  const kind = o.kind !== undefined && KIND_RE.test(o.kind) ? o.kind : undefined;
  await checkScopePushback(root, chatId, text, o.consoleName, kind, o.receiptOnly);
  const owed = Boolean(o.owedIdentity && o.consoleName);
  const queuedAt = (chat: number) => Promise.all([`${chat}\0${o.owedIdentity}`, ...(o.legacyIdentity !== undefined ? [`${chat}\0${o.consoleName}\0${o.legacyIdentity}`] : [])]
    .map((id) => stat(join(root, "consoles", "owed-requests", sha256(Buffer.from(id)) + ".json")).then(() => true, () => false))).then((found) => found.some(Boolean));
  const routed = owed ? await owedDestination(chatId, kind, text) : { chat: chatId, briefed: null };
  let owedTo = routed.chat;
  if (owedTo !== chatId && await queuedAt(chatId)) owedTo = chatId;
  if (owed) owedTo = await readOwedPin(root, o.owedIdentity!) ?? owedTo;
  const owedBase = async (): Promise<string> => {
    const legacy = sha256(Buffer.from(`${owedTo}\0${o.consoleName}\0${o.legacyIdentity}`));
    const queuedBefore = o.legacyIdentity !== undefined && await stat(join(root, "consoles", "owed-requests", legacy + ".json")).then(() => true, () => false);
    return queuedBefore ? legacy : sha256(Buffer.from(`${owedTo}\0${o.owedIdentity}`));
  };
  if (o.receiptOnly && o.owedIdentity && o.consoleName) {
    const base = await owedBase();
    const parts = await queueOwedRequest(root, owedTo, o.consoleName, base, text, [], true);
    return { cls: 'escalate', parts: parts.length, requests: parts.map((_, i) => `${base}-${i}`), owedChat: owedTo };
  }
  const { replyViaOutbox } = await import("./poller");
  let cls: MsgClass = "escalate"; let logClass: string = "escalate"; let sent = text; let capState = "ok"; let keys = 0; let queued = 0;
  let unresolved: string[] = []; let timedOut: string[] = [];
  let table: ClassTable | null = null; let groupDest: string | null = null;
  try {
    table = await loadClassTable();
    const row = resolveKind(table, kind);
    cls = row?.class ?? "escalate";
    if (cls !== "silent") {
      const b = routed.briefed ?? briefReply(kind, text, row?.["ref-word"] ?? "PR");
      sent = b.text; keys = b.keys; unresolved = b.unresolved; timedOut = b.timedOut;
    }
    if (cls === "monitor" && /salus/i.test(sent)) cls = "escalate";
    if (cls === "escalate" && row && row.cap !== "none" && sent.length > table!.cap) capState = "over-cap-uncut";
    if (cls === "monitor") await spoolMonitor(root, sent, kind);
    logClass = cls;
  } catch (e) {
    console.error(`[chief-route] routing failed, sending the raw text to the operator: ${e instanceof Error ? e.message : e}`);
    cls = "escalate"; logClass = "escalate-fallback"; sent = text; capState = "ok";
  }
  const requests: string[] = [];
  let askGroup: number | undefined;
  if (cls === "escalate") {
    let parts = replyParts(kind, sent);
    if (owed) {
      const base = await owedBase();
      parts = await queueOwedRequest(root, owedTo, o.consoleName!, base, text, parts, o.receiptOnly ?? false, owedTo !== chatId ? { chat: chatId, group: resolveKind(table, kind)?.group ?? "routed" } : undefined, o.owedIdentity);
      requests.push(...parts.map((_, i) => `${base}-${i}`));
      if (owedTo !== chatId) { askGroup = owedTo; groupDest = `group:${resolveKind(table, kind)?.group}`; }
    }
    if (parts.length > 1) capState = "split";
    if (!owed) {
      let to: ReturnType<typeof kindChat> = { chat: chatId, group: null, state: "n/a" };
      let access: Access | null = null;
      try { access = await loadAccess(); to = kindChat(kind, chatId, `${text}\n${sent}`, { table, access, routes: readRoutes() }); }
      catch (e) { console.error(`[chief-route] kind group not resolved, sending to the addressed chat: ${e instanceof Error ? e.message : e}`); }
      if (to.group) { groupDest = `group:${to.group}`; askGroup = to.chat; }
      else if (to.state === "invalid") groupDest = `operator-fallback:${resolveKind(table, kind)?.group}`;
      const fallback = to.group ? { chat: chatId, group: to.group, console: o.consoleName } : undefined;
      for (const part of parts) await replyViaOutbox(root, to.chat, part, o.consoleName, undefined, undefined, undefined, undefined, true, fallback, kind);
      if (access) await copyToAlerts(root, kind, chatId, sent, { table, access }, `${text}\n${sent}`);
    }
    queued = parts.length;
    if ((kind === "chief-reply" || kind === "chief-ask") && !o.receiptOnly) for (const part of parts) await recordAsk(root, chatId, part, o.consoleName, askGroup);
  }
  if (unresolved.length) await reportUnresolved(root, chatId, unresolved, timedOut, o.consoleName, replyViaOutbox);
  if (o.receiptOnly) return { cls, parts: queued, requests, owedChat: owedTo };
  const dest = cls === "escalate" ? groupDest ?? o.dest : cls === "monitor" ? "monitor" : "none";
  try {
    await mkdir(root, { recursive: true });
    await appendFile(join(root, "route.log"), `${new Date().toISOString()} ${kind ?? "unclassified"} ${logClass} ${dest} ${sent.length} ${keys} ${capState}\n`);
  } catch (e) { console.error(`[chief-route] route log not written: ${e instanceof Error ? e.message : e}`); }
  return { cls, parts: queued, requests, owedChat: owedTo };
}

async function reportUnresolved(root: string, chatId: number, unresolved: string[], timedOut: string[], consoleName: string | undefined, replyViaOutbox: (root: string, chat: number, text: string, consoleName?: string) => Promise<unknown>): Promise<void> {
  const names = (keys: string[]) => keys.slice(0, 10).join(", ") + (keys.length > 10 ? ` and ${keys.length - 10} more` : "");
  const named = names(unresolved);
  const word = unresolved.length > 1 ? "keys" : "key";
  const outOfTime = unresolved.every((k) => timedOut.includes(k));
  const slow = timedOut.length ? ` (the lookup ran out of time for ${names(timedOut)}, the rest failed)` : "";
  const why = outOfTime ? "the title lookup ran out of time on the station" : `the title could not be read from the Jira mirror or the Jira CLI on the station${slow}`;
  const step = outOfTime ? "nothing, unless this report repeats" : "check the Jira mirror sync and the Jira CLI login on the station";
  const text = `A Telegram line went out with ticket ${word} ${named} and no title: ${why}, so the line was sent with the bare ${word}. Blocks: nothing. Do: ${step}`;
  try {
    if (/salus/i.test(text)) { await replyViaOutbox(root, chatId, text, consoleName); return; }
    await spoolMonitor(root, text, "title-unresolved");
  } catch (e) {
    console.error(`[chief-route] title-unresolved report not sent: ${e instanceof Error ? e.message : e}`);
    try {
      await appendFile(join(root, "route.log"), `${new Date().toISOString()} title-unresolved report-failed none ${text.length} ${unresolved.length} ok\n`);
    } catch (e2) { console.error(`[chief-route] route log not written: ${e2 instanceof Error ? e2.message : e2}`); }
  }
}

export type OwedReceipt = { name: string; message: number; request_id: string; request_hash?: string };
export async function owedReceiptSnapshot(root: string, chat: number): Promise<Map<string, OwedReceipt>> {
  const receipts = new Map<string, OwedReceipt>();
  const listed = await readdir(join(root, "consoles", "replies")).catch((e: NodeJS.ErrnoException) => { if (e.code === "ENOENT") return [] as string[]; throw e; });
  for (const f of listed) {
    const m = /^(-?\d+)_(\d+)\.json$/.exec(f);
    if (!m || Number(m[1]) !== chat) continue;
    try {
      const receipt = JSON.parse(await readFile(join(root, "consoles", "replies", f), "utf8"));
      if (typeof receipt?.name === 'string' && typeof receipt.request_id === 'string' && Number(m[2]) > 0) {
        receipts.set(receipt.request_id, { ...receipt, message: Number(m[2]) });
      }
    } catch (e) { console.error(`[chief-route] unread receipt ${f}: ${e}`); }
  }
  return receipts;
}

export async function owedSendReceipt(root: string, chat: number, requestId: string, requestHash: string, snapshot?: () => Promise<Map<string, OwedReceipt>>): Promise<number | null> {
  if (!/^[a-f0-9]{64}-[0-9]+$/.test(requestId)) throw new Error('invalid owed request id');
  const index = join(root, 'consoles', 'owed-receipts', `${chat}_${requestId}.json`);
  let receipt: OwedReceipt | undefined;
  try {
    receipt = JSON.parse(await readFile(index, 'utf8'));
    if (receipt?.request_id !== requestId || typeof receipt.name !== 'string' || !Number.isSafeInteger(receipt.message) || receipt.message <= 0) {
      throw new Error('invalid owed receipt index; reconcile ' + index);
    }
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code !== 'ENOENT') throw e;
    receipt = (await (snapshot ? snapshot() : owedReceiptSnapshot(root, chat))).get(requestId);
  }
  if (!receipt) return null;
  if (receipt.request_hash !== requestHash) throw new Error("owed receipt has a different or missing request hash; reconcile it " + requestId);
  return receipt.message;
}

export async function withOwedOutboxLock<T>(root: string, fn: () => Promise<T>): Promise<T> {
  await mkdir(root, { recursive: true });
  const { dlopen } = await import("bun:ffi");
  const libc = dlopen(process.platform === "darwin" ? "libSystem.B.dylib" : "libc.so.6", { flock: { args: ["i32", "i32"], returns: "i32" } });
  const lock = await open(join(root, "owed-outbox.lock"), "a");
  try {
    const deadline = Date.now() + 30000;
    while (libc.symbols.flock(lock.fd, 6) !== 0) {
      if (Date.now() >= deadline) throw new Error("cannot lock owed outbox");
      await new Promise(r => setTimeout(r, 20));
    }
    return await fn();
  } finally { await lock.close(); libc.close(); }
}

let owedTurn: Promise<unknown> = Promise.resolve();
function queueOwedRequest(root: string, chat: number, name: string, base: string, raw: string, proposed: string[], receiptOnly: boolean, fallback?: { chat: number; group: string }, identity?: string): Promise<string[]> {
  const run = owedTurn.then(async () => {
    const { replyViaOutbox } = await import("./poller");
    return withOwedOutboxLock(root, async () => {
      const plans = join(root, 'consoles', 'owed-requests');
      const planPath = join(plans, base + '.json');
      const requestHash = sha256(Buffer.from(raw));
      let plan: { raw_hash: string; parts: string[] };
      let created = false;
      try { plan = JSON.parse(await readFile(planPath, 'utf8')); }
      catch (e) {
        if ((e as NodeJS.ErrnoException).code !== 'ENOENT') throw e;
        if (receiptOnly) return [];
        created = true;
        plan = { raw_hash: requestHash, parts: proposed };
        await mkdir(plans, { recursive: true });
        if (identity !== undefined) {
          const pinned = await readOwedPin(root, identity);
          if (pinned !== null && pinned !== chat) throw new Error("the owed ask was routed to another chat by a concurrent attempt; retry");
          await mkdir(dirname(owedPinPath(root, identity)), { recursive: true });
          await atomicWrite(owedPinPath(root, identity), JSON.stringify({ chat }));
        }
        try { await atomicWrite(planPath, JSON.stringify(plan)); }
        catch (e) {
          if (identity !== undefined) await rm(owedPinPath(root, identity), { force: true }).catch((c) => console.error(`[chief-route] owed route pin not removed after a failed plan write: ${c instanceof Error ? c.message : c}`));
          throw e;
        }
      }
      if (plan.raw_hash !== requestHash) throw new Error('owed content changed; reconcile its original request');
      if (!Array.isArray(plan.parts) || !plan.parts.length || !plan.parts.every(p => typeof p === 'string')) throw new Error('invalid owed parts plan; reconcile ' + planPath);
      if (receiptOnly) return plan.parts;
      if (!created && identity !== undefined && await readOwedPin(root, identity) === null) {
        await mkdir(dirname(owedPinPath(root, identity)), { recursive: true });
        await atomicWrite(owedPinPath(root, identity), JSON.stringify({ chat }));
      }
      const file = join(root, "sessions", chat < 0 ? `group_${chat}` : "__chat__", "outbox.jsonl");
      const queued = (await readFile(file, "utf8").catch((e: NodeJS.ErrnoException) => { if (e.code === "ENOENT") return ""; throw e; })).split("\n")
        .map(line => { try { return JSON.parse(line); } catch { return null; } });
      let snapshot: Promise<Map<string, OwedReceipt>> | undefined;
      for (const [i, text] of plan.parts.entries()) {
        const requestId = `${base}-${i}`;
        const row = queued.find(row => row?.request_id === requestId);
        if (row && row.request_hash !== requestHash) throw new Error("owed content changed; reconcile its original request");
        if (!row && await owedSendReceipt(root, chat, requestId, requestHash, () => (snapshot ??= owedReceiptSnapshot(root, chat))) === null) {
          await replyViaOutbox(root, chat, text, name, undefined, undefined, requestId, requestHash, true, fallback ? { ...fallback, console: name } : undefined);
        }
      }
      return plan.parts;
    });
  });
  owedTurn = run.catch(() => {});
  return run;
}

export async function latestReceiptId(root: string, chat: number, name: string): Promise<number> {
  let best = 0;
  for (const f of await readdir(join(root, "consoles", "replies")).catch(() => [] as string[])) {
    const m = /^(-?\d+)_(\d+)\.json$/.exec(f);
    if (m && Number(m[1]) === chat && Number(m[2]) > best && await consoleReplyTarget(root, chat, Number(m[2])) === name) best = Number(m[2]);
  }
  return best;
}

async function receiptIdsAfter(root: string, chat: number, name: string, afterId: number): Promise<number[]> {
  const ids: number[] = [];
  for (const f of await readdir(join(root, "consoles", "replies")).catch(() => [] as string[])) {
    const m = /^(-?\d+)_(\d+)\.json$/.exec(f);
    if (m && Number(m[1]) === chat && Number(m[2]) > afterId && await consoleReplyTarget(root, chat, Number(m[2])) === name) ids.push(Number(m[2]));
  }
  return ids.sort((a, b) => a - b);
}

export async function awaitSendReceipts(root: string, chat: number, name: string, afterId: number, count: number, waitSec: number): Promise<number[]> {
  const deadline = Date.now() + waitSec * 1000;
  for (;;) {
    const ids = await receiptIdsAfter(root, chat, name, afterId);
    if (ids.length >= count || Date.now() >= deadline) return ids;
    await new Promise(r => setTimeout(r, 200));
  }
}

export async function awaitOwedReceipts(root: string, chat: number, requestHash: string, requests: string[], waitSec: number): Promise<number[]> {
  const deadline = Date.now() + waitSec * 1000;
  for (;;) {
    let snapshot: Promise<Map<string, OwedReceipt>> | undefined;
    const ids = (await Promise.all(requests.map(id => owedSendReceipt(root, chat, id, requestHash, () => (snapshot ??= owedReceiptSnapshot(root, chat)))))).filter((id): id is number => id !== null);
    if (ids.length === requests.length || Date.now() >= deadline) return ids;
    await new Promise(r => setTimeout(r, 200));
  }
}

export async function writeOwedReceipt(doc: string, key: string, messageId: number, chat: number): Promise<void> {
  const cur = await readFile(doc, "utf8");
  await appendFile(doc, `${cur === "" || cur.endsWith("\n") ? "" : "\n"}- ${hhmm()} DELIVERED ${key} msg=${messageId} chat=${chat}\n`);
}

const VERB_FLAGS: Record<string, { valued: string[]; bare: string[] }> = {
  "closure-pack": { valued: ["--specs"], bare: ["--writer", "--after-check", "--restore"] },
  "round-override": { valued: ["--findings", "--why", "--chief", "--decision", "--quote", "--specs"], bare: [] },
  "round-critical": { valued: ["--finding", "--decision", "--quote", "--round", "--specs"], bare: ["--no-round", "--restores", "--closure"] },
  "round-reset": { valued: ["--decision", "--quote", "--specs"], bare: [] },
  "round-reclass": { valued: ["--round", "--why", "--chief", "--specs"], bare: [] },
  "round-extension": { valued: ["--findings", "--decision", "--quote", "--why", "--chief", "--specs"], bare: [] },
  "round-micro": { valued: ["--finding", "--why", "--chief", "--specs"], bare: [] },
  "round-repin": { valued: ["--size", "--decision", "--quote", "--specs"], bare: [] },
  "round-key": { valued: ["--specs"], bare: ["--mint", "--inventory", "--status"] },
  "fold-list": { valued: ["--spec", "--specs"], bare: [] },
};
export function verbArgs(args: string[], valued: string[], bare: string[], positionals: number): { opts: Record<string, string>; on: Set<string>; pos: string[] } | null {
  const opts: Record<string, string> = {}; const on = new Set<string>(); const pos: string[] = [];
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (valued.includes(a) && i + 1 < args.length && opts[a] === undefined) opts[a] = args[++i];
    else if (bare.includes(a) && !on.has(a)) on.add(a);
    else pos.push(a);
  }
  return pos.length === positionals ? { opts, on, pos } : null;
}

function roundStatusArgs(args: string[]): { key: string | null; specs: string; json: boolean } | null {
  const rest = [...args]; let specs: string | undefined; let json = false; let all = false; const words: string[] = [];
  while (rest.length) {
    const a = rest.shift()!;
    if (a === "--specs" && rest.length && specs === undefined) specs = rest.shift()!;
    else if (a === "--json" && !json) json = true;
    else if (a === "--all" && !all) all = true;
    else words.push(a);
  }
  if (all) return words.length === 0 && specs !== undefined && json ? { key: null, specs, json } : null;
  if (words.length !== 1 || !KEY_FOLDER.test(words[0])) return null;
  const root = specs ?? specsRootOf(process.cwd());
  return root ? { key: words[0], specs: root, json } : null;
}

if (import.meta.main) {
  const [verb, ...args] = process.argv.slice(2);
  const sign = verb === "send-file" && args[0] === "--sign" ? (args.shift(), true) : false;
  const byRequest = verb === "send-file" && args[0] === "--by-request" && args.length >= 4 ? args.splice(0, 2)[1] : undefined;
  const sendKind = verb === "send-file" && sign && args[0] === "--kind" && args.length >= 4 && KIND_RE.test(args[1]) ? args.splice(0, 2)[1] : undefined;
  if (verb === "capped-fold" && args.includes("--keys")) {
    try {
      if (args.includes("--key")) throw new Error("capped-fold: use exactly one of --key and --keys");
      const flags = ["--keys", "--spec", "--plan", "--spec-return", "--plan-return"];
      const parsed = verbArgs(args, flags, [], 0);
      if (!parsed || args.length !== 10 || flags.some(f => !parsed.opts[f] || parsed.opts[f].startsWith("--"))) throw new Error("capped-fold: requires exactly --keys, --spec, --plan, --spec-return and --plan-return, each once");
      console.log(JSON.stringify(await cappedFoldLedger({ keys: parsed.opts["--keys"].split(","), spec: parsed.opts["--spec"], plan: parsed.opts["--plan"],
        specReturn: parsed.opts["--spec-return"], planReturn: parsed.opts["--plan-return"] })));
    } catch (e) { console.error(`capped-fold: ${e instanceof Error ? e.message : e}`); process.exit(1); }
  } else if (verb === "capped-fold") {
    try {
      const flags = ["--key", "--spec", "--plan", "--spec-return", "--plan-return"];
      const parsed = verbArgs(args, flags, [], 0);
      if (!parsed || args.length !== 10 || flags.some(f => !parsed.opts[f] || parsed.opts[f].startsWith("--"))) throw new Error("capped-fold: requires exactly --key, --spec, --plan, --spec-return and --plan-return, each once");
      console.log(JSON.stringify(await cappedFold({ key: parsed.opts["--key"], spec: parsed.opts["--spec"], plan: parsed.opts["--plan"],
        specReturn: parsed.opts["--spec-return"], planReturn: parsed.opts["--plan-return"] })));
    } catch (e) { console.error(`capped-fold: ${e instanceof Error ? e.message : e}`); process.exit(1); }
  } else if (verb === "sign-shape") {
    const a = verbArgs(args, ["--plan"], ["--lint"], 1);
    if (!a || (a.opts["--plan"] !== undefined && a.opts["--plan"].startsWith("--"))) { console.error("usage: bun chief-route.ts sign-shape <spec> [--plan <plan>] [--lint]"); process.exit(2); }
    let problems: string[];
    try {
      problems = signShapeProblems(a.pos[0], await readFile(a.pos[0], "utf8"), true);
      if (a.opts["--plan"] !== undefined) problems.push(...signShapeProblems(a.opts["--plan"], await readFile(a.opts["--plan"], "utf8"), false));
      if (a.on.has("--lint")) {
        const plan = a.opts["--plan"] === undefined ? null : resolve(a.opts["--plan"]);
        problems.push(...lintLines(traceLint(resolve(a.pos[0]), plan)).map(l => `minerva-trace-lint: ${l}`));
      }
    } catch (e) { console.error(`sign-shape: ${e instanceof Error ? e.message : e}`); process.exit(2); }
    for (const p of problems) console.log(`SIGN-SHAPE REFUSED: ${p}`);
    if (problems.length) process.exit(3);
    console.log("SIGN-SHAPE OK");
  } else if (verb === "kind-groups" && (args.length === 0 || (args.length === 1 && args[0] === "--json"))) {
    const access = await loadAccess(); const routes = readRoutes();
    const rows = routeRows(access, routes, operatorChatId(access));
    console.log(args.length ? JSON.stringify(rows) : showText(rows, routes));
  } else if (verb === "register" && args.length === 3) {
    await registerConsole(args[0], args[1], args[2]);
  } else if (verb === "announce" && args.length === 1) {
    await announceConsole(args[0]);
  } else if (verb === "t3-register" && args.length === 2) {
    try { await registerT3Chief(defaultRoot(), args[0], args[1]); console.log(`registered T3 chief ${args[0]}`); }
    catch (e) { console.error(`[chief-route] ${e instanceof Error ? e.message : e}`); process.exit(1); }
  } else if (verb === "t3-unregister" && args.length === 1) {
    try { await unregisterT3Chief(defaultRoot(), args[0]); console.log(`unregistered T3 chief ${args[0]}`); }
    catch (e) { console.error(`[chief-route] ${e instanceof Error ? e.message : e}`); process.exit(1); }
  } else if (verb === "send-file" && args.length >= 2 && Number.isSafeInteger(Number(args[0])) && Number(args[0]) !== 0) {
    try {
      if (sign) await readbackGate();
      const queued = await queueFileRouted(defaultRoot(), Number(args[0]), args[1], args.slice(2).join(" ") || undefined, byRequest, sign, sendKind);
      console.log(`queued ${queued.path}`);
      if (queued.group) console.log(`sent to the ${queued.group} group`);
    }
    catch (e) { console.error(`[chief-route] send-file refused: ${e instanceof Error ? e.message : e}`); process.exit(1); }
  } else if (verb === "marker-parse" && args.length === 1) {
    try { console.log(JSON.stringify(parseClosureMarker(args[0]))); }
    catch (e) { console.error(e instanceof Error ? e.message : e); process.exit(1); }
  } else if (verb === "critic-round-check" && args.length === 2) {
    try { await sealRound(args[0], args[1]); }
    catch (e) { console.error(e instanceof Error ? e.message : e); process.exit(1); }
  } else if (verb === "ledger-verify" && verbArgs(args, ["--spec"], ["--sign"], 1)) {
    const a = verbArgs(args, ["--spec"], ["--sign"], 1)!;
    try { const r = await ledgerVerify(a.pos[0], { spec: a.opts["--spec"], sign: a.on.has("--sign") }); console.log(`${r.key} ${r.kind} round ${r.round} ${r.mode}`); }
    catch (e) { console.error(e instanceof Error ? e.message : e); process.exit(1); }
  } else if (verb === "round-key" && verbArgs(args, VERB_FLAGS[verb].valued, VERB_FLAGS[verb].bare, 0)?.on.size === 1) {
    const a = verbArgs(args, VERB_FLAGS[verb].valued, VERB_FLAGS[verb].bare, 0)!;
    try {
      const specs = a.opts["--specs"];
      if (a.on.has("--mint")) {
        if (specs !== undefined) throw new Error("round-key: --mint takes no specs root");
        console.log(await roundKeyMint());
      } else {
        if (specs === undefined) throw new Error("round-key: pass --specs <specs root>");
        console.log(a.on.has("--inventory") ? await roundInventory(specs) : JSON.stringify(await roundKeyStatus(specs)));
      }
    } catch (e) { console.error(e instanceof Error ? e.message : e); process.exit(1); }
  } else if (["closure-pack", "round-override", "round-critical", "round-reset", "round-reclass", "round-extension", "round-micro", "round-repin", "fold-list"].includes(verb ?? "") && verbArgs(args, VERB_FLAGS[verb!].valued, VERB_FLAGS[verb!].bare, verb === "fold-list" ? 0 : verb === "closure-pack" ? 2 : 1)) {
    const f = VERB_FLAGS[verb!]; const a = verbArgs(args, f.valued, f.bare, verb === "fold-list" ? 0 : verb === "closure-pack" ? 2 : 1)!;
    const need = (flag: string) => { const v = a.opts[flag]; if (v === undefined) throw new Error(`${verb}: ${flag} is required`); return v; };
    try {
      if (verb === "fold-list") { for (const l of await foldList(need("--spec"), a.opts["--specs"])) console.log(l); }
      else {
        const key = a.pos[0]; if (!KEY_FOLDER.test(key)) throw new Error(`${verb}: '${key}' is not a ticket key`);
        const given = a.opts["--specs"] ?? specsRootOf(process.cwd()); if (!given) throw new Error(`${verb}: pass --specs <specs root>`);
        const specs = await realpath(given);
        if (verb === "closure-pack") {
          if (a.pos[1] !== "spec" && a.pos[1] !== "plan") throw new Error("closure-pack: the kind is spec or plan");
          if (a.on.size > 1) throw new Error("closure-pack: use only one of --writer, --after-check or --restore");
          process.stdout.write(await closurePack(specs, key, a.pos[1], [...a.on][0]));
        }
        else if (verb === "round-override") await roundOverride(specs, key, { findings: need("--findings").split(",").map(s => s.trim()).filter(Boolean), why: need("--why"), chief: need("--chief"), decision: need("--decision"), quote: need("--quote") });
        else if (verb === "round-micro") console.log(await roundMicro(specs, key, { finding: need("--finding"), why: need("--why"), chief: need("--chief") }));
        else if (verb === "round-repin") console.log(await roundRepin(specs, key, { size: need("--size"), decision: need("--decision"), quote: need("--quote") }));
        else if (verb === "round-reclass") console.log(await roundReclass(specs, key, { round: need("--round"), why: need("--why"), chief: need("--chief") }));
        else if (verb === "round-extension") console.log(await roundExtension(specs, key, { findings: need("--findings").split(",").map(s => s.trim()).filter(Boolean), decision: need("--decision"), quote: need("--quote"), why: need("--why"), chief: need("--chief") }));
        else if (verb === "round-critical") await roundCritical(specs, key, { finding: a.on.has("--closure") ? a.opts["--finding"] ?? "" : need("--finding"), decision: need("--decision"), quote: need("--quote"), noRound: a.on.has("--no-round"), restores: a.on.has("--restores"), round: a.opts["--round"], closure: a.on.has("--closure") });
        else await roundReset(specs, key, { decision: need("--decision"), quote: need("--quote") });
      }
    } catch (e) { console.error(e instanceof Error ? e.message : e); process.exit(1); }
  } else if (verb === "round-status" && roundStatusArgs(args)) {
    const a = roundStatusArgs(args)!;
    try {
      const specs = await realpath(a.specs);
      if (a.key === null) {
        const manifest = await readManifest(specs);
        const keys = new Set([...Object.keys(manifest.keys), ...(await listDir(ledgerDirOf(specs))).flatMap(n => { const key = ledgerKeyOfFile(n); return key !== null ? [key] : []; })]);
        const out: Record<string, RoundStatus | { key: string; error: string }> = {}; const sig = readSignatures();
        for (const key of [...keys].sort()) out[key] = await roundStatus(specs, key, sig).catch((e: Error) => ({ key, error: e.message }));
        console.log(JSON.stringify({ cap: CRITIC_ROUND_CAP, classes: OPERATOR_CRITICAL_CLASSES, keys: out }));
      } else {
        const s = await roundStatus(specs, a.key); const { unsealed, unread } = await unsealedRounds(specs, a.key);
        const head = `${s.key} spec=${s.spec} plan=${s.plan} writer=${s.writer} next=${s.next} cap=${s.cap ?? s.cap_source}: ${s.why}${s.invalid.length ? `; invalid: ${s.invalid.join(", ")}` : ""}`;
        console.log(a.json ? JSON.stringify({ ...s, unsealed, unread }) : [head, capLine(a.key, await loadLedger(specs, a.key)), `micro: ${s.micro}`, ...(s.changed_since_seal ?? []).map(p => `changed-since-seal: ${p}`), ...unsealed.map(u => `unsealed: ${u.file}; seal it: ${u.command}`), ...unread.map(u => `unsealed-unread: ${u}`), ...await restoreCheckBlocks(specs, a.key)].join("\n"));
      }
    } catch (e) { console.error(e instanceof Error ? e.message : e); process.exit(1); }
  } else if (verb === "round-seed" && args.length === 2 && args[0] === "--all") {
    try {
      const { keys, skipped } = await roundSeed(args[1]);
      for (const [key, n] of Object.entries(keys)) console.log(`seeded ${key} spec=${n.spec} plan=${n.plan}`);
      for (const s of skipped) console.log(`skipped ${s}`);
    } catch (e) { console.error(e instanceof Error ? e.message : e); process.exit(1); }
  } else {
    const flags: { chief?: string; satellite?: string; kind?: string; owed?: string; doc?: string } = {};
    if (verb === "reply" || verb === "receipt") while (args.length >= 2 && (args[0] === "--chief" || args[0] === "--satellite" || args[0] === "--kind" || args[0] === "--owed" || args[0] === "--doc")) flags[args.shift()!.slice(2) as keyof typeof flags] = args.shift()!;
    const owedOk = (flags.owed === undefined && flags.doc === undefined) || (/^[A-Za-z0-9_.-]+$/.test(flags.owed ?? "") && isAbsolute(flags.doc ?? "") && await stat(flags.doc!).then(s => s.isFile(), () => false));
    const name = flags.chief ?? (verb === "reply" ? await currentConsoleName(defaultRoot()) : undefined);
    const satellite = flags.satellite;
    const [chat, ...rest] = args;
    const chatId = chat === "operator" ? (operatorChatId(await loadAccess()) ?? NaN) : Number(chat);
    if ((verb === "reply" || (verb === "receipt" && flags.owed !== undefined && satellite === undefined)) && Number.isSafeInteger(chatId) && chatId !== 0 && rest.length && owedOk && (flags.owed === undefined || name) && (!name || consoleInboxPath(defaultRoot(), name)) && (satellite === undefined || SATELLITE_ID.test(satellite))) {
      const owedIdentity = flags.owed === undefined ? undefined : `${await realpath(dirname(flags.doc!))}\0${flags.owed}`;
      const { cls, parts, requests, owedChat: sentTo } = await routeReply(defaultRoot(), chatId, rest.join(" "), { kind: flags.kind, consoleName: name, dest: chat === "operator" ? "operator" : `chat:${chatId}`, owedIdentity, legacyIdentity: flags.owed === undefined ? undefined : `${flags.doc}\0${flags.owed}`, receiptOnly: verb === 'receipt' });
      console.log(cls);
      if (flags.owed !== undefined) {
        if (cls !== "escalate") { console.error(`[chief-route] owed item ${flags.owed}: the text was class ${cls}, not sent to Telegram, so there is no receipt`); process.exit(1); }
        const ids = await awaitOwedReceipts(defaultRoot(), sentTo, sha256(Buffer.from(rest.join(" "))), requests,Math.max(0, Number(process.env.CHIEF_ROUTE_RECEIPT_WAIT_SEC ?? "30")));
        if (!parts || ids.length < parts) { console.error(`[chief-route] owed item ${flags.owed}: pending; ${ids.length} of ${parts} frozen parts got a send receipt, no send receipt for the rest; nothing marked delivered`); process.exit(1); }
        const id = ids[ids.length - 1];
        await writeOwedReceipt(flags.doc!, flags.owed, id, sentTo);
        console.log(`delivered msg=${id}`);
      }
      if (satellite !== undefined && cls !== "silent") {
        try { await speakOnSatellite(satellite, rest.join(" ")); }
        catch (e) { console.error(`[chief-route] queued the Telegram reply but could not speak on ${satellite}: ${e instanceof Error ? e.message : e}`); process.exit(1); }
      }
    } else {
      console.error("usage: bun chief-route.ts reply [--chief <name>] [--satellite <assist_satellite.id>] [--kind <kind>] [--owed <key> --doc <absolute chief doc>] <chat_id | operator> <text> | send-file [--sign [--kind <kind>] | --by-request <the operator's request>] <chat_id> <path> [caption] | critic-round-check <verdict-file> <file-the-critic-read> | round-seed --all <specs root> | ledger-verify <verdict-file> [--spec <spec>] [--sign] | closure-pack <KEY> <spec|plan> [--specs <root>] [--writer|--after-check|--restore] | marker-parse <line> | round-override <KEY> --findings <id,...> --why <line> --chief <session> --decision <d> --quote <words> [--specs <root>] | round-reclass <KEY> --round <spec|plan>:<round> --why <line> --chief <session> [--specs <root>] |round-critical <KEY> --finding <id[,id...]> --decision <d> --quote <words> [--restores] [--round <kind>:<n>] [--no-round] [--specs <root>] | round-critical <KEY> --decision <d> --quote <words> --closure [--finding <spec|plan>:<id>[,...]] [--round <spec|plan>:<n>] [--specs <root>] | round-reset <KEY> --decision <d> --quote <words> [--specs <root>] | round-extension <KEY> --findings <id,...> --decision <d> --quote <words> --why <line> --chief <session> [--specs <root>] | round-micro <KEY> --finding <spec|plan>:<id> --why <line> --chief <session> [--specs <root>] | round-repin <KEY> --size <S|M|L|XL|none|legacy> --decision <d> --quote <words> [--specs <root>] | round-key (--mint | --inventory --specs <root> | --status --specs <root>) | fold-list --spec <spec> [--specs <root>] | sign-shape <spec> [--plan <plan>] [--lint] | round-status <KEY> [--specs <root>] [--json] | round-status --all --specs <root> --json | kind-groups [--json] | register <inbox> <bucket> <project> | announce <inbox> | t3-register <name> <T3 threadId> | t3-unregister <name>");
      process.exit(1);
    }
  }
}
