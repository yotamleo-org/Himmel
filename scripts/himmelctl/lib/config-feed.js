'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const statusReportLib = require('./status-report.js');
const probesLib = require('./probes.js');
const redactLib = require('./redact.js');
const { himmelIdentity } = require('./helpers.js');
const adopterProfileLib = require('./adopter-profile.js');
const bundlesLib = require('./feed-bundles.js');
const wiringLib = require('./wiring-rows.js');
const behaviourConfigLib = require('./behaviour-config.js');
const { resolveBash } = require('../../hooks/run-hook-with-bash.js');

const SCHEMA = 'himmel-config-feed/1';

const REPROBE_BUDGET_MS = 240000;
const CADENCE_STATUS_TIMEOUT_MS = 15000;

const INITIATIVE_WORKERS = ['execute', 'prcheck', 'pr', 'ticket', 'merge', 'public', 'handover'];
const INITIATIVE_GUARD = new Set(['merge', 'public']);

const CADENCES = [
  { name: 'pipeline', script: 'scripts/luna/pipeline-cadence.sh', evidence: 'log', cost: 'runs Claude-backed harvest/synthesize and draws the subscription bank' },
  { name: 'qmd', script: 'scripts/luna/qmd-cadence.sh', evidence: 'log', cost: 'none (local qmd reindex)' },
  { name: 'doctor', script: 'scripts/doctor-cadence.sh', evidence: 'doctor-last', cost: 'none' },
  { name: 'rollup', script: 'scripts/eval/rollup-cadence.sh', evidence: 'log', cost: 'none' },
];

function checkoutRoot() {
  return process.env.HIMMELCTL_REPO_ROOT || path.resolve(__dirname, '..', '..', '..');
}
const anchorCache = new Map();
function repoRoot() {
  const root = checkoutRoot();
  if (anchorCache.has(root)) return anchorCache.get(root);
  let anchor = root;
  if (fs.existsSync(path.join(root, '.git'))) {
    const r = spawnSync('git', ['-C', root, 'rev-parse', '--path-format=absolute', '--git-common-dir'], { encoding: 'utf8', timeout: 5000 });
    const common = r.status === 0 ? r.stdout.trim() : '';
    if (common && path.basename(common) === '.git') anchor = path.dirname(common);
  }
  anchorCache.set(root, anchor);
  return anchor;
}
function scriptRoot() {
  return process.env.HIMMEL_REPORT_CADENCE_ROOT || repoRoot();
}
function homeDir() {
  return process.env.HOME || os.homedir();
}

function doctorPath() {
  if (process.env.HIMMEL_REPORT_DOCTOR) return process.env.HIMMEL_REPORT_DOCTOR;
  const root = repoRoot();
  let base = root;
  if (fs.existsSync(path.join(root, '.git'))) {
    const r = spawnSync('git', ['-C', root, 'rev-parse', '--path-format=absolute', '--git-common-dir'], { encoding: 'utf8', timeout: 5000 });
    const common = r.status === 0 ? r.stdout.trim() : '';
    if (common && path.basename(common) === '.git') base = path.dirname(common);
  }
  const p = path.join(base, 'scripts', 'himmel-doctor.sh');
  return fs.existsSync(p) ? p : path.join(root, 'scripts', 'himmel-doctor.sh');
}

function readJson(p) {
  try { return JSON.parse(fs.readFileSync(p, 'utf8')); } catch { return null; }
}
let envStatus = 'ok';
function readDotEnv() {
  try {
    const raw = fs.readFileSync(path.join(repoRoot(), '.env'), 'utf8');
    envStatus = 'ok';
    return raw;
  } catch (e) {
    envStatus = e && e.code === 'ENOENT' ? 'absent' : 'unreadable';
    return '';
  }
}
function mtimeIso(p) {
  try { return fs.statSync(p).mtime.toISOString(); } catch { return null; }
}

