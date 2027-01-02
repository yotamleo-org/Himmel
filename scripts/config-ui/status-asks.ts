// What needs the operator: each item ready, covered or not ready, in plain words. Run as a program it prints the questions that the Shift page finds
// outside the owed ledger: that read takes seconds without a pause, so the server runs it as a child.
import REASONS from "../handover/chief-kit/operator-reasons.json";
import { readOwed, type LedgerRow, type OwedItem } from "./board";
import type { Ask, NotReady } from "./status-types";

const KEY = String.raw`[A-Z][A-Z0-9]*-\d+`, DATE = String.raw`(\d{4}-\d{2}-\d{2})`;
const IS_KEY = new RegExp(`^${KEY}$`);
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

function questionText(i: OwedItem): string {
  const findings = [...new Set([...i.ctx.matchAll(/(\S+ \([\w-]+\)) in \w+ round \d+/g)].map((m) => m[1]))];
  if (i.source === "operator-critical finding" && findings.length) return `Rule on ${findings.length === 1 ? "one open review finding" : `${findings.length} open review findings`}: ${findings.join(", ")}`;
  return plainNeed(i.key ? i.ctx : i.title).text;
}

export const isOutsideAsk = (i: OwedItem) => i.actor === "operator" && i.source !== "owed ledger" && i.source !== "pool hold";

const NOT_SPECS = /^(?:handoff items|chief doc .*|owed ledger|pool holds)$/;
export const specsRead = (unread: string[], failed: string[]) => !unread.includes("unsigned specs") && !unread.includes("round ledger") && failed.every((f) => NOT_SPECS.test(f));

const keyOf = (v: unknown) => (typeof v === "string" && IS_KEY.test(v) ? v : null);
const wordsOf = (r: LedgerRow) => plainNeed(String(r.text ?? r.id)).text;
const isDate = (v: unknown): v is string => typeof v === "string" && /^\d{4}-\d{2}-\d{2}$/.test(v) && !Number.isNaN(Date.parse(v)) && new Date(v).toISOString().startsWith(v);

export function liveRows(rows: LedgerRow[], closed: (key: string) => boolean): { rows: LedgerRow[]; noCause: string[] } {
  const names = new Map(rows.flatMap((r) => [r.id, ...(r.was ?? [])].map((id) => [id, r] as const)));
  const answered = new Set(rows.filter((r) => { const k = keyOf(r.key); return k !== null && !closed(k); }).map((r) => names.get(String(r.answers))?.id));
  const answerersOf = Map.groupBy(rows, (r) => names.get(String(r.answers))?.id);
  const noCause: string[] = [];
  const live = rows.filter((r) => {
    if (r.actor !== "operator") return true;
    const source = typeof r.source_id === "string" ? r.source_id : null;
    const causes = [keyOf(r.key), keyOf(source), keyOf(names.get(source ?? "")?.key)].filter((k) => k !== null);
    const answerers = (answerersOf.get(r.id) ?? []).map((a) => keyOf(a.key)).filter((k) => k !== null);
    if (causes.some(closed) || (!causes.length && answerers.length > 0 && answerers.every(closed))) return false;
    if (causes.length || source !== null || r.answers != null || answered.has(r.id)) return true;
    noCause.push(r.id);
    return false;
  });
  return { rows: live, noCause };
}

