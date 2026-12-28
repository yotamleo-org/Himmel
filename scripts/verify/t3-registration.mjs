#!/usr/bin/env node
/*
# standalone-cli: chief — independent registration proof, run on the station before a GO
*/
import { spawn, spawnSync } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const USAGE = `usage: t3-registration.mjs [--required --head <sha>] [--receipt <path>]
         [--dist <AppImage>] [--dist-sha256 <hex>] [--assets-home <dir>]
  fixture only, refused with --required: --dist <dir holding a "t3" node stub>,
         --repo <git dir>, --bwrap <path>, --deadline-ms <n>, --startup-ms <n>
exit: 0 PASS (a fixture run says FIXTURE_PASS), 1 FAIL, 2 usage, 3 BLOCKED, 130/143 interrupted`;

const SELF = fileURLToPath(import.meta.url);
const PROFILES = ['design', 'creative'];
const IDS = PROFILES.map((p) => `codex_${p}`);
const MARK = 'T3REG ';
const MCP_MS = 5000;
const CLI_MS = 20000;
const SETTLE_MS = 1500;

class Stop extends Error {
  constructor(verdict, category, detail = '') {
    super(`${category}: ${detail}`);
    Object.assign(this, { verdict, category, detail });
  }
}
const fail = (category, detail) => { throw new Stop('FAIL', category, detail); };
const blocked = (category, detail) => { throw new Stop('BLOCKED', category, detail); };
const sha256 = (data) => createHash('sha256').update(data).digest('hex');
const readJson = (file) => JSON.parse(fs.readFileSync(file, 'utf8'));
const writeJson = (file, value) => fs.writeFileSync(file, `${JSON.stringify(value, null, 2)}\n`, { mode: 0o600 });
const mkdir = (dir) => { fs.mkdirSync(dir, { recursive: true, mode: 0o700 }); return dir; };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const last = (text) => text.trim().split('\n').slice(-3).join(' | ');
const ignoreGone = (fn) => { try { fn(); } catch (error) { if (error.code !== 'ESRCH') throw error; } };
const killGroup = (child, sig) => { if (child.pid) ignoreGone(() => process.kill(-child.pid, sig)); };

function fileSha(file) {
  const hash = createHash('sha256');
  const fd = fs.openSync(file, 'r');
  const buffer = Buffer.alloc(1 << 20);
  for (let n; (n = fs.readSync(fd, buffer, 0, buffer.length, null)) > 0;) hash.update(buffer.subarray(0, n));
  fs.closeSync(fd);
  return hash.digest('hex');
}

function treeSha(root) {
  const hash = createHash('sha256');
  const walk = (dir) => {
    for (const name of fs.readdirSync(dir).sort()) {
      if (name === '.git') continue;
      const full = path.join(dir, name);
      const stat = fs.lstatSync(full);
      const rel = path.relative(root, full);
      if (stat.isSymbolicLink()) hash.update(`l ${rel} ${fs.readlinkSync(full)}\n`);
      else if (stat.isDirectory()) { hash.update(`d ${rel}\n`); walk(full); } else hash.update(`f ${rel} ${fileSha(full)}\n`);
    }
  };
  walk(root);
  return hash.digest('hex');
}

function parseArgs(argv) {
  const out = {};
  const flags = ['required', 'help', 'head', 'receipt', 'dist', 'dist-sha256', 'assets-home', 'repo', 'bwrap', 'deadline-ms', 'startup-ms', 'inner'];
  const usage = (detail) => { throw new Stop('USAGE', 'USAGE', `${detail}\n${USAGE}`); };
  for (let i = 0; i < argv.length; i += 1) {
    const name = argv[i].replace(/^--/, '');
    if (!argv[i].startsWith('--') || !flags.includes(name)) usage(`unknown argument ${argv[i]}`);
    if (name === 'required' || name === 'help') out[name] = true;
    else if (!argv[i + 1] || argv[i + 1].startsWith('--')) usage(`${argv[i]} needs a value`);
    else out[name] = argv[++i];
  }
  if (out.inner && Object.keys(out).length !== 1) usage('--inner takes no other flag');
  if (out.required) {
    if (!/^[0-9a-f]{7,40}$/.test(out.head ?? '')) usage('--required needs --head <sha>');
    for (const seam of ['repo', 'bwrap', 'deadline-ms', 'startup-ms']) {
      if (out[seam] !== undefined) usage(`--${seam} is a fixture flag, refused with --required`);
    }
  }
  return out;
}

function which(name) {
  for (const dir of (process.env.PATH ?? '').split(path.delimiter)) {
    const candidate = path.join(dir, name);
    try {
      fs.accessSync(candidate, fs.constants.X_OK);
      if (fs.statSync(candidate).isFile()) return candidate;
    } catch { continue; }
  }
  return null;
}

function findDist(args) {
  let dist = args.dist;
  if (!dist) {
    const launcher = which('t3');
    if (!launcher) blocked('NO_BINARY', 'no t3 on PATH');
    const head = fs.readFileSync(launcher).subarray(0, 4096).toString('utf8');
    dist = /^app='([^'\n]+)'$/m.exec(head)?.[1];
    if (!dist) blocked('UNSUPPORTED_DIST', 'the t3 launcher names no AppImage; pass --dist');
  }
  if (!fs.existsSync(dist)) blocked('NO_BINARY', 'the T3 distribution is not there');
  const fixture = fs.statSync(dist).isDirectory();
  if (fixture && args.required) blocked('NO_BINARY', '--required needs a real AppImage, not a stub directory');
  if (fixture && !fs.existsSync(path.join(dist, 't3'))) blocked('NO_BINARY', 'the stub directory has no t3');
  return { dist: path.resolve(dist), fixture };
}

