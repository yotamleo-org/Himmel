// Promise: Status works for a user with their own Jira project, with GitHub issues, with a local list and with no tracker at all, without one file of ours.
import { test, expect, afterEach, beforeEach } from "bun:test";
import { execFileSync } from "node:child_process";
import { chmodSync, mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { noStateDb } from "../../state/tests/status-fixture.mjs";
import { ghStatus } from "../roadmap";
import { startServer } from "../server";
import { startView } from "../public/status-start.js";
import { sourceLine } from "../public/status.js";
import { createStatusReader } from "../status-reader";
import { whyWords } from "../status-start";
import { githubTickets } from "../status-tracker";
import { issuesOf } from "../tracker-sources";
import type { Closed, Start, StatusModel } from "../status-types";

const TOKEN = "t".repeat(64);
const undo: (() => void)[] = [];
afterEach(() => { while (undo.length) undo.pop()!(); });
const put = (file: string, text: string) => { mkdirSync(dirname(file), { recursive: true }); writeFileSync(file, text); };

/** A user's machine: one project with a fix on main and one on a branch, and nothing of Himmel's own records. */
function machine() {
  const root = mkdtempSync(join(realpathSync(tmpdir()), "status-user-")), home = join(root, "home"), shop = join(home, "shop");
  undo.push(() => rmSync(root, { recursive: true, force: true }));
  mkdirSync(shop, { recursive: true });
  const clean = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith("GIT_")));
  const git = (...args: string[]) => execFileSync("git", ["-C", shop, "-c", "commit.gpgsign=false", "-c", "core.hooksPath=.none", ...args], { env: clean, encoding: "utf8" }).trim();
  git("init", "-q", "-b", "main");
  git("config", "user.name", "Robin Example");
  git("config", "user.email", "robin@example.invalid");
  git("commit", "-q", "--allow-empty", "-m", "fix: the discount is a share of the sum");
  const fixed = git("rev-parse", "HEAD");
  git("switch", "-qc", "feat/receipt");
  git("commit", "-q", "--allow-empty", "-m", "feat: print a receipt");
  return { root, home, shop, git, fixed };
}
function boot(m: ReturnType<typeof machine>, extra: Record<string, string> = {}) {
  const env = { PATH: process.env.PATH, HOME: m.home, CONFIG_UI_IDLE_MS: "60000", HIMMEL_STATUS_OPERATOR_VIEW: "on", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), HIMMEL_SECRETS_KEYRING: "off", HIMMEL_CONFIG_DIR: join(m.home, "conf"), HIMMELCTL_CACHE_DIR: join(m.home, "cache"),
    ...noStateDb(m.root), T3CODE_HOME: join(m.home, "no-t3"), GH_CMD: join(m.home, "no-gh"), ...extra };
  const s = startServer({ onIdle: () => {}, token: TOKEN, env, projectRoot: m.shop } as Parameters<typeof startServer>[0]);
  undo.push(() => s.stop());
  const get = async <T>(query = "") => { const r = await fetch(`http://127.0.0.1:${s.port}/api/status${query}`, { headers: { "x-himmel-token": TOKEN } }); expect(r.status).toBe(200); return await r.json() as T; };
  return { model: (query = "") => get<StatusModel>(query), closed: () => get<{ tickets: Closed[] }>("?part=closed"), start: () => get<Start>("?part=start") };
}
const steps = (m: StatusModel) => Object.fromEntries(m.tickets.map((t) => [t.key, t.step]));
const jiraFile = (n: number, x: { status: string; cat: string; res?: string; fv?: string[]; blocked?: string[] }) => ["---", `key: "SHOP-${n}"`, 'type: "Task"', `status: "${x.status}"`, `statusCategory: "${x.cat}"`, 'priority: "High"', "labels: []", `fixVersions: ${JSON.stringify(x.fv ?? [])}`,
  "parent: null", 'created: "2026-12-01T10:00:00.000Z"', 'updated: "2026-12-02T10:00:00.000Z"', `resolution: ${x.res ? JSON.stringify(x.res) : "null"}`, "links:", `  blocked_by: ${JSON.stringify(x.blocked ?? [])}`, "---", `# SHOP-${n}: Ticket ${n}`, ""].join("\n");

