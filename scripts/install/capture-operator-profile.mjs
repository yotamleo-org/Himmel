#!/usr/bin/env node
// scripts/install/capture-operator-profile.mjs
//
// Captures THIS machine's live state into the v2 install-profile shape
// (schemaVersion 2 — see docs/setup/profiles/README.md) plus a "delta"
// object naming everything the wizard cannot yet ask about. Read-only:
// no arm/disarm, no writes to ~/.claude, no scheduled-task mutation.
//
// SECRETS: captures key NAMES and boolean presence only, never values. A
// scrub pass replaces the real home directory / username with placeholder
// tokens before any emission, then a self-test asserts none of that leaked
// through (fails loudly if it did — gitleaks discipline).
//
// Determinism: two consecutive runs on an unchanged machine emit
// byte-identical profile + delta — every object's keys are sorted, every
// array of ids is sorted, and nothing carries a timestamp.
//
// Modes:
//   --json                    print {profile, delta} JSON to stdout
//   --profile-out <path>      write ONLY the scrubbed v2 profile object
//                             (pretty JSON + trailing newline)
//   --delta-out <path>        write ONLY the delta object (same format)
//   --check <profile-path>    fresh capture vs. a committed profile file;
//                             prints a field-level diff on drift
//   (no args)                 human-readable summary
//
// Exit codes:
//   0 — success (every mode), or --check found no drift
//   1 — --check found drift (diff printed to stdout)
//   2 — usage/runtime error
//
// Test overrides (see test-capture-operator-profile.sh):
//   HOME / USERPROFILE, CLAUDE_CONFIG_DIR, HIMMEL_OBSERVABILITY_CONFIG,
//   LANES_REGISTRY, PATH (stub crontab), WHISPER_DIR / WHISPER_MODEL.

