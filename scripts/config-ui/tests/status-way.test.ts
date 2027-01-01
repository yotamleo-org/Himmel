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
import { PULL_STEPS, wordsOf } from "../status-way";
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

const pullOpen = (id: string, data: Record<string, unknown>, hours = 1): Event => ["row.open", id, { id, type: "pull", data }, at(hours)];

test("three pull requests at three steps: the sentence names the count, the longest wait and who acts, and the groups are in that order", () => {
  const github: Facts["github"] = new Map([
    [21, { ci: "green", conflict: false, branch: "proj-1-month", title: "Month", bot: false, draft: false, head: OLD, updatedAt: at(72) }],
    [22, { ci: "green", conflict: false, branch: "proj-7-print", title: "Print", bot: false, draft: false, head: NEW, updatedAt: at(26) }],
    [12, { ci: "green", conflict: false, branch: "proj-2-review", title: "Count", bot: false, draft: false, head: HEAD, updatedAt: at(5) }],
    [13, { ci: "none", conflict: false, branch: "proj-3-draft", title: "Repeat", bot: false, draft: false, head: OLD }],
    [14, { ci: "none", conflict: false, branch: "stray", title: "Stray", bot: false, draft: false, head: OLD }],
  ]);
  const events: Event[] = [
    pullOpen("p21", { repo: "o/n", number: 21, ticket: "PROJ-1", head: OLD, step: "Queued to merge", since: at(72), waits_for: "merge program", hold_reason: "", checks: "passed", conflict: "no", queued: "yes", merged_at: "" }),
    pullOpen("p22", { repo: "o/n", number: 22, ticket: "PROJ-7", head: NEW, step: "On hold", since: at(26), waits_for: "chief", hold_reason: "", checks: "passed", conflict: "no", queued: "no", merged_at: "" }),
    pullOpen("p12", { repo: "o/n", number: 12, ticket: "PROJ-2", head: HEAD, step: "On hold", since: at(5), waits_for: "chief", hold_reason: "", checks: "passed", conflict: "no", queued: "no", merged_at: "" }),
  ];
  const el = page(facts(events, undefined, { github }));
  expect(sentence(el)).toStartWith("3 pull requests hang. PR #21 has waited longest: 3 days, for the merge program.");
  expect(groups(el).slice(0, 2)).toEqual([["The merge program has to act: 1", "o/n#21"], ["The chief has to act: 2", "o/n#22", "o/n#12"]]);
  expect(row(el, 21)).toMatch(/^PROJ-1PR #21Queued to mergeWaiting since \d+ \w+( \d+)?, 3 daysNext: Wait for its turn to merge$/);
  expect(row(el, 12)).toMatch(/On holdWaiting since .*, 5 hoursNext: Lift the hold or decide next step$/);
  expect(first(el).textContent).not.toMatch(/[0-9a-f]{12}|\/|not urgent/i);
});

test("a pull request without a step is counted apart, and without any step the page does not say that nothing hangs", () => {
  const github: Facts["github"] = new Map([
    [12, { ci: "red", conflict: false, branch: "proj-2-review", title: "Count", bot: false, draft: false, head: HEAD, ciSince: at(2), updatedAt: at(2) }],
    [13, { ci: "none", conflict: false, branch: "proj-3-draft", title: "Repeat", bot: false, draft: false }],
    [14, { ci: "none", conflict: false, branch: "stray", title: "Stray", bot: false, draft: false }],
  ]);
  const some = page(facts([], undefined, { github }));
  expect(sentence(some)).toEndWith(" 2 more have no step recorded yet, so this page cannot say whether they hang.");
  expect(groups(some).at(-1)).toEqual(["No step recorded yet: 2", "o/n#13", "o/n#14"]);
  const none = page(facts([]));
  expect(sentence(none)).toBe("No step is recorded yet for 3 open pull requests, so this page cannot say whether they hang.");
  expect(row(none, 14)).toBe("No ticketPR #14No step recorded yet");
});

test("a pull request seen on GitHub before the next database feed has no recorded step", () => {
  const github: Facts["github"] = new Map([[99, { ci: "none", conflict: false, branch: "new", title: "New work", bot: false, draft: false }]]);
  expect(groups(page(facts([], undefined, { github })))).toEqual([["No step recorded yet: 1", "o/n#99"]]);
});

test("a database that is switched off or unreadable is named, one that was never there is not, and the rest of the page stays", () => {
  const none = page(facts([], undefined, { db: null }, { state: "absent", reason: "there is no state database on this machine yet" }));
  expect(none.textContent).not.toContain("which pull requests hang");
  expect(none.cls("w21-fbox")).toHaveLength(1);
  const github: Facts["github"] = new Map([[99, { ci: "none", conflict: false, branch: "new", title: "New work", bot: false, draft: false }]]);
  const hub = page(facts([], undefined, { db: null, github }, { state: "absent", reason: "there is no state database on this machine yet" }));
  expect(groups(hub)).toEqual([["No step recorded yet: 1", "o/n#99"]]);
  expect(hub.textContent).not.toContain("state database");
  const off = page(facts([], undefined, {}, { state: "disabled", reason: "the state database is switched off, so this is the last recorded data" }));
  expect(first(off).textContent).toContain("The state database is switched off");
  const bad = page(facts([], undefined, {}, { state: "error", reason: "file is not a database" }));
  expect(first(bad).textContent).toContain("The state database could not be read: file is not a database. This is the last good read.");
});

test("a group of more than five shows the rest on request", () => {
  const went: any[] = [], f = facts(Array.from({ length: 7 }, (_, i) => seen(30 + i, `stray-${i}`, OLD, 1))), el = page(f, {}, (p) => went.push(p));
  expect(groups(el)[0]).toHaveLength(6);
  const [more] = first(el).cls("w21-more");
  expect(more.textContent).toBe("Show all 10");
  more.onclick!();
  expect(groups(page(f, went[0]))[0]).toHaveLength(11);
});

test("where another repository has the same number, a step of the shared ticket is not taken", () => {
  const twin: Event = ["pr.seen", "o/other#12", { repo: "o/other", number: 12, branch: "proj-2-twin", author: "human", is_draft: 0, is_fork: 0, created_at: at(100), head: OLD }, at(9)];
  const f = facts([seen(12, "proj-2-review", NEW, 9), twin, step("PROJ-2", 12, OLD, "go-signed", 8)], "o/n#12");
  const rows = first(page(f)).find((e) => e.dataset.way === "o/n#12").map((e) => e.textContent);
  expect(rows.join("")).not.toContain("Go signed");
  expect(lines(recordPage(f, "o/n#12")).join("|")).not.toContain("Go signed");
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

test("a record over the limit says that it is cut, and one at the limit does not", () => {
  const many = (n: number) => recordPage(facts(Array.from({ length: n }, (_, i): Event => ["ticket.record", "PROJ-7", { key: "PROJ-7", state: i % 2 ? "live" : "idle", record_present: 1 }, at(200 - i)]), "PROJ-7"), "PROJ-7");
  const over = many(50), full = many(49);
  expect(lines(over)).toHaveLength(50);
  expect(over.textContent).toContain("Only the newest 50 events are listed. Older ones are left out.");
  expect(lines(full)).toHaveLength(50);
  expect(full.textContent).not.toContain("Older ones");
});

test("every pull step renders through the way view and legacy merge steps keep words for the record", () => {
  for (const name of PULL_STEPS) {
    const github: Facts["github"] = new Map([[12, { ci: "none", conflict: false, branch: "proj-2-review", title: "Count", bot: false, draft: name === "Draft", head: HEAD, updatedAt: at(1) }]]);
    const el = page(facts([pullOpen("p12", { repo: "o/n", number: 12, ticket: "PROJ-2", head: HEAD, step: name, since: at(1), waits_for: "", hold_reason: "", checks: "none", conflict: "no", queued: name === "Queued to merge" ? "yes" : "no", merged_at: name === "Merged" ? at(1) : "" })], undefined, { github }));
    if (name === "Merged") expect(sentence(el)).toContain("1 pull request is recorded as merged");
    else expect(row(el, 12)).toContain(name);
  }
  for (const name of GO_STEPS) expect(typeof wordsOf(name).said).toBe("string");
  expect(GO_STEPS.filter((name: string) => !wordsOf(name).next)).toEqual(["manual-merge", "merged"]);
  expect(wordsOf("made-up-step")).toMatchObject({ said: "Made up step", next: ["the chief", "Check what comes next"] });
});

test("an active queue hold overrides Checks passed without a pull row, unless a same-head worker record reports failing CI", () => {
  const github: Facts["github"] = new Map([
    [12, { ci: "green", conflict: false, branch: "proj-2-review", title: "Count", bot: false, draft: false, head: HEAD, updatedAt: at(1) }],
  ]);
  const events: Event[] = [
    ["queue.doc", "hold.md", { doc: "hold.md", repo: "o/n", state: "active" }, at(6)],
    ["queue.held", "hold.md", { doc: "hold.md", name: "12" }, at(5)],
  ];
  const heldModel = buildStatus(facts(events, undefined, { github }), null, NOW.getTime()).model;
  expect(heldModel.tickets.find((t) => t.key === "PROJ-2")!.prs[0]).toMatchObject({ step: "checks/parked", pullStep: "On hold", since: at(5) });
  expect(heldModel.way!.groups.flatMap((g) => g.rows).find((r) => r.number === 12)).toMatchObject({ said: "On hold", since: at(5) });
  const el = page(facts(events, undefined, { github }));
  expect(row(el, 12)).toContain("On hold");
  expect(row(el, 12)).toContain("5 hours");
  expect(row(el, 12)).not.toContain("Checks passed");
  expect(groups(el).map(([label]) => label)).toContain("The chief has to act: 1");
  const ghError = Object.fromEntries(IDS.map((id) => [id, { state: id === "github" ? "error" : "ok", stale: false, ...(id === "github" ? { reason: "offline" } : {}) }])) as Record<SrcId, Src>;
  const failing = page(facts(events, undefined, { github: null, sources: ghError, workers: { "PROJ-2": [{ pr: 12, head: HEAD, ci: "red" }] } }));
  expect(row(failing, 12)).toContain("A check failed");
  expect(row(failing, 12)).not.toContain("On hold");
  expect(groups(failing).map(([label]) => label)).toContain("The assigned agent has to act: 1");
  expect(groups(failing).map(([label]) => label)).not.toContain("The chief has to act: 1");
  const draftGreen = page(facts([["pr.seen", "o/n#13", { repo: "o/n", number: 13, branch: "proj-3-draft", author: "human", is_draft: 1, is_fork: 0, created_at: at(100), head: HEAD }, at(2)]], undefined, { github: null, sources: ghError, workers: { "PROJ-3": [{ pr: 13, head: HEAD, ci: "green" }] } }));
  expect(row(draftGreen, 13)).toContain("Draft");
  expect(row(draftGreen, 13)).not.toContain("Checks passed");
  expect(groups(draftGreen).map(([label]) => label)).toContain("The assigned agent has to act: 1");
  const liveDrafts: Facts["github"] = new Map([
    [12, { ci: "green", conflict: false, branch: "proj-2-review", title: "Count", bot: false, draft: true, head: HEAD, updatedAt: at(1) }],
    [13, { ci: "red", conflict: false, branch: "proj-3-draft", title: "Repeat", bot: false, draft: true, head: HEAD, updatedAt: at(1) }],
  ]);
  const liveDraftEl = page(facts(events, undefined, { github: liveDrafts }));
  expect(row(liveDraftEl, 12)).toContain("On hold");
  expect(row(liveDraftEl, 12)).not.toContain("Draft");
  expect(row(liveDraftEl, 13)).toContain("A check failed");
  expect(row(liveDraftEl, 13)).not.toContain("Draft");
});

test("a pre-PR event still renders in the ticket's record without a pull request number", () => {
  const events = [step("PROJ-7", 0, OLD, "checks-refused", 2)];
  expect(lines(recordPage(facts(events, "PROJ-7"), "PROJ-7"))).toContain("Before the pull request: Checks found a problem / by: not recorded");
});

test("GitHub facts give the step without any pr.go_step event, using the exact step words", () => {
  const github: Facts["github"] = new Map([
    [12, { ci: "running", conflict: false, branch: "proj-2-review", title: "Count", bot: false, draft: false, head: HEAD, ciSince: at(2), updatedAt: at(2) }],
    [13, { ci: "none", conflict: false, branch: "proj-3-draft", title: "Repeat", bot: false, draft: true, head: OLD, updatedAt: at(4) }],
    [14, { ci: "red", conflict: false, branch: "proj-4-fix", title: "Fix", bot: false, draft: false, head: NEW, ciSince: at(3), updatedAt: at(3) }],
    [15, { ci: "green", conflict: true, branch: "proj-5-clash", title: "Clash", bot: false, draft: false, head: HEAD, updatedAt: at(5) }],
    [16, { ci: "green", conflict: false, branch: "proj-6-pass", title: "Pass", bot: false, draft: false, head: HEAD, ciSince: at(1), updatedAt: at(1) }],
    [17, { ci: "green", conflict: false, branch: "proj-7-done", title: "Done", bot: false, draft: false, head: HEAD, merged: true, updatedAt: at(1) }],
  ]);
  const el = page(facts([], undefined, { github }));
  expect(row(el, 12)).toContain("Checks running");
  expect(row(el, 13)).toContain("Draft");
  expect(row(el, 14)).toContain("A check failed");
  expect(row(el, 15)).toContain("Clashes with main");
  expect(row(el, 16)).toContain("Checks passed");
  expect(sentence(el)).toContain("1 pull request is recorded as merged and still listed as open.");
  expect(groups(el).some(([label]) => label.startsWith("No step recorded yet"))).toBe(false);
});

test("pull rows supply Queued to merge, On hold and Waiting for you only for the present head, and fall back to GitHub when stale", () => {
  const github: Facts["github"] = new Map([
    [12, { ci: "green", conflict: false, branch: "proj-2-review", title: "Count", bot: false, draft: false, head: HEAD, updatedAt: at(1) }],
    [13, { ci: "green", conflict: false, branch: "proj-3-draft", title: "Repeat", bot: false, draft: false, head: HEAD, updatedAt: at(2) }],
    [14, { ci: "green", conflict: false, branch: "proj-4-text", title: "Text", bot: false, draft: false, head: HEAD, updatedAt: at(3) }],
    [15, { ci: "red", conflict: false, branch: "proj-5-stale", title: "Stale", bot: false, draft: false, head: NEW, ciSince: at(1), updatedAt: at(1) }],
  ]);
  const events: Event[] = [
    pullOpen("p12", { repo: "o/n", number: 12, ticket: "PROJ-2", head: HEAD, step: "Queued to merge", since: at(1), waits_for: "merge program", hold_reason: "", checks: "passed", conflict: "no", queued: "yes", merged_at: "" }),
    pullOpen("p13", { repo: "o/n", number: 13, ticket: "PROJ-3", head: HEAD, step: "On hold", since: at(2), waits_for: "chief", hold_reason: "Waiting for release window", checks: "passed", conflict: "no", queued: "no", merged_at: "" }),
    pullOpen("p14", { repo: "o/n", number: 14, ticket: "PROJ-4", head: HEAD, step: "Waiting for you", since: at(3), waits_for: "you", hold_reason: "Needs operator approval", checks: "passed", conflict: "no", queued: "no", merged_at: "" }),
    pullOpen("p15", { repo: "o/n", number: 15, ticket: "PROJ-5", head: OLD, step: "Queued to merge", since: at(4), waits_for: "merge program", hold_reason: "", checks: "passed", conflict: "no", queued: "yes", merged_at: "" }),
  ];
  const el = page(facts(events, undefined, { github }));
  expect(row(el, 12)).toContain("Queued to merge");
  expect(row(el, 13)).toContain("On hold");
  expect(row(el, 13)).toContain("Waiting for release window");
  expect(row(el, 14)).toContain("Waiting for you");
  expect(row(el, 14)).toContain("Needs operator approval");
  expect(row(el, 15)).toContain("A check failed");
  expect(row(el, 15)).not.toContain("Queued to merge");
  expect(groups(el).map(([label]) => label)).toContain("You have to act: 1");
  expect(groups(el).map(([label]) => label)).toContain("The merge program has to act: 1");
});

test("GitHub step without a timestamp renders without NaN", () => {
  const github: Facts["github"] = new Map([
    [12, { ci: "red", conflict: false, branch: "proj-2-review", title: "Count", bot: false, draft: false, head: HEAD }],
  ]);
  const el = page(facts([], undefined, { github }));
  expect(first(el).textContent).not.toContain("NaN");
  expect(row(el, 12)).toContain("A check failed");
  expect(row(el, 12)).toContain("Next: Fix the failing checks and push");
});

test("old pr.go_step events do not override GitHub Checks passed, a lagging db head does not block a fresh pull row, and hold_reason is redacted and path-filtered", () => {
  const github: Facts["github"] = new Map([
    [12, { ci: "green", conflict: false, branch: "proj-2-review", title: "Count", bot: false, draft: false, head: NEW, ciSince: at(1), updatedAt: at(1) }],
    [13, { ci: "green", conflict: false, branch: "proj-3-draft", title: "Repeat", bot: false, draft: false, head: NEW, updatedAt: at(1) }],
  ]);
  const events: Event[] = [
    seen(12, "proj-2-review", OLD, 5),
    step("PROJ-2", 12, OLD, "go-signed", 4),
    seen(13, "proj-3-draft", OLD, 5),
    pullOpen("p13", { repo: "o/n", number: 13, ticket: "PROJ-3", head: NEW, step: "On hold", since: at(1), waits_for: "chief", hold_reason: "Check /srv/notes/plan.md with s3cr3t-token", checks: "passed", conflict: "no", queued: "no", merged_at: "" }),
  ];
  const f = facts(events, undefined, { github, plain: (s) => s.replaceAll("s3cr3t-token", "***").replace(/\/srv\/\S+/g, "(file)") });
  const el = page(f);
  expect(row(el, 12)).toContain("Checks passed");
  expect(row(el, 12)).not.toContain("older commit");
  expect(row(el, 13)).toContain("On hold");
  expect(row(el, 13)).toContain("Check (file) with ***");
  expect(row(el, 13)).not.toContain("/srv/notes");
  expect(row(el, 13)).not.toContain("s3cr3t-token");
});

test("a fresh GitHub failure, conflict, pass or merge overrides a saved Checks running row on the same commit", () => {
  const github: Facts["github"] = new Map([
    [12, { ci: "red", conflict: false, branch: "proj-2-review", title: "Count", bot: false, draft: false, head: HEAD, ciSince: at(1), updatedAt: at(1) }],
    [13, { ci: "running", conflict: true, branch: "proj-3-draft", title: "Repeat", bot: false, draft: false, head: HEAD, updatedAt: at(1) }],
    [14, { ci: "green", conflict: false, branch: "proj-4-pass", title: "Pass", bot: false, draft: false, head: HEAD, ciSince: at(1), updatedAt: at(1) }],
    [15, { ci: "green", conflict: false, branch: "proj-5-done", title: "Done", bot: false, draft: false, head: HEAD, merged: true, updatedAt: at(1) }],
    [16, { ci: "red", conflict: false, branch: "proj-6-q", title: "Queued fail", bot: false, draft: false, head: HEAD, ciSince: at(1), updatedAt: at(1) }],
  ]);
  const events: Event[] = [
    pullOpen("p12", { repo: "o/n", number: 12, ticket: "PROJ-2", head: HEAD, step: "Checks running", since: at(3), waits_for: "", hold_reason: "", checks: "running", conflict: "no", queued: "no", merged_at: "" }),
    pullOpen("p13", { repo: "o/n", number: 13, ticket: "PROJ-3", head: HEAD, step: "Checks running", since: at(3), waits_for: "", hold_reason: "", checks: "running", conflict: "no", queued: "no", merged_at: "" }),
    pullOpen("p14", { repo: "o/n", number: 14, ticket: "PROJ-4", head: HEAD, step: "Checks running", since: at(3), waits_for: "", hold_reason: "", checks: "running", conflict: "no", queued: "no", merged_at: "" }),
    pullOpen("p15", { repo: "o/n", number: 15, ticket: "PROJ-5", head: HEAD, step: "Checks running", since: at(3), waits_for: "", hold_reason: "", checks: "running", conflict: "no", queued: "no", merged_at: "" }),
    pullOpen("p16", { repo: "o/n", number: 16, ticket: "PROJ-6", head: HEAD, step: "Queued to merge", since: at(3), waits_for: "merge program", hold_reason: "", checks: "passed", conflict: "no", queued: "yes", merged_at: "" }),
  ];
  const el = page(facts(events, undefined, { github }));
  expect(row(el, 12)).toContain("A check failed");
  expect(row(el, 12)).not.toContain("Checks running");
  expect(row(el, 13)).toContain("Clashes with main");
  expect(row(el, 14)).toContain("Checks passed");
  expect(row(el, 14)).not.toContain("Checks running");
  expect(sentence(el)).toContain("1 pull request is recorded as merged and still listed as open.");
  expect(row(el, 16)).toContain("A check failed");
  expect(row(el, 16)).toContain("Also queued to merge");
});

test("stale cached GitHub errors, offline worker CI, ready-for-review Draft clearing, and agreeing check timestamps follow precedence", () => {
  const ghError = Object.fromEntries(IDS.map((id) => [id, { state: id === "github" ? "error" : "ok", stale: false, ...(id === "github" ? { reason: "offline" } : {}) }])) as Record<SrcId, Src>;
  const cachedGh: Facts["github"] = new Map([
    [12, { ci: "red", conflict: true, branch: "proj-2-review", title: "Count", bot: false, draft: false, head: HEAD, updatedAt: at(2) }],
  ]);
  const clearedRow = page(facts([
    pullOpen("p12", { repo: "o/n", number: 12, ticket: "PROJ-2", head: HEAD, step: "Checks passed", since: at(1), waits_for: "merge program", hold_reason: "", checks: "passed", conflict: "no", queued: "no", merged_at: "" }),
  ], undefined, { github: cachedGh, sources: ghError }));
  expect(row(clearedRow, 12)).toContain("Checks passed");
  expect(row(clearedRow, 12)).not.toContain("Clashes with main");

  const offlineHeld = page(facts([
    pullOpen("p12", { repo: "o/n", number: 12, ticket: "PROJ-2", head: HEAD, step: "On hold", since: at(2), waits_for: "chief", hold_reason: "Paused", checks: "none", conflict: "no", queued: "no", merged_at: "" }),
  ], undefined, { github: null, sources: ghError, workers: { "PROJ-2": [{ pr: 12, head: HEAD, ci: "red" }] } }));
  expect(row(offlineHeld, 12)).toContain("On hold");
  expect(groups(offlineHeld).map(([label]) => label)).toContain("The chief has to act: 1");

  const readyGh: Facts["github"] = new Map([
    [12, { ci: "none", conflict: false, branch: "proj-2-review", title: "Count", bot: false, draft: false, head: HEAD, updatedAt: at(1) }],
    [13, { ci: "running", conflict: false, branch: "proj-3-draft", title: "Repeat", bot: false, draft: false, head: HEAD, updatedAt: at(1) }],
  ]);
  const readyAndWait = page(facts([
    pullOpen("p12", { repo: "o/n", number: 12, ticket: "PROJ-2", head: HEAD, step: "Draft", since: at(5), waits_for: "agent", hold_reason: "", checks: "none", conflict: "no", queued: "no", merged_at: "" }),
    pullOpen("p13", { repo: "o/n", number: 13, ticket: "PROJ-3", head: HEAD, step: "Checks running", since: at(6), waits_for: "", hold_reason: "", checks: "running", conflict: "no", queued: "no", merged_at: "" }),
  ], undefined, { github: readyGh }));
  expect(row(readyAndWait, 12)).toContain("No step recorded yet");
  expect(row(readyAndWait, 12)).not.toContain("Draft");
  expect(row(readyAndWait, 13)).toMatch(/Checks runningWaiting since .*, 6 hours/);
});

test("a later update to a pull row for an older head does not displace the current head row", () => {
  const github: Facts["github"] = new Map([
    [12, { ci: "green", conflict: false, branch: "proj-2-review", title: "Count", bot: false, draft: false, head: NEW, updatedAt: at(1) }],
  ]);
  const events: Event[] = [
    pullOpen("p12-new", { repo: "o/n", number: 12, ticket: "PROJ-2", head: NEW, step: "Queued to merge", since: at(2), waits_for: "merge program", hold_reason: "", checks: "passed", conflict: "no", queued: "yes", merged_at: "" }, 2),
    pullOpen("p12-old", { repo: "o/n", number: 12, ticket: "PROJ-2", head: OLD, step: "On hold", since: at(1), waits_for: "chief", hold_reason: "stale", checks: "passed", conflict: "no", queued: "no", merged_at: "" }, 1),
  ];
  const el = page(facts(events, undefined, { github }));
  expect(row(el, 12)).toContain("Queued to merge");
  expect(row(el, 12)).not.toContain("Checks passed");
});
