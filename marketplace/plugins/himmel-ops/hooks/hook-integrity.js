#!/usr/bin/env node
// Hook-integrity verification for run-hook-with-bash.js.
// Required by BOTH launcher copies — scripts/hooks/ and
// marketplace/plugins/himmel-ops/hooks/ — via a directory-relative
// `require('./hook-integrity.js')`, so each launcher gets the copy that ships
// beside it. The two copies of THIS file are byte-identical and
// test-plugin-hook-bash-wiring.sh proves it.
'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');

function normalize(candidate) {
  return String(candidate || '').replace(/\\/g, '/').replace(/\/+$/, '');
}

function gitBlobSha1(buffer) {
  const header = Buffer.from(`blob ${buffer.length}\0`, 'utf8');
  return crypto.createHash('sha1').update(Buffer.concat([header, buffer])).digest('hex');
}

function hookIntegrityDir() {
  return process.env.HIMMEL_HOOK_INTEGRITY_DIR
    || path.join(os.homedir(), '.claude', 'himmel', 'hook-integrity');
}

const SAFE_SESSION_ID = /^[A-Za-z0-9_-]+$/;

function integrityRecordPath(sessionId) {
  if (!sessionId || !SAFE_SESSION_ID.test(sessionId)) return null;
  return path.join(hookIntegrityDir(), `${sessionId}.json`);
}

function loadIntegrityRecord(sessionId) {
  const file = integrityRecordPath(sessionId);
  if (!file) return null;
  try {
    const parsed = JSON.parse(fs.readFileSync(file, 'utf8'));
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : null;
  } catch (_e) {
    return null;
  }
}

function recordPins(record) {
  return record && typeof record.pins === 'object' && record.pins && !Array.isArray(record.pins)
    ? record.pins
    : null;
}

function nonEmptyString(value) {
  return typeof value === 'string' && value.length > 0;
}

function isV2Record(record) {
  return Boolean(record)
    && nonEmptyString(record.anchor_ref)
    && nonEmptyString(record.anchor)
    && nonEmptyString(record.git_dir);
}

const GIT_TIMEOUT_DEFAULT_MS = 5000;
const GIT_TIMEOUT_CODE = 'HIMMEL_HOOK_INTEGRITY_GIT_TIMEOUT';

function gitTimeoutMs() {
  const raw = Number(process.env.HIMMEL_HOOK_INTEGRITY_GIT_TIMEOUT_MS);
  return Number.isInteger(raw) && raw > 0 ? raw : GIT_TIMEOUT_DEFAULT_MS;
}

function runGit(args, cwd) {
  const budget = gitTimeoutMs();
  const result = spawnSync('git', args, {
    cwd: cwd || undefined,
    encoding: 'utf8',
    env: { ...process.env, GIT_NO_REPLACE_OBJECTS: '1' },
    timeout: budget,
  });
  if (result.error && result.error.code === 'ETIMEDOUT') {
    const err = new Error(`git exceeded the ${budget} ms verification budget`);
    err.himmelCode = GIT_TIMEOUT_CODE;
    throw err;
  }
  if (result.error || typeof result.status !== 'number') return null;
  return { status: result.status, stdout: String(result.stdout || '') };
}

function gitInRecordedRepo(gitDir, args) {
  return runGit([`--git-dir=${gitDir}`, ...args], os.tmpdir());
}

function gitStdout(result) {
  return result && result.status === 0 ? result.stdout.trim() : '';
}

const LOCK_MAX_WAIT_MS = 200;
const LOCK_WAIT_BUDGET_MS = 1000;
const LOCK_POLL_MS = 10;
const LOCK_LEFT_OVER_MS = 5000;

function lockNamespace() {
  return 'posix';
}

function processStartToken(pid) {
  try {
    return fs.readFileSync(`/proc/${pid}/stat`, 'utf8').replace(/^.*\) /, '').split(/\s+/)[19] || '';
  } catch (_e) {
    return '';
  }
}

function sleepMs(ms) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

function parseLockOwner(lockDir) {
  let raw;
  try {
    raw = fs.readFileSync(path.join(lockDir, 'owner'), 'utf8');
  } catch (_e) {
    return null;
  }
  const fields = {};
  for (const line of raw.split('\n')) {
    const match = line.match(/^([a-z_]+)=(.*)$/);
    if (match) fields[match[1]] = match[2];
  }
  const pid = Number(fields.pid);
  if (!Number.isInteger(pid) || pid <= 0) return null;
  if (typeof fields.pid_namespace !== 'string' || !fields.pid_namespace) return null;
  if (typeof fields.start_time !== 'string') return null;
  return { pid, namespace: fields.pid_namespace, startTime: fields.start_time };
}

function removeIfLeftOver(lockDir) {
  try {
    if (Date.now() - fs.statSync(lockDir).mtimeMs < LOCK_LEFT_OVER_MS) return false;
    fs.rmdirSync(lockDir);
    return true;
  } catch (_e) {
    return false;
  }
}

function reclaimIfDead(lockDir) {
  const owner = parseLockOwner(lockDir);
  if (!owner) return removeIfLeftOver(lockDir);
  if (owner.namespace !== lockNamespace()) return false;
  let alive = true;
  try {
    process.kill(owner.pid, 0);
  } catch (e) {
    if (e && e.code === 'ESRCH') alive = false;
  }
  if (alive && owner.startTime) {
    const live = processStartToken(owner.pid);
    if (live && live !== owner.startTime) alive = false;
  }
  if (alive) return false;
  const graveyard = `${lockDir}.dead.${process.pid}.${crypto.randomBytes(4).toString('hex')}`;
  try {
    fs.renameSync(lockDir, graveyard);
  } catch (_e) {
    return false;
  }
  const moved = parseLockOwner(graveyard);
  if (!moved || moved.pid !== owner.pid || moved.namespace !== owner.namespace
      || moved.startTime !== owner.startTime) {
    try {
      fs.renameSync(graveyard, lockDir);
    } catch (_e) { }
    return false;
  }
  try {
    fs.rmSync(graveyard, { recursive: true, force: true });
  } catch (_e) {
  }
  return true;
}

let lockWaitSpent = 0;
function acquireRecordLock(recordPath) {
  const start = Date.now();
  const lockDir = takeRecordLock(recordPath, start + Math.max(LOCK_MAX_WAIT_MS, LOCK_WAIT_BUDGET_MS - lockWaitSpent));
  lockWaitSpent += Date.now() - start;
  return lockDir;
}

function takeRecordLock(recordPath, deadline) {
  const lockDir = `${recordPath}.lock`;
  for (;;) {
    let created = false;
    try {
      fs.mkdirSync(lockDir);
      created = true;
    } catch (e) {
      if (!e || e.code !== 'EEXIST') return null;
    }
    if (created) {
      let owner = null;
      try {
        owner = fs.openSync(path.join(lockDir, 'owner'), 'wx');
      } catch (e) {
        try {
          fs.rmdirSync(lockDir);
        } catch (_e2) { }
        if (!e || (e.code !== 'EEXIST' && e.code !== 'ENOENT')) return null;
      }
      if (owner !== null) {
        try {
          try {
            fs.writeFileSync(
              owner,
              `pid=${process.pid}\npid_namespace=${lockNamespace()}\nstart_time=${processStartToken(process.pid)}\n`,
            );
          } finally {
            fs.closeSync(owner);
          }
          return lockDir;
        } catch (_e) {
          try {
            fs.rmSync(lockDir, { recursive: true, force: true });
          } catch (_e2) { }
          return null;
        }
      }
    }
    if (Date.now() >= deadline) return null;
    if (!reclaimIfDead(lockDir)) sleepMs(LOCK_POLL_MS);
  }
}

function releaseRecordLock(lockDir) {
  try {
    const owner = parseLockOwner(lockDir);
    if (!owner || owner.pid !== process.pid || owner.namespace !== lockNamespace()) return;
    fs.rmSync(lockDir, { recursive: true, force: true });
  } catch (_e) {
  }
}

function persistIntegrityRecord(recordPath, record) {
  const tmp = `${recordPath}.tmp-${process.pid}-${crypto.randomBytes(6).toString('hex')}`;
  fs.writeFileSync(tmp, `${JSON.stringify(record)}\n`, { mode: 0o600 });
  try {
    try {
      fs.chmodSync(recordPath, 0o600);
    } catch (_e) {
    }
    fs.renameSync(tmp, recordPath);
  } catch (e) {
    try {
      fs.unlinkSync(tmp);
    } catch (_e) { }
    throw e;
  }
  try {
    fs.chmodSync(recordPath, 0o400);
  } catch (_e) { }
}

const PUBLISH_ASIDE_SUFFIX = '.old-';

const PUBLISH_WINDOW_DENY = 'publish-window: ';

const AMBIGUOUS_ASIDE = Symbol('ambiguous publish aside');

function publishAsidePath(recordPath) {
  const dir = path.dirname(recordPath);
  const prefix = `${path.basename(recordPath)}${PUBLISH_ASIDE_SUFFIX}`;
  let names;
  try {
    names = fs.readdirSync(dir);
  } catch (_e) {
    return null;
  }
  const asides = names.filter((name) => name.indexOf(prefix) === 0);
  if (asides.length === 1) return path.join(dir, asides[0]);
  return asides.length === 0 ? null : AMBIGUOUS_ASIDE;
}

