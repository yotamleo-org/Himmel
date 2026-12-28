// scripts/lanes/profile-context-probe.mjs
// Measured half of the profile context-budget architecture
// tests. Spawns REAL `claude` calls (billed, subject to the 5h/weekly bank —
// see scripts/lib/usage-preflight.sh), so this file is NEVER part of the CI
// node --test glob. It exists to (a) prove plugin injection actually landed
// (init event `plugins[].source` == the resolved enabled set) and (b) catch
// context-footprint regressions against each profile's registry contextBudget.
// The companion scripts/lanes/tests/profile-context-probe.test.mjs exercises
// only the PURE functions below (parse/extract/evaluate/format) against a
// checked-in fixture — no live spawn there.
//
// billed-opt-in: --billed|HIMMEL_BILLED_OK
// node scripts/lanes/profile-context-probe.mjs [--billed] [--profile <name>] [--ledger live|<path>] [--no-ledger]
// node scripts/lanes/profile-context-probe.mjs [--billed] --tool-bytes [--untrimmed] [--profile <name>]
//
// --tool-bytes: per-tool byte ranking. Routes one turn per profile through a local
// logging proxy (ANTHROPIC_BASE_URL) and ranks the tool schemas in the request that
// actually went to the API. --untrimmed strips the profile's denyTools and
// disableWorkflows first, giving the "before" numbers. Prints only; no verdict, no ledger.
//
// Exit codes: 0 all profiles pass, 1 any profile fails, 3 bank-preflight skip.
//
// Ledger default: a casual/dev invocation
// of this script must NEVER write to the live flow-runs ledger — a FAILED row
// there pages the operator (HimmelFlowRunError), and a red row from local
// iteration/debugging is not an incident. So the DEFAULT is no ledger write at
// all, the inverse of verify-return.mjs's opt-OUT (--no-ledger) convention.
// Opt IN explicitly, mirroring verify-return.mjs's flag shape:
//   --ledger live       write to the real production path (ledgerPath()) —
//                       this is what the readiness cadence should pass so its
//                       runs DO count.
//   --ledger <path>     write to an explicit scratch path (dev/measurement —
//                       equivalently, export HIMMEL_FLOW_RUNS_LEDGER).
//   HIMMEL_FLOW_RUNS_LEDGER env var — an explicit opt-in same as verify-
//                       return.mjs's ledgerPath() override; also honored with
//                       no CLI flag at all.
//   (nothing set)        no ledger write — the safe default.
import { spawnSync, spawn } from 'node:child_process';
import http from 'node:http';
import https from 'node:https';
import { existsSync, readdirSync, statSync, readFileSync, writeFileSync, unlinkSync, appendFileSync, mkdirSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir, homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { isMain } from '../lib/is-main.mjs';
import { createRequire } from 'node:module';
import { loadRegistry, resolveProfileByName, readEnabledPluginIds, loadListingLib } from './plugin-profiles.mjs';
import { ledgerPath } from './verify-return.mjs';
import { ROLE_REQUIRES } from './role-requires.mjs';
import { scanSkillCosts, pluginCacheOf, runtimeNamesOf, installApplies } from './skill-cost.mjs';

export { runtimeNamesOf };

const { resolveBash } = createRequire(import.meta.url)('../hooks/run-hook-with-bash.js');

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = join(SCRIPT_DIR, '..', '..');
const CLAUDE_TIMEOUT_MS = 120_000;
const BASELINE_PROMPT = 'reply with the single word ok';

export function parseStreamJsonLines(text) {
  return text.split('\n').filter((line) => line.trim() !== '').map((line) => JSON.parse(line));
}

export function findInitEvent(events) {
  return events.find((e) => e?.type === 'system' && e?.subtype === 'init') ?? null;
}

export function findResultEvent(events) {
  return events.find((e) => e?.type === 'result') ?? null;
}

export function firstTurnTokens(resultEvent) {
  const u = resultEvent?.usage;
  if (!u || typeof u !== 'object') return null;
  const { input_tokens, cache_creation_input_tokens, cache_read_input_tokens } = u;
  if (![input_tokens, cache_creation_input_tokens, cache_read_input_tokens].every((n) => typeof n === 'number' && Number.isFinite(n))) return null;
  return input_tokens + cache_creation_input_tokens + cache_read_input_tokens;
}

function pluginName(id, names) {
  return names?.get(id) ?? id.split('@')[0];
}

const ENVIRONMENT_SOURCE = /@(builtin|synced)$/;
const USER_SCOPE_SOURCE = /@skills-dir$/;
const ENVIRONMENT_NAMESPACES = ['anthropic-skills'];
const environmentPlugins = (initEvent, enabledIds) =>
  (initEvent?.plugins ?? []).filter((p) => ENVIRONMENT_SOURCE.test(p.source) && !enabledIds.includes(p.source));
const userScopePlugins = (initEvent, enabledIds) =>
  (initEvent?.plugins ?? []).filter((p) => USER_SCOPE_SOURCE.test(p.source) && !enabledIds.includes(p.source));
export function environmentSources(initEvent, enabledIds) {
  return environmentPlugins(initEvent, enabledIds).map((p) => p.source).sort();
}

export function userScopeSkillDirs(configDir) {
  const root = join(configDir, 'skills');
  let entries;
  try { entries = readdirSync(root, { withFileTypes: true }); } catch (e) {
    if (e?.code === 'ENOENT') return [];
    throw e;
  }
  const isDir = (d) => {
    if (d.isDirectory()) return true;
    if (!d.isSymbolicLink()) return false;
    try { return statSync(join(root, d.name)).isDirectory(); } catch (e) {
      if (e?.code === 'ENOENT') return false;
      throw e;
    }
  };
  return entries.filter((d) => !d.name.startsWith('.') && d.name !== 'synced' && isDir(d)).map((d) => d.name).sort();
}

export function userScopeProblems(initEvent, enabledIds, userScopeDirs = []) {
  const problems = [];
  const loaded = userScopePlugins(initEvent, enabledIds).map((p) => p.source).sort();
  if (loaded.length) problems.push(`user-scope skill(s) loaded from ~/.claude/skills, which no profile controls: ${loaded.join(', ')} (package as a himmel plugin, then remove the user-scope copy)`);
  if (userScopeDirs.length) problems.push(`user-scope skill dir(s) present under ~/.claude/skills (load in every session, bare included): ${userScopeDirs.join(', ')}`);
  return problems;
}

export function pluginSourceDiff(initEvent, enabledIds) {
  const env = new Set([...environmentSources(initEvent, enabledIds), ...userScopePlugins(initEvent, enabledIds).map((p) => p.source)]);
  const actual = new Set((initEvent?.plugins ?? []).map((p) => p.source).filter((id) => !env.has(id)));
  const expected = new Set(enabledIds);
  return {
    extra: [...actual].filter((id) => !expected.has(id)).sort(),
    missing: [...expected].filter((id) => !actual.has(id)).sort(),
  };
}

export function namespaceExtras(initEvent, enabledIds, runtimeNames) {
  const names = new Set([
    ...enabledIds.map((id) => pluginName(id, runtimeNames)),
    ...ENVIRONMENT_NAMESPACES,
    ...environmentPlugins(initEvent, enabledIds).map((p) => p.name ?? pluginName(p.source)),
    ...userScopePlugins(initEvent, enabledIds).map((p) => p.name ?? pluginName(p.source)),
  ]);
  const extras = [];
  for (const skill of initEvent?.skills ?? []) {
    const m = /^([^:]+):/.exec(skill);
    if (m && !names.has(m[1])) extras.push(`skill:${skill}`);
  }
  for (const cmd of initEvent?.slash_commands ?? []) {
    const m = /^([^:]+):/.exec(cmd);
    if (m && !names.has(m[1])) extras.push(`slash_command:${cmd}`);
  }
  for (const srv of initEvent?.mcp_servers ?? []) {
    const m = /^plugin:([^:]+):/.exec(srv?.name ?? '');
    if (m && !names.has(m[1])) extras.push(`mcp:${srv.name}`);
  }
  return extras;
}

export function roleCoverageProblems(initEvent, requiredIds, runtimeNames) {
  const exposed = new Set();
  for (const entry of [...(initEvent?.skills ?? []), ...(initEvent?.slash_commands ?? []), ...(initEvent?.agents ?? [])]) {
    const m = /^([^:]+):/.exec(typeof entry === 'string' ? entry : entry?.name ?? '');
    if (m) exposed.add(m[1]);
  }
  for (const srv of initEvent?.mcp_servers ?? []) {
    const m = /^plugin:([^:]+):/.exec(srv?.name ?? '');
    if (m) exposed.add(m[1]);
  }
  return requiredIds.filter((id) => !exposed.has(pluginName(id, runtimeNames))).map((id) => `role-required plugin ${id} exposes no skill, command, agent or MCP server (enabled but not loaded)`);
}

export function findContextUsage(events) {
  const e = events.find((x) => x?.type === 'assistant' && (x.context_usage || x.message?.context_usage));
  return e ? (e.context_usage ?? e.message.context_usage) : null;
}

export function isNameOnlySkill(skill) {
  return (skill?.tokens ?? 0) <= Math.ceil(String(skill?.name ?? '').length / 3) + 2;
}

const pluginSkills = (contextUsage, id, names) => (contextUsage?.skills ?? []).filter((s) => s.plugin_name === pluginName(id, names));

export function listingReport(contextUsage, requiredIds, runtimeNames) {
  return requiredIds.map((id) => {
    const skills = pluginSkills(contextUsage, id, runtimeNames);
    return { plugin: pluginName(id, runtimeNames),skills: skills.length, nameOnly: skills.filter(isNameOnlySkill).length, tokens: skills.reduce((a, s) => a + (s.tokens ?? 0), 0) };
  });
}

export function listingTokensByPlugin(contextUsage) {
  const plugins = {};
  let skill = 0;
  for (const s of contextUsage?.skills ?? []) {
    const t = s.tokens ?? 0;
    const plugin = s.plugin_name ?? 'unknown';
    skill += t;
    plugins[plugin] = (plugins[plugin] ?? 0) + t;
  }
  return { skill, plugins };
}

export function requiredBudget(contextUsage, requiredIds, costEntries, runtimeNames) {
  const rawMax = contextUsage?.raw_max_tokens;
  if (!Number.isFinite(rawMax) || rawMax <= 0) return null;
  const listingTokens = (contextUsage.skills ?? []).reduce((a, s) => a + (s.tokens ?? 0), 0);
  let extraTokens = 0;
  let unmatched = 0;
  for (const id of requiredIds) {
    const plugin = pluginName(id, runtimeNames);
    const entry = id.split('@')[0];
    for (const s of pluginSkills(contextUsage, id, runtimeNames).filter(isNameOnlySkill)) {
      const bare = s.name.slice(plugin.length + 1);
      const matches = costEntries.filter((e) => e.name === bare && pluginCacheOf(e.path)?.plugin === entry);
      if (!matches.length) unmatched += 1;
      const chars = Math.max(0, ...matches.map((e) => e.chars));
      extraTokens += Math.max(0, Math.ceil((chars + plugin.length + 1) / 4) - s.tokens);
    }
  }
  return { listingTokens, extraTokens, unmatched, fraction: Math.ceil(((listingTokens + extraTokens) / rawMax) * 1000) / 1000 };
}

export function installedVersionsOf(configDir, cwd) {
  try {
    const doc = JSON.parse(readFileSync(join(configDir, 'plugins', 'installed_plugins.json'), 'utf8'));
    const out = new Map();
    for (const [key, installs] of Object.entries(doc.plugins ?? {})) {
      const versions = (Array.isArray(installs) ? installs : [])
        .filter((i) => installApplies(i, cwd))
        .map((i) => String(i?.version ?? '')).filter(Boolean)
        .filter((v) => key.includes('@') && existsSync(join(configDir, 'plugins', 'cache', key.split('@')[1], key.split('@')[0], v)));
      if (versions.length) out.set(key, new Set(versions));
    }
    return out;
  } catch {
    return null;
  }
}

export function expectedSkillNames(costEntries, requiredIds, installedVersions, runtimeNames) {
  const names = new Set();
  for (const id of requiredIds) {
    const plugin = id.split('@')[0];
    const ns = pluginName(id, runtimeNames);
    const marketplace = id.split('@')[1];
    const mine = costEntries.filter((e) => e.scope === 'plugin-skills').map((e) => ({ e, c: pluginCacheOf(e.path) }))
      .filter((x) => x.c?.plugin === plugin && (!marketplace || x.c.marketplace === marketplace));
    const installed = installedVersions?.get(id);
    const want = installed?.size
      ? installed
      : new Set([mine.map((x) => x.c.version).sort((a, b) => a.localeCompare(b, undefined, { numeric: true })).at(-1)]);
    for (const x of mine) if (want.has(x.c.version)) names.add(`${ns}:${x.e.name}`);
  }
  return names;
}

export function listingProblems(contextUsage, requiredIds, { skillPlugins, expectedSkills, names: runtimeNames } = {}) {
  if (!requiredIds.length) return [];
  if (!contextUsage) return ['no context_usage in /context output (cannot verify the post-cap skill listing)'];
  const problems = [];
  for (const id of requiredIds) {
    const ns = pluginName(id, runtimeNames);
    const skills = pluginSkills(contextUsage, id, runtimeNames);
    if (!skills.length) {
      const expectsSkills = [...(expectedSkills ?? [])].some((n) => n.startsWith(`${ns}:`));
      if (!skillPlugins || expectsSkills || skillPlugins.has(ns)) problems.push(`role-required plugin ${id} is missing from the post-cap skill listing`);
    } else {
      const bare = skills.filter(isNameOnlySkill);
      if (bare.length) problems.push(`role-required plugin ${id} has ${bare.length} of ${skills.length} skill(s) name-only in the post-cap listing (descriptions dropped by the listing budget): ${bare.map((s) => s.name).join(', ')}`);
      const listed = new Set(skills.map((s) => s.name));
      const absent = [...(expectedSkills ?? [])].filter((n) => n.startsWith(`${ns}:`) && !listed.has(n));
      if (absent.length) problems.push(`role-required plugin ${id} has ${absent.length} expected skill(s) absent from the post-cap listing: ${absent.sort().join(', ')}`);
    }
  }
  return problems;
}

export function countLoadedSkills(initEvent) {
  return (initEvent?.skills?.length ?? 0) + (initEvent?.slash_commands?.length ?? 0);
}

export function evaluateProfile({ enabledIds, requiredIds = [], initEvent, resultEvent, measuredTokens, budget, contextUsage, expectedSkills, runtimeNames, userScopeDirs }) {
  const problems = [];
  if (!initEvent) {
    problems.push('no init event in probe output (spawn failure, timeout, or unexpected stream shape)');
    return { pass: false, problems, environment: [] };
  }
  problems.push(...userScopeProblems(initEvent, enabledIds, userScopeDirs));
  problems.push(...roleCoverageProblems(initEvent, requiredIds, runtimeNames));
  if (contextUsage !== undefined) {
    const skillPlugins = new Set((initEvent.skills ?? []).map((x) => /^([^:]+):/.exec(x)?.[1]).filter(Boolean));
    problems.push(...listingProblems(contextUsage, requiredIds, { skillPlugins, expectedSkills, names: runtimeNames }));
  }
  const { extra, missing } = pluginSourceDiff(initEvent, enabledIds);
  if (extra.length) problems.push(`extra plugin(s) loaded (bloat): ${extra.join(', ')}`);
  if (missing.length) problems.push(`expected plugin(s) did not load: ${missing.join(', ')}`);
  const nsExtras = namespaceExtras(initEvent, enabledIds, runtimeNames);
  if (nsExtras.length) problems.push(`namespaced entries from a disabled/unknown plugin: ${nsExtras.join(', ')}`);
  if (resultEvent && (resultEvent.is_error || resultEvent.subtype !== 'success')) {
    problems.push(`result event reported failure (subtype=${resultEvent.subtype ?? 'unknown'}, is_error=${!!resultEvent.is_error})`);
  }
  if (!Number.isInteger(budget) || budget <= 0) problems.push('profile has no valid contextBudget (hard fail — set one before measuring)');
  else if (measuredTokens === null) problems.push('could not measure first-turn tokens (no result event / missing usage)');
  else if (measuredTokens > budget) problems.push(`first-turn tokens ${measuredTokens} exceed contextBudget ${budget}`);
  return { pass: problems.length === 0, problems, environment: environmentSources(initEvent, enabledIds) };
}

const fmtNum = (n) => (typeof n === 'number' && Number.isFinite(n) ? String(n) : 'n/a');

export function formatNote(profileName, { pass, measured, budget, baseline }) {
  const delta = typeof measured === 'number' && typeof baseline === 'number' ? measured - baseline : null;
  return `${pass ? 'PASS' : 'FAILED'} ${profileName} measured=${fmtNum(measured)} budget=${fmtNum(budget)} baseline=${fmtNum(baseline)} delta=${fmtNum(delta)}`;
}

const jsonStr = (s) => JSON.stringify(String(s));
export function buildLedgerRow(profileName, note, exitCode, { now = new Date(), pid = process.pid } = {}) {
  const iso = now.toISOString().replace(/\.\d{3}Z$/, 'Z');
  const compact = iso.slice(0, 16).replace(/[-:]/g, '');
  const outcome = exitCode === 0 ? 'complete' : 'error';
  return `{"v":1,"ev":"end","flow":"profile-context","run_id":${jsonStr(`profile-context-${profileName}-${compact}-${pid}`)},` +
    `"ended_at":${jsonStr(iso)},"exit_code":${exitCode},"outcome":${jsonStr(outcome)},` +
    `"items_processed":null,"note":${jsonStr(note)}}`;
}
function appendLedger(profileName, note, exitCode, targetPath) {
  if (!targetPath) return;
  try {
    mkdirSync(dirname(targetPath), { recursive: true });
    appendFileSync(targetPath, buildLedgerRow(profileName, note, exitCode) + '\n');
  } catch (e) {
    process.stderr.write(`profile-context-probe: ledger append failed (verdict unaffected): ${e.message}\n`);
  }
}

export function rankToolBytes(body) {
  const tools = (body?.tools ?? []).map((t) => ({ name: t.name, bytes: Buffer.byteLength(JSON.stringify(t), 'utf8') })).sort((a, b) => b.bytes - a.bytes);
  return { total: tools.reduce((n, t) => n + t.bytes, 0), tools };
}

export function pickMainRequest(captured) {
  let best = null;
  for (const c of captured) if (!best || (c.body?.tools?.length ?? 0) > (best.tools?.length ?? 0)) best = c.body;
  return best;
}

export function trimmedProfileNames(registry) {
  return Object.keys(registry.profiles ?? {}).filter((n) => registry.profiles[n]?.denyTools);
}

export function untrimmedSettings(settings, denyTools = []) {
  const { disableWorkflows: _drop, ...rest } = settings;
  const deny = (settings.permissions?.deny ?? []).filter((d) => !denyTools.includes(d));
  return { ...rest, permissions: { ...settings.permissions, deny } };
}

export function formatToolBytes(name, ranking, top = 12) {
  return [`${name} tools=${ranking.tools.length} bytes=${ranking.total}`, ...ranking.tools.slice(0, top).map((t) => `  ${t.name} ${t.bytes}`)].join('\n');
}

export function parseProbeArgs(argv) {
  let profile = null, ledgerFlag, noLedger = false, toolBytes = false, untrimmed = false, billed = false;
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--billed') { billed = true; continue; }
    if (a === '--no-ledger') { noLedger = true; continue; }
    if (a === '--tool-bytes') { toolBytes = true; continue; }
    if (a === '--untrimmed') { untrimmed = true; continue; }
    if (a === '--ledger') {
      ledgerFlag = argv[++i];
      if (!ledgerFlag) throw new Error('--ledger requires a value ("live" or a path)');
      continue;
    }
    if (a === '--profile') {
      profile = argv[++i];
      if (!profile) throw new Error('--profile requires a value');
      continue;
    }
    throw new Error(`unknown argument "${a}"`);
  }
  if (noLedger && ledgerFlag) throw new Error('--no-ledger and --ledger are mutually exclusive');
  if (untrimmed && !toolBytes) throw new Error('--untrimmed requires --tool-bytes');
  return { profile, ledgerFlag, noLedger, toolBytes, untrimmed, ...(billed && { billed }) };
}

