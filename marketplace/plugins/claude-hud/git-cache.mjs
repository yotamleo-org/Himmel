// himmel delta: keeps git's answers for a worktree, so redraws with the same HEAD and index don't
// start git again. Unstaged and untracked changes touch neither, so an answer is used for 5 seconds.
// Loaded by collector.mjs, never by logic, which can't reach the cache files.
import { createHash, randomBytes } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const REFRESH_MS = 5000;
const CACHE_VERSION = 2;
const CACHE_PREFIX = 'claude-hud-git-';
const CACHE_KEEP_MS = 7 * 24 * 60 * 60 * 1000;
const UNCACHEABLE_ENV = ['GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE', 'GIT_COMMON_DIR', 'GIT_CEILING_DIRECTORIES'];

// A pipe in place of a file would block the redraw.
function readPlainFile(file) {
  if (!fs.statSync(file).isFile()) throw new Error(`${file} is not a regular file`);
  return fs.readFileSync(file, 'utf8');
}

function readOr(file, fallback) {
  try {
    return readPlainFile(file).trim();
  } catch {
    return fallback;
  }
}

function locateGit(cwd) {
  for (let dir = fs.realpathSync(cwd); ; dir = path.dirname(dir)) {
    const dotGit = path.join(dir, '.git');
    const entry = fs.statSync(dotGit, { throwIfNoEntry: false });
    if (entry?.isDirectory()) return { root: dir, gitDir: dotGit, commonDir: dotGit };
    if (entry?.isFile()) {
      const target = /^gitdir: (.+)$/m.exec(readPlainFile(dotGit))?.[1];
      if (!target) return null;
      const gitDir = path.resolve(dir, target.trim());
      return { root: dir, gitDir, commonDir: path.resolve(gitDir, readOr(path.join(gitDir, 'commondir'), '.')) };
    }
    if (path.dirname(dir) === dir) return null;
  }
}

function fileStamp(file) {
  const stat = fs.statSync(file, { bigint: true, throwIfNoEntry: false });
  return stat ? `${stat.mtimeNs}:${stat.size}` : 'none';
}

function stateKey({ gitDir, commonDir }) {
  const head = readPlainFile(path.join(gitDir, 'HEAD')).trim();
  const ref = /^ref: (.+)$/.exec(head)?.[1];
  const commit = ref ? readOr(path.join(commonDir, ref), null) ?? readOr(path.join(gitDir, ref), '') : '';
  return [head, commit, fileStamp(path.join(gitDir, 'index')), fileStamp(path.join(commonDir, 'packed-refs'))].join('\n');
}

const isAnswer = (value) => typeof value?.stdout === 'string' || value?.error === 'failed';

function readEntry(file, key) {
  try {
    const { v, key: savedKey, at, answers } = JSON.parse(fs.readFileSync(file, 'utf8'));
    const age = Date.now() - at;
    return v === CACHE_VERSION && savedKey === key && age >= 0 && age < REFRESH_MS && isAnswer(answers?.['git.status']) ? { at, answers } : null;
  } catch {
    return null;
  }
}

function writeEntry(file, entry) {
  const dir = path.dirname(file);
  const temp = `${file}.${process.pid}.${randomBytes(4).toString('hex')}.tmp`;
  try {
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    fs.writeFileSync(temp, JSON.stringify(entry), { mode: 0o600 });
    fs.renameSync(temp, file);
    for (const name of fs.readdirSync(dir)) {
      if (!name.startsWith(CACHE_PREFIX)) continue;
      const stat = fs.statSync(path.join(dir, name), { throwIfNoEntry: false });
      if (stat && Date.now() - stat.mtimeMs > CACHE_KEEP_MS) fs.rmSync(path.join(dir, name), { force: true });
    }
  } catch {
    try { fs.rmSync(temp, { force: true }); } catch { /* the cache location is not usable */ }
  }
}

/**
 * The answers kept for the worktree `cwd` is in, or null when they can't be kept. Opened before git
 * runs, so a change git races with makes the next redraw ask again.
 */
export function openGitCache(cwd) {
  if (UNCACHEABLE_ENV.some((name) => process.env[name])) return null;
  let file;
  let key;
  try {
    const location = locateGit(cwd);
    if (!location) return null;
    key = stateKey(location);
    const base = process.env.XDG_CACHE_HOME;
    const name = createHash('sha256').update(location.root).digest('hex').slice(0, 32);
    file = path.join(base && path.isAbsolute(base) ? base : path.join(os.homedir(), '.cache'), 'himmel', `${CACHE_PREFIX}${name}.json`);
  } catch {
    return null;
  }
  let entry = readEntry(file, key);
  return {
    get(probe) {
      const answer = entry?.answers[probe];
      return isAnswer(answer) ? answer : null;
    },
    /** Adds one answer. The record keeps the age of its status, so a later answer never makes it look newer. */
    put(probe, answer) {
      entry = probe === 'git.status' || !entry ? { at: Date.now(), answers: { [probe]: answer } } : { at: entry.at, answers: { ...entry.answers, [probe]: answer } };
      if (entry.answers['git.status']) writeEntry(file, { v: CACHE_VERSION, key, ...entry });
    },
  };
}