test("a Jira project with names of its own shows its open work, its steps, what waits for what and its numbers", async () => {
  const m = machine(), mirror = join(m.home, ".himmel/state/jira-mirror/SHOP");
  for (const step of ["begin", "go on", "end"]) m.git("commit", "-q", "--allow-empty", "-m", `SHOP-2: ${step}`);
  put(join(m.home, ".himmel/state/jira-mirror/ALPHA/ALPHA-1.md"), jiraFile(1, { status: "Selected", cat: "To Do" }).replaceAll("SHOP", "ALPHA"));
  put(join(mirror, "SHOP-1.md"), jiraFile(1, { status: "Selected", cat: "To Do", fv: ["Spring 2027"] }));
  put(join(mirror, "SHOP-2.md"), jiraFile(2, { status: "Doing", cat: "In Progress", fv: ["Spring 2027"] }));
  put(join(mirror, "SHOP-3.md"), jiraFile(3, { status: "Selected", cat: "To Do", fv: ["Spring 2027"], blocked: ["SHOP-2"] }));
  put(join(mirror, "SHOP-4.md"), jiraFile(4, { status: "Closed", cat: "Done", res: "Completed", fv: ["Spring 2027"] }));
  put(join(mirror, "SHOP-5.md"), jiraFile(5, { status: "Closed", cat: "Done", res: "Duplicate", fv: ["Spring 2027"] }));
  put(join(mirror, "SHOP-6.md"), jiraFile(6, { status: "Released", cat: "Done", res: "Done", fv: ["1.0"] }));
  put(join(mirror, ".cursor.json"), JSON.stringify({ lastSync: new Date().toISOString() }));
  put(`${mirror}.versions.tsv`, "1.0\ttrue\t2026-11-01\tfalse\nSpring 2027\tfalse\t\tfalse\n");
  const got = await boot(m).model();
  expect(got.version).toEqual({ name: "Spring 2027", released: false });
  expect(steps(got)).toEqual({ "SHOP-1": "todo/ready", "SHOP-2": "agent/building", "SHOP-3": "todo/waits" });
  expect(got.tickets.find((t) => t.key === "SHOP-3")!.blockedBy).toEqual(["SHOP-2"]);
  expect(got.counts).toMatchObject({ total: 4, done: 1, dropped: 1, open: 3 });
  expect(got.versions).toEqual([{ name: "1.0", released: true, total: 1, done: 1 }, { name: "Spring 2027", released: false, total: 4, done: 1 }, { name: "none", released: false, total: 0, done: 0 }]);
  expect(got.tracker).toBeUndefined();
  expect(JSON.stringify(got)).not.toContain("HIMMEL");
});

test("the Jira tickets of another project are not shown, and this project's own issues are", async () => {
  for (const [others, mentions] of [[0, 2], [40, 3]]) {
    const m = machine();
    put(join(m.home, ".himmel/state/jira-mirror/ALPHA/ALPHA-1.md"), jiraFile(1, { status: "Selected", cat: "To Do" }).replaceAll("SHOP", "ALPHA"));
    for (let i = 0; i < others; i++) m.git("commit", "-q", "--allow-empty", "-m", `chore: step ${i}`);
    for (let i = 0; i < mentions; i++) m.git("commit", "-q", "--allow-empty", "-m", `docs: thanks for ALPHA-1, ${i}`);
    const { model } = boot(m, { GH_CMD: gh(m) });
    let got = await model();
    while (got.sources.github.state === "reading") got = await model();
    expect([got.tracker, Object.keys(steps(got))]).toEqual(["github", ["#1", "#2", "#4"]]);
    expect(JSON.stringify(got)).not.toContain("ALPHA");
  }
});

test("a closed ticket that was fixed is done, also in a project that has a status for refused work", async () => {
  const m = machine(), mirror = join(m.home, ".himmel/state/jira-mirror/SHOP");
  put(join(mirror, "SHOP-1.md"), jiraFile(1, { status: "Closed", cat: "Done", res: "Fixed" }));
  put(join(mirror, "SHOP-2.md"), jiraFile(2, { status: "Won't Do", cat: "Done" }));
  put(join(mirror, "SHOP-3.md"), jiraFile(3, { status: "Done", cat: "Done", res: "Done" }));
  put(join(mirror, "SHOP-4.md"), jiraFile(4, { status: "Closed", cat: "Done", res: "Done" }));
  const { tickets } = await boot(m, { JIRA_PROJECT_KEY: "SHOP" }).closed();
  expect(Object.fromEntries(tickets.map((t) => [t.key, t.step]))).toEqual({ "SHOP-1": "done/merged", "SHOP-2": "done/dropped", "SHOP-3": "done/merged", "SHOP-4": "done/dropped" });
});

