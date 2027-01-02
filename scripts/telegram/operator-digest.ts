import { createHash } from "node:crypto";
import { existsSync, readFileSync, realpathSync } from "node:fs";
import { join } from "node:path";
import { readLedger } from "../config-ui/board";
import { acquireLock } from "../config-ui/lock";
import { bucketOf, isOpen, parseIssue } from "../config-ui/roadmap";
import { readActiveChief } from "../config-ui/agui/fleet";
import { liveRows, operatorItems } from "../config-ui/status-asks";
import { readDbFacts } from "../config-ui/status-db";
import { noPaths } from "../config-ui/status-reader";
import { needsOf } from "../config-ui/status-work";
import { jiraMirrorDir } from "../config-ui/tracker-sources";
import { redact } from "../himmelctl/lib/redact.js";
import { resolveRoot } from "../state/db.mjs";
import { needRows } from "../state/import-work.mjs";
import { atomicWrite, defaultRoot } from "./bus";
import { owedSendReceipt, routeReply, sentLedgerPath } from "./chief-route";
import { loadAccess, operatorChatId } from "./gate";
import { notePath } from "./needs-you";

const hash = (s: string) => createHash("sha256").update(s).digest("hex");
type Batch = { sources: string[]; text: string; chat: number; thread: string; rounds?: number[] };
type State = { delivered: string[]; sent?: Record<string, { last: number; count: number }>; pending?: Batch };
const DAY = 86_400_000;
const WAIT_DAYS = [1, 2, 4, 7];

function digestLine(step: string): string {
  const project = process.env.JIRA_PROJECT_KEY || "HIMMEL";
  return redact(step).replace(/\b([A-Z][A-Z0-9]*)-\d+\b/g, (key, prefix) => prefix === project ? "" : key)
    .replace(/\s+/g, " ").trim();
}

function message(fresh: string[], open: string[]): string {
  const lines = ["Needs you"];
  const steps = [...fresh, ...open];
  for (const [i, line] of steps.entries()) {
    if (lines.join("\n").length + line.length > 2900) {
      lines.push(`See Needs you on Status for ${steps.length - i} more.`);
      break;
    }
    if (i === fresh.length) lines.push("Still open");
    lines.push(`${i + 1}. ${line}`);
  }
  return lines.join("\n");
}

function linesOf(file: string): any[] {
  let lines: string[] = [];
  try { lines = readFileSync(file, "utf8").split("\n"); } catch {}
  return lines.flatMap((line) => { try { return [JSON.parse(line) ?? {}]; } catch { return []; } });
}

export function sentAlone(root: string): (no: string, title: string) => boolean {
  const noted = linesOf(notePath(root)).map((r) => ({ no: r.no, at: r.at, title: needRows(`## Now\n${r.no}. ${r.text}`)[0]?.data.text }));
  const arrived = linesOf(sentLedgerPath(root)).filter((r) => r.kind === "chief-ask")
    .map((r) => ({ no: /Needs you ?(\w*):/.exec(String(r.text))?.[1], at: Date.parse(r.at) }));
  return (no, title) => {
    const note = title ? noted.findLast((r) => r.no === no && r.title === title) : undefined;
    return !!note && arrived.some((r) => r.no === no && r.at >= note.at);
  };
}

function closedTicket(key: string): boolean {
  try {
    const path = join(jiraMirrorDir(process.env), key + ".md");
    const issue = parseIssue(readFileSync(path, "utf8"), key.split("-")[0]);
    return !!issue && !isOpen(bucketOf(issue));
  } catch { return false; }
}

function importedNeeds() {
  const { dbPath } = resolveRoot();
  if (!existsSync(dbPath)) return null;
  const { rows } = readDbFacts(process.env);
  if (!rows.some((r) => r.type === "list" && r.body.text === "needs" && r.body.written)) return null;
  const titles = new Map(rows.map((r) => [r.id, String(r.body.text ?? "")]));
  const asks = needsOf(rows, redact, noPaths).filter((a) => a.now).map((a) => ({ id: a.id, todo: a.text, no: a.no ?? "", title: titles.get(a.id) ?? "", was: [] as string[] }));
  return { dbPath, asks };
}

