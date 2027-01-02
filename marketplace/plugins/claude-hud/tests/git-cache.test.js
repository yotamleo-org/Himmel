import { test } from 'node:test';
import assert from 'node:assert/strict';
import { chmod, mkdir, mkdtemp, readdir, readFile, rm, symlink, utimes, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { createProbes } from '../collector.mjs';
import { getGitStatus as statusFromProbes } from '../src/git.ts';

// One redraw: the git runs collector.mjs makes or keeps, and logic's parsing of their output.
const getGitStatus = (cwd, options) => statusFromProbes(createProbes({ cwd, argv: [] }), options);

const posix = process.platform !== 'win32';
const skip = posix ? false : 'needs a POSIX git wrapper';
const REAL_GIT = posix ? execFileSync('sh', ['-c', 'command -v git'], { encoding: 'utf8' }).trim() : 'git';
const BASH_BIN = posix ? execFileSync('sh', ['-c', 'command -v bash'], { encoding: 'utf8' }).trim() : 'bash';
const IDENTITY = ['-c', 'user.name=Test', '-c', 'user.email=test@test.com', '-c', 'commit.gpgsign=false', '-c', 'tag.gpgsign=false'];
const INHERITED_GIT_ENV = ['GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE', 'GIT_COMMON_DIR', 'GIT_CEILING_DIRECTORIES'];
const MODULES = ['../collector.mjs', '../src/git.ts'].map((file) => new URL(file, import.meta.url).href);
const redrawScript = (dir, options) => `import { createProbes } from ${JSON.stringify(MODULES[0])};
import { getGitStatus } from ${JSON.stringify(MODULES[1])};
await getGitStatus(createProbes({ cwd: ${JSON.stringify(dir)}, argv: [] }), ${JSON.stringify(options)});`;

function gitIn(cwd) {
  return (...args) => execFileSync(REAL_GIT, [...IDENTITY, ...args], { cwd, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
}

async function withCountedGit(fn) {
  const root = await mkdtemp(path.join(tmpdir(), 'claude-hud-gitcache-'));
  const bin = path.join(root, 'bin');
  const log = path.join(root, 'git.log');
  const cache = path.join(root, 'cache');
  await mkdir(bin);
  await writeFile(log, '');
  await writeFile(path.join(bin, 'git'), `#!/bin/sh\nprintf '%s\\n' "$*" >> '${log}'\nexec '${REAL_GIT}' "$@"\n`);
  await chmod(path.join(bin, 'git'), 0o755);
  const saved = Object.fromEntries(['PATH', 'XDG_CACHE_HOME', 'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM', ...INHERITED_GIT_ENV].map((key) => [key, process.env[key]]));
  for (const key of INHERITED_GIT_ENV) delete process.env[key];
  process.env.GIT_CONFIG_GLOBAL = '/dev/null';
  process.env.GIT_CONFIG_NOSYSTEM = '1';
  process.env.PATH = `${bin}${path.delimiter}${process.env.PATH}`;
  process.env.XDG_CACHE_HOME = cache;
  const lines = async () => (await readFile(log, 'utf8')).split('\n').filter(Boolean);
  try {
    await fn({
      root,
      cache,
      starts: async () => (await lines()).filter((line) => /(^| )status( |$)/.test(line)).length,
      diffIndexStarts: async () => (await lines()).filter((line) => /(^| )diff-index( |$)/.test(line)).length,
      reset: () => writeFile(log, ''),
    });
  } finally {
    for (const [key, value] of Object.entries(saved)) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
    await rm(root, { recursive: true, force: true });
  }
}

async function withRepo(fn) {
  const dir = await mkdtemp(path.join(tmpdir(), 'claude-hud-gitcache-repo-'));
  const git = gitIn(dir);
  try {
    git('init', '-q', '-b', 'main');
    git('config', 'maintenance.auto', 'false');
    git('commit', '-q', '--allow-empty', '-m', 'init');
    await fn({ dir, git, write: (name, content) => writeFile(path.join(dir, name), content) });
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

test('ten redraws with no change to HEAD or the index start git status once', { skip }, async () => {
  await withCountedGit(async ({ starts }) => {
    await withRepo(async ({ dir, git, write }) => {
      await write('a.txt', 'a\n');
      git('add', '.');
      git('commit', '-q', '-m', 'a');
      await write('a.txt', 'a\nb\n');
      const first = await getGitStatus(dir, { lineDiffs: true });
      for (let i = 0; i < 9; i++) assert.deepEqual(await getGitStatus(dir, { lineDiffs: true }), first);
      assert.equal(first?.isDirty, true);
      assert.deepEqual(first?.lineDiff, { added: 1, deleted: 0 });
      assert.equal(await starts(), 1, 'git status starts across ten redraws');
    });
  });
});

test('a cache hit keeps the output of a fresh run, and does not serve the wrong repo identity', { skip }, async () => {
  await withCountedGit(async ({ starts }) => {
    await withRepo(async ({ dir }) => {
      const repo = { host: 'github.com', owner: 'octo', name: 'hud' };
      const cold = await getGitStatus(dir, { repo });
      const warm = await getGitStatus(dir, { repo });
      const other = await getGitStatus(dir, { repo: null });
      assert.deepEqual(warm, cold);
      assert.equal(JSON.stringify(warm), JSON.stringify(cold));
      assert.equal(cold?.branchUrl, 'https://github.com/octo/hud/tree/main');
      assert.equal(other?.branchUrl, undefined);
      assert.equal(await starts(), 1);
    });
  });
});

test('line diffs are never served from a cache that was written without them', { skip }, async () => {
  await withCountedGit(async ({ starts, diffIndexStarts }) => {
    await withRepo(async ({ dir, git, write }) => {
      await write('a.txt', 'a\n');
      git('add', '.');
      git('commit', '-q', '-m', 'a');
      await write('a.txt', 'a\nb\n');
      assert.equal((await getGitStatus(dir))?.lineDiff, undefined);
      assert.deepEqual((await getGitStatus(dir, { lineDiffs: true }))?.lineDiff, { added: 1, deleted: 0 });
      assert.deepEqual((await getGitStatus(dir, { lineDiffs: true }))?.lineDiff, { added: 1, deleted: 0 });
      assert.equal(await starts(), 1, 'the status itself is the same with and without line diffs');
      assert.equal(await diffIndexStarts(), 1, 'the line diff is cached with the status');
    });
  });
});

test('a commit shows on the next redraw', { skip }, async () => {
  await withCountedGit(async ({ starts }) => {
    await withRepo(async ({ dir, git, write }) => {
      await write('a.txt', 'a\n');
      git('add', '.');
      assert.equal((await getGitStatus(dir))?.fileStats?.added, 1);
      assert.equal((await getGitStatus(dir))?.fileStats?.added, 1);
      assert.equal(await starts(), 1);

      git('commit', '-q', '-m', 'a');
      assert.deepEqual(await getGitStatus(dir), { branch: 'main', isDirty: false, ahead: 0, behind: 0, branchUrl: undefined });

      git('commit', '-q', '--allow-empty', '-m', 'empty');
      git('checkout', '-q', '--detach');
      assert.match((await getGitStatus(dir))?.branch ?? '', /^detached:[0-9a-f]{7}$/);
    });
  });
});

test('a staged change shows on the next redraw', { skip }, async () => {
  await withCountedGit(async ({ starts }) => {
    await withRepo(async ({ dir, git, write }) => {
      assert.equal((await getGitStatus(dir))?.isDirty, false);
      assert.equal((await getGitStatus(dir))?.isDirty, false);
      assert.equal(await starts(), 1);

      await write('staged.txt', 'x\n');
      git('add', 'staged.txt');
      const status = await getGitStatus(dir);
      assert.equal(status?.isDirty, true);
      assert.equal(status?.fileStats?.added, 1);
      assert.equal(await starts(), 2);
    });
  });
});

test('an untracked file shows within the refresh time', { skip }, async () => {
  await withCountedGit(async ({ cache, starts }) => {
    await withRepo(async ({ dir, write }) => {
      assert.equal((await getGitStatus(dir))?.isDirty, false);
      await write('new.txt', 'x\n');
      const [name] = await readdir(path.join(cache, 'himmel'));
      const file = path.join(cache, 'himmel', name);
      const age = async (ms) => {
        const entry = JSON.parse(await readFile(file, 'utf8'));
        await writeFile(file, JSON.stringify({ ...entry, at: Date.now() - ms }));
      };
      await age(1000);
      assert.equal((await getGitStatus(dir))?.isDirty, false, 'kept inside the refresh time');
      await age(5000);
      const status = await getGitStatus(dir);
      assert.equal(status?.fileStats?.untracked, 1);
      assert.equal(await starts(), 2);
    });
  });
});

test('a linked worktree is cached on its own HEAD and index', { skip }, async () => {
  await withCountedGit(async ({ starts }) => {
    await withRepo(async ({ dir, git }) => {
      const linked = `${dir}-linked`;
      git('worktree', 'add', '-q', '-b', 'side', linked);
      try {
        const sub = path.join(linked, 'deep');
        await mkdir(sub);
        const linkedGit = gitIn(linked);
        for (let i = 0; i < 5; i++) assert.equal((await getGitStatus(linked))?.branch, 'side');
        for (let i = 0; i < 5; i++) assert.equal((await getGitStatus(sub))?.branch, 'side');
        assert.equal(await starts(), 1, 'one status for the worktree root and a subdirectory of it');

        await writeFile(path.join(linked, 'f.txt'), 'x\n');
        linkedGit('add', 'f.txt');
        assert.equal((await getGitStatus(linked))?.fileStats?.added, 1);
        linkedGit('commit', '-q', '-m', 'f');
        assert.equal((await getGitStatus(linked))?.isDirty, false);
        assert.equal((await getGitStatus(dir))?.branch, 'main');
      } finally {
        await rm(linked, { recursive: true, force: true });
      }
    });
  });
});

test('a directory reached through a symlink out of the repository is not served the repository cache', { skip }, async () => {
  await withCountedGit(async () => {
    await withRepo(async ({ dir }) => {
      const outside = await mkdtemp(path.join(tmpdir(), 'claude-hud-gitcache-outside-'));
      try {
        await symlink(outside, path.join(dir, 'link'));
        assert.equal((await getGitStatus(dir))?.branch, 'main');
        assert.equal(await getGitStatus(path.join(dir, 'link')), null);
      } finally {
        await rm(outside, { recursive: true, force: true });
      }
    });
  });
});

test('a named pipe where HEAD should be never hangs the redraw', { skip }, async () => {
  await withCountedGit(async () => {
    await withRepo(async ({ dir }) => {
      await rm(path.join(dir, '.git', 'HEAD'));
      execFileSync('mkfifo', [path.join(dir, '.git', 'HEAD')]);
      const script = redrawScript(dir, {});
      const run = spawnSync(process.execPath, ['--input-type=module', '-e', script], { timeout: 8000, killSignal: 'SIGKILL', encoding: 'utf8' });
      assert.equal(run.error, undefined, 'the redraw returned instead of waiting on the pipe');
      assert.equal(run.status, 0);
    });
  });
});

for (const name of ['GIT_COMMON_DIR', 'GIT_CEILING_DIRECTORIES']) {
  test(`${name} in the environment turns the cache off`, { skip }, async () => {
    await withCountedGit(async ({ starts }) => {
      await withRepo(async ({ dir }) => {
        process.env[name] = name === 'GIT_COMMON_DIR' ? path.join(dir, '.git') : path.dirname(dir);
        for (let i = 0; i < 3; i++) assert.equal((await getGitStatus(dir))?.branch, 'main');
        assert.equal(await starts(), 3);
      });
    });
  });
}

test('a missing, corrupt, empty, or wrongly shaped cache file falls back to git status', { skip }, async () => {
  await withCountedGit(async ({ cache, starts, reset }) => {
    await withRepo(async ({ dir }) => {
      const expected = await getGitStatus(dir);
      const entries = await readdir(path.join(cache, 'himmel'));
      assert.equal(entries.filter((name) => !name.endsWith('.tmp')).length, 1, 'one cache file per worktree');
      const file = path.join(cache, 'himmel', entries[0]);
      const original = await readFile(file, 'utf8');

      for (const damaged of ['', '{"v":2,"key":', 'not json', '[]', 'null', JSON.stringify({ ...JSON.parse(original), answers: { 'git.status': { stdout: 7 } } }), original.slice(0, original.length >> 1)]) {
        await writeFile(file, damaged);
        await reset();
        assert.deepEqual(await getGitStatus(dir), expected);
        assert.equal(await starts(), 1, `a cache file holding ${JSON.stringify(damaged.slice(0, 20))} runs git status`);
        await reset();
        assert.deepEqual(await getGitStatus(dir), expected);
        assert.equal(await starts(), 0);
      }

      await rm(file);
      await reset();
      assert.deepEqual(await getGitStatus(dir), expected);
      assert.equal(await starts(), 1);
    });
  });
});

test('an unwritable cache location never fails the redraw', { skip }, async () => {
  await withCountedGit(async ({ root, starts }) => {
    await withRepo(async ({ dir }) => {
      const blocker = path.join(root, 'blocker');
      await writeFile(blocker, 'x');
      process.env.XDG_CACHE_HOME = blocker;
      assert.equal((await getGitStatus(dir))?.branch, 'main');
      assert.equal((await getGitStatus(dir))?.branch, 'main');
      assert.equal(await starts(), 2);
    });
  });
});

test('old cache files of long-gone worktrees are removed', { skip }, async () => {
  await withCountedGit(async ({ cache }) => {
    await withRepo(async ({ dir }) => {
      const stale = path.join(cache, 'himmel', 'claude-hud-git-stale.json');
      await mkdir(path.dirname(stale), { recursive: true });
      await writeFile(stale, '{}');
      const old = new Date(Date.now() - 30 * 86_400_000);
      await utimes(stale, old, old);
      await getGitStatus(dir);
      const names = await readdir(path.join(cache, 'himmel'));
      assert.equal(names.includes('claude-hud-git-stale.json'), false);
      assert.equal(names.length, 1);
    });
  });
});

test('CPU time of one redraw on a 7,000-file worktree, cold and warm (informational)', { skip, timeout: 120_000 }, async () => {
  await withCountedGit(async ({ cache }) => {
    await withRepo(async ({ dir, git }) => {
      for (let d = 0; d < 70; d++) {
        const sub = path.join(dir, `d${d}`);
        await mkdir(sub);
        for (let f = 0; f < 100; f++) await writeFile(path.join(sub, `f${f}.txt`), `${d} ${f}\n`);
      }
      git('add', '.');
      git('commit', '-q', '-m', 'seven thousand files');
      await writeFile(path.join(dir, 'd0', 'f0.txt'), 'changed\n');

      const redraw = (call) => {
        const script = call ? redrawScript(dir, { lineDiffs: true }) : '';
        const run = spawnSync(BASH_BIN, ['-c', 'TIMEFORMAT="%U %S"; time node --input-type=module -e "$0"', script], {
          encoding: 'utf8',
          env: { ...process.env, LC_ALL: 'C', PATH: process.env.PATH.split(path.delimiter).slice(1).join(path.delimiter), XDG_CACHE_HOME: cache },
        });
        assert.equal(run.status, 0, run.stderr);
        const [user, system] = run.stderr.trim().split('\n').pop().split(' ').map(Number);
        return (user + system).toFixed(2);
      };
      const baseline = redraw(false);
      const first = redraw(true);
      const second = redraw(true);
      console.log(`# CPU-seconds per redraw, 7,000 files: node start only ${baseline}, first redraw ${first}, next redraw ${second}`);
    });
  });
});