test("a list that is chosen and cannot be read is a fault, and files that cannot be read are counted", async () => {
  const m = machine(), mirror = join(m.home, ".himmel/state/jira-mirror/SHOP"), { model } = boot(m, { JIRA_PROJECT_KEY: "SHOP" });
  put(join(mirror, "SHOP-1.md"), "half a file");
  const none = await model();
  expect([none.sources.jira.state, none.sources.jira.reason]).toEqual(["error", "no ticket of the local Jira copy could be read"]);
  put(join(mirror, "SHOP-2.md"), jiraFile(2, { status: "Doing", cat: "In Progress" }));
  put(join(mirror, ".cursor.json"), JSON.stringify({ lastSync: new Date().toISOString() }));
  const part = await boot(m, { JIRA_PROJECT_KEY: "SHOP" }).model();
  expect([part.sources.jira.state, part.sources.jira.stale]).toEqual(["ok", false]);
  const line = sourceLine(part as never, {}, Date.now(), "") as unknown as El;
  expect(line.all().filter((e) => e.className === "w21-warn").map((e) => e.textContent)).toContain("1 file of the copy could not be read.");
  const half = join(m.home, "half");
  put(join(half, "LOCAL-1.md"), "---\nid: LOCAL-1\ntitle: Count the till\nstatus: To Do\ntype: Task\nfix_version: \nepic: \nsector: \n---\n");
  mkdirSync(join(half, "LOCAL-2.md"));
  const some = await boot(m, { TRACKER: "local", TRACKER_STORE: half }).model();
  expect([some.tickets.length, some.sources.jira.state, some.sources.jira.reason]).toEqual([1, "ok", "1 file of the list could not be read"]);
  put(join(m.home, "list"), "a file where the folder should be");
  const local = await boot(m, { TRACKER: "local", TRACKER_STORE: join(m.home, "list") }).model();
  expect([local.tracker, local.sources.jira.state, local.sources.jira.reason]).toEqual(["local", "error", "the ticket list could not be read"]);
});

const ISSUES = [
  { number: 1, title: "A receipt for each sale", state: "OPEN", labels: [{ name: "enhancement" }, { name: "priority: high" }], milestone: { number: 1, title: "First shop" }, updatedAt: "2026-12-02T10:00:00Z", createdAt: "2026-12-01T10:00:00Z", body: "Blocked by #2" },
  { number: 2, title: "The sum is wrong", state: "OPEN", labels: [{ name: "bug" }], milestone: { number: 1, title: "First shop" }, updatedAt: "2026-12-02T10:00:00Z", createdAt: "2026-12-01T10:00:00Z", body: "" },
  { number: 3, title: "An old one", state: "CLOSED", stateReason: "COMPLETED", labels: [], milestone: { number: 1, title: "First shop" }, updatedAt: "2026-12-02T10:00:00Z", createdAt: "2026-12-01T10:00:00Z", body: "" },
  { number: 4, title: "The tax is wrong", state: "OPEN", labels: [], milestone: { number: 1, title: "First shop" }, updatedAt: "2026-12-02T10:00:00Z", createdAt: "2026-12-01T10:00:00Z", body: "" },
];
const PULLS = [{ number: 9, headRefName: "fix/sum", title: "fix: the sum", isDraft: false, mergeable: "MERGEABLE", statusCheckRollup: [{ name: "unit", status: "IN_PROGRESS" }], closingIssuesReferences: [{ number: 2 }, { number: 4 }], state: "OPEN" }];
const MERGED = [{ number: 7, title: "fix: an old one", mergedAt: "2026-12-02T10:00:00Z", closingIssuesReferences: [{ number: 3 }] }];
function gh(m: ReturnType<typeof machine>) {
  const file = join(m.home, "gh"), data = (name: string, rows: unknown) => { put(join(m.home, name), JSON.stringify(rows)); return `cat '${join(m.home, name)}'`; };
  writeFileSync(file, `#!/bin/sh\ncase "$*" in\n  *"--repo example/shop"*) ;;\n  *) echo '[]'; exit ;;\nesac\ncase "$*" in\n  "issue list"*) ${data("issues.json", ISSUES)} ;;\n  *"--state merged"*closingIssuesReferences*) ${data("merged.json", MERGED)} ;;\n  "pr list"*closingIssuesReferences*) ${data("pulls.json", PULLS)} ;;\n  *) echo '[]' ;;\nesac\n`);
  chmodSync(file, 0o755);
  m.git("remote", "add", "origin", "https://github.com/example/shop.git");
  return file;
}

