// Promise: with branch rows in the state database, Breakdown lists every branch that waits, those without an owner first and the longest wait first; the pull request list stays above it.
// The rows are written by the real tree-rows fill on a made-up repository, then read, modelled and drawn by the page's own code.
import { test, expect, beforeEach, afterEach } from "bun:test";
import { Database } from "bun:sqlite";
import { mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { breakdown } from "../public/status-breakdown.js";
import { readBranches, readDbFacts } from "../status-db";
import { buildStatus, type Facts } from "../status-model";
import { noPaths } from "../status-reader";
import type { Src, SrcId } from "../status-types";
// @ts-ignore the fixture is plain ESM
import { seedBranches } from "../../state/tests/branch-fixture.mjs";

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

const NOW = new Date();
const scratch = () => {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), "status-branches-"));
  dirs.push(dir);
  return dir;
};
const IDS: SrcId[] = ["jira", "db", "git", "t3", "workers", "promises", "owed", "github"];
function page(env: Record<string, string>, ui: object = {}, go: (p: object) => void = () => {}) {
  const sources = Object.fromEntries(IDS.map((id) => [id, { state: "ok", stale: false }])) as Record<SrcId, Src>;
  const f: Facts = { jira: null, db: readDbFacts(env), branches: readBranches(env), git: null, t3: null, workers: null, promises: null, owed: null, github: null, sources, slug: "o/n" };
  const { model, closed } = buildStatus(f, null, NOW.getTime());
  return (breakdown({ ...model, closed: closed.tickets }, ui, go) as unknown as El).cls("w21-way");
}
const branches = (env: Record<string, string>, ui?: object, go?: (p: object) => void) => page(env, ui, go).find((s) => s.attrs["aria-label"] === "Which branches wait")!;
const groups = (el: El) => el.cls("w21-waygrp").map((g) => [g.attrs["aria-label"], ...g.cls("w21-wayrow").map((r) => r.dataset.branch)]);
const row = (el: El, name: string) => el.find((e) => e.dataset.branch === name)[0].textContent;

test("every waiting branch is listed, those without an owner on top and the oldest first, below the pull request list", () => {
  const { env } = seedBranches(scratch(), { now: NOW });
  const el = branches(env, { wayAll: { free: true } });
  expect(page(env).map((s) => s.attrs["aria-label"])).toEqual(["Which pull requests hang", "Which branches wait"]);
  expect(el.find((e) => e.tag === "h2")[0].textContent).toBe("10 branches wait, 8 with no owner. The longest wait is 12 days.");
  expect(groups(el)).toEqual([
    ["No owner: 8", "docs/old-note", "feat/proj-3-repeat", "fix/proj-4-escape", "fix/proj-7-print", "feat/proj-5-import", "fix/proj-6-mail", "feat/proj-9-week", "feat/proj-11-speed"],
    ["With an owner: 2", "proj-2-review", "feat/proj-1-month"],
  ]);
  expect(row(el, "proj-2-review")).toMatch(/PR #12With thread-reviewWaiting since .*, 5 hoursNext: Sign the go, by the chief$/);
  expect(row(el, "feat/proj-1-month")).toMatch(/With thread-monthWaiting since .*, 3 hoursNext: Run the checks$/);
  expect(row(el, "fix/proj-7-print")).toMatch(/No ownerWaiting since .*, 6 daysNext: Review it, by the independent reviewer \(judge\)$/);
  expect(el.textContent).not.toContain("already-on-main");
  expect(el.textContent).not.toContain("hang");
});

test("a long group shows its first five and a button for the rest", () => {
  const { env } = seedBranches(scratch(), { now: NOW });
  const asked: object[] = [], el = branches(env, {}, (p) => asked.push(p));
  expect(groups(el)[0]).toHaveLength(6);
  const [more] = el.cls("w21-more");
  expect(more.textContent).toBe("Show all 8");
  more.onclick!();
  expect(asked).toEqual([{ wayAll: { free: true } }]);
});

test("a database without branch rows shows the pull request list alone", () => {
  const { env } = seedBranches(scratch(), { fill: false, now: NOW });
  expect(readBranches(env)).toBeNull();
  expect(page(env).map((s) => s.attrs["aria-label"])).toEqual(["Which pull requests hang"]);
});

const given = (who: string, name: string) => [{ wait: "not known", who, holder: who, since: NOW.toISOString(), name, ticket: "", head: "a".repeat(40), host: "h", pr: "" }];
function modelled(over: Partial<Facts>) {
  const sources = Object.fromEntries(IDS.map((id) => [id, { state: "ok", stale: false }])) as Record<SrcId, Src>;
  const f: Facts = { jira: null, db: null, git: null, t3: null, workers: null, promises: null, owed: null, github: null, sources, slug: "o/n", ...over };
  return buildStatus(f, null, NOW.getTime()).model.branches as { name: string; who: string }[];
}

test("an owner thread is named by its title, also when it has ended and names no ticket", () => {
  const t3 = [{ threadId: "t-1", title: "Sort the old notes", state: "completed", createdAt: NOW.toISOString(), prs: [] }] as unknown as Facts["t3"];
  expect(modelled({ branches: given("t-1", "a"), t3 })[0].who).toBe("Sort the old notes");
  t3![0].title = "";
  expect(modelled({ branches: given("t-1", "a"), t3 })[0].who).toBe("t-1");
});

test("a branch name that looks like a file path stays readable", () => {
  expect(modelled({ branches: given("", "docs/release.md"), plain: noPaths, redact: (s) => s })[0].name).toBe("docs/release.md");
});

test("rows that are there and cannot be read are said", () => {
  const { env, dbPath } = seedBranches(scratch(), { now: NOW });
  const db = new Database(dbPath);
  db.run("UPDATE rows SET body = 'null' WHERE type = 'branch'");
  db.close();
  expect(readBranches(env)).toBe("unread");
  expect(branches(env).textContent).toContain("could not be read");
});

test("a database that cannot be opened is said, and a machine without one shows no list", () => {
  const { env, dbPath } = seedBranches(scratch(), { now: NOW });
  rmSync(`${dbPath}-wal`, { force: true });
  writeFileSync(dbPath, "not a database");
  expect(readBranches(env)).toBe("unread");
  rmSync(dbPath);
  expect(readBranches(env)).toBeNull();
});

test("the list leaves when a step is picked, on hold too", () => {
  const { env } = seedBranches(scratch(), { now: NOW });
  for (const step of ["wf/queue", "wf/hold"]) expect(page(env, { step: [step] }).map((s) => s.attrs["aria-label"])).not.toContain("Which branches wait");
});
