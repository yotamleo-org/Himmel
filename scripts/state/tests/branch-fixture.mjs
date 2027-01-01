// Made-up branches for the Status page: the seeded "populated" database, a made-up repository, and one first fill by the real tree-rows writer.
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { openWriter, transact } from '../db.mjs';
import { seedStatusDb } from './status-fixture.mjs';

const TREE_ROWS = new URL('../tree-rows.mjs', import.meta.url);

export const BRANCHES = [
  ['docs/old-note', 12, 'underway'],
  ['feat/proj-3-repeat', 9, 'underway'],
  ['fix/proj-4-escape', 7, 'underway'],
  ['feat/proj-5-import', 5, 'underway'],
  ['fix/proj-6-mail', 4, 'underway'],
  ['feat/proj-9-week', 3, 'underway'],
  ['feat/proj-11-speed', 2, 'underway'],
  ['feat/proj-1-month', 8, 'approved', '', 'thread-month'],
  ['proj-2-review', 1, 'pr', '12', 'thread-review'],
  ['fix/proj-7-print', 6, 'built'],
];

/** Steps recorded at the newest head: branch, ticket, pull request or 0, step, hours ago. */
const STEPS = [['proj-2-review', 'PROJ-2', 12, 'judge', 5], ['feat/proj-1-month', 'PROJ-1', 0, 'reviewed', 3]];

export function seedBranches(scratch, { fill = true, now = new Date() } = {}) {
  const seeded = seedStatusDb(scratch, { now });
  const repo = path.join(scratch, 'branch-repo'), hub = path.join(scratch, 'branch-hub.git');
  const env = { ...Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_'))), ...seeded.env, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1', JIRA_PROJECT_KEY: 'PROJ' };
  const git = (args, date) => execFileSync('git', ['-C', repo, '-c', 'user.name=seed', '-c', 'user.email=seed@example.com', '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=.none', ...args],
    { env: date ? { ...env, GIT_COMMITTER_DATE: date, GIT_AUTHOR_DATE: date } : env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  execFileSync('git', ['init', '-q', '-b', 'main', repo], { env, stdio: 'ignore' });
  execFileSync('git', ['init', '-q', '--bare', hub], { env, stdio: 'ignore' });
  git(['commit', '-q', '--allow-empty', '-m', 'one']);
  git(['remote', 'add', 'origin', 'https://github.com/o/n']);
  git(['config', `url.${hub}.insteadOf`, 'https://github.com/o/n']);
  git(['branch', 'already-on-main']);
  const lines = BRANCHES.map(([name, days, state, pr = '', owner]) => {
    git(['checkout', '-q', '-b', name, 'main']);
    git(['commit', '-q', '--allow-empty', '-m', name], new Date(now.getTime() - days * 86_400_000 - 3_600_000).toISOString());
    const head = git(['rev-parse', 'HEAD']);
    git(['checkout', '-q', 'main']);
    if (owner) {
      const dir = path.join(scratch, `tree-${owner}`);
      git(['worktree', 'add', '-q', dir, name]);
      fs.writeFileSync(path.join(git(['-C', dir, 'rev-parse', '--absolute-git-dir']), 'himmel-owner'), `made 2026-01-01T00:00:00Z\nthread ${owner}\nsession unknown\n`);
    }
    return [name, head, state, '', '', '', pr].join('\t');
  });
  if (fill) {
    const seed = path.join(scratch, 'branch-seed.tsv');
    fs.writeFileSync(seed, `${lines.join('\n')}\n`);
    const fillIt = `import { readSeed, sync } from ${JSON.stringify(TREE_ROWS.href)}; sync({ repo: ${JSON.stringify(repo)}, seed: readSeed(${JSON.stringify(seed)}), key: 'PROJ', scan: () => {} });`;
    execFileSync('node', ['--input-type=module', '-e', fillIt], { env, stdio: ['ignore', 'ignore', 'inherit'] });
    const db = openWriter(seeded.dbPath);
    transact(db, (tx) => {
      for (const [name, key, number, step, hours] of STEPS) tx.append({ ts: new Date(now.getTime() - hours * 3_600_000).toISOString(), kind: 'pr.go_step', subject: key, actor: 'seed', actor_role: 'ingest', trust: 'claim', source: 'branch-fixture', pid: 1, host: 'h', body: { number, head_sha: git(['rev-parse', name]), step } });
    }, { fence: { generation: 1, run: 'seed-run' } });
    db.close();
  }
  return seeded;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) process.stdout.write(JSON.stringify(seedBranches(process.argv[2])));