function loadRecordAcrossPublish(sessionId) {
  const record = loadIntegrityRecord(sessionId);
  if (record) return { record };
  const recordPath = integrityRecordPath(sessionId);
  if (!recordPath) return { record: null };
  const reread = () => ({ record: loadIntegrityRecord(sessionId) });
  if (!fs.existsSync(`${recordPath}.lock`)) return reread();
  const aside = publishAsidePath(recordPath);
  if (aside === AMBIGUOUS_ASIDE) {
    const settled = loadIntegrityRecord(sessionId);
    if (settled) return { record: settled };
    return {
      record: null,
      denyReason: `${PUBLISH_WINDOW_DENY}more than one unresolved publication aside beside ${recordPath}`,
    };
  }
  if (!aside) return reread();
  const deadline = Date.now() + LOCK_MAX_WAIT_MS;
  while (Date.now() < deadline) {
    sleepMs(LOCK_POLL_MS);
    const fresh = loadIntegrityRecord(sessionId);
    if (fresh) return { record: fresh };
  }
  const lockDir = acquireRecordLock(recordPath);
  if (!lockDir) {
    return {
      record: null,
      denyReason: `${PUBLISH_WINDOW_DENY}a record publication is still in flight at ${recordPath}`,
    };
  }
  try {
    if (!fs.existsSync(recordPath)) {
      fs.renameSync(aside, recordPath);
      try {
        fs.chmodSync(recordPath, 0o400);
      } catch (_e) { }
    }
  } catch (_e) {
  } finally {
    releaseRecordLock(lockDir);
  }
  const restored = loadIntegrityRecord(sessionId);
  if (restored) return { record: restored };
  return {
    record: null,
    denyReason: `${PUBLISH_WINDOW_DENY}a record publication left no record at ${recordPath}`,
  };
}

const RECORDER_MARKER_SUFFIX = '.recorder';
const RECORDER_NOTICE_SUFFIX = '.recorder-notified';
const RECORDER_MAX_LIFE_MS = 60 * 1000;
const MISSING_RECORD_DENY = 'missing-record: ';

function recorderState(sessionId) {
  const recordPath = integrityRecordPath(sessionId);
  if (!recordPath) return 'none';
  const marker = recordPath.replace(/\.json$/, RECORDER_MARKER_SUFFIX);
  let state;
  let mtimeMs;
  try {
    state = fs.readFileSync(marker, 'utf8').trim();
    mtimeMs = fs.statSync(marker).mtimeMs;
  } catch (_e) {
    return 'none';
  }
  if (state === 'done') return 'done';
  if (state === 'failed') return 'unvouched';
  return Date.now() - mtimeMs > RECORDER_MAX_LIFE_MS ? 'unvouched' : 'running';
}

function takeUnvouchedNotice(sessionId, scriptPath) {
  const recordPath = integrityRecordPath(sessionId);
  if (!recordPath) return null;
  try {
    fs.writeFileSync(recordPath.replace(/\.json$/, RECORDER_NOTICE_SUFFIX), 'notified\n', { flag: 'wx' });
  } catch (_e) {
    return null;
  }
  return `himmel hook-integrity: NOTICE ${path.basename(scriptPath)} ran UNVERIFIED — record-hook-integrity.sh did not `
    + 'publish a verified integrity record for this session (killed by its timeout, or failed), so nothing '
    + 'vouches for any hook script this session. Start a new session to restore verification, or '
    + 'from another terminal re-run the recorder with this session\'s id: '
    + `printf '{"session_id":"${sessionId}"}' | CLAUDE_PROJECT_DIR=<project> bash <project>/scripts/hooks/record-hook-integrity.sh`;
}

function bootstrapDefaultRef(projectDir) {
  const head = runGit(['-C', projectDir, 'symbolic-ref', '--quiet', '--short', 'refs/remotes/origin/HEAD']);
  const short = gitStdout(head);
  if (short) return short.startsWith('refs/') ? short : `refs/remotes/${short}`;
  for (const ref of ['refs/remotes/origin/main', 'refs/remotes/origin/master']) {
    if (gitStdout(runGit(['-C', projectDir, 'rev-parse', '--verify', '--quiet', ref]))) return ref;
  }
  return null;
}

const RECORDER_REL_PATH = 'scripts/hooks/record-hook-integrity.sh';

function bootstrapAcceptsRecorder(projectDir, relPath, actual) {
  if (relPath !== RECORDER_REL_PATH) return false;
  const ref = bootstrapDefaultRef(projectDir);
  if (!ref) return false;
  return gitStdout(runGit(['-C', projectDir, 'rev-parse', '--verify', '--quiet', `${ref}:${relPath}`])) === actual;
}

function resolveMismatch(context) {
  try {
    return resolveMismatchInner(context);
  } catch (e) {
    if (e && e.himmelCode === GIT_TIMEOUT_CODE) {
      return { ok: false, relPath: context.relPath, reason: e.message };
    }
    throw e;
  }
}

const RELEASE_TAG = /^v(\d+)\.(\d+)\.(\d+)(?:-pre\.(\d+))?$/;

function updateChannel() {
  const fromEnv = process.env.HIMMEL_UPDATE_CHANNEL;
  let channel = fromEnv;
  if (!fromEnv) {
    try {
      const dir = process.env.HIMMELCTL_CACHE_DIR || path.join(os.homedir(), '.claude', 'himmel');
      channel = JSON.parse(fs.readFileSync(path.join(dir, 'install-profile.json'), 'utf8')).channel;
    } catch (_e) {
      return null;
    }
  }
  return channel === 'stable' || channel === 'pre' ? channel : null;
}

function channelReleaseCommit(gitDir, channel) {
  const listing = gitStdout(gitInRecordedRepo(gitDir, ['ls-remote', '--tags', 'origin', 'v*']));
  const tags = new Map();
  for (const line of listing.split('\n')) {
    const [sha, ref] = line.split('\t');
    if (!sha || !ref || ref.indexOf('refs/tags/') !== 0) continue;
    const peeled = ref.endsWith('^{}');
    const name = ref.slice('refs/tags/'.length, peeled ? -3 : undefined);
    const m = RELEASE_TAG.exec(name);
    if (!m || (channel === 'stable' && m[4] !== undefined)) continue;
    const entry = tags.get(name) || { rank: [Number(m[1]), Number(m[2]), Number(m[3]), m[4] === undefined ? Infinity : Number(m[4])] };
    entry[peeled ? 'peeled' : 'direct'] = sha;
    tags.set(name, entry);
  }
  let best = null;
  for (const entry of tags.values()) {
    if (best) {
      const i = entry.rank.findIndex((n, k) => n !== best.rank[k]);
      if (i === -1 || entry.rank[i] < best.rank[i]) continue;
    }
    best = entry;
  }
  return best ? (best.peeled || best.direct) : '';
}

function channelReleaseHasBytes(gitDir, tip, relPath, actual) {
  const channel = updateChannel();
  if (!channel) return false;
  const commit = channelReleaseCommit(gitDir, channel);
  if (!commit) return false;
  const onLine = gitInRecordedRepo(gitDir, ['merge-base', '--is-ancestor', commit, tip]);
  if (!onLine || onLine.status !== 0) return false;
  return gitStdout(gitInRecordedRepo(gitDir, ['rev-parse', '--verify', '--quiet', `${commit}:${relPath}`])) === actual;
}

function exactPath(relPath) {
  return [`:(top,literal)${relPath}`, `:(top,exclude,literal)${relPath}/`];
}

const ANCHOR_LINE_WINDOW = 256;

function anchorLineAccepts(gitDir, tip, relPath, actual, pinned) {
  const listing = gitInRecordedRepo(gitDir, [
    'log', '--first-parent', '--diff-merges=first-parent', '--no-renames', '--raw', '--no-abbrev',
    '--format=commit %H', '-n', String(ANCHOR_LINE_WINDOW), tip, '--', ...exactPath(relPath),
  ]);
  if (!listing || listing.status !== 0) return { ok: false, reason: 'the anchor line could not be read' };
  let row = -1;
  let firstActual = -1;
  let firstPinned = -1;
  for (const entry of listing.stdout.split('\n')) {
    if (entry.startsWith('commit ')) { row += 1; continue; }
    if (entry[0] !== ':') continue;
    const post = entry.split('\t')[0].split(' ')[3];
    if (post === actual && firstActual < 0) firstActual = row;
    if (post === pinned && firstPinned < 0) firstPinned = row;
  }
  const window = `within ${ANCHOR_LINE_WINDOW} commits`;
  if (firstActual >= 0 && (firstPinned < 0 || firstActual < firstPinned)) {
    return firstPinned < 0
      ? { ok: false, reason: `pinned blob is not on the first-parent anchor line ${window}` }
      : { ok: true };
  }
  if (firstActual >= 0) return { ok: false, reason: 'disk bytes are older than the pinned blob on the anchor line' };
  return { ok: false, reason: `disk bytes are not on the first-parent anchor line ${window}` };
}

const REPIN_MAX_ATTEMPTS = 4;
const RECORD_MOVED = Symbol('record moved');
const RECORD_UNLOCKED = Symbol('record lock not taken');

function repinBasis(current, relPath) {
  return JSON.stringify([current.anchor, current.anchor_ref, current.git_dir, (recordPins(current) || {})[relPath]]);
}