function stageDist(args, found, scratch) {
  const target = path.join(mkdir(path.join(scratch, 'dist')), found.fixture ? 'stub' : 'app.AppImage');
  const sourceSha = found.fixture ? treeSha(found.dist) : fileSha(found.dist);
  if (found.fixture) fs.cpSync(found.dist, target, { recursive: true, verbatimSymlinks: true });
  else { fs.copyFileSync(found.dist, target); fs.chmodSync(target, 0o500); }
  const stagedSha = found.fixture ? treeSha(target) : fileSha(target);
  if (stagedSha !== sourceSha) fail('DIGEST_MISMATCH', 'the staged distribution differs from its source');
  if (args['dist-sha256'] !== undefined && args['dist-sha256'] !== stagedSha) fail('DIGEST_MISMATCH', 'the distribution is not the expected build');
  return { path: target, sha256: stagedSha };
}

function git(repo, argv, options = {}) {
  const env = { ...process.env };
  for (const key of ['GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE', 'GIT_COMMON_DIR', 'GIT_OBJECT_DIRECTORY']) delete env[key];
  return spawnSync('git', ['-C', repo, ...argv], { env, maxBuffer: 1 << 29, timeout: CLI_MS, ...options });
}

function stageRepo(args, scratch) {
  const source = path.resolve(args.repo ?? path.join(path.dirname(SELF), '..', '..'));
  const resolved = git(source, ['rev-parse', '--verify', `${args.head ?? 'HEAD'}^{commit}`], { encoding: 'utf8' });
  if (resolved.status !== 0) fail('BAD_HEAD', `cannot resolve ${args.head ?? 'HEAD'}`);
  const head = resolved.stdout.trim();
  if (args.head && /^[0-9a-f]+$/.test(args.head) && !head.startsWith(args.head)) fail('BAD_HEAD', `${args.head} names a ref, not that commit`);
  const tar = git(source, ['archive', '--format=tar', head]);
  if (tar.status !== 0) fail('BAD_HEAD', 'git archive failed');
  const dir = mkdir(path.join(scratch, 'repo'));
  if (spawnSync('tar', ['-x', '-C', dir], { input: tar.stdout, timeout: CLI_MS }).status !== 0) fail('BAD_HEAD', 'cannot unpack the head');
  return { dir, head };
}

function repoJson(repo, file) {
  const full = path.join(repo, file);
  if (!fs.existsSync(full) || fs.realpathSync(full) !== path.join(fs.realpathSync(repo), file)) fail('BAD_HEAD', `${file} is a link or missing`);
  return readJson(full);
}

function stageAssets(repo, assetsHome, scratch) {
  const home = mkdir(path.join(scratch, 'home'));
  const registryFile = path.join(repo, 'scripts/t3/antigravity-profiles.json');
  if (!fs.lstatSync(registryFile, { throwIfNoEntry: false })) return { sha256: sha256(''), pins: 0, plugins: 0 };
  const registry = repoJson(repo, 'scripts/t3/antigravity-profiles.json');
  const catalog = repoJson(repo, 'scripts/lanes/plugin-profiles.json');
  const codexFile = 'scripts/codex/codex-profiles.json';
  const profiles = fs.existsSync(path.join(repo, codexFile))
    ? Object.values(repoJson(repo, codexFile).profiles).map((profile) => profile.fromAgy ? registry.profiles[profile.fromAgy] : profile)
    : PROFILES.map((name) => registry.profiles[name]);
  const digest = createHash('sha256');
  const cache = mkdir(path.join(home, '.himmel/cache/agy-skills'));
  const pins = new Set();
  const plugins = new Set();
  for (const profile of profiles.filter(Boolean)) {
    for (const pin of [...(profile.pinnedSkills ?? []), ...(profile.rootPinnedSkills ?? [])]) {
      const dir = `${path.basename(pin.repo, '.git')}@${pin.commit}`;
      if (!/^[A-Za-z0-9._-]+@[0-9a-f]{40}$/.test(dir)) fail('BAD_PIN', 'a pin is not a repository name and a full commit id');
      pins.add(dir);
    }
    for (const from of profile.fromProfiles ?? []) {
      const source = catalog.profiles[from];
      const base = profile.resolve === 'role'
        ? (catalog.base ?? []).filter((id) => !source?.drop?.includes(id))
        : [];
      const floor = profile.resolve === 'role' ? catalog.floor ?? [] : [];
      for (const id of [...base, ...(source?.enable ?? []), ...floor]) {
        if (!(profile.excludePlugins ?? []).includes(id)) plugins.add(id);
      }
    }
  }
  for (const pin of [...pins].sort()) {
    const from = path.join(assetsHome, '.himmel/cache/agy-skills', pin);
    if (!fs.existsSync(path.join(from, '.git'))) blocked('MISSING_PIN', `pinned checkout ${pin} is not in the offline cache`);
    fs.cpSync(from, path.join(cache, pin), { recursive: true, verbatimSymlinks: true });
    digest.update(`${pin} ${treeSha(path.join(cache, pin))}\n`);
  }
  if (plugins.size === 0) return { sha256: digest.digest('hex'), pins: pins.size, plugins: 0 };
  const pluginRoot = path.join(assetsHome, '.claude/plugins');
  let installed;
  let markets;
  try {
    installed = readJson(path.join(pluginRoot, 'installed_plugins.json')).plugins;
    markets = readJson(path.join(pluginRoot, 'known_marketplaces.json'));
  } catch { blocked('MISSING_ASSET', 'the plugin index cannot be read'); }
  const outRoot = mkdir(path.join(home, '.claude/plugins'));
  const synthetic = { version: 2, plugins: {} };
  const known = {};
  for (const id of [...plugins].sort()) {
    const entry = (installed[id] ?? []).find((e) => e.scope === 'user') ?? installed[id]?.[0];
    if (!entry || !fs.existsSync(entry.installPath)) continue;
    const to = path.join(outRoot, 'staged', id);
    fs.cpSync(entry.installPath, to, { recursive: true, verbatimSymlinks: true, filter: (src) => path.basename(src) !== '.git' });
    synthetic.plugins[id] = [{ scope: 'user', installPath: to }];
    digest.update(`${id} ${treeSha(to)}\n`);
    const market = id.split('@')[1];
    const manifest = markets[market] && path.join(markets[market].installLocation, '.claude-plugin/marketplace.json');
    if (manifest && fs.existsSync(manifest) && !known[market]) {
      const location = path.join(outRoot, 'markets', market);
      mkdir(path.join(location, '.claude-plugin'));
      fs.copyFileSync(manifest, path.join(location, '.claude-plugin/marketplace.json'));
      known[market] = { installLocation: location };
    }
  }
  writeJson(path.join(outRoot, 'installed_plugins.json'), synthetic);
  writeJson(path.join(outRoot, 'known_marketplaces.json'), known);
  const liveRoots = path.join(assetsHome, '.himmel/cache/agy-skills/plugin-roots');
  for (const id of fs.existsSync(liveRoots) ? fs.readdirSync(liveRoots) : []) {
    if (!synthetic.plugins[id]) continue;
    for (const name of fs.readdirSync(path.join(liveRoots, id))) {
      const dir = mkdir(path.join(cache, 'plugin-roots', id));
      fs.symlinkSync(synthetic.plugins[id][0].installPath, path.join(dir, name));
    }
  }
  return { sha256: digest.digest('hex'), pins: pins.size, plugins: Object.keys(synthetic.plugins).length };
}

