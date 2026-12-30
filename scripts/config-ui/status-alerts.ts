// The alert rows of the state database as the Status page shows them: open ones first, what needs the operator on top.
import type { DbRow } from "./status-db";
import type { Alert } from "./status-types";

const text = (v: unknown) => (typeof v === "string" ? v : "");

export function alertsOf(rows: DbRow[], plain: (s: string) => string): Alert[] {
  const say = (v: unknown) => plain(text(v)), rank = (a: Alert) => (a.over ? 2 : a.who === "you" ? 0 : 1);
  return rows.filter((r) => r.type === "alert").map((r): Alert => ({
    id: r.id, worker: say(r.body.worker), text: say(r.body.text), why: say(r.body.why), todo: say(r.body.todo), log: say(r.body.log), who: r.body.who === "you" ? "you" : "chief",
    count: Number(r.body.count) || 1, first: text(r.body.first), since: text(r.body.since), over: r.state === "done" ? text(r.body.over) || r.changed : "",
  })).sort((a, b) => rank(a) - rank(b) || (b.over || b.since).localeCompare(a.over || a.since));
}