function fallbackRemedy(o) {
  const ctl = 'node scripts/himmelctl/bin.js';
  switch (o.source) {
    case 'item':
      return o.id === 'luna-sources'
        ? `${ctl} status --items luna-sources   # then fix the failing source itself`
        : `${ctl} ensure --items ${o.id}`;
    case 'doctor': return `bash scripts/himmel-doctor.sh   # see ${String(o.id).replace(/^doctor:/, '')}`;
    case 'plugin': return 'bash scripts/machine-setup/plugin-profile.sh list --json';
    case 'secret': return `set ${String(o.id).replace(/^secret:/, '')} in the environment or the repo .env (see scripts/himmelctl/lib/secrets-manifest.json)`;
    default: return `${ctl} status`;
  }
}

const OPERATOR_DOCTOR = /^C12-/;
const SCOPES = new Set(['shared', 'project']);
const PROJECT_SECRETS = new Set(['JIRA_PROJECT_KEY']);
const SHARED_ITEM_KINDS = new Set(['dep', 'scheduler', 'lane', 'vault', 'plugin', 'mcp']);
const CONFIGURE_TILE = { initiative: 'scope', plugin: 'scope', cadence: 'scope', lane: 'review' };

function classifyRow(o) {
  const bare = String(o.id || '').replace(/^(doctor|probe-disagree|secret):/, '');
  let scope = 'project';
  if (o.source === 'cadence' || o.source === 'plugin' || o.source === 'lane' || o.source === 'flag') scope = 'shared';
  else if (o.source === 'secret') scope = PROJECT_SECRETS.has(bare) ? 'project' : 'shared';
  else if (o.source === 'doctor') scope = SCOPES.has(o.scope) ? o.scope : 'project';
  else if (o.source === 'item') scope = SCOPES.has(o.healthScope) ? o.healthScope : SHARED_ITEM_KINDS.has(o.kind) ? 'shared' : 'project';
  const remedy = String((o.fix && o.fix.remedy) || '').trim();
  if (o.source === 'secret') return { scope, by: 'configure', tile: /^JIRA_/.test(bare) ? 'tracker' : 'secrets' };
  if (CONFIGURE_TILE[o.source] && !(o.control && o.control.class === 'display-only')) return { scope, by: 'configure', tile: CONFIGURE_TILE[o.source] };
  if (o.source === 'doctor' && OPERATOR_DOCTOR.test(bare) && remedy) return { scope, by: 'operator' };
  return { scope, by: 'chief' };
}

function mkRow(o) {
  const fix = o.fix || { remedy: '', owner: 'user' };
  if ((o.health === 'fail' || o.health === 'warn') && !String(fix.remedy || '').trim()) {
    return mkRow({ ...o, fix: { ...fix, remedy: fallbackRemedy(o) } });
  }
  const { scope, by, tile } = classifyRow({ ...o, fix });
  return {
    scope,
    ...(typeof o.repo === 'string' && o.repo ? { repo: o.repo } : {}),
    id: o.id,
    source: o.source,
    group: o.group,
    title: o.title || o.id,
    declared: o.declared,
    installed: o.installed,
    fires: o.fires || { state: 'unverified', evidence: null, at: null },
    health: o.health,
    fix: tile ? { ...fix, by, tile } : { ...fix, by },
    probedAt: o.probedAt,
    control: o.control || { class: 'display-only' },
    sensitive: o.sensitive === true,
  };
}

const SEVERITY_HEALTH = { green: 'ok', degraded: 'warn', red: 'fail', 'n/a': 'off' };
const SEVERITY_INSTALLED = { green: 'present', degraded: 'degraded', red: 'absent', 'n/a': 'n/a' };

function itemGroup(item) {
  if (item.kind === 'scheduler') return 'cadence';
  if (item.kind === 'vault') return 'vault';
  if (item.kind === 'wiring' || item.kind === 'hook') return 'guard';
  if (item.kind === 'lane') return /^(bridge|telegram)/.test(item.id) ? 'bridge' : 'lane';
  return 'core';
}

function remedyFromDetail(detail) {
  const m = /\((?:[^()]*?(?:with|run):\s*)?((?:bash|npm|node|cd|himmelctl|git|bun|brew|pip3?)\s[^)]*)\)/.exec(String(detail || ''));
  return m ? m[1].trim() : '';
}

