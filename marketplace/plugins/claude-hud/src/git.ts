import { createHash, randomBytes } from 'node:crypto';
import { mkdirSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, statSync, unlinkSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import path from 'node:path';
import { createDebug } from './debug.js';
import { GitTimeoutError, runGit } from './git-runner.js';

const debug = createDebug('git');

export interface LineDiff {
  added: number;
  deleted: number;
}

export interface TrackedFile {
  basename: string;
  fullPath: string;
  type: 'modified' | 'added' | 'deleted';
  lineDiff?: LineDiff;
}

export interface FileStats {
  modified: number;
  added: number;
  deleted: number;
  untracked: number;
  trackedFiles: TrackedFile[];
}

export interface GitStatus {
  branch: string;
  isDirty: boolean;
  ahead: number;
  behind: number;
  fileStats?: FileStats;
  lineDiff?: LineDiff;
  branchUrl?: string;
  /** Which VCS produced this status. Omitted (undefined) means 'git'. */
  vcs?: 'git' | 'jj';
  /** jj-native: true when the working-copy commit has an unresolved conflict. */
  conflict?: boolean;
}

/** The `workspace.repo` identity Claude Code parses from the origin remote. */
export interface GitRepoIdentity {
  host?: string;
  owner?: string;
  name?: string;
}

export interface GitStatusOptions {
  lineDiffs?: boolean;
  repo?: GitRepoIdentity | null;
  /** How long a cached status is served when HEAD and the index are unchanged. 0 turns the cache off. */
  refreshMs?: number;
}

const REFRESH_MS = 5000;
const CACHE_VERSION = 1;
const CACHE_PREFIX = 'claude-hud-git-';
const CACHE_KEEP_MS = 7 * 24 * 60 * 60 * 1000;
const UNCACHEABLE_ENV = ['GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE', 'GIT_COMMON_DIR', 'GIT_CEILING_DIRECTORIES'];

type CachedStatus = Omit<GitStatus, 'branchUrl'>;

interface GitLocation {
  root: string;
  gitDir: string;
  commonDir: string;
}

function readPlainFile(file: string): string {
  if (!statSync(file).isFile()) throw new Error(`${file} is not a regular file`);
  return readFileSync(file, 'utf8');
}

function locateGit(cwd: string): GitLocation | null {
  let dir = realpathSync(cwd);
  for (;;) {
    const dotGit = path.join(dir, '.git');
    let entry: ReturnType<typeof statSync> | null = null;
    try {
      entry = statSync(dotGit);
    } catch {
    }
    if (entry?.isDirectory()) return { root: dir, gitDir: dotGit, commonDir: dotGit };
    if (entry?.isFile()) {
      const target = /^gitdir: (.+)$/m.exec(readPlainFile(dotGit))?.[1];
      if (!target) return null;
      const gitDir = path.resolve(dir, target.trim());
      let commonDir = gitDir;
      try {
        commonDir = path.resolve(gitDir, readPlainFile(path.join(gitDir, 'commondir')).trim());
      } catch {
      }
      return { root: dir, gitDir, commonDir };
    }
    const parent = path.dirname(dir);
    if (parent === dir) return null;
    dir = parent;
  }
}

function fileStamp(file: string): string {
  try {
    const { mtimeNs, size } = statSync(file, { bigint: true });
    return `${mtimeNs}:${size}`;
  } catch {
    return 'none';
  }
}

function stateKey(location: GitLocation, lineDiffs: boolean): string {
  const head = readPlainFile(path.join(location.gitDir, 'HEAD')).trim();
  const ref = /^ref: (.+)$/.exec(head)?.[1];
  let commit = '';
  if (ref) {
    for (const dir of [location.commonDir, location.gitDir]) {
      try {
        commit = readPlainFile(path.join(dir, ref)).trim();
        break;
      } catch {
      }
    }
  }
  return [CACHE_VERSION, lineDiffs ? 'diffs' : 'plain', head, commit, fileStamp(path.join(location.gitDir, 'index')), fileStamp(path.join(location.commonDir, 'packed-refs'))].join('\n');
}

function isCachedStatus(value: unknown): value is CachedStatus {
  if (typeof value !== 'object' || value === null) return false;
  const status = value as Record<string, unknown>;
  const stats = status.fileStats as Record<string, unknown> | undefined;
  return typeof status.branch === 'string'
    && typeof status.isDirty === 'boolean'
    && typeof status.ahead === 'number'
    && typeof status.behind === 'number'
    && (stats === undefined || (typeof stats === 'object' && stats !== null && Array.isArray(stats.trackedFiles)))
    && (status.lineDiff === undefined || (typeof status.lineDiff === 'object' && status.lineDiff !== null));
}

function cacheDirectory(): string {
  const base = process.env.XDG_CACHE_HOME;
  return path.join(base && path.isAbsolute(base) ? base : path.join(homedir(), '.cache'), 'himmel');
}

function pruneCache(dir: string): void {
  for (const name of readdirSync(dir)) {
    if (!name.startsWith(CACHE_PREFIX)) continue;
    try {
      const file = path.join(dir, name);
      if (Date.now() - statSync(file).mtimeMs > CACHE_KEEP_MS) unlinkSync(file);
    } catch {
    }
  }
}

interface StatusCache {
  read(): CachedStatus | null;
  write(status: GitStatus): void;
}

function openStatusCache(cwd: string, options: GitStatusOptions): StatusCache | null {
  const refreshMs = options.refreshMs ?? REFRESH_MS;
  if (refreshMs <= 0 || UNCACHEABLE_ENV.some((name) => process.env[name])) return null;
  let file: string;
  let key: string;
  try {
    const location = locateGit(cwd);
    if (!location) return null;
    key = stateKey(location, options.lineDiffs === true);
    file = path.join(cacheDirectory(), `${CACHE_PREFIX}${createHash('sha256').update(location.root).digest('hex').slice(0, 32)}.json`);
  } catch (err) {
    debug('git status cache unavailable:', err instanceof Error ? err.message : err);
    return null;
  }
  return {
    read() {
      try {
        const entry = JSON.parse(readFileSync(file, 'utf8'));
        const age = Date.now() - entry.at;
        return entry.v === CACHE_VERSION && entry.key === key && age >= 0 && age < refreshMs && isCachedStatus(entry.status)
          ? entry.status
          : null;
      } catch {
        return null;
      }
    },
    write(status) {
      const { branchUrl: _branchUrl, ...cached } = status;
      const temp = `${file}.${process.pid}.${randomBytes(4).toString('hex')}.tmp`;
      try {
        mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
        writeFileSync(temp, JSON.stringify({ v: CACHE_VERSION, key, at: Date.now(), status: cached }), { mode: 0o600 });
        renameSync(temp, file);
        pruneCache(path.dirname(file));
      } catch (err) {
        debug('git status cache write failed:', err instanceof Error ? err.message : err);
        try {
          rmSync(temp, { force: true });
        } catch {
        }
      }
    },
  };
}

const QUIET = ['-c', 'core.quotePath=false', '--no-optional-locks'];

/**
 * A repository's own config is as untrusted as its files, and git runs commands it names:
 * core.fsmonitor on every status, and filter drivers whenever it hashes a changed file. Both
 * are turned off for drivers that don't come from the user's global or system config, so
 * git-lfs keeps working. A driver name git can't take back in `-c` makes git refuse to run.
 * Callers also pass --ignore-submodules=dirty, since git inside a submodule reads its config.
 */
async function untrustedConfigOverrides(cwd: string): Promise<string[]> {
  const overrides = ['-c', 'core.fsmonitor=false'];
  let listed: string;
  try {
    listed = await runGit(cwd, ['config', '--show-scope', '-z', '--get-regexp', '^filter\\.'], 1000);
  } catch {
    return overrides; // exits 1 when no filter is configured
  }
  const drivers = new Set<string>();
  const fields = listed.split('\0');
  for (let i = 0; i + 1 < fields.length; i += 2) {
    const [scope, entry] = [fields[i], fields[i + 1]];
    if (scope === 'global' || scope === 'system') continue;
    const key = entry.split('\n', 1)[0];
    const name = key.slice('filter.'.length, key.lastIndexOf('.'));
    if (name) drivers.add(name);
  }
  for (const name of drivers) {
    overrides.push('-c', `filter.${name}.clean=`, '-c', `filter.${name}.process=`, '-c', `filter.${name}.required=false`);
  }
  return overrides;
}

export async function getGitStatus(cwd?: string, options: GitStatusOptions = {}): Promise<GitStatus | null> {
  if (!cwd) return null;

  const cache = openStatusCache(cwd, options);
  const hit = cache?.read();
  if (hit) {
    const { branch, isDirty, ahead, behind, ...rest } = hit;
    return { branch, isDirty, ahead, behind, ...rest, branchUrl: githubRefUrl(options.repo, branch) };
  }
  return queryGitStatus(cwd, options, cache?.write);
}

async function queryGitStatus(
  cwd: string,
  options: GitStatusOptions,
  store: ((status: GitStatus) => void) | undefined,
): Promise<GitStatus | null> {
  const safe = [...QUIET, ...await untrustedConfigOverrides(cwd)];
  let output: string;
  try {
    output = await runGit(cwd, [...safe, 'status', '--porcelain=v2', '--branch', '-z', '--ignore-submodules=dirty'], 1000);
  } catch (err) {
    debug('git status failed:', err instanceof Error ? err.message : err);
    return err instanceof GitTimeoutError ? getBranchOnly(cwd, options.repo) : null;
  }

  const parsed = parseStatus(output);
  const branch = parsed.head ?? await describeDetachedHead(cwd, parsed.oid);
  if (!branch) return null;

  const status: GitStatus = {
    branch,
    isDirty: parsed.dirty,
    ahead: parsed.ahead,
    behind: parsed.behind,
    branchUrl: githubRefUrl(options.repo, branch),
  };
  if (!parsed.dirty) {
    store?.(status);
    return status;
  }

  status.fileStats = parsed.fileStats;
  let complete = true;
  if (options.lineDiffs) {
    try {
      // diff-index, not diff: porcelain diff refreshes stale stat data into .git/index whatever
      // --no-optional-locks says, and a timeout mid-write leaves .git/index.lock behind.
      // -M keeps the rename detection diff turns on by default.
      const diffs = parseNumstat(await runGit(cwd, [...safe, 'diff-index', '-M', '--numstat', '-z', '--ignore-submodules=dirty', 'HEAD'], 2000));
      status.lineDiff = { added: 0, deleted: 0 };
      for (const diff of diffs.values()) {
        status.lineDiff.added += diff.added;
        status.lineDiff.deleted += diff.deleted;
      }
      for (const file of parsed.fileStats.trackedFiles) {
        const diff = diffs.get(file.fullPath);
        if (diff) file.lineDiff = diff;
      }
    } catch (err) {
      debug('git diff-index --numstat failed:', err instanceof Error ? err.message : err);
      complete = false;
    }
  }
  if (complete) store?.(status);
  return status;
}

// A status that timed out in a large repo still leaves the branch worth showing.
async function getBranchOnly(cwd: string, repo: GitRepoIdentity | null | undefined): Promise<GitStatus | null> {
  try {
    const branch = (await runGit(cwd, ['rev-parse', '--abbrev-ref', 'HEAD'], 1000)).trim();
    if (!branch || branch === 'HEAD') return null;
    return { branch, isDirty: false, ahead: 0, behind: 0, branchUrl: githubRefUrl(repo, branch) };
  } catch {
    return null;
  }
}

async function describeDetachedHead(cwd: string, oid: string | null): Promise<string | null> {
  try {
    const tag = (await runGit(cwd, ['describe', '--tags', '--exact-match', 'HEAD'], 1000)).trim();
    if (tag) return tag;
  } catch {
    // Untagged commit.
  }
  return oid && /^[0-9a-f]{7,}$/.test(oid) ? `detached:${oid.slice(0, 7)}` : null;
}

const GITHUB_NAME = /^[A-Za-z0-9_.-]+$/;

function githubRefUrl(repo: GitRepoIdentity | null | undefined, ref: string): string | undefined {
  if (repo?.host !== 'github.com' || !GITHUB_NAME.test(repo.owner ?? '') || !GITHUB_NAME.test(repo.name ?? '')) {
    return undefined;
  }
  const base = `https://github.com/${repo.owner}/${repo.name}`;
  const sha = /^detached:([0-9a-f]+)$/.exec(ref)?.[1];
  return sha ? `${base}/commit/${sha}` : `${base}/tree/${ref.split('/').map(encodeURIComponent).join('/')}`;
}

interface ParsedStatus {
  oid: string | null;
  head: string | null;
  ahead: number;
  behind: number;
  dirty: boolean;
  fileStats: FileStats;
}

// Fields before the path in `git status --porcelain=v2` records, by record type.
const PATH_FIELD: Record<string, number> = { '1': 8, '2': 9, u: 10 };

export function parseStatus(output: string): ParsedStatus {
  const parsed: ParsedStatus = {
    oid: null,
    head: null,
    ahead: 0,
    behind: 0,
    dirty: false,
    fileStats: { modified: 0, added: 0, deleted: 0, untracked: 0, trackedFiles: [] },
  };
  const stats = parsed.fileStats;
  const records = output.split('\0');

  for (let i = 0; i < records.length; i++) {
    const record = records[i];
    if (record.startsWith('# branch.oid ')) {
      parsed.oid = record.slice('# branch.oid '.length);
    } else if (record.startsWith('# branch.head ')) {
      const head = record.slice('# branch.head '.length);
      parsed.head = head === '(detached)' ? null : head;
    } else if (record.startsWith('# branch.ab ')) {
      const match = /^\+(\d+) -(\d+)$/.exec(record.slice('# branch.ab '.length));
      if (match) {
        parsed.ahead = Number(match[1]);
        parsed.behind = Number(match[2]);
      }
    } else if (record.startsWith('? ')) {
      parsed.dirty = true;
      stats.untracked++;
    } else if (record[1] === ' ' && record[0] in PATH_FIELD) {
      parsed.dirty = true;
      const fullPath = pathAfterFields(record, PATH_FIELD[record[0]]);
      if (record[0] === '2') i++; // A rename or copy is followed by its original path.
      const type = classify(record[2], record[3]);
      if (!type) continue;
      stats[type]++;
      stats.trackedFiles.push({ basename: fullPath.split('/').pop() ?? fullPath, fullPath, type });
    }
  }
  return parsed;
}

function pathAfterFields(record: string, fields: number): string {
  let index = 0;
  for (let field = 0; field < fields; field++) index = record.indexOf(' ', index) + 1;
  return record.slice(index);
}

// Index (x) and worktree (y) status letters. Renames, copies, and UU conflicts count as modified.
function classify(x: string, y: string): TrackedFile['type'] | null {
  if (x === 'A' || (x === 'U' && y === 'A')) return 'added';
  if (x === 'D' || y === 'D') return 'deleted';
  if (x === 'M' || y === 'M' || x === 'R' || x === 'C' || x === 'U') return 'modified';
  return null;
}

// `git diff --numstat -z`: "added\tdeleted\tpath", or for a rename an empty
// path followed by the old and new paths as separate records.
export function parseNumstat(output: string): Map<string, LineDiff> {
  const diffs = new Map<string, LineDiff>();
  const records = output.split('\0');
  for (let i = 0; i < records.length; i++) {
    const record = records[i];
    const first = record.indexOf('\t');
    const second = record.indexOf('\t', first + 1);
    if (first === -1 || second === -1) continue;
    let filePath = record.slice(second + 1);
    if (filePath === '') {
      filePath = records[i + 2] ?? '';
      i += 2;
    }
    const added = Number.parseInt(record.slice(0, first), 10);
    const deleted = Number.parseInt(record.slice(first + 1, second), 10);
    if (Number.isNaN(added) || Number.isNaN(deleted)) continue; // binary file
    diffs.set(filePath, { added, deleted });
  }
  return diffs;
}