function containment(args, scratch, fixture) {
  const bwrap = args.bwrap ?? which('bwrap');
  const etc = mkdir(path.join(scratch, 'etc'));
  const user = os.userInfo();
  fs.writeFileSync(path.join(etc, 'passwd'), `probe:x:${user.uid}:${user.gid}::${scratch}/home:/bin/sh\n`);
  fs.writeFileSync(path.join(etc, 'group'), `probe:x:${user.gid}:\n`);
  const argv = [bwrap, '--unshare-all', '--die-with-parent', '--clearenv', '--ro-bind', '/usr', '/usr'];
  for (const link of ['/bin', '/sbin', '/lib', '/lib64']) {
    if (!fs.existsSync(link)) continue;
    if (fs.lstatSync(link).isSymbolicLink()) argv.push('--symlink', fs.readlinkSync(link), link);
    else argv.push('--ro-bind', link, link);
  }
  argv.push('--ro-bind-try', '/etc/ld.so.cache', '/etc/ld.so.cache', '--ro-bind', path.join(etc, 'passwd'), '/etc/passwd',
    '--ro-bind', path.join(etc, 'group'), '/etc/group', '--proc', '/proc', '--dev', '/dev', '--tmpfs', '/run', '--bind', mkdir(path.join(scratch, 'h')), '/run/h',
    '--bind', scratch, scratch, '--ro-bind', path.join(scratch, 'dist'), path.join(scratch, 'dist'),
    '--ro-bind', path.join(scratch, 'repo'), path.join(scratch, 'repo'), '--ro-bind', SELF, path.join(scratch, 'probe.mjs'),
    '--setenv', 'PATH', '/usr/bin', '--setenv', 'HOME', path.join(scratch, 'home'), '--chdir', scratch);
  const node = fs.realpathSync(process.execPath);
  if (!node.startsWith('/usr/')) argv.push('--ro-bind', node, node);
  const ok = bwrap && spawnSync(argv[0], [...argv.slice(1), '--', node, '-e', ''], { timeout: 10000 }).status === 0;
  if (ok) return [...argv, '--', node, path.join(scratch, 'probe.mjs')];
  if (!fixture || args.bwrap) blocked('NO_CONTAINMENT', 'bwrap cannot build the loopback-only sandbox here');
  return [];
}

const leftovers = (scratch) => fs.readdirSync('/proc').filter((pid) => {
  if (!/^\d+$/.test(pid) || Number(pid) === process.pid) return false;
  try { return fs.readFileSync(`/proc/${pid}/cmdline`, 'utf8').includes(scratch); } catch { return false; }
});

