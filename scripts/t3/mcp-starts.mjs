#!/usr/bin/env node
// Usage: mcp-starts.mjs [T3 settings file]
// One line for each tool server that a Claude profile or a T3 entry names: "ok <server>" or "no <server> <reason> (<who names it>)".
// Not started: qmd (doctor check C40 asks it) and servers run by npx (a start would download them).
import { spawn } from 'node:child_process';
import { accessSync, constants, existsSync, readFileSync, statSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { delimiter, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { collectMcpServerDefs, loadRegistry, mcpServersForProfile } from '../lanes/plugin-profiles.mjs';

const REPO = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..');
const WAIT_MS = Number(process.env.T3_MCP_WAIT_MS) || 15000;
const HELLO = JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'himmel-doctor', version: '1' } } });
const named = new Map();
const broken = [];

function add(who, servers) {
  for (const [server, def] of Object.entries(servers)) {
    if (server === 'qmd') continue;
    const key = JSON.stringify([server, def]);
    if (!named.has(key)) named.set(key, { server, def, who: [] });
    named.get(key).who.push(who);
  }
}

const registry = loadRegistry(process.env.T3_PE_CLAUDE_REGISTRY || undefined);
const files = {
  homeConfigPath: join(homedir(), '.claude.json'),
  repoMcpPath: join(REPO, '.mcp.json'),
  marketplaceDir: join(REPO, 'marketplace', 'plugins'),
  mcpCatalog: registry.mcpCatalog,
  repoRoot: REPO,
};
for (const profile of Object.keys(registry.profiles ?? {})) {
  for (const server of mcpServersForProfile(registry, profile) ?? []) {
    try { add(profile, collectMcpServerDefs([server], files).mcpServers); } catch { broken.push(`no ${server} it is defined nowhere (${profile})`); }
  }
}

const settings = process.argv[2];
if (settings && existsSync(settings)) {
  const entries = JSON.parse(readFileSync(settings, 'utf8')).providerInstances ?? {};
  for (const [id, entry] of Object.entries(entries)) {
    const list = entry?.enabled !== false && / --mcp-config (\S+)/.exec(entry?.config?.launchArgs ?? '')?.[1];
    if (!list) continue;
    try { add(id, JSON.parse(readFileSync(list, 'utf8')).mcpServers ?? {}); } catch { broken.push(`no ${id} its server list cannot be read: ${list}`); }
  }
}

function installed(command) {
  const places = command.includes('/') ? [command] : (process.env.PATH ?? '').split(delimiter).map((d) => join(d, command));
  return places.some((f) => { try { accessSync(f, constants.X_OK); return statSync(f).isFile(); } catch { return false; } });
}

function startProgram({ command, args = [], env = {} }) {
  if (!installed(command)) return `its program is not found: ${command}`;
  if (command === 'npx') return '';
  return new Promise((done) => {
    const child = spawn(command, args, { cwd: tmpdir(), env: { ...process.env, ...env }, detached: true, stdio: ['pipe', 'pipe', 'ignore'] });
    let seen = '';
    const end = (why) => {
      clearTimeout(timer);
      try { process.kill(-child.pid, 'SIGKILL'); } catch {}
      done(why);
    };
    const timer = setTimeout(() => end(`no answer within ${WAIT_MS / 1000} s`), WAIT_MS);
    child.on('error', (e) => end(`it does not start: ${e.code}`));
    child.on('close', (code) => end(`it ends at once (rc ${code})`));
    child.stdin.on('error', () => {});
    child.stdout.on('data', (d) => { seen += d; if (/"result"\s*:/.test(seen)) end(''); });
    child.stdin.write(HELLO + '\n');
  });
}

async function askAddress(url) {
  try {
    const r = await fetch(url, { method: 'POST', signal: AbortSignal.timeout(WAIT_MS), headers: { 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream' }, body: HELLO });
    r.body?.cancel().catch(() => {});
    return r.ok || r.status === 401 || r.status === 403 ? '' : `its address answers HTTP ${r.status}`;
  } catch { return 'nothing answers at its address'; }
}

const lines = await Promise.all([...named.values()].map(async ({ server, def, who }) => {
  const why = def.url ? await askAddress(def.url) : await startProgram(def);
  return why ? `no ${server} ${why} (${who.join(', ')})` : `ok ${server}`;
}));
process.stdout.write([...broken, ...lines].map((l) => l + '\n').join(''));
process.exit(0);
