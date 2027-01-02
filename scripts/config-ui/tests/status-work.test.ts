// Promise: every open row is shown once, under who has it or that nobody has, and the operator's points keep their order and their commands.
import { test, expect } from "bun:test";
import type { DbRow } from "../status-db";
import { buildStatus, type Facts } from "../status-model";
import { needsOf, workOf } from "../status-work";

const NOW = Date.parse("2026-01-15T12:00:00Z"), ago = (h: number) => new Date(NOW - h * 3_600_000).toISOString();
const asIs = (s: string) => s;
const row = (id: string, state: string, body: Record<string, unknown> = {}, owner: string | null = null): DbRow => ({ id, type: "work", state, owner, changed: ago(0.5), body: { text: `Piece ${id}`, who: "builder-1", waits: "", next: "", where: "", kind: "work", since: ago(1), ...body } });
const list = (text: string, hours: number): DbRow => ({ id: `l-${text}`, type: "list", state: "open", owner: null, changed: "", body: { text, written: ago(hours) } });
const need = (id: string, place: number, body: Record<string, unknown> = {}): DbRow => ({ id, type: "need", state: "open", owner: null, changed: "", body: { text: `Point ${id}`, todo: "", part: "Now, when awake", no: String(place), place: String(place), ...body } });
const ids = (rows: { id: string }[]) => rows.map((r) => r.id);

test("13085: the lines of the database are the order of work, front, behind and parked, each by rank, and a dropped one is gone", () => {
  const line = (id: string, state: string, rank: number, body: Record<string, unknown> = {}): DbRow => ({ id, type: "line", state, owner: "lead", changed: ago(1), body: { what: id, rank, ...body } });
  const rows = [line("late", "parked", 1), line("second", "front", 2), line("gone", "dropped", 1), line("after", "behind", 1, { sentence: "waits for a word" }), line("first", "front", 1, { tickets: "PROJ-1, PROJ-2" })];
  const sources = Object.fromEntries(["jira", "db", "git", "t3", "workers", "promises", "owed", "github"].map((id) => [id, { state: "absent", stale: false }]));
  const facts = { jira: null, git: null, t3: null, workers: null, promises: null, owed: null, github: null, slug: null, sources,
    db: { enabled: true, lastIngest: null, tickets: [], prs: [], queue: [], holds: [], openSubtasks: new Map(), partial: new Set(), rows } } as unknown as Facts;
  expect(buildStatus(facts, null, NOW).model.order).toStrictEqual({ title: "The order of work", rows: [
    { title: "first", keys: ["PROJ-1", "PROJ-2"], place: "front", state: "not known", why: "no sign of work on it, and the Jira copy, the state database, the live sessions, GitHub and the merged pull requests cannot be seen here" },
    { title: "second", keys: [], place: "front", state: "not known", why: "the line names no ticket and no state" },
    { title: "after", keys: [], place: "behind", note: "waits for a word", state: "not known", why: "the line names no ticket and no state" }, { title: "late", keys: [], place: "parked", state: "not known", why: "the line names no ticket and no state" },
  ] });
  rows.splice(0, rows.length, line("gone", "dropped", 1));
  expect(buildStatus(facts, null, NOW).model.order).toBeNull();
});

test("without a list in the database there is no work to show, not an empty list", () => {
  expect(workOf([], [], asIs, NOW)).toBeNull();
  expect(workOf([need("a", 1)], [], asIs, NOW)).toBeNull();
  expect(workOf([list("ledger", 1)], [], asIs, NOW)).toEqual({ lists: { ledger: ago(1) }, total: 0, offRows: null, lost: 0, unstarted: [], dropped: [], running: [], waiting: [], faster: [], merged: [] });
});

test("14116: an order without any copied list still opens the first view", () => {
  const line: DbRow = { id: "l-1", type: "line", state: "front", owner: "lead", changed: ago(1), body: { what: "first", rank: 1 } };
  expect(workOf([line], [], asIs, NOW)).not.toBeNull();
});

