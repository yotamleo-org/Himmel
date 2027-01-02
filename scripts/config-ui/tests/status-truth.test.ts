// Promise: failing checks and conflicts come from GitHub, every operator item is ready, covered or not ready in exactly one place, and the bell names only a pull request that nobody has.
// Covers status-github.ts and status-asks.ts over snapshots with the shapes of real answers (status-gh-prs.json, status-owed.jsonl).
import { test, expect, afterEach } from "bun:test";
import { mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { T3Node } from "../agui-web/src/fleet-model";
import CASES from "../../handover/chief-kit/operator-ready-cases.json";
import LINES from "../../handover/chief-kit/ledger-line-cases.json";
import REASONS from "../../handover/chief-kit/operator-reasons.json";
import { openLedger, readLedger, type OwedItem } from "../board";
import { startServer } from "../server";
import { newAsks } from "../public/status-notes.js";
import { liveRows, operatorItems, plainNeed } from "../status-asks";
import type { DbFacts } from "../status-db";
import { awaitingApprovalOf, ciOf, parseMainCiRuns, parsePrs, readGithub, readMainCiRuns, readPrChecks, parsePrChecks } from "../status-github";
import { prBucket } from "../public/status.js";
import { buildStatus, type Facts, type Issue } from "../status-model";
import type { Src, SrcId, StatusModel } from "../status-types";
// @ts-ignore the fixture is plain ESM
import { ghPr, seedGithub, seedSources, seedStatusDb } from "../../state/tests/status-fixture.mjs";

const FIX = join(import.meta.dir, "fixtures"), GH = parsePrs(readFileSync(join(FIX, "status-gh-prs.json"), "utf8"));
const undo: (() => void)[] = [];
afterEach(() => { while (undo.length) undo.pop()!(); });
const scratch = () => { const d = mkdtempSync(join(realpathSync(tmpdir()), "status-truth-")); undo.push(() => rmSync(d, { recursive: true, force: true })); return d; };

const NOW = Date.parse("2026-01-15T12:00:00Z"), HEAD = "a".repeat(40);
const TITLES = ["Draw the month", "Import events from a file", "Store times in one time zone", "Send the weekly report", "Show a week view", "Count events by month", "Keep reports for a year"];
const issue = (k: number): Issue => ({ k, p: "PROJ", sn: "In Review", cat: "In Progress", res: "", fv: ["v0.9.1"], labels: [], sector: "Calendar", upd: "", title: TITLES[k - 1], blockedBy: [], type: "Story", priority: "High", parent: null, created: "" });
const SOURCES = Object.fromEntries((["jira", "db", "git", "t3", "workers", "promises", "owed", "github"] as SrcId[]).map((id) => [id, { state: "ok", stale: false }])) as Record<SrcId, Src>;
/** The database rows of the same eight pull requests: it knows the branch, the author and the ticket in the branch name, and nothing about CI. */
const PRS: DbFacts["prs"] = [["feat/proj-1-month", "PROJ-1"], ["fix/proj-2-import", "PROJ-2"], ["fix/proj-3-zone", "PROJ-3"], ["fix/proj-4-mail", "PROJ-4"], ["feat/week-view", null], ["dependabot/pip/tools/minor-and-patch-1a2b", "PATCH-1"], ["refactor/readers", null], ["refactor/writers", null]]
  .map(([branch, ticket], i) => ({ repo: "example/repo", number: 51 + i, ticket, branch: branch!, author: i === 5 ? "app/dependabot" : "human", head: HEAD, draft: false }));
const thread = (title: string, prs: number[], state: T3Node["state"] = "waiting"): T3Node => ({ threadId: title, parent: null, title, role: "builder", state, instance: null, model: null, createdAt: 1, updatedAt: null, ticket: null, prs: prs.map((number) => ({ number, url: null, open: true })) });
const facts = (x: Partial<Facts> = {}): Facts => ({
  jira: { issues: new Map(TITLES.map((_, i) => [`PROJ-${i + 1}`, issue(i + 1)])), current: "v0.9.1", versions: [{ n: "v0.9.1", rel: false, date: "" }] },
  db: { enabled: true, lastIngest: null, tickets: [], prs: PRS, queue: [], holds: [], openSubtasks: new Map(), partial: new Set(), rows: [], orderLog: [], signed: [], parked: [], gone: [] },
  git: new Map(), t3: [], workers: {}, promises: null, owed: [], github: GH, sources: SOURCES, slug: "Example/Repo", ...x,
});
const build = (x: Partial<Facts> = {}) => buildStatus(facts(x), null, NOW).model;
const stepsOf = (m: StatusModel) => Object.fromEntries(m.tickets.flatMap((t) => t.prs.map((p) => [p.number, [p.step, p.ci]])));
const countOf = (m: StatusModel, id: string) => m.stages.flatMap((s) => s.steps).find((s) => s.id === id)!.count;

test("14315: the repository list follows GitHub across versions, duplicate tickets and a lagging database", () => {
  const { jira, db } = facts();
  jira!.issues.get("PROJ-3")!.sn = jira!.issues.get("PROJ-3")!.cat = "Done";
  jira!.issues.get("PROJ-4")!.fv = [];
  const saved = JSON.parse(readFileSync(join(FIX, "status-gh-prs.json"), "utf8"));
  saved[1].title = "[PROJ-1] [PROJ-2] second change";
  saved[1].headRefName = "fix/proj-1-more";
  saved[1].isDraft = true;
  const github = parsePrs(JSON.stringify(saved));
  db!.prs = [PRS[0], { ...PRS[1], number: 90 }, { ...PRS[0], repo: "other/repo" }];
  for (const database of [db, null]) {
    const m = build({ jira, github, db: database });
    expect(m.openPullRequests).toHaveLength(8);
    expect(m.openPullRequests!.map((p) => [p.number, p.ticket, p.scope])).toEqual([
      [51, "PROJ-1", "here"], [52, "PROJ-1", "here"], [53, "PROJ-3", "here"], [54, "PROJ-4", "elsewhere"],
      [55, "PROJ-5", "here"], [56, null, "unlinked"], [57, null, "unlinked"], [58, null, "unlinked"],
    ]);
    expect(m.openPullRequests![1]).toMatchObject({ draft: true, step: "review/conflict" });
    expect(m.tickets.flatMap((t) => t.prs.map((p) => p.number))).not.toContain(90);
    expect(countOf(m, "checks/failing")).toBe(1);
  }
  expect(build({ github: new Map() }).openPullRequests).toEqual([]);
  expect(build({ github: null }).openPullRequests).toBeNull();
});

test("14315: a failed GitHub refresh keeps newer database work off the last good GitHub list", () => {
  const github = new Map([[51, GH.get(51)!]]);
  const m = build({ github, sources: { ...SOURCES, github: { state: "error", stale: false } } });
  expect(m.openPullRequests!.map((p) => p.number)).toEqual([51]);
  expect(stepsOf(m)[52]).toEqual(["checks/unknown", "unknown"]);
  const current = build({ github });
  expect(stepsOf(current)[52]).toBeUndefined();
});

test("14315: without Jira a replacement can use the ticket known from the previous PR", () => {
  const github = parsePrs(JSON.stringify([{ number: 91, headRefName: "fix/proj-1-more" }]));
  const m = build({ jira: null, github });
  expect(m.openPullRequests).toMatchObject([{ number: 91, ticket: "PROJ-1" }]);
  expect(stepsOf(m)).toEqual({ 91: ["review/open", "none"] });
});

test("failing checks and conflicts come from GitHub, not from the worker records", () => {
  const stale = { "PROJ-1": [{ pr: 51, head: HEAD, ci: "running" }], "PROJ-2": [{ pr: 52, head: HEAD, ci: "green" }] };
  const m = build({ workers: stale });
  expect(stepsOf(m)).toEqual({ 51: ["checks/failing", "red"], 52: ["review/conflict", "green"], 53: ["go/green", "green"], 54: ["checks/running", "running"], 55: ["review/open", "none"] });
  expect(["checks/failing", "review/conflict", "review/open"].map((id) => countOf(m, id))).toEqual([1, 1, 3]);
  expect(m.notes.find((n) => n.id === "failing-checks")).toMatchObject({ n: 2, refs: ["PROJ-1", "example/repo#56"] });
  expect(m.counts.ciUnknown).toBe(0);
});

test("14822: the answers of a gate count for the shown project only, with the middle time and what nine of ten stay under", () => {
  const db = facts().db!, answer = (gate: string, seconds: number | null, failed = false, repo: string | null = "example/repo", hours = 1, cause?: string) => ({ gate, repo, failed, seconds, at: NOW - hours * 3_600_000, ...(cause ? { cause } : {}) });
  db.gates = [answer("small", 30), answer("small", 10, true), answer("small", 20), answer("proof", 200), answer("small", 999, true, "other/repo")];
  const since = new Date(NOW - 3_600_000).toISOString(), small = { runs: 3, failed: 1, middle: 20, within: 30, since }, proof = { runs: 1, failed: 0, middle: 200, within: 200, since };
  expect(build({ db }).gateRuns).toEqual({ day: { small, proof }, week: { small, proof } });
  expect(build({ db, slug: null }).gateRuns).toEqual({ day: {}, week: {} });
  db.gates = [answer("small", 10, true, undefined, 2, "text"), answer("small", 50, true, undefined, 30, "lint"), answer("small", 70, false, undefined, 167.5)];
  const turns = [answer("judge", 9, true, null, 100), answer("merge", null, true, undefined, 3, "conflict")], runs = build({ db, turns }).gateRuns!;
  expect(runs.day).toEqual({ small: { runs: 1, failed: 1, middle: 10, within: 10, causes: { text: 1 } }, merge: { runs: 1, failed: 1, middle: null, within: null, since: new Date(NOW - 3 * 3_600_000).toISOString(), causes: { conflict: 1 } } });
  expect(runs.week).toMatchObject({ small: { runs: 3, failed: 2, middle: 50, causes: { text: 1, lint: 1 } }, judge: { runs: 1, failed: 1 } });
  expect([runs.week.small.since, runs.reading, build({ db, turns: null }).gateRuns!.reading]).toEqual([undefined, undefined, true]);
});

test("without an answer from GitHub a pull request is not known, never waiting for review, and nothing found is no zero", () => {
  const m = build({ github: null, workers: { "PROJ-1": [{ pr: 51, head: HEAD, ci: "running" }] } });
  expect(stepsOf(m)).toEqual({ 51: ["checks/running", "running"], 52: ["checks/unknown", "unknown"], 53: ["checks/unknown", "unknown"], 54: ["checks/unknown", "unknown"] });
  expect([m.counts.ciUnknown, countOf(m, "checks/unknown"), countOf(m, "checks/failing"), countOf(m, "review/conflict")]).toEqual([3, 3, null, null]);
  const some = build({ github: new Map([...GH].filter(([n]) => n !== 53)) });
  expect([countOf(some, "checks/failing"), countOf(some, "review/conflict")]).toEqual([1, 1]);
});

test("the newest run of a check decides, and one that has not finished is newer than any that has", () => {
  const run = (conclusion: string, startedAt: string, status = "COMPLETED") => ({ name: "unit", workflowName: "CI", status, conclusion, startedAt });
  expect(ciOf([run("SUCCESS", "2026-01-15T10:00:00Z"), run("FAILURE", "2026-01-15T08:00:00Z")])).toBe("green");
  expect(ciOf([run("SUCCESS", "2026-01-15T08:00:00Z"), run("FAILURE", "2026-01-15T10:00:00Z")])).toBe("red");
  expect(ciOf([run("FAILURE", "2026-01-15T10:00:00Z"), run("", "0001-01-01T00:00:00Z", "QUEUED")])).toBe("running");
  expect(ciOf([{ context: "Reviewer", state: "PENDING" }, run("SKIPPED", "")])).toBe("running");
  expect([ciOf([run("CANCELLED", "")]), ciOf([run("NEUTRAL", "")]), ciOf([])]).toEqual(["red", "green", "none"]);
});

test("a ledger line becomes plain words and a day", () => {
  const rows: [string, string, string | undefined][] = [
    ["PROJ-5: PROJ-5 PR #44: The month page shows a count: owed → operator by 2026-01-14", "The month page shows a count", "2026-01-14"],
    ["PROJ-2 proof after merged PR #41: VM rows: an import merges, plus one more (overdue)", "VM rows: an import merges, plus one more", undefined],
    ["PROJ-3 proof after merged PR #42: live proof of the window, by 2026-01-03", "Live proof of the window", "2026-01-03"],
    ["Confirm that the old reports still open", "Confirm that the old reports still open", undefined],
  ];
  for (const [line, text, due] of rows) expect(plainNeed(line)).toEqual({ text, ...(due ? { due } : {}) });
});

const FINDING: OwedItem = { actor: "operator", source: "operator-critical finding", key: "PROJ-7", title: "Keep reports for a year", act: "rule on each finding",
  ctx: "H12 (spend-grant) in spec round 4, a.critic-spec-r4.md; H12 (spend-grant) in spec round 5, a.critic-spec-r5.md; H12 (spend-grant) in plan round 4, a.critic-plan-r4.md" };

const written = (rows: object[], tail = "") => {
  const dir = scratch();
  writeFileSync(join(dir, "owed.jsonl"), rows.map((r) => JSON.stringify(r)).join("\n") + "\n" + tail);
  return dir;
};
const items = (rows: object[], questions: OwedItem[] | null = [], titleOf = (_key: string): string | undefined => undefined) => operatorItems(readLedger(written(rows)).rows, questions, titleOf);
type Items = ReturnType<typeof operatorItems>;
const groupOf = (got: Items, id: string) => (got.ready.some((a) => a.id === id) ? "ready" : got.ready.some((a) => a.covers.includes(id)) ? "covered" : got.notReady.some((n) => n.id === id) ? "notReady" : "none");

for (const c of CASES as { name: string; id: string; group: string; missing?: string; rows: object[] }[]) {
  test(`13230 case: ${c.name}`, () => {
    const got = items(c.rows);
    expect([groupOf(got, c.id), got.notReady.find((n) => n.id === c.id)?.reason]).toEqual([c.group, c.missing]);
  });
}

const step = (id: string, x = {}) => ({ op: "add", id, kind: "step", actor: "operator", action: "next-step", next_action: "Send the message", capability: "own-account", due: "2027-02-01", text: "Check it", ...x });
const ruling = (id: string, x = {}) => ({ op: "add", id, kind: "ruling", actor: "operator", text: `Rule ${id}`, ...x });
const notice = (id: string, source: string) => ({ op: "add", id, kind: "ruling", actor: "operator", action: "notify", source_id: source, text: `Notice ${id}` });
const outsideAsk = (source: string, key: string | null, title: string): OwedItem => ({ actor: "operator", source: source as OwedItem["source"], key, title, ctx: title, act: "answer" });

test("13230: a card holds the step, the reason and what else is open on its ticket", () => {
  const rows = [ruling("o1"), step("o2", { key: "PROJ-7", answers: "o1" }), notice("o3", "o1"), notice("o4", "o2"), notice("o5", "PROJ-7"),
    { op: "add", id: "o6", kind: "proof", actor: "chief", key: "PROJ-3", text: "Prove the import" }, notice("o7", "o6"), notice("o8", "o6")];
  const finding = { ...FINDING, key: "PROJ-7" }, chief: OwedItem = { ...FINDING, actor: "chief", key: "PROJ-4" };
  const questions = [finding, chief, outsideAsk("unsigned spec", "PROJ-6", "Sign the week view"), outsideAsk("handoff", null, "Send the form"),
    outsideAsk("pool hold", "PROJ-7", "Held on your words"), outsideAsk("owed ledger", "PROJ-5", "Counted already")];
  const got = items(rows, questions, (key) => `Title of ${key}`);
  expect(got.ready).toEqual([{ id: "o2", key: "PROJ-7", title: "Title of PROJ-7", text: "Check it", due: "2027-02-01", todo: "Send the message", why: REASONS["own-account"],
    covers: ["o1", "PROJ-7", "operator-critical finding: PROJ-7"], also: ["Rule on one open review finding: H12 (spend-grant)"] }]);
  expect(got.notReady).toEqual([
    { id: "o6", key: "PROJ-3", text: "Prove the import", reason: "a step row" },
    { id: "unsigned spec: PROJ-6", key: "PROJ-6", text: "Sign the week view", reason: "a step row" },
    { id: "handoff: Send the form", key: null, text: "Send the form", reason: "a step row" },
  ]);
  expect(items(rows, null).notReady.map((n) => n.id)).toEqual(["o6"]);
});

test("13230: two ready rows on one ticket are two cards, and the earlier one takes the other ask", () => {
  const got = items([step("o1", { key: "PROJ-1", due: "2027-03-01" }), step("o2", { key: "PROJ-1", due: "2027-02-01" })], [outsideAsk("handoff", "PROJ-1", "Answer the reader")]);
  expect(got.ready.map((a) => [a.id, a.covers])).toEqual([["o2", ["handoff: PROJ-1"]], ["o1", []]]);
  expect(got.notReady).toEqual([]);
});

test("13230: what a named row covered moves to the card of the row that names it", () => {
  const got = items([step("o1", { key: "PROJ-1" }), step("o2", { answers: "o1" }), notice("o3", "PROJ-1")]);
  expect(got.ready.map((a) => [a.id, a.covers])).toEqual([["o2", ["o1", "PROJ-1"]]]);
});

test("13824: a notice of a closed ticket is dropped, one of an open ticket stays, and one naming no cause is counted apart", () => {
  const rows = [{ op: "add", id: "o1", kind: "proof", key: "PROJ-1", text: "Prove it" }, notice("o2", "o1"),
    { op: "add", id: "o3", kind: "proof", key: "PROJ-2", text: "Prove that" }, notice("o4", "o3"),
    step("o5", { key: "PROJ-1" }), step("o6"), ruling("o7"), step("o8", { key: "PROJ-2", answers: "o7" }),
    ruling("o9"), step("o10", { key: "PROJ-1", answers: "o9" }),
    ruling("o11", { key: "PROJ-2" }), step("o12", { key: "PROJ-1", answers: "o11" })];
  const got = liveRows(readLedger(written(rows)).rows, (key) => key === "PROJ-1");
  expect([got.rows.map((r) => r.id), got.noCause]).toEqual([["o1", "o3", "o4", "o7", "o8", "o11"], ["o6"]]);
});

test("14127: the answers are looked up, not searched for again with every row", () => {
  const count = 200;
  let reads = 0;
  const rows = readLedger(written(Array.from({ length: count }, (_, i) => ruling(`o${i + 1}`)))).rows.map((r) => Object.defineProperty({ ...r }, "answers", { get: () => { reads++; return undefined; } }));
  expect(liveRows(rows, () => false).noCause).toHaveLength(count);
  expect(reads).toBeLessThan(count * 10);
});

test("13230: a damaged line is counted, and a blank one is not", () => {
  const good = [step("o1"), { op: "correct", ref: "o1", text: "x" }, { op: "close", ref: "o9" }];
  for (const bad of ["[1]", '"o1"', "5", "null", "{}", '{"op":"edit","id":"o2"}', '{"op":"add","id":"o2"', "{} {}"]) {
    expect([bad, readLedger(written(good, `${bad}\n`)).damaged]).toEqual([bad, 1]);
  }
  for (const blank of ["", "\n", "  \n\t"]) expect([blank, readLedger(written(good, blank)).damaged]).toEqual([blank, 0]);
  const dir = written(good, "{ half");
  expect(openLedger(dir)).toEqual(readLedger(dir).rows);
  expect(openLedger(dir).map((r) => r.id)).toEqual(["o1"]);
});

for (const { name, line } of LINES.damaged) test(`13270 damaged line: ${name}`, () => {
  expect(readLedger(written([step("o1")], `${line}\n`))).toMatchObject({ damaged: 1, rows: [{ id: "o1" }] });
});
for (const { name, line } of LINES.sound) test(`13270 sound line: ${name}`, () => {
  expect(readLedger(written([step("o1")], `${line}\n`)).damaged).toBe(0);
});

test("13230: every operator item is in exactly one group", () => {
  let seed = 13230;
  const rnd = () => { seed = (seed + 0x6d2b79f5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
  const pick = <T>(list: T[]) => list[Math.floor(rnd() * list.length)];
  for (let ledger = 0; ledger < 500; ledger++) {
    const { rows, questions, expected } = mixedLedger(rnd, pick);
    const got = items(rows, questions);
    const ids = [...got.ready.map((a) => a.id), ...got.ready.flatMap((a) => a.covers), ...got.notReady.map((n) => n.id)];
    expect([ledger, ids.sort()]).toEqual([ledger, expected.sort()]);
  }
});

test("13230: the bell never counts more than Needs you", () => {
  let seed = 31;
  const rnd = () => { seed = (seed + 0x6d2b79f5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
  const pick = <T>(list: T[]) => list[Math.floor(rnd() * list.length)];
  const map = new Map<string, string>(), storage = { getItem: (k: string) => map.get(k) ?? null, setItem: (k: string, v: string) => void map.set(k, v) };
  let counted = 0;
  for (let ledger = 0; ledger < 500; ledger++) {
    const { rows, questions } = mixedLedger(rnd, pick);
    const asks = items(rows, questions).ready, marks: Record<string, string> = {};
    for (const a of asks) if (rnd() < 0.5) marks[a.id] = rnd() < 0.5 ? JSON.stringify([a.text, a.todo, a.due, true]) : "old";
    storage.setItem("himmel-status-seen", JSON.stringify(marks));
    const fresh = newAsks(asks, storage, Date.parse("2028-01-01T00:00:00Z")) as typeof asks;
    expect(fresh.length).toBeLessThanOrEqual(asks.length);
    expect(fresh.every((a) => asks.includes(a))).toBe(true);
    counted += asks.length - fresh.length;
  }
  expect(counted).toBeGreaterThan(0);
});

function mixedLedger(rnd: () => number, pick: <T>(list: T[]) => T) {
  const size = 1 + Math.floor(rnd() * 10), ids = Array.from({ length: size }, (_, i) => `o${i + 1}`), KEYS = ["PROJ-1", "PROJ-2", "PROJ-3"];
  const rows: Record<string, unknown>[] = ids.map((id) => {
    const action = pick(["next-step", "next-step", "next-step", "notify", undefined]);
    return {
      op: "add", id, kind: pick(["step", "step", "step", "ruling", "proof"]), actor: pick(["operator", "operator", "operator", "chief"]), action, text: `Row ${id}`,
      key: pick([...KEYS, undefined]), next_action: pick(["Do it", "Do it", " ", undefined]), capability: pick(["own-account", "rule", "approval", undefined]),
      due: pick(["2027-02-01", "2027-03-01", "soon", undefined]), answers: rnd() < 0.3 ? pick(ids) : undefined,
      source_id: action === "notify" ? pick([...ids, ...KEYS, undefined]) : undefined,
    };
  });
  const next = new Map<string, string | null>(), closes: Record<string, unknown>[] = [];
  let extra = size;
  for (const row of [...rows]) {
    const how = rnd(), ref = row.id as string;
    if (how >= 0.3) continue;
    if (how < 0.1) { next.set(ref, null); closes.push({ op: "close", ref, key: "PROJ-9" }); continue; }
    const id = `o${++extra}`;
    rows.push({ ...row, id });
    next.set(ref, id);
    closes.push(how < 0.2 ? { op: "close", ref, key: id, superseded_by: id } : { op: "close", ref, key: `rewake:${id}` });
  }
  const now = (id: string): string | null => { let at: string | null = id; while (at && next.has(at)) at = next.get(at)!; return at; };
  const open = new Map(rows.filter((r) => !next.has(r.id as string)).map((r) => [r.id as string, r]));
  const want = new Set<string>();
  for (const [id, r] of open) {
    if (r.actor !== "operator") continue;
    const source = r.action === "notify" ? (r.source_id as string | undefined) : undefined;
    if (!source) { want.add(id); continue; }
    if (!/^o\d+$/.test(source)) { want.add(source); continue; }
    const at = now(source);
    if (at && open.has(at) && (at === id || open.get(at)!.actor !== "operator")) want.add(at);
  }
  const questions = Array.from({ length: Math.floor(rnd() * 4) }, (_, i) => outsideAsk("handoff", pick([...KEYS, null]), `Line ${i}`));
  for (const q of questions) want.add(`handoff: ${q.key ?? q.title}`);
  return { rows: [...rows, ...closes], questions, expected: [...want] };
}

test("the bell names a pull request only when no ticket, no thread and no bot has it", () => {
  const note = (x: Partial<Facts> = {}) => build(x).notes.find((n) => n.id === "unowned-prs");
  expect(note()).toMatchObject({ n: 2, refs: ["example/repo#57", "example/repo#58"], text: "2 open pull requests have no ticket or agent" });
  expect(note({ t3: [thread("One reader", [57]), thread("Judge PR #58", [], "running")] })).toBeUndefined();
  expect(note({ github: null })!.refs).toEqual(["example/repo#55", "example/repo#57", "example/repo#58"]);
  expect(build().tickets.find((t) => t.key === "PROJ-5")!.prs.map((p) => p.number)).toEqual([55]);
});

test("GitHub that cannot be asked is absent, and one that fails is an error", async () => {
  const dir = scratch(), gh = (body: string) => { const f = join(dir, `gh-${Math.random()}`); writeFileSync(f, `#!/bin/sh\n${body}\n`, { mode: 0o755 }); return { PATH: process.env.PATH, GH_CMD: f }; };
  expect(await readGithub({ GH_CMD: join(dir, "none") }, "o/n")).toEqual({ absent: "the gh program is not on this machine" });
  expect(await readGithub(gh("exit 4"), "o/n")).toEqual({ absent: "gh is not logged in to GitHub" });
  expect(await readGithub({}, null)).toEqual({ absent: "this checkout has no GitHub repository" });
  expect(readGithub(gh("echo 'HTTP 502: bad gateway' >&2; exit 1"), "o/n")).rejects.toThrow("HTTP 502: bad gateway");
  expect(readGithub(gh("echo no"), "o/n")).rejects.toThrow("printed no JSON");
  const asked = gh(`echo "$@" > '${join(dir, "args")}'; echo '[]'`);
  expect(await readGithub(asked, "o/n")).toEqual({ prs: new Map() });
  expect(readFileSync(join(dir, "args"), "utf8")).toStartWith("pr list --repo o/n --state open --limit 200 --json number,");
  expect(readFileSync(join(dir, "args"), "utf8")).toContain("isDraft");
  const full = Array.from({ length: 201 }, (_, i) => ({ number: i + 1 }));
  const duplicate = [...full.slice(0, 199), full[0]];
  const over = await readGithub(gh(`if [ "$8" = 200 ]; then echo '${JSON.stringify(duplicate)}'; else echo '${JSON.stringify(full)}'; fi`), "o/n");
  expect("prs" in over && over.prs.size).toBe(201);
  expect(readFileSync(join(dir, "args"), "utf8")).toStartWith("pr list --repo o/n --state open --limit 200 --json number,headRefName,headRefOid,");
  const parsed = parsePrs(JSON.stringify([{ number: 7, headRefName: "b", headRefOid: HEAD, title: "t" }, { number: 8, headRefName: "c", title: "u" }]));
  expect(parsed.get(7)?.head).toBe(HEAD);
  expect(parsed.get(8)?.head).toBeUndefined();
});

test("the page asks through gh-read.sh, and a refused or slow answer reads as before", async () => {
  const dir = scratch(), used = join(dir, "used");
  writeFileSync(used, "");
  const gh = (body: string) => { writeFileSync(join(dir, "gh"), `#!/bin/sh\n${body}\n`, { mode: 0o755 }); return { PATH: `${dir}:${process.env.PATH}`, HOME: dir, GH_READ_ENV_ROOT: dir, GH_READ_USED_FILE: used }; };
  expect(await readGithub(gh("echo '[]'"), "o/n")).toEqual({ prs: new Map() });
  expect(readFileSync(used, "utf8")).toStartWith("main graphql");
  await expect(readGithub(gh("echo 'API rate limit exceeded' >&2; exit 1"), "o/n")).rejects.toThrow("API rate limit exceeded");
  await expect(readGithub(gh("exit 1"), "o/n")).rejects.toThrow("gh pr list failed");
  await expect(readGithub({ ...gh("exec sleep 4"), GH_READ_TIMEOUT: "1" }, "o/n")).rejects.toThrow("GitHub did not answer in time");
  expect(await readGithub(gh("exit 4"), "o/n")).toEqual({ absent: "gh is not logged in to GitHub" });
  expect(await readGithub(gh("exit 127"), "o/n")).toEqual({ absent: "the gh program is not on this machine" });
});

test("the server joins GitHub's answer, keeps the last good one when GitHub fails, and says so", async () => {
  const dir = scratch(), db = seedStatusDb(dir), src = seedSources(dir), clock = { ahead: 0 };
  const red = { statusCheckRollup: [{ name: "unit", status: "COMPLETED", conclusion: "FAILURE" }] };
  const gh = seedGithub(dir, [ghPr(12, "proj-2-review", "feat: [PROJ-2] count", red), ghPr(13, "proj-3-draft", "feat: [PROJ-3] repeat", { mergeable: "CONFLICTING" }), ghPr(14, "stray", "docs: [PROJ-11] a line")]);
  const env = { PATH: process.env.PATH, HANDOVER_DIR: join(dir, "handover"), CONFIG_UI_IDLE_MS: "60000", HIMMEL_STATUS_OPERATOR_VIEW: "on", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), HIMMEL_SECRETS_KEYRING: "off", HIMMEL_CONFIG_DIR: join(dir, "conf"), HIMMEL_FLEET_T3_DB_TTL_MS: "0", ...db.env, ...src.env };
  const s = startServer({ onIdle: () => {}, port: 0, token: "t".repeat(64), env, now: () => Date.now() + clock.ahead });
  undo.push(() => s.stop());
  const read = async () => (await fetch(`http://127.0.0.1:${s.port}/api/status`, { headers: { "x-himmel-token": "t".repeat(64) } })).json() as Promise<StatusModel>;
  const model = async () => {
    let m = await read();
    for (let i = 0; i < 300 && m.owed.reading; i++) { await Bun.sleep(50); m = await read(); }
    return m;
  };
  const steps = (m: StatusModel) => ["PROJ-2", "PROJ-3", "PROJ-11"].map((k) => m.tickets.find((t) => t.key === k)!.step);
  const m = await model();
  expect(steps(m)).toEqual(["checks/failing", "review/conflict", "review/open"]);
  expect(m.notes.map((n) => n.id)).not.toContain("unowned-prs");
  writeFileSync(gh, "#!/bin/sh\necho 'HTTP 502: bad gateway' >&2\nexit 1\n");
  clock.ahead = 6 * 60_000;
  const after = await model();
  expect([after.sources.github.state, after.sources.github.reason, after.sources.github.at]).toEqual(["error", "HTTP 502: bad gateway", m.sources.github.at]);
  expect(steps(after)).toEqual(steps(m));
  expect(after.openPullRequests).toEqual(m.openPullRequests);
  expect(after.notes.find((n) => n.id === "sources")!.refs).toEqual(["github"]);
});

test("a ticket a row of the list waits for comes with its title, its version and whether it is finished", () => {
  const issues = new Map(facts().jira!.issues);
  issues.set("PROJ-90", { ...issue(1), k: 90, fv: ["v0.9.0"], cat: "Done", sn: "Done", res: "Done", title: "Read an old file" });
  const rows = [
    { id: "l", type: "list", state: "open", owner: null, changed: "", body: { text: "ledger", written: new Date(NOW).toISOString() } },
    { id: "w", type: "work", state: "waiting", owner: null, changed: "", body: { text: "Waits", who: "builder-1", kind: "work", wakes: "main:PROJ-90" } },
  ];
  const m = build({ jira: { ...facts().jira!, issues }, db: { ...facts().db!, rows } });
  expect([m.outside["PROJ-90"]?.title, m.outside["PROJ-90"]?.done]).toEqual(["Read an old file", true]);
});

test("readMainCiRuns reads active ci.yml runs on main including workflow_dispatch and ignores pull_request runs", async () => {
  const dir = scratch(), gh = (body: string) => { const f = join(dir, `gh-runs-${Math.random()}`); writeFileSync(f, `#!/bin/sh\n${body}\n`, { mode: 0o755 }); return { PATH: process.env.PATH, GH_CMD: f }; };
  const sample = [
    { databaseId: 910, status: "in_progress", conclusion: "", createdAt: "2026-01-15T11:55:00Z", headSha: HEAD, event: "workflow_dispatch" },
    { databaseId: 909, status: "completed", conclusion: "success", createdAt: "2026-01-15T11:00:00Z", headSha: HEAD, event: "pull_request" },
    { databaseId: 908, status: "completed", conclusion: "failure", createdAt: "2026-01-15T10:00:00Z", headSha: "b".repeat(40), event: "schedule" },
  ];
  expect(parseMainCiRuns(JSON.stringify(sample))).toEqual([
    { id: 910, workflow: "ci.yml", status: "in_progress", conclusion: null, at: "2026-01-15T11:55:00Z", headSha: HEAD, event: "workflow_dispatch" },
    { id: 908, workflow: "ci.yml", status: "completed", conclusion: "failure", at: "2026-01-15T10:00:00Z", headSha: "b".repeat(40), event: "schedule" },
  ]);
  const asked = gh(`echo "$@" > '${join(dir, "run-args")}'; echo '${JSON.stringify(sample)}'`);
  const res = await readMainCiRuns(asked, "o/n");
  expect("runs" in res && res.runs.map((r) => [r.id, r.status, r.event])).toEqual([[910, "in_progress", "workflow_dispatch"], [908, "completed", "schedule"]]);
  expect(readFileSync(join(dir, "run-args"), "utf8")).toStartWith("run list --repo o/n --workflow ci.yml --branch main --limit 20 --json databaseId,");
  expect(await readMainCiRuns({ GH_CMD: join(dir, "none") }, "o/n")).toEqual({ absent: "the gh program is not on this machine" });
});

test("the checks of pull requests are counted per push: ended ones only, from the longest workflow of each, and no number below ten", async () => {
  const at = (min: number) => new Date(NOW - 7_200_000 + min * 60_000).toISOString();
  const run = (headSha: string, minutes: number, over: object = {}) => ({ headSha, status: "completed", conclusion: "success", startedAt: at(0), updatedAt: at(minutes), workflowName: "Pull request", ...over });
  const rows = [
    ...Array.from({ length: 8 }, (_, i) => [run(`p${i}`, i + 1), run(`p${i}`, 0.3, { workflowName: "Short" })]).flat(),
    run("bad", 20, { conclusion: "failure" }), run("bad", 1), run("late", 30, { conclusion: "timed_out" }),
    run("going", 90, { status: "in_progress", conclusion: "" }), run("newer", 1, { conclusion: "cancelled" }), run("newer", 1),
    run("p1", 90, { conclusion: "skipped" }), run("p2", 90, { conclusion: "failure", workflowName: "codeowner-review-gate" }),
  ];
  const ten = { pushes: 10, failed: 2, minutes: 5, within: 20 };
  expect(parsePrChecks(JSON.stringify(rows), 500)).toEqual(ten);
  expect(parsePrChecks(JSON.stringify([...rows, run("cut", 1)]), rows.length + 1)).toEqual(ten);
  expect(parsePrChecks(JSON.stringify(rows.filter((r) => r.headSha !== "late")), 500)).toBeNull();
  const dir = scratch(), gh = join(dir, "gh");
  writeFileSync(join(dir, "rows"), JSON.stringify(rows));
  writeFileSync(gh, `#!/bin/sh\necho "$@" > '${join(dir, "args")}'\ncat '${join(dir, "rows")}'\n`, { mode: 0o755 });
  expect(await readPrChecks({ PATH: process.env.PATH, GH_CMD: gh }, "o/n", NOW)).toEqual(ten);
  expect(readFileSync(join(dir, "args"), "utf8")).toStartWith(`run list --repo o/n --event pull_request --created <=${new Date(NOW - 3_600_000).toISOString().slice(0, 19)}Z --limit 500 `);
  expect(await readPrChecks({ GH_CMD: join(dir, "none") }, "o/n", NOW)).toBeNull();
});

test("approval-only checks classify from real gh pr list fields without timeouts or non-FAILURE conclusions, and per-role verdicts stay independent on one head", () => {
  const ok = { name: "unit", workflowName: "CI", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-01-15T10:00:00Z" };
  const gateFail = { name: "codeowner-review-gate", workflowName: "codeowner-review-gate", status: "COMPLETED", conclusion: "FAILURE", startedAt: "2026-01-15T10:00:00Z" };
  const gateTimeout = { name: "codeowner-review-gate", workflowName: "codeowner-review-gate", status: "COMPLETED", conclusion: "TIMED_OUT", startedAt: "2026-01-15T10:00:00Z" };
  const gateStartupFail = { name: "codeowner-review-gate", workflowName: "codeowner-review-gate", status: "COMPLETED", conclusion: "STARTUP_FAILURE", startedAt: "2026-01-15T10:00:00Z" };
  const gateError = { name: "codeowner-review-gate", workflowName: "codeowner-review-gate", status: "COMPLETED", conclusion: "ERROR", startedAt: "2026-01-15T10:00:00Z" };
  const gateCancelled = { name: "codeowner-review-gate", workflowName: "codeowner-review-gate", status: "COMPLETED", conclusion: "CANCELLED", startedAt: "2026-01-15T10:00:00Z" };
  const unitFail = { name: "unit", workflowName: "CI", status: "COMPLETED", conclusion: "FAILURE", startedAt: "2026-01-15T10:00:00Z" };
  expect(awaitingApprovalOf([ok, gateFail], "red", "REVIEW_REQUIRED")).toBe(true);
  expect(awaitingApprovalOf([ok, gateFail], "red", null)).toBe(false);
  expect(awaitingApprovalOf([ok, gateFail], "red", "", true)).toBe(true);
  expect(awaitingApprovalOf([ok, gateFail], "red", "CHANGES_REQUESTED", true)).toBe(false);
  expect(awaitingApprovalOf([ok, gateFail], "red", "APPROVED")).toBe(false);
  expect(awaitingApprovalOf([ok, gateTimeout], "red", "REVIEW_REQUIRED")).toBe(false);
  expect(awaitingApprovalOf([ok, gateTimeout], "red", "", true)).toBe(false);
  expect(awaitingApprovalOf([ok, gateStartupFail], "red", "REVIEW_REQUIRED")).toBe(false);
  expect(awaitingApprovalOf([ok, gateError], "red", "REVIEW_REQUIRED")).toBe(false);
  expect(awaitingApprovalOf([ok, gateCancelled], "red", "REVIEW_REQUIRED")).toBe(false);
  expect(awaitingApprovalOf([unitFail, gateFail], "red", "REVIEW_REQUIRED")).toBe(false);
  expect(awaitingApprovalOf([ok], "green", "REVIEW_REQUIRED")).toBe(true);
  expect(awaitingApprovalOf([ok], "green", "APPROVED")).toBe(false);

  const github = parsePrs(JSON.stringify([
    { number: 61, headRefName: "feat/proj-1-outside", headRefOid: HEAD, title: "[PROJ-1] outside PR", statusCheckRollup: [ok, gateFail], reviewDecision: "REVIEW_REQUIRED" },
    { number: 62, headRefName: "feat/proj-2-both", headRefOid: HEAD, title: "[PROJ-2] red + gate", statusCheckRollup: [unitFail, gateFail], reviewDecision: "REVIEW_REQUIRED" },
    { number: 63, headRefName: "feat/proj-3-auto", headRefOid: HEAD, title: "[PROJ-3] auto merge", statusCheckRollup: [ok], autoMergeRequest: { enabledAt: "2026-01-15T10:00:00Z" } },
    { number: 64, headRefName: "feat/proj-4-review-req", headRefOid: HEAD, title: "[PROJ-4] review required", statusCheckRollup: [ok], reviewDecision: "REVIEW_REQUIRED" },
    { number: 65, headRefName: "feat/proj-5-gate-timeout", headRefOid: HEAD, title: "[PROJ-5] gate timed out", statusCheckRollup: [ok, gateTimeout], reviewDecision: "REVIEW_REQUIRED" },
    { number: 66, headRefName: "feat/proj-6-gate-fetch", headRefOid: HEAD, title: "[PROJ-6] gate fetch failed", statusCheckRollup: [ok, gateFail], reviewDecision: null },
    { number: 67, headRefName: "dependabot/npm/foo", headRefOid: HEAD, title: "chore(deps): bump foo", author: { login: "app/dependabot", is_bot: true }, isCrossRepository: false, statusCheckRollup: [ok, gateFail], reviewDecision: "" },
    { number: 68, headRefName: "feat/fork-change", headRefOid: HEAD, title: "feat: fork contribution", author: { login: "contributor", is_bot: false }, isCrossRepository: true, statusCheckRollup: [ok, gateFail], reviewDecision: "" },
  ]));
  const db = {
    ...facts().db!,
    prs: [],
    verdicts: [
      { repo: "example/repo", pr: 63, branch: "feat/proj-3-auto", head: HEAD, qid: "r1", name: "reader", verdict: "GO" as const, cause: null, at: "2026-01-15T11:30:00Z" },
      { repo: "example/repo", pr: 63, branch: "feat/proj-3-auto", head: HEAD, qid: "j1", name: "judge", verdict: "GO" as const, cause: null, at: "2026-01-15T11:00:00Z" },
      { repo: "example/repo", pr: 63, branch: "feat/proj-3-auto", head: HEAD, qid: "r0", name: "reader", verdict: "NO-GO" as const, cause: "old finding", at: "2026-01-15T10:00:00Z" },
      { repo: "example/repo", pr: 63, branch: "feat/proj-3-auto", head: null, qid: "mcp:launch:1111aaaa", name: "round-1", verdict: "NO-GO" as const, cause: "initial judge issue", at: "2026-01-15T10:15:00Z" },
      { repo: "example/repo", pr: 63, branch: "feat/proj-3-auto", head: null, qid: "mcp:launch:2222bbbb", name: "round-1", verdict: "GO" as const, cause: null, at: "2026-01-15T11:45:00Z" },
      { repo: "example/repo", pr: 62, branch: "feat/proj-2-both", head: HEAD, qid: "mcp:launch:3333cccc", name: "round-1", verdict: "GO" as const, cause: null, at: "2026-01-15T11:30:00Z" },
      { repo: "example/repo", pr: 62, branch: "feat/proj-2-both", head: HEAD, qid: "r2", name: "reader", verdict: "NO-GO" as const, cause: "reader found bug", at: "2026-01-15T11:00:00Z" },
      { repo: "example/repo", pr: 64, branch: "feat/proj-4-review-req", head: HEAD, qid: "r4", name: "reader", verdict: "GO" as const, cause: null, at: "2026-01-15T11:30:00Z" },
      { repo: "example/repo", pr: 64, branch: "feat/proj-4-review-req", head: HEAD, qid: "j4", name: "judge", verdict: "NO-GO" as const, cause: "judge proof gap", at: "2026-01-15T11:00:00Z" },
      { repo: "example/repo", pr: 61, branch: "feat/proj-1-outside", head: "b".repeat(40), qid: "r1", name: "reader", verdict: "NO-GO" as const, cause: "stale head", at: "2026-01-15T11:00:00Z" },
      { repo: "repo", pr: null, branch: "PROJ-7", head: null, qid: "j7", name: "judge", verdict: "GO" as const, cause: null, at: "2026-01-15T11:30:00Z" },
      { repo: "repo", pr: null, branch: "PROJ-7", head: null, qid: "r7", name: "reader", verdict: "NO-GO" as const, cause: "scope mismatch", at: "2026-01-15T11:00:00Z" },
    ],
  };
  const m = build({ github, db });
  const byNum = new Map(m.openPullRequests!.map((p) => [p.number, p]));
  expect(byNum.get(61)!.awaitingApproval).toBe(true);
  expect(prBucket(byNum.get(61)!)).toBe("operator");
  expect(byNum.get(62)!.awaitingApproval).toBeUndefined();
  expect(prBucket(byNum.get(62)!)).toBe("red-check");
  expect(byNum.get(63)!.autoMerge).toBe(true);
  expect(byNum.get(64)!.awaitingApproval).toBe(true);
  expect(byNum.get(65)!.awaitingApproval).toBeUndefined();
  expect(prBucket(byNum.get(65)!)).toBe("red-check");
  expect(byNum.get(66)!.awaitingApproval).toBeUndefined();
  expect(prBucket(byNum.get(66)!)).toBe("red-check");
  expect(byNum.get(67)!.awaitingApproval).toBe(true);
  expect(prBucket(byNum.get(67)!)).toBe("operator");
  expect(byNum.get(68)!.awaitingApproval).toBe(true);
  expect(prBucket(byNum.get(68)!)).toBe("operator");
  expect(m.reviewFindings).toEqual([
    { pr: 62, repo: "Example/Repo", ticket: "PROJ-2", cause: "reader found bug" },
    { pr: 64, repo: "Example/Repo", ticket: "PROJ-4", cause: "judge proof gap" },
    { pr: null, repo: "Example/Repo", ticket: "PROJ-7", cause: "scope mismatch" },
  ]);
});

test("newer PR-specific GO clears an earlier ticket-only NO-GO for the same role without resurrecting it in ticket fallback", () => {
  const ok = { name: "unit", workflowName: "CI", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-01-15T10:00:00Z" };
  const github = parsePrs(JSON.stringify([
    { number: 71, headRefName: "feat/proj-3-cleared", headRefOid: HEAD, title: "[PROJ-3] cleared finding", statusCheckRollup: [ok] },
    { number: 72, headRefName: "feat/proj-4-partial", headRefOid: HEAD, title: "[PROJ-4] reader still unresolved", statusCheckRollup: [ok] },
  ]));
  const db = {
    ...facts().db!,
    prs: [],
    verdicts: [
      { repo: "example/repo", pr: null, branch: "PROJ-3", head: null, qid: "r-old", name: "reader", verdict: "NO-GO" as const, cause: "old ticket-only reader issue", at: "2026-01-15T10:00:00Z" },
      { repo: "example/repo", pr: null, branch: "PROJ-3", head: "b".repeat(40), qid: "j-old", name: "judge", verdict: "NO-GO" as const, cause: "old head ticket-only judge issue", at: "2026-01-15T10:05:00Z" },
      { repo: "example/repo", pr: 71, branch: "feat/proj-3-cleared", head: HEAD, qid: "r-new", name: "reader", verdict: "GO" as const, cause: null, at: "2026-01-15T11:00:00Z" },
      { repo: "example/repo", pr: 71, branch: "feat/proj-3-cleared", head: HEAD, qid: "j-new", name: "judge", verdict: "GO" as const, cause: null, at: "2026-01-15T11:05:00Z" },
      { repo: "example/repo", pr: null, branch: "PROJ-4", head: null, qid: "r-open", name: "reader", verdict: "NO-GO" as const, cause: "reader still open", at: "2026-01-15T10:00:00Z" },
      { repo: "example/repo", pr: 72, branch: "feat/proj-4-partial", head: HEAD, qid: "j-ok", name: "judge", verdict: "GO" as const, cause: null, at: "2026-01-15T11:00:00Z" },
    ],
  };
  const m = build({ github, db });
  expect(m.reviewFindings).toEqual([
    { pr: 72, repo: "Example/Repo", ticket: "PROJ-4", cause: "reader still open" },
  ]);
});

test("a newer PR-specific GO from another repository does not clear a ticket-only NO-GO in the dashboard repository", () => {
  const db = {
    ...facts().db!,
    prs: [
      { repo: "other/repo", number: 75, ticket: "PROJ-3", branch: "feat/proj-3-other", author: "human", head: HEAD, draft: false },
      { repo: "example/repo", number: 76, ticket: "PROJ-4", branch: "feat/proj-4-same", author: "human", head: HEAD, draft: false },
    ],
    verdicts: [
      { repo: "example/repo", pr: null, branch: "PROJ-3", head: null, qid: "r-old", name: "reader", verdict: "NO-GO" as const, cause: "dashboard repo reader defect", at: "2026-01-15T10:00:00Z" },
      { repo: "other/repo", pr: 75, branch: "feat/proj-3-other", head: HEAD, qid: "r-other", name: "reader", verdict: "GO" as const, cause: null, at: "2026-01-15T11:00:00Z" },
      { repo: "example/repo", pr: null, branch: "PROJ-4", head: null, qid: "r-old4", name: "reader", verdict: "NO-GO" as const, cause: "same repo reader defect", at: "2026-01-15T10:00:00Z" },
      { repo: "example/repo", pr: 76, branch: "feat/proj-4-same", head: HEAD, qid: "r-same4", name: "reader", verdict: "GO" as const, cause: null, at: "2026-01-15T11:00:00Z" },
    ],
  };
  const m = build({ github: null, db });
  expect(m.reviewFindings).toEqual([
    { pr: null, repo: "Example/Repo", ticket: "PROJ-3", cause: "dashboard repo reader defect" },
  ]);
});

test("an unresolved NO-GO on another repository PR does not suppress a dashboard repository ticket-only NO-GO for the same ticket", () => {
  const db = {
    ...facts().db!,
    prs: [
      { repo: "other/repo", number: 77, ticket: "PROJ-3", branch: "feat/proj-3-other", author: "human", head: HEAD, draft: false },
      { repo: "example/repo", number: 78, ticket: "PROJ-4", branch: "feat/proj-4-same", author: "human", head: HEAD, draft: false },
    ],
    verdicts: [
      { repo: "other/repo", pr: 77, branch: "feat/proj-3-other", head: HEAD, qid: "r-other-nogo", name: "reader", verdict: "NO-GO" as const, cause: "other repo defect", at: "2026-01-15T11:00:00Z" },
      { repo: "example/repo", pr: null, branch: "PROJ-3", head: null, qid: "r-dash-nogo", name: "reader", verdict: "NO-GO" as const, cause: "dashboard repo ticket defect", at: "2026-01-15T10:30:00Z" },
      { repo: "example/repo", pr: 78, branch: "feat/proj-4-same", head: HEAD, qid: "r-same-nogo", name: "reader", verdict: "NO-GO" as const, cause: "same repo PR defect", at: "2026-01-15T11:00:00Z" },
      { repo: "example/repo", pr: null, branch: "PROJ-4", head: null, qid: "r-same-ticket", name: "reader", verdict: "NO-GO" as const, cause: "same repo ticket defect", at: "2026-01-15T10:30:00Z" },
    ],
  };
  const m = build({ github: null, db });
  expect(m.reviewFindings).toEqual([
    { pr: 77, repo: "other/repo", ticket: "PROJ-3", cause: "other repo defect" },
    { pr: 78, repo: "example/repo", ticket: "PROJ-4", cause: "same repo PR defect" },
    { pr: null, repo: "Example/Repo", ticket: "PROJ-3", cause: "dashboard repo ticket defect" },
  ]);
});
