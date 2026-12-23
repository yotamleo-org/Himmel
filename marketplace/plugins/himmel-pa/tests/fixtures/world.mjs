import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { homedir, tmpdir, userInfo } from 'node:os';
import { basename, dirname, join } from 'node:path';

export const SRC = process.env.HIMMEL_PA_SRC ?? new URL('../../src/', import.meta.url).pathname;
export const BOOT = 'boot-1';
export const OWNER_UID = process.getuid();

export const sha = (path) => (existsSync(path) ? createHash('sha256').update(readFileSync(path)).digest('hex') : 'absent');

export function refuseRealPaths(paths) {
  const home = userInfo().homedir;
  const real = [
    join(home, '.local', 'state'),
    `/run/user/${OWNER_UID}`,
    join(home, '.claude'),
    join(home, '.t3'),
  ];
  const under = (candidate) => real.some((root) => candidate === root || candidate.startsWith(`${root}/`));
  for (const path of Object.values(paths)) {
    if (under(path)) throw new Error(`fixture path under a real directory: ${path}`);
    const resolved = realpathSync(existsSync(path) ? path : dirname(path));
    if (under(resolved)) throw new Error(`fixture path under a real directory: ${resolved}`);
  }
}

export function makeWorld() {
  const root = mkdtempSync(join(tmpdir(), 'himmel-pa-'));
  const paths = {
    registryPath: join(root, 'managed-runs', 'registry.json'),
    sessionsDir: join(root, 'sessions'),
    procRoot: join(root, 'proc'),
    t3UserData: join(root, 't3', 'userdata'),
    runtimeDir: join(root, 'run', 'pa-broker'),
  };
  mkdirSync(dirname(paths.registryPath), { recursive: true, mode: 0o700 });
  mkdirSync(paths.sessionsDir, { recursive: true });
  mkdirSync(join(paths.procRoot, 'sys', 'kernel', 'random'), { recursive: true });
  mkdirSync(join(paths.t3UserData, 'provider-processes'), { recursive: true });
  mkdirSync(paths.runtimeDir, { recursive: true, mode: 0o700 });
  writeFileSync(join(paths.procRoot, 'sys', 'kernel', 'random', 'boot_id'), `${BOOT}\n`);
  refuseRealPaths(paths);
  const world = {
    root,
    ...paths,
    logPath: join(dirname(paths.registryPath), 'registrations.log'),
    cleanup: () => rmSync(root, { recursive: true, force: true }),
    addProc({ pid, ppid = 1, start, uid = OWNER_UID, cmdline = [] }) {
      const dir = join(paths.procRoot, String(pid));
      mkdirSync(dir, { recursive: true });
      const tail = Array.from({ length: 18 }, (_, i) => (i === 17 ? String(start) : '0')).join(' ');
      writeFileSync(join(dir, 'stat'), `${pid} (proc) S ${ppid} ${tail}\n`);
      writeFileSync(join(dir, 'status'), `Name:\tproc\nUid:\t${uid}\t${uid}\t${uid}\t${uid}\n`);
      writeFileSync(join(dir, 'cmdline'), cmdline.length ? `${cmdline.join('\0')}\0` : '');
    },
    removeProc(pid) {
      rmSync(join(paths.procRoot, String(pid)), { recursive: true, force: true });
    },
    addSession({ pid, sessionId, procStart, entrypoint = 't3-code', file = `${pid}.json` }) {
      writeFileSync(
        join(paths.sessionsDir, file),
        JSON.stringify({ pid, sessionId, procStart: String(procStart), entrypoint, pidDomain: 'linux:fixture:pid:[1]' }),
      );
    },
    addT3Server({ pid = 100, start = 1000, hostname = 'host-1', file = 'owner.json' } = {}) {
      world.addProc({ pid, ppid: 1, start, cmdline: ['/usr/bin/t3', 'serve'] });
      writeFileSync(
        join(paths.t3UserData, 'provider-processes', file),
        JSON.stringify({ version: 1, hostname, owner: { pid, startTime: `${BOOT}:${start}` }, processes: [] }),
      );
    },
    setRegistry(runs, { revision = 7, mode = 0o600 } = {}) {
      writeFileSync(paths.registryPath, JSON.stringify({ schema: 1, revision, runs }, null, 2), { mode });
    },
    readRegistry: () => JSON.parse(readFileSync(paths.registryPath, 'utf8')),
    readLog: () => (existsSync(world.logPath) ? readFileSync(world.logPath, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l)) : []),
    hashes: () => ({ registry: sha(paths.registryPath), log: sha(world.logPath) }),
  };
  return world;
}

export function makeRun(runId, overrides = {}) {
  return {
    runId,
    role: 'chief',
    logicalName: `${runId}-chief`,
    generation: 1,
    predecessorRunId: null,
    parentRunId: null,
    t3: { hostId: 'host-1', projectId: 'project-1', threadId: `thread-${runId}` },
    provider: { kind: 'claude', instanceId: 'claudeAgent_fixture', conversationId: `conv-${runId}` },
    lastProcess: { pid: 1, procStart: '1', pidDomain: 'linux:fixture:pid:[1]', seenAt: '2026-11-24T21:00:00Z' },
    state: 'registered',
    stateReason: null,
    registeredAt: '2026-11-24T20:58:00Z',
    updatedAt: '2026-11-24T21:00:00Z',
    ...overrides,
  };
}

export const TOPOLOGY = { server: { pid: 100, start: 1000 }, provider: { pid: 200, start: 2000 }, shim: { pid: 300, start: 3000 } };

export function standardWorld({ conv = 'conv-run-1', threadId = 'thread-run-1', providerCmd, runs } = {}) {
  const world = makeWorld();
  const { server, provider, shim } = TOPOLOGY;
  world.addT3Server({ pid: server.pid, start: server.start });
  world.addProc({ pid: provider.pid, ppid: server.pid, start: provider.start, cmdline: providerCmd ?? ['/usr/bin/claude', '--resume', conv] });
  world.addProc({ pid: shim.pid, ppid: provider.pid, start: shim.start, cmdline: ['node', 'shim.mjs'] });
  world.addSession({ pid: provider.pid, sessionId: conv, procStart: provider.start });
  world.setRegistry(runs ?? { 'run-1': makeRun('run-1') });
  const attestMap = { [`${provider.pid}:${provider.start}`]: { held: true, threadId } };
  const sources = (extra = {}) => ({
    registryPath: world.registryPath,
    sessionsDir: world.sessionsDir,
    procRoot: world.procRoot,
    t3UserData: world.t3UserData,
    runtimeDir: world.runtimeDir,
    attest: async (pid, start) => attestMap[`${pid}:${start}`] ?? { held: false, threadId: null },
    ...extra,
  });
  const evidence = (extra = {}) => ({ pid: shim.pid, uid: OWNER_UID, gid: 0, procStart: String(shim.start), procStartAfter: String(shim.start), ...extra });
  return { world, sources, evidence, attestMap, ...TOPOLOGY };
}

export async function barrier(file, who, count, boundMs = 1000) {
  writeFileSync(`${file}.${who}`, '');
  const prefix = `${basename(file)}.`;
  const end = Date.now() + boundMs;
  while (Date.now() < end) {
    if (readdirSync(dirname(file)).filter((name) => name.startsWith(prefix)).length >= count) return true;
    await new Promise((done) => setTimeout(done, 10));
  }
  return false;
}

export const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
export const realHome = homedir;