test("a list that could not be read carries since when", () => {
  const broken = { ...list("needs", 9), body: { text: "needs", written: ago(9), failed: ago(2) } };
  expect(workOf([broken, list("ledger", 1)], [], asIs, NOW)!.failed).toEqual({ needs: ago(2) });
});

test("a row that somebody wrote without any copied list is shown all the same", () => {
  const w = workOf([row("free", "open", { who: "" }), row("a", "claimed", {}, "thread-9")], [], asIs, NOW)!;
  expect([w.lists, ids(w.dropped), ids(w.running)]).toEqual([{}, ["free"], ["a"]]);
});

test("14991: a row whose tickets are all closed is no open work, unless somebody works on it, and the page is told how many there are", () => {
  const rows = [list("ledger", 50), row("over", "open", { where: "PROJ-1, feat/x@abc" }), row("both", "open", { where: "PROJ-1, PROJ-2" }), row("busy", "running", { where: "PROJ-1" }), row("free", "waiting")];
  const w = workOf(rows, [], asIs, NOW, { busy: new Set(), prs: null, closed: (key) => key === "PROJ-1" })!;
  expect([w.over, ids(w.unstarted), ids(w.running), ids(w.waiting)]).toEqual([1, ["both"], ["busy"], ["free"]]);
  expect(workOf(rows, [], asIs, NOW)!.over).toBeUndefined();
  const late = [list("ledger", 50), { ...row("proof", "waiting", { where: "PROJ-1" }), owner: "builder-1" }, row("second", "waiting", { where: "PROJ-1, #77" })];
  const kept = workOf(late, [], asIs, NOW, { busy: new Set(), prs: [{ number: 77, ticket: null }], closed: () => true })!;
  expect([kept.over ?? 0, ids(kept.waiting).sort()]).toEqual([0, ["proof", "second"]]);
});

test("each open piece is in one of dropped, not started, running and waiting, and only one without an owner is dropped", () => {
  const w = workOf([
    list("ledger", 1), row("fresh", "running"), row("late", "running", { since: ago(3.1) }), row("older", "running", { since: ago(2) }), row("queued", "waiting", { waits: "a turn", since: ago(90) }),
    row("free", "open", { who: "" }), row("named", "open"), row("orphan", "waiting", { who: "", since: ago(5) }), row("nowho", "running", { who: "" }), row("ended", "letgo"),
  ], [], asIs, NOW)!;
  expect(w.running.map((r) => [r.id, r.why])).toEqual([["late", "silent"], ["older", undefined], ["fresh", undefined]]);
  expect(ids(w.waiting)).toEqual(["queued"]);
  expect(ids(w.unstarted)).toEqual(["named"]);
  expect(ids(w.dropped)).toEqual(["orphan", "free", "nowho"]);
});

test("the count of rows that were left out comes with the list", () => {
  const kept = list("ledger", 1);
  kept.body.lost = "2";
  expect(workOf([kept], [], asIs, NOW)!.lost).toBe(2);
});

test("13885: a point left out of the operator's own list is counted apart and makes that list incomplete", () => {
  const sources = Object.fromEntries(["jira", "db", "git", "t3", "workers", "promises", "owed", "github"].map((id) => [id, { state: "absent", stale: false }]));
  const built = (lost: string) => {
    const own = list("needs", 1);
    own.body.lost = lost;
    return buildStatus({ jira: null, git: null, t3: null, workers: null, promises: null, owed: null, github: null, slug: null, sources,
      db: { enabled: true, lastIngest: null, tickets: [], prs: [], queue: [], holds: [], openSubtasks: new Map(), partial: new Set(), rows: [list("ledger", 1), own] } } as unknown as Facts, null, NOW).model;
  };
  const one = built("1"), none = built("0");
  expect([one.work!.needsLost, one.work!.lost, one.owed]).toEqual([1, 0, { state: "ok", outsideMissing: true }]);
  expect([none.work!.needsLost, none.owed]).toEqual([undefined, { state: "ok" }]);
});

