// The step of a ticket, the kind of a session, the owed rule and the model of the Status page. Pure: no file, clock or network.
import { createHash } from "node:crypto";
import type { T3Node } from "./agui-web/src/fleet-model";
import type { LedgerRow, OwedItem, PrRead } from "./board";
import CHAIN from "./public/chain-w21.json";
import UI from "../lib/ui-names.json";
import { bucketOf, isOpen, versionOf, type Ver } from "./roadmap";
import { liveRows, operatorItems } from "./status-asks";
import { PR_REF, RECORD_LIMIT, type DbFacts, type DbRow } from "./status-db";
import type { GhPr } from "./status-github";
import { topOf } from "./status-top";
import { needsOf, workOf } from "./status-work";
import { alertsOf } from "./status-alerts";
import { offTrackBlockersOf } from "./status-blockers";
import { stageOf, waitOf } from "../state/order-tables.mjs";
import type { Base, Closed, GateRuns, MainCi, MergedPr, Note, OperatorPart, Order, OrderPlace, OrderState, OtherLive, Outside, Pr, PrChecks, PrHold, ReviewFinding, Session, Src, SrcId, StatusModel, StepId, Ticket, TicketMore, TrackerKind } from "./status-types";
import type { Read, Waits } from "./status-waits";
import { branchesOf } from "./status-branches";
import type { BranchRow, GateAnswer } from "./status-db";
import { holdMatch, parkedMap, pullRowFor, pullRowsOf, pullStepOf, recordLines, resolveHead, wayOf } from "./status-way";

export type Issue = {
  k: number; p: string; sn: string; cat: string; res: string; fv: string[]; labels: string[]; sector: string; upd: string; title: string;
  blockedBy: string[]; type: string; priority: string; parent: string | null; created: string; proof?: Base["proof"]; finished?: true;
};
export type Recorded = { before?: StepId; building?: StepId; proof?: StepId; blocked?: boolean };
export type StepFacts = { prs: Pr[]; sessions: Session[]; openBlockers: string[]; held: boolean; record?: Recorded };
export type OwedRow = { kind: string; actor?: string; action?: string };
/** null = the source never gave anything. slug is the repository the worker records and git belong to. */
export type Facts = {
  jira: { issues: Map<string, Issue>; versions: Ver[]; current: string | null } | null;
  db: DbFacts | null;
  git: Map<string, MergedPr[]> | null;
  t3: T3Node[] | null;
  workers: PrRead["prs"] | null;
  promises: { list: StatusModel["promises"]; of: Map<string, number> } | null;
  owed: LedgerRow[] | null;
  /** What the Shift page finds for the operator outside the ledger. */
  questions?: OwedItem[] | null;
  outsideMissing?: boolean;
  outsideReading?: boolean;
  specsRead?: boolean;
  waits?: Waits;
  branches?: BranchRow[] | "unread" | null;
  /** The open pull requests of slug, as GitHub gave them. */
  github: Map<number, GhPr> | null;
  /** What is handed in to be merged: the version of each pull request. Absent = nothing is handed in on this machine. */
  handedIn?: Map<number, string> | null;
  /** The overlay of the fill-order record, as its own export gave it. */
  order?: { title: string; rows: { title: string; keys: string[] }[]; unread?: true } | null;
  /** The newest merged pull requests, newest first, each with its local day. */
  recent?: MergedPr[];
  mainCi?: MainCi | null;
  prChecks?: PrChecks | null;
  redact?: (s: string) => string;
  /** redact, and no file path. */
  plain?: (s: string) => string;
  sources: Record<SrcId, Src>;
  tracker?: TrackerKind;
  slug: string | null;
  /** What reviewers and judges answered, and how changes came back before the merge; null while that is read. */
  turns?: GateAnswer[] | null;
  /** The answer is for somebody who is not the operator of this install. */
  userView?: boolean;
};
export class UnknownVersion extends Error {}
export const NO_VERSION = "none";

const LABELS = UI.stepLabels as Record<string, string>, OTHER = UI.otherLabels as Record<string, string>;
const uiStep = (internal: string) => UI.steps.find((s) => s.internal === internal)?.ui ?? internal;
type Row = [stage: keyof typeof UI.stageLabels, steps: [name: string, live: boolean][]];
const STAGES: Row[] = [
  ["todo", [["backlog", true], ["design", true], ["sign", true], ["signed", true], ["ready", true], ["waits", true], ["held", true], ["locked", true], ["part", true], ["last", true], ["proof", true], ["decide", true], ["brief", false]]],
  ["agent", [["dispatch", false], ["building", true], ["blocked", true], ["testing", false], ["stuck", false], ["parked", false]]],
  ["built", [["slot", false], ["vm", false], ["local", false], ["fix", false], ["prepush", false], ["rebase", false], ["held", false]]],
  ["review", [["open", true], ["threads", false], ["conflict", true]]],
  ["checks", [["running", true], ["failing", true], ["unknown", true], ["parked", true]]],
  ["go", [["green", true], ["queue", true], ["ready", false], ["check", false], ["judge", false], ["signed", true]]],
  ["done", [["merged", true], ["dropped", true], ["wrapped", false]]],
];
const PR_ORDER: StepId[] = ["checks/unknown", "review/open", "review/conflict", "checks/running", "checks/failing", "checks/parked", "go/green", "go/signed", "go/queue"];
const JIRA_ACTIVE: Partial<Record<ReturnType<typeof bucketOf>, StepId>> = { prog: "agent/building", rev: "review/open", ci: "checks/running" };
const PHASES: [label: string, step: StepId][] = [["phase:design", "todo/design"], ["phase:ready", "todo/signed"], ["phase:sliced", "todo/part"], ["phase:build", "todo/part"], ["phase:last-step", "todo/last"]];
const PART_LABELS = new Set(PHASES.filter(([, step]) => step === "todo/part").map(([label]) => label));
const CHIEF_HOLDS = new Set(["operator", "gate", "unspecified", "date"]);
const HELD_STEPS = new Set<StepId>(["todo/held", "todo/locked", "todo/waits"]), REPLACEABLE = new Set<StepId>(["checks/unknown", "review/open", "go/green"]);
const TRACKERS: Record<TrackerKind, string> = { jira: "Jira", github: "GitHub", local: "The ticket list", none: "The ticket list" };
const trackerOnly = (kind: TrackerKind = "jira") => `${TRACKERS[kind]} says so; no building session or pull request seen`;

const furthest = (prs: Pr[]) => prs.reduce((a, p) => (PR_ORDER.indexOf(p.step) > PR_ORDER.indexOf(a) ? p.step : a), PR_ORDER[0]);

export function stepOf(issue: Issue, facts: StepFacts): StepId {
  const bucket = bucketOf(issue), runs = (kind: Session["kind"]) => facts.sessions.some((s) => s.kind === kind);
  const inDesign = issue.labels.includes("phase:design"), building = runs("build") && !inDesign;
  if (!isOpen(bucket)) return bucket === "wont" ? "done/dropped" : "done/merged";
  if (facts.prs.length) return furthest(facts.prs);
  if (building) return "agent/building";
  const said = JIRA_ACTIVE[bucket];
  if (said && !(bucket === "prog" && (inDesign || runs("design")))) return (said === "agent/building" && facts.record?.building) || said;
  if (/^backlog$/i.test(issue.sn.trim())) return "todo/backlog";
  if (facts.record?.before) return facts.record.before;
  if (facts.record?.blocked) return "agent/blocked";
  if (facts.openBlockers.length || facts.held) return "todo/waits";
  if (facts.record?.proof) return facts.record.proof;
  const phase = PHASES.find(([label]) => issue.labels.includes(label));
  if (phase) return phase[1];
  return runs("design") ? "todo/design" : "todo/ready";
}

