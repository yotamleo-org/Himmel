// scripts/telegram/fixture-repo.ts -- real-git test fixtures for the
// spawn-glm / spawn-claudex suites, and the ONLY teardown those suites use.
//
// A teardown that decides what to delete by SHAPE ("looks
// abandoned", "zero commits", "branch is at main") cannot tell a spent fixture
// from a worktree an operator is working in: every freshly created worktree
// sits at main with zero commits until its first commit, and that state has no
// recovery path (nothing committed -> no reflog; branch deleted -> no handle;
// directory emptied -> no files). So this module never infers ownership: a
// path is removable only because THIS process created it, recorded here at
// creation time. Anything else is refused, loudly, and left alone.
//
// Two Windows-contention flakes in the same fixtures, fixed at the
// source rather than by widening timeouts:
//   * fixtures are HERMETIC -- the host's global core.hooksPath is switched off
//     inside the fixture repo, so the tokensave post-checkout auto-init does
//     not background a ~30s index into it (that index is what held the handle
//     that EBUSY'd cleanup and what pushed these cases past bun's 5s default);
//   * removal retries with a bounded backoff, because Windows can hold a
//     directory handle for a moment after the process that opened it exits.

import { mkdirSync, mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve, sep } from "node:path";

const canon = (p: string): string => {
  try {
    return realpathSync.native(p);
  } catch {
    return resolve(p);
  }
};

const TMP_ROOT = canon(tmpdir());

export const GIT_TEST_TIMEOUT_MS = 60_000;

const RM_ATTEMPTS = 10;
const RM_BACKOFF_MS = 100;

const key = (p: string) => {
  const norm = resolve(p).replace(/[\\/]+$/, "");
  return norm;
};

const created = new Set<string>();

function registerFixture(dir: string): string {
  created.add(key(dir));
  return dir;
}

export function fixtureDir(prefix: string): string {
  return registerFixture(canon(mkdtempSync(join(TMP_ROOT, prefix))));
}

export function removeFixture(dir: string): boolean {
  const abs = resolve(dir);
  const underTmp = key(abs).startsWith(key(TMP_ROOT) + sep);
  if (!created.has(key(dir)) || !underTmp) {
    console.error(`fixture-repo: REFUSED to remove ${abs} -- this run did not create it, or it is outside ${TMP_ROOT} (teardown removes registered fixtures only)`);
    return false;
  }
  let lastErr: unknown;
  for (let attempt = 1; attempt <= RM_ATTEMPTS; attempt++) {
    try {
      rmSync(dir, { recursive: true, force: true });
      created.delete(key(dir));
      console.error(`fixture-repo: removed fixture ${abs}`);
      return true;
    } catch (e) {
      lastErr = e;
      Bun.sleepSync(RM_BACKOFF_MS);
    }
  }
  console.error(`fixture-repo: could NOT remove fixture ${abs} after ${RM_ATTEMPTS} attempts (${lastErr}) -- left for the OS temp cleaner`);
  return false;
}

export function initHermeticRepo(prefix: string): { repo: string; run: (args: string[]) => void } {
  const repo = fixtureDir(prefix);
  const run = (args: string[]) => {
    const r = Bun.spawnSync(["git", ...args], { cwd: repo, stdout: "pipe", stderr: "pipe" });
    if (r.exitCode !== 0) throw new Error(`git ${args.join(" ")} failed (rc=${r.exitCode}): ${r.stderr.toString().trim()}`);
  };
  try {
    run(["init", "-b", "main"]);
    const noHooks = join(repo, "no-hooks");
    mkdirSync(noHooks, { recursive: true });
    run(["config", "core.hooksPath", noHooks]);
    run(["-c", "user.email=t@t", "-c", "user.name=t", "commit", "--allow-empty", "-m", "seed"]);
  } catch (e) {
    removeFixture(repo);
    throw e;
  }
  return { repo, run };
}

export function makeSharedFixtureRepo(prefix: string, worktreeName: string, branch: string): {
  repo: string;
  wt: string;
  run: (args: string[], cwd: string) => ReturnType<typeof Bun.spawnSync>;
} {
  const { repo } = initHermeticRepo(prefix);
  const run = (args: string[], cwd: string) => Bun.spawnSync(["git", ...args], { cwd, stdout: "pipe", stderr: "pipe" });
  const mustRun = (args: string[], cwd: string) => {
    const r = run(args, cwd);
    if (r.exitCode !== 0) throw new Error(`git ${args.join(" ")} failed (rc=${r.exitCode}): ${r.stderr.toString().trim()}`);
  };
  const wt = join(repo, ".claude", "worktrees", worktreeName);
  try {
    mustRun(["remote", "add", "origin", repo], repo);
    mustRun(["worktree", "add", "-b", branch, wt], repo);
  } catch (e) {
    removeFixture(repo);
    throw e;
  }
  return { repo, wt, run };
}