test("a row that a worker took itself runs, with that worker and since that worker's last word", () => {
  const w = workOf([list("ledger", 1), row("taken", "claimed", { since: ago(30) }, "thread-9"), row("direct", "running", { since: undefined })], [], asIs, NOW)!;
  expect(w.running.map((r) => [r.id, r.state, r.who, r.since])).toEqual([["taken", "running", "thread-9", ago(0.5)], ["direct", "running", "builder-1", ago(0.5)]]);
  expect(w.dropped).toEqual([]);
});

test("what makes our work faster: the order of work in its order, then the capabilities, which stay in the list of work too", () => {
  const w = workOf([list("ledger", 1), row("cap", "running", { kind: "cap" }), row("second", "waiting", { kind: "improve", place: "2", who: "" }), row("first", "running", { kind: "improve", place: "1", who: "" }), row("tenth", "running", { kind: "improve", place: "10" })], [], asIs, NOW)!;
  expect(ids(w.faster)).toEqual(["first", "second", "tenth", "cap"]);
  expect(ids(w.running)).toEqual(["cap"]);
  expect(w.dropped).toEqual([]);
});

test("a copied row that brings no time has no last word, until somebody takes it", () => {
  const copied = { kind: "improve", since: undefined, src: "order:x" };
  const w = workOf([list("order", 1), row("a", "running", copied), row("b", "claimed", copied, "thread-9")], [], asIs, NOW)!;
  expect(w.faster.map((r) => [r.id, r.since])).toEqual([["a", null], ["b", ago(0.5)]]);
});

test("a ticket is a link of its own and not part of the words", () => {
  const w = workOf([list("ledger", 1), row("a", "running", { text: "Draw the month (PROJ-12, PROJ-13) again", where: "PROJ-12 and #7" })], [], asIs, NOW)!;
  expect(w.running[0]).toMatchObject({ text: "Draw the month again", key: "PROJ-12" });
});

test("the operator's points come in their order, without ticket numbers, and a command stays as it was written", () => {
  const plain = (s: string) => s.replaceAll("/some/path", "a file"), redact = (s: string) => s.replaceAll("hunter2", "***");
  const got = needsOf([
    need("b", 10, { part: "Later" }), need("c", 2, { text: "Merge the calendar (PROJ-12)", todo: "Type `run /some/path PROJ-12` and see /some/path of PROJ-12" }), { ...need("gone", 1), state: "done" }, row("w", "open"), need("d", 3, { todo: "`login hunter2`" }),
  ], redact, plain);
  expect(got.map((a) => [a.id, a.no, a.part, a.now])).toEqual([["c", "2", "Now, when awake", true], ["d", "3", "Now, when awake", true], ["b", "10", "Later", false]]);
  expect(got[0]).toMatchObject({ key: null, text: "Merge the calendar", todo: "Type `run /some/path PROJ-12` and see a file of" });
  expect(got[1].todo).toBe("`login ***`");
});

test("rows come by place, then rank, and one without either comes last", () => {
  const w = workOf([
    list("ledger", 1), row("none", "running"), row("late", "running", { place: "5", rank: "2" }), row("unranked", "running", { place: "5" }),
    row("first", "running", { place: "5", rank: "1" }), row("front", "running", { place: "1", rank: "9" }),
  ], [], asIs, NOW)!;
  expect(ids(w.running)).toEqual(["front", "first", "late", "unranked", "none"]);
  expect(w.total).toBe(5);
});

test("a row carries the session on its ticket and its open pull requests, and a pull request no row names is kept apart", () => {
  const links = { busy: new Set(["PROJ-7"]), prs: [{ number: 41, ticket: "PROJ-7" }, { number: 8100, ticket: null }, { number: 8102, ticket: null }, { number: 9, ticket: "PROJ-2" }] };
  const w = workOf([list("ledger", 1), row("a", "running", { where: "PROJ-7" }), row("b", "waiting", { where: "PR 8100 8102", wakes: "main:#9000" })], [], asIs, NOW, links)!;
  expect([w.running[0].busy, w.running[0].prs, w.waiting[0].busy, w.waiting[0].prs, w.waiting[0].wakes, w.offRows]).toEqual([true, [41], false, [8100, 8102], "main:#9000", [9]]);
});