export function resolveLedgerTarget({ ledgerFlag, noLedger }, env) {
  if (noLedger) return null;
  if (ledgerFlag === 'live') return ledgerPath(env);
  if (ledgerFlag) return ledgerFlag;
  if (env.HIMMEL_FLOW_RUNS_LEDGER) return ledgerPath(env);
  return null;
}

export function routedModelArgs(router = process.env.CONTEXT_PROBE_ROUTE_MJS || join(REPO_ROOT, 'scripts', 'lanes', 'route.mjs')) {
  const r = spawnSync(process.execPath, [router, 'ask', '--kind', 'context-probe', '--no-lanes', '--record'], { encoding: 'utf8', timeout: 20_000 });
  let route = null;
  try { route = JSON.parse(r.stdout); } catch {}
  if (r.status !== 0 || !route?.alias) throw new Error('route.mjs gave no model for kind context-probe, no claude call');
  return ['--model', route.alias, ...(route.effort_sent ? ['--effort', route.effort_sent] : [])];
}

let modelArgs = null;

function routeOnce() {
  try { modelArgs = routedModelArgs(); }
  catch (e) { process.stderr.write(`profile-context-probe: ${e.message}\n`); process.exitCode = 2; }
  return modelArgs !== null;
}

function spawnClaude(extraArgs, prompt) {
  const args = ['-p', ...modelArgs, '--max-turns', '1', '--permission-mode', 'dontAsk',
    '--output-format', 'stream-json', '--verbose', ...extraArgs, prompt];
  // launch-profile-ok: the probe passes the profile under test via extraArgs (--settings per run)
  // launch-guard-ok: unattended probe (-p is on a continuation line), runs in the repo root
  return spawnSync('claude', args, {
    cwd: REPO_ROOT,
    encoding: 'utf8',
    timeout: CLAUDE_TIMEOUT_MS,
    maxBuffer: 64 * 1024 * 1024,
    env: process.env,
  });
}

