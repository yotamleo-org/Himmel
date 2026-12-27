import { createHash } from "node:crypto";
import { existsSync, readFileSync, realpathSync } from "node:fs";
import { join } from "node:path";
import { readLedger } from "../config-ui/board";
import { acquireLock } from "../config-ui/lock";
import { bucketOf, isOpen, parseIssue } from "../config-ui/roadmap";
import { readActiveChief } from "../config-ui/shift";
import { liveRows, operatorItems } from "../config-ui/status-asks";
import { jiraMirrorDir } from "../config-ui/tracker-sources";
import { redact } from "../himmelctl/lib/redact.js";
import { atomicWrite, defaultRoot } from "./bus";
import { owedSendReceipt, routeReply } from "./chief-route";
import { loadAccess, operatorChatId } from "./gate";

const hash = (s: string) => createHash("sha256").update(s).digest("hex");
type Batch = { sources: string[]; text: string; chat: number; thread: string };
type State = { delivered: string[]; pending?: Batch };

function message(steps: string[]): string {
  const lines = ["Needs you"];
  for (const [i, step] of steps.entries()) {
    const line = redact(step).replace(/\s+/g, " ").replace(/\b[A-Z][A-Z0-9]*-\d+\b/g, "").trim();
    if (!line || lines.join("\n").length + line.length > 3000) {
      lines.push(`See Needs you on Status for ${steps.length - i} more.`);
      break;
    }
    lines.push(`${i + 1}. ${line}`);
  }
  return lines.join("\n");
}

export async function operatorDigest(bucket: string) {
  const chief = readActiveChief(process.env);
  if (!chief?.threadId || !existsSync(join(bucket, "owed.jsonl"))) return;
  const root = defaultRoot();
  const scope = hash(realpathSync(bucket));
  const file = join(root, "consoles", `operator-digest-${scope}.json`);
  const lock = acquireLock(file + ".lock");
  if ("busy" in lock) return;
  try {
    const state: State = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : { delivered: [] };
    const ledger = readLedger(bucket);
    if (ledger.damaged) throw new Error("Cannot read the complete owed ledger");
    const { rows } = liveRows(ledger.rows, (key) => {
      const path = join(jiraMirrorDir(process.env), key + ".md");
      if (!existsSync(path)) return false;
      const issue = parseIssue(readFileSync(path, "utf8"), key.split("-")[0]);
      return !issue || !isOpen(bucketOf(issue));
    });
    const mine = new Set(rows.filter((r) => "chief" in r && (r.chief === chief.id || (chief.doc && r.chief === chief.doc))).map((r) => r.id));
    const { ready } = operatorItems(rows, null, () => undefined);
    const asks = ready.filter((a) => mine.has(a.id));
    if (!state.pending) {
      const fresh = asks.filter((a) => !state.delivered.includes(a.id));
      if (!fresh.length) return;
      const chat = operatorChatId(await loadAccess());
      if (!chat) throw new Error("No operator destination");
      state.pending = { sources: fresh.map((a) => a.id), text: message(fresh.map((a) => a.todo)), chat, thread: chief.threadId };
      await atomicWrite(file, JSON.stringify(state));
    }
    const batch = state.pending;
    const valid = batch.thread === chief.threadId && batch.chat === operatorChatId(await loadAccess())
      && batch.sources.every((id) => asks.some((a) => a.id === id));
    const result = await routeReply(root, batch.chat, batch.text, {
      kind: "chief-ask", consoleName: batch.thread, dest: "operator", receiptOnly: !valid,
      owedIdentity: hash(JSON.stringify([scope, batch.sources])),
    });
    if (result.requests.length) {
      for (const id of result.requests) {
        if (!await owedSendReceipt(root, result.owedChat, id, hash(batch.text))) return;
      }
      state.delivered.push(...batch.sources);
    } else if (valid) throw new Error("Digest did not enter the outbox");
    delete state.pending;
    await atomicWrite(file, JSON.stringify(state));
  } finally { lock.release(); }
}

if (import.meta.main) await operatorDigest(process.argv[2]);
