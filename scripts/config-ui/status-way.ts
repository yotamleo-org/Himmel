// Which open pull request hangs and who has to act, and the record of one ticket or pull request in words. Pure.
// It says only what the state database holds: a step counts for the head it was recorded on, and no other source fills a gap.
import type { DbEvent, DbFacts, DbRecord, DbRow } from "./status-db";
import type { GhPr } from "./status-github";
import type { Pr, PullStep, RecordLine, Way, WayRow, WayStep } from "./status-types";
import { AGENT, CHIEF, MERGER, wordsOf as words } from "../state/way-steps.mjs";

type Act = [who: string, next: string];
/** next = what follows the step; again = what it takes when the step was for an older head. A step without them is the merge itself. */
type Step = { said: string; next?: Act; again?: Act };
export const wordsOf = words as (step: string) => Step;
export const PULL_STEPS: readonly PullStep[] = [
  "Draft", "Checks running", "A check failed", "Clashes with main",
  "Checks passed", "Queued to merge", "On hold", "Waiting for you", "Merged",
];
export type PullRow = {
  repo: string; number: number; ticket: string | null; head: string;
  step: PullStep | ""; since: string; waits_for: string; hold_reason: string;
  checks: string; conflict: string; queued: string; merged_at: string;
};
export type PullStepInput = { row?: PullRow; gh?: GhPr; ghFresh?: boolean; head: string; headSince?: string; mergedInGit?: boolean; held?: boolean; heldSince?: string; draft?: boolean; workerCi?: Pr["ci"]; plain?: (s: string) => string };
export type PullStepResult =
  | { step: "Merged"; merged: true; fromRow: boolean }
  | { step: Exclude<PullStep, "Merged">; who: string; next: string; since: string; note?: string; fromRow: boolean };
export type WayLive = { slug: string | null; github: Map<number, GhPr> | null; ghFresh?: boolean; ghAt?: string; merged?: Set<number>; plain?: (s: string) => string };

const upper = (s: string) => s.slice(0, 1).toUpperCase() + s.slice(1);
const PULL_SET = new Set<string>(PULL_STEPS);
const WAITS_FOR: Record<string, string> = { agent: AGENT, chief: CHIEF, you: "you", "merge program": "the merge program" };
const STEP_META: Record<Exclude<PullStep, "Merged">, Act> = {
  Draft: [AGENT, "Mark ready for review"],
  "Clashes with main": [AGENT, "Rebase on main and push"],
  "A check failed": [AGENT, "Fix the failing checks and push"],
  "Checks running": ["CI", "Wait for checks to finish"],
  "Checks passed": [MERGER, "Queue or merge it"],
  "Queued to merge": ["the merge program", "Wait for its turn to merge"],
  "On hold": [CHIEF, "Lift the hold or decide next step"],
  "Waiting for you": ["you", "Review and approve it"],
};

const time = (s: { since: string }) => { const t = Date.parse(s.since); return Number.isFinite(t) ? t : Number.POSITIVE_INFINITY; };
const str = (v: unknown) => (typeof v === "string" ? v.trim() : "");
const sameText = (a: string | null | undefined, b: string | null | undefined) => !!a && !!b && a.toLowerCase() === b.toLowerCase();

export function pullRowsOf(rows: DbRow[]): Map<string, PullRow> {
  const out = new Map<string, PullRow>();
  for (const r of rows) {
    if (r.type !== "pull") continue;
    const b = r.body, repo = str(b.repo), number = Number(b.number), head = str(b.head);
    if (!repo || !Number.isSafeInteger(number) || number < 1 || !head) continue;
    const rawStep = str(b.step);
    out.set(`${repo.toLowerCase()}#${number}@${head.toLowerCase()}`, {
      repo, number, ticket: str(b.ticket) || null, head,
      step: PULL_SET.has(rawStep) ? (rawStep as PullStep) : "",
      since: str(b.since) || r.changed, waits_for: str(b.waits_for), hold_reason: str(b.hold_reason),
      checks: str(b.checks), conflict: str(b.conflict), queued: str(b.queued), merged_at: str(b.merged_at),
    });
  }
  return out;
}

export const pullRowFor = (map: Map<string, PullRow>, repo: string, number: number, head: string) =>
  (head ? map.get(`${repo.toLowerCase()}#${number}@${head.toLowerCase()}`) : undefined);

