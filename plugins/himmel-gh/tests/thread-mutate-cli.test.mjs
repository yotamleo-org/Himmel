import { describe, it, expect, beforeEach } from 'vitest';
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { writeThreadCache } from '../lib/thread-cache.mjs';
import { expandPrefix } from '../lib/thread-prefix.mjs';

const REPLY_CLI = join(import.meta.dirname, '..', 'lib', 'thread-reply-cli.mjs');
const RESOLVE_CLI = join(import.meta.dirname, '..', 'lib', 'thread-resolve-action-cli.mjs');

let dir;
let cacheRoot;

function seedCache(owner, repo, number, nodes) {
  const data = writeThreadCache(cacheRoot, owner, repo, number, nodes);
  return Object.keys(data.threads);
}

function cacheEnv(extra = {}) {
  return { ...process.env, XDG_CACHE_HOME: dir, HOME: dir, ...extra };
}

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'himmel-gh-mutate-'));
  cacheRoot = join(dir, 'himmel-cli');
  mkdirSync(cacheRoot, { recursive: true });
});

describe('expandPrefix (shared helper)', () => {
  it('returns ok + id for a unique prefix', () => {
    const [prefix] = seedCache('o', 'r', 1, [{ id: 'PRRT_a', path: 'a', line: 1, isResolved: false }]);
    const saved = process.env.XDG_CACHE_HOME;
    process.env.XDG_CACHE_HOME = dir;
    try {
      const res = expandPrefix({ owner: 'o', repo: 'r', number: 1, prefix });
      expect(res).toEqual({ ok: true, id: 'PRRT_a' });
    } finally {
      process.env.XDG_CACHE_HOME = saved;
    }
  });

  it('returns no-match for an unknown prefix', () => {
    seedCache('o', 'r', 1, [{ id: 'PRRT_a', path: 'a', line: 1, isResolved: false }]);
    const saved = process.env.XDG_CACHE_HOME;
    process.env.XDG_CACHE_HOME = dir;
    try {
      const res = expandPrefix({ owner: 'o', repo: 'r', number: 1, prefix: 'ffffff' });
      expect(res.ok).toBe(false);
      expect(res.message).toMatch(/no-match/);
    } finally {
      process.env.XDG_CACHE_HOME = saved;
    }
  });

  it('returns ambiguous when a short prefix matches multiple threads', () => {
    const nodes = Array.from({ length: 40 }, (_, i) => ({
      id: `T${i}`,
      path: 'a',
      line: 1,
      isResolved: false,
    }));
    const keys = seedCache('o', 'r', 2, nodes);
    const byFirst = {};
    for (const k of keys) (byFirst[k[0]] ??= []).push(k);
    const shared = Object.values(byFirst).find((g) => g.length >= 2);
    expect(shared).toBeDefined();
    const short = shared[0][0];
    const saved = process.env.XDG_CACHE_HOME;
    process.env.XDG_CACHE_HOME = dir;
    try {
      const res = expandPrefix({ owner: 'o', repo: 'r', number: 2, prefix: short });
      expect(res.ok).toBe(false);
      expect(res.message).toMatch(/ambiguous/);
    } finally {
      process.env.XDG_CACHE_HOME = saved;
    }
  });
});

describe('thread-reply-cli / thread-resolve-action-cli — no-cache', () => {
  it('reply CLI exits 1 with no-cache when the prefix cache is absent', () => {
    const res = spawnSync(
      process.execPath,
      [REPLY_CLI, '--owner', 'o', '--repo', 'r', '--number', '9', '--prefix', 'abc123', '--body', 'hi'],
      { env: cacheEnv(), cwd: dir, encoding: 'utf8' },
    );
    expect(res.status).toBe(1);
    expect(res.stderr).toMatch(/no-cache/);
  });

  it('resolve CLI exits 1 with no-cache when the prefix cache is absent', () => {
    const res = spawnSync(
      process.execPath,
      [RESOLVE_CLI, '--owner', 'o', '--repo', 'r', '--number', '9', '--prefix', 'abc123', '--reason', 'fixed abc1234'],
      { env: cacheEnv(), cwd: dir, encoding: 'utf8' },
    );
    expect(res.status).toBe(1);
    expect(res.stderr).toMatch(/no-cache/);
  });
});

