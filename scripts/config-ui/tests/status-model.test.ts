// Promise: every number of the Status page follows one rule per fact, with Jira first.
import { test, expect } from "bun:test";
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { T3Node } from "../agui-web/src/fleet-model";
import { openLedger, type OwedItem } from "../board";
import CHAIN from "../public/chain-w21.json";
import UI from "../../lib/ui-names.json";
import { bucketOf } from "../roadmap";
import type { DbFacts } from "../status-db";
import { buildStatus, isOwedProof, sessionKind, stepOf, ticketMore, UnknownVersion, type Facts, type Issue, type OwedRow, type StepFacts } from "../status-model";
import type { Pr, Session, Src, SrcId } from "../status-types";
import fixture from "./fixtures/status-model.json";

const issue = (x: Partial<Issue> = {}): Issue => ({
  k: 13, p: "PROJ", sn: "To Do", cat: "To Do", res: "", fv: ["v0.9.1"], labels: [], sector: "Calendar", upd: "2026-01-12T09:00:00.000Z",
  title: "Open the calendar on today", blockedBy: [], type: "Story", priority: "High", parent: null, created: "2026-01-05T09:00:00.000Z", ...x,
});
const facts = (x: Partial<StepFacts> = {}): StepFacts => ({ prs: [], sessions: [], openBlockers: [], held: false, ...x });
const pr = (step: Pr["step"], x: Partial<Pr> = {}): Pr => ({ repo: "example/repo", number: 120, draft: false, step, ci: "unknown", ticket: "PROJ-13", ...x });
const session = (kind: Session["kind"]): Session => ({ threadId: `t-${kind}`, title: "", kind, role: "worker", model: null, since: null });
const PROG = { sn: "In Progress", cat: "In Progress" }, REVIEW = { sn: "In Review", cat: "In Progress" }, CI = { sn: "IN CI", cat: "In Progress" };
const DONE = { sn: "Done", cat: "Done", res: "Done" };

test("Jira decides Done", () => {
  const done = issue({ sn: "Done", cat: "Done", res: "Done" });
  expect(stepOf(done, facts())).toBe("done/merged");
  expect(stepOf(done, facts({
    prs: [{ repo: "example/repo", number: 120, draft: false, step: "review/open", ci: "unknown", ticket: "PROJ-13" }],
    sessions: [{ threadId: "thread-1", title: "PROJ-13 Build", kind: "build", role: "worker", model: null, since: null }],
    openBlockers: ["PROJ-12"], held: true,
  }))).toBe("done/merged");
});

test("Closed counts as dropped, on both pages", () => {
  for (const x of [{ sn: "Closed", cat: "Done", res: "Done" }, { sn: "Won't Do", cat: "Done", res: "" }, { sn: "wont fix", cat: "Done", res: "" }, { sn: "Done", cat: "Done", res: "Duplicate" }]) {
    expect(bucketOf(issue(x))).toBe("wont");
    expect(stepOf(issue(x), facts())).toBe("done/dropped");
  }
});

test("the first fact that matches gives the step, in the order of the table", () => {
  const rows: [string, Partial<Issue>, Partial<StepFacts>, string][] = [
    ["the furthest pull request", PROG, { prs: [pr("review/open"), pr("checks/failing"), pr("checks/running")], sessions: [session("build")] }, "checks/failing"],
    ["a build session", {}, { sessions: [session("build")], held: true }, "agent/building"],
    ["a build session on a ticket in the backlog", { sn: "Backlog" }, { sessions: [session("build")] }, "agent/building"],
    ["Jira In Progress", PROG, {}, "agent/building"],
    ["Jira In Review", REVIEW, {}, "review/open"],
    ["Jira In CI", CI, {}, "checks/running"],
    ["In Progress with a design and a build session", PROG, { sessions: [session("design"), session("build")] }, "agent/building"],
    ["Jira Backlog, before a blocker", { sn: "Backlog" }, { openBlockers: ["PROJ-1"] }, "todo/backlog"],
    ["an open blocker, before a label", { labels: ["phase:ready"] }, { openBlockers: ["PROJ-1"] }, "todo/waits"],
    ["a hold", {}, { held: true }, "todo/waits"],
    ["phase:design", { labels: ["phase:design"] }, {}, "todo/design"],
    ["phase:ready", { labels: ["phase:ready"] }, {}, "todo/signed"],
    ["phase:sliced", { labels: ["phase:sliced"] }, {}, "todo/part"],
    ["phase:build", { labels: ["phase:build"] }, {}, "todo/part"],
    ["phase:last-step", { labels: ["phase:last-step"] }, {}, "todo/last"],
    ["a design session", {}, { sessions: [session("design")] }, "todo/design"],
    ["a review session moves nothing", {}, { sessions: [session("review"), session("chief"), session("other")] }, "todo/ready"],
    ["nothing", {}, {}, "todo/ready"],
  ];
  for (const [why, i, f, want] of rows) expect([why, stepOf(issue(i), facts(f))]).toEqual([why, want]);
});

test("a Spec: title and a phase:design ticket are not building", () => {
  expect(sessionKind({ title: "PROJ-1 Spec: the guard judges only the command that runs", role: "worker" })).toBe("design");
  for (const jira of [{}, PROG]) {
    expect(stepOf(issue(jira), facts({ sessions: [session("design")] }))).toBe("todo/design");
    expect(stepOf(issue({ ...jira, labels: ["phase:design"] }), facts())).toBe("todo/design");
    expect(stepOf(issue({ ...jira, labels: ["phase:design"] }), facts({ sessions: [session("build")] }))).toBe("todo/design");
  }
});

test("the first listed word of a title gives the kind", () => {
  const rows: [string, Session["kind"]][] = [
    ["Linux Shipper: PROJ-1 S2 (sub-chief tracking)", "build"], ["PROJ-1 CI Fix & Ship", "build"], ["PR #7 Merge Main & Ship PROJ-1 S2", "build"],
    ["PR #7 Execute Signed Plan Tasks 1-4 PROJ-1", "build"], ["PROJ-1 Ship Judge Write Guards", "build"], ["Linux Shipper: PROJ-1 S1 (critic scaffolds)", "build"],
    ["PROJ-1 Build Signed Spec 12", "build"],
    ["PROJ-1 Spec: the guard judges only the command that runs", "design"], ["PROJ-1 Spec: judge check reads only matching verdicts", "design"], ["Minerva Spec & Plan: PROJ-1", "design"],
    ["Minerva Plan Critic r1: PROJ-1", "review"], ["Trust Judge PR #7 PROJ-1", "review"], ["Judge PR #7 (PROJ-1 fix)", "review"],
    ["Reader", "review"], ["PROJ-1 Reader", "review"],
    ["Billed VM Proof: PROJ-1", "other"], ["FIX-7 proof run", "other"],
  ];
  for (const [title, kind] of rows) expect([title, sessionKind({ title, role: "worker" })]).toEqual([title, kind]);
  expect(sessionKind({ title: "Epoch 3", role: "chief" })).toBe("chief");
  expect(sessionKind({ title: "Build the page", role: "chief" })).toBe("build");
});