test("a project on GitHub shows its issues without any setting, each with the pull request that closes it", async () => {
  const m = machine(), { model, closed } = boot(m, { GH_CMD: gh(m) });
  let got = await model();
  while (got.sources.github.state === "reading") got = await model();
  expect([got.tracker, got.version]).toEqual(["github", { name: "First shop", released: false }]);
  expect(steps(got)).toEqual({ "#1": "todo/waits", "#2": "checks/running", "#4": "checks/running" });
  expect(got.tickets.map((t) => [t.key, t.type, t.priority, t.blockedBy, t.prs.map((p) => p.number)])).toEqual([["#1", "Feature", "High", ["#2"], []], ["#2", "Bug", "", [], [9]], ["#4", "", "", [], [9]]]);
  expect((await closed()).tickets.map((t) => [t.key, t.merged])).toEqual([["#3", [7]]]);
  expect(got.counts).toMatchObject({ total: 4, done: 1, open: 3, openPrs: 1 });
  expect(got.prBase).toBe("https://github.com/example/shop");
});

test("an answer of GitHub with a malformed issue keeps the sound ones, and a label called constructor is no status", () => {
  const odd = { number: 31, title: "odd", state: "OPEN", labels: [{ name: "constructor" }, { name: "toString" }], milestone: null };
  const list = issuesOf(JSON.stringify([odd, { number: 32, state: "OPEN", labels: "x", milestone: { title: 3 } }, { title: "no number" }, null]));
  expect(list!.map((i) => [i.number, i.title, i.labels!.length, i.milestone, ghStatus(i)])).toEqual([[31, "odd", 2, null, "To Do"], [32, "", 0, null, "To Do"]]);
  expect(issuesOf("not json")).toBeNull();
});

test("a checkout that moves to another repository shows nothing of the one before", async () => {
  const m = machine(), env = { PATH: process.env.PATH, HOME: m.home, HIMMEL_STATUS_OPERATOR_VIEW: "on", ...noStateDb(m.root), T3CODE_HOME: join(m.home, "no-t3"), GH_CMD: gh(m) };
  let clock = Date.parse("2027-01-01T10:00:00Z");
  const { read } = createStatusReader({ env, senv: () => env, repo: m.shop, project: m.shop, redact: (s) => s, now: () => clock });
  const settled = async () => { let got = await read(); while (got.sources.github.state === "reading") got = await read(); return got; };
  const shop = await settled();
  expect([shop.prBase, Object.keys(steps(shop)).length, shop.openPullRequests!.length]).toEqual(["https://github.com/example/shop", 3, 1]);
  m.git("remote", "set-url", "origin", "https://github.com/example/office.git");
  clock += 10_000;
  const office = await settled();
  expect([office.prBase, steps(office), office.openPullRequests]).toEqual(["https://github.com/example/office", {}, []]);
});

test("a pull request that closes issues of two versions counts in each of them as its own", async () => {
  const m = machine(), { model } = boot(m, { GH_CMD: gh(m) });
  put(join(m.home, "issues.json"), JSON.stringify(ISSUES.map((i) => (i.number === 2 ? { ...i, milestone: { number: 2, title: "Second shop" } } : i))));
  for (const version of ["First shop", "Second shop"]) {
    const ask = () => model(`?version=${encodeURIComponent(version)}`);
    let got = await ask();
    while (got.sources.github.state === "reading") got = await ask();
    expect([version, got.counts.openPrs, got.counts.elsewhere.prs, got.openPullRequests!.map((p) => p.scope)]).toEqual([version, 1, 0, ["here"]]);
  }
});

test("the words of a label and of a milestone are masked like a title", () => {
  const { issues, versions } = githubTickets([{ ...ISSUES[1], labels: [{ name: "key word" }], milestone: { number: 1, title: "key plan" } }], (s) => s.replace("key", "***"));
  expect([issues.get("#2")!.labels, issues.get("#2")!.fv, versions.map((v) => v.n)]).toEqual([["*** word"], ["*** plan"], ["*** plan"]]);
});