async function host(args) {
  const started = Date.now();
  const deadline = Number(args['deadline-ms'] ?? 120000);
  const receipt = { verdict: 'FAIL', category: null, evidence: null, expected: IDS, timings: {} };
  let scratch = null;
  let child = null;
  let signal = null;
  const onSignal = (name) => {
    signal ??= name;
    child?.stdin.end();
  };
  process.on('SIGINT', onSignal);
  process.on('SIGTERM', onSignal);
  try {
    const found = findDist(args);
    receipt.evidence = found.fixture ? 'fixture' : 'station';
    scratch = fs.mkdtempSync(path.join(path.resolve(process.env.TMPDIR || os.tmpdir()), 't3reg-'));
    if (/[\s|&\\'"]/.test(scratch)) blocked('BAD_TMPDIR', 'TMPDIR holds a character the profile generators refuse');
    const dist = stageDist(args, found, scratch);
    const repo = stageRepo(args, scratch);
    receipt.head = repo.head;
    receipt.build_sha256 = dist.sha256;
    receipt.assets = stageAssets(repo.dir, path.resolve(args['assets-home'] ?? os.homedir()), scratch);
    const sandbox = containment(args, scratch, found.fixture);
    receipt.isolation = sandbox.length ? 'bwrap: user,net,pid,ipc,uts,cgroup; loopback only' : 'none (fixture)';
    writeJson(path.join(scratch, 'config.json'), {
      scratch, repo: repo.dir, dist: dist.path, fixture: found.fixture, startupMs: Number(args['startup-ms'] ?? 20000),
    });
    receipt.timings.stage_ms = Date.now() - started;
    if (receipt.timings.stage_ms >= deadline) fail('DEADLINE', `staging took over ${deadline} ms`);
    await sleep(20);
    if (signal) fail('INTERRUPTED', signal);

    const argv = [...(sandbox.length ? sandbox : [process.execPath, SELF]), '--inner', path.join(scratch, 'config.json')];
    child = spawn(argv[0], argv.slice(1), {
      detached: true, stdio: ['pipe', 'pipe', 'pipe'],
      env: { PATH: sandbox.length ? '/usr/bin' : process.env.PATH, HOME: path.join(scratch, 'home'), TMPDIR: scratch },
    });
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', (d) => { stdout += d; });
    child.stderr.on('data', (d) => { stderr = (stderr + d).slice(-4000); });
    child.stdin.on('error', () => {});
    let timedOut = false;
    const left = deadline - (Date.now() - started);
    const soft = setTimeout(() => { timedOut = true; child.stdin.end(); }, Math.max(500, left - 8000));
    const hard = setTimeout(() => { timedOut = true; killGroup(child, 'SIGKILL'); }, Math.max(1000, left));
    await new Promise((resolve) => { child.on('close', resolve); child.on('error', resolve); });
    clearTimeout(soft);
    clearTimeout(hard);
    killGroup(child, 'SIGKILL');

    const line = stdout.split('\n').findLast((l) => l.startsWith(MARK));
    if (line) {
      const inner = JSON.parse(line.slice(MARK.length));
      Object.assign(receipt, inner, { timings: { ...receipt.timings, ...inner.timings } });
    }
    if (signal) fail('INTERRUPTED', signal);
    if (timedOut) fail('DEADLINE', `no verdict within ${deadline} ms`);
    if (!line) fail('INNER_DIED', last(stderr));
  } catch (error) {
    receipt.verdict = error instanceof Stop ? error.verdict : 'FAIL';
    receipt.category = error instanceof Stop ? error.category : 'INTERNAL';
    receipt.detail = error instanceof Stop ? error.detail : String(error.message);
  } finally {
    const cleanup = receipt.cleanup ?? {};
    if (scratch) {
      await sleep(100);
      cleanup.leftover_processes = leftovers(scratch).length;
      fs.rmSync(scratch, { recursive: true, force: true });
      cleanup.scratch_removed = !fs.existsSync(scratch);
      if (cleanup.leftover_processes || !cleanup.scratch_removed) {
        Object.assign(receipt, { verdict: 'FAIL', category: 'CLEANUP', detail: 'processes or scratch files remain' });
      }
    }
    receipt.cleanup = cleanup;
  }
  receipt.timings.total_ms = Date.now() - started;
  if (signal) Object.assign(receipt, { verdict: 'FAIL', category: 'INTERRUPTED', detail: signal });
  if (receipt.verdict === 'PASS' && receipt.evidence !== 'station') receipt.verdict = 'FIXTURE_PASS';
  if (args.receipt) writeJson(args.receipt, receipt);
  process.stdout.write(`${JSON.stringify(receipt, null, 2)}\n`);
  process.stdout.write(`t3-registration: ${receipt.verdict}${receipt.category ? ` ${receipt.category}` : ''}\n`);
  if (signal) return signal === 'SIGINT' ? 130 : 143;
  return { PASS: 0, FIXTURE_PASS: 0, BLOCKED: 3 }[receipt.verdict] ?? 1;
}

const running = new Set();
let aborted = false;

function run(argv, { env, cwd, ms = CLI_MS } = {}) {
  if (aborted) fail('ABORTED', 'the run was aborted');
  return new Promise((resolve) => {
    const child = spawn(argv[0], argv.slice(1), { env, cwd, detached: true, stdio: ['ignore', 'pipe', 'pipe'] });
    running.add(child);
    let out = '';
    let err = '';
    let timedOut = false;
    child.stdout.on('data', (d) => { out += d; });
    child.stderr.on('data', (d) => { err = (err + d).slice(-4000); });
    const timer = setTimeout(() => { timedOut = true; killGroup(child, 'SIGKILL'); }, ms);
    const done = (code) => { clearTimeout(timer); running.delete(child); resolve({ code, out, err, timedOut }); };
    child.on('error', (e) => { err = String(e); done(127); });
    child.on('close', (code) => done(code ?? 1));
  });
}

async function must(argv, options, category) {
  const result = await run(argv, options);
  if (result.timedOut) fail('TIMEOUT', `${category} timed out`);
  if (result.code !== 0) fail(category, `rc ${result.code}: ${last(result.err) || last(result.out)}`);
  return result.out;
}

function assertIsolated(config) {
  if (config.fixture) return;
  const links = fs.readFileSync('/proc/net/dev', 'utf8').split('\n').slice(2).map((l) => l.split(':')[0].trim()).filter(Boolean);
  if (links.some((name) => name !== 'lo')) fail('ISOLATION', 'the sandbox has a network interface besides loopback');
  if (process.pid > 100) fail('ISOLATION', 'the sandbox has no private PID namespace');
  if (process.env.HOME !== path.join(config.scratch, 'home')) fail('ISOLATION', 'HOME is not the synthetic home');
}

function listenerOwnedBy(pid, port) {
  const want = `0100007F:${port.toString(16).toUpperCase().padStart(4, '0')}`;
  const inodes = fs.readFileSync('/proc/net/tcp', 'utf8').split('\n')
    .map((l) => l.trim().split(/\s+/)).filter((f) => f[1] === want && f[3] === '0A').map((f) => `socket:[${f[9]}]`);
  try {
    return fs.readdirSync(`/proc/${pid}/fd`).some((fd) => {
      try { return inodes.includes(fs.readlinkSync(`/proc/${pid}/fd/${fd}`)); } catch { return false; }
    });
  } catch { return false; }
}

const freePort = () => new Promise((resolve, reject) => {
  const server = net.createServer();
  server.once('error', reject);
  server.listen(0, '127.0.0.1', () => { const { port } = server.address(); server.close(() => resolve(port)); });
});

const portOpen = (port) => new Promise((resolve) => {
  const socket = net.connect({ port, host: '127.0.0.1' });
  socket.once('connect', () => { socket.destroy(); resolve(true); });
  socket.once('error', () => resolve(false));
});

async function startServer(ctx) {
  const runtimeFile = path.join(ctx.base, 'userdata/server-runtime.json');
  const logFile = path.join(ctx.config.scratch, 'serve.log');
  fs.rmSync(runtimeFile, { force: true });
  const port = await freePort();
  const log = fs.openSync(logFile, 'a', 0o600);
  const argv = ctx.t3('serve', '--base-dir', ctx.base, '--host', '127.0.0.1', '--port', String(port), '--no-browser');
  const child = spawn(argv[0], argv.slice(1), { env: ctx.env, cwd: ctx.project, detached: true, stdio: ['ignore', log, log] });
  fs.closeSync(log);
  running.add(child);
  let exited = false;
  child.on('exit', () => { exited = true; });
  child.on('error', () => { exited = true; });
  const origin = `http://127.0.0.1:${port}`;
  const until = Date.now() + ctx.config.startupMs;
  let runtime = null;
  while (Date.now() < until && !aborted) {
    if (exited) fail('SERVER_EXITED', last(fs.readFileSync(logFile, 'utf8')));
    try { runtime = readJson(runtimeFile); } catch { runtime = null; }
    if (runtime && listenerOwnedBy(child.pid, port)) break;
    await sleep(50);
  }
  if (aborted) fail('ABORTED', 'the run was aborted');
  if (!runtime) fail('STARTUP_TIMEOUT', `no runtime record within ${ctx.config.startupMs} ms`);
  if (runtime.pid !== child.pid) fail('STALE_PID', `the runtime record names pid ${runtime.pid}, not the server ${child.pid}`);
  if (runtime.port !== port || runtime.origin !== origin) fail('WRONG_ORIGIN', 'the runtime record names another origin or port');
  if (!listenerOwnedBy(child.pid, port)) fail('NO_LISTENER', 'the server does not own the loopback listener');
  return { child, port, origin, exited: () => exited };
}

async function stopServer(server) {
  killGroup(server.child, 'SIGTERM');
  const until = Date.now() + 5000;
  while (!server.exited() && Date.now() < until) await sleep(50);
  killGroup(server.child, 'SIGKILL');
  for (let i = 0; i < 40 && await portOpen(server.port); i += 1) await sleep(50);
  running.delete(server.child);
  if (await portOpen(server.port)) fail('CLEANUP', `port ${server.port} is still open after the server was killed`);
}

async function http(url, { json, form, bearer, accept } = {}) {
  const headers = accept ? { accept } : {};
  let body;
  if (json) { headers['content-type'] = 'application/json'; body = JSON.stringify(json); }
  if (form) { headers['content-type'] = 'application/x-www-form-urlencoded'; body = new URLSearchParams(form).toString(); }
  if (bearer) headers.authorization = `Bearer ${bearer}`;
  const response = await fetch(url, { method: body === undefined ? 'GET' : 'POST', headers, body, redirect: 'manual', signal: AbortSignal.timeout(MCP_MS) });
  const text = await response.text();
  let data = null;
  try { data = JSON.parse(text); } catch { data = null; }
  return { status: response.status, data };
}

async function authorize(ctx, server) {
  const issued = JSON.parse(await must(ctx.t3('auth', 'session', 'issue', '--base-dir', ctx.base, '--scope', 'access:write',
    '--scope', 'orchestration:read', '--ttl', '2m', '--json'), { env: ctx.env }, 'AUTH_ISSUE'));
  const owner = issued.token ?? issued.accessToken;
  const sessionId = issued.sessionId ?? issued.session?.sessionId;
  if (!owner || !sessionId) blocked('AUTH_UNSUPPORTED', 'the session command returned no token or session id');
  const need = (response, what) => {
    if (response.status < 200 || response.status > 299 || !response.data) blocked('AUTH_UNSUPPORTED', `${what} answered ${response.status}`);
    return response.data;
  };
  const metadata = need(await http(`${server.origin}/.well-known/oauth-authorization-server`), 'metadata');
  if (metadata.issuer !== server.origin) fail('WRONG_ORIGIN', 'the authorization server names another issuer');
  const redirect = 'http://127.0.0.1:1/callback';
  const client = need(await http(`${server.origin}/oauth/mcp/register`, {
    json: { client_name: 't3-registration', redirect_uris: [redirect], token_endpoint_auth_method: 'none' },
  }), 'registration');
  const verifier = randomBytes(32).toString('base64url');
  const state = randomBytes(16).toString('base64url');
  const authorization = {
    response_type: 'code', client_id: client.client_id, redirect_uri: redirect, state, resource: `${server.origin}/mcp`,
    code_challenge: createHash('sha256').update(verifier).digest('base64url'), code_challenge_method: 'S256',
  };
  const details = need(await http(`${server.origin}/oauth/mcp/approval`, { json: authorization, bearer: owner }), 'approval');
  if (!details.csrfToken) blocked('AUTH_UNSUPPORTED', 'the approval carries no CSRF token');
  const decision = need(await http(`${server.origin}/oauth/mcp/decision`, {
    json: { authorization, decision: { _tag: 'browser-session', access: 'read-only', csrfToken: details.csrfToken } }, bearer: owner,
  }), 'decision');
  const back = new URL(decision.redirectTo);
  const code = back.searchParams.get('code');
  if (back.searchParams.get('state') !== state || !code) blocked('AUTH_UNSUPPORTED', 'the decision returned no code');
  const token = need(await http(`${server.origin}/oauth/mcp/token`, {
    form: { grant_type: 'authorization_code', code, redirect_uri: redirect, client_id: client.client_id,
      code_verifier: verifier, resource: `${server.origin}/mcp` },
  }), 'token');
  if (!token.access_token || token.access_token === owner) blocked('AUTH_UNSUPPORTED', 'no distinct MCP token was issued');
  return {
    owner,
    token: token.access_token,
    async revoke() {
      const revoked = await http(`${server.origin}/oauth/mcp/revoke`, { form: { token: token.access_token } });
      await must(ctx.t3('auth', 'session', 'revoke', '--base-dir', ctx.base, sessionId), { env: ctx.env }, 'AUTH_REVOKE');
      if (revoked.status !== 200) fail('AUTH_REVOKE', `revoke answered ${revoked.status}`);
    },
  };
}

const capabilitiesCall = (ctx, server, token) => run(ctx.t3('acp-mcp-call', 'orchestrator_capabilities', '{}'), {
  env: { ...ctx.env, T3_ACP_MCP_ENDPOINT: `${server.origin}/mcp`, T3_ACP_MCP_AUTHORIZATION: `Bearer ${token}` }, ms: MCP_MS,
});

function parseCapabilities(text) {
  try {
    const reply = JSON.parse(text);
    if (reply.isError) return { error: 'MCP_TOOL_ERROR' };
    return { data: reply.structuredContent ?? JSON.parse(reply.content.find((p) => p.type === 'text').text) };
  } catch { return { error: 'MALFORMED_RESPONSE' }; }
}

function decodeCapabilities(result) {
  if (result.timedOut) fail('TIMEOUT', `orchestrator_capabilities took over ${MCP_MS} ms`);
  if (result.code !== 0) fail('MCP_CALL', `rc ${result.code}: ${last(result.err)}`);
  const { data, error } = parseCapabilities(result.out);
  if (error) fail(error, 'the reply is not a successful MCP tool result');
  const good = (p) => p && typeof p.providerInstanceId === 'string' && typeof p.driverKind === 'string'
    && Array.isArray(p.constraints) && typeof p.canRunChildTask === 'boolean' && Array.isArray(p.models);
  if (!Array.isArray(data?.providers) || !data.providers.every(good)) fail('MALFORMED_RESPONSE', 'the reply has no well-formed providers list');
  return data;
}

async function requireDenied(server, token, category, detail) {
  const reply = await http(`${server.origin}/mcp`, {
    bearer: token,
    accept: 'application/json, text/event-stream',
    json: { jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 't3-registration', version: '1' } } },
  });
  if (reply.status >= 200 && reply.status < 300) fail(category, detail);
  if (reply.status !== 401 && reply.status !== 403) fail('AUTH_CHECK', `no denial was observed, /mcp answered ${reply.status}`);
}