const ROW_ONLY_STEPS = new Set<PullStep>(["Queued to merge", "On hold", "Waiting for you"]);

const earlier = (a: string, b: string) => { const ta = Date.parse(a), tb = Date.parse(b); return Number.isFinite(ta) && (!Number.isFinite(tb) || ta < tb); };

export function parkedMap(parked: DbFacts["parked"] | undefined): Map<string, string> {
  const out = new Map<string, string>();
  for (const h of parked ?? []) {
    const k = `${h.repo}#${h.name}`.toLowerCase(), prev = out.get(k);
    if (prev === undefined || (h.since && earlier(h.since, prev))) out.set(k, h.since ?? "");
  }
  return out;
}

export function holdMatch(parked: Map<string, string>, repo: string, names: (string | number | null | undefined)[]): { held: boolean; since?: string } {
  let held = false, since = "";
  for (const name of names) {
    if (name == null || name === "") continue;
    const hit = parked.get(`${repo}#${name}`.toLowerCase());
    if (hit === undefined) continue;
    held = true;
    if (hit && earlier(hit, since)) since = hit;
  }
  return since ? { held, since } : { held };
}

export function pullStepOf({ row, gh, ghFresh = true, head, headSince, mergedInGit, held, heldSince, draft, workerCi, plain }: PullStepInput): PullStepResult | null {
  const clean = plain ?? ((s: string) => s);
  const sameHead = !!(row && sameText(row.head, head));
  const rowStep: PullStep | "" = sameHead
    ? (row.step || (row.conflict === "yes" ? "Clashes with main" : row.checks === "failed" ? "A check failed" : row.checks === "running" ? "Checks running" : row.queued === "yes" ? "Queued to merge" : row.checks === "passed" ? "Checks passed" : ""))
    : "";
  if (gh?.merged || mergedInGit) return { step: "Merged", merged: true, fromRow: false };
  if (sameHead && (rowStep === "Merged" || row.merged_at)) return { step: "Merged", merged: true, fromRow: true };
  const liveGh = gh && ghFresh ? gh : undefined;
  const fallback = gh?.updatedAt || headSince || gh?.createdAt || "";
  const sinceFor = (step: Exclude<PullStep, "Merged">, primary?: string) =>
    primary || (sameHead && rowStep === step && row?.since ? row.since : "") || fallback;
  const queuedNote = sameHead && row.queued === "yes" ? "Also queued to merge" : undefined;
  const fromPullRow = (): PullStepResult => {
    const step = rowStep as Exclude<PullStep, "Merged">;
    const [defaultWho, next] = STEP_META[step];
    const who = WAITS_FOR[row!.waits_for] ?? defaultWho;
    const since = row!.since || fallback;
    const reason = row!.hold_reason ? clean(row!.hold_reason) : "";
    const note = reason || (row!.queued === "yes" && step !== "Queued to merge" ? "Also queued to merge" : undefined);
    return { step, who, next, since, ...(note ? { note } : {}), fromRow: true };
  };
  if (liveGh?.conflict) return { step: "Clashes with main", who: STEP_META["Clashes with main"][0], next: STEP_META["Clashes with main"][1], since: sinceFor("Clashes with main"), ...(queuedNote ? { note: queuedNote } : {}), fromRow: false };
  if (liveGh?.ci === "red") return { step: "A check failed", who: STEP_META["A check failed"][0], next: STEP_META["A check failed"][1], since: sinceFor("A check failed", liveGh.ciSince), ...(queuedNote ? { note: queuedNote } : {}), fromRow: false };
  if (liveGh?.ci === "running") return { step: "Checks running", who: STEP_META["Checks running"][0], next: STEP_META["Checks running"][1], since: sinceFor("Checks running", liveGh.ciSince), ...(queuedNote ? { note: queuedNote } : {}), fromRow: false };
  if (sameHead && rowStep && (ROW_ONLY_STEPS.has(rowStep) || !liveGh || (liveGh.ci === "none" && !liveGh.draft && rowStep !== "Draft"))) return fromPullRow();
  const ci = gh ? gh.ci : workerCi;
  if (gh?.conflict) return { step: "Clashes with main", who: STEP_META["Clashes with main"][0], next: STEP_META["Clashes with main"][1], since: sinceFor("Clashes with main"), ...(queuedNote ? { note: queuedNote } : {}), fromRow: false };
  if (ci === "red") return { step: "A check failed", who: STEP_META["A check failed"][0], next: STEP_META["A check failed"][1], since: sinceFor("A check failed", gh?.ciSince), ...(queuedNote ? { note: queuedNote } : {}), fromRow: false };
  if (ci === "running") return { step: "Checks running", who: STEP_META["Checks running"][0], next: STEP_META["Checks running"][1], since: sinceFor("Checks running", gh?.ciSince), ...(queuedNote ? { note: queuedNote } : {}), fromRow: false };
  if (held) return { step: "On hold", who: STEP_META["On hold"][0], next: STEP_META["On hold"][1], since: sinceFor("On hold", heldSince), ...(queuedNote ? { note: queuedNote } : {}), fromRow: false };
  if (gh?.draft || (draft && ci === "green")) return { step: "Draft", who: STEP_META.Draft[0], next: STEP_META.Draft[1], since: sinceFor("Draft"), fromRow: false };
  if (ci === "green") return { step: "Checks passed", who: STEP_META["Checks passed"][0], next: STEP_META["Checks passed"][1], since: sinceFor("Checks passed", gh?.ciSince), fromRow: false };
  return null;
}