describe('thread-resolve-action-cli — mandatory reason', () => {
  let log;
  function writeFakeGh({ failReply = false, prNumber = 9, prOwner = 'o', prRepo = 'r' } = {}) {
    const bin = join(dir, 'bin');
    mkdirSync(bin, { recursive: true });
    log = join(dir, 'gh.log');
    const onReply = failReply ? "echo 'reply refused' >&2; exit 1" : "echo '{}'";
    const pr = `{"data":{"node":{"pullRequest":{"number":${prNumber},"repository":{"name":"${prRepo}","owner":{"login":"${prOwner}"}}}}}}`;
    writeFileSync(
      join(bin, 'gh'),
      `#!/bin/sh\nprintf '%s\\n' "$*" >> '${log}'\ncase "$*" in *thread-pr.gql*) echo '${pr}' ;; *reply-thread.gql*) ${onReply} ;; *) echo '{}' ;; esac\n`,
      { mode: 0o755 },
    );
    return cacheEnv({ PATH: `${bin}:${process.env.PATH}` });
  }
  function calls() {
    try {
      return readFileSync(log, 'utf8').trim().split('\n').filter(Boolean);
    } catch {
      return [];
    }
  }
  function run(extra, env) {
    return spawnSync(
      process.execPath,
      [RESOLVE_CLI, '--owner', 'o', '--repo', 'r', '--number', '9', '--thread-id', 'PRRT_x', ...extra],
      { env, cwd: dir, encoding: 'utf8' },
    );
  }

  it('refuses a resolve with no --reason: exit 2, no gh call', () => {
    const res = run([], writeFakeGh());
    expect(res.status).toBe(2);
    expect(res.stderr).toMatch(/--reason/);
    expect(calls()).toEqual([]);
  });

  it.each(['fixed', 'fixed xyz', 'followup 123', 'followup', 'rejected', 'rejected  ', 'done'])(
    'refuses a malformed reason %j: exit 2, no gh call',
    (reason) => {
      const res = run(['--reason', reason], writeFakeGh());
      expect(res.status).toBe(2);
      expect(res.stderr).toMatch(/reason must be/);
      expect(calls()).toEqual([]);
    },
  );

  it.each([
    ['fixed 0d4ad5b8', 'Fixed at 0d4ad5b8.'],
    ['followup ACME-6394', 'Follow-up: ACME-6394.'],
    ['rejected the guard already covers it', 'Rejected: the guard already covers it.'],
  ])('reason %j posts reply %j, then resolves', (reason, body) => {
    const res = run(['--reason', reason], writeFakeGh());
    expect(res.status).toBe(0);
    expect(res.stdout).toMatch(/resolved: ok/);
    const c = calls();
    expect(c.length).toBeGreaterThanOrEqual(3);
    expect(c[0]).toMatch(/thread-pr\.gql/);
    expect(c[1]).toMatch(/reply-thread\.gql/);
    expect(c[1]).toContain(`body=${body}`);
    expect(c[1]).toContain('threadId=PRRT_x');
    expect(c[2]).toMatch(/resolve-thread\.gql/);
    expect(c.length).toBeGreaterThanOrEqual(4);
    expect(c.slice(3).every((l) => /^pr view 9 --repo o\/r --json headRefOid/.test(l))).toBe(true);
  });

  it('does not resolve when the reply fails', () => {
    const res = run(['--reason', 'fixed 0d4ad5b8'], writeFakeGh({ failReply: true }));
    expect(res.status).not.toBe(0);
    expect(res.stderr).toMatch(/reply refused/);
    const c = calls();
    expect(c).toHaveLength(2);
    expect(c[1]).toMatch(/reply-thread\.gql/);
  });

  it('refuses a thread id that sits on another PR: exit 2, no reply, no resolve', () => {
    const res = run(['--reason', 'fixed 0d4ad5b8'], writeFakeGh({ prNumber: 8 }));
    expect(res.status).toBe(2);
    expect(res.stderr).toMatch(/is not on o\/r#9/);
    const c = calls();
    expect(c).toHaveLength(1);
    expect(c[0]).toMatch(/thread-pr\.gql/);
  });

  it.each([
    ['owner', { prOwner: 'other' }],
    ['repo', { prRepo: 'other' }],
  ])('refuses a thread id on a PR with a foreign %s: exit 2, no reply, no resolve', (_what, pr) => {
    const res = run(['--reason', 'fixed 0d4ad5b8'], writeFakeGh(pr));
    expect(res.status).toBe(2);
    expect(res.stderr).toMatch(/is not on o\/r#9/);
    const c = calls();
    expect(c).toHaveLength(1);
    expect(c[0]).toMatch(/thread-pr\.gql/);
  });
});