function assertProviders(data) {
  for (const id of IDS) {
    const matches = data.providers.filter((p) => p.providerInstanceId === id);
    if (matches.length === 0) fail('MISSING_INSTANCE', id);
    if (matches.length > 1) fail('DUPLICATE_INSTANCE', id);
    if (matches[0].driverKind !== 'codex') fail('WRONG_DRIVER', `${id} has driver ${matches[0].driverKind}`);
    if (data.providers.some((p) => p.providerInstanceId === `${id}_relay`)) fail('SUBSTITUTION', `${id}_relay exists`);
  }
  if ((data.inheritedProviderInstanceId ?? null) !== null) fail('DEFAULT_CHANGED', 'a threadless caller inherited a provider');
}

async function session(ctx, { first, want }) {
  const marks = {};
  let at = Date.now();
  const mark = (name) => { marks[name] = Date.now() - at; at = Date.now(); };
  const server = await startServer(ctx);
  mark('startup_ms');
  let auth = null;
  try {
    if (first) await must(ctx.t3('project', 'add', '--base-dir', ctx.base, ctx.project), { env: ctx.env }, 'PROJECT_ADD');
    const threads = await must(ctx.t3('thread', 'list', '--base-dir', ctx.base, '--project', ctx.project, '--json'), { env: ctx.env }, 'THREAD_LIST');
    let list;
    try { list = JSON.parse(threads); } catch { fail('MALFORMED_RESPONSE', 'thread list is not JSON'); }
    if (!Array.isArray(list) || list.length !== 0) fail('THREADS_PRESENT', 'the scratch project has no empty thread list');
    mark('project_ms');
    auth = await authorize(ctx, server);
    mark('authorize_ms');
    if (first) await requireDenied(server, auth.owner, 'OWNER_TOKEN_ACCEPTED', 'MCP accepted an ordinary owner token');
    const until = Date.now() + ctx.config.startupMs;
    let data = decodeCapabilities(await capabilitiesCall(ctx, server, auth.token));
    while (!want.every((id) => data.providers.some((p) => p.providerInstanceId === id)) && Date.now() < until && !aborted) {
      await sleep(250);
      data = decodeCapabilities(await capabilitiesCall(ctx, server, auth.token));
    }
    if (!first) {
      await sleep(SETTLE_MS);
      const settled = decodeCapabilities(await capabilitiesCall(ctx, server, auth.token));
      if (!data.providers.some((p) => p.providerInstanceId.startsWith('codex_creative'))) data = settled;
    }
    mark('capabilities_ms');
    const { token } = auth;
    await auth.revoke();
    auth = null;
    if (first) await requireDenied(server, token, 'AUTH_REVOKE', 'the revoked MCP token still works');
    mark('revoke_ms');
    return { data, marks, port: server.port };
  } finally {
    if (auth) await auth.revoke().catch((error) => process.stderr.write(`revoke: ${error.message}\n`));
    await stopServer(server);
  }
}