function ledgerSteps(bucket: string) {
  const ledger = readLedger(bucket);
  if (ledger.damaged) throw new Error("Cannot read the complete owed ledger");
  const { rows } = liveRows(ledger.rows, closedTicket);
  const was = new Map(rows.map((r) => [r.id, r.was]));
  const { ready } = operatorItems(rows, null, () => undefined);
  return ready.map((a) => ({ id: a.id, todo: a.todo, no: "", title: "", was: was.get(a.id)! }));
}

type Ask = { id: string; todo: string; no: string; title: string; was: string[] };
function dueSteps(state: State, asks: Ask[], alone: (no: string, title: string) => boolean) {
  state.delivered.push(...asks.filter((a) => alone(a.no, a.title) && !state.delivered.includes(a.id)).map((a) => a.id));
  const delivered = new Set(state.delivered);
  const now = Date.now(), before = state.sent ?? {};
  const sent: NonNullable<State["sent"]> = {};
  for (const a of asks) {
    const ids = [a.id, ...a.was], known = ids.find((id) => before[id]);
    if (known) sent[a.id] = before[known];
    else if (ids.some((id) => delivered.has(id))) sent[a.id] = { last: now, count: 1 };
  }
  state.sent = sent;
  const due = (s: { last: number; count: number }) => now - s.last >= WAIT_DAYS[Math.min(s.count, WAIT_DAYS.length) - 1] * DAY;
  const steps = asks.map((a) => ({ id: a.id, todo: digestLine(a.todo) })).filter((a) => a.todo);
  return { fresh: steps.filter((a) => !sent[a.id]), open: steps.filter((a) => sent[a.id] && due(sent[a.id])) };
}

export async function operatorDigest(bucket: string) {
  const chief = readActiveChief(process.env);
  if (!chief?.threadId || !existsSync(bucket)) return;
  const root = defaultRoot();
  const list = importedNeeds();
  const scope = hash(realpathSync(list?.dbPath ?? bucket));
  const file = join(root, "consoles", `operator-digest-${scope}.json`);
  const lock = acquireLock(file + ".lock");
  if ("busy" in lock) return;
  try {
    const state: State = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : { delivered: [] };
    const asks = list?.asks ?? ledgerSteps(bucket);
    if (!state.pending) {
      const alone = sentAlone(root), saved = JSON.stringify(state);
      const { fresh, open } = dueSteps(state, asks, alone);
      if (JSON.stringify(state) !== saved) await atomicWrite(file, JSON.stringify(state));
      const batch = [...fresh, ...open];
      if (!batch.length) return;
      const chat = operatorChatId(await loadAccess());
      if (!chat) throw new Error("No operator destination");
      state.pending = { sources: batch.map((a) => a.id), text: message(fresh.map((a) => a.todo), open.map((a) => a.todo)), chat, thread: chief.threadId,
        ...(open.length ? { rounds: batch.map((a) => state.sent?.[a.id]?.count ?? 0) } : {}) };
      await atomicWrite(file, JSON.stringify(state));
    }
    const batch = state.pending;
    const valid = batch.thread === chief.threadId && batch.chat === operatorChatId(await loadAccess())
      && batch.sources.every((id) => asks.some((a) => a.id === id));
    const result = await routeReply(root, batch.chat, batch.text, {
      kind: "chief-ask", consoleName: batch.thread, dest: "operator", receiptOnly: !valid,
      owedIdentity: hash(JSON.stringify(batch.rounds ? [scope, batch.sources, batch.rounds] : [scope, batch.sources])),
    });
    if (result.requests.length) {
      for (const id of result.requests) {
        if (!await owedSendReceipt(root, result.owedChat, id, hash(batch.text))) return;
      }
      const sent = state.sent ??= {};
      for (const id of batch.sources) {
        if (!state.delivered.includes(id)) state.delivered.push(id);
        sent[id] = { last: Date.now(), count: (sent[id]?.count ?? 0) + 1 };
      }
    } else if (valid) throw new Error("Digest did not enter the outbox");
    delete state.pending;
    await atomicWrite(file, JSON.stringify(state));
  } finally { lock.release(); }
}

if (import.meta.main) await operatorDigest(process.argv[2]);
