// The rows of the state database as the Status page shows them: what needs the operator, what runs, what waits, and what nobody has.
import type { DbRow } from "./status-db";
import type { Ask, Work, WorkRow } from "./status-types";

export const SILENT_MS = 3 * 3_600_000;
const KEYS = /\s*\((?:[A-Z][A-Z0-9]+-\d+[,;\s]*)+\)|\s*\b[A-Z][A-Z0-9]+-\d{2,}\b/g;
const KEY = /\b[A-Z][A-Z0-9]+-\d+\b/;
const text = (v: unknown) => (typeof v === "string" ? v : "");
const byPlace = (a: DbRow, b: DbRow) => Number(a.body.place) - Number(b.body.place);
const last = (n: number) => n || Number.MAX_SAFE_INTEGER;
/** Place first, then rank; a row without one comes after those that have it. */
const byOrder = (a: WorkRow, b: WorkRow) => last(a.place) - last(b.place) || last(a.rank) - last(b.rank);
const NUMBERS = /(?:#|\bPRs?\s+)(\d+(?:[\s,]+\d{3,})*)/g;
const numbersIn = (s: string) => [...s.matchAll(NUMBERS)].flatMap((m) => m[1].split(/[\s,]+/).map(Number));

/** busy: tickets a running session names. prs: the open pull requests, null when they cannot be read. */
export type Links = { busy: Set<string>; prs: { number: number; ticket: string | null }[] | null };
/** A command keeps its paths and its keys: it has to run as it was written. */
const outsideCode = (s: string, fn: (part: string) => string) => s.split("`").map((part, i) => (i % 2 ? part : fn(part))).join("`");

export function needsOf(rows: DbRow[], redact: (s: string) => string, plain: (s: string) => string): Ask[] {
  const say = (v: unknown) => outsideCode(redact(text(v)), (part) => plain(part).replace(KEYS, ""));
  return rows.filter((r) => r.type === "need" && r.state === "open").sort(byPlace).map((r) => ({
    id: r.id, key: null, text: say(r.body.text), due: "", todo: say(r.body.todo), why: "", covers: [], also: [],
    part: say(r.body.part), no: text(r.body.no), now: /^now\b/i.test(text(r.body.part)),
  }));
}

export function workOf(rows: DbRow[], merged: Work["merged"], plain: (s: string) => string, now: number, links: Links = { busy: new Set(), prs: null }): Work | null {
  const lists = Object.fromEntries(rows.filter((r) => r.type === "list").map((r) => [text(r.body.text), text(r.body.written)]));
  if (!rows.some((r) => r.type === "list" || r.type === "work")) return null;
  const say = (v: unknown) => plain(text(v)), work = rows.filter((r) => r.type === "work" && ["open", "claimed", "running", "waiting"].includes(r.state))
    .map((r) => ({ ...r, state: r.state === "claimed" ? "running" : r.state, body: { ...r.body, who: r.owner ?? r.body.who, since: r.owner ? r.changed : r.body.since || (r.body.src ? "" : r.changed) } }));
  const onRows = new Set<number>();
  const show = (r: DbRow, why?: WorkRow["why"]): WorkRow => {
    const where = text(r.body.where), keys = where.match(new RegExp(KEY, "g")) ?? [], named = new Set(numbersIn(where));
    const prs = (links.prs ?? []).filter((p) => named.has(p.number) || (!!p.ticket && keys.includes(p.ticket))).map((p) => p.number);
    for (const n of prs) onRows.add(n);
    return {
      id: r.id, text: say(r.body.text).replace(KEYS, ""), state: r.state as WorkRow["state"], who: say(r.body.who), next: say(r.body.next), waits: say(r.body.waits), wakes: say(r.body.wakes),
      place: Number(r.body.place) || 0, rank: Number(r.body.rank) || 0, busy: keys.some((k) => links.busy.has(k)), prs, key: keys[0] ?? null, since: text(r.body.since) || null, ...(why ? { why } : {}),
    };
  };
  const reason = (r: DbRow): WorkRow["why"] => (!r.body.who ? "nobody" : r.state === "running" && now - Date.parse(text(r.body.since)) > SILENT_MS ? "silent" : undefined);
  const own = work.filter((r) => r.body.kind !== "improve"), oldest = (a: WorkRow, b: WorkRow) => String(a.since).localeCompare(String(b.since));
  const kept = (state: string) => own.filter((r) => r.state === state && r.body.who).map((r) => show(r, reason(r))).sort((a, b) => byOrder(a, b) || Number(!!b.why) - Number(!!a.why) || oldest(a, b));
  const dropped = own.filter((r) => !r.body.who).map((r) => show(r, "nobody")).sort((a, b) => byOrder(a, b) || oldest(a, b));
  const unstarted = kept("open"), running = kept("running"), waiting = kept("waiting");
  const faster = [...work.filter((r) => r.body.kind === "improve").sort(byPlace), ...own.filter((r) => r.body.kind === "cap")].map((r) => show(r));
  return {
    lists, lost: Number(rows.find((r) => r.type === "list" && r.body.text === "ledger")?.body.lost) || 0,
    total: dropped.length + unstarted.length + running.length + waiting.length, offRows: links.prs && links.prs.filter((p) => !onRows.has(p.number)).map((p) => p.number),
    dropped, unstarted, running, waiting, faster, merged,
  };
}