test("a local list is read as it is", async () => {
  const m = machine(), store = join(m.home, "list");
  const item = (id: string, status: string, title: string) => `---\nid: ${id}\ntitle: ${title}\nstatus: ${status}\ntype: Task\nfix_version: \nepic: \nsector: Till\n---\n`;
  const { model } = boot(m, { TRACKER: "local", TRACKER_STORE: store });
  put(join(store, "LOCAL-1.md"), item("LOCAL-1", "In Progress", "Count the till"));
  put(join(store, "LOCAL-2.md"), item("LOCAL-2", "Done", "Open the till"));
  const got = await model();
  expect([got.tracker, steps(got), got.counts.done]).toEqual(["local", { "LOCAL-1": "agent/building" }, 1]);
});

test("a new user without a tracker sees projects, changes, who read them and what comes next, and nothing counts as a fault", async () => {
  const m = machine();
  put(join(m.shop, ".git/cr-critic-scores.jsonl"), [
    { kind: "avail", head: m.fixed, model: "codex", status: "ok" }, { kind: "finding", head: m.fixed, model: "codex", finding_id: "codex-1" }, { kind: "avail", head: m.fixed, model: "other", status: "unavailable" },
  ].map((r) => JSON.stringify(r)).join("\n") + "\n");
  const { model, start } = boot(m), got = await model(), first = await start();
  expect([got.tracker, got.tickets, got.notes]).toEqual(["none", [], []]);
  expect(Object.entries(got.sources).filter(([, s]) => s.state !== "absent").map(([id, s]) => [id, s.state, s.stale])).toEqual([["git", "ok", false]]);
  expect(first.projects.map((p) => p.current)).toEqual([true]);
  expect(first.changes.map((c) => [c.title, c.main, c.readers])).toEqual(expect.arrayContaining([["feat: print a receipt", false, []], ["fix: the discount is a share of the sum", true, [{ model: "codex", found: 1 }]]]));
  expect(first.stopped).toBeNull();
  expect(first.next.map((n) => n.id)).toEqual(["tickets"]);
  expect(JSON.stringify(first)).not.toContain(m.home);
});

function withTill() {
  const m = machine(), commit = (title: string, day: number, text = title) => { writeFileSync(join(m.shop, "till.txt"), text); m.git("add", "till.txt"); m.git("commit", "-q", "--allow-empty", `--date=2026-12-0${day}T10:00:00Z`, "-m", title); return m.git("rev-parse", "HEAD"); };
  return { m, commit };
}

test("two changes with one title stay two, and a reading counts for its own change, also after the merge", async () => {
  const { m, commit } = withTill();
  const built = commit("feat: a till", 1);
  m.git("switch", "-q", "main");
  const read = commit("fix: a typo", 2);
  commit("fix: a typo", 3);
  m.git("rm", "-qf", "till.txt");
  m.git("commit", "-q", "-m", "chore: without the till");
  commit("feat: a till (#5)", 4, "feat: a till");
  m.git("switch", "-qc", "feat/other", "feat/receipt~1");
  commit("feat: a till", 1, "another till with the same title");
  put(join(m.shop, ".git/cr-critic-scores.jsonl"), [built, read].map((head) => JSON.stringify({ kind: "avail", head, model: "codex", status: "ok" })).join("\n") + "\n");
  const { changes } = await boot(m).start(), rows = (title: RegExp) => changes.filter((c) => title.test(c.title)).map((c) => [c.main, c.readers.length]);
  expect(rows(/a typo/).sort()).toEqual([[true, 0], [true, 1]]);
  expect(rows(/a till/).sort()).toEqual([[false, 0], [true, 1]]);
});

test("one title and one time name two changes when their lines differ, and a commit that is picked to another branch is one", async () => {
  const { m, commit } = withTill();
  const hours = commit("docs: the hours", 5, "nine to five"), moved = commit("docs: the address", 6, "one street");
  m.git("switch", "-qc", "feat/moved", `${hours}^`);
  m.git("commit", "-q", "--allow-empty", "-m", "chore: begin");
  commit("docs: the hours", 5, "ten to six");
  m.git("switch", "-qc", "feat/picked", hours);
  m.git("commit", "-q", "--allow-empty", "-m", "chore: begin again");
  m.git("cherry-pick", moved);
  put(join(m.shop, ".git/cr-critic-scores.jsonl"), [hours, moved].map((head) => JSON.stringify({ kind: "avail", head, model: "codex", status: "ok" })).join("\n") + "\n");
  const { changes } = await boot(m).start(), rows = (title: RegExp) => changes.filter((c) => title.test(c.title)).map((c) => c.readers.length);
  expect(rows(/the hours/).sort()).toEqual([0, 1]);
  expect(rows(/the address/)).toEqual([1]);
});

