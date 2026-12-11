import * as realFs from 'node:fs';
import { spawn } from 'node:child_process';
import { basename, dirname, join } from 'node:path';

const fsOf = (sources) => sources.fs ?? realFs;
const ownerUid = () => process.getuid();
const refuse = (reason, extra = {}) => ({ refuse: true, reason, ...extra });
const unavailable = (detail) => refuse('unavailable', { detail });

function readText(fs, path) {
  try {
    return fs.readFileSync(path, 'utf8');
  } catch {
    return null;
  }
}

function readJson(fs, path) {
  const text = readText(fs, path);
  if (text === null) return null;
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

export function readStat(procRoot, pid, fs = fsOf({})) {
  const text = readText(fs, join(procRoot, String(pid), 'stat'));
  if (text === null) return null;
  const close = text.lastIndexOf(')');
  if (close < 0) return null;
  const fields = text.slice(close + 2).trim().split(' ');
  const ppid = Number(fields[1]);
  const procStart = fields[19];
  if (!Number.isInteger(ppid) || !/^\d+$/.test(procStart ?? '')) return null;
  return { pid: Number(pid), ppid, procStart };
}

function readUid(procRoot, pid, fs) {
  const text = readText(fs, join(procRoot, String(pid), 'status'));
  const match = text === null ? null : /^Uid:\s+(\d+)/m.exec(text);
  return match ? Number(match[1]) : null;
}

function readCmdline(procRoot, pid, fs) {
  const text = readText(fs, join(procRoot, String(pid), 'cmdline'));
  if (text === null) return null;
  return text.split('\0').filter((part) => part !== '');
}

export function providerKind(procRoot, pid, fs = fsOf({})) {
  const argv = readCmdline(procRoot, pid, fs);
  if (!argv || argv.length === 0) return null;
  let name = basename(argv[0]);
  if ((name === 'node' || name === 'bun') && argv[1]) name = basename(argv[1]);
  return ['claude', 'codex', 'gemini'].includes(name) ? name : 'unknown';
}

export function readSession(sessionsDir, pid, fs = fsOf({})) {
  const record = readJson(fs, join(sessionsDir, `${pid}.json`));
  return validSession(record);
}

function validSession(record) {
  if (!record || typeof record !== 'object') return null;
  if (!Number.isInteger(record.pid) || typeof record.sessionId !== 'string') return null;
  if (typeof record.procStart !== 'string') return null;
  return record;
}

function listSessions(sessionsDir, fs) {
  let names;
  try {
    names = fs.readdirSync(sessionsDir);
  } catch {
    return null;
  }
  const seen = new Map();
  let conflict = false;
  const records = names
    .filter((name) => name.endsWith('.json'))
    .map((name) => validSession(readJson(fs, join(sessionsDir, name))))
    .filter((record) => {
      if (!record) return false;
      const key = JSON.stringify([record.pid, record.procStart, record.sessionId]);
      if (seen.has(key)) {
        if (seen.get(key) !== record.entrypoint) conflict = true;
        return false;
      }
      seen.set(key, record.entrypoint);
      return true;
    });
  return conflict ? null : records;
}

function isLive(sources, record) {
  const stat = readStat(sources.procRoot, record.pid, fsOf(sources));
  return stat !== null && stat.procStart === record.procStart;
}

export function t3Server(sources) {
  const fs = fsOf(sources);
  const dir = join(sources.t3UserData, 'provider-processes');
  let names;
  try {
    names = fs.readdirSync(dir);
  } catch {
    return null;
  }
  const bootId = readText(fs, join(sources.procRoot, 'sys', 'kernel', 'random', 'boot_id'))?.trim();
  if (!bootId) return null;
  const found = [];
  for (const name of names.filter((n) => n.endsWith('.json'))) {
    const record = readJson(fs, join(dir, name));
    const owner = record?.owner;
    if (!owner || !Number.isInteger(owner.pid) || typeof owner.startTime !== 'string') continue;
    const [boot, ticks] = owner.startTime.split(':');
    const stat = readStat(sources.procRoot, owner.pid, fs);
    if (boot === bootId && stat && stat.procStart === ticks) {
      found.push({ pid: owner.pid, procStart: ticks, hostId: record.hostname ?? null });
    }
  }
  return found.length === 1 ? found[0] : null;
}

function conversationFlags(argv) {
  const ids = [];
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    const eq = /^--(?:session-id|resume)=(.*)$/.exec(arg);
    if (eq) ids.push(eq[1]);
    else if ((arg === '--session-id' || arg === '--resume') && argv[i + 1] !== undefined) ids.push(argv[++i]);
  }
  return ids;
}

