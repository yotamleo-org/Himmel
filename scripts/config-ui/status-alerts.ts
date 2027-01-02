// The alert rows of the state database as the Status page shows them: open ones first, what needs the operator on top.
import type { DbRow } from "./status-db";
import type { Alert } from "./status-types";

const text = (v: unknown) => (typeof v === "string" ? v : "");
/** The short name a job gives its alert, like `high-findings` or `9 new-high-1a2b`, says nothing to a reader: its cause does. */
const SHORT_NAME = /^(\d+ )?[a-z\d]+(?:-[a-z\d]+)+$/;
const saidBy = (said: string, why: string) => { const m = SHORT_NAME.exec(said); return m && why ? `${m[1] ?? ""}${why}` : said; };

export function alertsOf(rows: DbRow[], plain: (s: string) => string): Alert[] {
  const say = (v: unknown) => plain(text(v)), rank = (a: Alert) => (a.over ? 2 : a.who === "you" ? 0 : 1);
  return rows.filter((r) => r.type === "alert").map((r): Alert => ({
    id: r.id, worker: say(r.body.worker), text: plain(saidBy(text(r.body.text), text(r.body.why))), why: say(r.body.why), todo: say(r.body.todo), log: say(r.body.log), who: r.body.who === "you" ? "you" : "chief",
    count: Number(r.body.count) || 1, first: text(r.body.first), since: text(r.body.since), over: r.state === "done" ? text(r.body.over) || r.changed : "",
  })).sort((a, b) => rank(a) - rank(b) || (b.over || b.since).localeCompare(a.over || a.since));
}