test("the same words put in at two places of one file are two changes, one after the other and on two branches", async () => {
  const { m, commit } = withTill(), file = (...words: string[]) => words.map((word) => ["a", "b", "c", "d", word, "e", "f", "g", "h"].join("\n")).join("\n");
  commit("docs: the list", 4, file("teh sum", "teh sum"));
  const first = commit("docs: a typo", 5, file("the sum", "teh sum"));
  commit("docs: a typo", 5, file("the sum", "the sum"));
  m.git("switch", "-qc", "feat/one", `${first}^`);
  const one = commit("docs: a slip", 6, file("the sum", "teh sum"));
  m.git("switch", "-qc", "feat/two", `${first}^`);
  commit("docs: a slip", 6, file("teh sum", "the sum"));
  put(join(m.shop, ".git/cr-critic-scores.jsonl"), [first, one].map((head) => JSON.stringify({ kind: "avail", head, model: "codex", status: "ok" })).join("\n") + "\n");
  const { changes } = await boot(m).start(), readers = (title: string) => changes.filter((c) => c.title === title).map((c) => c.readers.length).sort();
  expect([readers("docs: a typo"), readers("docs: a slip")]).toEqual([[0, 1], [0, 1]]);
});

test("a record that is no plain file does not hold the page up", async () => {
  const m = machine(), logs = join(m.shop, ".claude/logs");
  mkdirSync(logs, { recursive: true });
  execFileSync("mkfifo", [join(logs, "hook-runs.jsonl")]);
  expect((await boot(m).start()).stopped).toBeNull();
});

test("what was stopped is listed once with its count, and a check that could not run is not in it", async () => {
  const m = machine(), deny = (reason: string, denyLine: string) => JSON.stringify({ ts: "2026-12-31T10:00:00.000Z", members: [{ member: "block-destructive-commands.sh", outcome: "deny", reason, denyLine }] });
  const push = "block-destructive-commands: destructive command refused (force push); bypass: X=1 in the launching shell (per run)";
  put(join(m.shop, ".claude/logs/hook-runs.jsonl"), [deny("RULE", push), deny("RULE", push), deny("INTEGRITY", "hook script differs from its integrity record"), "{ half"].join("\n") + "\n");
  const { stopped } = await boot(m).start();
  expect(stopped!.map((s) => [s.why, s.times])).toEqual([["Destructive command refused (force push)", 2]]);
  expect(whyWords("", "block-git-stash.sh")).toBe("Git stash");
});

class El {
  children: (El | string)[] = []; dataset: Record<string, string> = {}; className = ""; href = "";
  constructor(readonly tag: string) {}
  append(...kids: (El | string)[]) { this.children.push(...kids.filter((k) => k !== "")); }
  setAttribute() {}
  set textContent(v: string) { this.children = [v]; }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  all(): El[] { return [this, ...this.children.flatMap((c) => (typeof c === "string" ? [] : c.all()))]; }
}
const page = globalThis as unknown as { document: unknown }, real = page.document;
beforeEach(() => { page.document = { createElement: (tag: string) => new El(tag) }; });
afterEach(() => { page.document = real; });

test("the start view has nothing yellow, and a source that is not set up is not named as missing", () => {
  const start: Start = { projects: [{ name: "shop", current: true, last: null }], changes: [], stopped: null, next: [{ id: "tickets", title: "See your tickets here", text: "From Jira.", href: "#/config?tile=tracker" }] };
  const el = startView(start, { all: "" }, () => {}) as unknown as El;
  expect(el.all().filter((e) => /w21-(?:warn|stop)/.test(e.className))).toEqual([]);
  expect(el.textContent).toContain("Not recorded in your projects yet.");
  const sources = Object.fromEntries(["jira", "db", "git", "t3", "workers", "promises", "owed", "github"].map((id) => [id, { state: "absent", reason: "not here", stale: false }]));
  expect((sourceLine({ sources } as never, {}, 0, "") as unknown as El).textContent).toBe("");
  const hub = { tracker: "github", sources: { ...sources, jira: { state: "ok", at: new Date(0).toISOString(), stale: false } } };
  expect((sourceLine(hub as never, {}, 120_000, "") as unknown as El).textContent).toBe("The issues on GitHub are 2 minutes old.");
  const broken = { ...sources, github: { state: "error", reason: "no answer", stale: false } };
  expect((sourceLine({ sources: broken } as never, {}, 0, "") as unknown as El).all().filter((e) => e.className === "w21-warn").length).toBe(1);
});