function itemRows(ctx) {
  const { manifest, scope, targetPath, answers, itemIds, probedAt, foldedIds } = ctx;
  if (!answers) return [];
  const known = new Set(manifest.items.map((i) => i.id));
  const wanted = itemIds ? itemIds.filter((i) => known.has(i) && !foldedIds.has(i)) : null;
  if (wanted && wanted.length === 0) return [];
  const report = statusReportLib.statusReport({ manifest, scope, targetPath, answers, itemIds: wanted || undefined });
  const byId = new Map(manifest.items.map((i) => [i.id, i]));
  return report.items.filter((r) => !foldedIds.has(r.id)).map((r) => {
    const m = byId.get(r.id) || {};
    return mkRow({
      id: r.id,
      source: 'item',
      kind: r.kind,
      healthScope: m.healthScope,
      repo: m.repo,
      group: itemGroup({ kind: r.kind, id: r.id }),
      declared: { where: `scripts/install/manifest.json#${r.id}`, desired: r.desired === true ? 'wanted' : 'not wanted', profile: (m.profiles || []).join(',') },
      installed: { state: SEVERITY_INSTALLED[r.severity] || 'n/a', detail: r.detail || '' },
      health: SEVERITY_HEALTH[r.severity] || 'info',
      fix: { remedy: remedyFromDetail(r.detail), owner: 'user' },
      probedAt,
    });
  });
}

const DOCTOR_HEALTH = { FAIL: 'fail', WARN: 'warn', INFO: 'info', OK: 'ok' };
const DOCTOR_QUICK = ['C13', 'C45', 'C47', 'C48', 'C77', 'C148'];
const DOCTOR_DAY_MS = 26 * 3600 * 1000;

function savedDoctor() {
  const dir = process.env.HIMMEL_DOCTOR_STATE_DIR || path.join(homeDir(), '.himmel', 'state', 'doctor-cadence');
  const saved = readJson(path.join(dir, 'report.json'));
  return saved && Array.isArray(saved.rows) && Math.abs(Date.now() - Date.parse(saved.at)) < DOCTOR_DAY_MS ? saved.rows : null;
}

const checkOf = (id) => id.split('-')[0];

function askedChecks(itemIds) {
  const asked = (itemIds || []).filter((i) => /^doctor:C\d+/.test(i)).map((i) => checkOf(i.slice('doctor:'.length)));
  return asked.length > 0 ? [...new Set(asked)] : null;
}

function doctorRows(ctx) {
  const { probedAt } = ctx;
  const doc = doctorPath();
  const asked = askedChecks(ctx.itemIds);
  const saved = asked ? null : savedDoctor();
  const only = asked || (saved && DOCTOR_QUICK);
  const r = spawnSync(resolveBash({ env: process.env }), [doc, '--json', '--no-color', ...(only ? ['--only', only.join(',')] : [])], { encoding: 'utf8', timeout: REPROBE_BUDGET_MS, maxBuffer: 32 * 1024 * 1024 });
  const fires = { state: 'unverified', evidence: null, at: null };
  const answers = [];
  for (const line of String(r.stdout || '').split('\n')) {
    if (!line.trim()) continue;
    let o;
    try { o = JSON.parse(line); } catch { continue; }
    if (o && typeof o.id === 'string') answers.push(o);
  }
  const kept = (saved || []).filter((o) => answers.length === 0 || !DOCTOR_QUICK.includes(checkOf(o.id)));
  const rows = [];
  for (const o of [...kept, ...answers]) {
    rows.push(mkRow({
      id: `doctor:${o.id}`,
      source: 'doctor',
      scope: o.scope,
      repo: o.repo,
      group: 'core',
      title: o.msg || o.id,
      declared: { where: `scripts/himmel-doctor.sh#${o.id}`, desired: 'check', profile: 'all' },
      installed: { state: 'n/a', detail: o.msg || '' },
      fires,
      health: DOCTOR_HEALTH[o.sev] || 'info',
      fix: { remedy: o.remedy || '', owner: 'user' },
      probedAt: o.at || probedAt,
    }));
  }
  if (answers.length === 0 || r.error || r.signal) {
    rows.push(mkRow({
      id: 'doctor:run',
      source: 'doctor',
      group: 'core',
      title: 'himmel-doctor did not produce a report',
      declared: { where: 'scripts/himmel-doctor.sh', desired: 'check', profile: 'all' },
      installed: { state: 'degraded', detail: r.error ? String(r.error.message) : (r.signal ? `killed by ${r.signal}` : `exit ${r.status}`) },
      health: 'warn',
      fix: { remedy: 'bash scripts/himmel-doctor.sh', owner: 'user' },
      probedAt,
    }));
  }
  return rows;
}