const KIND_WORDS: [Session["kind"], string[]][] = [
  ["build", ["build", "builder", "ship", "shipper", "fix", "implement", "implementer", "execute", "unblock", "merge"]],
  ["review", ["critic", "judge", "reader", "review", "reviewer"]],
  ["design", ["spec", "design", "plan", "minerva", "research"]],
];
const KIND_OF = new Map(KIND_WORDS.flatMap(([kind, words]) => words.map((w) => [w, kind] as const)));
const kindsIn = (text: string) => (text.replace(/\b[A-Z][A-Z0-9]*-\d+\b/g, " ").toLowerCase().match(/[a-z0-9_]+/g) ?? []).flatMap((w) => KIND_OF.get(w) ?? []);

/** The listed word that comes first in the title decides. "Minerva Plan Critic r1: …" is the one exception. */
export function sessionKind(node: { title: string; role: string }): Session["kind"] {
  const kind = kindsIn(node.title)[0];
  if (kind === "design" && kindsIn(node.title.split(/[:([]/)[0]).includes("review")) return "review";
  return kind ?? (node.role === "chief" ? "chief" : "other");
}

/** The rule of scripts/handover/chief-kit/close-facts.sh. */
export function isOwedProof(row: OwedRow): boolean {
  return (row.kind === "proof" && !row.action) || (row.kind === "step" && row.actor === "proof");
}

const stepOfRecord = { red: "checks/failing", running: "checks/running", green: "go/green" } as const;
const same = (a: string | null, b: string | null) => !!a && !!b && a.toLowerCase() === b.toLowerCase();

const keysIn = (text: string, any = false) => (text.match(any ? /\b[a-z][a-z0-9]*-\d+/gi : /\b[A-Z][A-Z0-9]*-\d+\b/g) ?? []).map((k) => k.toUpperCase());

const ROW_STEP: Partial<Record<NonNullable<Pr["pullStep"]>, StepId>> = {
  Draft: "review/open",
  "Clashes with main": "review/conflict",
  "A check failed": "checks/failing",
  "Checks running": "checks/running",
  "Checks passed": "go/green",
  "Queued to merge": "go/queue",
  "On hold": "checks/parked",
  "Waiting for you": "checks/parked",
};

const ROW_CI: Partial<Record<NonNullable<Pr["pullStep"]>, Pr["ci"]>> = {
  "A check failed": "red",
  "Checks running": "running",
  "Checks passed": "green",
  "Queued to merge": "green",
};
const CHECKS_CI: Record<string, Pr["ci"]> = { failed: "red", running: "running", passed: "green", none: "none" };

const TICKET_HOLD_WORDS: Record<string, string> = {
  operator: "Waiting for operator decision",
  "file-collision": "Waiting on a file held by another change",
  "chain-order": "Waiting on chain order",
  gate: "Held at a gate",
  date: "Held until a review date",
  unspecified: "Ticket hold",
};

/** GitHub decides what a pull request waits for. Without its word a worker record of the same head does, and without both the step says that nobody knows. */
function openPrs(f: Facts, known: (key: string) => boolean, merged?: Set<number>, plain?: (s: string) => string): Pr[] {
  const ci = new Map<string, keyof typeof stepOfRecord>(), worst = ["green", "running", "red"];
  for (const p of Object.values(f.workers ?? {}).flat()) {
    if (!(p.ci in stepOfRecord) || !p.head) continue;
    const id = `${p.pr}@${p.head}`, word = p.ci as keyof typeof stepOfRecord;
    if (worst.indexOf(word) > worst.indexOf(ci.get(id) ?? "")) ci.set(id, word);
  }
  const signed = new Set((f.db?.signed ?? []).map((s) => `${s.pr}@${s.head}`)), parked = parkedMap(f.db?.parked);
  const ticketHoldKind = new Map<string, { operator: boolean; kind: string }>();
  for (const h of f.db?.holds ?? []) {
    const prev = ticketHoldKind.get(h.ticket);
    if (!prev || (!prev.operator && h.kind === "operator")) ticketHoldKind.set(h.ticket, { operator: h.kind === "operator", kind: h.kind });
  }
  const cleanText = plain ?? ((s: string) => s), holdWords = (kind: string) => (f.userView && kind === "operator" ? "Waiting for a decision from you" : TICKET_HOLD_WORDS[kind] ?? "Ticket hold");
  const pullRows = pullRowsOf(f.db?.rows ?? []);
  const unread = f.sources.github.state === "reading";
  const saved = f.db?.prs ?? [], { github, slug } = f;
  const own = new Map(saved.filter((p) => same(p.repo, slug)).map((p) => [p.number, p]));
  const rows = github && slug ? [
    ...Array.from(github, ([number, pr]) => {
      const old = own.get(number);
      return { repo: old?.repo ?? slug, number, draft: pr.draft, dbDraft: old?.draft ?? pr.draft, branch: pr.branch, ticket: old?.ticket, head: old?.head ?? "" };
    }),
    ...saved.filter((p) => !same(p.repo, slug) || (f.sources.github.state === "error" && !github.has(p.number))).map((p) => ({ ...p, dbDraft: p.draft })),
  ] : saved.map((p) => ({ ...p, dbDraft: p.draft }));
  const ghFresh = f.sources.github.state === "ok";
  return rows.map((p) => {
    const mine = same(p.repo, f.slug), rawLive = mine ? f.github?.get(p.number) : undefined, ref = `${p.repo}#${p.number}`;
    const { head: prHead, staleGh } = resolveHead(ghFresh, p.head, rawLive?.head, f.db?.headSeen?.get(ref) ?? f.db?.headSince?.get(ref), f.sources.github.at);
    const live = staleGh ? undefined : rawLive;
    const pRow = pullRowFor(pullRows, p.repo, p.number, prHead);
    const word = live ? live.ci : (mine && !unread && ci.get(`${p.number}@${p.head}`)) || "unknown";
    const seen: StepId = live?.conflict ? "review/conflict" : word in stepOfRecord ? stepOfRecord[word as keyof typeof stepOfRecord] : word === "none" ? "review/open" : "checks/unknown";
    const ticket = [p.ticket ?? "", pRow?.ticket ?? "", ...keysIn(p.branch, true), ...keysIn(rawLive?.title ?? ""), ...(rawLive?.closes ?? []).map((n) => `#${n}`)].find(known) ?? null;
    const hold = holdMatch(parked, p.repo, [p.number, p.ticket, ticket]), held = hold.held;
    const prDraft = live ? live.draft : p.dbDraft;
    const derived = pullStepOf({ row: pRow, gh: live, ghFresh, head: prHead, headSince: f.db?.headSince?.get(ref), mergedInGit: mine && !!merged?.has(p.number), held: held && REPLACEABLE.has(seen), heldSince: hold.since, draft: prDraft, workerCi: word, plain });
    const go = mine && !!p.head && (!live?.head || live.head === p.head) && signed.has(`${p.number}@${p.head}`);
    const isDraft = derived && !("merged" in derived) && derived.step === "Draft";
    const baseStep: StepId = !REPLACEABLE.has(seen) ? seen : held ? "checks/parked" : isDraft ? "review/open" : go && !prDraft ? "go/signed" : seen;
    const rowStep = derived && "merged" in derived ? "done/merged" : derived?.fromRow ? ROW_STEP[derived.step] : undefined;
    const step: StepId = rowStep ?? baseStep;
    const draft = derived?.fromRow ? !("merged" in derived) && derived.step === "Draft" : prDraft;
    const note = derived && !("merged" in derived) ? derived.note ?? (derived.fromRow && (derived.step === "On hold" || derived.step === "Waiting for you") ? derived.step : undefined) : undefined;
    const prHold = (): PrHold | undefined => {
      if (derived && "merged" in derived) return undefined;
      const tHold = ticketHoldKind.get(ticket ?? p.ticket ?? "");
      if (pRow && (pRow.step === "On hold" || pRow.step === "Waiting for you" || pRow.hold_reason)) {
        const who = pRow.waits_for === "you" || pRow.step === "Waiting for you" || tHold?.operator ? "you" : "the chief";
        const reason = pRow.hold_reason
          ? cleanText(pRow.hold_reason)
          : tHold
            ? holdWords(tHold.kind)
            : who === "you"
              ? "Waiting for your approval"
              : held ? "Held in the merge queue" : "No hold reason recorded";
        return { reason, who, ...(pRow.since ? { since: pRow.since } : {}) };
      }
      if (live?.awaitingApproval) return { reason: "Waiting for your approval", who: "you", ...(derived?.since ? { since: derived.since } : {}) };
      if (tHold) return { reason: holdWords(tHold.kind), who: tHold.operator ? "you" : "the chief" };
      if (held) return { reason: "Held in the merge queue", who: "the chief", ...(hold.since ? { since: hold.since } : {}) };
      return undefined;
    };
    const explicitHold = prHold();
    const since = derived && !("merged" in derived) && derived.since ? derived.since : undefined;
    const who = derived && !("merged" in derived) && derived.who ? derived.who : undefined;
    const pullStep = derived ? derived.step : undefined;
    const holdInNote = Boolean(
      explicitHold
      && (step === "checks/parked" || pullStep === "On hold" || pullStep === "Waiting for you")
      && note === explicitHold.reason
      && who === explicitHold.who
      && (!explicitHold.since || since === explicitHold.since),
    );
    const rowCi = !ghFresh && derived?.fromRow && !("merged" in derived) ? (ROW_CI[derived.step] ?? CHECKS_CI[pRow?.checks ?? ""]) : undefined;
    const resolvedCi: Pr["ci"] = rowCi ?? word;
    return {
      repo: p.repo, number: p.number, draft, step, ci: resolvedCi,
      ...(note ? { note } : {}),
      ...(explicitHold && !holdInNote ? { hold: explicitHold } : {}),
      ...(since ? { since } : {}),
      ...(who ? { who } : {}),
      ...(pullStep ? { pullStep } : {}),
      ...(live?.awaitingApproval ? { awaitingApproval: true as const } : {}),
      ...(live?.autoMerge ? { autoMerge: true as const } : {}),
      ...(mine && rawLive?.head && f.handedIn?.get(p.number) === rawLive.head ? { handedIn: true as const } : {}),
      ticket,
    };
  });
}

/** A thread that waits for a command or a helper of its own is at work too. */
function runningSessions(f: Facts, prs: Pr[], known: (key: string) => boolean): Map<string, Session[]> {
  const of = new Map<string, Session[]>(), ownPrs = new Map(prs.filter((p) => same(p.repo, f.slug)).map((p) => [p.number, p]));
  for (const n of f.t3 ?? []) {
    if (n.state !== "running" && n.waits !== "command" && n.waits !== "subagent") continue;
    const keys = [n.ticket, ...(n.title.match(/\b[A-Z][A-Z0-9]+-\d+\b/g) ?? [])].filter((k): k is string => !!k && known(k)).slice(0, 1);
    for (const m of n.title.matchAll(/#(\d+)\b/g)) {
      const pr = ownPrs.get(Number(m[1]));
      if (pr?.ticket) keys.push(pr.ticket);
      else if (known(m[0])) keys.push(m[0]);
    }
    if (!keys.length) keys.push(...n.prs.flatMap((p) => (same(/github\.com\/([^/]+\/[^/]+)\/pull\//.exec(p.url)?.[1] ?? null, f.slug) && ownPrs.get(p.number)?.ticket) || []));
    const s: Session = { threadId: n.threadId, title: n.title, kind: sessionKind(n), role: n.role, model: n.model, since: n.createdAt };
    for (const k of new Set(keys)) of.set(k, [...(of.get(k) ?? []), s]);
  }
  return of;
}

const push = <K, V>(of: Map<K, V[]>, k: K, v: V) => { const list = of.get(k); if (list) list.push(v); else of.set(k, [v]); };

function shippedOf(f: Facts, now: number): StatusModel["shipped"] {
  const merged = new Map((f.recent ?? []).filter((m) => now - (m.at ?? 0) < 86_400_000).map((m) => [m.number, m.at!]));
  const took = (f.db?.gone ?? []).filter((g) => same(g.repo, f.slug) && merged.has(g.number!))
    .map((g) => (merged.get(g.number!)! - Date.parse(g.created ?? "")) / 60_000).filter((m) => m >= 0).sort((a, b) => a - b);
  const half = took.length >> 1;
  return took.length ? { minutes: Math.round(took.length % 2 ? took[half] : (took[half - 1] + took[half]) / 2), changes: took.length } : null;
}

function recordsOf(f: Facts): (key: string, holds: string[]) => Recorded {
  const gone = new Set((f.db?.gone ?? []).filter((g) => same(g.repo, f.slug)).map((g) => g.branch));
  const keys = (r: Read | undefined) => new Set((r?.rows ?? []).filter((x) => !x.branch || !gone.has(x.branch)).map((x) => x.key));
  const blocked = keys(f.waits?.blocked), proofs = keys(f.waits?.proofs);
  const findings = new Set((f.questions ?? []).filter((q) => q.source === "operator-critical finding" && q.actor === "operator").map((q) => q.key));
  const recommended = new Set((f.owed ?? []).filter((r) => r.action === "validate-proof").map((r) => r.key));
  return (key, holds) => ({
    before: holds.some((k) => CHIEF_HOLDS.has(k)) ? "todo/held" : holds.includes("file-collision") ? "todo/locked" : findings.has(key) ? "todo/sign" : undefined,
    building: blocked.has(key) ? "agent/blocked" : undefined,
    blocked: blocked.has(key),
    proof: recommended.has(key) ? "todo/decide" : proofs.has(key) ? "todo/proof" : undefined,
  });
}

const holdNote = (kinds: string[]) => uiStep(kinds.some((k) => CHIEF_HOLDS.has(k)) ? "With the chief" : "Behind another change");

/** Without a Jira copy the database decides: its ticket state, its subtasks and its pull requests. */
function stepWithoutJira(state: string, prs: Pr[], held: boolean, openSubtasks: number, partial: boolean, record: Recorded): StepId {
  if (prs.length) return furthest(prs);
  if (state === "wrapped" && !openSubtasks) return "done/merged";
  if (record.before || held) return record.before ?? "todo/waits";
  if (["live", "idle", "parked", "IDLE-HELD"].includes(state)) return record.building ?? "agent/building";
  if (record.blocked) return "agent/blocked";
  if (record.proof) return record.proof;
  return state === "wrapped" || partial ? "todo/part" : "todo/ready";
}
const STATE_NOTE: Record<string, string> = { idle: "Its agent is idle", parked: "Its agent is parked", "IDLE-HELD": "Its agent is idle and held" };

/** The calendar day where this machine is, written year first. */
const localDay = (ms: number) => new Date(ms).toLocaleDateString("sv-SE");
const plural = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;
const SOURCE_NAMES: Record<SrcId, string> = { jira: "the Jira copy", db: "the state database", git: "the merged pull requests", t3: "the live sessions", workers: "the worker records", promises: "the list of what this version promises", owed: "what is owed", github: "GitHub" };
/** The sources that say whether somebody works on a ticket. */
const ROW_SOURCES: SrcId[] = ["jira", "db", "t3", "github", "git"];

const RESIDUAL_LABEL = /(^|-)residual(-|$)/;
const isRemainder = (labels: string[]) => labels.includes("remainder");
const isResidual = (labels: string[]) => !isRemainder(labels) && labels.some((l) => RESIDUAL_LABEL.test(l));
const PLACES: OrderPlace[] = ["front", "behind", "parked"];
function linesOf(rows: DbRow[], plain: (s: string) => string = (s) => s) {
  const placed = rows.filter((r) => PLACES.includes(r.state as OrderPlace));
  placed.sort((a, b) => PLACES.indexOf(a.state as OrderPlace) - PLACES.indexOf(b.state as OrderPlace) || Number(a.body.rank) - Number(b.body.rank));
  return placed.map((r) => ({
    title: plain(String(r.body.what)), keys: String(r.body.tickets ?? "").split(",").map((k) => k.trim()).filter(Boolean), place: r.state as OrderPlace,
    ...(r.body.sentence ? { note: plain(String(r.body.sentence)) } : {}),
    ...waitWords(r.body, plain),
  }));
}

const LET_GO = /^LET GO(?::\s*|\s+[—–-](?:\s+|$)|$)/;
/** A state word in front of the sentence, other than one that ends the work. */
const SAYS_OPEN = /^(?!MERGED|LET GO|DONE)[A-Z]{2,}[A-Z ]*:/;
const TYPED: Record<string, OrderState> = { merging: "in review", "being built": "being built" };
/** What a line says about itself: what it waits for in plain words, and the state its chief typed. */
function waitWords(body: DbRow["body"], plain: (s: string) => string): { wait?: string; typed?: OrderState; open?: true } {
  const sentence = typeof body.sentence === "string" ? body.sentence : "";
  const wait = waitOf(typeof body.runs === "string" ? body.runs : ""), stage = stageOf(sentence, false).stage;
  const [, kind, rest] = /^(merged|ended|word):(.+)$/.exec(wait ?? "") ?? [];
  const words = kind === "merged" ? `${rest} to be on main` : kind === "ended" ? "another session to end" : kind === "word" ? `word from ${rest}` : wait;
  return { ...(words ? { wait: plain(words) } : {}), ...(SAYS_OPEN.test(sentence) ? { open: true as const } : {}), ...(stage && TYPED[stage] ? { typed: TYPED[stage] } : {}) };
}

type Verdict = NonNullable<DbFacts["verdicts"]>[number];

function reviewerRoleOf(v: Pick<Verdict, "role" | "name" | "qid">): string {
  const explicit = (v.role ?? "").trim().toLowerCase();
  if (explicit) return explicit;
  const text = `${v.name ?? ""} ${v.qid ?? ""}`.toLowerCase();
  if (/\breader\b|(?:^|[-_])reader(?:$|[-_0-9])/.test(text)) return "reader";
  return "judge";
}

function unresolvedVerdicts(matching: Verdict[]): Verdict[] {
  const latestByRole = new Map<string, Verdict>();
  for (const v of matching) {
    const role = reviewerRoleOf(v);
    const prev = latestByRole.get(role);
    if (!prev || (v.at ?? "") > (prev.at ?? "")) latestByRole.set(role, v);
  }
  return [...latestByRole.values()].filter((v) => v.verdict === "NO-GO");
}

function causesOf(unresolved: Verdict[], plain: (s: string) => string): string | null {
  const causes = [...new Set(unresolved.map((v) => v.cause).filter((c): c is string => Boolean(c)).map(plain))];
  return causes.length ? causes.join("; ") : null;
}

function findingsOf(f: Facts, prs: Pr[], tickets: Ticket[], plain: (s: string) => string): ReviewFinding[] | null {
  if (f.sources.db.state === "error") return null;
  const verdicts = f.db?.verdicts ?? [];
  if (!verdicts.length) return [];
  const dbPrs = new Map((f.db?.prs ?? []).map((p) => [`${p.repo.toLowerCase()}#${p.number}`, p]));
  const repoMatches = (vRepo: string | null, prRepo: string) => !vRepo || same(vRepo, prRepo) || same(vRepo, prRepo.split("/").pop() ?? "");
  const out: ReviewFinding[] = [];
  const seenTickets = new Set<string>();
  const prVerdictsByTicket = new Map<string, Verdict[]>();
  for (const p of prs) {
    const dbPr = dbPrs.get(`${p.repo.toLowerCase()}#${p.number}`);
    const live = same(p.repo, f.slug) ? f.github?.get(p.number) : undefined;
    const head = live?.head || dbPr?.head || "";
    const branch = live?.branch || dbPr?.branch || "";
    const matching = verdicts.filter((v) => {
      if (!repoMatches(v.repo, p.repo)) return false;
      if (head && v.head && v.head !== head) return false;
      if (v.pr !== null) return v.pr === p.number;
      return (Boolean(head) && v.head === head)
        || (Boolean(v.branch) && (v.branch === branch || (Boolean(p.ticket) && v.branch === p.ticket)));
    });
    const sameDashboardRepo = !f.slug || repoMatches(p.repo, f.slug);
    if (p.ticket && matching.length && sameDashboardRepo) {
      const list = prVerdictsByTicket.get(p.ticket) ?? [];
      list.push(...matching);
      prVerdictsByTicket.set(p.ticket, list);
    }
    const unresolved = unresolvedVerdicts(matching);
    if (unresolved.length) {
      out.push({ pr: p.number, repo: p.repo, ticket: p.ticket, cause: causesOf(unresolved, plain) });
      if (p.ticket && sameDashboardRepo) seenTickets.add(p.ticket);
    }
  }
  for (const t of tickets) {
    if (seenTickets.has(t.key)) continue;
    const ticketOnly = verdicts.filter((v) => v.pr === null && v.branch === t.key && (!v.repo || !f.slug || repoMatches(v.repo, f.slug)));
    if (!ticketOnly.length) continue;
    const unresolved = unresolvedVerdicts([...(prVerdictsByTicket.get(t.key) ?? []), ...ticketOnly])
      .filter((v) => v.pr === null);
    if (unresolved.length) {
      out.push({ pr: null, repo: f.slug ?? "", ticket: t.key, cause: causesOf(unresolved, plain) });
      seenTickets.add(t.key);
    }
  }
  return out;
}

const HOUR_MS = 3_600_000;
function gateRunsOf({ db, turns, slug }: Facts, now: number): StatusModel["gateRuns"] {
  const reading = turns === null, own = [...(db?.gates ?? []), ...(turns ?? [])].filter((a) => slug && (a.repo === null || a.repo.toLowerCase() === slug.toLowerCase())), names = new Set(own.map((a) => a.gate));
  const span = (length: number) => {
    const out: Record<string, GateRuns> = {};
    for (const gate of names) {
      const all = own.filter((a) => a.gate === gate), of = all.filter((a) => now - a.at < length), first = Math.min(...all.map((a) => a.at)), causes: Record<string, number> = {};
      if (!of.length) continue;
      const took = of.flatMap((a) => (a.seconds === null ? [] : [a.seconds])).sort((a, b) => a - b), at = (share: number) => took[Math.ceil(took.length * share) - 1] ?? null;
      for (const a of of) if (a.failed && a.cause) causes[a.cause] = (causes[a.cause] ?? 0) + 1;
      out[gate] = { runs: of.length, failed: of.filter((a) => a.failed).length, middle: at(0.5), within: at(0.9), ...(now - first < length - HOUR_MS ? { since: new Date(first).toISOString() } : {}), ...(Object.keys(causes).length ? { causes } : {}) };
    }
    return out;
  };
  return { ...(reading ? { reading } : {}), day: span(24 * HOUR_MS), week: span(7 * 24 * HOUR_MS) };
}

export function buildStatus(f: Facts, version: string | null, now: number): { model: StatusModel; closed: { tag: string; tickets: Closed[] } } {
  const issues = f.jira?.issues ?? new Map<string, Issue>(), list = f.jira?.versions ?? [], db = f.db;
  const versionFor = (i: Issue) => (i.fv.length ? versionOf(i, list) : NO_VERSION);
  const asIs = (s: string) => s, plain = f.plain ?? asIs, today = localDay(now);
  const totals = new Map([...list.map((v) => v.n), NO_VERSION].map((n) => [n, { total: 0, done: 0 }]));
  const keysOf = new Map<string, string[]>(), openChildren = new Map<string, number>();
  for (const [key, i] of issues) {
    const v = versionFor(i), t = totals.get(v ?? ""), bucket = bucketOf(i);
    if (isOpen(bucket) && i.parent) openChildren.set(i.parent, (openChildren.get(i.parent) ?? 0) + 1);
    if (!v || !t) continue;
    push(keysOf, v, key);
    if (bucket !== "wont") t.total++;
    if (bucket === "done") t.done++;
  }
  const name = f.jira ? version ?? f.jira.current ?? NO_VERSION : null;
  if (name !== null && !totals.has(name)) throw new UnknownVersion(name);
  const released = (n: string) => !!list.find((v) => v.n === n)?.rel;

  const dbTickets = new Map((db?.tickets ?? []).map((t) => [t.key, t]));
  if (!f.jira) for (const p of db?.prs ?? []) if (p.ticket && !dbTickets.has(p.ticket)) dbTickets.set(p.ticket, { key: p.ticket, state: "none", malformed: false });
  const known = (key: string) => (f.jira ? issues.has(key) : dbTickets.has(key));
  const mergedPrs = new Set([...(f.recent ?? []).map((m) => m.number), ...Array.from(f.git?.values() ?? []).flat().map((m) => m.number)]);
  const prs = openPrs(f, known, mergedPrs, plain), sessions = runningSessions(f, prs, known);
  const prWords = (p: { draft?: boolean; conflict?: boolean; ci?: string }) => (p.draft ? "draft" : p.conflict ? "conflict" : !p.ci || p.ci === "unknown" || p.ci === "none" ? "open" : `checks ${p.ci}`);
  const livePrs = prs.filter((p) => p.pullStep !== "Merged");
  const ownPrNums = new Set(prs.filter((p) => same(p.repo, f.slug)).map((p) => p.number));
  const extra = [...(f.github ?? [])].filter(([n, g]) => !g.merged && !mergedPrs.has(n) && !ownPrNums.has(n))
    .map(([number, g]) => ({ number, state: prWords(g), ticket: [...keysIn(g.branch, true), ...keysIn(g.title)].find(known) ?? null }));
  const linksPrs = f.sources.github.state === "ok" ? [...livePrs.filter((p) => same(p.repo, f.slug)).map((p) => ({ ...p, state: prWords({ ...p, conflict: p.step === "review/conflict" }) })), ...extra] : null;
  const prTicket = new Map([...prs.filter((p) => same(p.repo, f.slug) && p.ticket).map((p) => [p.number, p.ticket!] as const), ...extra.filter((p) => p.ticket).map((p) => [p.number, p.ticket!] as const)]);
  const rowVersion = !f.jira ? () => null : (key: string | null, rowPrs: number[]) => {
    const k = key ?? rowPrs.map((n) => prTicket.get(n)).find(Boolean) ?? null;
    const i = k ? issues.get(k) : undefined;
    return i ? versionFor(i) ?? i.fv.at(-1)! : NO_VERSION;
  };
  const closedTicket = (key: string) => { const i = issues.get(key); return !!i && !isOpen(bucketOf(i)); };
  const links = { busy: new Set(sessions.keys()), prs: linksPrs, versionOf: rowVersion, closed: closedTicket };
  const work = workOf(db?.rows ?? [], (f.recent ?? []).filter((p) => p.day === today).map((p) => ({ ...p, title: plain(p.title) })), plain, now, links);
  const alerts = alertsOf(db?.rows ?? [], plain);
  for (const p of work?.audit?.pieces ?? []) {
    if (p.ticket && !known(p.ticket)) p.ticket = null;
    const i = p.ticket ? issues.get(p.ticket) : undefined;
    p.version = !f.jira ? null : i ? versionFor(i) ?? i.fv.at(-1)! : p.version && totals.has(p.version) ? p.version : NO_VERSION;
  }
  const marked = new Set((work?.audit?.pieces ?? []).filter((p) => p.state !== "letgo").map((p) => p.ticket));
  const prsOf = new Map<string, Pr[]>(), holdsOf = new Map<string, string[]>(), owedOf = new Map<string, number>();
  /** Every ticket a pull request belongs to: on GitHub it can close several issues. */
  const ticketsOf = (p: Pr) => new Set([...(p.ticket ? [p.ticket] : []), ...(f.tracker === "github" && same(p.repo, f.slug) ? (f.github?.get(p.number)?.closes ?? []).map((n) => `#${n}`).filter(known) : [])]);
  for (const p of prs) if (p.pullStep !== "Merged") for (const t of ticketsOf(p)) push(prsOf, t, p);
  for (const h of db?.holds ?? []) push(holdsOf, h.ticket, h.kind);
  for (const r of f.owed ?? []) if (typeof r.key === "string" && isOwedProof(r as OwedRow)) owedOf.set(r.key, (owedOf.get(r.key) ?? 0) + 1);

  const base = (key: string, step: StepId, i?: Issue): Base => ({
    key, title: i?.title || key, type: i?.type ?? "", priority: i?.priority ?? "", area: i?.sector ?? "", labels: i?.labels ?? [], parent: i?.parent ?? null,
    created: i?.created ?? "", changed: i?.upd ?? "", step, ...(marked.has(key) ? { dropped: true as const } : {}), promise: f.promises?.of.get(key) ?? 0, owed: owedOf.get(key) ?? 0, merged: (f.git?.get(key) ?? []).map((m) => m.number),
    ...(i?.proof ? { proof: i.proof } : {}),
  });
  const tickets: Ticket[] = [], closed: Closed[] = [];
  const add = (b: Base, jira: string, rest: Pick<Ticket, "blockedBy" | "openSubtasks">, note?: string) => {
    if (b.step.startsWith("done/")) closed.push({ ...b, jira });
    else tickets.push({ ...b, jira, ...(note ? { note } : {}), blockedBy: rest.blockedBy, prs: prsOf.get(b.key) ?? [], sessions: sessions.get(b.key) ?? [], openSubtasks: rest.openSubtasks });
  };
  const recordOf = recordsOf(f);
  const isOpenKey = (key: string) => { const i = issues.get(key); return !!i && isOpen(bucketOf(i)); };
  const sourcesIn = (...states: Src["state"][]) => new Intl.ListFormat("en-GB").format(ROW_SOURCES.filter((id) => states.includes(f.sources[id].state)).map((id) => SOURCE_NAMES[id]));
  const cannotRead = sourcesIn("error"), stillReading = sourcesIn("reading"), notHere = sourcesIn("absent", "disabled");
  /** The work rows of a ticket, without the copies of the order lines themselves. */
  const workOn = (key: string) => (db?.rows ?? []).filter((r) => r.type === "work" && !String(r.body.src ?? "").startsWith("order:")
    && (keysIn(String(r.body.where ?? "")).includes(key) || (Array.isArray(r.body.pieces) && r.body.pieces.some((p) => String(p).endsWith(`#${key}`)))));
  const openPieces = new Set((work?.audit?.pieces ?? []).filter((p) => p.state !== "main" && p.state !== "letgo").map((p) => p.ticket));
  /** True when something of a merged ticket is known to be open. */
  const hasRest = (key: string) => issues.get(key)!.labels.some((l) => PART_LABELS.has(l)) || !!db?.partial.has(key) || openChildren.has(key) || holdsOf.has(key) || openPieces.has(key)
    || issues.get(key)!.blockedBy.some(isOpenKey) || (sessions.get(key) ?? []).some((s) => s.kind !== "chief") || workOn(key).some((r) => ["open", "claimed", "running", "waiting"].includes(r.state));
  /** A ticket of any version; null = dropped, so it says nothing about its row. "waits" needs a known blocker or hold, never the mere lack of a sign of work. */
  const orderState = (key: string): OrderState | "unknown" | "landed" | "missing" | null => {
    const i = issues.get(key);
    if (!i) return "missing";
    const own = sessions.get(key) ?? [];
    const step = stepOf(i, { prs: prsOf.get(key) ?? [], sessions: own, openBlockers: i.blockedBy.filter(isOpenKey), held: holdsOf.has(key) });
    if (step === "done/dropped") return null;
    if (step === "done/merged") return "merged";
    if (f.git?.get(key)?.length && !prsOf.has(key) && !(step.startsWith("agent/") && own.some((s) => s.kind === "build"))) return hasRest(key) ? "part on main" : cannotRead || stillReading ? "landed" : "merged";
    if (/^(review|checks|go)\//.test(step)) return "in review";
    if (step.startsWith("agent/")) return "being built";
    if (step === "todo/part" || db?.partial.has(key)) return "part on main";
    return (step === "todo/waits" || i.blockedBy.some(isOpenKey) || holdsOf.has(key)) && f.sources.db.state === "ok" && f.sources.t3.state === "ok" && own.every((s) => s.kind === "chief") ? "waits" : "unknown";
  };
  /** The state of the open rest; the tickets that are on main are counted beside it. */
  const rowState = (states: (OrderState | "unknown" | "landed" | "missing")[]): OrderState | undefined => {
    const rest = states.filter((s) => s !== "merged" && s !== "landed");
    if (!rest.length) return states.length && !states.includes("landed") ? "merged" : undefined;
    if (rest.length < states.length && rest.every((s) => s === "missing")) return "part on main, rest not found";
    return rest.includes("in review") ? "in review" : rest.includes("being built") ? "being built" : rest.every((s) => s === "waits") ? "waits"
      : rest.length < states.length || rest.includes("part on main") ? "part on main" : undefined;
  };
  /** What a row waits for when its line names nothing: the open tickets that block its own, else a hold. */
  const blockedOn = (keys: string[]) => {
    const open = [...new Set(keys.filter(isOpenKey).flatMap((k) => issues.get(k)!.blockedBy.filter(isOpenKey)))];
    if (open.length) return `${open.join(", ")} to be on main`;
    return keys.some((k) => holdsOf.has(k)) ? "a hold on the ticket" : undefined;
  };
  const unseen = notHere && `, and ${notHere} cannot be seen here`;
  const notInJira = (keys: string[]) => {
    const missing = f.jira ? keys.filter((k) => !issues.has(k)).length : 0;
    return !missing ? "" : keys.length === 1 ? "its ticket was not found in the Jira copy" : `${missing} of its ${keys.length} tickets ${missing === 1 ? "was" : "were"} not found in the Jira copy`;
  };
  const whyNotKnown = (keys: string[]) => {
    if (!keys.length) return "the line names no ticket and no state";
    if (cannotRead) return `${cannotRead} could not be read`;
    if (stillReading) return `still reading ${stillReading}`;
    const missing = notInJira(keys);
    if (missing) return missing;
    if (keys.some((k) => sessions.get(k)?.some((s) => s.kind !== "chief"))) return `a session is on it, but nothing is being built yet${unseen}`;
    return `no sign of work on it${unseen}`;
  };
  /** The reason given when the work was let go, else how the ticket was closed. */
  const whyLetGo = (keys: string[]) => [...new Set(keys.map((k) => {
    const why = workOn(k).find((r) => r.body.end === "letgo" && r.body.why)?.body.why, i = issues.get(k)!;
    return why ? plain(String(why)) : `closed in Jira as ${i.res || i.sn}`;
  }))].join("; ");
  /** Every row says a state. A row stays when its tickets say nothing, so the numbers on the page are the record's. */
  const withState = <T extends { keys: string[]; wait?: string; typed?: OrderState; open?: true; note?: string }>({ typed, open, wait, ...r }: T) => {
    const states = r.keys.map(orderState).filter((s) => s !== null), merged = states.filter((s) => s === "merged").length;
    const toClose = r.keys.filter(isOpenKey).length, known = rowState(states);
    const saysLetGo = LET_GO.test(r.note ?? ""), dropped = r.keys.length > 0 && !states.length;
    const state = saysLetGo ? "let go" : (known === "merged" && toClose && (open || wait) ? "part on main" : known) ?? (dropped ? "let go" : wait ? "waits" : typed ?? "not known");
    const on = wait ?? (state === "waits" || state === "part on main" ? blockedOn(r.keys) : undefined);
    const closing = state !== "merged" || !toClose ? undefined : r.keys.length === 1 ? "its ticket to be closed" : `${plural(toClose, "ticket", "tickets")} to be closed`;
    const doubt = cannotRead ? `${cannotRead} could not be read` : stillReading ? `still reading ${stillReading}` : notInJira(r.keys);
    const why = state === "not known" ? whyNotKnown(r.keys) : state === "part on main, rest not found" ? notInJira(r.keys) : state === "let go" ? (dropped ? whyLetGo(r.keys) : r.note!.replace(LET_GO, "") ? undefined : "no reason is written down")
      : state === "part on main" && !on && doubt ? `${doubt}, so more of it may be open` : undefined;
    const unread = state === "not known" && r.keys.length > 0 && !!(cannotRead || stillReading);
    const landed = unread && states.every((s) => s === "merged" || s === "landed");
    return { ...r, state, ...(why ? { why } : {}), ...(unread ? { unread: true as const } : {}), ...(landed ? { landed: true as const } : {}), ...(closing ? { wait: closing } : {}), ...(on && state !== "merged" && state !== "let go" ? { wait: on } : {}), ...(merged && merged < states.length ? { onMain: `${merged} of ${states.length} on main` } : {}) };
  };
  const lines = db?.rows.filter((r) => r.type === "line") ?? [];
  const placed = linesOf(lines, f.plain);
  const order: Order | undefined = placed.length ? { title: "The order of work", rows: placed.map(withState) }
    : !lines.length && f.order && (f.jira || f.order.unread) ? { ...f.order, rows: f.order.rows.map(withState) } : undefined;
  if (f.jira) {
    for (const key of keysOf.get(name!) ?? []) {
      const i = issues.get(key)!, own = { prs: prsOf.get(key) ?? [], sessions: sessions.get(key) ?? [] }, holds = holdsOf.get(key) ?? [];
      const openBlockers = i.blockedBy.filter(isOpenKey), step = stepOf(i, { ...own, openBlockers, held: holds.length > 0, record: recordOf(key, holds) });
      const fromJira = !own.prs.length && step === JIRA_ACTIVE[bucketOf(i)] && !(step === "agent/building" && own.sessions.some((s) => s.kind === "build"));
      add(base(key, step, i), i.sn, { blockedBy: i.blockedBy, openSubtasks: openChildren.get(key) ?? 0 },
        fromJira ? trackerOnly(f.tracker) : HELD_STEPS.has(step) && holds.length ? holdNote(holds) : undefined);
    }
  } else {
    for (const t of dbTickets.values()) {
      const holds = holdsOf.get(t.key) ?? [], openSubtasks = db!.openSubtasks.get(t.key) ?? 0;
      const step = stepWithoutJira(t.state, prsOf.get(t.key) ?? [], holds.length > 0, openSubtasks, db!.partial.has(t.key), recordOf(t.key, holds));
      add(base(t.key, step), "", { blockedBy: [], openSubtasks }, HELD_STEPS.has(step) ? holdNote(holds) : step === "agent/building" ? STATE_NOTE[t.state] : undefined);
    }
  }

  const all = [...tickets, ...closed], shown = new Set(all.map((t) => t.key)), isClosed = new Set(closed.map((t) => t.key));
  const hasOrderLines = placed.length > 0 || (!lines.length && !!f.order && !f.order.unread && f.order.rows.length > 0);
  const linedKeys = new Set(
    placed.length
      ? placed.filter((r) => r.place === "front" || r.place === "behind").flatMap((r) => r.keys)
      : (!lines.length && f.order && !f.order.unread ? f.order.rows.flatMap((r) => r.keys) : []),
  );
  const offTrackBlockers = offTrackBlockersOf({
    issues, versions: list, viewedVersion: name, noVersion: NO_VERSION,
    versionFor: (_key, i) => versionFor(i as Issue),
    tickets, work, hasOrderLines, linedKeys, plain,
  });
  const outside: Record<string, Outside> = {};
  const mention = (key: string, extra?: Pick<Outside, "parent" | "blockedBy">) => {
    const i = issues.get(key);
    if (!i || shown.has(key)) return;
    const v = versionFor(i);
    outside[key] = { ...(outside[key] ?? { title: i.title, type: i.type, version: i.fv.length ? v ?? i.fv.at(-1)! : null, jira: i.sn, done: !isOpen(bucketOf(i)) }), ...extra };
  };
  for (const t of tickets) t.blockedBy.forEach((k) => mention(k));
  for (const t of all) if (t.parent) mention(t.parent);
  if (work) for (const r of [...work.dropped, ...work.unstarted, ...work.running, ...work.waiting]) {
    for (const a of r.after) if ("key" in a) mention(a.key);
  }
  for (const [key, i] of issues) {
    if (shown.has(key)) continue;
    if (i.parent && shown.has(i.parent)) mention(key, { parent: i.parent });
    const waits = isOpen(bucketOf(i)) ? i.blockedBy.filter((k) => shown.has(k)) : [];
    if (waits.length) mention(key, { blockedBy: waits });
  }

  const perStep = new Map<StepId, number>();
  for (const t of all) perStep.set(t.step, (perStep.get(t.step) ?? 0) + 1);
  const n = (s: StepId) => perStep.get(s) ?? 0, dropped = n("done/dropped");
  const reading = f.sources.github.state === "reading", unreadStages = new Set(reading ? ["review", "checks", "go"] : []);
  const shownPrs = tickets.flatMap((t) => t.prs), unread = (p: Pr) => !(same(p.repo, f.slug) && f.github?.has(p.number));
  const isHere = (p: Pr) => [...ticketsOf(p)].some((t) => shown.has(t));
  const openPullRequests: StatusModel["openPullRequests"] = f.github && f.slug ? prs.filter((p) => !unread(p)).map((p) => ({
    ...p, repo: f.slug!, scope: !p.ticket ? "unlinked" : isHere(p) ? "here" : "elsewhere",
    ...(f.github!.get(p.number)?.title ? { title: plain(f.github!.get(p.number)!.title) } : {}), ...(f.github!.get(p.number)?.createdAt ? { opened: f.github!.get(p.number)!.createdAt } : {}),
  })) : null;
  const noDb = !db || f.sources.db.state === "error", missed = (r: Read | undefined) => !r || r.unread;
  const blind: Record<StepId, boolean> = {
    "checks/failing": shownPrs.some((p) => p.ci === "unknown"), "review/conflict": shownPrs.some(unread), "todo/held": noDb, "todo/locked": noDb, "checks/parked": noDb, "go/signed": noDb,
    "agent/blocked": missed(f.waits?.blocked), "todo/proof": missed(f.waits?.proofs),
    "todo/sign": !f.questions || !f.specsRead || name !== f.jira?.current, "todo/decide": !f.owed || f.sources.owed.state === "error",
  };
  const gates = CHAIN.tips.gates as Record<string, string>;
  const tag = createHash("sha256").update(JSON.stringify(closed)).digest("hex").slice(0, 16);
  const outsideSessions = [...sessions].filter(([k]) => !shown.has(k)).flatMap(([, s]) => s.filter((x) => x.kind !== "chief"));
  const isMerged = (key: string) => { const i = issues.get(key); return f.jira ? !!i && bucketOf(i) === "done" : isClosed.has(key); };
  const isShut = (k: string) => (f.jira ? issues.has(k) && !isOpenKey(k) : isClosed.has(k)), owing = liveRows(f.owed ?? [], isShut);
  const found = operatorItems(owing.rows, f.questions ?? null, (key) => issues.get(key)?.title);
  const needs = work?.lists.needs ? { ready: needsOf(db!.rows, f.redact ?? asIs, plain), notReady: [...found.notReady, ...found.ready.map((a) => ({ id: a.id, key: a.key, text: a.text, reason: "not on the list" }))] } : found;
  const ledger = f.sources.owed, owed: StatusModel["owed"] = work?.lists.needs ? { state: f.sources.db.state === "error" || work.failed?.needs ? "failed" : "ok", ...(f.sources.db.reason ? { reason: f.sources.db.reason } : {}), ...(work.needsLost ? { outsideMissing: true as const } : {}) } : {
    state: ledger.state === "error" ? "failed" : ledger.state === "absent" ? "absent" : "ok",
    ...(ledger.reason ? { reason: ledger.reason } : {}), ...(f.outsideMissing ? { outsideMissing: true as const } : {}),
  };
  const parts = [...(reading ? ["github" as const] : []), ...(f.outsideReading && ledger.state !== "error" ? ["questions" as const] : [])];
  if (parts.length) owed.reading = parts;
  const otherLive: OtherLive[] = [];
  if (f.jira) {
    for (const [key, i] of issues) {
      if (shown.has(key) || !isOpen(bucketOf(i))) continue;
      const v = versionFor(i);
      if (!v || !totals.has(v)) continue;
      const ownPrs = prsOf.get(key) ?? [], ownSessions = sessions.get(key) ?? [], holds = holdsOf.get(key) ?? [];
      const step = stepOf(i, { prs: ownPrs, sessions: ownSessions, openBlockers: i.blockedBy.filter(isOpenKey), held: holds.length > 0, record: recordOf(key, holds) });
      if (step.startsWith("done/")) continue;
      otherLive.push({
        key, title: i.title || key, version: v, step, prs: ownPrs, sessions: ownSessions, changed: i.upd,
        type: i.type, priority: i.priority, area: i.sector, labels: i.labels,
        parent: i.parent && issues.get(i.parent)?.type === "Epic" ? i.parent : null,
        jira: i.sn, promise: f.promises?.of.get(key) ?? 0, owed: owedOf.get(key) ?? 0, ...(marked.has(key) ? { dropped: true as const } : {}),
      });
    }
  }
  const model: StatusModel = {
    top: topOf(db?.rows ?? [], db?.orderLog === null ? null : db?.orderLog ?? [], plain, now),
    desks: (f.t3 ?? []).map(({ title, queue }) => ({ title, queue: queue ?? null })),
    order: order ?? null,
    work,
    ...(alerts.length ? { alerts } : {}),
    generatedAt: new Date(now).toISOString(), closedTag: tag, jiraBase: null, prBase: f.slug ? `https://github.com/${f.slug}` : null,
    version: name === null ? null : { name, released: released(name) },
    versions: f.jira ? [...totals].map(([v, t]) => ({ name: v, released: released(v), total: t.total, done: t.done })) : [],
    ...(f.tracker && f.tracker !== "jira" ? { tracker: f.tracker } : {}),
    sources: f.sources,
    owedLabel: LABELS["done/owed"],
    stages: STAGES.map(([id, steps]) => ({ id, label: UI.stageLabels[id], gate: OTHER[`gate/${id}`], gateWhy: gates[id],
      ...(unreadStages.has(id) ? { unread: true as const } : {}),
      steps: steps.map(([s, live]) => ({ id: `${id}/${s}` as StepId, label: reading && `${id}/${s}` === "checks/unknown" ? OTHER["reading/checks"] : LABELS[`${id}/${s}`], live, count: live && !unreadStages.has(id) && (n(`${id}/${s}`) || !blind[`${id}/${s}`]) ? n(`${id}/${s}`) : null })) })),
    counts: {
      total: all.length - dropped, done: n("done/merged"), dropped, open: tickets.length,
      remainder: tickets.filter((t) => isRemainder(t.labels)).length, residual: tickets.filter((t) => isResidual(t.labels)).length,
      owed: all.filter((t) => t.owed > 0 && t.step !== "done/dropped").length,
      openPrs: prs.filter(isHere).length, ciUnknown: reading ? 0 : shownPrs.filter((p) => p.ci === "unknown").length,
      elsewhere: { prs: prs.filter((p) => p.ticket && !isHere(p)).length, sessions: new Set(outsideSessions.map((s) => s.threadId)).size },
    },
    openPullRequests, ...(f.handedIn ? { handIn: true as const } : {}),
    reviewFindings: findingsOf(f, openPullRequests ?? prs, tickets, plain),
    mainCi: f.mainCi === undefined ? { running: [], red: [] } : f.mainCi,
    prChecks: f.prChecks ?? null,
    gateRuns: gateRunsOf(f, now),
    ...(f.jira ? { otherLive } : {}),
    shipped: shippedOf(f, now),
    way: db || f.github ? wayOf(db, prs, (key) => issues.get(key)?.title ?? null, { slug: f.slug, github: f.github, ghFresh: f.sources.github.state === "ok", ghAt: f.sources.github.at, merged: mergedPrs, plain }) : null,
    branches: branchesOf(f.branches ?? null, f.t3 ?? [], (key) => issues.get(key)?.title ?? null, f.plain ?? String, f.redact ?? String, f.slug),
    promises: f.promises?.list ?? [], tickets, outside,
    ...(offTrackBlockers.length ? { offTrackBlockers } : {}),
    loosePrs: prs.filter((p) => !p.ticket || isClosed.has(p.ticket)),
    notes: notesOf(f, prs, { closed: (k) => (f.jira ? !isOpenKey(k) : isClosed.has(k)), merged: isMerged }, owedOf, owing.noCause, now),
    asks: needs.ready, notReady: needs.notReady, owed,
  };
  return { model, closed: { tag, tickets: closed } };
}

/** Steps that only the operator's own records can fill. */
const OPERATOR_STEPS = new Set<StepId>(["todo/sign", "todo/proof", "todo/decide", "agent/blocked"]);
/** The state word in front of what a chief wrote beside a line: "MERGED" of "MERGED: on main since noon". */
const STATE_WORD = /^[A-Z]{2,}(?: [A-Z]{2,})*(?=:|\s+[—–-](?:\s|$)|$)/;
const wordOnly = (note?: string) => { const word = STATE_WORD.exec(note ?? "")?.[0]; return word ? { note: word } : {}; };
/** The same answer for somebody who is not the operator: their tickets, pull requests and work, and nothing of what only the operator acts on or what a chief noted beside a line. */
export function userAnswer(model: StatusModel): Omit<StatusModel, keyof OperatorPart> {
  const { asks: _asks, notReady: _notReady, notes: _notes, owed: _owed, desks: _desks, work, top, order, sources: { owed: _ledger, promises: _promises, ...sources }, ...rest } = model;
  const own = work && (({ needsLost: _lost, lists: { needs: _list, ...lists }, failed, ...w }) => {
    const { needs: _failed, ...others } = failed ?? {};
    return { ...w, ...(w.audit ? { audit: { ...w.audit, pieces: w.audit.pieces.map((p) => (p.state === "letgo" ? { ...p, note: "" } : p)) } } : {}), lists, ...(Object.keys(others).length ? { failed: others } : {}) };
  })(work);
  return { ...rest, userView: true, work: own,
    top: top && { ...top, front: top.front.map(({ note, ...line }) => ({ ...line, ...wordOnly(note) })), changed: null },
    order: order && { ...order, rows: order.rows.map(({ note, why, ...row }) => ({ ...row, ...wordOnly(note), ...(why && row.state !== "let go" ? { why } : {}) })) },
    sources: sources as StatusModel["sources"], stages: model.stages.map((s) => ({ ...s, steps: s.steps.filter((x) => !OPERATOR_STEPS.has(x.id)) })) };
}

function notesOf(f: Facts, prs: Pr[], is: Record<"closed" | "merged", (key: string) => boolean>, owedOf: Map<string, number>, noCause: string[], now: number): Note[] {
  const refOf = (p: { repo: string; number: number }) => `${p.repo}#${p.number}`, uniq = (l: string[]) => [...new Set(l)];
  const failing = prs.filter((p) => p.ci === "red" && p.pullStep !== "Merged"), holds = f.db?.holds ?? [];
  const inThread = new Set((f.t3 ?? []).flatMap((t) => [...t.prs.map((p) => p.number), ...[...t.title.matchAll(/#(\d+)\b/g)].map((m) => Number(m[1]))]));
  const bots = new Set((f.db?.prs ?? []).filter((p) => /dependabot/i.test(p.author) || p.branch.startsWith("dependabot/")).map(refOf));
  const hasAgent = (p: Pr) => same(p.repo, f.slug) && (inThread.has(p.number) || !!f.github?.get(p.number)?.bot);
  const unowned = f.sources.github.state === "reading" ? [] : prs.filter((p) => !p.ticket && !bots.has(refOf(p)) && !hasAgent(p)).map(refOf);
  const expired = holds.filter((h) => h.reviewBy !== null && Date.parse(h.reviewBy) <= now), malformed = (f.db?.tickets ?? []).filter((t) => t.malformed).map((t) => t.key);
  const waiting = uniq(holds.filter((h) => CHIEF_HOLDS.has(h.kind) && !is.closed(h.ticket)).map((h) => h.ticket));
  const owing = [...owedOf.keys()].filter(is.merged);
  const bad = (Object.keys(SOURCE_NAMES) as SrcId[]).filter((id) => f.sources[id].state === "error" || (f.sources[id].state === "ok" && f.sources[id].stale));
  const nameOf = (id: SrcId) => (id === "jira" && f.tracker && f.tracker !== "jira" ? (f.tracker === "github" ? "the issues on GitHub" : "the ticket list") : SOURCE_NAMES[id]);
  const note = (id: string, tone: Note["tone"], refs: string[], n: number, one: string, many: string): Note[] => (n ? [{ id, kind: id, tone, text: plural(n, one, many), n, refs }] : []);
  return [
    ...note("failing-checks", "bad", uniq(failing.map((p) => p.ticket ?? refOf(p))), failing.length, "open pull request has failing checks", "open pull requests have failing checks"),
    ...note("sources", "bad", bad, bad.length, `source failed or is old: ${bad.map(nameOf).join(", ")}`, `sources failed or are old: ${bad.map(nameOf).join(", ")}`),
    ...note("unowned-prs", "warn", unowned, unowned.length, "open pull request has no ticket or agent", "open pull requests have no ticket or agent"),
    ...note("expired-holds", "warn", uniq(expired.map((h) => h.ticket)), expired.length, "hold is past its review date", "holds are past their review date"),
    ...note("chief-decision", "warn", waiting, waiting.length, "ticket waits for the chief’s decision", "tickets wait for the chief’s decision"),
    ...note("owed-proofs", "info", owing, owing.length, "finished ticket still owes a proof", "finished tickets still owe a proof"),
    ...note("no-cause", "info", noCause, noCause.length, "notice has no cause named", "notices have no cause named"),
    ...note("malformed", "info", malformed, malformed.length, "record cannot be read", "records cannot be read"),
  ];
}

/** The running sessions of one ticket, tied to it the way the list ties them. */
export function ticketSessions(f: Facts, key: string): Session[] {
  const inDb = (k: string) => !!(f.db?.tickets.some((t) => t.key === k) || f.db?.prs.some((p) => p.ticket === k));
  const known = (k: string) => (f.jira ? f.jira.issues.has(k) : inDb(k));
  return runningSessions(f, openPrs(f, known), known).get(key) ?? [];
}

/** One ticket of any version, or one pull request as owner/name#12, for its own page. */
export function ticketMore(f: Facts, key: string): TicketMore | null {
  const merged = f.git?.get(key) ?? [], i = f.jira?.issues.get(key), pr = PR_REF.exec(key), read = f.db?.record?.about === key ? f.db.record : null;
  const record = read ? { record: { lines: recordLines(read), limit: read.cut ? RECORD_LIMIT : null } } : {};
  if (pr) return read?.events.length === 0 ? null : { key, title: `Pull request #${pr[2]}`, type: "", jira: "", version: null, done: false, merged, ...record };
  if (i) return { key, title: i.title, type: i.type, jira: i.sn, version: i.fv.length ? versionOf(i, f.jira!.versions) ?? i.fv.at(-1)! : null, done: !isOpen(bucketOf(i)), merged, ...record };
  const bare = read?.events.length ? { key, title: key, type: "", jira: "", version: null, done: false, merged, ...record } : null;
  if (f.jira) return bare;
  const own = buildStatus(f, null, 0), t = [...own.model.tickets, ...own.closed.tickets].find((x) => x.key === key);
  return t ? { key, title: key, type: "", jira: "", version: null, done: t.step.startsWith("done/"), merged, ...record } : bare;
}