async function generate(ctx) {
  const { config, env } = ctx;
  const bash = (script, ...rest) => ['bash', path.join(config.repo, script), ...rest];
  const codex = (...rest) => bash('scripts/codex/codex-profiles.sh', ...rest);
  const apply = codex('--apply');
  const root = path.join(env.HOME, '.himmel/codex-profiles');
  const shared = path.join(env.CODEX_HOME, 'skills/himmel-roles');
  const configFile = path.join(env.CODEX_HOME, 'config.toml');
  const installedDigest = () => sha256(JSON.stringify([
    ...[root, shared].map((dir) => fs.existsSync(dir) ? treeSha(dir) : null),
    fileSha(configFile),
  ]));
  const first = await run(apply, { env });
  if (first.code !== 0) {
    if (/not fetched/.test(first.err)) blocked('MISSING_PIN', last(first.err));
    fail('GENERATOR', `codex-profiles --apply rc ${first.code}: ${last(first.err)}`);
  }
  const digest = installedDigest();
  const second = await must(apply, { env }, 'GENERATOR');
  if (/^(WROTE|LINKED|REMOVED)/m.test(second) || installedDigest() !== digest) fail('NOT_IDEMPOTENT', 'a second codex-profiles apply changed the installation');
  const instances = {};
  for (const profile of PROFILES) {
    const id = `codex_${profile}`;
    const checked = await must(codex('--check', '--profile', profile), { env }, 'PROFILE_CHECK');
    if (checked.trim().split('\n')[0] !== `OK ${id}`) fail('PROFILE_CHECK', last(checked));
    const instance = JSON.parse(await must(codex('--instance', profile), { env }, 'PROFILE_CHECK'));
    if (typeof instance.launchArgs !== 'string' || /dangerously|bypass|--yolo/i.test(instance.launchArgs)) {
      fail('LAUNCH_ARGS', `${id} has invalid launchArgs`);
    }
    if ('homePath' in instance || 'shadowHomePath' in instance) {
      const home = path.join(root, profile);
      const shadow = path.join(ctx.base, 'userdata/providers/codex', id, 'shadow');
      if (instance.homePath !== home || ('shadowHomePath' in instance && instance.shadowHomePath !== shadow)) {
        fail('WRONG_HOME', `${id} points elsewhere`);
      }
      if (!fs.realpathSync(home).startsWith(`${config.scratch}/`)) fail('WRONG_HOME', 'the home leaves scratch');
      for (const dir of [home, path.join(home, 'skills')]) {
        for (const name of fs.existsSync(dir) ? fs.readdirSync(dir) : []) {
          const entry = path.join(dir, name);
          if (fs.lstatSync(entry).isSymbolicLink() && !fs.realpathSync(entry).startsWith(`${config.scratch}/`)) {
            fail('LINK_ESCAPE', `${name} links out of scratch`);
          }
        }
      }
    } else if (!fs.existsSync(shared) || fs.realpathSync(shared) !== shared) {
      fail('WRONG_HOME', `${id} has no shared role skill directory in scratch`);
    } else {
      const body = /(?:^| )-c 'skills\.config=\[([^']*)\]'(?: |$)/.exec(instance.launchArgs)?.[1] ?? '';
      const skills = [...body.matchAll(/\{path=("(?:[^"\\]|\\.)*"),enabled=true\}/g)].map((match) => JSON.parse(match[1]));
      const installed = (file) => fs.existsSync(file) && fs.lstatSync(file).isFile()
        && fs.realpathSync(file).startsWith(`${shared}/`);
      if (!skills.length || !skills.every(installed)) fail('WRONG_HOME', `${id} names a skill outside the shared role skill directory`);
    }
    instances[id] = instance;
  }

  const settingsFile = path.join(ctx.base, 'userdata/settings.json');
  writeJson(settingsFile, {});
  const provider = bash('scripts/t3/provider-instances.sh', '--apply', '--only', 'codex_design', '--only', 'codex_creative', '--settings-file', settingsFile);
  await must(provider, { env, ms: CLI_MS * 2 }, 'PROVIDER_INSTANCES');
  const applied = fs.readFileSync(settingsFile, 'utf8');
  await must(provider, { env, ms: CLI_MS * 2 }, 'PROVIDER_INSTANCES');
  if (fs.readFileSync(settingsFile, 'utf8') !== applied) fail('NOT_IDEMPOTENT', 'a second provider-instances apply changed the settings');
  const settings = JSON.parse(applied);
  if (Object.keys(settings).join() !== 'providerInstances') fail('DEFAULT_CHANGED', 'the apply touched settings beyond providerInstances');
  if (Object.keys(settings.providerInstances ?? {}).sort().join() !== [...IDS].sort().join()) fail('SETTINGS', 'the settings do not carry exactly the two expected instances');
  for (const id of IDS) {
    const entry = settings.providerInstances[id];
    const same = ['homePath', 'shadowHomePath', 'launchArgs'].every((k) => entry.config?.[k] === instances[id][k]);
    if (entry.driver !== 'codex' || entry.enabled !== true || !same) fail('SETTINGS', `${id} differs from what the generator declares`);
  }
  return { settingsFile, homes_sha256: digest, settings_sha256: sha256(applied),
    launch_args: Object.fromEntries(IDS.map((id) => [id, instances[id].launchArgs])) };
}

