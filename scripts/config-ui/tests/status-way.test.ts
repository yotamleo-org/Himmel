// Promise: the first view names how many pull requests hang, the longest wait and who acts, counts a step only for its own head, and never takes a missing step for a free way.
// Every row starts from a made-up database with the real schema and goes through the real reader, the model and the page's own drawing.
import { test, expect, beforeEach, afterEach } from "bun:test";
import { mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { breakdown } from "../public/status-breakdown.js";
import { ticketPage } from "../public/status-ticket.js";
import { readDbFacts } from "../status-db";
import { buildStatus, ticketMore, type Facts } from "../status-model";
import type { Src, SrcId } from "../status-types";
import { wordsOf } from "../status-way";
// @ts-ignore plain ESM
import { GO_STEPS } from "../../state/reducers.mjs";
// @ts-ignore the fixture is plain ESM
import { HEAD, seedStatusDb, wayEvents } from "../../state/tests/status-fixture.mjs";

class El {
  children: (El | string)[] = []; dataset: Record<string, string> = {}; attrs: Record<string, string> = {}; className = ""; onclick?: (() => void) | null;
  readonly style = { setProperty() {} };
  constructor(readonly tag: string) {}
  append(...kids: (El | string)[]) { this.children.push(...kids.filter((k) => k !== "")); }
  setAttribute(k: string, v: string) { this.attrs[k] = v; }
  get lastChild() { return this.children.at(-1); }
  set textContent(v: string) { this.children = [v]; }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  find(want: (el: El) => boolean): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [...(want(c) ? [c] : []), ...c.find(want)])); }
  cls(name: string) { return this.find((e) => e.className === name); }
}
const world = globalThis as unknown as { document: unknown }, realDocument = world.document, dirs: string[] = [];
beforeEach(() => { world.document = { createElement: (tag: string) => new El(tag) }; });
afterEach(() => { world.document = realDocument; while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true }); });

type Event = [kind: string, subject: string, body: object, ts: string];
const NOW = new Date(), HOUR = 3_600_000, at = (hours: number) => new Date(NOW.getTime() - hours * HOUR).toISOString();
const step = (key: string, number: number, head_sha: string, name: string, hours: number): Event => ["pr.go_step", key, { number, head_sha, step: name }, at(hours)];
const seen = (number: number, branch: string, head: string, hours: number): Event => ["pr.seen", `o/n#${number}`, { repo: "o/n", number, branch, author: "human", is_draft: 0, is_fork: 0, created_at: at(100), head }, at(hours)];
const OLD = "b".repeat(40), NEW = "c".repeat(40);

const IDS: SrcId[] = ["jira", "db", "git", "t3", "workers", "promises", "owed", "github"];
function facts(events: Event[], about?: string, over: Partial<Facts> = {}, db: Partial<Src> = {}): Facts {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), "status-way-"));
  dirs.push(dir);
  const sources = Object.fromEntries(IDS.map((id) => [id, { state: "ok", stale: false, ...(id === "db" ? db : {}) }])) as Record<SrcId, Src>;
  return { jira: null, db: readDbFacts(seedStatusDb(dir, { events, now: NOW }).env, undefined, about), git: null, t3: null, workers: null, promises: null, owed: null, github: null, sources, slug: "o/n", ...over };
}
const page = (f: Facts, ui: object = {}, go: (p: object) => void = () => {}) => {
  const { model, closed } = buildStatus(f, null, NOW.getTime());
  return breakdown({ ...model, closed: closed.tickets }, ui, go) as unknown as El;
};
const first = (el: El) => el.cls("w21-way")[0];
const sentence = (el: El) => first(el).find((e) => e.tag === "h2")[0].textContent;
const groups = (el: El) => first(el).cls("w21-waygrp").map((g) => [g.attrs["aria-label"], ...g.cls("w21-wayrow").map((r) => r.dataset.way)]);
const row = (el: El, number: number) => first(el).find((e) => e.dataset.way === `o/n#${number}`)[0].textContent;
const recordPage = (f: Facts, key: string) => {
  const { model, closed } = buildStatus(f, null, NOW.getTime());
  return (ticketPage({ ...model, closed: closed.tickets, more: { [key]: ticketMore(f, key) } }, { t: key }, () => {}) as unknown as El).cls("w21-record")[0];
};
const lines = (el: El) => el.cls("w21-ev").map((r) => r.children.slice(1).map((c) => (c as El).textContent).join(" / "));