function lastRunFromLogs(name) {
  const dir = path.join(homeDir(), '.claude', `${name}-cadence`);
  let files = [];
  try { files = fs.readdirSync(dir).filter((f) => f.endsWith('.log')).sort(); } catch { }
  let best = null;
  for (const file of files) {
    let raw;
    try { raw = fs.readFileSync(path.join(dir, file), 'utf8'); } catch { continue; }
    const fired = [...raw.matchAll(/^\[fired (\d{4})-(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)\]/gm)].pop();
    if (!fired) continue;
    const at = new Date(+fired[1], +fired[2] - 1, +fired[3], +fired[4], +fired[5], +fired[6]);
    if (Number.isNaN(at.getTime()) || (best && best.at >= at)) continue;
    const exit = /^\[exit rc=(\d+)\]/m.exec(raw.slice(fired.index));
    best = { at, file, rc: exit ? exit[1] : null };
  }
  return best;
}

function cadenceRow(c, ctx) {
  const { probedAt, manifest } = ctx;
  const id = `${c.name}-cadence`;
  const item = manifest.items.find((i) => i.id === id);
  const declared = {
    where: item ? `scripts/install/manifest.json#${id}` : c.script,
    desired: 'opt-in',
    profile: item ? (item.profiles || []).join(',') : 'all',
  };
  const script = path.join(scriptRoot(), c.script);
  const r = spawnSync(resolveBash({ env: process.env }), [script, 'status'], { encoding: 'utf8', timeout: CADENCE_STATUS_TIMEOUT_MS });
  const out = String(r.stdout || '');
  const armed = /^ARMED\b/m.test(out);
  const broken = r.error || r.signal || (r.status !== 0 && !/^not armed\b/m.test(out));
  let fires = { state: 'unverified', evidence: null, at: null };
  if (c.evidence === 'doctor-last') {
    const at = mtimeIso(path.join(homeDir(), '.himmel', 'state', 'doctor-cadence', 'last.tsv'));
    if (at) fires = { state: 'yes', evidence: 'doctor-cadence last.tsv mtime', at };
  } else if (c.evidence === 'log') {
    const run = lastRunFromLogs(c.name);
    fires = run
      ? { state: 'yes', evidence: `${run.file} run log, ${run.rc === null ? 'no exit line (still running, or died)' : `exit rc=${run.rc}`}`, at: run.at.toISOString() }
      : { state: 'no-run', evidence: `no run recorded in ~/.claude/${c.name}-cadence/*.log`, at: null };
  }
  const state = broken ? 'n/a' : armed ? 'present' : 'absent';
  return mkRow({
    id, source: 'cadence', group: 'cadence', title: `${c.name} cadence`, declared,
    installed: { state, detail: broken ? (String(r.stderr || out).split('\n')[0] || 'status failed') : out.split('\n')[0] },
    fires,
    health: broken ? 'warn' : armed ? 'ok' : 'off',
    fix: { remedy: broken ? `bash ${c.script} status` : armed ? '' : `bash ${c.script} arm`, owner: 'user' },
    probedAt,
    control: { class: 'toggle', action: armed ? 'cadence.disarm' : 'cadence.arm', target: c.name, consent: 'typed', cost: c.cost, script: c.script },
  });
}