function anchorTipNow(gitDir, ref) {
  const inPacked = (text) => {
    const end = text.indexOf(` ${ref}\n`);
    return end < 0 ? '' : text.slice(text.lastIndexOf('\n', end) + 1, end);
  };
  const read = (file) => {
    try {
      return fs.readFileSync(path.join(gitDir, file), 'utf8');
    } catch (e) {
      return e.code === 'ENOENT' ? null : '';
    }
  };
  let own = read(ref);
  let packed = '';
  if (own === null) {
    packed = inPacked(read('packed-refs') || '');
    own = read(ref);
  }
  const sha = own === null ? packed : own.trim();
  return /^[0-9a-f]{40}(?:[0-9a-f]{24})?$/.test(sha) ? sha : '';
}

function underRecordLock({ recordPath, sessionId, record, relPath, actual, basis }, write) {
  const lockDir = acquireRecordLock(recordPath);
  try {
    const fresh = loadIntegrityRecord(sessionId);
    const freshPins = recordPins(fresh);
    if (freshPins && freshPins[relPath] === actual) return { ok: true };
    if (!lockDir) return RECORD_UNLOCKED;
    const current = isV2Record(fresh) && freshPins ? fresh : record;
    return repinBasis(current, relPath) === basis ? write(current) : RECORD_MOVED;
  } finally {
    if (lockDir) releaseRecordLock(lockDir);
  }
}

function resolveMismatchInner(context) {
  const { projectDir, relPath, actual, record, sessionId } = context;
  const deny = (reason) => ({ ok: false, relPath, reason: reason || null });

  if (!isV2Record(record)) {
    return bootstrapAcceptsRecorder(projectDir, relPath, actual) ? { ok: true } : deny(null);
  }

  const recordPath = integrityRecordPath(sessionId);
  if (!recordPath) return deny(null);

  for (let attempt = 0; attempt < REPIN_MAX_ATTEMPTS; attempt += 1) {
    const fresh = loadIntegrityRecord(sessionId);
    const freshPins = recordPins(fresh);
    if (freshPins && freshPins[relPath] === actual) return { ok: true };
    const current = isV2Record(fresh) && freshPins ? fresh : record;
    const pins = recordPins(current);
    if (!pins) return deny(null);
    const pinned = pins[relPath];
    if (!nonEmptyString(pinned)) return deny(null);

    const gitDir = current.git_dir;
    const tip = gitStdout(gitInRecordedRepo(gitDir, ['rev-parse', '--verify', '--quiet', current.anchor_ref]));
    if (!tip) {
      const probe = gitInRecordedRepo(gitDir, ['rev-parse', '--git-dir']);
      if (probe === null) return deny('git is unavailable');
      return deny(`the anchor ref ${current.anchor_ref} could not be resolved`);
    }

    const atTip = gitStdout(gitInRecordedRepo(gitDir, ['rev-parse', '--verify', '--quiet', `${tip}:${relPath}`]));
    if (atTip !== actual && !channelReleaseHasBytes(gitDir, tip, relPath, actual)) {
      const line = anchorLineAccepts(gitDir, tip, relPath, actual, pinned);
      if (!line.ok) return deny(line.reason);
    }

    const ancestor = gitInRecordedRepo(gitDir, ['merge-base', '--is-ancestor', current.anchor, tip]);
    if (!ancestor || ancestor.status !== 0) return deny('anchor rewind');

    const history = gitInRecordedRepo(gitDir, [
      'log', '--full-history', `--find-object=${pinned}`, '--format=%H', '-n', '1', tip, '--', ...exactPath(relPath),
    ]);
    if (!history || history.status !== 0) return deny('the history of the pinned blob could not be read');
    if (!gitStdout(history)) return deny('pinned blob is not on the anchor line');

    const asked = anchorTipNow(gitDir, current.anchor_ref)
      ? '' : gitStdout(gitInRecordedRepo(gitDir, ['rev-parse', '--verify', '--quiet', current.anchor_ref]));
    const basis = repinBasis(current, relPath);
    const outcome = underRecordLock({ recordPath, sessionId, record, relPath, actual, basis }, (held) => {
      if ((anchorTipNow(gitDir, current.anchor_ref) || asked) !== tip) return RECORD_MOVED;
      const next = { ...held, pins: { ...recordPins(held), [relPath]: actual }, anchor: tip };
      try {
        persistIntegrityRecord(recordPath, next);
        const verified = loadIntegrityRecord(sessionId);
        const verifiedPins = recordPins(verified);
        if (!verifiedPins || verifiedPins[relPath] !== actual || verified.anchor !== tip) {
          return deny(`could not persist the re-pin under ${hookIntegrityDir()}`);
        }
      } catch (_e) {
        return deny(`could not persist the re-pin under ${hookIntegrityDir()}`);
      }
      return { ok: true };
    });
    if (outcome === RECORD_UNLOCKED) return deny(`could not take the record lock at ${recordPath}.lock`);
    if (outcome !== RECORD_MOVED) return outcome;
  }
  return deny(`could not take the record lock at ${recordPath}.lock before the record changed again (${REPIN_MAX_ATTEMPTS} tries)`);
}

const BYPASS_AUDIT_FILE = 'hook-integrity-bypass.jsonl';
const BYPASS_SCOPE = 'The bypass is honoured only when the session cwd is inside CLAUDE_PROJECT_DIR, the '
  + "session's recorded repo lists that directory as a linked git worktree (it is ignored in the primary "
  + 'checkout) and the hook script resolves inside it; each honoured hook appends one line to '
  + `<recorded-git-dir>/${BYPASS_AUDIT_FILE}, and a failed audit write refuses it.`;

function sessionNameFromProc() {
  try {
    const pid = process.env.CLAUDE_PID;
    if (!pid || !/^[0-9]+$/.test(pid)) return null;
    const argv = fs.readFileSync(`/proc/${pid}/cmdline`, 'utf8').split('\0');
    const at = argv.indexOf('-n');
    return at >= 0 && argv[at + 1] ? argv[at + 1] : null;
  } catch (_e) {
    return null;
  }
}

function isInside(root, candidate) {
  const rel = path.relative(root, candidate);
  return rel !== '' && rel !== '..' && !rel.startsWith(`..${path.sep}`) && !path.isAbsolute(rel);
}

function isLinkedWorktreeOf(commonDir, top) {
  const own = gitStdout(gitInRecordedRepo(commonDir, ['rev-parse', '--path-format=absolute', '--git-common-dir']));
  if (!own || fs.realpathSync(own) !== commonDir) return false;
  const listed = gitInRecordedRepo(commonDir, ['worktree', 'list', '--porcelain', '-z']);
  if (!listed || listed.status !== 0) return false;
  const linked = listed.stdout.split('\0').filter((f) => f.startsWith('worktree ')).slice(1).some((field) => {
    try {
      return fs.realpathSync(field.slice('worktree '.length)) === top;
    } catch (_e) {
      return false;
    }
  });
  if (!linked) return false;
  const dotGit = path.join(top, '.git');
  if (!fs.lstatSync(dotGit).isFile()) return false;
  const pointer = /^gitdir: (.+)/.exec(fs.readFileSync(dotGit, 'utf8'));
  return Boolean(pointer)
    && path.dirname(fs.realpathSync(path.resolve(top, pointer[1].trim()))) === path.join(commonDir, 'worktrees');
}

function appendBypassAudit(commonDir, line) {
  const file = path.join(commonDir, BYPASS_AUDIT_FILE);
  try {
    if (!fs.lstatSync(file).isFile()) return false;
  } catch (e) {
    if (e.code !== 'ENOENT') throw e;
  }
  const { O_APPEND, O_WRONLY, O_CREAT, O_NOFOLLOW } = fs.constants;
  const fd = fs.openSync(file, O_APPEND | O_WRONLY | O_CREAT | (O_NOFOLLOW || 0), 0o600);
  try {
    if (!fs.fstatSync(fd).isFile()) return false;
    const bytes = Buffer.from(line);
    return fs.writeSync(fd, bytes) === bytes.length;
  } finally {
    fs.closeSync(fd);
  }
}

function bypassVia() {
  const action = process.env.HIMMEL_MAINTAINER_ACTION;
  return typeof action === 'string' && /^[a-z][a-z0-9-]*$/.test(action) ? action : 'launching-shell';
}

function appendUpkeepRow(via) {
  try {
    const home = process.env.HOME;
    if (!nonEmptyString(home)) return;
    const dir = path.join(home, '.himmel', 'state');
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    const { O_APPEND, O_WRONLY, O_CREAT, O_NOFOLLOW, O_NONBLOCK } = fs.constants;
    const fd = fs.openSync(path.join(dir, 'upkeep-requests.jsonl'), O_APPEND | O_WRONLY | O_CREAT | (O_NOFOLLOW || 0) | (O_NONBLOCK || 0), 0o600);
    try {
      if (!fs.fstatSync(fd).isFile()) return;
      fs.writeSync(fd, `${JSON.stringify({
        v: 1, ts: new Date().toISOString(), host: os.hostname(), source: 'maintainer-use', kind: 'hook-bypass', class: 'hook-edit', reason: 'pinned-hook', outcome: 'honoured', via,
      })}\n`);
    } finally {
      fs.closeSync(fd);
    }
  } catch (_e) {
    return;
  }
}

