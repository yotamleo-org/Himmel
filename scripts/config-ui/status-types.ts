// The answer of GET /api/status: what the server joins and the four views draw.
/** Where the tickets come from. none = no tracker is set up. */
export type TrackerKind = "jira" | "github" | "local" | "none";
export type SrcState = "ok" | "absent" | "disabled" | "error" | "reading";
export type Src = { state: SrcState; reason?: string; at?: string; stale: boolean };
export type SrcId = "jira" | "db" | "git" | "t3" | "workers" | "promises" | "owed" | "github";
/** "review/open" */
export type StepId = `${string}/${string}`;
export type PullStep = "Draft" | "Checks running" | "A check failed" | "Clashes with main" | "Checks passed" | "Queued to merge" | "On hold" | "Waiting for you" | "Merged";
export type PrHold = { reason: string; who?: string; since?: string };
export type Pr = { repo: string; number: number; draft: boolean; step: StepId; ci: "green" | "running" | "red" | "none" | "unknown"; note?: string; hold?: PrHold; ticket: string | null; since?: string; pullStep?: PullStep; who?: string; awaitingApproval?: true; autoMerge?: true; handedIn?: true };
export type ReviewFinding = { pr: number | null; repo: string; ticket: string | null; cause: string | null };
export type MainCiRun = { id: number; workflow: string; status: string; conclusion?: string | null; at: string | null };
export type RedMainItem = { id: string; runId: number | null; workflow: string; commit: string; checks: string[] };
/** What the checks of the newest pushes to pull requests did: how many failed, the middle time and what nine of ten stayed under. */
export type PrChecks = { pushes: number; failed: number; minutes: number; within: number };
/** What a gate said in one span of time. The times are seconds, null where none is known. since: the first answer, where the span is longer than what was written down. causes: how often each cause made it fail. */
export type GateRuns = { runs: number; failed: number; middle: number | null; within: number | null; since?: string; causes?: Record<string, number> };
export type MainCi = { running: MainCiRun[]; red: RedMainItem[]; last?: MainCiRun };
export type MergedPr = { number: number; day: string; title: string; at?: number };
export type Session = { threadId: string; title: string; kind: "chief" | "build" | "review" | "design" | "other"; role: string; model: string | null; since: number | null };
export type RunState = "waiting" | "running" | "green" | "red" | "stopped" | "noresult";
export type TestRun = {
  runId: string; state: RunState; proven: boolean; dirty: boolean;
  commit: string; place: string; purpose: string; signal: string;
  started: string; ended: string | null;
  passed: number; total: number; log: string;
};
/** The newest runs of one ticket, and how many it has in all. */
export type TicketRuns = { total: number; list: TestRun[] };
/** promise 0 = outside the promises */
export type Base = { key: string; title: string; type: string; priority: string; area: string; labels: string[]; parent: string | null;
  created: string; changed: string; step: StepId; promise: number; owed: number; merged: number[]; proof?: { target: string; model: boolean | null };
  dropped?: true };
