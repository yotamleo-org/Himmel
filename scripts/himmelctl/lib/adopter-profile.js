'use strict';

const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { pathToFileURL } = require('url');
const { execFileSync } = require('child_process');
const probesLib = require('./probes.js');
const { nodeScriptCmd, cacheDir } = require('./helpers.js');

const HIMMELCTL_BIN = path.join(__dirname, '..', 'bin.js');
function laneConfigSetCmd(registryId, state) {
  return `${nodeScriptCmd(HIMMELCTL_BIN)} config set lanes.${registryId} ${state}`;
}
const SECRETS_MANIFEST = require('./secrets-manifest.json');
const CADENCE_REGISTRY = require('./cadence-registry.json').cadences;

const V1_LANES = [
  {
    id: 'codex',
    registryId: 'codex-exec',
    optIn: true,
    manifestItem: 'codex-cli',
    install: {
      default: 'npm install -g @openai/codex',
    },
    note: {
      default: 'then `bash scripts/codex/install-himmel-codex.sh`; auth lives in ~/.codex/auth.json',
    },
  },
];

const ALL_LANE_IDS = V1_LANES.map((l) => l.id);
const PROFILE_LANE_REGISTRY_IDS = V1_LANES.map((l) => l.registryId);
const DEFAULT_LANE_IDS = V1_LANES.filter((l) => !l.optIn).map((l) => l.id);
const OPT_IN_LANE_IDS = V1_LANES.filter((l) => l.optIn).map((l) => l.id);
const SELECTABLE_LANE_IDS = DEFAULT_LANE_IDS;
const RETIRED_LANE_IDS = ['hermes'];

function laneCrossModelDisclosureLines() {
  return [
    'note: codex adds cross-model review to /pr-check — Claude tiers',
    '  remain the only v1 implementation lanes (select codex below, or use',
    '  --with-codex non-interactively). Without it, the /pr-check',
    '  review panel runs Claude-only, and CR_REQUIRE_CROSS_MODEL cannot be satisfied',
    '  (see docs/configuration.md).',
  ];
}

const LANE_HELP = {
  codex: 'a second-model review on each PR; uses your Codex plan, so run `codex login` first (skip if you don\'t have it)',
};

const DORMANT_LANE_HINTS = {
  ollama: { optInEnv: 'OLLAMA_LOCAL_LANE_OK' },
  copilot: { optInEnv: 'COPILOT_CLI_LANE_OK' },
};

function laneById(id) {
  return V1_LANES.filter((l) => l.id === id)[0] || null;
}

function pickByPlatform(map, platform) {
  if (!map) return '';
  const p = platform || process.platform;
  return map[p] || map.default || '';
}

function installHint(lane, platform) {
  return pickByPlatform(lane.install, platform);
}

function setupNote(lane, platform) {
  return pickByPlatform(lane.note, platform);
}

function parseLaneList(csv, opts) {
  const allowOptIn = Boolean(opts && opts.allowOptIn);
  const known = allowOptIn ? ALL_LANE_IDS : SELECTABLE_LANE_IDS;
  const raw = String(csv == null ? '' : csv).trim();
  if (raw === 'none') return { ok: true, lanes: [] };
  const parts = raw.split(',').map((s) => s.trim()).filter((s) => s !== '');
  if (parts.length === 0) {
    return { ok: false, error: `empty lane list — use 'none' to select no lanes (known: ${known.join(', ')})` };
  }
  const out = [];
  for (const p of parts) {
    if (RETIRED_LANE_IDS.indexOf(p) !== -1) continue;
    if (known.indexOf(p) === -1) {
      const dormant = DORMANT_LANE_HINTS[p];
      if (dormant) {
        return {
          ok: false,
          error: `lane '${p}' is dormant in v1: opt in with ${dormant.optInEnv}=1 (scripts/lanes/lanes.json), not via himmelctl — Claude tiers are the only v1 implementation lanes; codex is the only CR lane`,
        };
      }
      const optIn = !allowOptIn && OPT_IN_LANE_IDS.indexOf(p) !== -1;
      const hint = optIn
        ? `lane '${p}' is opt-in — select it with --with-${p}, not --lanes`
        : `unknown lane '${p}' (known: ${known.join(', ')}, or 'none')`;
      return { ok: false, error: hint };
    }
    if (out.indexOf(p) === -1) out.push(p);
  }
  return { ok: true, lanes: out };
}

function applyOptIns(baseLanes, opts) {
  const out = baseLanes.slice();
  if (opts && opts.withCodex && out.indexOf('codex') === -1) out.push('codex');
  return out;
}

function registryIdsForSelection(selected) {
  const out = [];
  for (const id of selected || []) {
    const lane = laneById(id);
    if (!lane) throw new Error(`unknown adopter lane '${id}'`);
    if (out.indexOf(lane.registryId) === -1) out.push(lane.registryId);
  }
  return out;
}