test("three pull requests at three steps: the sentence names the count, the longest wait and who acts, and the groups are in that order", () => {
  const el = page(facts(wayEvents(NOW)));
  expect(sentence(el)).toStartWith("3 pull requests hang. PR #21 has waited longest: 3 days, for the agent or the chief.");
  expect(groups(el).slice(0, 2)).toEqual([["The agent or the chief has to act: 1", "o/n#21"], ["The chief has to act: 2", "o/n#22", "o/n#12"]]);
  expect(row(el, 21)).toMatch(/^PROJ-1PR #21Go signedWaiting since \d+ \w+( \d+)?, 3 daysNext: Merge it$/);
  expect(row(el, 12)).toMatch(/Reviewed by the independent reviewer \(judge\)Waiting since .*, 5 hoursNext: Sign the go$/);
  expect(first(el).textContent).not.toMatch(/[0-9a-f]{12}|\/|not urgent/i);
});

test("a merge recorded for an older head does not hide the pull request that got a new one", () => {
  const el = page(facts([seen(12, "proj-2-review", OLD, 9), step("PROJ-2", 12, OLD, "manual-merge", 8), seen(12, "proj-2-review", NEW, 4), step("PROJ-2", 12, NEW, "judge", 3)]));
  expect(row(el, 12)).toContain("Reviewed by the independent reviewer (judge)");
});

test("a step of an older head has to be repeated and waits since the new head came, and the same step at the present head counts", () => {
  const old = row(page(facts([seen(12, "proj-2-review", OLD, 9), step("PROJ-2", 12, OLD, "go-signed", 8), seen(12, "proj-2-review", NEW, 4)])), 12);
  expect(old).toContain("Go signed, but for an older commit: this step has to be repeated");
  expect(old).toMatch(/, 4 hoursNext: Sign the go again$/);
  const present = row(page(facts([seen(12, "proj-2-review", NEW, 9), step("PROJ-2", 12, NEW, "go-signed", 8)])), 12);
  expect(present).toMatch(/PR #12Go signedWaiting since .*, 8 hoursNext: Merge it$/);
});

test("a step at the present head stands beside older ones, and the furthest of them is the one shown", () => {
  const f = facts([seen(12, "proj-2-review", OLD, 9), step("PROJ-2", 12, OLD, "go-signed", 8), seen(12, "proj-2-review", NEW, 4), step("PROJ-2", 12, NEW, "checklist", 3), step("PROJ-2", 12, NEW, "ready", 2)]);
  expect(row(page(f), 12)).toMatch(/PR #12Final checklist doneWaiting since .*, 3 hoursNext: Decide on the go$/);
});

test("a pull request without a step is counted apart, and without any step the page does not say that nothing hangs", () => {
  const some = page(facts(wayEvents(NOW)));
  expect(sentence(some)).toEndWith(" 2 more have no step recorded yet, so this page cannot say whether they hang.");
  expect(groups(some).at(-1)).toEqual(["No step recorded yet: 2", "o/n#13", "o/n#14"]);
  const none = page(facts([]));
  expect(sentence(none)).toBe("No step is recorded yet for 3 open pull requests, so this page cannot say whether they hang.");
  expect(row(none, 14)).toBe("No ticketPR #14No step recorded yet");
});

test("a merge that is recorded no longer hangs, and a step of another ticket's pull request with the same number is not taken", () => {
  const f = facts([step("PROJ-2", 12, HEAD, "go-signed", 8), step("PROJ-2", 12, HEAD, "merged", 1), step("PROJ-77", 13, OLD, "go-signed", 8)]);
  expect(sentence(page(f))).toBe("No step is recorded yet for 2 open pull requests, so this page cannot say whether they hang. 1 pull request is recorded as merged and still listed as open.");
});

test("a pull request seen on GitHub before the next database feed has no recorded step", () => {
  const github: Facts["github"] = new Map([[99, { ci: "none", conflict: false, branch: "new", title: "New work", bot: false, draft: false }]]);
  expect(groups(page(facts([], undefined, { github })))).toEqual([["No step recorded yet: 1", "o/n#99"]]);
});

test("a present head that is not recorded is said in the row", () => {
  expect(row(page(facts([step("PROJ-3", 13, OLD, "judge", 2)])), 13)).toContain("The present commit of this pull request is not recorded, so the step may have to be repeated.");
});

test("a database that is missing, switched off or unreadable is named, and the rest of the page stays", () => {
  const none = page(facts([], undefined, { db: null }, { state: "absent", reason: "there is no state database on this machine yet" }));
  expect(first(none).textContent).toBe("This page cannot say which pull requests hang. The state database is not there: there is no state database on this machine yet.");
  expect(none.cls("w21-fbox")).toHaveLength(1);
  const off = page(facts(wayEvents(NOW), undefined, {}, { state: "disabled", reason: "the state database is switched off, so this is the last recorded data" }));
  expect(first(off).textContent).toContain("The state database is switched off");
  const bad = page(facts(wayEvents(NOW), undefined, {}, { state: "error", reason: "file is not a database" }));
  expect(first(bad).textContent).toContain("The state database could not be read: file is not a database. This is the last good read.");
  expect(groups(bad)).toHaveLength(3);
});

test("a group of more than five shows the rest on request", () => {
  const went: any[] = [], f = facts(Array.from({ length: 7 }, (_, i) => seen(30 + i, `stray-${i}`, OLD, 1))), el = page(f, {}, (p) => went.push(p));
  expect(groups(el)[0]).toHaveLength(6);
  const [more] = first(el).cls("w21-more");
  expect(more.textContent).toBe("Show all 10");
  more.onclick!();
  expect(groups(page(f, went[0]))[0]).toHaveLength(11);
});

test("a step of an unlinked pull request stays found after new commits", () => {
  const el = page(facts([seen(30, "stray", OLD, 9), step("PROJ-9", 30, OLD, "go-signed", 8), seen(30, "stray", NEW, 4)]));
  expect(row(el, 30)).toContain("Go signed, but for an older commit: this step has to be repeated");
});

test("a pull request without a recorded commit is not told to merge", () => {
  const text = row(page(facts([step("PROJ-3", 13, OLD, "go-signed", 2)])), 13);
  expect(text).toContain("Next: Check which commit is the present one");
  expect(text).not.toContain("Merge it");
});

test("where another repository has the same number, a step of the shared ticket is not taken", () => {
  const twin: Event = ["pr.seen", "o/other#12", { repo: "o/other", number: 12, branch: "proj-2-twin", author: "human", is_draft: 0, is_fork: 0, created_at: at(100), head: OLD }, at(9)];
  const f = facts([seen(12, "proj-2-review", NEW, 9), twin, step("PROJ-2", 12, OLD, "go-signed", 8)], "o/n#12");
  const rows = first(page(f)).find((e) => e.dataset.way === "o/n#12").map((e) => e.textContent);
  expect(rows.join("")).not.toContain("Go signed");
  expect(lines(recordPage(f, "o/n#12")).join("|")).not.toContain("Go signed");
});

test("a recorded merge without a recorded commit keeps the pull request in the list", () => {
  const el = page(facts([step("PROJ-3", 13, OLD, "merged", 1)]));
  expect(row(el, 13)).toContain("Next: Check which commit is the present one");
  expect(sentence(el)).not.toContain("recorded as merged");
});

const other = (hours: number): Event => ["pr.seen", "o/other#12", { repo: "o/other", number: 12, branch: "proj-9-twin", author: "human", is_draft: 0, is_fork: 0, created_at: at(100), head: NEW }, at(hours)];

test("a go for the same commit under another repository's ticket is not taken", () => {
  const f = facts([seen(12, "proj-2-review", NEW, 9), other(9), step("PROJ-9", 12, NEW, "go-signed", 8)], "o/n#12");
  expect(row(page(f), 12)).not.toContain("Go signed");
  expect(lines(recordPage(f, "o/n#12")).join("|")).not.toContain("Go signed");
});

test("a closed pull request of another repository with the same number lends no step", () => {
  const f = facts([seen(12, "proj-2-review", NEW, 9), other(9), ["pr.gone", "o/other#12", { repo: "o/other", number: 12 }, at(7)], step("PROJ-2", 12, OLD, "go-signed", 8)], "o/n#12");
  expect(row(page(f), 12)).not.toContain("Go signed");
  expect(lines(recordPage(f, "o/n#12")).join("|")).not.toContain("Go signed");
});

test("a ticket that Jira has not read yet still shows its record", () => {
  const jira = { issues: new Map(), versions: [] } as unknown as Facts["jira"];
  const f = { ...facts([step("PROJ-99", 12, HEAD, "judge", 2)], "PROJ-99"), jira };
  expect(ticketMore(f, "PROJ-99")?.record?.lines).toHaveLength(1);
  expect(ticketMore({ ...facts([], "PROJ-98"), jira }, "PROJ-98")).toBeNull();
});

test("the record lists a ticket's events and those of its pull request, the newest first, in words", () => {
  const f = facts([...wayEvents(NOW), ["ticket.held", "PROJ-7", { ticket: "PROJ-7", kind: "operator", reason: "waits for a date", owner: "chief", set_at: at(1), review_by: at(-24), review_synthetic: 0 }, at(1)]], "PROJ-7");
  expect(lines(recordPage(f, "PROJ-7"))).toEqual([
    "No agent has it / seed", "Put on hold: waits for a date / seed", "PR #22 got new commits / seed", "PR #22: Go signed / by: not recorded","PR #22 was first seen open / seed",
  ]);
});

test("a pull request without a ticket has a record of its own, and an unknown one is not found", () => {
  expect(lines(recordPage(facts([step("PROJ-9", 12, HEAD, "judge", 2)], "o/n#12"), "o/n#12"))).toEqual(["PR #12 was first seen open / seed", "PR #12: Reviewed by the independent reviewer (judge) / by: not recorded"]);
  expect(ticketMore(facts([], "o/n#99"), "o/n#99")).toBeNull();
});

test("a step recorded for a pull request the database does not list yet is shown", () => {
  const github: Facts["github"] = new Map([[99, { ci: "none", conflict: false, branch: "proj-2-new", title: "New work", bot: false, draft: false }]]);
  expect(row(page(facts([step("PROJ-2", 99, OLD, "go-signed", 2)], undefined, { github })), 99)).toContain("Go signed");
});

test("a record over the limit says that it is cut, and one at the limit does not", () => {
  const many = (n: number) => recordPage(facts(Array.from({ length: n }, (_, i): Event => ["ticket.record", "PROJ-7", { key: "PROJ-7", state: i % 2 ? "live" : "idle", record_present: 1 }, at(200 - i)]), "PROJ-7"), "PROJ-7");
  const over = many(50), full = many(49);
  expect(lines(over)).toHaveLength(50);
  expect(over.textContent).toContain("Only the newest 50 events are listed. Older ones are left out.");
  expect(lines(full)).toHaveLength(50);
  expect(full.textContent).not.toContain("Older ones");
});

test("every merge step that the state database accepts counts, and one without words shows its plain name and is no merge", () => {
  for (const name of GO_STEPS) {
    const el = page(facts([step("PROJ-2", 12, HEAD, name, 2)]));
    if (wordsOf(name).next) expect(row(el, 12)).toContain(wordsOf(name).said);
    else expect(sentence(el)).toContain("1 pull request is recorded as merged");
  }
  expect(GO_STEPS.filter((name: string) => !wordsOf(name).next)).toEqual(["manual-merge", "merged"]);
  expect(wordsOf("made-up-step")).toMatchObject({ said: "Made up step", next: ["the chief", "Check what comes next"] });
});

test("the last result of the checks counts, and a problem they found takes back the steps before it", () => {
  const said = (...names: string[]) => row(page(facts(names.map((name, i) => step("PROJ-2", 12, HEAD, name, 9 - i)))), 12);
  expect(said("reviewed", "checks-refused", "checks-passed")).toMatch(/Checks passedWaiting since .*Next: Report ready$/);
  expect(said("checks-passed", "checks-refused")).toMatch(/Checks found a problemWaiting since .*Next: Fix it and run the checks again$/);
  expect(said("checks-passed", "recorded")).toMatch(/Recording of the change publishedWaiting since .*Next: Finish the checks and report ready$/);
  expect(said("ready", "checks-passed", "recorded")).toContain("Agent ready to merge");
  expect(said("ready", "go-signed", "checks-refused")).toContain("Checks found a problem");
  expect(said("ready", "go-signed", "checks-refused", "checks-passed")).toMatch(/Checks passedWaiting since .*Next: Report ready$/);
  expect(said("checks-refused", "ready")).toContain("Agent ready to merge");
});

test("a step from before the pull request counts for it at the same commit, and the ticket's record gives it no pull request number", () => {
  const events = [step("PROJ-2", 0, HEAD, "reviewed", 3), step("PROJ-3", 0, OLD, "reviewed", 3), step("PROJ-7", 0, OLD, "checks-refused", 2)];
  const el = page(facts(events));
  expect(row(el, 12)).toMatch(/PR #12Changes reviewedWaiting since .*Next: Run the checks$/);
  expect(row(el, 13)).toContain("No step recorded yet");
  expect(lines(recordPage(facts(events, "PROJ-7"), "PROJ-7"))).toContain("Before the pull request: Checks found a problem / by: not recorded");
});