function runClaude(extraArgs, prompt = BASELINE_PROMPT, retriesLeft = 1) {
  const r = spawnClaude(extraArgs, prompt);
  if (r.error?.code === 'ETIMEDOUT' && retriesLeft > 0) {
    process.stderr.write('profile-context-probe: spawn timed out — retrying once\n');
    return runClaude(extraArgs, prompt, retriesLeft - 1);
  }
  if (r.error || typeof r.stdout !== 'string') {
    process.stderr.write(`profile-context-probe: spawn failed: ${r.error?.message ?? `signal ${r.signal}`}\n`);
    return { initEvent: null, resultEvent: null, measured: null };
  }
  let events;
  try { events = parseStreamJsonLines(r.stdout); }
  catch (e) {
    process.stderr.write(`profile-context-probe: could not parse stream-json output: ${e.message}\n`);
    return { initEvent: null, resultEvent: null, measured: null };
  }
  const resultEvent = findResultEvent(events);
  return { initEvent: findInitEvent(events), resultEvent, measured: firstTurnTokens(resultEvent), contextUsage: findContextUsage(events) };
}

function bankPreflightSkip(billed) {
  if (!billed && process.env.HIMMEL_BILLED_OK !== '1') return 'makes real, billed claude calls; pass --billed or set HIMMEL_BILLED_OK=1 (on-demand only)';
  const bash = resolveBash();
  if (!bash) return 'no usable bash found to run bank-preflight';
  const preflight = spawnSync(bash, ['scripts/lib/usage-preflight.sh'], { cwd: REPO_ROOT, encoding: 'utf8', timeout: 30_000 });
  if (preflight.error) return `bank-preflight failed to run (${preflight.error.message})`;
  const token = (preflight.stdout ?? '').trim();
  return token === 'PROCEED' ? null : `bank-preflight verdict ${token || '(none)'}`;
}

