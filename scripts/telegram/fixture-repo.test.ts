// scripts/telegram/fixture-repo.test.ts. The teardown contract the spawn-glm /
// spawn-claudex REAL-GIT suites rely on.
import { expect, test, spyOn } from "bun:test";
import { mkdirSync, mkdtempSync, existsSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { GIT_TEST_TIMEOUT_MS, initHermeticRepo, makeSharedFixtureRepo, removeFixture } from "./fixture-repo";

function foreignZeroCommitWorktree(): { repo: string; wt: string } {
  const repo = mkdtempSync(join(tmpdir(), "foreign-checkout-"));
  const git = (args: string[]) => {
    const r = Bun.spawnSync(["git", ...args], { cwd: repo, stdout: "pipe", stderr: "pipe" });
    if (r.exitCode !== 0) throw new Error(`git ${args.join(" ")} failed: ${r.stderr.toString().trim()}`);
  };
  git(["init", "-b", "main"]);
  const noHooks = join(repo, "no-hooks");
  mkdirSync(noHooks, { recursive: true });
  git(["config", "core.hooksPath", noHooks]);
  git(["-c", "user.email=t@t", "-c", "user.name=t", "commit", "--allow-empty", "-m", "seed"]);
  const wt = join(repo, ".claude", "worktrees", "docs+in-progress");
  git(["worktree", "add", "-b", "docs/in-progress", wt]);
  writeFileSync(join(wt, "work-in-progress.txt"), "uncommitted work that must survive\n");
  Bun.spawnSync(["git", "-C", wt, "add", "work-in-progress.txt"], { stdout: "pipe", stderr: "pipe" });
  return { repo, wt };
}

test("removeFixture REFUSES a zero-commit dirty worktree this run did not create — the work survives", () => {
  const { repo, wt } = foreignZeroCommitWorktree();
  const stderr = spyOn(console, "error").mockImplementation(() => {});
  try {
    expect(removeFixture(wt)).toBe(false);
    expect(removeFixture(repo)).toBe(false);
    expect(existsSync(join(wt, "work-in-progress.txt"))).toBe(true);
    expect(existsSync(repo)).toBe(true);
    const said = stderr.mock.calls.map((c) => String(c[0])).join("\n");
    expect(said).toContain("REFUSED to remove");
    expect(said).toContain(wt);
  } finally {
    stderr.mockRestore();
    try { rmSync(repo, { recursive: true, force: true }); } catch { }
  }
}, GIT_TEST_TIMEOUT_MS);

test("a registered fixture IS removed, and the removal is announced with its path", () => {
  const { repo } = initHermeticRepo("fixture-registered-");
  const stderr = spyOn(console, "error").mockImplementation(() => {});
  try {
    expect(removeFixture(repo)).toBe(true);
    expect(existsSync(repo)).toBe(false);
    const said = stderr.mock.calls.map((c) => String(c[0])).join("\n");
    expect(said).toContain("removed fixture");
    expect(said).toContain(repo);
    expect(removeFixture(repo)).toBe(false);
  } finally { stderr.mockRestore(); }
}, GIT_TEST_TIMEOUT_MS);

test("shared-dispatch fixtures are hermetic — the host's global hooks never fire inside them", () => {
  const { repo, wt, run } = makeSharedFixtureRepo("hermetic-shared-", "glm+feat-live-pr", "feat/live-pr");
  try {
    expect(run(["config", "--get", "core.hooksPath"], repo).stdout.toString().trim()).toBe(join(repo, "no-hooks"));
    expect(existsSync(wt)).toBe(true);
  } finally { removeFixture(repo); }
}, GIT_TEST_TIMEOUT_MS);
