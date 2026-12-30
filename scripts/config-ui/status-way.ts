// Which open pull request hangs and who has to act, and the record of one ticket or pull request in words. Pure.
// It says only what the state database holds: a step counts for the head it was recorded on, and no other source fills a gap.
import type { DbEvent, DbFacts, DbRecord, GoStep } from "./status-db";
import type { Pr, RecordLine, Way, WayRow, WayStep } from "./status-types";
import { GO_STEPS } from "../state/reducers.mjs";
import { MERGER, furthest as furthestOf, standing as standingOf, wordsOf as words } from "../state/way-steps.mjs";

type Act = [who: string, next: string];
/** next = what follows the step; again = what it takes when the step was for an older head. A step without them is the merge itself. */
type Step = { said: string; next?: Act; again?: Act };
export const wordsOf = words as (step: string) => Step;
const upper = (s: string) => s.slice(0, 1).toUpperCase() + s.slice(1);
const ORDER: string[] = GO_STEPS;
const CHECK = "Check which commit is the present one";
const NO_HEAD ="The present commit of this pull request is not recorded, so the step may have to be repeated";

const standing = standingOf as (steps: GoStep[]) => GoStep[];
const furthest = furthestOf as (steps: GoStep[]) => GoStep | undefined;
const time = (s: { since: string }) => Date.parse(s.since);
const later = (a: string, b: string | undefined) => (b && Date.parse(b) > Date.parse(a) ? b : a);

export function wayOf(db: DbFacts, prs: Pr[], titleOf: (key: string) => string | null): Way {
  const groups = new Map<string, WayStep[]>(), none: WayRow[] = [], rows = new Map(db.prs.map((p) => [`${p.repo}#${p.number}`, p]));
  const steps = (db.steps ?? []).filter((s) => ORDER.includes(s.step));
  const add = (who: string, step: WayStep) => groups.set(who, [...(groups.get(who) ?? []), step]);
  let landed = 0;
  for (const pr of prs) {
    const ref = `${pr.repo}#${pr.number}`, { head, ticket: named } = rows.get(ref) ?? {};
    const had = db.heads?.get(ref), twin = db.shared?.has(pr.number) || prs.some((p) => p.number === pr.number && p.repo !== pr.repo);
    const own = [pr.ticket, named].filter(Boolean);
    const mine = steps.filter((s) => {
      const tied = s.head === head || had?.has(s.head), ours = own.includes(s.ticket), beforePr = s.number === 0;
      return (beforePr || s.number === pr.number) && (beforePr || twin ? tied && (ours || !own.length) : tied || ours);
    });
    const going = mine.filter((s) => wordsOf(s.step).next), newest = going.at(-1), latest = mine.at(-1);
    const ticket = pr.ticket ?? (latest && titleOf(latest.ticket) ? latest.ticket : null), row: WayRow = { repo: pr.repo, number: pr.number, ticket, title: ticket && titleOf(ticket) };
    const merge = mine.findLast((s) => !wordsOf(s.step).next && (!head || s.head === head));
    if (merge && head) { landed++; continue; }
    if (merge) {
      add(MERGER, { ...row, next: CHECK, since: merge.at, said: wordsOf(merge.step).said, note: NO_HEAD });
      continue;
    }
    if (!newest) { none.push(row); continue; }
    const here = furthest(going.filter((s) => s.head === (head || newest.head))), last = here ?? furthest(going.filter((s) => s.head === newest.head))!;
    const { said, next, again } = wordsOf(last.step), [who, act] = (here ? next : again)!;
    const step: WayStep = {
      ...row, next: head ? act : CHECK, since: here ? last.at : later(last.at, db.headSince?.get(ref)),
      said: here ? said : `${said}, but for an older commit: this step has to be repeated`, ...(head ? {} : { note: NO_HEAD }),
    };
    add(who, step);
  }
  const sorted = [...groups].map(([who, list]) => ({ who, rows: list.sort((a, b) => time(a) - time(b) || a.number - b.number) }));
  return { groups: sorted.sort((a, b) => time(a.rows[0]) - time(b.rows[0])), none, landed };
}

const AGENT_IS: Record<string, string> = {
  live: "Its agent is at work", idle: "Its agent is idle", "IDLE-HELD": "Its agent is idle and held", parked: "Its agent is parked",
  wrapped: "Its agent has finished", none: "No agent has it", unknown: "The state of its agent is not known",
};
const because = (text: string, why: unknown) => (why ? `${text}: ${why}` : text);

/** What one event says. `before` is the head that the event before it gave the same pull request. */
function whatOf(e: DbEvent, before: string | undefined, cut: boolean): string {
  const b = e.body, pr = b.number === 0 ? "Before the pull request" : `PR #${b.number}`;
  switch (e.kind) {
    case "ticket.record": return AGENT_IS[String(b.state)] ?? AGENT_IS.unknown;
    case "ticket.held": return because("Put on hold", b.reason);
    case "ticket.hold-released": return because("Hold lifted", b.reason);
    case "pr.go_step": return because(`${pr}: ${wordsOf(String(b.step)).said}`, b.note);
    case "pr.seen": return before === undefined ? `${pr} was ${cut ? "" : "first "}seen open` : before === (b.head ?? "") ? `${pr} changed` : `${pr} got new commits`;
    case "pr.gone": return `${pr} is no longer open`;
    default: return upper(e.doc ?? e.kind);
  }
}

/** The state CLI writes "operator" on every merge step, whoever ran the script, so a step names nobody. */
const whoOf = (e: DbEvent) => (e.kind === "pr.go_step" ? null : e.actor === "himmel-state" ? "noted by himmel" : e.actor);

export function recordLines({ events, cut }: DbRecord): RecordLine[] {
  const heads = new Map<string, string>();
  return events.toReversed().map((e) => {
    const what = whatOf(e, heads.get(e.subject), cut);
    if (e.kind === "pr.seen") heads.set(e.subject, String(e.body.head ?? ""));
    return { at: e.at, what, who: whoOf(e) };
  }).reverse();
}