function cadenceRows(ctx) {
  const want = ctx.itemIds;
  return CADENCES.filter((c) => !want || want.includes(`${c.name}-cadence`)).map((c) => cadenceRow(c, ctx));
}

function pluginRows(ctx) {
  const script = path.join(scriptRoot(), 'scripts', 'machine-setup', 'plugin-profile.sh');
  if (!fs.existsSync(script)) return [];
  const r = spawnSync(resolveBash({ env: process.env }), [script, 'list', '--json'], { encoding: 'utf8', timeout: 30000 });
  let data;
  try { data = JSON.parse(r.stdout); } catch {
    return [mkRow({
      id: 'plugin:run', source: 'plugin', group: 'core', title: 'plugin profile probe',
      declared: { where: 'scripts/machine-setup/plugin-profile.sh', desired: 'readable', profile: 'all' },
      installed: { state: 'n/a', detail: r.error ? String(r.error.message) : `no JSON (exit ${r.status})` },
      health: 'warn', fix: { remedy: '', owner: 'user' }, probedAt: ctx.probedAt,
      control: { class: 'display-only', reason: 'probe failure' },
    })];
  }
  return (data.onDemand || []).map((p) => mkRow({
    id: `plugin:${p.spec}`, source: 'plugin', group: 'core', title: p.spec,
    declared: { where: 'scripts/lanes/plugin-profiles.json (onDemand)', desired: 'opt-in', profile: 'all' },
    installed: { state: p.state === 'enabled' ? 'present' : 'absent', detail: p.neededBy || '' },
    health: p.state === 'enabled' ? 'ok' : 'off',
    fix: { remedy: `himmelctl profile ${p.state === 'enabled' ? 'disable' : 'enable'} ${p.spec}`, owner: 'user' },
    probedAt: ctx.probedAt,
    control: { class: 'toggle', action: p.state === 'enabled' ? 'plugin.disable' : 'plugin.enable', target: p.spec, consent: 'plain' },
  }));
}

function laneRows(ctx) {
  const base = readJson(path.join(repoRoot(), 'scripts', 'lanes', 'lanes.json'));
  if (!base || !Array.isArray(base.lanes)) return [];
  const local = readJson(path.join(repoRoot(), 'scripts', 'lanes', 'lanes.local.json'));
  const overridden = new Set(((local && local.lanes) || []).map((l) => l && l.id).filter(Boolean));
  return base.lanes.filter((l) => l && l.id).map((l) => mkRow({
    id: `lane:${l.id}`, source: 'lane', group: 'lane', title: l.label || l.id,
    declared: { where: `scripts/lanes/lanes.json#${l.id}`, desired: 'registered', profile: 'all' },
    installed: { state: 'present', detail: overridden.has(l.id) ? 'local override in lanes.local.json' : 'registry default' },
    health: 'info',
    fix: { remedy: `himmelctl config get lanes.${l.id}`, owner: 'user' },
    probedAt: ctx.probedAt,
    control: { class: 'toggle', action: 'config.lanes', target: l.id, consent: 'plain' },
  }));
}

function initiativeRows(ctx) {
  let raw = '';
  try { raw = behaviourConfigLib.readConfigVar('HIMMEL_INITIATIVE', path.join(repoRoot(), '.env')).value; } catch { }
  const active = new Set(raw.split(',').map((s) => s.trim()).filter(Boolean));
  return INITIATIVE_WORKERS.map((worker) => {
    const on = active.has(worker);
    const guard = INITIATIVE_GUARD.has(worker);
    return mkRow({
      id: `initiative:${worker}`, source: 'initiative', group: 'core', title: `initiative.${worker}`,
      declared: { where: '~/.himmel/himmel.conf#HIMMEL_INITIATIVE', desired: 'opt-in', profile: 'all' },
      installed: { state: on ? 'present' : 'absent', detail: on ? 'on' : 'off' },
      health: on ? 'ok' : 'off',
      fix: { remedy: `himmelctl config set initiative.${worker} ${on ? 'off' : 'on'}`, owner: 'user' },
      probedAt: ctx.probedAt,
      control: guard
        ? { class: 'display-only', reason: 'widens agent autonomy (guard-class)' }
        : { class: 'toggle', action: 'config.initiative', target: worker, consent: 'plain' },
    });
  });
}