export function upstreamErrorBody(_err) { return 'upstream request failed'; }

async function captureRequests(extraArgs, prompt = BASELINE_PROMPT) {
  const captured = [];
  const srv = http.createServer((req, res) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      const body = Buffer.concat(chunks);
      if (req.method === 'POST' && req.url.startsWith('/v1/messages')) {
        try { captured.push({ url: req.url, body: JSON.parse(body.toString('utf8')) }); } catch {}
      }
      const up = https.request({ host: 'api.anthropic.com', path: req.url, method: req.method, headers: { ...req.headers, host: 'api.anthropic.com' } }, (ur) => {
        res.writeHead(ur.statusCode, ur.headers);
        ur.pipe(res);
      });
      up.on('error', (e) => { if (!res.headersSent) res.writeHead(502); res.end(upstreamErrorBody(e)); });
      res.on('close', () => up.destroy());
      up.end(body);
    });
  });
  await new Promise((r) => srv.listen(0, '127.0.0.1', r));
  const args = ['-p', ...modelArgs, '--max-turns', '1', '--permission-mode', 'dontAsk', ...extraArgs, prompt];
  // launch-profile-ok: the probe passes the profile under test via extraArgs (--settings per run)
  // launch-guard-ok: unattended probe (-p is on a continuation line), runs in the repo root
  const child = spawn('claude', args, { cwd: REPO_ROOT, env: { ...process.env, ANTHROPIC_BASE_URL: `http://127.0.0.1:${srv.address().port}` }, stdio: 'ignore' });
  const timer = setTimeout(() => child.kill(), CLAUDE_TIMEOUT_MS);
  const code = await new Promise((r) => { child.on('close', r); child.on('error', () => r(-1)); });
  clearTimeout(timer);
  srv.close();
  srv.closeAllConnections();
  return code === 0 ? captured : [];
}

