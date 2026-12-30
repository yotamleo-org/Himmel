// Which open pull request hangs and who has to act, and the record of one ticket or pull request in words. Pure.
// It says only what the state database holds: a step counts for the head it was recorded on, and no other source fills a gap.
import type { DbEvent, DbFacts, DbRecord, GoStep } from "./status-db";
import type { Pr, RecordLine, Way, WayRow, WayStep } from "./status-types";
import { GO_STEPS } from "../state/reducers.mjs";

type Act = [who: string, next: string];
/** next = what follows the step; again = what it takes when the step was for an older head. A step without them is the merge itself. */
type Step = { said: string; next?: Act; again?: Act };
const CHIEF = "the chief", MERGER = "the agent or the chief", JUDGE = "the independent reviewer (judge)", AGENT = "the assigned agent";
/** Words for the steps of GO_STEPS. After the go the record does not say who was given the merge. */
const WORDS: Record<string, Step | undefined> = {
  reviewed: { said: "Changes reviewed", next: [AGENT, "Run the checks"], again: [AGENT, "Have the changes reviewed again"] },
  "checks-passed": { said: "Checks passed", next: [AGENT, "Report ready"], again: [AGENT, "Run the checks again"] },
  "checks-refused": { said: "Checks found a problem", next: [AGENT, "Fix it and run the checks again"], again: [AGENT, "Run the checks again"] },
  recorded: { said: "Recording of the change published", next: [AGENT, "Finish the checks and report ready"], again: [AGENT, "Record the change again"] },
  ready: { said: "Agent ready to merge", next: [CHIEF, "Go through the final checklist"], again: [AGENT, "Report ready again"] },
  checklist: { said: "Final checklist done", next: [CHIEF, "Decide on the go"], again: [CHIEF, "Go through the final checklist again"] },
  judge: { said: "Reviewed by the independent reviewer (judge)", next: [CHIEF, "Sign the go"], again: [JUDGE, "Review it again"] },
  chief: { said: "Reviewed by the chief", next: [CHIEF, "Sign the go"], again: [CHIEF, "Review it again"] },
  "go-signed": { said: "Go signed", next: [MERGER, "Merge it"], again: [CHIEF, "Sign the go again"] },
  "manual-merge": { said: "Merged by hand" },
  merged: { said: "Merged" },
};
const upper = (s: string) => s.slice(0, 1).toUpperCase() + s.slice(1);
/** A step without words here shows its plain name and is never taken for a merge. */
export const wordsOf = (step: string): Step =>
  (Object.hasOwn(WORDS, step) && WORDS[step]) || { said: upper(step.replaceAll("-", " ")), next: [CHIEF, "Check what comes next"], again: [CHIEF, "Check what has to be repeated"] };
const ORDER: string[] = GO_STEPS;
const CHECK = "Check which commit is the present one";
const NO_HEAD ="The present commit of this pull request is not recorded, so the step may have to be repeated";

const isCheck = (s: GoStep) => s.step === "checks-passed" || s.step === "checks-refused";
/** The checks can run more than once on a commit: only their last result counts, and a problem they found takes back the steps before it. */
function standing(steps: GoStep[]): GoStep[] {
  const last = steps.findLastIndex(isCheck);
  return steps[last]?.step === "checks-refused" ? steps.slice(last) : steps.filter((s, i) => !isCheck(s) || i === last);
}
const furthest = (steps: GoStep[]) => standing(steps)
  .reduce<GoStep | undefined>((a, s) => (a && ORDER.indexOf(a.step) >= ORDER.indexOf(s.step) ? a : s), undefined);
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