function honourBypass(scriptPath, sessionId) {
  try {
    const projectDir = process.env.CLAUDE_PROJECT_DIR;
    if (!nonEmptyString(projectDir)) return false;
    const record = loadIntegrityRecord(sessionId);
    if (!record || !nonEmptyString(record.git_dir) || !path.isAbsolute(record.git_dir)) return false;
    const top = fs.realpathSync(projectDir);
    const cwd = process.cwd();
    const realCwd = fs.realpathSync(cwd);
    if (realCwd !== top && !isInside(top, realCwd)) return false;
    const hook = fs.realpathSync(scriptPath);
    if (!isInside(top, hook)) return false;
    const commonDir = fs.realpathSync(record.git_dir);
    if (!isLinkedWorktreeOf(commonDir, top)) return false;
    const via = bypassVia();
    const audited = appendBypassAudit(commonDir, `${JSON.stringify({
      ts: new Date().toISOString(),
      session: sessionNameFromProc(),
      session_id: sessionId || null,
      cwd,
      worktree: top,
      hook_paths: [hook],
      via,
    })}\n`);
    if (audited) appendUpkeepRow(via);
    return audited;
  } catch (_e) {
    return false;
  }
}

const NEVER_BYPASS_HOOKS = ['scripts/hooks/guard-t3-thread-tools.sh'];
const NEVER_BYPASS_PREFIX = 'never-bypass: ';

function isNeverBypassHook(hookScript) {
  const projectDir = process.env.CLAUDE_PROJECT_DIR;
  if (!projectDir || !hookScript) return false;
  const lexicalRoot = normalize(path.resolve(projectDir));
  const lexical = normalize(path.resolve(hookScript));
  let resolved = lexical;
  let resolvedRoot = lexicalRoot;
  try { resolved = normalize(resolveReal(hookScript)); } catch (_e) { }
  try { resolvedRoot = normalize(resolveReal(projectDir)); } catch (_e) { }
  return NEVER_BYPASS_HOOKS.some((rel) => lexical === `${lexicalRoot}/${rel}` || resolved === `${resolvedRoot}/${rel}`);
}

function neverBypassVerdict(verdict) {
  if (process.env.HIMMEL_HOOK_INTEGRITY_BYPASS_OK !== '1' || !isPinDrift(verdict.reason)) return verdict;
  const reason = typeof verdict.reason === 'string' && verdict.reason !== '' ? verdict.reason : 'integrity check failed';
  return { ...verdict, reason: `${NEVER_BYPASS_PREFIX}${reason}` };
}

function verifyProjectHookIntegrity(scriptPath, sessionId, cache) {
  const result = verifyIntegrityUnbypassed(scriptPath, sessionId, cache);
  if (result.ok) return result;
  if (isNeverBypassHook(scriptPath)) return neverBypassVerdict(result);
  if (process.env.HIMMEL_HOOK_INTEGRITY_BYPASS_OK !== '1') return result;
  return honourBypass(scriptPath, sessionId) ? { ok: true } : result;
}

const ESCAPES_PROJECT_DENY = 'escapes-project: ';

function resolveReal(candidate) {
  const raw = String(candidate);
  try { return fs.realpathSync.native(raw); } catch (_e) { }
  const abs = path.resolve(raw);
  const tail = [];
  for (let cur = abs; ;) {
    try {
      return path.join(fs.realpathSync.native(cur), ...tail);
    } catch (_e) {
      const up = path.dirname(cur);
      if (up === cur) return abs;
      tail.unshift(path.basename(cur));
      cur = up;
    }
  }
}

const UNWALKABLE_DENY = 'unwalkable: ';
const MAX_LINK_FOLLOWS = 40;
const MAX_ALIASES = 64;

function walkIdentities(candidate, resolvedProject, spelledProject) {
  const raw = String(candidate);
  const abs = path.isAbsolute(raw) ? raw : `${process.cwd()}${path.sep}${raw}`;
  const sep = path.sep === '\\' ? /[\\/]+/ : /\/+/;
  const split = (p) => p.split(sep).filter((c) => c !== '' && c !== '.');
  let resolved = path.parse(abs).root;
  let todo = split(abs.slice(resolved.length));
  let aliases = [];
  const ids = () => [...aliases.map((a) => normalize(a.s)), normalize(resolved)];
  for (let follows = 0; todo.length;) {
    const name = todo.shift();
    if (typeof name !== 'string') {
      aliases = aliases.concat(name.frozen);
      if (aliases.length > MAX_ALIASES) return null;
      continue;
    }
    if (name === '..') {
      resolved = path.dirname(resolved);
      aliases = aliases.filter((a) => a.d > 0).map((a) => ({ s: path.dirname(a.s), d: a.d - 1 }));
      continue;
    }
    const next = path.join(resolved, name);
    let st;
    try {
      st = fs.lstatSync(next);
    } catch (e) {
      if (!e || (e.code !== 'ENOENT' && e.code !== 'ENOTDIR')) return null;
      if (todo.some((c) => typeof c !== 'string')) return null;
      const rest = todo.filter((c) => typeof c === 'string');
      return [...aliases.map((a) => a.s), resolved].map((s) => normalize(path.join(s, name, ...rest)));
    }
    if (!st.isSymbolicLink()) {
      resolved = next;
      aliases = aliases.map((a) => ({ s: path.join(a.s, name), d: a.d + 1 }));
      continue;
    }
    if (++follows > MAX_LINK_FOLLOWS) return null;
    const frozen = [{ s: next, d: 0 }, ...aliases.map((a) => ({ s: path.join(a.s, name), d: 0 }))];
    if (frozen.length + aliases.length > MAX_ALIASES) return null;
    let target;
    let bytes;
    try {
      bytes = fs.readlinkSync(next, { encoding: 'buffer' });
      target = bytes.toString('utf8');
    } catch (_e) { return null; }
    if (!Buffer.from(target, 'utf8').equals(bytes)) {
      const realNext = normalize(path.join(resolveReal(resolved), name));
      const realNextLower = realNext.toLowerCase();
      const atOrBelowProject = [resolvedProject, spelledProject].some((root) => {
        const rootLower = root.toLowerCase();
        return realNextLower === rootLower || realNextLower.startsWith(`${rootLower}/`);
      });
      if (atOrBelowProject) return null;
      resolved = next;
      aliases = aliases.map((a) => ({ s: path.join(a.s, name), d: a.d + 1 }));
      continue;
    }
    if (path.isAbsolute(target)) { resolved = path.parse(target).root; aliases = []; }
    todo = [...split(path.isAbsolute(target) ? target.slice(resolved.length) : target), { frozen }, ...todo];
  }
  return ids();
}