function flagRows(ctx) {
  const reg = readJson(path.join(__dirname, 'bypass-flags.json'));
  return ((reg && reg.flags) || []).map((f) => mkRow({
    id: `flag:${f.name}`, source: 'flag', group: 'guard', title: f.name,
    declared: { where: (f.hooks || []).join(', '), desired: 'off', profile: 'all' },
    installed: { state: 'n/a', detail: f.bypasses },
    health: 'info',
    fix: { remedy: f.remedy, owner: 'operator-launch-shell' },
    probedAt: ctx.probedAt,
    control: { class: 'display-only', reason: 'launch-shell variable' },
  }));
}

function featureGroup(feature) {
  if (feature === 'cadence') return 'cadence';
  if (feature === 'bridge') return 'bridge';
  if (/^lane:/.test(feature)) return 'lane';
  return 'vault';
}

const PRESENCE_SOURCES = {
  FIRECRAWL_API_KEY: { kind: 'repo-env' },
  FIRECRAWL_BASE_URL: { kind: 'process-env' },
  GEMINI_API_KEY: { kind: 'process-env' },
  JIRA_API_TOKEN: { kind: 'repo-env' },
  JIRA_BASE_URL: { kind: 'config' },
  JIRA_EMAIL: { kind: 'config' },
  JIRA_PROJECT_KEY: { kind: 'config' },
  TELEGRAM_BOT_TOKEN: { kind: 'bridge-env' },
  TELEGRAM_MONITOR_BOT_TOKEN: { kind: 'bridge-env' },
  TELEGRAM_MONITOR_CHAT_ID: { kind: 'bridge-env' },
  WHISPER_MODEL: { kind: 'file', home: '.himmel/whisper/ggml-small.bin', override: 'WHISPER_MODEL', dirVar: 'WHISPER_DIR', name: 'ggml-small.bin' },
};

function envFileHasKey(file, key) {
  let raw;
  try { raw = fs.readFileSync(file, 'utf8'); } catch { return false; }
  const head = `^[ \\t]*(?:export[ \\t]+)?${key}[ \\t]*=[ \\t]*`;
  return new RegExp(`${head}(?!["']{0,2}[ \\t]*(?:#.*)?\\r?$)\\S`, 'm').test(raw)
    || new RegExp(`${head}["'](?:[ \\t]*\\r?\\n)+[ \\t]*[^\\s"']`, 'm').test(raw);
}
function expandHome(p) {
  return /^~\//.test(p) ? path.join(homeDir(), p.slice(2)) : p;
}
function nonEmptyFile(p) {
  try { const st = fs.statSync(p); return st.isFile() && st.size > 0; } catch { return false; }
}

function keyringHas(name) {
  try { return Boolean(require('../../lib/resolve-secrets.mjs').resolveSecrets(repoRoot(), [name])[name]); } catch { return false; }
}

function bridgeEnvFile() {
  return process.env.TELEGRAM_ENV ? expandHome(process.env.TELEGRAM_ENV) : path.join(homeDir(), '.claude', 'channels', 'telegram', '.env');
}

function unreadableSecretFile(name) {
  const kind = (PRESENCE_SOURCES[name] || {}).kind;
  const file = { config: path.join(repoRoot(), '.env'), 'repo-env': path.join(repoRoot(), '.env'), 'bridge-env': bridgeEnvFile() }[kind];
  if (!file) return '';
  try { fs.readFileSync(file); } catch (e) { return e.code === 'ENOENT' ? '' : file; }
  return '';
}

