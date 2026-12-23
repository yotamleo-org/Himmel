// What waits for the operator, one line for each ticket, in plain words. Run as a program it prints the questions that the Shift page finds
// outside the owed ledger: that read takes seconds without a pause, so the server runs it as a child.
import { ledgerItems, readOwed, type LedgerRow, type OwedItem } from "./board";
import type { Ask } from "./status-types";

const LEDGER = "owed ledger";
const KEY = String.raw`[A-Z][A-Z0-9]*-\d+`, DATE = String.raw`(\d{4}-\d{2}-\d{2})`;
const HEADS = [new RegExp(`^${KEY}(?: PR #\\d+| proof after merged PR #\\d+)?: `), /^Proof: /];
const TAILS = [new RegExp(`:? owed (?:→|->) \\w+(?: by ${DATE})?$`), new RegExp(`[,;] (?:due|by) ${DATE}$`), / \(overdue\)$/];

/** A ledger line without its ticket, pull request and bookkeeping words, and the day it is due. */
export function plainNeed(line: string): { text: string; due?: string } {
  let text = line.trim(), due: string | undefined;
  for (let was = ""; was !== text;) {
    was = text;
    for (const head of HEADS) text = text.replace(head, "");
    for (const tail of TAILS) text = text.replace(tail, (_all, day) => { if (typeof day === "string") due ??= day; return ""; });
  }
  return { text: text.charAt(0).toUpperCase() + text.slice(1), ...(due ? { due } : {}) };
}

/** A notify row says that another row was told to someone. Its source decides: closed drops it, open stands in for it. */
function sourcesOf(rows: LedgerRow[]): LedgerRow[] {
  const open = new Map(rows.map((r) => [r.id, r])), out = new Map<string, LedgerRow>();
  for (const { id } of ledgerItems(rows).filter((i) => i.actor === "operator")) {
    const row = open.get(id)!, from = row.action === "notify" && typeof row.source_id === "string" ? row.source_id : null;
    if (from === null) { out.set(id, row); continue; }
    const source = open.get(from);
    if (source) out.set(from, source);
    else if (new RegExp(`^${KEY}$`).test(from)) out.set(from, { ...row, key: from });
  }
  return [...out.values()];
}

function questionText(i: OwedItem): string {
  const findings = [...new Set([...i.ctx.matchAll(/(\S+ \([\w-]+\)) in \w+ round \d+/g)].map((m) => m[1]))];
  if (i.source === "operator-critical finding" && findings.length) return `Rule on ${findings.length === 1 ? "one open review finding" : `${findings.length} open review findings`}: ${findings.join(", ")}`;
  return plainNeed(i.key ? i.ctx : i.title).text;
}

export function asksOf(rows: LedgerRow[], questions: OwedItem[], titleOf: (key: string) => string | undefined): Ask[] {
  const needs = [
    ...sourcesOf(rows).map((r) => {
      const { text, due } = plainNeed(String(r.text ?? r.id)), day = typeof r.due === "string" ? r.due : due;
      return { id: r.id, key: typeof r.key === "string" && new RegExp(`^${KEY}$`).test(r.key) ? r.key : null, text, ...(day ? { due: day } : {}) };
    }),
    ...questions.filter((i) => i.actor === "operator" && i.source !== LEDGER).map((i) => ({ id: `${i.source}: ${i.key ?? i.title}`, key: i.key, text: questionText(i), due: undefined })),
  ];
  const lines = new Map<string, Ask>();
  for (const n of needs) {
    const at = n.key ?? n.id, seen = lines.get(at), title = n.key ? titleOf(n.key) : undefined;
    if (!seen) { lines.set(at, { id: n.id, key: n.key, text: n.text, ...(title ? { title } : {}), ...(n.due ? { due: n.due } : {}) }); continue; }
    if (!seen.text.split(" · ").includes(n.text)) seen.text += ` · ${n.text}`;
    if (n.due && (!seen.due || n.due < seen.due)) seen.due = n.due;
  }
  return [...lines.values()].sort((a, b) => (a.due ?? "9").localeCompare(b.due ?? "9"));
}

if (import.meta.main) {
  const owed = readOwed(process.env);
  if (owed.state !== "ok") { console.error(owed.reason); process.exit(1); }
  console.log(JSON.stringify(owed.items.filter((i) => i.actor === "operator" && i.source !== LEDGER)));
}