async function prepareT3(config, env) {
  if (config.fixture) return (...args) => [process.execPath, path.join(config.dist, 't3'), ...args];
  const work = mkdir(path.join(config.scratch, 'app'));
  await must([config.dist, '--appimage-extract'], { env, cwd: work, ms: 60000 }, 'EXTRACT');
  const root = path.join(work, 'squashfs-root');
  return (...args) => [path.join(root, 't3code'), path.join(root, 'resources/app.asar/apps/server/dist/bin.mjs'), ...args];
}

async function probe(config, result) {
  assertIsolated(config);
  const home = mkdir(path.join(config.scratch, 'home'));
  const base = mkdir(path.join(config.scratch, 'b'));
  mkdir(path.join(base, 'userdata'));
  const project = mkdir(path.join(config.scratch, 'project'));
  const codexHome = mkdir(path.join(home, '.codex'));
  fs.writeFileSync(path.join(codexHome, 'config.toml'), '');
  fs.writeFileSync(path.join(codexHome, 'hooks.json'), '{}\n');
  fs.writeFileSync(path.join(codexHome, 'AGENTS.md'), 'scratch\n');
  const env = {
    PATH: config.fixture ? process.env.PATH : '/usr/bin', HOME: home, CODEX_HOME: codexHome, T3CODE_HOME: base,
    TMPDIR: mkdir(path.join(config.scratch, 'tmp')), XDG_CONFIG_HOME: path.join(home, '.config'),
    XDG_DATA_HOME: path.join(home, '.local/share'), XDG_STATE_HOME: path.join(home, '.local/state'),
    XDG_CACHE_HOME: path.join(home, '.cache'), ELECTRON_RUN_AS_NODE: '1', LANG: 'C.UTF-8',
    HIMMEL_TMP_ROOT: config.fixture ? path.join(config.scratch, 'h') : '/run/h',
  };
  const started = Date.now();
  const t3 = await prepareT3(config, env);
  const ctx = { config, env, base, project, t3 };
  result.version = (await must(t3('--version'), { env }, 'UNSUPPORTED_DIST')).trim();
  for (const [command, flags] of [[['serve'], ['--base-dir', '--host', '--port', '--no-browser']], [['doctor'], ['--dry-run']],
    [['thread', 'list'], ['--project', '--json']], [['project', 'add'], ['--base-dir']], [['auth', 'session', 'issue'], ['--scope', '--ttl', '--json']]]) {
    const help = await must(t3(...command, '--help'), { env }, 'UNSUPPORTED_DIST');
    if (!flags.every((flag) => help.includes(flag))) blocked('UNSUPPORTED_DIST', `t3 ${command.join(' ')} lacks a needed flag`);
  }
  result.timings.dist_ms = Date.now() - started;

  let at = Date.now();
  const generated = await generate(ctx);
  result.timings.generate_ms = Date.now() - at;
  result.homes_sha256 = generated.homes_sha256;
  result.settings_sha256 = generated.settings_sha256;
  result.launch_args = generated.launch_args;

  const positive = await session(ctx, { first: true, want: IDS });
  result.seen = positive.data.providers.map((p) => `${p.providerInstanceId}:${p.driverKind}`);
  result.timings.positive = positive.marks;
  result.eligibility = {};
  result.constraints = {};
  for (const p of positive.data.providers.filter((entry) => IDS.includes(entry.providerInstanceId))) {
    result.eligibility[p.providerInstanceId] = p.canRunChildTask;
    result.constraints[p.providerInstanceId] = { constraints: p.constraints, models: p.models.map((m) => m.id) };
  }
  assertProviders(positive.data);
  result.controls = { owner_token_rejected: true, revoked_token_rejected: true };

  at = Date.now();
  const current = readJson(generated.settingsFile);
  delete current.providerInstances?.codex_creative;
  writeJson(generated.settingsFile, current);
  const negative = await session(ctx, { first: false, want: ['codex_design'] });
  try {
    assertProviders(negative.data);
    fail('CONTROL_PASSED', 'the check passed with codex_creative removed');
  } catch (error) {
    if (error.category !== 'MISSING_INSTANCE' || error.detail !== 'codex_creative') throw error;
    if (negative.data.providers.some((p) => p.providerInstanceId === 'codex_creative_relay')
      || (negative.data.inheritedProviderInstanceId ?? null) !== null) fail('SUBSTITUTION', 'removal left a fallback behind');
    result.controls.restart_missing_instance = 'MISSING_INSTANCE codex_creative';
  }
  result.timings.negative_restart_ms = Date.now() - at;

  at = Date.now();
  const doctor = await run(t3('doctor', '--base-dir', base, '--dry-run'), { env });
  result.timings.doctor_ms = Date.now() - at;
  result.cleanup.doctor_exit = doctor.code;
  if (doctor.code !== 0 || doctor.timedOut) fail('DOCTOR', `doctor --dry-run rc ${doctor.code}: ${last(doctor.err) || last(doctor.out)}`);
  result.cleanup.ports_closed = !(await portOpen(positive.port)) && !(await portOpen(negative.port));
  if (!result.cleanup.ports_closed) fail('CLEANUP', 'a server port is still open');
}