function secretPresent(name) {
  const src = PRESENCE_SOURCES[name];
  if (!src) return false;
  const env = process.env;
  if (src.kind === 'config') {
    if (env[name]) return true;
    try { return Boolean(behaviourConfigLib.readConfigVar(name, path.join(repoRoot(), '.env')).value); } catch { return false; }
  }
  if (src.kind === 'repo-env') return envFileHasKey(path.join(repoRoot(), '.env'), name) || keyringHas(name);
  if (src.kind === 'process-env') return Boolean(env[name]);
  if (src.kind === 'bridge-env') return envFileHasKey(bridgeEnvFile(), name) || Boolean(require('./bot-roles.js').bridgeKeyring(name, env));
  if (src.kind === 'file') {
    const set = behaviourConfigLib.envOrConf(src.override);
    let p;
    if (set) p = expandHome(set);
    else if (src.dirVar && env[src.dirVar]) p = path.join(expandHome(env[src.dirVar]), src.name);
    else p = path.join(homeDir(), ...src.home.split('/'));
    return nonEmptyFile(p);
  }
  return false;
}

function secretRows(ctx) {
  const man = readJson(path.join(__dirname, 'secrets-manifest.json'));
  const active = adopterProfileLib.resolveActiveFeatures(ctx.answers);
  return [...((man && man.secrets) || []), ...require('./secret-store.js').CONFIG_SETTINGS].map((s) => {
    const present = secretPresent(s.name);
    const unread = present ? '' : unreadableSecretFile(s.name);
    const inScope = active === null || active.has(s.feature);
    return mkRow({
      id: `secret:${s.name}`, source: 'secret', group: featureGroup(s.feature || ''), title: s.name,
      declared: { where: s.store === 'himmel-conf' ? `scripts/himmelctl/lib/secret-store.js#CONFIG_SETTINGS.${s.name}` : `scripts/himmelctl/lib/secrets-manifest.json#${s.name}`, desired: s.required, profile: s.feature || '' },
      installed: { state: present ? 'present' : 'absent', detail: present ? 'set' : unread ? `not known: cannot read ${unread}` : 'not set' },
      health: present ? 'ok' : s.required === 'required' && inScope ? 'fail' : 'off',
      fix: { remedy: present ? '' : unread ? `make ${unread} a file you can read` : (s.obtain || ''), owner: 'user' },
      probedAt: ctx.probedAt,
      control: { class: 'display-only', reason: 'secrets are presence-only' },
      sensitive: true,
    });
  });
}

function buildFeed(args) {
  const served = checkoutRoot();
  const prev = process.env.HIMMELCTL_REPO_ROOT;
  process.env.HIMMELCTL_REPO_ROOT = repoRoot();
  try {
    return composeFeed({ ...args, served });
  } finally {
    if (prev === undefined) delete process.env.HIMMELCTL_REPO_ROOT;
    else process.env.HIMMELCTL_REPO_ROOT = prev;
  }
}

const DOCTOR_OWNER = {
  'C16-status': null,
  'C19-observability': 'observability-stack',
  'C28-guardrail-consent': 'guardrail-block-global',
  'C9-scheduler': 'scheduler-backend',
  'C30-bridge-liveness': 'bridge-health',
  'C20-node': 'node',
};
const HEALTH_RANK = { fail: 2, warn: 1 };

function foldDoctorRows(rows, probedAt) {
  const out = [];
  const disagree = new Map();
  for (const r of rows) {
    const did = r.source === 'doctor' ? r.id.replace(/^doctor:/, '') : null;
    if (!did || !Object.prototype.hasOwnProperty.call(DOCTOR_OWNER, did)) { out.push(r); continue; }
    const owner = DOCTOR_OWNER[did];
    const owned = rows.filter((x) => (owner === null ? (x.source === 'item' || x.source === 'cadence') : x.id === owner && x.source === 'item'));
    if (owned.length === 0) { out.push(r); continue; }
    const ownerRank = Math.max(...owned.map((x) => HEALTH_RANK[x.health] || 0));
    const docRank = HEALTH_RANK[r.health] || 0;
    if (docRank > ownerRank && !(disagree.has(did) && HEALTH_RANK[disagree.get(did).r.health] >= docRank)) disagree.set(did, { r, ownerRank });
  }
  for (const [did, { r, ownerRank }] of disagree) {
    const owner = DOCTOR_OWNER[did];
    const ownerLabel = owner === null ? 'status' : owner;
    const ownerHealth = ownerRank === 2 ? 'fail' : ownerRank === 1 ? 'warn' : 'ok';
    const msg = `probes disagree: doctor ${did} says ${r.health}, status ${ownerLabel} says ${ownerHealth}`;
    out.push(mkRow({
      id: `probe-disagree:${did}`, source: 'doctor', scope: r.scope, repo: r.repo, group: 'core', title: msg,
      declared: { where: `scripts/himmel-doctor.sh#${did}`, desired: 'agree', profile: 'all' },
      installed: { state: 'degraded', detail: `${msg} (${r.title})` },
      health: r.health,
      fix: { remedy: owner === null ? 'node scripts/himmelctl/bin.js status   # and: bash scripts/himmel-doctor.sh' : `node scripts/himmelctl/bin.js status --items ${owner}   # compare with: bash scripts/himmel-doctor.sh`, owner: 'user' },
      probedAt,
    }));
  }
  return out;
}