const isNewer = (a?: string | null, b?: string | null) => {
  const ta = Date.parse(a ?? ""), tb = Date.parse(b ?? "");
  return Number.isFinite(ta) && (!Number.isFinite(tb) || ta > tb);
};

export function resolveHead(ghFresh: boolean, dbHead: string | undefined, ghHead: string | undefined, dbAt?: string | null, ghAt?: string | null) {
  if (ghFresh) return { head: ghHead || dbHead || "", staleGh: false };
  if (dbHead && ghHead && !sameText(dbHead, ghHead)) {
    return isNewer(dbAt, ghAt) ? { head: dbHead, staleGh: true } : { head: ghHead, staleGh: false };
  }
  return { head: ghHead || dbHead || "", staleGh: false };
}

export function wayOf(db: DbFacts | null, prs: Pr[], titleOf: (key: string) => string | null, live?: WayLive): Way {
  const groups = new Map<string, WayStep[]>(), none: WayRow[] = [], rows = new Map((db?.prs ?? []).map((p) => [`${p.repo}#${p.number}`, p]));
  const pullRows = pullRowsOf(db?.rows ?? []), parked = parkedMap(db?.parked);
  const add = (who: string, step: WayStep) => groups.set(who, [...(groups.get(who) ?? []), step]);
  let landed = 0;
  const ghFresh = live?.ghFresh ?? true;
  for (const pr of prs) {
    const ref = `${pr.repo}#${pr.number}`, { head: dbHead } = rows.get(ref) ?? {};
    const mineRepo = sameText(pr.repo, live?.slug), rawGh = mineRepo ? live?.github?.get(pr.number) : undefined;
    const { head, staleGh } = resolveHead(ghFresh, dbHead, rawGh?.head, db?.headSeen?.get(ref) ?? db?.headSince?.get(ref), live?.ghAt);
    const gh = staleGh ? undefined : rawGh;
    const pRow = pullRowFor(pullRows, pr.repo, pr.number, head);
    const ticket = pr.ticket ?? (pRow?.ticket && titleOf(pRow.ticket) ? pRow.ticket : null);
    const row: WayRow = { repo: pr.repo, number: pr.number, ticket, title: ticket && titleOf(ticket) };
    const hold = holdMatch(parked, pr.repo, [pr.number, pr.ticket, ticket]);
    const held = pr.ci !== "red" && pr.ci !== "running" && pr.step !== "review/conflict" && hold.held;
    const derived = pullStepOf({ row: pRow, gh, ghFresh, head, headSince: db?.headSince?.get(ref), mergedInGit: mineRepo && !!live?.merged?.has(pr.number), held, heldSince: hold.since, draft: gh ? gh.draft : pr.draft, workerCi: pr.ci, plain: live?.plain });
    if (derived && "merged" in derived) { landed++; continue; }
    if (derived) {
      add(derived.who, { ...row, said: derived.step, next: derived.next, since: derived.since, ...(derived.note ? { note: derived.note } : {}) });
      continue;
    }
    none.push(row);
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