const PIN_DIRS = ['scripts/hooks', 'scripts/guardrails', 'scripts/lib', 'scripts/handover', 'scripts/lanes/lib', 'marketplace/plugins/himmel-ops/hooks'];
const SOURCED_DENY = 'sourced-lib: ';
const CHANGED_DENY = 'changed: ';
const MAX_CLOSURE_FILES = 256;
const VAR_NAME = '[A-Za-z_][A-Za-z0-9_]*';
const LAST_REF = new RegExp(`^[\\s\\S]*(?:\\$\\{[^}]*\\}|\\$${VAR_NAME}|\\))`);
const BARE_VAR = new RegExp(`^\\$\\{?(${VAR_NAME})\\}?$`);
const SOURCE_CMD = /(?:^|[;&|{(!]|\b(?:then|do|else|if|elif|while|until))\s*(?:\.|source)\s+(?=\S)/g;
const SOURCE_ANY = /(?:^|[^A-Za-z0-9_.\/-])(?:\.|source)\s+(?=\S)/g;
const ASSIGN = new RegExp(`(?:^|[\\s;&|{(])(?:local\\s+|export\\s+|readonly\\s+)?(${VAR_NAME})=(?=(\\S.*)$)`, 'g');

function unquoteWord(s) {
  return s.replace(/["']/g, '');
}

function firstShellWord(s) {
  const stack = [];
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    const top = stack[stack.length - 1];
    if (top === "'") { if (c === "'") stack.pop(); continue; }
    if (c === '\\') { i++; continue; }
    if (c === '$' && s[i + 1] === '(') { stack.push('('); i++; continue; }
    if (top === '"') { if (c === '"') stack.pop(); continue; }
    if (c === '"' || c === "'") { stack.push(c); continue; }
    if (c === '(') { stack.push('('); continue; }
    if (c === ')') { if (!stack.length) return s.slice(0, i); stack.pop(); continue; }
    if (!stack.length && /[\s;&|]/.test(c)) return s.slice(0, i);
  }
  return s;
}

function splitRef(expr) {
  const e = unquoteWord(expr);
  const m = e.match(LAST_REF);
  if (!m) return { prefix: '', tail: e };
  return { prefix: m[0], tail: e.slice(m[0].length).replace(/^\/+/, '') };
}

const SELF_DIR_REFS = new Set(['BASH_SOURCE', 'CLAUDE_PROJECT_DIR']);
const SIMPLE_REF = new RegExp(`^\\$(?:(${VAR_NAME})|\\{(${VAR_NAME})(?:\\[[0-9@*]+\\])?(:?-(?:\\$0|\\$\\{0\\})?|%/\\*)?\\})$`);

function within(base, dir) {
  const r = path.relative(dir, base);
  return r === '' || (!r.startsWith('..') && !path.isAbsolute(r));
}

function assignedInside(v, fileDir, root, assigns, depth) {
  if (!assigns[v]) return false;
  const b = prefixBases(`$${v}`, fileDir, root, assigns, depth + 1);
  return !!b && b.every((x) => within(x, root) || within(x, fileDir));
}

function isSelfDirSubst(prefix, fileDir, root, assigns, depth) {
  if (!/^\$\(/.test(prefix) || !/dirname|\bcd\b/.test(prefix)) return false;
  if (/\bcd\s+(?:-P\s+)?["']?[\/.~]/.test(prefix)) return false;
  if ((prefix.match(/\bcd\b/g) || []).length > 1) return false;
  const ups = (prefix.match(/\/\.\.(?=[\/"'\s)]|$)/g) || []).length;
  if (ups && !within(path.resolve(fileDir, ...Array(ups).fill('..')), root)) return false;
  let selfRef = false;
  const rest = prefix
    .replace(/\$\{BASH_SOURCE(?:\[[0-9@*]+\])?\}|\$BASH_SOURCE\b|\$\{0\}|\$0\b/g, () => { selfRef = true; return ''; })
    .replace(new RegExp(`\\$\\{?(${VAR_NAME})\\}?`, 'g'), (all, v) => {
      if (!assignedInside(v, fileDir, root, assigns, depth)) return all;
      selfRef = true;
      return '';
    })
    .replace(/2>\/dev\/null|\bcd\s+-P\b|\b(?:dirname|cd|pwd)\b|&&|\$\(|[)\s;.\/-]/g, '');
  return selfRef && rest === '';
}

const POSITIONAL_REF = /^\$(?:[1-9]|\{[1-9][^}]*\})$/;

function prefixBases(prefix, fileDir, root, assigns, depth) {
  if (depth > 4) return null;
  if (prefix === '' || POSITIONAL_REF.test(prefix)) return [fileDir, root];
  if (isSelfDirSubst(prefix, fileDir, root, assigns, depth)) return [fileDir, root];
  const m = prefix.match(SIMPLE_REF);
  if (!m) return null;
  const name = m[1] || m[2];
  if (m[3] === '%/*' && name !== 'BASH_SOURCE') return null;
  if (assigns[name]) {
    const bases = [];
    for (const value of assigns[name]) {
      if (POSITIONAL_REF.test(unquoteWord(value))) { bases.push(fileDir, root); continue; }
      const sp = splitRef(value);
      const own = sp.prefix.match(SIMPLE_REF);
      const inner = own && (own[1] || own[2]) === name
        ? (SELF_DIR_REFS.has(name) ? [fileDir, root] : null)
        : prefixBases(sp.prefix, fileDir, root, assigns, depth + 1);
      if (!inner) return null;
      for (const b of inner) bases.push(path.resolve(b, sp.tail));
    }
    return bases;
  }
  return SELF_DIR_REFS.has(name) ? [fileDir, root] : null;
}

function isFile(candidate) {
  try {
    return fs.statSync(candidate).isFile();
  } catch (_e) {
    return false;
  }
}

function askedIsFile(candidate, asked) {
  if (!asked.has(candidate)) asked.set(candidate, isFile(candidate));
  return asked.get(candidate);
}

function resolveSourceArg(arg, fileDir, root, assigns, asked) {
  const bare = unquoteWord(arg).match(BARE_VAR);
  const all = bare ? assigns[bare[1]] || [] : [arg];
  const exprs = bare ? all.filter((v) => /\.sh$/.test(unquoteWord(v))) : all;
  const found = new Set();
  let bad = exprs.length !== all.length;
  for (const expr of exprs) {
    const { prefix, tail } = splitRef(expr);
    if (!/\.sh$/.test(tail)) continue;
    const bases = prefixBases(prefix, fileDir, root, assigns, 0);
    if (!bases) { bad = true; continue; }
    for (const base of bases) {
      const candidate = path.resolve(base, tail);
      if (askedIsFile(candidate, asked)) found.add(candidate);
    }
  }
  return { hits: [...found], bad };
}

const BREAKS_SOURCE = /(?:^|[^A-Za-z0-9_.\/-])(?:\.|source)(?:\s+(?:"[^"\\]*|'[^'\\]*|[^\s\\"']*(?:"[^"\\]*)?))?\\$/;
const CONTINUES = /(?<!\\)(?:\\\\)*\\$/;

const RULE_START = /(?:^|[;&|{(!]|\b(?:then|do|else|if|elif|while|until)\s)\s*(?:\.|source)\s+$/;
const NO_STATEMENTS = ['else', 'end', 'elif', 'then', 'as', 'and', 'or'];

function isStatement(word) {
  const lead = word.match(/^[A-Za-z0-9_./~+-]*/)[0];
  return /[A-Za-z0-9_]/.test(lead) && !NO_STATEMENTS.includes(lead);
}

function continuedSources(raw) {
  const out = [];
  for (let i = 0; i < raw.length; i++) {
    if (/^\s*#/.test(raw[i]) || !BREAKS_SOURCE.test(raw[i])) continue;
    const parts = [raw[i]];
    let j = i;
    while (CONTINUES.test(raw[j]) && j + 1 < raw.length) {
      parts.push(parts.pop().slice(0, -1), raw[++j]);
    }
    if (j > i) out.push(parts.join(''));
  }
  return out;
}

const SELF_FOLDER = '\\$\\{BASH_SOURCE(?:\\[0\\])?%/\\*\\}';
const SELF_FOLDER_REF = new RegExp(SELF_FOLDER, 'g');
const FOLDER_REF = `\\$\\{?(${VAR_NAME})\\}?(/[A-Za-z0-9_./-]*)?`;
const FOLDER_FORMS = [
  [new RegExp(`^${FOLDER_REF}$`), (dir) => dir],
  [new RegExp(`^\\$\\(\\s*cd\\s+(?:-P\\s+)?(?:--\\s+)?${FOLDER_REF}(?:\\s+2>/dev/null)?\\s*&&\\s*pwd(?:\\s+2>/dev/null)?\\s*\\)$`), (dir) => dir],
  [new RegExp(`^\\$\\(\\s*dirname\\s+(?:--\\s+)?${FOLDER_REF}\\s*\\)$`), path.dirname],
];
const STARTED_PATH = new RegExp(
  `(?:${SELF_FOLDER}|\\$\\(dirname\\s+"?(?:\\$0|\\$\\{BASH_SOURCE\\[0\\]\\})"?\\)|\\$\\{?(${VAR_NAME})\\}?)/`
  + '([A-Za-z0-9_./-]+\\.(?:sh|[cm]?js|py)|test-run-guard)\\b',
  'g',
);

function assignedFolders(name, word, folders, ownDir, root) {
  const value = unquoteWord(word).replace(SELF_FOLDER_REF, () => '$0').replace(/pwd -P/g, 'pwd');
  if (value === '$0') return [ownDir];
  if (!/\/\.\.(?=[\/\s)]|$)/.test(value) && isSelfDirSubst(value, ownDir, root, {}, 0)) return [ownDir];
  const dirs = [];
  for (const [form, folderOf] of FOLDER_FORMS) {
    const ref = value.match(form);
    if (!ref || ref[1] === name) continue;
    for (const dir of folders.get(ref[1]) || []) dirs.push(folderOf(path.join(dir, ref[2] || '')));
  }
  return dirs;
}

function cachedClosure(file, root, bytes, cache) {
  if (!bytes) return sourcedClosure(file, root);
  const key = `closure ${file}`;
  const kept = cache.get(key);
  if (kept && kept.bytes.equals(bytes) && kept.closure.ownDir === resolveReal(path.dirname(file))
    && [...kept.closure.asked].every(([candidate, was]) => isFile(candidate) === was)) return kept.closure;
  const closure = sourcedClosure(file, root, bytes);
  cache.set(key, { bytes, closure });
  return closure;
}

function sourcedClosure(file, root, bytes = fs.readFileSync(file)) {
  const text = bytes.toString('utf8');
  const lines = text.split('\n').filter((l) => !/^\s*#/.test(l));
  const assigns = {};
  const fileDir = path.dirname(file);
  const ownDir = resolveReal(fileDir);
  const folders = new Map();
  const helpers = new Set();
  const asked = new Map();
  for (const line of lines) {
    for (const m of line.matchAll(ASSIGN)) {
      const word = firstShellWord(m[2]);
      (assigns[m[1]] = assigns[m[1]] || []).push(word);
      for (const dir of assignedFolders(m[1], word, folders, ownDir, root)) {
        if (!folders.has(m[1])) folders.set(m[1], new Set());
        folders.get(m[1]).add(dir);
      }
    }
    for (const [, name, tail] of line.matchAll(STARTED_PATH)) {
      for (const dir of name ? folders.get(name) || [] : [ownDir]) helpers.add(path.join(dir, tail));
    }
  }
  const libs = new Set();
  const unresolved = [];
  for (const line of [...lines, ...continuedSources(text.split('\n'))]) {
    for (const m of line.matchAll(SOURCE_CMD)) {
      const wordStart = m.index + m[0].length;
      const arg = firstShellWord(line.slice(wordStart));
      const word = unquoteWord(arg);
      const variable = word.includes('$');
      const begins = RULE_START.test(line.slice(0, wordStart));
      if (!variable && !/\.sh$/.test(word)) {
        const beside = [fileDir, root].some((b) => askedIsFile(path.resolve(b, word), asked));
        if (beside || (begins && isStatement(word))) unresolved.push(line.trim());
        continue;
      }
      const { hits, bad } = resolveSourceArg(arg, fileDir, root, assigns, asked);
      if (bad || !hits.length || (begins && !variable && !path.isAbsolute(word))) unresolved.push(line.trim());
      for (const h of hits) libs.add(h);
    }
    for (const m of line.matchAll(SOURCE_ANY)) {
      const arg = firstShellWord(line.slice(m.index + m[0].length));
      if (!/\.sh$/.test(unquoteWord(arg))) continue;
      for (const h of resolveSourceArg(arg, fileDir, root, assigns, asked).hits) libs.add(h);
    }
  }
  return { libs: [...libs], unresolved, helpers: [...helpers], ownDir, asked };
}

function fileMark(file) {
  try {
    const marks = [fs.lstatSync, fs.statSync].map((ask) => {
      const st = ask(file, { bigint: true });
      return [st.dev, st.ino, st.size, st.mtimeNs, st.ctimeNs].join(':');
    });
    return { file, mark: marks.join(' ') };
  } catch (_e) {
    return { file, mark: null };
  }
}

function changedFile(files) {
  const was = (files || []).find(({ file, mark }) => mark === null || fileMark(file).mark !== mark);
  return was ? was.file : null;
}

function changedVerdict(files) {
  const file = changedFile(files);
  if (file === null) return null;
  const root = normalize(resolveReal(process.env.CLAUDE_PROJECT_DIR || ''));
  const real = normalize(resolveReal(file));
  return { ok: false, changed: true, relPath: real.startsWith(`${root}/`) ? real.slice(root.length + 1) : real, reason: CHANGED_DENY };
}

const RUNNER_LIBS = ['lib/harness-tool-translate.js', 'lib/harness-tool-map.json'];

function statKey(recordPath) {
  try {
    const st = fs.lstatSync(recordPath);
    if (!st.isFile()) return null;
    return `${st.dev}:${st.ino}:${st.mtimeMs}:${st.ctimeMs}:${st.size}`;
  } catch (_e) {
    return null;
  }
}

function loadCachedRecord(sessionId, cache) {
  const recordPath = integrityRecordPath(sessionId);
  if (cache && recordPath && cache.has(recordPath)) {
    const hit = cache.get(recordPath);
    const key = statKey(recordPath);
    if (key && key === hit.key) return { record: hit.record };
    cache.delete(recordPath);
    guardDataVerdicts.delete(sessionId);
  }
  const before = cache && recordPath ? statKey(recordPath) : null;
  const loaded = loadRecordAcrossPublish(sessionId);
  if (before && loaded.record && !loaded.denyReason && statKey(recordPath) === before) {
    cache.set(recordPath, { key: before, record: loaded.record });
  }
  return loaded;
}

function verifyRunnerLibs(runnerDir, sessionId, cache, noBypass) {
  const projectDir = process.env.CLAUDE_PROJECT_DIR;
  if (!projectDir) return { ok: true };
  const runnerForeign = pathLocality(runnerDir, projectDir) === 'foreign';
  const realRunnerDir = normalize(resolveReal(runnerDir));
  const activeCache = cache || new Map();
  for (const rel of RUNNER_LIBS) {
    const file = path.join(runnerDir, rel);
    if (runnerForeign && pathLocality(file, projectDir) === 'foreign') continue;
    let verdict = verifyOneFile(file, sessionId, true, activeCache);
    const resolved = normalize(resolveReal(file));
    if (verdict.ok && resolved !== normalize(path.join(realRunnerDir, rel))) {
      verdict = { ok: false, relPath: normalize(path.relative(resolveReal(projectDir), file)), reason: `${SOURCED_DENY}it resolves through a link to ${resolved}, not to its place beside the runner` };
    }
    if (!verdict.ok && noBypass) return neverBypassVerdict(verdict);
    if (!verdict.ok && process.env.HIMMEL_HOOK_INTEGRITY_BYPASS_OK === '1' && honourBypass(file, sessionId)) verdict = { ok: true };
    if (!verdict.ok) return verdict;
  }
  return { ok: true };
}

const GUARD_DATA = /^scripts\/(?:harnesses\/(?:[^/]+\.json|registry\.jq)|himmelctl\/lib\/(?:bypass-flags|config-keys)\.json|guardrails\/guards\.json|lib\/(?:policy\.mjs|policy-home\.cjs|flags\.tsv))$/;
const GUARD_DATA_DIRS = ['scripts/harnesses', 'scripts/himmelctl/lib', 'scripts/guardrails', 'scripts/lib'];
const guardDataVerdicts = new Map();

function verifyGuardData(sessionId, cache) {
  const kept = guardDataVerdicts.get(sessionId);
  if (kept && kept.ok && changedFile(kept.files) === null) return kept;
  const projectDir = process.env.CLAUDE_PROJECT_DIR;
  const pins = recordPins(loadCachedRecord(sessionId, cache).record) || {};
  const rels = new Set(Object.keys(pins).filter((rel) => GUARD_DATA.test(rel)));
  for (const dir of GUARD_DATA_DIRS) {
    let names = [];
    try {
      names = fs.readdirSync(path.join(projectDir, dir));
    } catch (_e) {
      continue;
    }
    for (const name of names) if (GUARD_DATA.test(`${dir}/${name}`)) rels.add(`${dir}/${name}`);
  }
  let verdict = { ok: true };
  const files = [];
  for (const rel of [...rels].sort()) {
    verdict = verifyOneFile(path.join(projectDir, rel), sessionId, true, cache);
    if (!verdict.ok) break;
    files.push(...verdict.files || []);
  }
  if (verdict.ok) verdict = { ok: true, files };
  guardDataVerdicts.set(sessionId, verdict);
  return verdict;
}

function followsHelper(file, root, pins) {
  if (!file.startsWith(`${root}/`)) return false;
  const rel = file.slice(root.length + 1);
  if (GUARD_DATA.test(rel)) return false;
  return nonEmptyString(pins[rel])
    || (/\.sh$/.test(rel) && PIN_DIRS.some((dir) => rel.startsWith(`${dir}/`)) && isFile(file));
}

function verifyIntegrityUnbypassed(scriptPath, sessionId, cache) {
  const activeCache = cache || new Map();
  const member = verifyOneFile(scriptPath, sessionId, false, activeCache);
  if (!member.ok || !member.walk) return member;
  const root = normalize(resolveReal(process.env.CLAUDE_PROJECT_DIR));
  const seen = new Set([normalize(resolveReal(scriptPath))]);
  const queue = [{ file: scriptPath, bytes: member.bytes }];
  const started = [];
  const files = [...member.files];
  while (queue.length) {
    const { file, bytes } = queue.shift();
    let closure;
    try {
      closure = cachedClosure(file, root, bytes, activeCache);
    } catch (e) {
      if (file === scriptPath && e && e.code === 'ENOENT') return { ok: true };
      return { ok: false, relPath: path.relative(root, file), reason: `${SOURCED_DENY}could not read it to find what it sources` };
    }
    if (closure.unresolved.length) {
      return {
        ok: false,
        relPath: path.relative(root, file),
        reason: `${SOURCED_DENY}unresolved source statement \`${closure.unresolved[0]}\``,
      };
    }
    for (const lib of closure.libs) {
      const key = normalize(resolveReal(lib));
      if (seen.has(key)) continue;
      seen.add(key);
      if (seen.size > MAX_CLOSURE_FILES) {
        return { ok: false, relPath: path.relative(root, lib), reason: `${SOURCED_DENY}the closure exceeds ${MAX_CLOSURE_FILES} files` };
      }
      const verdict = verifyOneFile(lib, sessionId, true, activeCache);
      if (!verdict.ok) return verdict;
      files.push(...verdict.files || []);
      queue.push({ file: lib, bytes: verdict.bytes });
    }
    started.push(...closure.helpers);
  }
  const pins = recordPins(loadCachedRecord(sessionId, activeCache).record) || {};
  while (started.length) {
    const file = normalize(started.shift());
    if (seen.has(file) || !followsHelper(file, root, pins)) continue;
    seen.add(file);
    if (seen.size > MAX_CLOSURE_FILES) {
      return { ok: false, relPath: path.relative(root, file), reason: `${SOURCED_DENY}the closure exceeds ${MAX_CLOSURE_FILES} files` };
    }
    const verdict = verifyOneFile(file, sessionId, true, activeCache);
    if (!verdict.ok) return verdict;
    files.push(...verdict.files || []);
    if (/\.(?:[cm]?js|py)$/.test(file)) continue;
    const { libs, helpers } = cachedClosure(file, root, verdict.bytes, activeCache);
    started.push(...libs, ...helpers);
  }
  const data = verifyGuardData(sessionId, activeCache);
  return data.ok ? { ok: true, files: [...files, ...data.files || []] } : data;
}

function pathLocality(scriptPath, projectDir) {
  const resolvedScript = normalize(resolveReal(scriptPath));
  const resolvedProject = normalize(resolveReal(projectDir));
  if (resolvedScript.toLowerCase().startsWith(`${resolvedProject.toLowerCase()}/`)) return 'local';
  return normalize(scriptPath).toLowerCase().startsWith(`${normalize(projectDir).toLowerCase()}/`) ? 'escapes' : 'foreign';
}

function verifyOneFile(scriptPath, sessionId, strict, cache) {
  const projectDir = process.env.CLAUDE_PROJECT_DIR;
  if (!projectDir) return { ok: true };
  const resolvedScript = normalize(resolveReal(scriptPath));
  const resolvedProject = normalize(resolveReal(projectDir));
  switch (pathLocality(scriptPath, projectDir)) {
    case 'foreign':
      if (strict) return { ok: false, relPath: normalize(scriptPath), reason: `${SOURCED_DENY}a sourced lib outside the project` };
      return { ok: true };
    case 'escapes':
      return {
        ok: false,
        relPath: normalize(scriptPath).slice(normalize(projectDir).length + 1),
        reason: `${ESCAPES_PROJECT_DENY}resolves to ${resolvedScript}, outside the project`,
      };
    default:
      break;
  }
  const relPath = resolvedScript.slice(resolvedProject.length + 1);
  const loaded = loadCachedRecord(sessionId, cache);
  if (loaded.denyReason) return { ok: false, relPath, reason: loaded.denyReason };
  let { record } = loaded;
  let pins = recordPins(record);
  if (!pins) {
    const rstate = recorderState(sessionId);
    if (rstate === 'unvouched') return { ok: true, unvouched: true };
    if (rstate !== 'done') return { ok: true };
    record = loadIntegrityRecord(sessionId);
    pins = recordPins(record);
    if (!pins) return { ok: false, relPath, reason: `${MISSING_RECORD_DENY}${integrityRecordPath(sessionId)}` };
  }
  const spelledProject = normalize(path.resolve(projectDir));
  const walked = walkIdentities(scriptPath, resolvedProject, spelledProject);
  if (!walked) return { ok: false, relPath, reason: `${UNWALKABLE_DENY}a symlink loop, an unreadable or non-UTF-8 link, or a dangling link` };
  const keys = [relPath];
  for (const abs of [normalize(path.resolve(scriptPath)), ...walked]) {
    for (const root of [resolvedProject, spelledProject]) {
      if (!abs.toLowerCase().startsWith(`${root.toLowerCase()}/`)) continue;
      const rel = abs.slice(root.length + 1);
      if (!keys.includes(rel)) keys.push(rel);
    }
  }
  let actual;
  let bytes;
  let pinned = false;
  const files = [];
  for (const key of keys) {
    const expected = pins[key];
    if (typeof expected !== 'string' || !expected) continue;
    pinned = true;
    if (actual === undefined) {
      try {
        files.push(fileMark(scriptPath));
        bytes = fs.readFileSync(scriptPath);
        actual = gitBlobSha1(bytes);
      } catch (_e) {
        if (strict) return { ok: false, relPath: key, reason: `${SOURCED_DENY}a sourced lib could not be read` };
        return { ok: true };
      }
    }
    if (actual === expected) continue;
    if (cache) cache.delete(integrityRecordPath(sessionId));
    try {
      const verdict = resolveMismatch({ projectDir, relPath: key, actual, record, sessionId });
      if (!verdict.ok) return verdict;
    } catch (_e) {
      return { ok: false, relPath: key, reason: null };
    }
  }
  if (strict && !pinned) {
    if (cache) cache.delete(integrityRecordPath(sessionId));
    try {
      return adoptUnpinnedLib({ projectDir, relPath, record, sessionId, scriptPath });
    } catch (_e) {
      return { ok: false, relPath, reason: `${SOURCED_DENY}no session pin vouches for this sourced lib` };
    }
  }
  return { ok: true, walk: true, bytes, files };
}

function onAnchorLine(runIn, tip, relPath, actual) {
  const atTip = gitStdout(runIn(['rev-parse', '--verify', '--quiet', `${tip}:${relPath}`]));
  if (atTip === actual) return true;
  return Boolean(gitStdout(runIn([
    'log', '--full-history', `--find-object=${actual}`, '--format=%H', '-n', '1', tip, '--', ...exactPath(relPath),
  ])));
}

function adoptUnpinnedLib(context) {
  const { projectDir, relPath, record, sessionId, scriptPath } = context;
  const deny = (why) => ({ ok: false, relPath, reason: `${SOURCED_DENY}no session pin vouches for this sourced lib (${why})` });
  const files = [fileMark(scriptPath)];
  let bytes;
  try {
    bytes = fs.readFileSync(scriptPath);
  } catch (_e) {
    return deny('it could not be read');
  }
  const actual = gitBlobSha1(bytes);
  const adopted = { ok: true, walk: true, bytes, files };
  if (!isV2Record(record)) {
    const ref = bootstrapDefaultRef(projectDir);
    if (!ref) return deny('no default branch to compare it with');
    const inProject = (args) => runGit(['-C', projectDir, ...args]);
    return onAnchorLine(inProject, ref, relPath, actual)
      ? adopted : deny(`it is on no commit of ${ref}'s line`);
  }
  const recordPath = integrityRecordPath(sessionId);
  if (!recordPath) return deny('no record path');
  for (let attempt = 0; attempt < REPIN_MAX_ATTEMPTS; attempt += 1) {
    const fresh = loadIntegrityRecord(sessionId);
    const current = isV2Record(fresh) && recordPins(fresh) ? fresh : record;
    const pins = recordPins(current) || {};
    if (pins[relPath] === actual) return adopted;
    if (nonEmptyString(pins[relPath])) return deny('a pin for it appeared with other bytes');
    const tip = gitStdout(gitInRecordedRepo(current.git_dir, ['rev-parse', '--verify', '--quiet', current.anchor_ref]));
    if (!tip) return deny(`the anchor ref ${current.anchor_ref} could not be resolved`);
    const inRecorded = (args) => gitInRecordedRepo(current.git_dir, args);
    if (!onAnchorLine(inRecorded, tip, relPath, actual)) return deny('it is on no commit of the anchor line');
    const asked = anchorTipNow(current.git_dir, current.anchor_ref)
      ? '' : gitStdout(inRecorded(['rev-parse', '--verify', '--quiet', current.anchor_ref]));
    const basis = repinBasis(current, relPath);
    const outcome = underRecordLock({ recordPath, sessionId, record, relPath, actual, basis }, (held) => {
      if ((anchorTipNow(current.git_dir, current.anchor_ref) || asked) !== tip) return RECORD_MOVED;
      try {
        persistIntegrityRecord(recordPath, { ...held, pins: { ...recordPins(held), [relPath]: actual } });
      } catch (_e) {
        return deny(`could not persist its pin under ${hookIntegrityDir()}`);
      }
      return { ok: true };
    });
    if (outcome === RECORD_UNLOCKED) return deny(`could not take the record lock at ${recordPath}.lock`);
    if (outcome !== RECORD_MOVED) return outcome.ok ? adopted : outcome;
  }
  return deny(`could not take the record lock at ${recordPath}.lock before the record changed again (${REPIN_MAX_ATTEMPTS} tries)`);
}

const REPAIR_BRANCH = /^[A-Za-z0-9][A-Za-z0-9._/-]*$/;
const REPAIR_REMOTE_PREFIX = 'refs/remotes/origin/';

function usableRepairBranch(name) {
  return typeof name === 'string' && REPAIR_BRANCH.test(name) && !name.includes('..') && !name.endsWith('.lock');
}

function repairLiterals(record) {
  if (!isV2Record(record)) return [];
  const literals = ['git fetch origin'];
  const anchorRef = record.anchor_ref;
  const defaultBranch = anchorRef.startsWith(REPAIR_REMOTE_PREFIX) ? anchorRef.slice(REPAIR_REMOTE_PREFIX.length) : '';
  if (usableRepairBranch(defaultBranch)) {
    literals.push(`git merge origin/${defaultBranch}`, `git merge --no-edit origin/${defaultBranch}`);
  }
  literals.push('git merge --abort');
  const start = record.start_branch;
  if (usableRepairBranch(start)
    && gitStdout(gitInRecordedRepo(record.git_dir, ['rev-parse', '--verify', '--quiet', `refs/heads/${start}`]))) {
    literals.push(`git checkout ${start}`);
  }
  return literals;
}

function repairCommand(hookInput) {
  if (!hookInput || hookInput.hook_event_name !== 'PreToolUse' || hookInput.tool_name !== 'Bash') return null;
  if (Object.prototype.hasOwnProperty.call(hookInput, 'himmel_lane')) return null;
  const toolInput = hookInput.tool_input;
  if (!toolInput || typeof toolInput !== 'object' || typeof toolInput.command !== 'string') return null;
  return toolInput.command.replace(/^[ \t\n]+|[ \t\n]+$/g, '');
}

function discoveryStopsBelow(top, dir) {
  for (let cur = dir; cur !== top; cur = path.dirname(cur)) {
    for (const entry of ['.git', 'HEAD']) {
      try {
        fs.lstatSync(path.join(cur, entry));
        return true;
      } catch (e) {
        if (!e || e.code !== 'ENOENT') return true;
      }
    }
  }
  return false;
}

function repairPlace(record, hookInput, refuseEnv) {
  try {
    if (!isV2Record(record) || !path.isAbsolute(record.git_dir)) return null;
    if ((refuseEnv || []).some((name) => process.env[name] !== undefined)) return null;
    const projectDir = process.env.CLAUDE_PROJECT_DIR;
    const cwd = hookInput && hookInput.cwd;
    if (!nonEmptyString(projectDir) || !nonEmptyString(cwd) || !path.isAbsolute(cwd)) return null;
    const top = fs.realpathSync(projectDir);
    const realCwd = fs.realpathSync(cwd);
    if (realCwd !== top && !isInside(top, realCwd)) return null;
    if (discoveryStopsBelow(top, realCwd)) return null;
    const commonDir = fs.realpathSync(record.git_dir);
    if (!isLinkedWorktreeOf(commonDir, top)) return null;
    return { commonDir, top, cwd };
  } catch (_e) {
    return null;
  }
}

function repairSkip(hook, verdict, hookInput, sessionId, refuseEnv) {
  try {
    if (!verdict || verdict.ok || !isPinDrift(verdict.reason) || isNeverBypassHook(hook)) return false;
    const command = repairCommand(hookInput);
    if (command === null) return false;
    const record = loadIntegrityRecord(sessionId);
    if (!repairLiterals(record).includes(command)) return false;
    const place = repairPlace(record, hookInput, refuseEnv);
    if (!place) return false;
    return appendBypassAudit(place.commonDir, `${JSON.stringify({
      ts: new Date().toISOString(),
      session: sessionNameFromProc(),
      session_id: sessionId || null,
      cwd: place.cwd,
      worktree: place.top,
      hook_paths: [resolveReal(hook)],
      via: 'repair-literal',
      command,
    })}\n`);
  } catch (_e) {
    return false;
  }
}

function repairHint(sessionId, hookInput, refuseEnv) {
  try {
    if (repairCommand(hookInput) === null) return '';
    const record = loadIntegrityRecord(sessionId);
    if (!repairPlace(record, hookInput, refuseEnv)) return '';
    const literals = repairLiterals(record);
    return literals.length
      ? ` In-session repair: run exactly one of these, alone, from this worktree: ${literals.join(' | ')}.`
      : '';
  } catch (_e) {
    return '';
  }
}

const CONFIRMED_CHANGE = /^(?:disk bytes are |pinned blob is not on )/;
const PLAIN_NAME = /^[\w./@+-]+$/;

function closingLine(relPath, reason, hookInput) {
  if (!hookInput || hookInput.hook_event_name !== 'PreToolUse' || !CONFIRMED_CHANGE.test(reason)) return '';
  if (![relPath, hookInput.tool_name].every((name) => typeof name === 'string' && PLAIN_NAME.test(name))) return '';
  return ' Try the repair, if one is named, and the same call once more. If it is refused again, end your turn with '
    + 'exactly this line, so that whoever gave you the work sees it: '
    + `BLOCKED hook-integrity: ${relPath} changed, ${hookInput.tool_name} refused`;
}

function denyIntegrityMismatch(scriptPath, relPath, rawReason, sessionId, hookInput, refuseEnv) {
  const neverBypassed = typeof rawReason === 'string' && rawReason.indexOf(NEVER_BYPASS_PREFIX) === 0;
  const reason = neverBypassed ? rawReason.slice(NEVER_BYPASS_PREFIX.length) : rawReason;
  const repair = () => (neverBypassed || isNeverBypassHook(scriptPath) ? '' : repairHint(sessionId, hookInput, refuseEnv));
  const bypassHint = neverBypassed
    ? `${NEVER_BYPASS_PREFIX}this hook is never bypassed; its edit takes effect for new sessions after it merges.`
    : `Legitimate mid-session hook edit: rerun with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 set in the LAUNCHING shell. ${BYPASS_SCOPE}`;
  if (typeof reason === 'string' && reason.indexOf(PUBLISH_WINDOW_DENY) === 0) {
    process.stderr.write(
      `run-hook-with-bash: DENY ${path.basename(scriptPath)} — the session's hook-integrity record is `
      + `mid-publication and could not be read, so nothing vouches for ${relPath} `
      + `(${reason.slice(PUBLISH_WINDOW_DENY.length)}). An absent record used to read as "no opinion" `
      + 'and allow, which is how a reader in this window skipped verification entirely. Retry once the '
      + 'publishing process has finished; if it died, the incumbent record is beside the missing one as '
      + 'a .old-* file. Legitimate mid-session hook edit: rerun with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 '
      + `set in the LAUNCHING shell. ${BYPASS_SCOPE}\n`,
    );
    return;
  }
  if (typeof reason === 'string' && reason.indexOf(MISSING_RECORD_DENY) === 0) {
    process.stderr.write(
      `run-hook-with-bash: DENY ${path.basename(scriptPath)} — the session's hook-integrity record is missing, `
      + `empty or unreadable (${reason.slice(MISSING_RECORD_DENY.length)}) although record-hook-integrity.sh ran `
      + `this session, so nothing vouches for ${relPath}. A record that disappears mid-session is `
      + 'not "no opinion": deleting it used to switch verification off. Start a new session to record a fresh one; '
      + 'HIMMEL_HOOK_INTEGRITY_BYPASS_OK cannot apply without a record. Operator recovery from another terminal: '
      + `rm ${reason.slice(MISSING_RECORD_DENY.length).replace(/\.json$/, RECORDER_MARKER_SUFFIX)} (the recorder marker) `
      + 'to fail open for this session, or re-run record-hook-integrity.sh with the session id.\n',
    );
    return;
  }
  if (typeof reason === 'string' && reason.indexOf(ESCAPES_PROJECT_DENY) === 0) {
    process.stderr.write(
      `run-hook-with-bash: DENY ${path.basename(scriptPath)} — the hook path is spelled inside the project `
      + `(${relPath}) but ${reason.slice(ESCAPES_PROJECT_DENY.length)}, so no session pin can vouch for it. `
      + 'Point the hook at a script inside the project; HIMMEL_HOOK_INTEGRITY_BYPASS_OK does not apply to a path that leaves it.\n',
    );
    return;
  }
  if (typeof reason === 'string' && reason.indexOf(SOURCED_DENY) === 0) {
    process.stderr.write(
      `run-hook-with-bash: DENY ${path.basename(scriptPath)} — a file it sources or starts (${relPath}) cannot be vouched for: `
      + `${reason.slice(SOURCED_DENY.length)}. A guard runs every lib it sources, so an unverified lib is an `
      + 'unverified guard. '
      + `${neverBypassed ? bypassHint : `Legitimate mid-session lib edit: rerun with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 set in the LAUNCHING shell. ${BYPASS_SCOPE}${repair()}`}\n`,
    );
    return;
  }
  if (reason === CHANGED_DENY) {
    process.stderr.write(
      `run-hook-with-bash: DENY ${path.basename(scriptPath)} — ${relPath} changed while the check ran, so its answer does not count. `
      + 'An update that arrives at this moment does this too. Try the same call again.\n',
    );
    return;
  }
  if (typeof reason === 'string' && reason.indexOf(UNWALKABLE_DENY) === 0) {
    process.stderr.write(
      `run-hook-with-bash: DENY ${path.basename(scriptPath)} — the hook path (${relPath}) could not be walked `
      + `(${reason.slice(UNWALKABLE_DENY.length)}), so which pins bind it is unknown. `
      + 'Point the hook at a path with no link loop and readable directories.\n',
    );
    return;
  }
  process.stderr.write(
    `run-hook-with-bash: DENY ${path.basename(scriptPath)} — on-disk content no longer matches the `
    + `git-committed version pinned at session start (${relPath}). A guard that fails this check cannot `
    + 'be trusted to run tampered, so the tool call it would have evaluated is refused instead. '
    + (reason ? `Re-pin refused: ${reason}. ` : '')
    + `${bypassHint}${repair()}${closingLine(relPath, reason, hookInput)}\n`,
  );
}

const WATCHDOG_REL = 'scripts/hooks/auto-arm-on-cap.sh';
const WATCHDOG_NOTICE_SUFFIX = '.watchdog-skip-notified';
const DENY_PREFIX_CLASS = {
  [PUBLISH_WINDOW_DENY]: 'deny',
  [MISSING_RECORD_DENY]: 'deny',
  [ESCAPES_PROJECT_DENY]: 'deny',
  [UNWALKABLE_DENY]: 'deny',
  [CHANGED_DENY]: 'deny',
  [SOURCED_DENY]: 'drift',
};

function isPinDrift(reason) {
  if (typeof reason !== 'string') return true;
  return !Object.keys(DENY_PREFIX_CLASS).some((p) => DENY_PREFIX_CLASS[p] === 'deny' && reason.indexOf(p) === 0);
}

function isProjectMember(scriptPath, rel) {
  const projectDir = process.env.CLAUDE_PROJECT_DIR;
  if (!projectDir || !scriptPath) return false;
  const lexical = normalize(path.resolve(scriptPath)) === `${normalize(path.resolve(projectDir))}/${rel}`;
  const resolved = normalize(resolveReal(scriptPath)) === `${normalize(resolveReal(projectDir))}/${rel}`;
  return lexical && resolved;
}

function isWatchdogMember(scriptPath) {
  return isProjectMember(scriptPath, WATCHDOG_REL);
}

function takeWatchdogSkipNotice(sessionId, text) {
  const recordPath = integrityRecordPath(sessionId);
  if (!recordPath) return null;
  try {
    fs.writeFileSync(recordPath.replace(/\.json$/, WATCHDOG_NOTICE_SUFFIX), 'notified\n', { flag: 'wx' });
  } catch (_e) {
    return null;
  }
  return text;
}

module.exports = {
  DENY_PREFIX_CLASS,
  LOCK_MAX_WAIT_MS,
  LOCK_POLL_MS,
  NEVER_BYPASS_HOOKS,
  PIN_DIRS,
  RUNNER_LIBS,
  SAFE_SESSION_ID,
  acquireRecordLock,
  changedVerdict,
  denyIntegrityMismatch,
  gitBlobSha1,
  hookIntegrityDir,
  integrityRecordPath,
  isNeverBypassHook,
  isPinDrift,
  isProjectMember,
  isV2Record,
  isWatchdogMember,
  loadIntegrityRecord,
  pathLocality,
  persistIntegrityRecord,
  reclaimIfDead,
  releaseRecordLock,
  repairCommand,
  repairLiterals,
  repairPlace,
  repairSkip,
  sourcedClosure,
  takeUnvouchedNotice,
  takeWatchdogSkipNotice,
  verifyProjectHookIntegrity,
  verifyRunnerLibs,
};