async function inner(configFile) {
  const config = readJson(configFile);
  const result = { verdict: 'FAIL', category: null, timings: {}, cleanup: {} };
  const abort = () => {
    if (aborted) return;
    aborted = true;
    for (const child of running) killGroup(child, 'SIGTERM');
    setTimeout(() => { for (const child of running) killGroup(child, 'SIGKILL'); }, 5000).unref();
  };
  process.stdin.on('end', abort);
  process.stdin.on('error', abort);
  process.stdin.resume();
  process.on('SIGINT', abort);
  process.on('SIGTERM', abort);
  try {
    await probe(config, result);
    if (aborted) fail('ABORTED', 'the run was aborted');
    result.verdict = 'PASS';
  } catch (error) {
    result.verdict = error instanceof Stop ? error.verdict : 'FAIL';
    result.category = aborted ? 'ABORTED' : (error instanceof Stop ? error.category : 'INTERNAL');
    result.detail = error instanceof Stop ? error.detail : String(error.message);
  } finally {
    for (const child of running) killGroup(child, 'SIGKILL');
  }
  process.stdout.write(`${MARK}${JSON.stringify(result)}\n`, () => process.exit(0));
}

try {
  const args = parseArgs(process.argv.slice(2));
  if (args.help) process.stdout.write(`${USAGE}\n`);
  else if (args.inner) await inner(args.inner);
  else process.exitCode = await host(args);
} catch (error) {
  process.stderr.write(`t3-registration: ${error.detail ?? error.message}\n`);
  process.exitCode = 2;
}
