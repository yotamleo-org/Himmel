// Promise: a ticket's merged pull requests come from the local origin/main, and their age is the age of the last fetch of main.
import { test, expect, afterEach } from "bun:test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createHistory, mergedOf } from "../status-history";

const dirs: string[] = [];
afterEach(() => { while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true }); });
const scratch = () => { const d = mkdtempSync(join(tmpdir(), "status-history-")); dirs.push(d); return d; };
const clean = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith("GIT_")));
const git = (dir: string, ...args: string[]) => execFileSync("git", ["-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=.none", ...args], { env: clean, stdio: "ignore" });
const commit = (dir: string, subject: string) => { git(dir, "commit", "-q", "--allow-empty", "-m", subject); git(dir, "update-ref", "refs/remotes/origin/main", "HEAD"); };
function repo(): string {
  const dir = scratch();
  git(dir, "init", "-q", "-b", "main");
  commit(dir, "feat(calendar): [PROJ-1] first part (S1) (#101)");
  commit(dir, "fix(calendar): [PROJ-1] and [PROJ-2] (#102)");
  return dir;
}

test("a merged change carries the time of its merge commit", () => {
  expect(mergedOf("2026-01-09 1767950000\tfix: PROJ-1 x (#9)", "PROJ").get("PROJ-1")).toEqual([{ number: 9, day: "2026-01-09", title: "fix: PROJ-1 x", at: 1767950000000 }]);
});

test("only a subject that ends in a pull request number counts, for every ticket it names, newest first", () => {
  const log = ["2026-01-09\tfix: PROJ-1 again (#9)", "2026-01-08\tfeat: [PROJ-1] and PROJ-2, PROJ-1\ttab (#8)", "2026-01-07\tfeat: [PROJ-1] see (#7) later", "2026-01-06\tdocs: no ticket (#6)", "2026-01-05\tfeat: XPROJ-1 PROJ-12 (#5)", ""].join("\n");
  const of = mergedOf(log, "PROJ");
  expect(of.get("PROJ-1")).toEqual([{ number: 9, day: "2026-01-09", title: "fix: PROJ-1 again" }, { number: 8, day: "2026-01-08", title: "feat: [PROJ-1] and PROJ-2, PROJ-1\ttab" }]);
  expect([...of.keys()].sort()).toEqual(["PROJ-1", "PROJ-12", "PROJ-2"]);
});

test("the log is read again only when origin/main moves", async () => {
  const dir = repo(), h = createHistory(dir, "PROJ");
  const first = await h.read();
  expect(first!.of.get("PROJ-1")!.map((p) => [p.number, p.title])).toEqual([[102, "fix(calendar): [PROJ-1] and [PROJ-2]"], [101, "feat(calendar): [PROJ-1] first part (S1)"]]);
  expect((await h.read())!.of).toBe(first!.of);
  commit(dir, "fix: [PROJ-3] x (#103)");
  expect([...(await h.read())!.of.keys()].sort()).toEqual(["PROJ-1", "PROJ-2", "PROJ-3"]);
});

test("the newest merged pull requests come newest first, also those that name no ticket", async () => {
  const dir = repo(), h = createHistory(dir, "PROJ");
  commit(dir, "docs: a line without a ticket (#103)");
  commit(dir, "a commit without a pull request");
  const today = new Date().toLocaleDateString("sv-SE");
  expect((await h.read())!.recent.map((p) => [p.number, p.day])).toEqual([[103, today], [102, today], [101, today]]);
});

test("a fetch of another branch does not make main fresh", async () => {
  const dir = repo(), common = join(dir, ".git"), at = (file: string, branch: string, when: string) => {
    mkdirSync(join(file, ".."), { recursive: true });
    writeFileSync(file, `${"a".repeat(40)}\t\tbranch '${branch}' of example.com:o/n\n`);
    utimesSync(file, new Date(when), new Date(when));
  };
  rmSync(join(common, "logs", "refs", "remotes"), { recursive: true, force: true });
  const h = createHistory(dir, "PROJ");
  expect((await h.read())!.fetchedAt).toBeNull();
  at(join(common, "FETCH_HEAD"), "main", "2026-01-10T00:00:00Z");
  at(join(common, "worktrees", "a", "FETCH_HEAD"), "main-two", "2026-01-12T00:00:00Z");
  expect((await h.read())!.fetchedAt).toBe("2026-01-10T00:00:00.000Z");
  at(join(common, "worktrees", "b", "FETCH_HEAD"), "main", "2026-01-11T00:00:00Z");
  expect((await h.read())!.fetchedAt).toBe("2026-01-11T00:00:00.000Z");
  mkdirSync(join(common, "logs", "refs", "remotes", "origin"), { recursive: true });
  writeFileSync(join(common, "logs", "refs", "remotes", "origin", "main"), `${"0".repeat(40)} ${"a".repeat(40)} A B <a@example.com> 1768305600 +0100\tfetch: fast-forward\n`);
  expect((await h.read())!.fetchedAt).toBe("2026-01-13T12:00:00.000Z");
});

test("no repository and no origin/main give nothing, not an empty history", async () => {
  expect(await createHistory(join(scratch(), "none"), "PROJ").read()).toBeNull();
  const dir = scratch();
  git(dir, "init", "-q", "-b", "main");
  expect(await createHistory(dir, "PROJ").read()).toBeNull();
});
