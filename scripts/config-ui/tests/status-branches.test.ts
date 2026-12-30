// Promise: with branch rows in the state database, Breakdown lists every unmerged branch, those without an owner first and the longest wait first; without rows it keeps the pull request list.
// The rows are written by the real tree-rows fill on a made-up repository, then read, modelled and drawn by the page's own code.
import { test, expect, beforeEach, afterEach } from "bun:test";
import { mkdtempSync, realpathSync, rmSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { mkdirSync } from "node:fs";
import { breakdown } from "../public/status-breakdown.js";
import { branchesOf, readBranches } from "../status-branches";
import { readDbFacts } from "../status-db";
import { buildStatus, type Facts } from "../status-model";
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
  const base = join(homedir(), "himmel_tmp");
  mkdirSync(base, { recursive: true });
  const dir = mkdtempSync(join(realpathSync(base), "status-branches-"));
  dirs.push(dir);
  return dir;
};
const IDS: SrcId[] = ["jira", "db", "git", "t3", "workers", "promises", "owed", "github"];
function page(env: Record<string, string>, ui: object = {}, go: (p: object) => void = () => {}) {
  const sources = Object.fromEntries(IDS.map((id) => [id, { state: "ok", stale: false }])) as Record<SrcId, Src>;
  const f: Facts = { jira: null, db: readDbFacts(env), branches: readBranches(env), git: null, t3: null, workers: null, promises: null, owed: null, github: null, sources, slug: "o/n" };
  const { model, closed } = buildStatus(f, null, NOW.getTime());
  return (breakdown({ ...model, closed: closed.tickets }, ui, go) as unknown as El).cls("w21-way")[0];
}
const groups = (el: El) => el.cls("w21-waygrp").map((g) => [g.attrs["aria-label"], ...g.cls("w21-wayrow").map((r) => r.dataset.branch)]);
const row = (el: El, name: string) => el.find((e) => e.dataset.branch === name)[0].textContent;

test("every unmerged branch is listed, those without an owner on top and the oldest first, and the pull request list is gone", () => {
  const { env } = seedBranches(scratch(), { now: NOW });
  const el = page(env, { wayAll: { free: true } });
  expect(el.find((e) => e.tag === "h2")[0].textContent).toBe("10 branches wait, 7 with no owner. The longest wait is 12 days.");
  expect(groups(el)).toEqual([
    ["No owner: 7", "docs/old-note", "feat/proj-3-repeat", "fix/proj-4-escape", "feat/proj-5-import", "fix/proj-6-mail", "feat/proj-9-week", "feat/proj-11-speed"],
    ["With an owner: 3", "feat/proj-1-month", "fix/proj-7-print", "proj-2-review"],
  ]);
  expect(row(el, "proj-2-review")).toMatch(/PR #12With thread-reviewWaiting since .*, 1 dayNext: not known$/);
  expect(row(el, "feat/proj-1-month")).toContain("With thread-monthWaiting since");
  expect(row(el, "fix/proj-7-print")).toContain("With the independent reviewer (judge)");
  expect(el.textContent).not.toContain("already-on-main");
  expect(el.textContent).not.toContain("hang");
});

test("a long group shows its first five and a button for the rest", () => {
  const { env } = seedBranches(scratch(), { now: NOW });
  const asked: object[] = [], el = page(env, {}, (p) => asked.push(p));
  expect(groups(el)[0]).toHaveLength(6);
  const [more] = el.cls("w21-more");
  expect(more.textContent).toBe("Show all 7");
  more.onclick!();
  expect(asked).toEqual([{ wayAll: { free: true } }]);
});

test("a database without branch rows keeps the pull request list", () => {
  const { env } = seedBranches(scratch(), { fill: false, now: NOW });
  expect(readBranches(env)).toBeNull();
  expect(page(env).attrs["aria-label"]).toBe("Which pull requests hang");
});

test("a running owner thread is named by its title", () => {
  const rows = [{ wait: "not known", who: "t-1", since: NOW.toISOString(), name: "a", ticket: "", head: "a".repeat(40), host: "h", pr: "" }];
  expect(branchesOf(rows, [{ threadId: "t-1", title: "PROJ-1 Build it" }], () => null, String, null)![0].who).toBe("PROJ-1 Build it");
});