async function toolBytesMain(opts) {
  const skip = bankPreflightSkip(opts.billed);
  if (skip) { process.stdout.write(`profile-context-probe: skipped — ${skip}\n`); process.exitCode = 3; return; }
  if (!routeOnce()) return;
  let registry, installed;
  try {
    registry = loadRegistry();
    installed = readEnabledPluginIds(homedir(), REPO_ROOT, process.env.CLAUDE_CONFIG_DIR);
  } catch (e) { process.stderr.write(`profile-context-probe: ${e.message}\n`); process.exitCode = 2; return; }
  const names = opts.profile ? [opts.profile] : trimmedProfileNames(registry);
  const unknown = names.find((n) => !registry.profiles?.[n]);
  if (unknown) { process.stderr.write(`profile-context-probe: unknown profile "${unknown}"\n`); process.exitCode = 2; return; }
  const configDir = process.env.CLAUDE_CONFIG_DIR || join(homedir(), '.claude');
  const skillEntries = scanSkillCosts({ cwd: REPO_ROOT, configDir }).entries;
  const settingsDir = mkdtempSync(join(tmpdir(), 'profile-tool-bytes-'));
  try {
    for (const name of names) {
      let settings;
      try { settings = resolveProfileByName(name, { installed, skillEntries, configDir, cwd: REPO_ROOT }); }
      catch (e) { process.stderr.write(`profile-context-probe: ${e.message}\n`); process.exitCode = 2; return; }
      if (opts.untrimmed) settings = untrimmedSettings(settings, registry.profiles[name].denyTools ?? []);
      const settingsPath = join(settingsDir, `${name}.json`).replace(/\\/g, '/');
      writeFileSync(settingsPath, JSON.stringify(settings));
      const main = pickMainRequest(await captureRequests(['--settings', settingsPath]));
      const label = opts.untrimmed ? `${name} (untrimmed)` : name;
      process.stdout.write(main ? `${formatToolBytes(label, rankToolBytes(main))}\n` : `${label}: no /v1/messages request captured\n`);
      if (!main) process.exitCode = 1;
    }
  } finally {
    try { rmSync(settingsDir, { recursive: true, force: true }); } catch {}
  }
}