function composeFeed({ manifest, scope, targetPath, answers, items, served, deep }) {
  const probedAt = new Date().toISOString();
  const itemIds = items && items.length > 0 ? items : null;
  const foldedIds = new Set(CADENCES.map((c) => `${c.name}-cadence`));
  const ctx = { manifest, scope, targetPath, answers, itemIds, probedAt, foldedIds };
  const wants = (prefix) => !itemIds || itemIds.some((i) => i.startsWith(prefix));

  let rows = [];
  rows = rows.concat(itemRows(ctx));
  if (wants('doctor:')) rows = rows.concat(doctorRows(ctx));
  rows = rows.concat(cadenceRows(ctx));
  if (wants('plugin:')) rows = rows.concat(pluginRows(ctx));
  if (wants('lane:')) rows = rows.concat(laneRows(ctx));
  if (wants('initiative:')) rows = rows.concat(initiativeRows(ctx));
  if (wants('flag:')) rows = rows.concat(flagRows(ctx));
  if (wants('secret:')) rows = rows.concat(secretRows(ctx));
  if (deep) rows = rows.concat(wiringLib.wiringRows({ root: repoRoot(), probedAt }).map(mkRow));
  rows = foldDoctorRows(rows, probedAt);
  const literals = redactLib.envValues(readDotEnv(), probesLib.parseDotEnv, process.env);
  const shown = (id) => redactLib.redactDeep({ id }, { literals }).id;
  if (itemIds) {
    const wanted = itemIds.map(shown);
    rows = rows.filter((r) => wanted.includes(shown(r.id)) || r.id === 'doctor:run' || r.id === 'plugin:run'
      || (r.id.startsWith('probe-disagree:') && wanted.includes(shown(`doctor:${r.id.slice('probe-disagree:'.length)}`))));
  }

  const table = bundlesLib.loadBundles();
  const bundleIds = rows.map((r) => bundlesLib.bundleOf(r.id, table));
  const bundles = table.map((b) => ({ id: b.id, title: b.title }));
  if (bundleIds.includes(bundlesLib.UNSORTED)) bundles.push({ id: bundlesLib.UNSORTED, title: 'Unsorted' });

  const summary = { total: rows.length, ok: 0, warn: 0, fail: 0, off: 0, info: 0 };
  for (const r of rows) summary[r.health] = (summary[r.health] || 0) + 1;

  const feed = {
    schema: SCHEMA,
    generatedAt: probedAt,
    target: { scope, path: targetPath },
    base: repoRoot(),
    himmel: himmelIdentity(served),
    profileCache: Boolean(answers),
    redaction: { env: envStatus },
    rows,
    summary,
  };
  const out = redactLib.redactDeep(feed, { literals });
  out.rows.forEach((r, i) => { r.bundle = bundleIds[i]; });
  out.bundles = bundles;
  return out;
}

module.exports = { buildFeed, classifyRow, SCHEMA, REPROBE_BUDGET_MS, CADENCES, INITIATIVE_WORKERS, DOCTOR_OWNER, PRESENCE_SOURCES, envFileHasKey, remedyFromDetail };
