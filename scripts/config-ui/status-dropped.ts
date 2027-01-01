// One state for each piece of an audit, from the rows of the work list that name it.
import type { DbRow } from "./status-db";
import type { Piece, PieceState, Work } from "./status-types";

const ORDER: PieceState[] = ["nobody", "part", "waits", "working", "main", "letgo"];
const LIVE = ["open", "claimed", "running", "waiting"];
const text = (v: unknown) => (typeof v === "string" ? v : "");
const TICKET = /^[A-Z][A-Z0-9]+-\d+$/;
const who = (r: DbRow) => r.owner ?? text(r.body.who);

type Verdict = { state: PieceState; row?: DbRow; note?: string };

/** An open row wins over a closed one, and only a named change or a given reason takes a piece out of the open part. */
function verdict(rows: DbRow[]): Verdict {
  const live = rows.filter((r) => LIVE.includes(r.state)), part = rows.find((r) => r.body.main === "part");
  if (live.length) {
    const running = live.find((r) => r.state === "running" || r.state === "claimed"), waiting = live.find((r) => r.state === "waiting" && who(r));
    const partly = live.find((r) => r.body.main === "part");
    if (partly) return { state: "part", row: partly };
    if (running) return { state: "working", row: running };
    return waiting ? { state: "waits", row: waiting } : { state: "nobody", row: live[0] };
  }
  const done = rows.find((r) => r.body.end === "done" && r.body.proof && r.body.main !== "part");
  if (done) return { state: "main", row: done, note: text(done.body.proof) };
  const gone = rows.find((r) => r.body.end === "letgo" && r.body.why);
  if (gone) return { state: "letgo", row: gone, note: text(gone.body.why) };
  if (part) return { state: "part", row: part };
  const said = rows.find((r) => r.body.end);
  if (!said) return { state: "nobody" };
  return { state: "nobody", row: said, note: said.body.end === "done" ? "Its row says done and names no commit or merged change." : "Its row says let go and gives no reason." };
}

/** undefined where no audit was read, so that the page has no section for it. */
export function droppedOf(rows: DbRow[], plain: (s: string) => string, title: (s: string) => string): Work["audit"] {
  const pieces = rows.filter((r) => r.type === "piece"), lists = rows.filter((r) => r.type === "list" && text(r.body.text).startsWith("audit:"));
  if (!pieces.length && !lists.length) return undefined;
  const named = new Map<string, DbRow[]>();
  for (const r of rows.filter((x) => x.type === "work")) {
    for (const id of Array.isArray(r.body.pieces) ? (r.body.pieces as string[]) : []) named.set(id, [...(named.get(id) ?? []), r]);
  }
  const ticketOf = new Map<string, Set<string>>();
  for (const r of rows.filter((x) => x.type === "work")) {
    const ids = Array.isArray(r.body.pieces) ? (r.body.pieces as string[]) : [];
    const tickets = [...new Set(ids.map((id) => id.slice(id.indexOf("#") + 1)).filter((k) => TICKET.test(k)))];
    if (tickets.length === 1) for (const id of ids) ticketOf.set(id, (ticketOf.get(id) ?? new Set()).add(tickets[0]));
  }
  const shown = pieces.map((p): Piece => {
    const audit = text(p.body.audit), key = text(p.body.key), id = `${audit}#${key}`, { state, row, note } = verdict(named.get(id) ?? []);
    const said = (v: unknown) => plain(text(v)), closed = state === "main" || state === "letgo";
    return {
      id, audit, key: plain(key), ticket: TICKET.test(key) ? key : ticketOf.get(id)?.size === 1 ? [...ticketOf.get(id)!][0] : null, version: text(p.body.version) || null, text: title(plain(text(p.body.text))), worth: Number(p.body.worth) || null, state,
      who: row ? plain(who(row)) : "", waits: closed ? "" : said(row?.body.waits), next: closed ? "" : said(row?.body.next), note: plain(note ?? ""),
      ...(row && LIVE.includes(row.state) ? { rowId: row.id } : {}),
    };
  }).sort((a, b) => ORDER.indexOf(a.state) - ORDER.indexOf(b.state) || (b.worth ?? 0) - (a.worth ?? 0) || a.key.localeCompare(b.key));
  const missing = lists.reduce((n, l) => n + Math.max(0, Number(l.body.count) - pieces.filter((p) => `audit:${p.body.audit}` === l.body.text).length), 0);
  return { pieces: shown, missing };
}