test("a step row with actor proof is an owed proof, as close-facts.sh says", () => {
  const rows = [
    { op: "add", id: "a", kind: "proof", key: "PROJ-1" }, { op: "add", id: "b", kind: "proof", key: "PROJ-1", action: "run" }, { op: "add", id: "c", kind: "proof", key: "PROJ-1", action: "" },
    { op: "add", id: "d", kind: "step", key: "PROJ-1", actor: "proof" }, { op: "add", id: "e", kind: "step", key: "PROJ-1", actor: "chief" }, { op: "add", id: "f", kind: "note", key: "PROJ-1", actor: "proof" },
    { op: "add", id: "g", kind: "proof", key: "PROJ-1" }, { op: "close", ref: "g" },
  ];
  const dir = mkdtempSync(join(tmpdir(), "status-owed-"));
  try {
    const ledger = join(dir, "owed.jsonl");
    writeFileSync(ledger, rows.map((r) => JSON.stringify(r)).join("\n") + "\n");
    const mine = openLedger(dir).filter((r) => isOwedProof(r as OwedRow)).map((r) => r.id);
    const kit = join(import.meta.dir, "../../handover/chief-kit/close-facts.sh");
    let out = "";
    try { out = execFileSync("bash", ["-c", '. "$1"; close_target_guard PROJ-1 "Won\'t Do" "$2" "$3"', "_", kit, ledger, join(dir, "none")], { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }); } catch (e) { out = String((e as { stdout?: string }).stdout); }
    expect(mine).toEqual(["a", "c", "d"]);
    expect([...out.matchAll(/LOST-DEFERRAL (\S+) ->/g)].map((m) => m[1])).toEqual(mine);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

const HEAD = "a".repeat(40), OLD = "b".repeat(40);
const SOURCES = Object.fromEntries((["jira", "db", "git", "t3", "workers", "promises", "owed", "github"] as SrcId[]).map((id) => [id, { state: "ok", stale: false }])) as Record<SrcId, Src>;
const db = (x: Partial<DbFacts> = {}): DbFacts => ({ enabled: true, lastIngest: null, tickets: [], prs: [], queue: [], holds: [], openSubtasks: new Map(), partial: new Set(), rows: [], orderLog: [], signed: [], parked: [], gone: [], ...x });
const dbPr = (number: number, ticket: string | null, x = {}) => ({ repo: "example/repo", number, ticket, branch: "", author: "human", head: HEAD, draft: false, ...x });
const node = (title: string, x: Partial<T3Node> = {}): T3Node => ({ threadId: `t-${title}`, parent: null, title, role: "builder", state: "running", instance: null, model: null, createdAt: 5, updatedAt: null, ticket: /[A-Z]+-\d+/.exec(title)?.[0] ?? null, prs: [], ...x });
const read = (rows: { key: string; branch?: string }[] = [], unread = false) => ({ rows, unread });
const WAITS = (x = {}) => ({ blocked: read(), proofs: read(), ...x });
const world = (issues: Partial<Issue>[], x: Partial<Facts> = {}): Facts => ({
  jira: { issues: new Map(issues.map((i) => [`PROJ-${i.k}`, issue(i)])), current: "v0.9.1", versions: [{ n: "v0.9.0", rel: true, date: "" }, { n: "v0.9.1", rel: false, date: "" }, { n: "v0.9.2", rel: false, date: "" }] },
  db: db(), git: new Map(), t3: [], workers: {}, promises: null, owed: [], questions: [], specsRead: true, waits: WAITS(), github: null, sources: SOURCES, slug: "Example/Repo", ...x,
});
const NOW = Date.parse("2026-01-15T12:00:00Z");
const build = (f: Facts, version: string | null = null) => buildStatus(f, version, NOW);
const find = (f: Facts, key: string, version: string | null = null) => build(f, version).model.tickets.find((t) => t.key === key)!;

test("a list for you that could not be read is not called healthy", () => {
  const at = new Date(NOW).toISOString();
  const rows = [{ id: "l", type: "list", state: "open", owner: null, changed: "", body: { text: "needs", written: at, failed: at } }];
  expect(build(world([{ k: 1 }], { db: db({ rows }) })).model.owed.state).toBe("failed");
});

const pullRow = (number: number, head: string, step: string, extra: Record<string, unknown> = {}) => ({
  id: `pull-${number}`, type: "pull", state: "open", owner: null, changed: "2026-01-15T11:00:00Z",
  body: { repo: "example/repo", number, ticket: `PROJ-${number}`, head, step, since: "2026-01-15T11:00:00Z", waits_for: "merge program", hold_reason: "", checks: "passed", conflict: "no", queued: step === "Queued to merge" ? "yes" : "no", merged_at: "", ...extra },
});

test("two open pull requests on one ticket keep their own step", () => {
  const f = world([{ k: 1 }], { db: db({ prs: [dbPr(7, "PROJ-1"), dbPr(8, "PROJ-1")], rows: [pullRow(8, HEAD, "Queued to merge", { ticket: "PROJ-1" })] }), workers: { "PROJ-1": [{ pr: 7, head: HEAD, ci: "running" }] } });
  const t = find(f, "PROJ-1");
  expect(t.prs.map((p) => [p.number, p.step, p.ci])).toEqual([[7, "checks/running", "running"], [8, "go/queue", "unknown"]]);
  expect(t.step).toBe("go/queue");
});

test("a worker record for another head is ignored", () => {
  const f = (head: string, repo = "example/repo") => find(world([{ k: 1 }], { db: db({ prs: [dbPr(7, "PROJ-1", { repo })] }), workers: { "PROJ-1": [{ pr: 7, head, ci: "green" }] } }), "PROJ-1").prs[0];
  expect(f(HEAD)).toMatchObject({ step: "go/green", ci: "green" });
  expect(f(OLD)).toMatchObject({ step: "checks/unknown", ci: "unknown" });
  expect(f(HEAD, "example/other")).toMatchObject({ step: "checks/unknown", ci: "unknown" });
});

test("only a pull row for the present head queues a pull request", () => {
  const withRow = (head: string) => find(world([{ k: 1 }], { db: db({ prs: [dbPr(7, "PROJ-1")], rows: [pullRow(7, head, "Queued to merge", { ticket: "PROJ-1" })] }) }), "PROJ-1").prs[0];
  expect(withRow(HEAD)).toMatchObject({ step: "go/queue", pullStep: "Queued to merge" });
  expect(withRow(OLD)).toMatchObject({ step: "checks/unknown" });
  expect(withRow(OLD).pullStep).toBeUndefined();
});

test("a session goes to a ticket Jira knows, or to the ticket of the pull request it names", () => {
  const f = world([{ k: 1 }, { k: 2 }], { db: db({ prs: [dbPr(7, "PROJ-2")] }), t3: [node("PROJ-1 Build it"), node("Judge PR #7", { role: "judge" }), node("PROJ-1 Fix it", { state: "waiting" }), node("PROJ-404 Build it")] });
  const m = build(f).model;
  expect(m.tickets.map((t) => [t.key, t.sessions.map((s) => [s.kind, s.since])])).toEqual([["PROJ-1", [["build", 5]]], ["PROJ-2", [["review", 5]]]]);
  expect(m.counts.elsewhere.sessions).toBe(0);
});

test("a session whose title names no ticket goes to the ticket of the open pull request it is linked to", () => {
  const prs = [["example/repo", 7], ["other/repo", 8], ["example/repo", 9]].map(([repo, number]) => ({ number, url: `https://github.com/${repo}/pull/${number}`, open: true })) as T3Node["prs"];
  const f = world([{ k: 1 }, { k: 2 }, { k: 3 }], { db: db({ prs: [dbPr(7, "PROJ-2"), dbPr(8, "PROJ-3")] }), t3: [node("The month view", { prs }), node("The week view", { prs, state: "waiting", waits: "command" }), node("The year view", { prs, state: "waiting", waits: "answer" }), node("PROJ-1 Build it", { prs })] });
  expect(build(f).model.tickets.map((t) => [t.key, t.sessions.map((s) => s.title)])).toEqual([["PROJ-1", ["PROJ-1 Build it"]], ["PROJ-2", ["The month view", "The week view"]], ["PROJ-3", []]]);
});

test("children and waiting tickets of another version are in outside", () => {
  const f = world([
    { k: 1, blockedBy: ["PROJ-4", "PROJ-999"], parent: "PROJ-3" }, { k: 2, ...DONE, parent: "PROJ-6" }, { k: 3, type: "Epic", fv: ["v0.9.2"] }, { k: 4, ...DONE, fv: ["v0.9.0"] },
    { k: 5, fv: ["v0.9.2"], parent: "PROJ-1" }, { k: 6, fv: [] }, { k: 7, fv: ["v0.9.2"], blockedBy: ["PROJ-1", "PROJ-3"] }, { k: 8, ...DONE, fv: ["v0.9.2"], blockedBy: ["PROJ-1"] }, { k: 9, fv: ["v0.9.2"] },
  ]);
  const o = build(f).model.outside;
  expect(Object.keys(o).sort()).toEqual(["PROJ-3", "PROJ-4", "PROJ-5", "PROJ-6", "PROJ-7"]);
  expect(o["PROJ-5"]).toMatchObject({ parent: "PROJ-1", version: "v0.9.2", done: false });
  expect(o["PROJ-7"].blockedBy).toEqual(["PROJ-1"]);
  expect(o["PROJ-4"]).toMatchObject({ done: true, version: "v0.9.0" });
  expect(o["PROJ-6"].version).toBeNull();
  expect(find(f, "PROJ-1")).toMatchObject({ blockedBy: ["PROJ-4", "PROJ-999"], step: "todo/ready", openSubtasks: 1 });
});

test("the time from upload to merged is the middle value of the changes merged in the last day", () => {
  const at = (hours: number) => new Date(NOW - hours * 3_600_000).toISOString();
  const gone = (number: number, created: number, repo = "Example/Repo") => ({ repo, branch: `b${number}`, number, created: at(created) });
  const merged = (number: number, ago: number) => ({ number, day: "2026-01-15", title: "t", at: NOW - ago * 3_600_000 });
  const f = world([{ k: 1 }], { recent: [merged(1, 1), merged(2, 2), merged(3, 2), merged(4, 25), merged(6, 1)], db: db({ gone: [gone(1, 2), gone(2, 5), gone(3, 12), gone(4, 90), gone(5, 9), gone(6, 8, "Other/Repo")] }) });
  expect(build(f).model.shipped).toEqual({ minutes: 180, changes: 3 });
  expect(build(world([{ k: 1 }])).model.shipped).toBeNull();
});

test("each ticket is counted once, dropped ones are in no total, and owed is in no sum", () => {
  const f = world([
    { k: 1, ...DONE }, { k: 2, sn: "Won't Do", cat: "Done" }, { k: 3 }, { k: 4, ...PROG }, { k: 5, sn: "Backlog" }, { k: 6, fv: ["v0.9.2"] }, { k: 7, fv: ["v0.9.2", "v0.9.1"] }, { k: 8, fv: [] }, { k: 9, fv: ["old"] },
  ], {
    db: db({ prs: [dbPr(7, "PROJ-3"), dbPr(8, "PROJ-6"), dbPr(9, null), dbPr(10, "PROJ-1"), dbPr(11, "PATCH-57")] }),
    owed: [{ id: "a", kind: "proof", key: "PROJ-1" }, { id: "b", kind: "proof", key: "PROJ-1" }, { id: "c", kind: "step", key: "PROJ-3", actor: "proof" }, { id: "d", kind: "proof", key: "PROJ-2" }],
    t3: [node("PROJ-6 Build it"), node("PROJ-6 tracking", { role: "chief" })],
  });
  const { model: m, closed } = build(f);
  expect(m.counts).toEqual({ total: 5, done: 1, dropped: 1, open: 4, remainder: 0, residual: 0, owed: 2, openPrs: 2, ciUnknown: 1, elsewhere: { prs: 1, sessions: 1 } });
  const steps = m.stages.flatMap((s) => s.steps).reduce((n, s) => n + (s.count ?? 0), 0);
  expect(steps).toBe(m.counts.total + m.counts.dropped);
  expect(m.tickets.length + closed.tickets.length).toBe(steps);
  expect(m.versions).toEqual([{ name: "v0.9.0", released: true, total: 0, done: 0 }, { name: "v0.9.1", released: false, total: 5, done: 1 }, { name: "v0.9.2", released: false, total: 1, done: 0 }, { name: "none", released: false, total: 1, done: 0 }]);
  expect(m.loosePrs.map((p) => [p.number, p.ticket])).toEqual([[9, null], [10, "PROJ-1"], [11, null]]);
  expect(closed.tickets.map((t) => [t.key, t.step, t.owed])).toEqual([["PROJ-1", "done/merged", 2], ["PROJ-2", "done/dropped", 1]]);
  expect(closed.tag).toBe(m.closedTag);
  expect(build(f, "none").model.tickets.map((t) => t.key)).toEqual(["PROJ-8"]);
  expect(() => build(f, "v7")).toThrow(UnknownVersion);
});

test("closedTag changes when a closed ticket changes and only then", () => {
  const tag = (x: Partial<Issue>, y: Partial<Issue> = {}) => build(world([{ k: 1, ...DONE, ...x }, { k: 2, ...y }])).model.closedTag;
  expect(tag({}, { title: "Other" })).toBe(tag({}));
  expect(tag({ title: "Other" })).not.toBe(tag({}));
});

test("a step without a source is hollow", () => {
  const m = build(world([{ k: 1 }])).model;
  const shape = (stages: { id: string; label: string; gate: string; gateWhy: string; steps: { id: string; label: string; live: boolean; count: number | null }[] }[]) =>
    stages.map((s) => ({ ...s, steps: s.steps.map(({ count, ...x }) => ({ ...x, hollow: count === null })) }));
  expect(shape(m.stages)).toEqual(shape(fixture.model.stages));
  for (const s of m.stages.flatMap((x) => x.steps)) expect([s.id, s.count === null]).toEqual([s.id, !s.live]);
});

test("every step has a label and a meaning, and no live step says that nothing reports it", () => {
  const tips = CHAIN.tips.steps as Record<string, string>;
  for (const s of [...build(world([])).model.stages.flatMap((x) => x.steps), { id: "done/owed", live: true, label: UI.stepLabels["done/owed"] }]) {
    expect([s.id, typeof s.label, (tips[s.id] ?? "").length > 20]).toEqual([s.id, "string", true]);
    if (s.live) expect(tips[s.id]).not.toMatch(/nothing reports|not reported/i);
  }
});

test("Jira's word alone carries a note, and a hold says what it waits for", () => {
  const f = world([{ k: 1, ...REVIEW }, { k: 2, ...PROG }, { k: 3 }, { k: 4 }], { t3: [node("PROJ-2 Build it")], db: db({ holds: [{ ticket: "PROJ-3", kind: "operator", reviewBy: null }, { ticket: "PROJ-4", kind: "chain-order", reviewBy: null }] }) });
  expect(build(f).model.tickets.map((t) => t.note)).toEqual(["Jira says so; no building session or pull request seen", undefined, "Waiting for the chief’s decision", "Waiting for another change to merge"]);
});

const hold = (ticket: string, kind: string) => ({ ticket, kind, reviewBy: null });
const asked = (key: string, actor: OwedItem["actor"] = "operator"): OwedItem => ({ actor, source: "operator-critical finding", key, title: "x", ctx: "x", act: "rule on it" });
const decide = (key: string) => ({ id: `v-${key}`, kind: "proof", key, actor: "chief", action: "validate-proof", text: "x" });
const countOf = (f: Facts, id: string, version: string | null = null) => build(f, version).model.stages.flatMap((s) => s.steps).find((s) => s.id === id)?.count;

test("a record of its own gives each of nine steps its ticket", () => {
  const rows: [string, Partial<Issue>, Partial<Facts>][] = [
    ["todo/held", {}, { db: db({ holds: [hold("PROJ-1", "operator")] }) }],
    ["todo/locked", {}, { db: db({ holds: [hold("PROJ-1", "file-collision")] }) }],
    ["todo/sign", { labels: ["phase:design"] }, { questions: [asked("PROJ-1")] }],
    ["todo/proof", { labels: ["phase:build"] }, { waits: WAITS({ proofs: read([{ key: "PROJ-1" }]) }) }],
    ["todo/decide", { labels: ["phase:build"] }, { owed: [decide("PROJ-1")] }],
    ["agent/blocked", PROG, { waits: WAITS({ blocked: read([{ key: "PROJ-1" }]) }) }],
    ["checks/parked", {}, { db: db({ prs: [dbPr(7, "PROJ-1")], rows: [pullRow(7, HEAD, "On hold", { ticket: "PROJ-1", waits_for: "chief" })] }) }],
    ["go/signed", {}, { db: db({ prs: [dbPr(7, "PROJ-1")], signed: [{ pr: 7, head: HEAD }] }) }],
  ];
  for (const [step, jira, x] of rows) {
    const f = world([{ k: 1, ...jira }], x);
    expect([step, find(f, "PROJ-1").step, countOf(f, step)]).toEqual([step, step, 1]);
    expect([step, countOf(world([{ k: 1, ...jira }]), step)]).toEqual([step, 0]);
  }
});

test("a record that was not read leaves its step without a number, and a last good number stays", () => {
  const failed = (id: SrcId) => ({ ...SOURCES, [id]: { state: "error" as const, stale: false } }), db0 = ["todo/held", "todo/locked", "checks/parked", "go/signed"];
  const rows: [string[], Partial<Facts>][] = [
    [db0, { db: null }], [db0, { sources: failed("db") }],
    [["todo/sign"], { questions: null }], [["todo/sign"], { specsRead: false }],
    [["todo/decide"], { owed: null }], [["todo/decide"], { sources: failed("owed") }],
    [["todo/proof", "agent/blocked"], { waits: undefined }],
    [["todo/proof"], { waits: WAITS({ proofs: read([], true) }) }], [["agent/blocked"], { waits: WAITS({ blocked: read([], true) }) }],
  ];
  for (const [ids, x] of rows) for (const id of ids) expect([id, countOf(world([{ k: 1 }], x), id)]).toEqual([id, null]);
  expect(countOf(world([{ k: 1 }, { k: 2, fv: ["v0.9.2"] }]), "todo/sign", "v0.9.2")).toBeNull();
  expect(countOf(world([{ k: 1 }], { sources: failed("db"), db: db({ holds: [hold("PROJ-1", "gate")] }) }), "todo/held")).toBe(1);
});

test("a ticket that is further on, or whose record is over, is not counted a second time", () => {
  const open = db({ prs: [dbPr(7, "PROJ-1")] });
  const rows: [string, Partial<Issue>, Partial<Facts>, string][] = [
    ["a hold with an open pull request", {}, { db: { ...open, holds: [hold("PROJ-1", "operator")] } }, "checks/unknown"],
    ["a held file with an open pull request", {}, { db: { ...open, holds: [hold("PROJ-1", "file-collision")] } }, "checks/unknown"],
    ["an open question on a design with an open pull request", {}, { db: open, questions: [asked("PROJ-1")] }, "checks/unknown"],
    ["a design question that is not the operator's", {}, { questions: [asked("PROJ-1", "chief")] }, "todo/ready"],
    ["a proof run of a ticket that is built again", PROG, { waits: WAITS({ proofs: read([{ key: "PROJ-1" }]) }) }, "agent/building"],
    ["a recommendation on a ticket that is built again", PROG, { owed: [decide("PROJ-1")] }, "agent/building"],
    ["a blocked start after a new session took over", PROG, { waits: WAITS({ blocked: read([{ key: "PROJ-1" }]) }), t3: [node("PROJ-1 Build it")] }, "agent/building"],
    ["a blocked start of a ticket Jira still shows as to do", {}, { waits: WAITS({ blocked: read([{ key: "PROJ-1" }]) }) }, "agent/blocked"],
    ["a queued pull row for the present head", {}, { db: { ...open, rows: [pullRow(7, HEAD, "Queued to merge", { ticket: "PROJ-1" })] } }, "go/queue"],
    ["a hold row of another repository", {}, { db: { ...open, rows: [pullRow(7, HEAD, "On hold", { repo: "example/other", ticket: "PROJ-1" })] } }, "checks/unknown"],
    ["a go for an older head", {}, { db: { ...open, signed: [{ pr: 7, head: OLD }] } }, "checks/unknown"],
    ["a go on a change that fails now", {}, { db: { ...open, signed: [{ pr: 7, head: HEAD }] }, workers: { "PROJ-1": [{ pr: 7, head: HEAD, ci: "red" }] } }, "checks/failing"],
  ];
  for (const [why, jira, x, want] of rows) {
    const f = world([{ k: 1, ...jira }], x), steps = build(f).model.stages.flatMap((s) => s.steps);
    expect([why, find(f, "PROJ-1").step, steps.reduce((n, s) => n + (s.count ?? 0), 0)]).toEqual([why, want, 1]);
  }
  expect(build(world([{ k: 1, ...DONE }], { db: db({ holds: [hold("PROJ-1", "operator")] }), owed: [decide("PROJ-1")], questions: [asked("PROJ-1")] })).closed.tickets.map((t) => t.step)).toEqual(["done/merged"]);
});

test("notes hold one entry for each kind, with a count and the refs behind it", () => {
  const f = world([{ k: 1, ...DONE }, { k: 2 }, { k: 3, sn: "Won't Do", cat: "Done" }], {
    db: db({ prs: [dbPr(7, "PROJ-2"), dbPr(9, null), dbPr(12, null)], tickets: [{ key: "PROJ-2", state: "none", malformed: true }],
      holds: [{ ticket: "PROJ-2", kind: "date", reviewBy: "2026-01-01T00:00:00Z" }, { ticket: "PROJ-1", kind: "operator", reviewBy: "2027-01-01T00:00:00Z" }] }),
    workers: { "PROJ-2": [{ pr: 7, head: HEAD, ci: "red" }] }, owed: [{ id: "a", kind: "proof", key: "PROJ-1" }, { id: "b", kind: "proof", key: "PROJ-3" }, { id: "c", kind: "step", actor: "operator", key: "PROJ-2", text: "Look at it" }],
    sources: { ...SOURCES, jira: { state: "ok", stale: true }, git: { state: "absent", stale: false } },
  });
  const m = build(f).model;
  expect(m.notes.map((n) => [n.id, n.n, n.refs])).toEqual([
    ["failing-checks", 1, ["PROJ-2"]], ["sources", 1, ["jira"]], ["unowned-prs", 2, ["example/repo#9", "example/repo#12"]], ["expired-holds", 1, ["PROJ-2"]],
    ["chief-decision", 1, ["PROJ-2"]], ["owed-proofs", 1, ["PROJ-1"]], ["malformed", 1, ["PROJ-2"]],
  ]);
  expect(m.notes[2].text).toBe("2 open pull requests have no ticket or agent");
  expect(m.asks).toEqual([]);
  expect(m.notReady).toEqual([{ id: "c", key: "PROJ-2", text: "Look at it", reason: "action next-step" }]);
});

test("with two steps written, eight needs become 2 ready, 2 covered and 6 not ready, and the notes stay", () => {
  const row = (id: string, n: number, x = {}) => ({ id, kind: "step", actor: "operator", key: `PROJ-${n}`, text: `Need ${id}`, was: [], ...x });
  const written = (id: string, n: number, answers: string) => row(id, n, { action: "next-step", next_action: `Do ${id}`, capability: "own-account", due: "2026-01-20", answers });
  const outside = (source: OwedItem["source"], n: number, title: string): OwedItem => ({ actor: "operator", source, key: `PROJ-${n}`, title, ctx: title, act: "answer" });
  const rows = [row("o1", 1), row("o2", 2, { kind: "ruling" }), row("o3", 3), row("o4", 4), { id: "o5", kind: "proof", actor: "chief", key: "PROJ-5", text: "Prove it", was: [] },
    row("o6", 5, { kind: "ruling", action: "notify", source_id: "o5" }), row("o7", 6, { kind: "ruling" }), row("o8", 7), { id: "o9", kind: "proof", actor: "chief", key: "PROJ-9", text: "Prove it", was: [] }];
  const facts = (owed: typeof rows) => world([...[1, 2, 3, 4, 5, 6, 7, 8].map((k) => ({ k })), { k: 9, ...DONE }], {
    db: db({ prs: [dbPr(7, "PROJ-1")], holds: [{ ticket: "PROJ-7", kind: "operator", reviewBy: "2026-01-01T00:00:00Z" }] }),
    workers: { "PROJ-1": [{ pr: 7, head: HEAD, ci: "red" }] }, owed,
    questions: [outside("operator-critical finding", 8, "Rule on the finding"), outside("pool hold", 7, "Held on your words")],
  });
  const m = build(facts([...rows, written("o10", 1, "o1"), written("o11", 2, "o2")])).model;
  expect([m.asks.length, m.notes.length]).toEqual([2, 4]);
  expect(m.asks.flatMap((a) => a.covers)).toEqual(["o1", "o2"]);
  expect(m.notReady.map((n) => n.id)).toEqual(["o3", "o4", "o5", "o7", "o8", "operator-critical finding: PROJ-8"]);
  const before = build(facts(rows)).model;
  expect([before.asks.length, before.notReady.length]).toEqual([0, 8]);
  expect(m.notes).toEqual(before.notes);
});

test("without Jira an open subtask or pull request keeps a wrapped ticket open", () => {
  const f = world([], { jira: null, db: db({
    tickets: ["wrapped", "wrapped", "wrapped", "live", "idle", "IDLE-HELD", "none", "none", "live"].map((state, i) => ({ key: `PROJ-${i + 1}`, state, malformed: false })),
    prs: [dbPr(7, "PROJ-3"), dbPr(8, "PROJ-20")], openSubtasks: new Map([["PROJ-2", 2]]), partial: new Set(["PROJ-8"]), holds: [{ ticket: "PROJ-9", kind: "operator", reviewBy: null }],
  }) });
  const { model: m, closed } = build(f, "v0.9.1");
  expect(closed.tickets.map((t) => t.key)).toEqual(["PROJ-1"]);
  expect(Object.fromEntries(m.tickets.map((t) => [t.key, t.step]))).toEqual({
    "PROJ-2": "todo/part", "PROJ-3": "checks/unknown", "PROJ-4": "agent/building", "PROJ-5": "agent/building", "PROJ-6": "agent/building", "PROJ-7": "todo/ready", "PROJ-8": "todo/part", "PROJ-9": "todo/held", "PROJ-20": "checks/unknown",
  });
  expect([m.version, m.versions]).toEqual([null, []]);
  expect(ticketMore(f, "PROJ-1")).toMatchObject({ done: true, version: null });
});

test("the page of one ticket works for any version", () => {
  const merged = [{ number: 3, day: "2026-01-02", title: "feat: [PROJ-6] x" }];
  const f = world([{ k: 6, fv: ["v0.9.2"] }, { k: 7, fv: ["old"] }], { git: new Map([["PROJ-6", merged]]) });
  expect(ticketMore(f, "PROJ-6")).toEqual({ key: "PROJ-6", title: "Open the calendar on today", type: "Story", jira: "To Do", version: "v0.9.2", done: false, merged });
  expect(ticketMore(f, "PROJ-7")!.version).toBe("old");
  expect(ticketMore(f, "PROJ-8")).toBeNull();
});

test("a new push drops a signed GO whether GitHub or the database saw it first", () => {
  const oldDb = db({ prs: [dbPr(7, "PROJ-1", { head: OLD })], signed: [{ pr: 7, head: OLD }] });
  const newDb = db({ prs: [dbPr(7, "PROJ-1", { head: HEAD })], signed: [{ pr: 7, head: OLD }] });
  const gh = (head: string) => new Map([[7, { ci: "green" as const, conflict: false, branch: "feat/proj-1-x", title: "x", bot: false, head }]]);
  expect(find(world([{ k: 1 }], { db: oldDb, github: gh(HEAD) }), "PROJ-1").step).toBe("go/green");
  expect(find(world([{ k: 1 }], { db: newDb, github: gh(OLD) }), "PROJ-1").step).toBe("go/green");
  expect(find(world([{ k: 1 }], { db: oldDb, github: gh(OLD) }), "PROJ-1").step).toBe("go/signed");
});

test("a pull row parks a pull request whose ticket comes from the branch or title", () => {
  const fromBranch = world([{ k: 1 }], { db: db({ prs: [dbPr(7, null, { branch: "feat/proj-1-work" })], rows: [pullRow(7, HEAD, "On hold", { ticket: "" })] }) });
  const fromTitle = world([{ k: 1 }], {
    db: db({ prs: [dbPr(8, null, { branch: "misc" })], rows: [pullRow(8, HEAD, "Waiting for you", { ticket: "" })] }),
    github: new Map([[8, { ci: "green", conflict: false, branch: "misc", title: "feat: [PROJ-1] add it", bot: false, draft: false, head: HEAD }]]),
  });
  expect(find(fromBranch, "PROJ-1").step).toBe("checks/parked");
  expect(find(fromTitle, "PROJ-1").step).toBe("checks/parked");
});

test("pending questions keep their reading mark even when an imported operator list is present", () => {
  const rows = [{ id: "list:needs", type: "list", state: "open", owner: null, changed: "2026-01-15T11:55:00Z", body: { text: "needs", written: "2026-01-15T11:55:00Z" } }];
  const f = world([{ k: 1 }], { db: db({ rows }), outsideReading: true, questions: null, specsRead: false });
  expect(build(f).model.owed.reading).toEqual(["questions"]);
});

test("14220: a line says its state and what it waits for, and a ticket named only in its sentence changes neither", () => {
  const line = (id: string, rank: number, body: Record<string, unknown>) => ({ id, type: "line", state: "front", owner: "lead", changed: "", body: { rank, what: id, ...body } });
  const rows = [line("a", 1, { runs: "merged:PROJ-9", sentence: "Begins after PROJ-2." }), line("b", 2, { sentence: "BEING BUILT: half done", runs: "now" }), line("c", 3, { sentence: "PROJ-1 is done." })];
  const { order, top } = build(world([{ k: 1, ...DONE }], { db: db({ rows }) })).model;
  expect(top!.front.filter((r) => r.now).map((r) => r.title)).toEqual(["b"]);
  const got = order!.rows.map((r) => [r.title, r.state, r.wait]);
  expect(got).toEqual([["a", "waits", "PROJ-9 to be on main"], ["b", "being built", undefined], ["c", "not known", undefined]]);
});

test("14220: a merged ticket that is still open counts as on main, and a backlog ticket with a blocker or a hold waits", () => {
  const line = (id: string, rank: number, tickets: string) => ({ id, type: "line", state: "front", owner: "lead", changed: "", body: { rank, what: id, tickets } });
  const backlog = { sn: "Backlog", cat: "To Do" };
  const rows = [line("merged", 1, "PROJ-1"), line("blocked", 2, "PROJ-2"), line("held", 3, "PROJ-3")];
  const f = world([{ k: 1 }, { k: 2, ...backlog, blockedBy: ["PROJ-4"] }, { k: 3, ...backlog }, { k: 4 }], {
    db: db({ rows, holds: [{ ticket: "PROJ-3", kind: "operator", reviewBy: null }] }), git: new Map([["PROJ-1", [{ number: 7, title: "", at: "2026-01-14T09:00:00Z" }]]]),
  });
  expect(build(f).model.order!.rows.map((r) => [r.title, r.state, r.wait])).toEqual([["merged", "merged", "its ticket to be closed"], ["blocked", "waits", "PROJ-4 to be on main"], ["held", "waits", "a hold on the ticket"]]);
});

const orderLine = (id: string, rank: number, tickets: string, body: Record<string, unknown> = {}) => ({ id, type: "line", state: "front", owner: "lead", changed: "", body: { rank, what: id, tickets, ...body } });
const workRow = (id: string, state: string, body: Record<string, unknown>) => ({ id, type: "work", state, owner: null, changed: "", body: { text: id, ...body } });
const onMain = (...keys: string[]) => new Map(keys.map((k, i) => [k, [{ number: i + 1, title: "", at: "2026-01-14T09:00:00Z" }]]));

test("14220: a merged ticket with an open rest says part on main, and a row that names it only in its text changes nothing", () => {
  const open = ["PROJ-1", "PROJ-2", "PROJ-3", "PROJ-4", "PROJ-5", "PROJ-6", "PROJ-7"];
  const f = world([{ k: 1 }, { k: 2 }, { k: 3, labels: ["phase:build"] }, { k: 4 }, { k: 5, blockedBy: ["PROJ-9"] }, { k: 6 }, { k: 7 }, { k: 8 }, { k: 9 }, { k: 10, parent: "PROJ-4" }, { k: 11, ...DONE }], {
    git: onMain(...open, "PROJ-8"),
    db: db({ partial: new Set(["PROJ-1"]), holds: [{ ticket: "PROJ-6", kind: "operator", reviewBy: null }], rows: [
      ...open.map((k, i) => orderLine(k, i + 1, k)), orderLine("closed in parts", 8, "PROJ-8,PROJ-11"), orderLine("typed", 9, "PROJ-8", { sentence: "NOBODY: the second half" }), orderLine("closed", 10, "PROJ-11"),
      workRow("w1", "open", { where: "PROJ-2" }), workRow("w2", "open", { text: "see PROJ-8", where: "the docs" }), workRow("w3", "done", { where: "PROJ-8", end: "done" }),
    ] }),
    t3: [node("Design PROJ-7")],
  });
  expect(build(f).model.order!.rows.map((r) => [r.title, r.state, r.wait])).toEqual([
    ...open.map((k) => [k, "part on main", k === "PROJ-5" ? "PROJ-9 to be on main" : k === "PROJ-6" ? "a hold on the ticket" : undefined]),
    ["closed in parts", "merged", "1 ticket to be closed"], ["typed", "part on main", undefined], ["closed", "merged", undefined],
  ]);
});

test("14220: a line its chief let go is let go, with a reason or the word that none is written down", () => {
  const f = world([{ k: 1 }], { db: db({ rows: [orderLine("bare", 1, "", { sentence: "LET GO" }), orderLine("said", 2, "", { sentence: "LET GO: superseded." }), orderLine("open ticket", 3, "PROJ-1", { sentence: "LET GO:" })] }) });
  expect(build(f).model.order!.rows.map((r) => [r.state, r.why])).toEqual([["let go", "no reason is written down"], ["let go", undefined], ["let go", "no reason is written down"]]);
});

test("14220: a let-go row says why, from its work row or from how the ticket was closed", () => {
  const wont = { sn: "Won't Do", cat: "Done" };
  const f = world([{ k: 1, ...wont }, { k: 2, ...wont }, { k: 3, ...wont, res: "Duplicate" }, { k: 4, ...wont }], { db: db({ rows: [
    orderLine("with a reason", 1, "PROJ-1"), orderLine("status only", 2, "PROJ-2"), orderLine("both", 3, "PROJ-1,PROJ-3"), orderLine("by piece", 4, "PROJ-4"), workRow("w2", "done", { pieces: ["2026-01-02#PROJ-4"], end: "letgo", why: "built by others" }),
    workRow("w1", "done", { where: "PROJ-1", end: "letgo", why: "the school uses another calendar" }),
  ] }) });
  expect(build(f).model.order!.rows.map((r) => [r.state, r.why])).toEqual([
    ["let go", "the school uses another calendar"], ["let go", "closed in Jira as Won't Do"], ["let go", "the school uses another calendar; closed in Jira as Duplicate"], ["let go", "built by others"],
  ]);
});

test("14220: a row that is not known names the source that could not be read", () => {
  const rows = [orderLine("quiet", 1, "PROJ-1"), orderLine("no ticket", 2, ""), orderLine("not copied", 3, "PROJ-1,PROJ-99")];
  const got = (states: Partial<Record<SrcId, Src["state"]>>) => build(world([{ k: 1 }], { db: db({ rows }), sources: { ...SOURCES, ...Object.fromEntries(Object.entries(states).map(([id, state]) => [id, { state, stale: false }])) } })).model.order!.rows.map((r) => [r.state, r.why, r.unread]);
  const line = ["not known", "the line names no ticket and no state", undefined];
  expect(got({})).toEqual([["not known", "no sign of work on it", undefined], line, ["not known", "1 of its 2 tickets was not found in the Jira copy", undefined]]);
  const broken = ["not known", "the live sessions and GitHub could not be read", true];
  expect(got({ t3: "error", github: "error" })).toEqual([broken, line, broken]);
  expect(got({ github: "reading" })[0]).toEqual(["not known", "still reading GitHub", true]);
  expect(got({ t3: "absent" })[0]).toEqual(["not known", "no sign of work on it, and the live sessions cannot be seen here", undefined]);
  expect(got({ promises: "error" })[0]).toEqual(["not known", "no sign of work on it", undefined]);
});

test("14220: a merged open ticket is not called on main while a source that could name its rest is unread", () => {
  const f = world([{ k: 1 }, { k: 2, ...DONE }, { k: 3 }], { git: onMain("PROJ-1"), db: db({ rows: [orderLine("a", 1, "PROJ-1"), orderLine("b", 2, "PROJ-1,PROJ-2"), orderLine("c", 3, "PROJ-1,PROJ-3")] }), sources: { ...SOURCES, t3: { state: "error", stale: false } } });
  expect(build(f).model.order!.rows.map((r) => [r.state, r.wait])).toEqual([["not known", undefined], ["not known", undefined], ["part on main", undefined]]);
  expect(build(f).model.order!.rows.map((r) => r.why)).toEqual(["the live sessions could not be read", "the live sessions could not be read", "the live sessions could not be read, so more of it may be open"]);
  expect(build(f).model.order!.rows.map((r) => r.landed)).toEqual([true, true, undefined]);
});

test("14220: a line with one ticket on main and one that is not in the Jira copy has a state of its own", () => {
  const f = world([{ k: 1 }, { k: 2 }], { git: onMain("PROJ-1"), db: db({ rows: [orderLine("a", 1, "PROJ-1,PROJ-99"), orderLine("open rest", 2, "PROJ-1,PROJ-2,PROJ-99"), orderLine("none merged", 3, "PROJ-2,PROJ-99")] }) });
  expect(build(f).model.order!.rows.map((r) => [r.state, r.why, r.onMain])).toEqual([
    ["part on main, rest not found", "1 of its 2 tickets was not found in the Jira copy", "1 of 2 on main"],
    ["part on main", "1 of its 3 tickets was not found in the Jira copy, so more of it may be open", "1 of 3 on main"],
    ["not known", "1 of its 2 tickets was not found in the Jira copy", undefined],
  ]);
});

test("14220: a Jira status left behind does not keep a merged ticket in the building, and its own line is no open rest", () => {
  const rows = [orderLine("left behind", 1, "PROJ-1"), orderLine("still built", 2, "PROJ-2"), orderLine("second change", 3, "PROJ-3"), orderLine("never merged", 4, "PROJ-4"), orderLine("in design", 5, "PROJ-5"), workRow("copy", "running", { where: "PROJ-1", src: "order:left behind" })];
  const f = world([{ k: 1, ...PROG }, { k: 2, ...PROG }, { k: 3, ...PROG }, { k: 4, ...PROG }, { k: 5, labels: ["phase:design"] }], { git: onMain("PROJ-1", "PROJ-2", "PROJ-3", "PROJ-5"), t3: [node("Build PROJ-2"), node("Build PROJ-5")], db: db({ rows, prs: [dbPr(9, "PROJ-3")] }) });
  expect(build(f).model.order!.rows.map((r) => [r.title, r.state, r.wait])).toEqual([
    ["left behind", "merged", "its ticket to be closed"], ["still built", "being built", undefined], ["second change", "in review", undefined], ["never merged", "being built", undefined], ["in design", "part on main", undefined],
  ]);
});

test("14792: a pull request has its title and age, and counts as handed in only with the version that GitHub shows", () => {
  const gh = (title: string) => ({ ci: "green" as const, conflict: false, branch: "b", title, bot: false, draft: false, head: HEAD, createdAt: "2026-01-14T11:00:00Z" });
  const github = new Map([[1, gh("feat: one")], [2, gh("feat: two")], [3, gh("feat: three")]]);
  const m = build(world([{ k: 1 }], { github, handedIn: new Map([[1, HEAD], [2, OLD]]) })).model;
  expect(m.openPullRequests!.map((p) => [p.number, p.title, p.opened, p.handedIn])).toEqual([[1, "feat: one", "2026-01-14T11:00:00Z", true], [2, "feat: two", "2026-01-14T11:00:00Z", undefined], [3, "feat: three", "2026-01-14T11:00:00Z", undefined]]);
  expect([m.handIn, build(world([{ k: 1 }], { github })).model.handIn]).toEqual([true, undefined]);
});

test("pull row matching GitHub head is accepted while db prs lags, active queue holds apply, and old merge_queue entries do not apply without a pull row", () => {
  const pullRow = (number: number, head: string, step: string, extra = {}) => ({
    id: `pull-${number}`, type: "pull", state: "open", owner: null, changed: "2026-01-15T11:00:00Z",
    body: { repo: "example/repo", number, ticket: `PROJ-${number}`, head, step, since: "2026-01-15T11:00:00Z", waits_for: "merge program", hold_reason: "", checks: "passed", conflict: "no", queued: step === "Queued to merge" ? "yes" : "no", merged_at: "", ...extra },
  });
  const gh = new Map([
    [1, { ci: "green" as const, conflict: false, branch: "feat/proj-1", title: "feat: [PROJ-1] a", bot: false, draft: false, head: HEAD }],
    [2, { ci: "green" as const, conflict: false, branch: "feat/proj-2", title: "feat: [PROJ-2] b", bot: false, draft: false, head: HEAD }],
    [3, { ci: "green" as const, conflict: false, branch: "feat/proj-3", title: "feat: [PROJ-3] c", bot: false, draft: false, head: HEAD }],
    [4, { ci: "green" as const, conflict: false, branch: "feat/proj-4", title: "feat: [PROJ-4] d", bot: false, draft: false, head: HEAD, merged: true }],
  ]);
  const f = world([{ k: 1 }, { k: 2 }, { k: 3 }, { k: 4 }, { k: 5, fv: ["v0.9.2"], sn: "Backlog" }, { k: 6, fv: ["v0.9.2"] }], {
    github: gh,
    db: db({
      prs: [dbPr(1, "PROJ-1", { head: OLD }), dbPr(2, "PROJ-2", { head: HEAD }), dbPr(3, "PROJ-3", { head: HEAD })],
      queue: [{ repo: "example/repo", pr: 2, state: "in_flight" }],
      parked: [{ repo: "example/repo", name: "3" }],
      rows: [pullRow(1, HEAD, "Queued to merge")],
    }),
  });
  const m = build(f).model;
  expect(m.openPullRequests!.find((p) => p.number === 1)).toMatchObject({ step: "go/queue", pullStep: "Queued to merge", who: "the merge program" });
  expect(m.openPullRequests!.find((p) => p.number === 2)).toMatchObject({ step: "go/green", pullStep: "Checks passed" });
  expect(m.openPullRequests!.find((p) => p.number === 2)?.note).toBeUndefined();
  expect(m.openPullRequests!.find((p) => p.number === 3)).toMatchObject({ step: "checks/parked", pullStep: "On hold", who: "the chief" });
  expect(m.openPullRequests!.find((p) => p.number === 4)?.pullStep).toBe("Merged");
  expect(m.otherLive!.map((t) => t.key)).toEqual(["PROJ-5", "PROJ-6"]);
});

test("a merged pull request does not keep an open ticket in its old CI step, and a current-head On hold row overrides Draft", () => {
  const gh = new Map([
    [1, { ci: "green" as const, conflict: false, branch: "feat/proj-1", title: "feat: [PROJ-1] a", bot: false, draft: false, head: HEAD, merged: true }],
    [2, { ci: "none" as const, conflict: false, branch: "feat/proj-2", title: "feat: [PROJ-2] b", bot: false, draft: true, head: HEAD }],
  ]);
  const f = world([{ k: 1 }, { k: 2 }, { k: 3, fv: ["v0.9.2"], type: "Bug" }], {
    github: gh,
    db: db({
      prs: [dbPr(1, "PROJ-1", { head: HEAD }), dbPr(2, "PROJ-2", { head: HEAD, draft: true })],
      rows: [pullRow(2, HEAD, "On hold", { ticket: "PROJ-2", waits_for: "chief" })],
    }),
  });
  const m = build(f).model;
  expect(m.tickets.find((t) => t.key === "PROJ-1")!.step).toBe("todo/ready");
  expect(m.tickets.find((t) => t.key === "PROJ-1")!.prs).toEqual([]);
  expect(m.openPullRequests!.find((p) => p.number === 1)).toMatchObject({ step: "done/merged", pullStep: "Merged" });
  expect(m.openPullRequests!.find((p) => p.number === 2)).toMatchObject({ draft: false, pullStep: "On hold" });
  expect(m.otherLive!.find((t) => t.key === "PROJ-3")!.type).toBe("Bug");
});

test("merged pull requests are excluded from work-row links, and otherLive keeps backlog tickets and own parent epics", () => {
  const gh = new Map([
    [50, { ci: "red" as const, conflict: false, branch: "feat/proj-1-done", title: "feat: [PROJ-1] done", bot: false, draft: false, head: HEAD, merged: true }],
  ]);
  const workRow = (id: string, where: string) => ({
    id, type: "work", state: "running", owner: "builder-1", changed: "2026-01-15T11:00:00Z",
    body: { text: `Row ${id}`, who: "builder-1", waits: "", next: "", where, kind: "work", since: "2026-01-15T11:00:00Z", place: 1, rank: 1 },
  });
  const f = world([
    { k: 1 },
    { k: 20, fv: ["v0.9.2"], type: "Epic" },
    { k: 21, fv: ["v0.9.2"], parent: "PROJ-20", sector: "Calendar" },
    { k: 22, fv: ["v0.9.2"], sn: "Backlog", parent: "PROJ-21", sector: "Calendar" },
  ], {
    github: gh,
    db: db({
      prs: [dbPr(50, "PROJ-1", { head: HEAD })],
      rows: [
        { id: "l-ledger", type: "list", state: "open", owner: null, changed: "", body: { text: "ledger", written: "2026-01-15T11:00:00Z" } },
        workRow("bare-merged", "PR 50"),
        workRow("ticket-merged", "PROJ-1 PR 50"),
      ],
    }),
  });
  const m = build(f).model;
  expect(m.work!.running.find((r) => r.id === "bare-merged")!.prs).toEqual([]);
  expect(m.work!.running.find((r) => r.id === "ticket-merged")!.prs).toEqual([]);
  const o21 = m.otherLive!.find((t) => t.key === "PROJ-21")!;
  const o22 = m.otherLive!.find((t) => t.key === "PROJ-22")!;
  expect(o21.parent).toBe("PROJ-20");
  expect(o22.step).toBe("todo/backlog");
  expect(o22.parent).toBeNull();
});

test("active queue holds put a green pull request On hold without a pull row, and a failed T3 refresh keeps retained desk queues", () => {
  const gh = new Map([
    [7, { ci: "green" as const, conflict: false, branch: "feat/proj-1", title: "feat: [PROJ-1] held", bot: false, draft: false, head: HEAD }],
    [8, { ci: "red" as const, conflict: false, branch: "feat/proj-2", title: "feat: [PROJ-2] red", bot: false, draft: false, head: HEAD }],
    [9, { ci: "green" as const, conflict: false, branch: "feat/proj-3", title: "feat: [PROJ-3] other", bot: false, draft: false, head: HEAD }],
  ]);
  const retained = [
    { ...node("Chief desk"), queue: { count: 2, oldest: NOW - 60_000 } },
    { ...node("Idle desk"), queue: { count: 0, oldest: null } },
  ];
  const f = world([{ k: 1 }, { k: 2 }, { k: 3 }], {
    github: gh,
    db: db({
      prs: [dbPr(7, "PROJ-1"), dbPr(8, "PROJ-2"), dbPr(9, "PROJ-3")],
      parked: [{ repo: "example/repo", name: "7" }, { repo: "example/repo", name: "8" }, { repo: "example/other", name: "9" }],
    }),
    t3: retained,
    sources: { ...SOURCES, t3: { state: "error", stale: false, reason: "busy" } },
  });
  const m = build(f).model;
  expect(m.tickets.find((t) => t.key === "PROJ-1")!.prs[0]).toMatchObject({ step: "checks/parked", pullStep: "On hold" });
  expect(m.tickets.find((t) => t.key === "PROJ-2")!.prs[0]).toMatchObject({ step: "checks/failing", pullStep: "A check failed" });
  expect(m.tickets.find((t) => t.key === "PROJ-3")!.prs[0]).toMatchObject({ step: "go/green", pullStep: "Checks passed" });
  expect(m.desks).toEqual([
    { title: "Chief desk", queue: { count: 2, oldest: NOW - 60_000 } },
    { title: "Idle desk", queue: { count: 0, oldest: null } },
  ]);
  const offlineDraft = build(world([{ k: 1 }, { k: 2 }, { k: 3 }], {
    github: null,
    db: db({
      prs: [
        dbPr(7, "PROJ-1", { branch: "feat/proj-1", draft: true }),
        dbPr(8, "PROJ-2", { branch: "feat/proj-2", draft: true }),
        dbPr(9, "PROJ-3", { branch: "feat/proj-3", draft: true }),
      ],
      signed: [{ pr: 7, head: HEAD }, { pr: 8, head: HEAD }],
      parked: [{ repo: "example/repo", name: "9" }],
    }),
    workers: {
      "PROJ-1": [{ pr: 7, head: HEAD, ci: "green" }],
      "PROJ-3": [{ pr: 9, head: HEAD, ci: "green" }],
    },
    sources: { ...SOURCES, github: { state: "error", stale: false, reason: "offline" } },
  })).model;
  expect(offlineDraft.tickets.find((t) => t.key === "PROJ-1")).toMatchObject({ step: "review/open" });
  expect(offlineDraft.tickets.find((t) => t.key === "PROJ-1")!.prs[0]).toMatchObject({ step: "review/open", draft: true, pullStep: "Draft" });
  expect(offlineDraft.tickets.find((t) => t.key === "PROJ-2")).toMatchObject({ step: "checks/unknown" });
  expect(offlineDraft.tickets.find((t) => t.key === "PROJ-2")!.prs[0]).toMatchObject({ step: "checks/unknown", draft: true });
  expect(offlineDraft.tickets.find((t) => t.key === "PROJ-3")).toMatchObject({ step: "checks/parked" });
  expect(offlineDraft.tickets.find((t) => t.key === "PROJ-3")!.prs[0]).toMatchObject({ step: "checks/parked", draft: true, pullStep: "On hold" });

  const cachedGhError = build(world([{ k: 1 }, { k: 2 }, { k: 3 }], {
    github: new Map([
      [7, { ci: "red" as const, conflict: true, branch: "feat/proj-1", title: "feat: [PROJ-1] a", bot: false, draft: false, head: OLD }],
      [8, { ci: "red" as const, conflict: false, branch: "feat/proj-2", title: "feat: [PROJ-2] b", bot: false, draft: false, head: HEAD }],
      [9, { ci: "none" as const, conflict: false, branch: "feat/proj-3", title: "feat: [PROJ-3] c", bot: false, draft: true, head: OLD }],
    ]),
    db: db({
      lastIngest: "2026-01-15T11:30:00Z",
      headSince: new Map([
        ["example/repo#7", "2026-01-15T09:00:00Z"],
        ["example/repo#9", "2026-01-15T09:00:00Z"],
      ]),
      headSeen: new Map([
        ["example/repo#7", "2026-01-15T11:30:00Z"],
        ["example/repo#9", "2026-01-15T11:30:00Z"],
      ]),
      prs: [
        dbPr(7, "PROJ-1", { branch: "feat/proj-1", head: HEAD }),
        dbPr(8, "PROJ-2", { branch: "feat/proj-2", head: HEAD }),
        dbPr(9, "PROJ-3", { branch: "feat/proj-3", head: HEAD, draft: false }),
      ],
      rows: [
        pullRow(7, HEAD, "Queued to merge", { ticket: "PROJ-1" }),
        pullRow(8, HEAD, "On hold", { ticket: "PROJ-2", waits_for: "chief", checks: "passed", queued: "no" }),
      ],
    }),
    sources: { ...SOURCES, github: { state: "error", stale: false, at: "2026-01-15T11:00:00Z", reason: "offline" } },
  })).model;
  expect(cachedGhError.tickets.find((t) => t.key === "PROJ-1")!.prs[0]).toMatchObject({ step: "go/queue", pullStep: "Queued to merge", ci: "green" });
  expect(cachedGhError.way!.groups.flatMap((g) => g.rows).find((r) => r.number === 7)).toMatchObject({ said: "Queued to merge" });
  expect(cachedGhError.tickets.find((t) => t.key === "PROJ-2")!.prs[0]).toMatchObject({ step: "checks/parked", pullStep: "On hold", ci: "green" });
  expect(cachedGhError.tickets.find((t) => t.key === "PROJ-3")!.prs[0]).toMatchObject({ draft: false });
  expect(cachedGhError.notes.find((n) => n.id === "failing-checks")).toBeUndefined();

  const cachedGhNewer = build(world([{ k: 4 }], {
    github: new Map([
      [10, { ci: "green" as const, conflict: false, branch: "feat/proj-4", title: "feat: [PROJ-4] d", bot: false, draft: false, head: HEAD }],
    ]),
    db: db({
      lastIngest: "2026-01-15T11:30:00Z",
      headSince: new Map([["example/repo#10", "2026-01-15T10:00:00Z"]]),
      headSeen: new Map([["example/repo#10", "2026-01-15T10:00:00Z"]]),
      prs: [dbPr(10, "PROJ-4", { branch: "feat/proj-4", head: OLD })],
      rows: [pullRow(10, OLD, "A check failed", { ticket: "PROJ-4", waits_for: "agent", checks: "failed", queued: "no" })],
    }),
    sources: { ...SOURCES, github: { state: "error", stale: false, at: "2026-01-15T11:00:00Z", reason: "offline" } },
  })).model;
  expect(cachedGhNewer.tickets.find((t) => t.key === "PROJ-4")!.prs[0]).toMatchObject({ step: "go/green", pullStep: "Checks passed", ci: "green" });
  expect(cachedGhNewer.way!.groups.flatMap((g) => g.rows).find((r) => r.number === 10)).toMatchObject({ said: "Checks passed" });
});

test("unfinished work and review extras are counted apart on open tickets", () => {
  const f = world([
    { k: 1, labels: ["remainder"] },
    { k: 2, ...PROG, labels: ["remainder", "residual"] },
    { k: 3, labels: ["residual"] },
    { k: 4, labels: ["cr-residual"] },
    { k: 5, labels: ["residual-depth-1"] },
    { k: 6, ...DONE, labels: ["remainder"] },
    { k: 7, ...DONE, labels: ["residual"] },
    { k: 8, sn: "Won't Do", cat: "Done", labels: ["remainder"] },
    { k: 9 },
  ]);
  const { model: m } = build(f);
  expect([m.counts.open, m.counts.remainder, m.counts.residual]).toEqual([6, 2, 3]);
});

test("held pull requests carry explicit hold details across running/failing/queued states without reading unscanned ticket hold text", () => {
  const HEAD = "a".repeat(40);
  const github = new Map([
    [11, { ci: "green" as const, conflict: false, branch: "feat/proj-1", title: "feat: [PROJ-1] a", bot: false, draft: false, head: HEAD }],
    [12, { ci: "running" as const, conflict: false, branch: "feat/proj-2", title: "feat: [PROJ-2] b", bot: false, draft: false, head: HEAD }],
    [13, { ci: "red" as const, conflict: false, branch: "feat/proj-3", title: "feat: [PROJ-3] c", bot: false, draft: false, head: HEAD }],
    [14, { ci: "green" as const, conflict: false, branch: "feat/proj-4", title: "feat: [PROJ-4] d", bot: false, draft: false, head: HEAD }],
    [15, { ci: "green" as const, conflict: false, branch: "feat/proj-5", title: "feat: [PROJ-5] e", bot: false, draft: false, head: HEAD }],
    [16, { ci: "green" as const, conflict: false, branch: "feat/proj-6", title: "feat: [PROJ-6] f", bot: false, draft: false, head: HEAD }],
    [17, { ci: "green" as const, conflict: false, branch: "feat/proj-7", title: "feat: [PROJ-7] g", bot: false, draft: false, head: HEAD }],
  ]);
  const m = build(world([{ k: 1 }, { k: 2 }, { k: 3 }, { k: 4 }, { k: 5 }, { k: 6 }, { k: 7 }], {
    github,
    plain: (s) => s.replace("/secret/path", "(file)"),
    db: db({
      prs: [
        dbPr(11, "PROJ-1", { head: HEAD }),
        dbPr(12, "PROJ-2", { head: HEAD }),
        dbPr(13, "PROJ-3", { head: HEAD }),
        dbPr(14, "PROJ-4", { head: HEAD }),
        dbPr(15, "PROJ-5", { head: HEAD }),
        dbPr(16, "PROJ-6", { head: HEAD }),
        dbPr(17, "PROJ-7", { head: HEAD }),
      ],
      rows: [
        pullRow(11, HEAD, "On hold", { ticket: "PROJ-1", waits_for: "chief", hold_reason: "Wait for schema migration" }),
        pullRow(12, HEAD, "On hold", { ticket: "PROJ-2", waits_for: "chief", hold_reason: "Hold in /secret/path" }),
        pullRow(13, HEAD, "On hold", { ticket: "PROJ-3", waits_for: "chief", hold_reason: "" }),
        pullRow(14, HEAD, "Waiting for you", { ticket: "PROJ-4", waits_for: "you", hold_reason: "", queued: "yes" }),
        pullRow(16, HEAD, "On hold", { ticket: "PROJ-6", waits_for: "chief", hold_reason: "" }),
        pullRow(17, HEAD, "On hold", { ticket: "PROJ-7", waits_for: "chief", hold_reason: "Confirm rollout plan" }),
      ],
      holds: [
        { ticket: "PROJ-4", kind: "operator", reviewBy: null },
        { ticket: "PROJ-5", kind: "file-collision", reviewBy: null },
        { ticket: "PROJ-7", kind: "operator", reviewBy: null },
      ],
      parked: [
        { repo: "example/repo", name: "13", since: "2026-01-15T09:00:00Z" },
        { repo: "example/repo", name: "14", since: "2026-01-15T09:00:00Z" },
        { repo: "example/repo", name: "15", since: "2026-01-15T09:00:00Z" },
      ],
    }),
  })).model;
  const byNum = new Map((m.openPullRequests ?? []).map((p) => [p.number, p]));
  expect(byNum.get(11)!.note).toBe("Wait for schema migration");
  expect(byNum.get(11)!.hold).toBeUndefined();
  expect(byNum.get(12)!.step).toBe("checks/running");
  expect(byNum.get(12)!.hold).toMatchObject({ reason: "Hold in (file)", who: "the chief" });
  expect(byNum.get(13)!.step).toBe("checks/failing");
  expect(byNum.get(13)!.hold).toMatchObject({ reason: "Held in the merge queue", who: "the chief" });
  expect(byNum.get(14)!.hold).toMatchObject({ reason: "Waiting for operator decision", who: "you" });
  expect(byNum.get(15)!.hold).toMatchObject({ reason: "Waiting on a file held by another change", who: "the chief" });
  expect(byNum.get(16)!.hold).toMatchObject({ reason: "No hold reason recorded", who: "the chief" });
  expect(byNum.get(17)!.note).toBe("Confirm rollout plan");
  expect(byNum.get(17)!.hold).toMatchObject({ reason: "Confirm rollout plan", who: "you" });
});