import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { homedir, userInfo } from 'node:os';
import { basename, dirname, isAbsolute, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { isMain } from '../lib/is-main.mjs';
import { createRequire } from 'node:module';

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = process.env.HIMMEL_CAPTURE_REPO_ROOT ? resolve(process.env.HIMMEL_CAPTURE_REPO_ROOT) : resolve(SCRIPT_DIR, '..', '..');
const require = createRequire(import.meta.url);

function readJsonSafe(path) {
  try { return JSON.parse(readFileSync(path, 'utf8')); } catch { return null; }
}
function sortKeysDeep(v) {
  if (Array.isArray(v)) return v.map(sortKeysDeep);
  if (v && typeof v === 'object') {
    const out = {};
    for (const k of Object.keys(v).sort()) out[k] = sortKeysDeep(v[k]);
    return out;
  }
  return v;
}

function escapeRe(s) { return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'); }
function resolveUser() {
  try { return userInfo().username || ''; } catch { return process.env.USERNAME || process.env.USER || ''; }
}
function buildScrubRegexes(home, user) {
  const variants = new Set();
  if (home) {
    variants.add(home);
    variants.add(home.replace(/\\/g, '/'));
    variants.add(home.replace(/\//g, '\\'));
    for (const v of [...variants]) if (v.includes('\\')) variants.add(v.replace(/\\/g, '\\\\'));
  }
  const regexes = [...variants].filter(Boolean).map((v) => ({ re: new RegExp(escapeRe(v), 'gi'), label: 'home-directory path' }));
  if (user && user.length >= 3) regexes.push({ re: new RegExp(`\\b${escapeRe(user)}\\b`, 'gi'), label: 'username' });
  return regexes;
}
function scrubDeep(v, regexes) {
  if (Array.isArray(v)) return v.map((x) => scrubDeep(x, regexes));
  if (v && typeof v === 'object') {
    const out = {};
    for (const [k, val] of Object.entries(v)) out[k] = scrubDeep(val, regexes);
    return out;
  }
  if (typeof v === 'string') {
    let s = v;
    for (const { re } of regexes) s = s.replace(re, '<HOME>');
    return s;
  }
  return v;
}
function scrubText(s) {
  if (typeof s !== 'string') return s;
  return scrubDeep(s, buildScrubRegexes(homedir(), resolveUser()));
}

function findLeaks(v, regexes, path, out) {
  if (Array.isArray(v)) {
    v.forEach((x, i) => findLeaks(x, regexes, path ? `${path}[${i}]` : `[${i}]`, out));
    return;
  }
  if (v && typeof v === 'object') {
    for (const [k, val] of Object.entries(v)) {
      const safeKey = scrubDeep(k, regexes);
      for (const { re, label } of regexes) {
        re.lastIndex = 0;
        if (re.test(k)) out.push(`${label} in a key at ${path ? `${path}.${safeKey}` : safeKey}`);
      }
      findLeaks(val, regexes, path ? `${path}.${safeKey}` : safeKey, out);
    }
    return;
  }
  if (typeof v === 'string') {
    for (const { re, label } of regexes) {
      re.lastIndex = 0;
      if (re.test(v)) out.push(`${label} at ${path || '(root)'}`);
    }
  }
}
function assertScrubbed(obj, regexes) {
  const s = JSON.stringify(obj);
  const leaked = regexes.filter(({ re }) => { re.lastIndex = 0; return re.test(s); });
  if (leaked.length === 0) return;
  const locations = [];
  findLeaks(obj, leaked, '', locations);
  const detail = locations.length > 0 ? [...new Set(locations)].join('; ') : leaked.map((l) => l.label).join(', ');
  throw new Error(`capture-operator-profile: SCRUB FAILED — unscrubbed ${detail} — refusing to emit (this is a bug, not a warning)`);
}

function normalizeDotenvValue(raw) {
  const s = String(raw ?? '').trim();
  const quote = s[0];
  if (quote === '"' || quote === "'") {
    const closeIdx = s.indexOf(quote, 1);
    if (closeIdx !== -1) return s.slice(1, closeIdx).trim();
  }
  if (s.startsWith('#')) return '';
  const commentIdx = s.search(/\s#/);
  const stripped = commentIdx === -1 ? s : s.slice(0, commentIdx);
  return stripped.trim();
}
function primaryCheckoutRoot(repoRoot) {
  try {
    const out = execFileSync('git', ['-C', repoRoot, 'rev-parse', '--path-format=absolute', '--git-common-dir'],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
    return out ? dirname(out) : repoRoot;
  } catch { return repoRoot; }
}
function parseDotenv(file) {
  const map = {};
  if (!existsSync(file)) return map;
  for (const line of readFileSync(file, 'utf8').split(/\r?\n/)) {
    const m = line.match(/^([A-Za-z_][A-Za-z0-9_]*)=(.*)$/);
    if (m) map[m[1]] = normalizeDotenvValue(m[2]);
  }
  return map;
}

function capturePlugins(configDir, repoRoot) {
  const base = readJsonSafe(join(configDir, 'settings.json'))?.enabledPlugins;
  const local = readJsonSafe(join(configDir, 'settings.local.json'))?.enabledPlugins;
  const effective = {
    ...(base && typeof base === 'object' && !Array.isArray(base) ? base : {}),
    ...(local && typeof local === 'object' && !Array.isArray(local) ? local : {}),
  };
  const templateJson = readJsonSafe(join(repoRoot, 'docs', 'setup', 'settings-template.json'));
  const templateReadFailed = templateJson === null;
  const template = (templateJson && typeof templateJson.enabledPlugins === 'object' && templateJson.enabledPlugins !== null && !Array.isArray(templateJson.enabledPlugins))
    ? templateJson.enabledPlugins : {};
  const onDemand = (templateJson && typeof templateJson.onDemandPlugins === 'object' && templateJson.onDemandPlugins !== null && !Array.isArray(templateJson.onDemandPlugins))
    ? templateJson.onDemandPlugins : {};
  const onDemandKeys = new Set(Object.keys(onDemand));
  const enabledBeyondTemplate = templateReadFailed ? null : Object.keys(effective).filter((k) => effective[k] === true && template[k] !== true && !onDemandKeys.has(k)).sort();
  const templateTrueButDisabled = templateReadFailed ? null : Object.keys(template).filter((k) => template[k] === true && effective[k] !== true).sort();
  const onDemandEnabled = templateReadFailed ? null : Object.keys(onDemand).filter((k) => effective[k] === true).sort();
  return { delta: { enabledBeyondTemplate, templateTrueButDisabled, onDemandEnabled, templateReadFailed } };
}

const CADENCE_TASK_GROUPS = {
  pipeline: ['HIMMEL-Pipeline-FetchHealth', 'HIMMEL-Pipeline-Harvest', 'HIMMEL-Pipeline-Synthesize', 'HIMMEL-Pipeline-Health'],
  graphmap: { prefix: 'HIMMEL-GraphMap-' },
  qmd: { prefix: 'HIMMEL-Qmd-' },
  'drift-fix': ['HIMMEL-DriftFix'],
  ggs: ['HIMMEL-Graphify-GgsUpdate'],
};
const EXTRA_KNOWN_TASKS = ['HIMMEL-ForkResync'];

function readCadenceRegistryIds(repoRoot) {
  const registry = readJsonSafe(join(repoRoot, 'scripts', 'himmelctl', 'lib', 'cadence-registry.json'));
  if (!registry || !Array.isArray(registry.cadences)) return null;
  return new Set(registry.cadences.map((c) => c?.id).filter((id) => typeof id === 'string'));
}

function splitCadencesByRegistry(cadences, registryIds) {
  if (!registryIds) return { registryCadences: null, nonRegistryCadences: null };
  const registryCadences = {};
  const nonRegistryCadences = {};
  for (const [id, state] of Object.entries(cadences)) {
    if (registryIds.has(id)) registryCadences[id] = state;
    else nonRegistryCadences[id] = state;
  }
  return { registryCadences, nonRegistryCadences };
}

function classifyCrontabError(e) {
  const stderr = e && e.stderr ? String(e.stderr).trim() : '';
  if (e && e.status === 1 && (!stderr || /no crontab/i.test(stderr))) return { ok: true, text: '' };
  const reason = e && e.code === 'ENOENT' ? 'crontab binary not found' : `crontab -l failed (rc=${e?.status ?? 'spawn error'})`;
  return { ok: false, reason };
}
function crontabResult() {
  try {
    const text = execFileSync('crontab', ['-l'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
    return { ok: true, text };
  } catch (e) {
    return classifyCrontabError(e);
  }
}

function computeCadences() {
  const crontab = crontabResult();
  if (!crontab.ok) return { cadences: null, taskDetail: {}, extraArmedTasks: [], queryFailed: crontab.reason, statusUnrecognized: [] };
  const { cadences, taskDetail } = matchCadenceGroups(crontab.text);
  const activeLines = filterCommentedLines(crontab.text);
  const extraArmedTasks = EXTRA_KNOWN_TASKS.filter((n) => activeLines.some((line) => line.includes(n))).sort();
  return { cadences, taskDetail, extraArmedTasks, queryFailed: null, statusUnrecognized: [] };
}

function filterCommentedLines(text) {
  return text.split(/\r?\n/).filter((line) => !/^\s*#/.test(line));
}

function matchCadenceGroups(text) {
  const activeLines = filterCommentedLines(text);
  const activeText = activeLines.join('\n');
  const cadences = {};
  const taskDetail = {};
  for (const [id, spec] of Object.entries(CADENCE_TASK_GROUPS)) {
    let found;
    if (Array.isArray(spec)) {
      found = spec.filter((n) => activeLines.some((line) => line.includes(n))).sort();
    } else {
      const re = new RegExp(`${escapeRe(spec.prefix)}\\S*`, 'g');
      found = [...new Set([...activeText.matchAll(re)].map((m) => m[0]))].sort();
    }
    cadences[id] = found.length > 0 ? 'armed' : 'off';
    taskDetail[id] = found;
  }
  return { cadences, taskDetail };
}

function detectDevOverlay(repoRoot) {
  try {
    execFileSync('/bin/bash', ['-c', '. "$HIMMEL_PROBE_RESOLVER" || exit 3; is_himmel_dev_repo'], {
      cwd: repoRoot,
      env: { ...process.env, HIMMEL_PROBE_RESOLVER: resolve(repoRoot, 'scripts', 'guardrails', 'lib.sh') },
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    return true;
  } catch (e) {
    if (e && e.status === 1) return false;
    return null;
  }
}

function captureLanes(repoRoot) {
  let liveIds = null;
  try {
    const out = execFileSync(process.execPath, [join(repoRoot, 'scripts', 'lanes', 'resolve.mjs'), '--json'], {
      encoding: 'utf8', cwd: repoRoot, stdio: ['ignore', 'pipe', 'pipe'],
    });
    liveIds = JSON.parse(out).map((l) => l?.id).filter((id) => typeof id === 'string').sort();
  } catch { liveIds = null; }

  let askableIds = [];
  let registryToShort = new Map();
  let askableReadFailed = false;
  try {
    const adopterProfile = require(join(repoRoot, 'scripts', 'himmelctl', 'lib', 'adopter-profile.js'));
    askableIds = [...new Set(adopterProfile.V1_LANES.map((l) => l.registryId))].sort();
    registryToShort = new Map(adopterProfile.V1_LANES.map((l) => [l.registryId, l.id]));
  } catch { askableIds = []; askableReadFailed = true; }

  const registryPath = process.env.LANES_REGISTRY || join(repoRoot, 'scripts', 'lanes', 'lanes.json');
  const registry = readJsonSafe(registryPath);
  const registryReadFailed = registry === null;
  const registryLanes = Array.isArray(registry?.lanes) ? registry.lanes : [];
  const dormantLanes = registryReadFailed ? null : registryLanes.filter((l) => l && l.dormant)
    .map((l) => ({ id: l.id, optInEnv: l.dormant.optInEnv || null }))
    .sort((a, b) => a.id.localeCompare(b.id));
  const readinessGates = registryReadFailed ? null : registryLanes.filter((l) => l && l.readiness)
    .map((l) => ({ id: l.id, passesRequired: l.readiness.passesRequired ?? null }))
    .sort((a, b) => a.id.localeCompare(b.id));

  const unmappedLiveLanes = liveIds ? liveIds.filter((id) => !registryToShort.has(id)).sort() : [];
  const profileLanes = liveIds
    ? [...new Set(liveIds.filter((id) => registryToShort.has(id)).map((id) => registryToShort.get(id)))].sort()
    : [];
  return {
    profileLanes,
    meaningful: liveIds !== null,
    askableReadFailed,
    delta: {
      liveLaneIds: liveIds || [],
      wizardAskableIds: askableIds,
      unmappedLiveLanes,
      dormantLanes,
      readinessGates,
      probeFailed: liveIds === null,
      registryReadFailed,
      askableReadFailed,
    },
  };
}

function captureHandover(primaryEnv, configDir) {
  const dirVal = (process.env.HANDOVER_DIR && process.env.HANDOVER_DIR.trim())
    || (primaryEnv.HANDOVER_DIR && primaryEnv.HANDOVER_DIR.trim()) || '';
  const mode = dirVal ? 'external' : 'inline';
  const registryPath = join(configDir, 'handover', 'registry.json');
  const registry = readJsonSafe(registryPath);
  const registryReadFailed = registry === null;
  const repoNames = registryReadFailed ? null : (registry.repos && typeof registry.repos === 'object' && !Array.isArray(registry.repos)
    ? Object.keys(registry.repos).sort() : []);
  return {
    profile: mode === 'external' ? { mode, path: '<HANDOVER_DIR>' } : { mode: 'inline' },
    delta: {
      registryPresent: existsSync(registryPath),
      registryEntryNames: repoNames,
      registryEntryCount: registryReadFailed ? null : repoNames.length,
      registryReadFailed,
    },
  };
}

function captureVault(primaryEnv) {
  const val = (process.env.LUNA_VAULT_PATH && process.env.LUNA_VAULT_PATH.trim())
    || (primaryEnv.LUNA_VAULT_PATH && primaryEnv.LUNA_VAULT_PATH.trim()) || '';
  return val ? { mode: 'existing', path: '<LUNA_VAULT_PATH>' } : { mode: 'none' };
}

function sliceBetween(text, startMarker, endMarker) {
  const s = text.indexOf(startMarker);
  if (s === -1) return '';
  const e = text.indexOf(endMarker, s);
  return e === -1 ? text.slice(s) : text.slice(s, e);
}
function extractManifestNames(section) {
  const names = new Set();
  for (const m of section.matchAll(/^# ([A-Z][A-Z0-9_]*) \((?:required|optional)\)/gm)) names.add(m[1]);
  return names;
}
function extractSessionOnlyNames(section) {
  const names = new Set();
  for (const m of section.matchAll(/^#\s{2,}([A-Z][A-Z0-9_]{2,})(?:=\S*)?\s{2,}\S/gm)) names.add(m[1]);
  return names;
}
function captureEnvKeys(repoRoot, primaryEnvKeys) {
  const exampleText = readFileSync(join(repoRoot, '.env.example'), 'utf8');
  const generatedSection = sliceBetween(exampleText, '=== GENERATED: secrets manifest', '=== GENERATED: secrets manifest -- END ===');
  const sessionSection = sliceBetween(exampleText, '=== SECTION: SESSION-ONLY ===', '=== SECTION: EXTERNAL-TOOLS ===');
  const generatedNames = extractManifestNames(generatedSection);
  const sessionOnlyNames = extractSessionOnlyNames(sessionSection);
  const known = new Set([...generatedNames, ...sessionOnlyNames]);
  const keysBeyondGeneratedBlock = [...primaryEnvKeys].filter((k) => !known.has(k)).sort();
  const guardrailEnvPosture = {};
  for (const name of [...sessionOnlyNames].sort()) {
    guardrailEnvPosture[name] = Boolean(process.env[name] && process.env[name].trim() !== '');
  }
  return { delta: { keysBeyondGeneratedBlock, guardrailEnvPosture } };
}

function captureHud(configDir) {
  const hudPath = join(configDir, 'claude-hud.json');
  const present = existsSync(hudPath);
  const cfg = present ? readJsonSafe(hudPath) : null;
  const hudReadFailed = present && cfg === null;
  const settings = readJsonSafe(join(configDir, 'settings.json'));
  const statusLineReferencesHud = typeof settings?.statusLine?.command === 'string'
    && settings.statusLine.command.includes('claude-hud');
  return {
    delta: {
      hudConfigPresent: present,
      hudReadFailed,
      hudConfigTopLevelKeys: hudReadFailed ? null : (cfg && typeof cfg === 'object' && !Array.isArray(cfg) ? Object.keys(cfg).sort() : []),
      statusLineReferencesHud,
    },
  };
}

function captureObservability() {
  const path = process.env.HIMMEL_OBSERVABILITY_CONFIG || join(homedir(), '.himmel', 'observability.json');
  const present = existsSync(path);
  const cfg = present ? readJsonSafe(path) : null;
  const observabilityReadFailed = present && cfg === null;
  const flowNames = observabilityReadFailed ? null : (Array.isArray(cfg?.flows)
    ? [...new Set(cfg.flows.map((f) => f?.name).filter((n) => typeof n === 'string'))].sort()
    : []);
  const stringEntries = (arr) => {
    if (!Array.isArray(arr)) return { values: [], dropped: 0 };
    const values = arr.filter((v) => typeof v === 'string').sort();
    return { values, dropped: arr.length - values.length };
  };
  const expectedTasks = observabilityReadFailed ? { values: null, dropped: 0 } : stringEntries(cfg?.expected_tasks);
  const expectedDisabledTasks = observabilityReadFailed ? { values: null, dropped: 0 } : stringEntries(cfg?.expected_disabled_tasks);
  return {
    delta: {
      configPresent: present,
      observabilityReadFailed,
      flowNames,
      expectedTasks: expectedTasks.values,
      expectedDisabledTasks: expectedDisabledTasks.values,
      nonStringEntriesDropped: observabilityReadFailed ? null : (expectedTasks.dropped + expectedDisabledTasks.dropped),
      processLivenessNote: 'process liveness is OUT of scope for a static capture (unmeasurable without a live probe)',
    },
  };
}

function checkSystemdUnitEnabled() {
  try {
    execFileSync('systemctl', ['--user', 'is-enabled', 'telegram-bridge.service'], {
      encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'],
    });
    return 'enabled';
  } catch (e) {
    if (e && e.status === 1) return 'disabled';
    return 'unknown';
  }
}

function decideBridgePersistence(fileExists, unitState) {
  if (unitState === 'unknown') {
    return { installPersistence: fileExists, bridgeUnitDisabled: false, bridgeUnitStateUnknown: true };
  }
  const enabled = unitState === 'enabled';
  return { installPersistence: fileExists && enabled, bridgeUnitDisabled: fileExists && !enabled, bridgeUnitStateUnknown: false };
}

function captureBridge(configDir, usesCustomConfigDir) {
  const envFile = join(configDir, 'channels', 'telegram', '.env');
  let enabled = false;
  if (existsSync(envFile)) {
    const content = readFileSync(envFile, 'utf8');
    const m = content.match(/^TELEGRAM_BOT_TOKEN\s*=(.*)$/m);
    enabled = m ? normalizeDotenvValue(m[1]).length > 0 : false;
  }
  const whisperDir = process.env.WHISPER_DIR || join(homedir(), '.himmel', 'whisper');
  const modelFile = process.env.WHISPER_MODEL || join(whisperDir, 'ggml-small.bin');
  const modelPresent = existsSync(modelFile);
  const cliFile = join(whisperDir, 'whisper-cli');
  const cliPresent = existsSync(cliFile);
  const unitFileExists = existsSync(join(homedir(), '.config', 'systemd', 'user', 'telegram-bridge.service'));
  const { installPersistence, bridgeUnitDisabled, bridgeUnitStateUnknown } = decideBridgePersistence(unitFileExists, checkSystemdUnitEnabled());
  const envPath = usesCustomConfigDir ? '<CLAUDE_CONFIG_DIR>/channels/telegram/.env' : '~/.claude/channels/telegram/.env';
  return {
    profile: {
      enabled,
      envPath,
      whisperCli: cliPresent ? '<WHISPER_CLI>' : '',
      whisperModel: modelPresent ? basename(modelFile) : '',
      installPersistence,
    },
    delta: { whisperModelFound: modelPresent, whisperCliFound: cliPresent, bridgeUnitDisabled, bridgeUnitStateUnknown },
  };
}

function capture(strict = true) {
  const home = homedir();
  const user = resolveUser();
  const configDir = process.env.CLAUDE_CONFIG_DIR || join(home, '.claude');
  const usesCustomConfigDir = Boolean(process.env.CLAUDE_CONFIG_DIR) && resolve(process.env.CLAUDE_CONFIG_DIR) !== resolve(join(home, '.claude'));

  const cadenceInfo = computeCadences();
  const cadenceRegistryIds = readCadenceRegistryIds(REPO_ROOT);
  const { registryCadences, nonRegistryCadences } = cadenceInfo.cadences
    ? splitCadencesByRegistry(cadenceInfo.cadences, cadenceRegistryIds)
    : { registryCadences: null, nonRegistryCadences: null };
  const devOverlay = detectDevOverlay(REPO_ROOT);
  if (strict && devOverlay === null) {
    throw new Error('capture-operator-profile: cannot capture devOverlay: probe degraded (is_himmel_dev_repo wiring failed) — refusing to fabricate a boolean');
  }

  const primaryRoot = primaryCheckoutRoot(REPO_ROOT);
  const primaryEnv = parseDotenv(join(primaryRoot, '.env'));
  const primaryEnvKeys = new Set(Object.keys(primaryEnv));

  const plugins = capturePlugins(configDir, REPO_ROOT);
  const lanes = captureLanes(REPO_ROOT);
  if (strict && lanes.askableReadFailed) {
    throw new Error('capture-operator-profile: cannot capture lanes: askableIds read failed (scripts/himmelctl/lib/adopter-profile.js) — refusing to fabricate an empty lanes list');
  }
  if (strict && cadenceRegistryIds === null) {
    throw new Error('capture-operator-profile: cannot capture cadences: cadence-registry.json read failed (scripts/himmelctl/lib/cadence-registry.json) — refusing to fabricate the registry-scoped profile.cadences filter');
  }
  const behaviourEnv = { ...primaryEnv };
  for (const file of ['himmel.conf', 'himmel.conf.local']) {
    for (const [k, v] of Object.entries(parseDotenv(join(home, '.himmel', file)))) if (v) behaviourEnv[k] = v;
  }
  const handover = captureHandover(behaviourEnv, configDir);
  const vault = captureVault(behaviourEnv);
  const envKeys = captureEnvKeys(REPO_ROOT, primaryEnvKeys);
  const hud = captureHud(configDir);
  const observability = captureObservability();
  const bridge = captureBridge(configDir, usesCustomConfigDir);

  const alwaysOnUnknown = Boolean(cadenceInfo.queryFailed) && !bridge.profile.installPersistence;
  if (strict && alwaysOnUnknown) {
    throw new Error(`capture-operator-profile: cannot capture alwaysOn: scheduler query failed (${cadenceInfo.queryFailed}) and bridge persistence not detected — refusing to fabricate a boolean`);
  }
  const alwaysOn = alwaysOnUnknown ? false : Boolean(
    (cadenceInfo.cadences && Object.values(cadenceInfo.cadences).some((v) => v === 'armed'))
    || cadenceInfo.extraArmedTasks.length > 0
    || bridge.profile.installPersistence,
  );

  const profile = {
    schemaVersion: 2,
    profile: 'operator',
    devOverlay: devOverlay === true,
    scope: 'user',
    vault,
    handover: handover.profile,
    pluginSet: 'lean',
    lanes: lanes.profileLanes,
    lanesMeaningful: lanes.meaningful,
    alwaysOn,
    bridge: bridge.profile,
    ...(registryCadences ? { cadences: registryCadences } : {}),
  };

  const delta = {
    plugins: plugins.delta,
    cadences: {
      taskDetail: cadenceInfo.taskDetail,
      extraArmedTasks: cadenceInfo.extraArmedTasks,
      queryFailed: cadenceInfo.queryFailed,
      statusUnrecognized: cadenceInfo.statusUnrecognized,
      nonRegistryCadences,
      registryReadFailed: cadenceRegistryIds === null,
    },
    lanes: lanes.delta,
    handover: handover.delta,
    envKeys: envKeys.delta,
    hud: hud.delta,
    observability: observability.delta,
    bridge: bridge.delta,
    devOverlayDetection: devOverlay === null ? 'degraded — could not determine via is_himmel_dev_repo probe wiring' : 'ok',
    alwaysOnInferred: true,
  };

  const regexes = buildScrubRegexes(home, user);
  const scrubbedProfile = sortKeysDeep(scrubDeep(profile, regexes));
  const scrubbedDelta = sortKeysDeep(scrubDeep(delta, regexes));
  assertScrubbed(scrubbedProfile, regexes);
  assertScrubbed(scrubbedDelta, regexes);
  return { profile: scrubbedProfile, delta: scrubbedDelta };
}

function diffPaths(a, b, path, out) {
  const p = path || '(root)';
  const aIsObj = a !== null && typeof a === 'object';
  const bIsObj = b !== null && typeof b === 'object';
  if (aIsObj && bIsObj) {
    const keys = new Set([...Object.keys(a), ...Object.keys(b)]);
    for (const k of [...keys].sort()) diffPaths(a[k], b[k], path ? `${path}.${k}` : k, out);
    return;
  }
  if (JSON.stringify(a) !== JSON.stringify(b)) out.push(`${p}: ${JSON.stringify(a)} -> ${JSON.stringify(b)}`);
}

function displayPath(p) {
  const abs = resolve(p);
  const rel = relative(REPO_ROOT, abs);
  if (rel && !rel.startsWith('..') && !isAbsolute(rel)) return rel.replaceAll('\\', '/');
  return scrubText(abs);
}

function usage() {
  return [
    'usage: capture-operator-profile.mjs [--json | --profile-out <path> | --delta-out <path> | --check <committed-profile-path>]',
    '  (no args)              human-readable summary',
    '  --json                 print {profile, delta} to stdout',
    '  --profile-out <path>   write ONLY the scrubbed v2 profile object',
    '  --delta-out <path>     write ONLY the delta object',
    '  --check <path>         fresh capture vs. a committed profile; diff on drift',
    '',
    'exit codes: 0 ok / no drift, 1 --check found drift, 2 usage/runtime error',
  ].join('\n');
}

function renderSummary(profile, delta) {
  const lines = [];
  const devOverlayUnknown = delta.devOverlayDetection !== 'ok';
  const alwaysOnUnknown = Boolean(delta.cadences.queryFailed) && !profile.bridge.installPersistence;
  const devOverlayDisplay = devOverlayUnknown ? 'unknown (probe degraded)' : profile.devOverlay;
  const alwaysOnDisplay = alwaysOnUnknown ? 'unknown (probe degraded)' : profile.alwaysOn;
  lines.push(`operator profile capture (schemaVersion ${profile.schemaVersion})`);
  lines.push(`  profile=${profile.profile} devOverlay=${devOverlayDisplay} scope=${profile.scope} alwaysOn=${alwaysOnDisplay}`);
  lines.push(`  vault=${profile.vault.mode} handover=${profile.handover.mode} pluginSet=${profile.pluginSet}`);
  lines.push(`  lanes (${profile.lanes.length}): ${profile.lanes.join(', ') || '(none)'}`);
  if (profile.cadences) {
    const armed = Object.entries(profile.cadences).filter(([, v]) => v === 'armed').map(([k]) => k);
    lines.push(`  cadences armed (${armed.length}/${Object.keys(profile.cadences).length}): ${armed.join(', ') || '(none)'}`);
  } else {
    lines.push(`  cadences: could not query (${delta.cadences.queryFailed})`);
  }
  lines.push(`  bridge enabled=${profile.bridge.enabled} installPersistence=${profile.bridge.installPersistence}`);
  lines.push('');
  lines.push('delta highlights (wizard cannot ask these yet):');
  lines.push(`  plugins enabled-beyond-template: ${delta.plugins.templateReadFailed ? 'unknown (template read failed)' : delta.plugins.enabledBeyondTemplate.length}`);
  lines.push(`  on-demand plugins enabled (informational, not drift): ${delta.plugins.templateReadFailed ? 'unknown (template read failed)' : delta.plugins.onDemandEnabled.length}`);
  lines.push(`  env keys beyond generated block: ${delta.envKeys.keysBeyondGeneratedBlock.length}`);
  lines.push(`  dormant lanes: ${delta.lanes.registryReadFailed ? 'unknown (registry read failed)' : delta.lanes.dormantLanes.length}`);
  lines.push(`  handover registry entries: ${delta.handover.registryEntryCount}`);
  lines.push(`  extra armed scheduled tasks (outside the cadence ids): ${delta.cadences.extraArmedTasks.join(', ') || '(none)'}`);
  return lines.join('\n');
}

function main(argv) {
  const mode = argv[0];
  if (mode === undefined) {
    const { profile, delta } = capture(false);
    process.stdout.write(renderSummary(profile, delta) + '\n');
    return 0;
  }
  if (mode === '--json') {
    if (argv.length !== 1) { process.stderr.write(usage() + '\n'); return 2; }
    const { profile, delta } = capture();
    process.stdout.write(JSON.stringify({ profile, delta }, null, 2) + '\n');
    return 0;
  }
  if (mode === '--profile-out') {
    const out = argv[1];
    if (!out || argv.length !== 2) { process.stderr.write(usage() + '\n'); return 2; }
    const { profile } = capture();
    writeFileSync(out, JSON.stringify(profile, null, 2) + '\n');
    return 0;
  }
  if (mode === '--delta-out') {
    const out = argv[1];
    if (!out || argv.length !== 2) { process.stderr.write(usage() + '\n'); return 2; }
    const { delta } = capture(false);
    writeFileSync(out, JSON.stringify(delta, null, 2) + '\n');
    return 0;
  }
  if (mode === '--check') {
    const committedPath = argv[1];
    if (!committedPath || argv.length !== 2) { process.stderr.write(usage() + '\n'); return 2; }
    let committed;
    try { committed = JSON.parse(readFileSync(committedPath, 'utf8')); }
    catch (e) { process.stderr.write(`capture-operator-profile: cannot read/parse ${displayPath(committedPath)}: ${scrubText(e.message)}\n`); return 2; }
    const { profile } = capture();
    const diffs = [];
    diffPaths(sortKeysDeep(committed), profile, '', diffs);
    if (diffs.length === 0) return 0;
    process.stdout.write(`capture-operator-profile: DRIFT — ${displayPath(committedPath)} is stale (${diffs.length} field(s) changed):\n`);
    for (const line of diffs) process.stdout.write(`  ${scrubText(line)}\n`);
    process.stdout.write(`fix: node ${fileURLToPath(import.meta.url)} --profile-out ${displayPath(committedPath)}, then commit\n`);
    return 1;
  }
  process.stderr.write(usage() + '\n');
  return 2;
}

if (isMain(import.meta.url)) {
  try {
    process.exitCode = main(process.argv.slice(2));
  } catch (e) {
    process.stderr.write(`capture-operator-profile: ${scrubText(String(e?.message ?? e))}\n`);
    process.exitCode = 2;
  }
}

export { capture, sortKeysDeep, diffPaths, buildScrubRegexes, scrubDeep, scrubText, assertScrubbed, classifyCrontabError, matchCadenceGroups, filterCommentedLines, displayPath, EXTRA_KNOWN_TASKS, decideBridgePersistence, normalizeDotenvValue, splitCadencesByRegistry };