export type Ticket = Base & { jira: string; note?: string; blockedBy: string[]; prs: Pr[]; sessions: Session[]; openSubtasks: number };
/** part=closed: { tag, tickets: Closed[] } */
export type Closed = Base & { jira: string };
/** only keys of shown tickets */
export type Outside = { title: string; type: string; version: string | null; jira: string; done: boolean; parent?: string; blockedBy?: string[] };
export type BlockerReason = "dropped" | "no-version" | "later-version" | "other-version" | "no-line";
export type OffTrackBlocker = { key: string; title: string; reason: BlockerReason; version: string | null; jira: string; blocks: string[] };
/** One recorded event in words. who null = the record names nobody. */
export type RecordLine = { at: string; what: string; who: string | null };
/** part=ticket, also for a pull request as owner/name#12. No record = the state database gave none; limit = older events are left out after that many. */
export type TicketMore = { key: string; title: string; type: string; jira: string; version: string | null; done: boolean; merged: MergedPr[]; record?: { lines: RecordLine[]; limit: number | null }; runs?: TicketRuns | null; agents?: Agents };
export type WayRow = { repo: string; number: number; ticket: string | null; title: string | null };
/** said = the step it has reached; since = when it began to wait for `next`. */
export type WayStep = WayRow & { said: string; next: string; since: string; note?: string };
/** The open pull requests by who has to act, the longest wait first. none = without a recorded step; landed = recorded as merged and still listed as open. */
export type Way = { groups: { who: string; rows: WayStep[] }[]; none: WayRow[]; landed: number };
/** run: the harness session whose transcript streams it, null when there is none. since: when the last session that named the ticket ended. */
export type Agents = { running: (Session & { run: string | null })[]; since: number | null; unread?: true };
export type Note = { id: string; kind: string; tone: "bad" | "warn" | "info"; text: string; n: number; refs: string[] };
/** due is a day: 2026-01-15. covers holds item ids, also the texts of the covered asks outside the ledger. */
export type Ask = { id: string; key: string | null; title?: string; text: string; due: string; todo: string; mark?: string; why: string; covers: string[]; also: string[];
  /** Only on a point of the operator's own list: its heading there, its number, and whether it can be done now. */
  part?: string; no?: string; now?: boolean };