function main() {
  let opts;
  try { opts = parseProbeArgs(process.argv.slice(2)); }
  catch (e) { process.stderr.write(`profile-context-probe: ${e.message}\n`); process.exitCode = 2; return; }
  const ledgerTarget = resolveLedgerTarget(opts, process.env);

  const skip = bankPreflightSkip(opts.billed);
  if (skip) { process.stdout.write(`profile-context-probe: skipped — ${skip}\n`); process.exitCode = 3; return; }
  if (!routeOnce()) return;

  process.stdout.write('profile-context-probe: measuring baseline (no --settings)…\n');
  const baselineRun = runClaude([]);
  if (baselineRun.measured === null) process.stderr.write('profile-context-probe: baseline measurement failed — deltas will read n/a\n');
  const baseline = baselineRun.measured;

  let registry, profileNames, installed;
  try {
    registry = loadRegistry();
    profileNames = Object.keys(registry.profiles ?? {}).filter((name) => name !== 'operator');
    installed = readEnabledPluginIds(homedir(), REPO_ROOT, process.env.CLAUDE_CONFIG_DIR);
  } catch (e) {
    process.stderr.write(`profile-context-probe: ${e.message}\n`);
    process.exitCode = 2;
    return;
  }
  if (opts.profile) {
    if (!profileNames.includes(opts.profile)) { process.stderr.write(`profile-context-probe: unknown profile "${opts.profile}" (known: ${profileNames.join(', ')})\n`); process.exitCode = 2; return; }
    profileNames = [opts.profile];
  }

  let scanned;
  const configDir = process.env.CLAUDE_CONFIG_DIR || join(homedir(), '.claude');
  const costEntries = () => (scanned ??= scanSkillCosts({ cwd: REPO_ROOT, configDir }).entries);
  let anyFailed = false;
  const settingsDir = mkdtempSync(join(tmpdir(), 'profile-context-'));
  try {
    for (const name of profileNames) {
      let settings;
      try {
        settings = resolveProfileByName(name, { installed, skillEntries: costEntries(), configDir, cwd: REPO_ROOT });
      } catch (e) {
        process.stderr.write(`profile-context-probe: ${e.message}\n`);
        process.exitCode = 2;
        return;
      }
      const enabledIds = Object.entries(settings.enabledPlugins).filter(([, on]) => on).map(([id]) => id);
      const budget = registry.profiles[name].contextBudget;

      const settingsPath = join(settingsDir, `${name}.json`).replace(/\\/g, '/');
      writeFileSync(settingsPath, JSON.stringify(settings));
      let run, ctxRun;
      try {
        run = runClaude(['--settings', settingsPath]);
        ctxRun = runClaude(['--settings', settingsPath], '/context');
      } finally {
        try { unlinkSync(settingsPath); } catch {}
      }

      const requiredIds = ROLE_REQUIRES[name] ?? [];
      const runtimeNames = runtimeNamesOf(configDir, REPO_ROOT);
      const { pass, problems, environment } = evaluateProfile({ enabledIds, requiredIds, initEvent: run.initEvent, resultEvent: run.resultEvent, measuredTokens: run.measured, budget, contextUsage: ctxRun.contextUsage ?? null, expectedSkills: expectedSkillNames(costEntries(), requiredIds, installedVersionsOf(configDir, REPO_ROOT), runtimeNames), runtimeNames, userScopeDirs: userScopeSkillDirs(configDir) });
      const note = `${formatNote(name, { pass, measured: run.measured, budget, baseline })} skills=${countLoadedSkills(run.initEvent)} required=${requiredIds.length}`;
      process.stdout.write(note + '\n');
      const need = requiredBudget(ctxRun.contextUsage, requiredIds, costEntries(), runtimeNames);
      if (need) process.stdout.write(`  budget to fit required set: skillListingBudgetFraction >= ${need.fraction} (listing ${need.listingTokens} tok + ${need.extraTokens} tok of descriptions${need.unmatched ? `; ${need.unmatched} name-only skill(s) not in the skill-cost scan, so this is a lower bound` : ''})\n`);
      for (const r of listingReport(ctxRun.contextUsage, requiredIds, runtimeNames)) process.stdout.write(`  listing ${r.plugin}: ${r.skills} skill(s), ${r.nameOnly} name-only, ${r.tokens} tok\n`);
      if (environment.length) process.stdout.write(`  environment: ${environment.join(', ')}\n`);
      for (const p of problems) process.stdout.write(`  - ${p}\n`);
      appendLedger(name, note, pass ? 0 : 1, ledgerTarget);
      if (!pass) anyFailed = true;
    }
  } finally {
    try { rmSync(settingsDir, { recursive: true, force: true }); } catch {}
  }

  process.stdout.write(anyFailed ? 'profile-context-probe: FAILED — one or more profiles regressed\n' : 'profile-context-probe: PASS — all profiles within budget\n');
  process.exitCode = anyFailed ? 1 : 0;
}

if (isMain(import.meta.url)) {
  await loadListingLib();
  const toolBytesOpts = (() => { try { return parseProbeArgs(process.argv.slice(2)); } catch { return null; } })();
  if (toolBytesOpts?.toolBytes) await toolBytesMain(toolBytesOpts);
  else main();
}