test("an improvement that runs and was silent for hours is marked silent", () => {
  const w = workOf([list("ledger", 1), row("quiet", "running", { kind: "improve", since: ago(4) }), row("lively", "running", { kind: "improve" }), row("order", "open", { kind: "improve", who: "" })], [], asIs, NOW)!;
  expect(Object.fromEntries(w.faster.map((r) => [r.id, r.why]))).toEqual({ quiet: "silent", lively: undefined, order: undefined });
});

test("14470: the chief's word for a line of the order reaches the page, and a line without one carries none", () => {
  const w = workOf([list("order", 1), row("a", "running", { kind: "improve", stage: "merging" }), row("b", "running", { kind: "improve" })], [], asIs, NOW)!;
  expect(w.faster.map((r) => r.stage)).toEqual(["merging", undefined]);
});

test("14470: a line for nobody that somebody has claimed is shown as theirs", () => {
  const nobody = { kind: "improve", stage: "nobody", who: "" };
  const w = workOf([list("order", 1), row("a", "open", nobody), row("b", "claimed", nobody, "worker-1")], [], asIs, NOW)!;
  const seen = new Map([...w.faster, ...w.dropped].map((r) => [r.id, [r.who, r.stage]]));
  expect([seen.get("a"), seen.get("b")]).toEqual([["", "nobody"], ["worker-1", undefined]]);
});

test("the reference of a row goes through the path filter", () => {
  const w = workOf([list("ledger", 1), row("x", "open", { kind: "improve", src: "ledger:/srv/notes/plan.md" })], [], (s) => s.replace(/\/srv\/\S+/, "[path]"), NOW)!;
  expect(w.faster.map((r) => r.ref)).toEqual(["[path]"]);
});

test("each work row carries the version of its ticket or linked pull request, or none when unversioned", () => {
  const sources = Object.fromEntries(["jira", "db", "git", "t3", "workers", "promises", "owed", "github"].map((id) => [id, { state: "ok", stale: false }]));
  const issue = (k: number, fv: string[]) => ({
    k, p: "PROJ", sn: "To Do", cat: "To Do", res: "", fv, labels: [], sector: "Calendar", upd: ago(1),
    title: `Ticket ${k}`, blockedBy: [], type: "Task", priority: "Medium", parent: null, created: ago(10),
  });
  const rows = [
    list("ledger", 1),
    row("v1", "running", { where: "PROJ-1" }),
    row("v2", "waiting", { where: "PROJ-2" }),
    row("pr-v1", "running", { where: "PR 50" }),
    row("bare", "open", { who: "", where: "" }),
  ];
  const github = new Map([[50, { ci: "running" as const, conflict: false, branch: "feat/proj-1-work", title: "Work", bot: false, draft: false }]]);
  const facts = {
    jira: { issues: new Map([["PROJ-1", issue(1, ["v1.0"])], ["PROJ-2", issue(2, ["v2.0"])]]), current: "v1.0", versions: [{ n: "v1.0", rel: false, date: "" }, { n: "v2.0", rel: false, date: "" }] },
    db: { enabled: true, lastIngest: null, tickets: [], prs: [], queue: [], holds: [], openSubtasks: new Map(), partial: new Set(), rows, signed: [], parked: [], gone: [] },
    git: new Map(), t3: [], workers: {}, promises: null, owed: [], github, slug: "o/n", sources,
  } as unknown as Facts;
  const w = buildStatus(facts, "v1.0", NOW).model.work!;
  const byId = Object.fromEntries([...w.running, ...w.waiting, ...w.dropped, ...w.unstarted].map((r) => [r.id, r.version]));
  expect(byId).toEqual({ v1: "v1.0", v2: "v2.0", "pr-v1": "v1.0", bare: "none" });
});