export function operatorItems(rows: LedgerRow[], questions: OwedItem[] | null, titleOf: (key: string) => string | undefined): { ready: Ask[]; notReady: NotReady[] } {
  const names = new Map(rows.flatMap((r) => [r.id, ...(r.was ?? [])].map((id) => [id, r] as const)));
  const newest = (id: unknown) => (typeof id === "string" ? names.get(id) : undefined);
  const missing = (r: LedgerRow) => {
    if (r.kind !== "step") return "a step row";
    if (r.action !== "next-step") return "action next-step";
    if (typeof r.next_action !== "string" || !r.next_action.trim()) return "next_action";
    if (typeof r.capability !== "string" || !Object.hasOwn(REASONS, r.capability)) return "a reason";
    if (!isDate(r.due)) return "a due date";
    return r.answers != null && !newest(r.answers) ? "its question is closed" : null;
  };
  const mine = rows.filter((r) => r.actor === "operator");
  const ready = new Map(mine.filter((r) => missing(r) === null).map((r) => [r.id, r]));

  const items = new Map<string, NotReady>();
  const item = (id: string, key: string | null, text: string, reason: string) => { if (!items.has(id)) items.set(id, { id, key, text, reason }); };
  for (const r of mine) {
    const from = r.action === "notify" && typeof r.source_id === "string" ? r.source_id : "";
    if (!from) item(r.id, keyOf(r.key), wordsOf(r), missing(r) ?? "");
    else if (!/^o\d+$/.test(from)) item(from, keyOf(from), wordsOf(r), "a step row");
    else {
      const source = newest(from);
      if (source && (source === r || source.actor !== "operator")) item(source.id, keyOf(source.key), wordsOf(source), "a step row");
    }
  }
  const outside = new Map<string, NotReady>();
  for (const q of (questions ?? []).filter(isOutsideAsk)) {
    const id = `${q.source}: ${q.key ?? q.title}`, text = questionText(q), seen = outside.get(id);
    if (!seen) outside.set(id, { id, key: q.key, text, reason: "a step row" });
    else if (!seen.text.split(" · ").includes(text)) seen.text += ` · ${text}`;
  }

  const looped = new Set([...ready.keys()].filter((id) => {
    const passed = new Set<string>();
    for (let at = id; ready.has(at) && !passed.has(at);) {
      passed.add(at);
      at = newest(ready.get(at)!.answers)?.id ?? "";
      if (at === id) return true;
    }
    return false;
  }));
  const named = new Set([...ready.values()].filter((r) => !looped.has(r.id)).map((r) => newest(r.answers)?.id));
  const cards = [...ready.values()].filter((r) => looped.has(r.id) || !named.has(r.id)).sort((a, b) => String(a.due).localeCompare(String(b.due)));
  const placed = new Set(cards.map((r) => r.id));
  const asks = cards.map((card): Ask => {
    const covers: string[] = [], also: string[] = [], keys = new Set<string>(), passed = new Set<string>();
    const cover = (id: string) => {
      if (placed.has(id)) return false;
      placed.add(id);
      covers.push(id);
      return true;
    };
    for (let at: LedgerRow | undefined = card; at && !passed.has(at.id);) {
      passed.add(at.id);
      const key = keyOf(at.key), next: LedgerRow | undefined = looped.has(at.id) ? undefined : newest(at.answers);
      if (key) keys.add(key);
      if (!next || looped.has(next.id)) break;
      if (items.has(next.id)) cover(next.id);
      at = ready.get(next.id);
    }
    for (const key of keys) if (items.has(key)) cover(key);
    for (const q of outside.values()) if (q.key && keys.has(q.key) && cover(q.id)) also.push(q.text);
    const key = keyOf(card.key), title = key ? titleOf(key) : undefined;
    return { id: card.id, key, ...(title ? { title } : {}), text: wordsOf(card), due: String(card.due), todo: String(card.next_action), ...(card.mark ? { mark: card.mark } : {}),
      why: (REASONS as Record<string, string>)[String(card.capability)], covers, also };
  });
  return { ready: asks, notReady: [...items.values(), ...outside.values()].filter((i) => !placed.has(i.id)) };
}

if (import.meta.main) {
  const owed = readOwed(process.env);
  if (owed.state !== "ok") { console.error(owed.reason); process.exit(1); }
  console.log(JSON.stringify({ items: owed.items.filter(isOutsideAsk), missing: owed.failed, specs: specsRead(owed.unread, owed.failed) }));
}
