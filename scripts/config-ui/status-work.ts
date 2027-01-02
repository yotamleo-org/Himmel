// The rows of the state database as the Status page shows them: what needs the operator, what runs, what waits, and what nobody has.
import type { DbRow } from "./status-db";
import { droppedOf } from "./status-dropped";
import type { After, Ask, Work, WorkRow } from "./status-types";

export const SILENT_MS = 3 * 3_600_000;
const KEYS = /\s*\((?:[A-Z][A-Z0-9]+-\d+[,;\s]*)+\)|\s*\b[A-Z][A-Z0-9]+-\d{2,}\b/g;
const KEY = /\b[A-Z][A-Z0-9]+-\d+\b/, KEY_G = /\b[A-Z][A-Z0-9]+-\d+\b/g;
const text = (v: unknown) => (typeof v === "string" ? v : "");
const byPlace = (a: DbRow, b: DbRow) => Number(a.body.place) - Number(b.body.place);
const last = (n: number) => n || Number.MAX_SAFE_INTEGER;
const byOrder = (a: WorkRow, b: WorkRow) => last(a.place) - last(b.place) || last(a.rank) - last(b.rank);
const NUMBERS = /(?:#|\bPRs?\s+)(\d+(?:[\s,]+\d{3,})*)/g;
const numbersIn = (s: string) => [...s.matchAll(NUMBERS)].flatMap((m) => m[1].split(/[\s,]+/).map(Number));

function wakesOf(s: string) {
  const after: After[] = [], tags: string[] = [];
  for (const part of s.split(/\s+\+\s+/).map((p) => p.trim()).filter((p) => p && p !== "now")) {
    const [, kind = "", rest = ""] = part.match(/^(main|row|person|run|judge|date)\b:?\s*(.*)$/) ?? [];
    const merge = kind === "main" ? rest.replace(/\s+after\s.*$/, "") : "", pr = merge.match(/^#(\d+)$/);
    if (pr) after.push({ pr: Number(pr[1]) });
    else if (merge && KEY.exec(merge)?.[0] === merge) after.push({ key: merge });
    else if (kind === "row" && rest) after.push({ ref: rest });
    else if (kind === "person") tags.push(rest ? `waits for a person: ${rest}` : "waits for a person");
    else if (kind === "run") tags.push("waits for a test run");
    else if (kind === "judge") tags.push("waits for a judge");
    else if (kind === "date") tags.push(rest ? `waits until ${rest}` : "waits for a date");
    else if (part.startsWith("thread:")) tags.push("waits for a thread");
    else tags.push(`ends when: ${part}`);
  }
  return { after, tags };
}

/** busy: tickets a running session names. prs: the open pull requests, null when they cannot be read. */
export type Links = { busy: Set<string>; prs: { number: number; ticket: string | null; state?: string }[] | null; versionOf?: (key: string | null, prs: number[]) => string | null; closed?: (key: string) => boolean };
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
  if (!rows.some((r) => r.type === "list" || r.type === "work" || r.type === "line")) return null;
  const failed = Object.fromEntries(rows.filter((r) => r.type === "list" && text(r.body.failed)).map((r) => [text(r.body.text), text(r.body.failed)]));
  const live = rows.filter((r) => r.type === "work" && ["open", "claimed", "running", "waiting"].includes(r.state));
  /** A list written by hand keeps a row after its tickets are closed. With no owner and no open pull request nobody has to do it any more, so it is not open work. */
  const openPr = (where: string, keys: string[]) => { const named = numbersIn(where); return (links.prs ?? []).some((p) => named.includes(p.number) || (!!p.ticket && keys.includes(p.ticket))); };
  const isOver = (r: DbRow) => {
    const where = text(r.body.where), keys = where.match(KEY_G);
    return !!keys && !!links.closed && ["open", "waiting"].includes(r.state) && !r.owner && keys.every(links.closed) && !openPr(where, keys);
  };
  const over = live.filter(isOver).length;
  const say = (v: unknown) => plain(text(v)), work = live.filter((r) => !isOver(r))
    .map((r) => ({ ...r, state: r.state === "claimed" ? "running" : r.state, body: { ...r.body, who: r.owner ?? r.body.who, since: r.owner ? r.changed : r.body.since || (r.body.src ? "" : r.changed) } }));
  const onRows = new Set<number>();
  const show = (r: DbRow, why?: WorkRow["why"]): WorkRow => {
    const where = text(r.body.where), keys = where.match(KEY_G) ?? [], named = new Set(numbersIn(where));
    const prs = (links.prs ?? []).filter((p) => named.has(p.number) || (!!p.ticket && keys.includes(p.ticket))).map((p) => p.number);
    const key = keys[0] ?? null;
    for (const n of prs) onRows.add(n);
    return {
      id: r.id, text: say(r.body.text).replace(KEYS, ""), state: r.state as WorkRow["state"], who: say(r.body.who), next: say(r.body.next), waits: say(r.body.waits), wakes: say(r.body.wakes),
      place: Number(r.body.place) || 0, rank: Number(r.body.rank) || 0, busy: keys.some((k) => links.busy.has(k)), prs, key, version: links.versionOf ? links.versionOf(key, prs) : null, ref: plain(text(r.body.src).match(/^ledger:(.+)$/)?.[1] ?? r.id), named: [...named], ...wakesOf(say(r.body.wakes)), since: text(r.body.since) || null, ...(why ? { why } : {}), ...(r.body.stage && !(r.body.stage === "nobody" && r.body.who) ? { stage: say(r.body.stage) } : {}),
    };
  };
  const reason = (r: DbRow): WorkRow["why"] => (!r.body.who ? "nobody" : r.state === "running" && now - Date.parse(text(r.body.since)) > SILENT_MS ? "silent" : undefined);
  const own = work.filter((r) => r.body.kind !== "improve"), oldest = (a: WorkRow, b: WorkRow) => String(a.since).localeCompare(String(b.since));
  const kept = (state: string) => own.filter((r) => r.state === state && r.body.who).map((r) => show(r, reason(r))).sort((a, b) => byOrder(a, b) || Number(!!b.why) - Number(!!a.why) || oldest(a, b));
  const dropped = own.filter((r) => !r.body.who).map((r) => show(r, "nobody")).sort((a, b) => byOrder(a, b) || oldest(a, b));
  const unstarted = kept("open"), running = kept("running"), waiting = kept("waiting");
  const faster = [...work.filter((r) => r.body.kind === "improve").sort(byPlace), ...own.filter((r) => r.body.kind === "cap")].map((r) => show(r, r.state === "running" && r.body.who ? reason(r) : undefined));
  const prState = Object.fromEntries((links.prs ?? []).flatMap((p) => (p.state === "draft" ? [[p.number, p.state]] : [])));
  const lostOf = (name: string) => Number(rows.find((r) => r.type === "list" && r.body.text === name)?.body.lost) || 0, needsLost = lostOf("needs");
  const audit = droppedOf(rows, plain, (s) => s.replace(KEYS, ""));
  return {
    ...(audit ? { audit } : {}),
    ...(Object.keys(prState).length ? { prState } : {}),
    ...(Object.keys(failed).length ? { failed } : {}),
    ...(needsLost ? { needsLost } : {}),
    lists, lost: lostOf("ledger"), ...(over ? { over } : {}),
    total: dropped.length + unstarted.length + running.length + waiting.length, offRows: links.prs && links.prs.filter((p) => !onRows.has(p.number)).map((p) => p.number),
    dropped, unstarted, running, waiting, faster, merged,
  };
}