const STATES = ['registered', 'pending', 'fenced', 'retired'];
const FENCE_REASONS = ['two-resumers', 'conversation-changed'];
const isText = (value) => typeof value === 'string' && value !== '';

function validRun(run, key) {
  return (
    run !== null &&
    typeof run === 'object' &&
    isText(run.runId) &&
    run.runId === key &&
    Number.isSafeInteger(run.generation) &&
    run.generation >= 0 &&
    isText(run.role) &&
    isText(run.logicalName) &&
    STATES.includes(run.state) &&
    (run.state !== 'fenced' || FENCE_REASONS.includes(run.stateReason)) &&
    isText(run.t3?.hostId) &&
    isText(run.t3?.threadId) &&
    isText(run.provider?.conversationId)
  );
}

export function loadRegistry(sources) {
  if (!sources.registryPath) return refuse('registry-path-required');
  const fs = fsOf(sources);
  const path = sources.registryPath;
  let fd;
  try {
    const dirStat = fs.lstatSync(dirname(path));
    if (dirStat.isSymbolicLink() || dirStat.uid !== ownerUid() || (dirStat.mode & 0o077) !== 0) return unavailable('registry-dir');
    fd = fs.openSync(path, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
    const stat = fs.fstatSync(fd);
    if (!stat.isFile() || stat.uid !== ownerUid() || (stat.mode & 0o077) !== 0) return unavailable('registry-file');
    const raw = fs.readFileSync(fd, 'utf8');
    const data = JSON.parse(raw);
    if (data.schema !== 1 || !Number.isInteger(data.revision) || !data.runs || typeof data.runs !== 'object') {
      return unavailable('registry-schema');
    }
    if (!Object.entries(data.runs).every(([key, run]) => validRun(run, key))) return unavailable('registry-run');
    return { ok: true, data };
  } catch (error) {
    return unavailable(error.code ?? 'malformed');
  } finally {
    if (fd !== undefined) fs.closeSync(fd);
  }
}

const nonRetired = (runs) => runs.filter((run) => run.state !== 'retired');

async function attestOf(sources, pid, procStart) {
  if (typeof sources.attest !== 'function') return null;
  const limit = sources.readTimeoutMs ?? 5000;
  let timer;
  try {
    const answer = await Promise.race([
      Promise.resolve(sources.attest(pid, procStart)),
      new Promise((resolve) => { timer = setTimeout(() => resolve(null), limit); }),
    ]);
    return answer && typeof answer === 'object' ? answer : null;
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

function findRun(registry, conv, threadId, server) {
  const runs = Object.values(registry.runs);
  const byConv = runs.filter((run) => run.provider?.conversationId === conv);
  const live = nonRetired(byConv);
  if (live.length > 1) return { ambiguous: true };
  if (live.length === 1) {
    const run = live[0];
    const clash = nonRetired(runs).filter(
      (other) => other.runId !== run.runId && other.t3?.hostId === run.t3?.hostId && other.t3?.threadId === run.t3?.threadId,
    );
    return clash.length > 0 ? { ambiguous: true } : { run, byConversation: true };
  }
  if (byConv.length > 0) return { run: byConv[0], retired: true };
  if (threadId === null || threadId === undefined) return {};
  const byThread = nonRetired(runs).filter((run) => run.t3?.threadId === threadId && run.t3?.hostId === server.hostId);
  if (byThread.length > 1) return { ambiguous: true };
  return byThread.length === 1 ? { run: byThread[0], byConversation: false } : {};
}

async function judgeProvider(P, sources, mode) {
  const fs = fsOf(sources);
  const stat = readStat(sources.procRoot, P.pid, fs);
  if (stat === null) return refuse('inconclusive');
  if (mode === 'holder') {
    const uid = readUid(sources.procRoot, P.pid, fs);
    if (uid === null) return refuse('inconclusive');
    if (uid !== ownerUid()) return refuse('peer-uid');
  }
  if (P.procStart !== undefined && P.procStart !== stat.procStart) return refuse('process-changed');
  const server = t3Server(sources);
  if (server === null) return refuse('parent-not-t3');
  if (stat.ppid !== server.pid) return refuse('parent-not-t3');
  const answer = await attestOf(sources, P.pid, stat.procStart);
  if (answer === null) return refuse('broker-unavailable');
  if (answer.held !== true) return refuse('nonce-missing');
  const threadId = answer.threadId ?? null;
  const kind = providerKind(sources.procRoot, P.pid, fs);
  if (kind === null) return refuse('inconclusive');
  if (kind !== 'claude') return refuse('sender-unsupported');
  const argv = readCmdline(sources.procRoot, P.pid, fs) ?? [];
  const argvIds = [...new Set(conversationFlags(argv))];
  const allSessions = listSessions(sources.sessionsDir, fs);
  if (allSessions === null) return refuse('inconclusive');
  const records = allSessions.filter((record) => record.pid === P.pid && record.procStart === stat.procStart);
  const recordIds = [...new Set(records.map((record) => record.sessionId))];
  if (argvIds.length > 1 || recordIds.length > 1) return refuse('shared-process');
  const session = records.find((record) => record.procStart === stat.procStart);
  if (!session) return refuse('inconclusive');
  const conv = session.sessionId;
  if (argvIds.length === 1 && argvIds[0] !== conv) return refuse('evidence-disagrees');
  const registry = loadRegistry(sources);
  if (!registry.ok) return registry;
  const found = findRun(registry.data, conv, threadId, server);
  if (found.ambiguous) return refuse('run-ambiguous');
  if (!found.run) return refuse('not-registered');
  if (found.retired) return refuse('retired');
  const run = found.run;
  if (!found.byConversation) {
    return refuse('conversation-changed', { proposal: { kind: 'fence', runId: run.runId, reason: 'conversation-changed' } });
  }
  if (threadId !== null && threadId !== run.t3?.threadId) return refuse('evidence-disagrees');
  const changed = run.state === 'fenced' && run.stateReason === 'conversation-changed';
  if (mode === 'holder' && changed) return refuse('conversation-changed');
  const others = allSessions.filter((record) => record.sessionId === conv && record.pid !== P.pid && isLive(sources, record));
  if (others.length > 0) {
    if (mode === 'holder') return refuse('two-resumers');
    if (run.state === 'fenced') return refuse('fenced');
    return refuse('two-resumers', { proposal: { kind: 'fence', runId: run.runId, reason: 'two-resumers' } });
  }
  if (run.state === 'fenced' && mode === 'call') {
    return refuse('fenced', changed ? {} : { proposal: { kind: 'unfence', runId: run.runId } });
  }
  return { ok: true, run, session, attest: { held: true, threadId }, pid: P.pid, procStart: stat.procStart };
}

export async function holderMatch(P, sources) {
  const verdict = await judgeProvider(P, sources, 'holder');
  if (!verdict.ok) return { refuse: true, reason: verdict.reason };
  return { runId: verdict.run.runId, state: verdict.run.state };
}

export async function resolveRun(evidence, sources) {
  if (!sources.registryPath) return refuse('registry-path-required');
  const fs = fsOf(sources);
  if (!evidence || !Number.isInteger(evidence.pid)) return refuse('inconclusive');
  if (evidence.uid !== ownerUid()) return refuse('peer-uid');
  if (evidence.procStartAfter !== undefined && evidence.procStartAfter !== evidence.procStart) return refuse('process-changed');
  const shim = readStat(sources.procRoot, evidence.pid, fs);
  if (shim === null) return refuse('inconclusive');
  if (shim.procStart !== evidence.procStart) return refuse('process-changed');
  const provider = readStat(sources.procRoot, shim.ppid, fs);
  if (provider === null) return refuse('inconclusive');
  const verdict = await judgeProvider({ pid: provider.pid, procStart: provider.procStart }, sources, 'call');
  if (verdict.ok) {
    const { runId, role, logicalName, generation } = verdict.run;
    const accepted = { accept: true, run: { runId, role, logicalName, generation } };
    return verdict.run.state === 'pending' ? { ...accepted, proposal: { kind: 'confirm', runId } } : accepted;
  }
  if (verdict.reason === 'broker-unavailable') return unavailable('broker-unavailable');
  return verdict;
}

export async function resolve({ by, value, registryPath, ...sources }) {
  const all = { ...sources, registryPath };
  if (!registryPath) return { ...refuse('registry-path-required'), run: null, sourceMode: 'fixture' };
  if (by === 'evidence') {
    const answer = await resolveRun(value, all);
    return { ...answer, run: answer.accept ? answer.run : null, sourceMode: 'fixture' };
  }
  const registry = loadRegistry(all);
  if (!registry.ok) return { ...registry, run: null, sourceMode: 'fixture' };
  const key = { runId: (run) => run.runId, logicalName: (run) => run.logicalName, threadId: (run) => run.t3?.threadId }[by];
  if (!key) return { ...refuse('unsupported-lookup'), run: null, sourceMode: 'fixture' };
  const matches = Object.values(registry.data.runs).filter((run) => key(run) === value);
  const live = nonRetired(matches);
  if (live.length > 1) return { ...refuse('run-ambiguous'), run: null, sourceMode: 'fixture' };
  const run = live[0] ?? matches.sort((a, b) => (b.generation ?? 0) - (a.generation ?? 0))[0] ?? null;
  const answer = { run, sourceMode: 'fixture', state: run ? run.state : null };
  return run && run.state === 'retired' ? { ...answer, reason: 'retired' } : answer;
}

const PERL_FLOCK_FD3 = 'use Time::HiRes qw(time); open(my $h, "+<&=", 3) or exit 1; my $end = time + shift; '
  + 'until (flock($h, 6)) { exit 1 unless $!{EWOULDBLOCK} || $!{EAGAIN}; '
  + 'exit 75 if time >= $end; select(undef, undef, undef, 0.05) }';

async function takeLock(fs, lockPath, timeoutMs) {
  let fd;
  try {
    fd = fs.openSync(lockPath, fs.constants.O_CREAT | fs.constants.O_RDWR | fs.constants.O_NOFOLLOW, 0o600);
  } catch (error) {
    return { refuse: error.code ?? 'lock-unavailable' };
  }
  const seconds = String(Math.max(1, Math.ceil(timeoutMs / 1000)));
  const lockWith = (bin, args) => new Promise((done) => {
    const child = spawn(bin, args, { stdio: ['ignore', 'ignore', 'ignore', fd] });
    child.on('error', (error) => done(error.code === 'ENOENT' ? null : -1));
    child.on('close', (status) => done(status ?? -1));
  });
  let code = await lockWith('/usr/bin/flock', ['-w', seconds, '-E', '75', '3']);
  if (code === null) code = await lockWith('/usr/bin/perl', ['-e', PERL_FLOCK_FD3, seconds]);
  if (code === 0) return { fd };
  fs.closeSync(fd);
  return { refuse: code === 75 ? 'registry-busy' : 'lock-unavailable' };
}

function ensureDir(fs, dir) {
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const stat = fs.lstatSync(dir);
  return !stat.isSymbolicLink() && stat.uid === ownerUid();
}

async function collect(kind, runId, reason, sources) {
  const fs = fsOf(sources);
  const registry = loadRegistry(sources);
  if (!registry.ok) return registry;
  const run = registry.data.runs[runId];
  if (!run) return refuse('not-registered');
  if (run.state === 'retired') return refuse('retired');
  if (kind === 'unfence' && run.state === 'fenced' && run.stateReason === 'conversation-changed') {
    return refuse('fenced-conversation-changed');
  }
  const conv = run.provider.conversationId;
  const listed = listSessions(sources.sessionsDir, fs);
  if (listed === null) return refuse('inconclusive');
  const sessions = listed.filter((record) => isLive(sources, record));
  const onConv = sessions.filter((record) => record.sessionId === conv);
  const processOf = (record) => ({ pid: record.pid, procStart: record.procStart });
  if (kind === 'unfence' || kind === 'confirm') {
    if (onConv.length !== 1) return refuse('evidence-contradicts');
    const verdict = await judgeProvider(processOf(onConv[0]), sources, 'holder');
    if (verdict.reason === 'broker-unavailable') return refuse('broker-unavailable');
    if (!verdict.ok || verdict.run.runId !== runId) return refuse('evidence-contradicts');
    return { evidence: { process: { ...processOf(onConv[0]), attest: verdict.attest } }, session: onConv[0] };
  }
  if (reason === 'two-resumers') {
    if (onConv.length < 2) return refuse('evidence-contradicts');
    return { evidence: { processes: onConv.map(processOf) } };
  }
  if (reason !== 'conversation-changed') return refuse('evidence-contradicts');
  for (const record of onConv) {
    const verdict = await judgeProvider(processOf(record), sources, 'holder');
    if (verdict.reason === 'broker-unavailable') return refuse('broker-unavailable');
    if (verdict.ok && verdict.run.runId === runId) return refuse('evidence-contradicts');
  }
  const server = t3Server(sources);
  if (server === null || server.hostId !== run.t3?.hostId) return refuse('evidence-contradicts');
  const claimants = [];
  for (const record of sessions.filter((other) => other.sessionId !== conv)) {
    if (providerKind(sources.procRoot, record.pid, fs) !== 'claude') continue;
    const answer = await attestOf(sources, record.pid, record.procStart);
    if (answer === null) return refuse('broker-unavailable');
    if (answer.held === true && answer.threadId === run.t3?.threadId) claimants.push(processOf(record));
  }
  if (claimants.length === 0) return refuse('evidence-contradicts');
  const fresh = listSessions(sources.sessionsDir, fs);
  if (fresh === null) return refuse('inconclusive');
  for (const record of fresh.filter((other) => other.sessionId === conv && isLive(sources, other))) {
    const verdict = await judgeProvider(processOf(record), sources, 'holder');
    if (verdict.reason === 'broker-unavailable') return refuse('broker-unavailable');
    if (verdict.ok && verdict.run.runId === runId) return refuse('evidence-contradicts');
  }
  return { evidence: { processes: claimants } };
}

function decide(kind, reason, run) {
  if (run.state === 'retired') return refuse('retired');
  if (kind === 'fence') {
    if (run.state === 'fenced') {
      if (run.stateReason === reason || run.stateReason === 'conversation-changed') return { noop: true };
      if (reason !== 'conversation-changed') return { noop: true };
    }
    return { state: 'fenced', stateReason: reason };
  }
  if (kind === 'unfence') {
    if (run.state !== 'fenced') return { noop: true };
    if (run.stateReason === 'conversation-changed') return refuse('fenced-conversation-changed');
    return { state: 'registered', stateReason: null };
  }
  if (run.state !== 'pending') return { noop: true };
  return { state: 'registered', stateReason: null };
}

function fsyncPath(fs, path, flags) {
  const fd = fs.openSync(path, flags);
  try {
    fs.fsyncSync(fd);
  } finally {
    fs.closeSync(fd);
  }
}

async function write(kind, runId, reason, sources) {
  const fs = fsOf(sources);
  const dir = dirname(sources.registryPath);
  const gathered = await collect(kind, runId, reason, sources);
  if (gathered.refuse) return gathered;
  await sources.beforeLock?.();
  if (!ensureDir(fs, dir)) return refuse('unavailable', { detail: 'registry-dir' });
  const lock = await takeLock(fs, join(dir, '.lock'), sources.lockTimeoutMs ?? 5000);
  if (lock.refuse) return refuse(lock.refuse);
  try {
    const registry = loadRegistry(sources);
    if (!registry.ok) return registry;
    await sources.afterRead?.();
    const run = registry.data.runs[runId];
    if (!run) return refuse('not-registered');
    if (kind === 'unfence' || kind === 'confirm') {
      const again = listSessions(sources.sessionsDir, fs);
      if (again === null) return refuse('inconclusive');
      const live = again.filter((record) => record.sessionId === run.provider.conversationId && isLive(sources, record));
      const only = gathered.session;
      if (live.length !== 1 || live[0].pid !== only.pid || live[0].procStart !== only.procStart) {
        return refuse('evidence-contradicts');
      }
    }
    const verdict = decide(kind, reason, run);
    if (verdict.refuse || verdict.noop) return verdict;
    const at = new Date().toISOString();
    const line = { kind, runId, logicalName: run.logicalName, generation: run.generation, at, ...gathered.evidence };
    if (kind === 'fence') line.reason = reason;
    const flags = fs.constants.O_WRONLY | fs.constants.O_APPEND | fs.constants.O_CREAT | fs.constants.O_NOFOLLOW;
    const logFd = fs.openSync(join(dir, 'registrations.log'), flags, 0o600);
    try {
      fs.writeSync(logFd, `${JSON.stringify(line)}\n`);
      fs.fsyncSync(logFd);
    } finally {
      fs.closeSync(logFd);
    }
    const next = { ...run, state: verdict.state, stateReason: verdict.stateReason, updatedAt: at };
    if (kind === 'confirm') {
      const session = gathered.session;
      next.lastProcess = { pid: session.pid, procStart: session.procStart, pidDomain: session.pidDomain ?? null, seenAt: at };
    }
    const data = { ...registry.data, revision: registry.data.revision + 1, runs: { ...registry.data.runs, [runId]: next } };
    const tmp = join(dir, `.registry.${process.pid}.tmp`);
    fs.writeFileSync(tmp, `${JSON.stringify(data, null, 2)}\n`, { mode: 0o600 });
    fsyncPath(fs, tmp, fs.constants.O_RDONLY);
    fs.renameSync(tmp, sources.registryPath);
    fsyncPath(fs, dir, fs.constants.O_RDONLY);
    return { written: true, revision: data.revision };
  } finally {
    fs.closeSync(lock.fd);
  }
}

export const fence = (runId, reason, sources) => write('fence', runId, reason, sources);
export const unfence = (runId, sources) => write('unfence', runId, undefined, sources);
export const confirm = (runId, sources) => write('confirm', runId, undefined, sources);

export async function applyProposal(proposal, sources) {
  const kind = proposal?.kind;
  let result;
  if (kind === 'fence' && ['two-resumers', 'conversation-changed'].includes(proposal.reason)) {
    result = await fence(proposal.runId, proposal.reason, sources);
  } else if (kind === 'unfence') {
    result = await unfence(proposal.runId, sources);
  } else if (kind === 'confirm') {
    result = await confirm(proposal.runId, sources);
  } else {
    result = { dropped: true, reason: 'kind-not-written' };
  }
  if (result.refuse || result.dropped) {
    process.stderr.write(`himmel-pa: proposal dropped kind=${kind} reason=${result.reason ?? result.dropped}\n`);
  }
  return result;
}

const INTERPRETERS = ['bash', 'sh', 'node', 'python3', 'env'];

export function admitStart({ pid, uid, procStart, wrapper }, sources) {
  const fs = fsOf(sources);
  if (uid !== ownerUid()) return refuse('peer-uid');
  const stat = readStat(sources.procRoot, pid, fs);
  if (stat === null) return refuse('inconclusive');
  if (procStart !== undefined && procStart !== stat.procStart) return refuse('process-changed');
  const server = t3Server(sources);
  if (server === null || stat.ppid !== server.pid) return refuse('parent-not-t3');
  const argv = readCmdline(sources.procRoot, pid, fs);
  if (argv === null || typeof wrapper !== 'string' || wrapper === '') return refuse('wrapper-mismatch');
  const named = argv[0] === wrapper || (argv[1] === wrapper && INTERPRETERS.includes(basename(argv[0])));
  return named ? { ok: true } : refuse('wrapper-mismatch');
}

export function reattestScan(sources) {
  const fs = fsOf(sources);
  const server = t3Server(sources);
  if (server === null) return { pairs: [] };
  const pairs = [];
  for (const record of listSessions(sources.sessionsDir, fs) ?? []) {
    if (record.entrypoint !== 't3-code' || !isLive(sources, record)) continue;
    const stat = readStat(sources.procRoot, record.pid, fs);
    if (stat.ppid !== server.pid || providerKind(sources.procRoot, record.pid, fs) !== 'claude') continue;
    pairs.push({ pid: record.pid, procStart: record.procStart });
  }
  return { pairs };
}