function primaryCheckoutRoot(root) {
  try {
    const common = execFileSync('git', ['-C', root, 'rev-parse', '--path-format=absolute', '--git-common-dir'],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
    return common && path.basename(common) === '.git' ? path.dirname(common) : root;
  } catch {
    return root;
  }
}

function isWritableDir(dir) {
  try {
    fs.accessSync(dir, fs.constants.W_OK);
    return true;
  } catch {
    return false;
  }
}

function resolveLaneAllowlistFile(repoRoot) {
  const inTree = path.join(primaryCheckoutRoot(repoRoot || process.cwd()), 'scripts', 'lanes', 'lanes.local.json');
  return isWritableDir(path.dirname(inTree))
    ? { file: inTree, scope: 'clone' }
    : { file: path.join(cacheDir(), 'lanes.local.json'), scope: 'user' };
}

async function preflightProfileLaneAllowlist(repoRoot) {
  if (process.env.LANES_REGISTRY) {
    throw new Error('LANES_REGISTRY is set, so the active resolver ignores lanes.local.json; refusing to report the adopter lane profile as persisted');
  }
  const lanesDir = path.resolve(__dirname, '..', '..', 'lanes');
  const writer = await import(pathToFileURL(path.join(lanesDir, 'set-lane-override.mjs')).href);
  const { file, scope } = resolveLaneAllowlistFile(repoRoot);
  writer.validateProfileAllowlistTarget(file);
  return { writer, file, scope };
}

async function persistProfileLaneAllowlist(selected, repoRoot) {
  const { writer, file, scope } = await preflightProfileLaneAllowlist(repoRoot);
  const ids = registryIdsForSelection(selected);
  let prior = null;
  try {
    prior = fs.readFileSync(file);
  } catch (e) {
    if (!e || e.code !== 'ENOENT') throw e;
  }
  const preservedLegacyGlobal = writer.writeProfileAllowlist(file, ids, PROFILE_LANE_REGISTRY_IDS);
  return { ids, preservedLegacyGlobal, file, scope, prior, writer };
}

function restoreProfileLaneAllowlist(file, prior, writer) {
  writer.acquireLock(file);
  try {
    if (prior === null) {
      fs.rmSync(file, { force: true });
      return;
    }
    const tmp = `${file}.restore.${process.pid}.${crypto.randomBytes(6).toString('hex')}`;
    let mode = 0o644;
    try { mode = fs.statSync(file).mode & 0o777; } catch { }
    try {
      fs.writeFileSync(tmp, prior, { flag: 'wx', mode });
      fs.chmodSync(tmp, mode);
      fs.renameSync(tmp, file);
    } catch (e) {
      try { fs.rmSync(tmp, { force: true }); } catch { }
      throw e;
    }
  } finally {
    writer.releaseLock(file);
  }
}

function readRegistryFile(file) {
  let raw;
  try {
    raw = fs.readFileSync(file, 'utf8');
  } catch (e) {
    if (e && e.code === 'ENOENT') return { status: 'absent' };
    return { status: 'invalid', detail: e && e.message ? e.message : 'unreadable' };
  }
  let parsed;
  try {
    parsed = JSON.parse(raw);
  } catch (e) {
    return { status: 'invalid', detail: `not valid JSON (${e && e.message ? e.message : 'parse error'})` };
  }
  if (!parsed || typeof parsed !== 'object' || !Array.isArray(parsed.lanes)) {
    return { status: 'invalid', detail: "must be an object with a 'lanes' array" };
  }
  return { status: 'ok', value: parsed };
}

function readLaneRegistries(repoRoot) {
  const lanesDir = path.join(repoRoot, 'scripts', 'lanes');

  const override = process.env.LANES_REGISTRY;
  if (override) {
    const overridden = readRegistryFile(override);
    if (overridden.status !== 'ok') return null;
    return { base: overridden.value, local: null, localError: null };
  }

  const base = readRegistryFile(path.join(lanesDir, 'lanes.json'));
  if (base.status !== 'ok') return null;
  const cacheFile = path.join(cacheDir(), 'lanes.local.json');
  const sharedFile = path.join(primaryCheckoutRoot(repoRoot), 'scripts', 'lanes', 'lanes.local.json');
  const localFile = [cacheFile, sharedFile].find((f) => fs.existsSync(f)) || path.join(lanesDir, 'lanes.local.json');
  const local = readRegistryFile(localFile);
  if (local.status === 'invalid') {
    return { base: base.value, local: null, localError: { file: localFile, detail: local.detail } };
  }
  return { base: base.value, local: local.status === 'ok' ? local.value : null, localError: null };
}

async function loadLaneProbe(repoRoot, env) {
  try {
    const lanesDir = path.resolve(__dirname, '..', '..', 'lanes');
    const [resolveMod, probeMod] = await Promise.all([
      import(pathToFileURL(path.join(lanesDir, 'resolve.mjs')).href),
      import(pathToFileURL(path.join(lanesDir, 'probe.mjs')).href),
    ]);
    return {
      ctx: resolveMod.buildCtx(repoRoot, env || process.env),
      evalProbe: probeMod.evalProbe,
      mergeLocalOverlay: resolveMod.mergeLocalOverlay,
    };
  } catch (e) {
    console.error(`himmelctl: could not load the lane resolver — lanes will report UNKNOWN: ${e && e.message ? e.message : e}`);
    return null;
  }
}

const EVALUABLE_PROBE_KINDS = ['always', 'never', 'path', 'env', 'installed', 'crprofile'];

function probeDetail(probe, ok, platform) {
  switch (probe.kind) {
    case 'path': return ok ? `${probe.cli} found on PATH` : `${probe.cli} not on PATH`;
    case 'installed': {
      if (ok) return `${probe.tool} installation detected`;
      return `no ${probe.tool} installation found`;
    }
    case 'env': return ok ? `${probe.name} is set` : `${probe.name} is not set`;
    case 'crprofile': return ok ? `CR_PROFILE carries '${probe.token}'` : `CR_PROFILE lacks '${probe.token}'`;
    default: return `registry probe kind=${probe.kind}`;
  }
}

function evalOverlayProbe(mergedProbe, laneProbe) {
  if (!mergedProbe || typeof mergedProbe !== 'object' || !mergedProbe.kind) {
    return { enabled: false, overlayFault: 'its lanes.local.json entry declares no usable probe' };
  }
  if (EVALUABLE_PROBE_KINDS.indexOf(mergedProbe.kind) === -1) {
    return {
      enabled: false,
      overlayFault: `its lanes.local.json entry declares probe kind '${mergedProbe.kind}', which the lane resolver does not evaluate`,
    };
  }
  return { enabled: Boolean(laneProbe.evalProbe(mergedProbe, laneProbe.ctx)), overlayFault: '' };
}

function physicalLaneVerdict(baseProbe, platform, enabled, overlayFault) {
  if (enabled) {
    return { state: 'present', detail: probeDetail(baseProbe, true, platform) };
  }
  return {
    state: 'disabled',
    detail: overlayFault
      ? `installed (${probeDetail(baseProbe, true, platform)}) but NOT usable — ${overlayFault}; /lanes excludes it too`
      : `installed (${probeDetail(baseProbe, true, platform)}) but DISABLED by scripts/lanes/lanes.local.json`,
  };
}

function absentLaneVerdict(registryId, absentDetail, enabled, overridden, overlayFault) {
  if (!enabled && overlayFault) {
    return {
      state: 'absent',
      detail: `${absentDetail}; also ${overlayFault}`,
      overlayFix: `repair or remove that entry in scripts/lanes/lanes.local.json — installing the CLI alone will not make the lane usable`,
    };
  }
  if (!enabled && overridden) {
    return {
      state: 'absent',
      detail: `${absentDetail}; and DISABLED by scripts/lanes/lanes.local.json`,
      overlayFix: `then re-enable it (the local overlay turns it off, so /lanes excludes it even once installed): ${laneConfigSetCmd(registryId, 'on')}`,
    };
  }
  if (enabled && overridden) {
    return {
      state: 'misconfigured',
      detail: `forced ON by scripts/lanes/lanes.local.json, but ${absentDetail}`,
    };
  }
  return { state: 'absent', detail: absentDetail };
}

function probeLane(lane, ctx) {
  const platform = ctx && ctx.platform;
  const regs = readLaneRegistries((ctx && ctx.repoRoot) || process.cwd());
  if (regs === null) {
    return { state: 'unknown', detail: 'lane registry scripts/lanes/lanes.json is missing or unreadable' };
  }
  if (regs.localError) {
    return {
      state: 'unknown',
      detail: `lane overlay ${regs.localError.file} is present but invalid (${regs.localError.detail}) — fix or remove it; the lane resolver cannot run either`,
    };
  }
  const laneProbe = ctx && ctx.laneProbe;
  if (!laneProbe) {
    return { state: 'unknown', detail: 'the canonical lane resolver could not be loaded' };
  }
  const merged = regs.local ? laneProbe.mergeLocalOverlay(regs.base, regs.local) : regs.base;
  const pick = (reg) => reg.lanes.filter((l) => l && l.id === lane.registryId)[0];
  const baseEntry = pick(regs.base);
  const mergedEntry = pick(merged) || baseEntry;

  const baseProbe = baseEntry && baseEntry.probe;
  if (!baseProbe || !baseProbe.kind) {
    return { state: 'unknown', detail: `lane '${lane.registryId}' declares no probe in the registry` };
  }
  if (EVALUABLE_PROBE_KINDS.indexOf(baseProbe.kind) === -1) {
    return { state: 'unknown', detail: `probe kind '${baseProbe.kind}' is not one the lane resolver decides` };
  }
  const physical = Boolean(laneProbe.evalProbe(baseProbe, laneProbe.ctx));

  const overridden = Boolean(regs.local)
    && regs.local.lanes.some((l) => l && l.id === lane.registryId);
  const mergedProbe = mergedEntry ? mergedEntry.probe : baseProbe;
  const { enabled, overlayFault } = evalOverlayProbe(mergedProbe, laneProbe);

  if (physical) {
    return physicalLaneVerdict(baseProbe, platform, enabled, overlayFault);
  }
  return absentLaneVerdict(lane.registryId, probeDetail(baseProbe, false, platform), enabled, overridden, overlayFault);
}

function laneSetupState(lane, ctx) {
  if (!lane.manifestItem) return { state: 'unverified', detail: '' };
  const repoRoot = (ctx && ctx.repoRoot) || process.cwd();
  let item = null;
  try {
    const manifest = JSON.parse(fs.readFileSync(path.join(repoRoot, 'scripts', 'install', 'manifest.json'), 'utf8'));
    item = (manifest.items || []).filter((i) => i && i.id === lane.manifestItem)[0] || null;
  } catch (_e) {
    return { state: 'unverified', detail: '' };
  }
  if (!item) return { state: 'unverified', detail: '' };
  try {
    const r = probesLib.runProbe(item, {
      repoRoot: repoRoot,
      targetPath: repoRoot,
      scope: 'user',
      env: (ctx && ctx.env) || process.env,
    });
    if (r.actual === 'present') return { state: 'ready', detail: r.detail || '' };
    return { state: 'incomplete', detail: r.detail || '' };
  } catch (_e) {
    return { state: 'unverified', detail: '' };
  }
}

function probeSelection(selected, ctx) {
  return V1_LANES.map((lane) => {
    const chosen = selected.indexOf(lane.id) !== -1;
    const probe = chosen ? probeLane(lane, ctx) : { state: 'not-selected', detail: '' };
    const setup = probe.state === 'present'
      ? laneSetupState(lane, ctx)
      : { state: 'unverified', detail: '' };
    return {
      setupState: setup.state,
      setupDetail: setup.detail,
      id: lane.id,
      registryId: lane.registryId,
      selected: chosen,
      optIn: lane.optIn,
      state: probe.state,
      detail: probe.detail,
      overlayFix: probe.overlayFix || '',
      hint: installHint(lane, ctx && ctx.platform),
      note: setupNote(lane, ctx && ctx.platform),
    };
  });
}

const HARDENING_CHECKLIST = [];

function hardeningChecklistLines(platform) {
  const p = platform || process.platform;
  const lines = [];
  lines.push('');
  lines.push('── always-on / unattended runs — himmelctl runs NO OS hardening steps ──');
  lines.push('');
  const applicable = HARDENING_CHECKLIST.filter((s) => s.platform === p);
  if (applicable.length === 0) {
    lines.push(`No OS-level machine-hardening checklist is published for '${p}'.`);
    lines.push('What you can configure for unattended runs today:');
    lines.push('  - scheduler backend (crontab on Linux and macOS): docs/setup/new-machine.md#4c-scheduler-backend');
    lines.push('  - scheduled cadences (pipeline, qmd, …): docs/cadences.md');
    lines.push('  - AFK shifts, handovers, and unattended workflow rules: docs/handover/afk-mode.md');
    lines.push('  - Telegram bridge user-unit persistence (Linux systemd --user + linger): docs/setup/new-machine.md#86-telegram-bridge-onboarding');
    lines.push('');
    return lines;
  }
  for (let i = 0; i < applicable.length; i++) {
    const step = applicable[i];
    lines.push('');
    lines.push(`  [ ] ${i + 1}. ${step.title}`);
    lines.push(`         why: ${step.why}`);
    for (const c of step.commands) lines.push(`         ${c}`);
  }
  lines.push('');
  return lines;
}

function hardeningPointerLines() {
  return [
    '',
    'always-on hardening: skipped (you answered alwaysOn=no).',
    '  himmel publishes no OS hardening checklist. For unattended runs, configure the scheduler backend (docs/setup/new-machine.md#4c-scheduler-backend), cadences (docs/cadences.md), and AFK mode (docs/handover/afk-mode.md).',
    '',
  ];
}

function hardeningNotAskedLines() {
  return [
    '',
    'always-on hardening: not asked (this flow does not ask the always-on question).',
    '  himmel publishes no OS hardening checklist. For unattended runs, see docs/setup/new-machine.md#4c-scheduler-backend, docs/cadences.md, and docs/handover/afk-mode.md.',
    '',
  ];
}

function phiChecklistLines() {
  return [
    '',
    '── PHI checklist — READ ONLY, himmelctl creates none of this ──────────────',
    '',
    'If this vault will hold Protected Health Information, do ALL of this by hand',
    '(himmelctl records only your yes/no answer below, at luna.phi.declared —',
    'it never creates the markers themselves; that stays on you):',
    '',
    '  [ ] 1. drop a `.salus` marker file at the vault root (or an ancestor dir)',
    '  [ ] 2. add the vault\'s absolute path as a line in ~/.config/claude-glm/phi-roots',
    '  [ ] 3. add the relevant path(s)/pattern(s) to ~/.config/claude-glm/egress-denylist',
    '',
    '  Full reference: docs/internals/egress-matrix.md',
    '',
  ];
}

function bridgePersistenceArtifact(platform) {
  const p = platform || process.platform;
  if (p === 'linux') return 'a systemd --user unit (telegram-bridge.service) + linger';
  if (p === 'darwin') return 'a LaunchAgent (com.himmel.telegram-bridge)';
  return null;
}

function resolveCadenceDispositions(answers) {
  if (answers.cadences !== undefined && answers.cadences !== null) return answers.cadences;
  const luna = answers.luna;
  if (luna && typeof luna.cadenceEnabled === 'boolean') {
    return { pipeline: luna.cadenceEnabled ? 'armed' : 'off' };
  }
  return {};
}

const FEATURE_IDS = ['core', 'vault', 'cadence', 'bridge', 'whisper', 'lane:codex'];

function resolveActiveFeatures(answers) {
  if (!answers || typeof answers !== 'object') return null;
  const active = new Set(['core']);
  if (answers.vault && answers.vault.mode && answers.vault.mode !== 'none') active.add('vault');
  const dispositions = resolveCadenceDispositions(answers);
  if (Object.keys(dispositions).some((id) => dispositions[id] === 'armed')) active.add('cadence');
  if (answers.bridge && answers.bridge.enabled) {
    active.add('bridge');
    active.add('whisper');
  }
  const lanes = Array.isArray(answers.lanes) ? answers.lanes : [];
  if (lanes.indexOf('codex') !== -1) active.add('lane:codex');
  return active;
}

const CONFIG_KEYS = require(SECRETS_MANIFEST.configKeys).keys;
const behaviourConfig = require('./behaviour-config.js');
const CONFIG_READER = path.resolve(__dirname, '../../lib/load-dotenv.sh');

function configReader(script, args) {
  try {
    return execFileSync(process.env.HIMMELCTL_BASH || 'bash',
      ['-c', '. "$1"; shift; ' + script, 'wizard-config', CONFIG_READER, ...args],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  } catch {
    throw new Error('could not read config through load-dotenv.sh');
  }
}

function validateBehaviourConfig(values) {
  if (!values || typeof values !== 'object' || Array.isArray(values)) {
    throw new Error('behaviourConfig must be a config key/value object');
  }
  const keys = Object.keys(values);
  if (keys.some(k => !/^[A-Z][A-Z0-9_]*$/.test(k))) throw new Error('invalid config key');
  const classes = configReader('for key do printf "%s\\n" "$(_himmel_key_class "$key")"; done', keys).trim().split('\n');
  for (let i = 0; i < keys.length; i++) {
    const key = keys[i];
    const value = values[key];
    if (classes[i] !== 'config') throw new Error(`${key} is not a behaviour config key`);
    if (CONFIG_KEYS.some(r => r.name === key && r.envOnly)) throw new Error(`${key} is read from .env only; it is not a himmel.conf key`);
    if (typeof value !== 'string' || /[\r\n\0]/.test(value) || value !== value.trim()) {
      throw new Error(`${key} must be a single-line config value`);
    }
    const quote = value[0];
    if ((quote === '"' || quote === "'") && (value.length < 2 || value[value.length - 1] !== quote)) {
      throw new Error(`${key} has an unterminated config quote`);
    }
    if (quote !== '"' && quote !== "'" && /[ \t]#/.test(value)) {
      throw new Error(`${key} contains a config comment; quote the value instead`);
    }
  }
}

function persistedConfig(file, keys) {
  try { fs.statSync(file); } catch (e) { if (e.code === 'ENOENT') return {}; throw e; }
  const raw = configReader('_load_dotenv_extract "$@"', [file, ...keys]);
  const values = {};
  for (const line of raw.split('\n')) {
    const eq = line.indexOf('=');
    if (eq !== -1) values[line.slice(0, eq)] = line.slice(eq + 1).trim();
  }
  return values;
}

async function askBehaviourConfig(ask, opts = {}) {
  const log = opts.log || console.log;
  const values = {};
  log('Behaviour config: Enter keeps the persisted value or the consumer default. Persisted values are not displayed.');
  validateBehaviourConfig(Object.fromEntries(CONFIG_KEYS.filter(r => r.class === 'config' && !r.envOnly).map(r => [r.name, ''])));
  for (const row of CONFIG_KEYS) {
    const help = `${row.name}: ${row.explanation} Effect: ${row.effect}`;
    if (row.class === 'policy' || row.envOnly || (opts.handledKeys || []).includes(row.name)) { log(help); continue; }
    for (;;) {
      const value = (await ask(`? ${help}\n  value (Enter keeps existing/default):\n> `)).trim();
      if (!value) break;
      try { validateBehaviourConfig({ [row.name]: value }); } catch (e) { log(e.message); continue; }
      values[row.name] = value;
      break;
    }
  }
  return values;
}

function readLegacyEnvText(envFile) {
  let original;
  if (envFile) {
    try { original = fs.readFileSync(envFile, 'utf8'); } catch (e) { if (e.code !== 'ENOENT') throw e; }
  }
  let unclosed;
  for (const [i, text] of (original || '').split(/\r?\n|\r|\u2028|\u2029/).entries()) {
    const match = text.match(/^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$/s);
    if (!match) continue;
    const value = match[2];
    if ((value[0] === '"' && !/^"(?:[^"\\]|\\.)*"(?:\s*(?:#.*)?)?$/.test(value))
      || (value[0] === "'" && !/^'[^']*'(?:\s*(?:#.*)?)?$/.test(value))) {
      unclosed = { key: match[1], line: i + 1 };
      break;
    }
  }
  if (unclosed) {
    const { key, line } = unclosed;
    const editor = process.env.EDITOR || 'vi';
    const jump = /(^|\/)(vi|vim|nvim|nano|emacs)(\s|$)/.test(editor) ? `+${line} ` : '';
    const err = new Error(`legacy .env has an unclosed quote at ${key} (line ${line}), or text after its closing quote; nothing migrated, the file is unchanged, and no value was printed or copied to config. `
      + `Next: run \`${editor} ${jump}'${envFile.replace(/'/g, "'\\''")}'\`, fix the quoting at line ${line} or delete the whole assignment with its continuation lines (keep a secret in the keyring or a one-line .env value), then re-run \`himmelctl install\`.`);
    err.recoverable = true;
    throw err;
  }
  return original;
}

function loadLegacyConfig(envFile, keys, log) {
  let legacy = envFile ? persistedConfig(envFile, keys) : {};
  if (Object.keys(legacy).length) {
    const scope = require('../../lib/env-copy-scope.cjs');
    if (scope.leftOut(envFile, path.join(os.homedir(), '.himmel/env-backups'))) {
      log(scope.note(envFile) + '. No old setting was moved out of it.');
      legacy = {};
    }
  }
  validateBehaviourConfig(legacy);
  return legacy;
}

function stripMigratedFromEnv(envFile, original, conf, legacyKeys, log) {
  if (fs.readFileSync(envFile, 'utf8') !== original) throw new Error('legacy .env changed during config migration; .env kept');
  const backupDir = path.join(os.homedir(), '.himmel/env-backups');
  fs.mkdirSync(backupDir, { recursive: true, mode: 0o700 });
  fs.chmodSync(backupDir, 0o700);
  const backup = path.join(backupDir, `env.${Date.now()}.${process.pid}`);
  fs.writeFileSync(backup, original, { flag: 'wx', mode: 0o600 });
  log(`himmelctl: backup ${backup} (mode 600); holds your secrets; remove it once you are happy`);
  const moved = new Set(legacyKeys);
  const remaining = original.split(/(?<=\n)/).filter(line => {
    const eq = line.indexOf('=');
    return eq === -1 || !moved.has(line.slice(0, eq).trim());
  }).join('');
  const target = fs.realpathSync(envFile);
  const tmp = `${target}.${process.pid}.tmp`;
  try {
    fs.writeFileSync(tmp, remaining, { flag: 'wx', mode: fs.statSync(target).mode & 0o777 });
    fs.renameSync(tmp, target);
  } finally {
    if (fs.existsSync(tmp)) fs.unlinkSync(tmp);
  }
  log(`himmelctl: migrated ${[...moved].join(', ')} from .env to ${conf}; original saved in a private backup; policy left untouched`);
}

function applyBehaviourConfig(values, opts = {}) {
  validateBehaviourConfig(values);
  const conf = opts.conf || behaviourConfig.confPath();
  const envFile = opts.envFile;
  const log = opts.log || console.log;
  const keys = CONFIG_KEYS.filter(r => r.class === 'config' && !r.envOnly).map(r => r.name);
  const original = readLegacyEnvText(envFile);
  const legacy = loadLegacyConfig(envFile, keys, log);
  const base = persistedConfig(conf, keys);
  const local = persistedConfig(conf + '.local', keys);
  const entries = new Map([[conf, []]]);
  for (const key of keys) {
    let value;
    if (Object.hasOwn(values, key)) value = values[key];
    else if (!base[key] && !local[key] && Object.hasOwn(legacy, key)) value = legacy[key];
    else continue;
    const file = local[key] ? conf + '.local' : conf;
    entries.set(file, [...(entries.get(file) || []), [key, value]]);
  }
  if (opts.dryRun) {
    log(`DRY: would write behaviour config to ${conf}; migrate ${Object.keys(legacy).join(', ') || 'no legacy config keys'}; policy left untouched`);
    return;
  }
  for (const [file, list] of entries) behaviourConfig.upsertConfEntries(file, list);
  const written = persistedConfig(conf, keys);
  const overrides = persistedConfig(conf + '.local', keys);
  const legacyKeys = Object.keys(legacy);
  for (const key of legacyKeys) {
    const expected = Object.hasOwn(values, key) ? values[key] : local[key] || base[key] || legacy[key];
    const actual = overrides[key] || written[key] || '';
    if (actual !== expected) throw new Error(`${key} config migration verification failed; .env kept`);
  }
  if (legacyKeys.length) {
    stripMigratedFromEnv(envFile, original, conf, legacyKeys, log);
  }
  log(`himmelctl: behaviour config written to ${conf} (key names only; policy left untouched)`);
}

const SESSION_END_HOOK_RUN = /(?:^\s*|[;&|(]\s*|\b(?:then|else|do|exec)\s+)(?:\w+=[^\s;&|]*\s+)*(?:command\s+(?:-p\s+)?)?(?:(?:[\w./-]*\/)?(?:bash|sh|node)\s+(?:(?:"(?:\\.|[^"\\])*"|'[^']*'|[^\s;&|"']+)\s+)*?)?("(?:\\.|[^"\\])*scripts\/hooks\/end-session-wiki\.sh"|'[^']*scripts\/hooks\/end-session-wiki\.sh'|[^\s"';&|]*scripts\/hooks\/end-session-wiki\.sh)(?=$|[\s;&|)])/m;

function isReachableFile(script) {
  try {
    return fs.statSync(script).isFile();
  } catch {
    return false;
  }
}

function sessionEndScriptPath(token, projectDir, env) {
  let known = true;
  const value = (name) => {
    if (name === 'CLAUDE_PROJECT_DIR') {
      if (!projectDir) known = false;
      return projectDir;
    }
    if (Object.prototype.hasOwnProperty.call(env, name)) return String(env[name]);
    return process.env[name] || (name === 'HOME' ? os.homedir() : '');
  };
  const expand = (text) => text.replace(/\\([\\"$`])|\$(?:\{(\w+)\}|(\w+))/g,
    (_all, escaped, braced, plain) => escaped || value(braced || plain));
  let script;
  if (token.startsWith('"')) script = expand(token.slice(1, -1));
  else if (token.startsWith("'")) script = token.slice(1, -1);
  else script = expand(token.replace(/^~(?=\/)/, '$HOME'));
  if (!known || !script) return '';
  if (path.isAbsolute(script)) return script;
  return projectDir ? path.join(projectDir, script) : '';
}

function sessionEndHookState(files, opts) {
  const { inherited = [], projectDir = '' } = opts || {};
  const read = (file) => {
    try {
      return JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, ''));
    } catch {
      return null;
    }
  };
  const own = files.map((file) => ({ file, settings: read(file) }));
  const all = own.concat(inherited.map((file) => ({ file, settings: read(file) })));
  const decides = all.find(({ settings }) => settings && typeof settings.disableAllHooks === 'boolean');
  if (decides && decides.settings.disableAllHooks) {
    return { wired: false, file: decides.file, reason: 'disabled' };
  }
  const env = Object.assign({}, ...all.map(({ settings }) => (settings && settings.env) || {}).reverse());
  let missing = null;
  for (const { file, settings } of own) {
    const groups = settings && settings.hooks && !Array.isArray(settings.hooks) ? settings.hooks.SessionEnd : null;
    if (!Array.isArray(groups)) continue;
    const commands = groups.flatMap((g) => (g && Array.isArray(g.hooks) ? g.hooks : []))
      .map((h) => (h && typeof h.command === 'string' ? SESSION_END_HOOK_RUN.exec(h.command) : null))
      .filter(Boolean);
    for (const match of commands) {
      const script = sessionEndScriptPath(match[1], projectDir, env);
      if (!script || isReachableFile(script)) return { wired: true, file };
      missing = missing || { wired: false, file, reason: 'script-missing', script };
    }
  }
  return missing || { wired: false, file: files[0] || '', reason: 'absent' };
}

function sessionEndManualStep(state, scope) {
  if (state.reason === 'disabled') {
    return {
      what: `session end hook — NOT set up: ${state.file} sets disableAllHooks, so Claude Code runs no hook`,
      how: `remove disableAllHooks from ${state.file}, or set it to false`,
      note: 'derived from the settings files on disk after the install',
    };
  }
  if (state.reason === 'script-missing') {
    return {
      what: `session end hook — NOT set up: ${state.file} names a script that does not exist (${state.script})`,
      how: 're-run `himmelctl install` from the himmel checkout you keep; it points the hook at that checkout',
      note: 'derived from the settings file on disk after the install',
    };
  }
  return {
    what: scope === 'project'
      ? `session end hook — NOT wired: this repo's settings lack it (${state.file})`
      : `session end hook — NOT wired into ${state.file}`,
    how: 'run `bash scripts/lib/wire-pretooluse-hooks.sh --sessionend <that settings file> <your himmel checkout>`, or re-run `himmelctl install`',
    note: 'derived from the settings file on disk after the install, not from adopt.sh\'s own output; a settings file whose hooks key is not an object cannot carry the hook',
  };
}

const RETRY_INSTALL = 'resolve the issue, then run `himmelctl install` again';

function summarizePreflight(answers, o, actions, skipped, manual) {
  const dryRun = Boolean(o.dryRun);
  const overlaySuffix = answers.devOverlay ? '+dev' : '';
  actions.push(dryRun
    ? `himmel (profile=${answers.profile}${overlaySuffix}, scope=${answers.scope}) — would run ${o.derived || 'the derived installer'}`
    : `himmel (profile=${answers.profile}${overlaySuffix}, scope=${answers.scope}) via ${o.derived || 'the derived installer'}`);

  if (o.gitHooks && o.gitHooks.applicable && o.gitHooks.verified === false) {
    manual.push({
      what: `git gate hooks — could NOT be verified (${o.gitHooks.reason}); treat this repo as possibly ungated until you have checked`,
      how: 'run `git rev-parse --git-path hooks` in this repo and confirm pre-commit, commit-msg and pre-push are executable files there',
      note: '',
    });
  } else if (o.gitHooks && o.gitHooks.applicable && o.gitHooks.verified && !o.gitHooks.placed) {
    manual.push({
      what: `git gate hooks — NOT placed (missing: ${o.gitHooks.missing.join(', ')}); commits in this repo are NOT gated`,
      how: 'install uv (see https://astral.sh/uv) or pipx, then re-run `himmelctl install` — adopt.sh installs pre-commit through whichever of the two it finds',
      note: 'derived from the hooks on disk after the install, not from adopt.sh\'s own warning line; a hook that is not an executable regular file counts as missing, because git would not run it either',
    });
  }

  if (o.userSlug && o.userSlug.applicable && o.userSlug.verified === false) {
    manual.push({
      what: `USER_SLUG — could NOT be verified (${o.userSlug.reason}); treat it as unresolved until you have checked`,
      how: 'run `bash scripts/setup/check-user-slug.sh --dotenv-root .` in your himmel checkout — rc=0 prints the slug, rc=3 names the three ways to set one',
      note: '',
    });
  } else if (o.userSlug && o.userSlug.applicable && o.userSlug.verified && !o.userSlug.resolved) {
    manual.push({
      what: 'USER_SLUG — did NOT resolve; handover bucket paths, registry.json and scratch dir names cannot be derived until it does',
      how: 'set ONE of: USER_SLUG in your shell or .env, an authenticated forge CLI (`gh auth login`), or `git config --global user.name`',
      note: 'setup.sh no longer aborts on this — no re-run is needed either, because every consumer resolves the slug at the moment it runs',
    });
  }

  if (o.workspaceTrust) {
    if (o.workspaceTrust.applied) {
      actions.push(`workspace trusted: ${o.workspaceTrust.dir} (hasTrustDialogAccepted written to ~/.claude.json)`);
    } else {
      manual.push({
        what: `workspace trust NOT set for ${o.workspaceTrust.dir} — any permissions.allow / permissions.additionalDirectories entries in its .claude/settings.json are ignored until it is (${o.workspaceTrust.reason})`,
        how: `run \`claude\` interactively once in ${o.workspaceTrust.dir} and accept the trust dialog`,
        note: `or set projects["${o.workspaceTrust.dir}"].hasTrustDialogAccepted: true in ~/.claude.json`,
      });
    }
  } else if (o.workspaceTrust === null) {
    actions.push('workspace trust — would run ensure-workspace-trust.sh for the install target');
  }

  if (answers.profile !== 'luna') {
    skipped.push('permissions.allow — intentionally left empty (the install writes none at either scope; the template\'s permissions.allow and autoMode blocks are reference content you merge by hand into your user-scope settings); Bash pre-approvals come from the auto-approve-safe-bash PreToolUse hook');
  }
}

function summarizeVaultAndChoices(answers, o, actions, skipped, manual) {
  const dryRun = Boolean(o.dryRun);
  const did = (past, future) => (dryRun ? future : past);
  const vaultMode = answers.vault && answers.vault.mode;
  const vaultPath = o.vaultPath || (answers.vault && answers.vault.path);
  const hookUnwired = !dryRun && Boolean(o.sessionEndHook) && o.sessionEndHook.wired === false;
  const hookClause = hookUnwired ? 'session end hook NOT set up (see the manual steps)' : 'session end hook wired';
  if (vaultMode === 'default-template') {
    if (o.vaultScaffolded === false) {
      skipped.push(`luna vault — existing STAMPED vault reused at ${vaultPath}; no scaffolding ran (adopt.sh skips the copy when the destination exists); ${hookClause}`);
    } else {
      actions.push(did(
        `luna vault scaffolded from templates/luna-second-brain -> ${vaultPath}; ${hookClause}`,
        `luna vault — would scaffold from templates/luna-second-brain -> ${vaultPath}; would wire the session end hook`,
      ));
    }
  } else if (vaultMode === 'existing') {
    actions.push(did(
      `luna vault upgraded in place -> ${vaultPath}; ${hookClause}`,
      `luna vault — would upgrade in place -> ${vaultPath}; would wire the session end hook`,
    ));
  } else {
    if (o.connectedVault) actions.push(`notes vault connected -> ${o.connectedVault}; ${hookClause}`);
    else skipped.push('luna vault — none made from the himmel template');
  }
  if (hookUnwired && (vaultMode === 'default-template' || vaultMode === 'existing' || o.connectedVault)) {
    manual.push(sessionEndManualStep(o.sessionEndHook, answers.scope));
  }

  if (answers.handover && answers.handover.mode === 'external') {
    const hp = o.handoverPath || answers.handover.path;
    actions.push(did(
      `handover state -> ${hp} (HANDOVER_DIR)`,
      `handover state — would point HANDOVER_DIR at ${hp}`,
    ));
  } else {
    skipped.push('external handover state — you answered handover=inline (the repo-local default applies)');
  }

  if (answers.pluginSet === 'full') {
    skipped.push('full plugin set — this profile answers pluginSet=full, but that option was retired; no plugin-enable step ran');
  } else {
    skipped.push('full plugin set — you answered pluginSet=lean (the documented adopter default)');
  }
}

function summarizeLaneRow(row, skipped, manual) {
  if (!row.selected) {
    const reason = row.optIn
      ? `opt-in lane, not requested (--with-${row.id})`
      : 'not selected';
    skipped.push(`lane ${row.id} — ${reason}`);
    return;
  }
  if (row.state === 'present') {
    skipped.push(`lane ${row.id} — binary already present (${row.detail}), nothing to install`);
    if (row.setupState === 'incomplete') {
      manual.push({
        what: `lane ${row.id} — installed but setup INCOMPLETE (${row.setupDetail})`,
        how: row.note,
        note: 'the CLI is present; this is the remaining setup, not a reinstall',
      });
    } else if (row.setupState !== 'ready' && row.note) {
      manual.push({
        what: `lane ${row.id} — binary present, but this probe cannot confirm setup (auth/model/config)`,
        how: `verify: ${row.note.replace(/^then /, '')}`,
        note: '',
      });
    }
  } else if (row.state === 'misconfigured') {
    manual.push({
      what: `lane ${row.id} — ${row.detail}`,
      how: row.hint,
      note: [
        `the local overlay forces this lane on without it being installed — install it, or clear the override: ${laneConfigSetCmd(row.registryId, 'off')}`,
      ].concat(row.note ? [`then complete setup: ${row.note.replace(/^then /, '')}`] : []),
    });
  } else if (row.state === 'disabled') {
    manual.push({
      what: `lane ${row.id} — ${row.detail}`,
      how: laneConfigSetCmd(row.registryId, 'on'),
      note: ['nothing to install — the CLI is present, the local overlay turns the lane off']
        .concat(row.note ? [`once re-enabled, confirm setup: ${row.note.replace(/^then /, '')}`] : []),
    });
  } else if (row.state === 'absent') {
    manual.push({
      what: `lane ${row.id} — ${row.detail}`,
      how: row.hint,
      note: (row.overlayFix ? [row.overlayFix] : [])
        .concat(row.note ? [`then complete setup: ${row.note.replace(/^then /, '')}`] : []),
    });
  } else {
    manual.push({ what: `lane ${row.id} — could not be probed: ${row.detail}`, how: row.hint, note: row.note });
  }
}

function summarizeLanes(laneRows, skipped, manual) {
  for (const row of laneRows) summarizeLaneRow(row, skipped, manual);
  const optedInLanes = laneRows.filter((row) => row.optIn && row.selected);
  const readyLane = optedInLanes.find((row) => row.state === 'present');
  const firstOptedInLane = optedInLanes[0];
  skipped.push(readyLane
    ? `cross-model CR floor — satisfied (${readyLane.id} opted in and present): the review panel is not Claude-only`
    : firstOptedInLane
      ? `cross-model CR floor — NOT satisfied yet: ${firstOptedInLane.id} opted in but not available (${firstOptedInLane.detail}) — install/configure it (see the lane row above); see docs/configuration.md CR_REQUIRE_CROSS_MODEL`
      : 'cross-model CR floor — NOT satisfied: no codex opt-in, so the /pr-check review panel runs Claude-only (opt in via the lanes question or --with-codex; see docs/configuration.md CR_REQUIRE_CROSS_MODEL)');
}

function summarizeArmedCadence(row, o, actions, skipped, manual) {
  const dryRun = Boolean(o.dryRun);
  const isPipeline = row.id === 'pipeline';
  const label = isPipeline ? 'luna cadence' : `${row.label} cadence`;
  const scriptBase = path.basename(row.script);
  const arm = (o.cadenceResults || {})[row.id];
  if (arm && arm.ran) {
    if (arm.rc === 0) {
      actions.push(dryRun ? `${label} — would arm: ${arm.argvDisplay}` : `${label} armed — ${arm.argvDisplay}`);
    } else if (arm.alreadyArmed) {
      skipped.push(`${label} — already armed (rc 3)`);
    } else {
      manual.push({
        what: `${label} — ${scriptBase} arm exited rc=${arm.rc}`,
        how: `${RETRY_INSTALL} or run ${scriptBase} by hand`,
        note: arm.argvDisplay,
      });
    }
  } else if (arm) {
    manual.push({
      what: `${label} — the arm step threw before it could run: ${arm.argvDisplay}`,
      how: RETRY_INSTALL,
      note: '',
    });
  } else if (dryRun) {
    actions.push(`${label} — would arm via ${scriptBase}`);
  } else {
    manual.push({
      what: `${label} — you answered ${isPipeline ? 'cadence=on' : 'armed'}, but the arm step never ran (see the WARN lines above for why — most likely a config save failure) — treat ${isPipeline ? 'cadence' : label} as NOT armed`,
      how: RETRY_INSTALL,
      note: '',
    });
  }
}

function summarizeOffCadence(row, disarmCadence, o, actions, manual) {
  const dryRun = Boolean(o.dryRun);
  const isPipeline = row.id === 'pipeline';
  const label = isPipeline ? 'luna cadence' : `${row.label} cadence`;
  const scriptFull = row.script;
  const scriptBase = path.basename(scriptFull);
  const disarm = (o.cadenceDisarmResults || {})[row.id];
  if (disarmCadence && disarm && disarm.ran) {
    if (disarm.rc === 0) {
      actions.push(dryRun ? `${label} — would disarm: ${disarm.argvDisplay}` : `${label} disarmed — ${disarm.argvDisplay}`);
    } else {
      manual.push({
        what: `${label} disarm — ${scriptBase} disarm exited rc=${disarm.rc}`,
        how: `${RETRY_INSTALL} or run ${scriptBase} disarm by hand`,
        note: disarm.argvDisplay,
      });
    }
  } else if (disarmCadence && disarm) {
    manual.push({
      what: `${label} — the disarm step threw before it could run: ${disarm.argvDisplay}`,
      how: `${RETRY_INSTALL} or run ${scriptBase} disarm by hand`,
      note: '',
    });
  } else if (disarmCadence && dryRun) {
    actions.push(`${label} — would disarm via ${scriptBase} (see the DRY line above)`);
  } else if (disarmCadence) {
    manual.push({
      what: `${label} disarm was requested, but the step reported no result (treat any existing jobs as still armed)`,
      how: `${scriptFull} disarm`,
      note: '',
    });
  } else {
    manual.push({
      what: `${label} — you answered ${isPipeline ? 'cadence=off' : 'off'}, but any PREVIOUSLY ARMED jobs are still armed and will keep firing (himmelctl never auto-disarms)`,
      how: `${scriptFull} disarm`,
      note: '',
    });
  }
}

function summarizeLuna(answers, o, actions, skipped, manual) {
  const configLoadFailed = Boolean(o.configLoadFailed);
  const lunaSupplied = Boolean(answers.luna) && typeof answers.luna.phiDeclared === 'boolean';
  const luna = answers.luna || { cadenceEnabled: false, phiDeclared: false };
  if (configLoadFailed) {
    skipped.push('luna cadence — ~/.himmel/config.json could not be read (see the WARN line above); left untouched');
    skipped.push('PHI checklist — ~/.himmel/config.json could not be read (see the WARN line above); left untouched');
    const dispositionsOnFailure = resolveCadenceDispositions(answers);
    for (const row of CADENCE_REGISTRY) {
      if (row.id === 'pipeline') continue;
      if (dispositionsOnFailure[row.id] === 'armed') {
        skipped.push(`${row.label} cadence — requested but not armed: ~/.himmel/config.json could not be read (see the WARN line above); left untouched`);
      }
    }
    return;
  }
  const dispositions = resolveCadenceDispositions(answers);
  if (Object.keys(dispositions).length === 0) {
    skipped.push('luna cadence — left as-is (the profile omits a cadence choice)');
  } else {
    for (const row of CADENCE_REGISTRY) {
      const disp = dispositions[row.id];
      const isPipeline = row.id === 'pipeline';
      const label = isPipeline ? 'luna cadence' : `${row.label} cadence`;
      if (disp === undefined) {
        skipped.push(`${label} — never asked this run (requires ${row.requires}); left as-is`);
      } else if (disp === 'armed') {
        summarizeArmedCadence(row, o, actions, skipped, manual);
      } else {
        skipped.push(isPipeline ? 'luna cadence — you answered cadence=off' : `${label} — you answered off`);
        summarizeOffCadence(row, luna.disarmCadence, o, actions, manual);
      }
    }
  }

  if (!lunaSupplied) {
    skipped.push('PHI checklist — left as-is (the profile omits the PHI declaration)');
  } else if (luna.phiDeclared) {
    manual.push(o.configSaveOk === false ? {
      what: 'PHI declaration requested, but the config save failed — luna.phi.declared may NOT have been recorded (see the WARN lines above)',
      how: RETRY_INSTALL,
      note: '',
    } : {
      what: 'PHI trust markers (.salus / phi-roots / egress-denylist)',
      how: 'you declared this vault handles PHI — himmelctl records that answer at luna.phi.declared but never creates these files itself; that stays on you',
      note: '',
    });
  } else {
    skipped.push('PHI checklist — you answered no (this vault is not declared PHI)');
  }
}

function summarizeSecretsWalk(answers, o, actions, skipped, manual) {
  const dryRun = Boolean(o.dryRun);
  const did = (past, future) => (dryRun ? future : past);
  const configLoadFailed = Boolean(o.configLoadFailed);
  const secretsWalkSupplied = answers.secretsWalk !== undefined && answers.secretsWalk !== null;
  const secretsWalk = answers.secretsWalk || 'skip';
  if (configLoadFailed) {
    skipped.push('secrets walk — ~/.himmel/config.json could not be read (see the WARN line above); not run');
  } else if (!secretsWalkSupplied) {
    skipped.push('secrets walk — left as-is (the profile carries no secretsWalk section)');
  } else if (secretsWalk === 'run') {
    const results = o.secretsWalkResults || [];
    for (const r of results) {
      if (r.status === 'configured') {
        actions.push(did(
          `secret ${r.name} — probe confirmed configured (${r.detail})`,
          `secret ${r.name} — would probe once you configure it (${r.detail})`,
        ));
      } else if (r.status === 'degraded') {
        manual.push({ what: `secret ${r.name} — configured but the probe flagged a problem (${r.detail})`, how: r.obtain, note: '' });
      } else if (r.status === 'error') {
        manual.push({ what: `secret ${r.name} — probe error, could not determine status (${r.detail})`, how: 'investigate the probe failure above, then re-run install to re-check', note: '' });
      } else {
        const manifestEntry = SECRETS_MANIFEST.secrets.find((s) => s.name === r.name);
        const pairedWith = manifestEntry && manifestEntry.pairedWith;
        skipped.push((pairedWith && pairedWith.length > 0)
          ? `secret ${r.name} — unconfigured: paired with ${pairedWith.join(', ')} (one shared probe covers both — either credential may be the one missing, the probe cannot tell them apart). ${r.obtain}`
          : `secret ${r.name} — unconfigured: ${r.obtain}`);
      }
    }
    if (results.length === 0) {
      if (dryRun) {
        actions.push('secrets walk — would show the instruction card + probe for each secret');
      } else {
        manual.push({ what: 'secrets walk requested, but it reported no results — treat as NOT run', how: 'run `himmelctl install` again', note: '' });
      }
    }
  } else {
    skipped.push('secrets walk — you answered secretsWalk=skip');
  }
}

function summarizeBridge(answers, o, actions, skipped, manual) {
  const dryRun = Boolean(o.dryRun);
  const did = (past, future) => (dryRun ? future : past);
  const configLoadFailed = Boolean(o.configLoadFailed);
  const bridgeSupplied = answers.bridge !== undefined && answers.bridge !== null;
  const bridge = answers.bridge || { enabled: false };
  if (configLoadFailed) {
    skipped.push('telegram bridge — ~/.himmel/config.json could not be read (see the WARN line above); left untouched');
  } else if (!bridgeSupplied) {
    skipped.push('telegram bridge — left as-is (the profile carries no bridge section)');
  } else if (bridge.enabled) {
    if (o.configSaveOk === false) {
      manual.push({
        what: 'telegram bridge config — NOT written (config save failed; see the WARN lines above): enabled=true',
        how: RETRY_INSTALL,
        note: '',
      });
    } else {
      actions.push(did(
        'telegram bridge config -> enabled=true',
        'telegram bridge config — would write enabled=true',
      ));
    }
    const probes = o.bridgeProbes || {};
    for (const key of ['whisperReady', 'pythonInterpreter', 'distinctTokens']) {
      const r = probes[key];
      if (!r) continue;
      if (r.actual === 'present') {
        skipped.push(`bridge probe ${key} — already ready (${r.detail})`);
      } else {
        manual.push({ what: `bridge probe ${key} — ${r.actual} (${r.detail})`, how: RETRY_INSTALL, note: '' });
      }
    }
    if (bridge.installPersistence) {
      const p = o.bridgePersistence;
      if (p) {
        if (p.ok) {
          actions.push(did(
            `bridge persistence installed — ${p.detail}`,
            `bridge persistence — would install: ${(p.actions || []).join('; ')}`,
          ));
        } else if (p.skipped) {
          manual.push({ what: `bridge persistence — SKIPPED: ${p.detail}`, how: 're-run install once the issue above is resolved', note: '' });
        } else if (p.partial) {
          manual.push({ what: `bridge persistence PARTIAL — ${p.detail}`, how: 'run the remediation command above, then run `himmelctl install` again to confirm', note: '' });
        } else {
          manual.push({ what: `bridge persistence NOT installed — ${p.detail}`, how: (p.actions || []).join('; ') || 'see docs/setup', note: '' });
        }
      } else if (dryRun) {
        const artifact = bridgePersistenceArtifact();
        if (artifact) {
          actions.push(`bridge persistence — would install (${artifact})`);
        } else {
          manual.push({
            what: `bridge persistence — not supported on this platform (${process.platform}); nothing would be installed`,
            how: 'install/enable it manually (see docs/setup)',
            note: '',
          });
        }
      } else {
        manual.push({
          what: 'bridge persistence requested, but the install step never ran — treat persistence as NOT installed',
          how: RETRY_INSTALL,
          note: '',
        });
      }
    } else {
      skipped.push('bridge persistence — you answered installPersistence=no');
    }
  } else {
    skipped.push('telegram bridge — you answered bridge=off');
  }
}

function buildSummary(answers, laneRows, opts) {
  const o = opts || {};
  const dryRun = Boolean(o.dryRun);
  const actions = [];
  const skipped = [];
  const manual = [];

  summarizePreflight(answers, o, actions, skipped, manual);
  summarizeVaultAndChoices(answers, o, actions, skipped, manual);
  summarizeLanes(laneRows, skipped, manual);
  if (answers.alwaysOn) {
    manual.push({ what: 'always-on / unattended setup', how: 'no OS hardening checklist is published; configure scheduler, cadences, and AFK mode per docs/setup/new-machine.md#4c-scheduler-backend, docs/cadences.md, and docs/handover/afk-mode.md', note: '' });
  }
  summarizeLuna(answers, o, actions, skipped, manual);
  summarizeSecretsWalk(answers, o, actions, skipped, manual);
  summarizeBridge(answers, o, actions, skipped, manual);

  return {
    dryRun: dryRun,
    installed: dryRun ? [] : actions,
    planned: dryRun ? actions : [],
    skipped: skipped,
    manual: manual,
    commitOnMain: o.commitOnMain || null,
  };
}

function nextLines(summary) {
  const cm = summary.commitOnMain;
  if (!cm) return ['next: commit these files on a branch'];
  if (cm.committed) return [`next: the install is already committed on ${cm.branch}`];
  return [
    `next: commit the install on ${cm.branch} (the git gates refuse every other commit there) with the one allowed commit:`,
    `  ${cm.command}`,
  ];
}

function summaryLines(summary) {
  const lines = [];
  lines.push('');
  lines.push('── install summary ─────────────────────────────────────────────────');
  lines.push('');
  const actions = summary.dryRun ? summary.planned : summary.installed;
  lines.push(summary.dryRun
    ? 'would install (--dry-run — NOTHING below was executed):'
    : 'installed:');
  if (actions.length === 0) lines.push('  (nothing)');
  for (const s of actions) lines.push(`  + ${s}`);
  lines.push('');
  lines.push('skipped:');
  if (summary.skipped.length === 0) lines.push('  (nothing)');
  for (const s of summary.skipped) lines.push(`  - ${s}`);
  lines.push('');
  lines.push(summary.dryRun
    ? 'still manual — himmelctl would NOT do these either:'
    : 'still manual — himmelctl did NOT do these:');
  if (summary.manual.length === 0) lines.push('  (nothing)');
  for (const m of summary.manual) {
    lines.push(`  ! ${m.what}`);
    if (m.how) lines.push(`      ${m.how}`);
    for (const n of (Array.isArray(m.note) ? m.note : [m.note])) {
      if (n) lines.push(`      ${n}`);
    }
  }
  lines.push('');
  for (const l of nextLines(summary)) lines.push(l);
  lines.push('');
  return lines;
}

module.exports = {
  V1_LANES,
  ALL_LANE_IDS,
  RETIRED_LANE_IDS,
  DEFAULT_LANE_IDS,
  OPT_IN_LANE_IDS,
  SELECTABLE_LANE_IDS,
  DORMANT_LANE_HINTS,
  LANE_HELP,
  laneCrossModelDisclosureLines,
  laneById,
  installHint,
  setupNote,
  loadLaneProbe,
  EVALUABLE_PROBE_KINDS,
  parseLaneList,
  applyOptIns,
  registryIdsForSelection,
  preflightProfileLaneAllowlist,
  persistProfileLaneAllowlist,
  restoreProfileLaneAllowlist,
  resolveLaneAllowlistFile,
  readLaneRegistries,
  probeLane,
  probeSelection,
  HARDENING_CHECKLIST,
  hardeningChecklistLines,
  hardeningPointerLines,
  hardeningNotAskedLines,
  phiChecklistLines,
  bridgePersistenceArtifact,
  buildSummary,
  sessionEndHookState,
  summaryLines,
  CADENCE_REGISTRY,
  resolveCadenceDispositions,
  FEATURE_IDS,
  resolveActiveFeatures,
  askBehaviourConfig,
  validateBehaviourConfig,
  applyBehaviourConfig,
};