export type NotReady = { id: string; key: string | null; text: string; reason: string };
export type After = { key: string } | { pr: number } | { ref: string };
/** since = the last word on it. why = nobody has it (the row is then in dropped), or it runs and its owner has been silent for hours. stage = the word the chief wrote for a line of the order. */
export type WorkRow = { id: string; text: string; state: "open" | "running" | "waiting"; who: string; next: string; waits: string; wakes: string; place: number; rank: number; busy: boolean; prs: number[]; ref: string; named: number[]; after: After[]; tags: string[]; key: string | null; version: string | null; since: string | null; why?: "nobody" | "silent"; stage?: string };
export type PieceState = "nobody" | "working" | "waits" | "part" | "main" | "letgo";
/** A piece of an audit. note names the change that is on main, the reason it was let go, or why its closed row leaves it open. rowId links to its live work row when one exists. */
export type Piece = { ticket: string | null; version: string | null; id: string; audit: string; key: string; text: string; worth: number | null; state: PieceState; who: string; waits: string; next: string; note: string; rowId?: string };
/** lists: each source of the rows and when it was last written. failed: since when a source could not be read. lost and needsLost: what could not be taken in from the list of open work and from the operator's own list. audit is absent where none was read; missing counts its pieces that did not arrive. */
export type Work = { total: number; offRows: number[] | null; prState?: Record<number, string>; lists: Record<string, string>; failed?: Record<string, string>; lost: number; /** Rows left out because every ticket they name is closed. */ over?: number; needsLost?: number; unstarted: WorkRow[]; dropped: WorkRow[]; running: WorkRow[]; waiting: WorkRow[]; faster: WorkRow[]; merged: MergedPr[]; audit?: { pieces: Piece[]; missing: number } };
/** The overlay of the fill-order record: its buckets in their order. unread = the record is there and cannot be read. */
export type OrderState = "waits" | "being built" | "in review" | "merged" | "part on main" | "part on main, rest not found" | "let go" | "not known";
export type OrderPlace = "front" | "behind" | "parked";
export type Order = { title: string; rows: { title: string; state?: OrderState; why?: string; unread?: true; landed?: true; wait?: string; onMain?: string; keys: string[]; place?: OrderPlace; note?: string }[]; unread?: true };
/** The top of the first view. moved = in front at some time in the last two days and now behind. changed = the last write that moved a line. */
export type Top = { heading: string | null; front: { title: string; note?: string; now?: true }[]; moved: string[] | null; parked: string[]; changed: { at: string; why: string } | null };
export type OtherLive = { key: string; title: string; version: string; step: StepId; prs: Pr[]; sessions: Session[]; changed: string; type?: string; priority?: string; area?: string; labels?: string[]; parent?: string | null; jira?: string; promise?: number; owed?: number; dropped?: true };
/** One cause of an alert, from the first time to its end. since = the start of this spell, over = its end, "" while it is open. */
export type Alert = { id: string; worker: string; text: string; why: string; todo: string; log: string; who: "you" | "chief"; count: number; first: string; since: string; over: string };
/** One unmerged branch as the branch rows have it. who is empty when nobody has it; by = who does the next step, when that is not the owner. */
export type BranchWait = { name: string; ticket: string | null; title: string | null; who: string; next: string; by: string; since: string; host: string; repo: string | null; number: number | null };
/** main = it is on the main branch. readers: each model that read it, and how many faults it named. */
export type Change = { project: string; title: string; at: string; main: boolean; readers: { model: string; found: number }[] };
export type Stop = { project: string; at: string; why: string; times: number };
export type SetUp = { id: string; title: string; text: string; href?: string; command?: string };
/** part=start. stopped null = no project keeps a record of what was stopped. */
export type Start = { projects: { name: string; current: boolean; last: string | null }[]; changes: Change[]; stopped: Stop[] | null; next: SetUp[] };
/** What only the operator of an install acts on. The answer for everybody else has none of it. */
export type OperatorPart = Pick<StatusModel, "asks" | "notReady" | "notes" | "owed">;
export type StatusModel = {
  /** The answer without the operator's part, as status.operatorView is not on. */
  userView?: true;
  /** null = the state database holds no line of the order of work here. */
  top: Top | null;
  /** Absent when none is open and none ended within a day. */
  alerts?: Alert[];
  desks?: { title: string; queue: { count: number; oldest: number | null } | null }[];
  order: Order | null;
  /** null = the state database holds no work rows here. */
  work: Work | null;
  generatedAt: string; closedTag: string; jiraBase: string | null; prBase: string | null;
  version: { name: string; released: boolean } | null; versions: { name: string; released: boolean; total: number; done: number }[];
  /** Absent = Jira. */
  tracker?: TrackerKind;
  sources: Record<SrcId, Src>;
  owedLabel: string;
  stages: { id: string; label: string; gate: string; gateWhy: string; steps: { id: StepId; label: string; live: boolean; count: number | null }[]; unread?: true }[];
  counts: { total: number; done: number; dropped: number; open: number; remainder: number; residual: number; owed: number; openPrs: number; ciUnknown: number; elsewhere: { prs: number; sessions: number } };
  /** One row per open PR in this repository. Null until GitHub has answered. */
  openPullRequests: (Pr & { scope: "here" | "elsewhere" | "unlinked"; title?: string; opened?: string })[] | null;
  /** Changes are handed in to be merged here, so a green pull request can be one that nobody handed in. */
  handIn?: true;
  reviewFindings?: ReviewFinding[] | null;
  mainCi?: MainCi | null;
  /** null = not read, or too few pushes for a number. */
  prChecks: PrChecks | null;
  /** The last 24 hours and the last seven days, by the id of the gate. A gate without an answer is not in it. While the reviews and merges are not counted yet, reading is true. */
  gateRuns?: { reading?: true; day: Record<string, GateRuns>; week: Record<string, GateRuns> };
  otherLive?: OtherLive[];
  promises: { n: number; part: string; text: string; shown: boolean }[];
  offTrackBlockers?: OffTrackBlocker[];
  /** Upload to merged, the middle value of the changes merged in the last day. null = the record holds none. */
  shipped: { minutes: number; changes: number } | null;
  /** null = the state database gave nothing. */
  way: Way | null;
  /** Every branch that waits, those without an owner first, then the longest wait. null = the state database holds no branch rows. */
  branches: BranchWait[] | "unread" | null;
  tickets: Ticket[]; outside: Record<string, Outside>; loosePrs: Pr[]; notes: Note[]; asks: Ask[]; notReady: NotReady[];
  /** How the owed ledger was read; outsideMissing marks a list whose asks outside the ledger, or whose own points, may be incomplete, reading the parts still being read. */
  owed: { state: "ok" | "failed" | "absent"; reason?: string; outsideMissing?: true; reading?: ("github" | "questions")[] };
};
