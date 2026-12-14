'use strict';

const childProcess = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const provLib = require('./provenance.js');
const configAudit = () => require('../../lib/config-audit.cjs');

const CURRENT_VERSION = 1;

function configPath() {
  if (process.env.HIMMEL_LUNA_CONFIG_PATH) return process.env.HIMMEL_LUNA_CONFIG_PATH;
  return require('../../lib/policy-home.cjs').policyConfigPath();
}

let sectionCache = null;

function sections() {
  if (!sectionCache) sectionCache = JSON.parse(fs.readFileSync(path.join(__dirname, 'config-keys.json'), 'utf8')).sections;
  return sectionCache;
}

function isProtectedPath(dotted) {
  return !sections().some((e) => e.protected === false && (dotted === e.path || dotted.startsWith(`${e.path}.`)));
}

function defaultConfig() {
  return {
    version: CURRENT_VERSION,
    luna: {
      vaultPath: path.join(os.homedir(), 'Documents', 'luna'),
      cadence: {
        enabled: false,
        schedules: {
          fetchHealth: { time: '01:30' },
          harvest: { time: '02:00' },
          synthesize: { time: '03:00' },
          health: { time: '04:00', day: 'SUN' },
        },
        models: { harvest: 'claude-sonnet-5-5', synthesize: 'claude-sonnet-5-5', health: 'haiku' },
      },
      phi: { declared: false },
    },
    bridge: {
      enabled: false,
      envPath: '~/.claude/channels/telegram/.env',
      whisper: { cli: null, model: 'ggml-small.bin' },
    },
  };
}

const TIME_RE = /^([01]\d|2[0-3]):[0-5]\d$/;
const DAY_ENUM = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];

function scheduleFieldSpec() {
  return {
    type: 'object',
    fields: {
      time: { type: 'time' },
      day: { type: 'enum', values: DAY_ENUM, optional: true },
    },
  };
}

const VM_MODES = ['local', 'remote', 'none'];

const VM_FORBIDDEN_RE = /[\x00-\x20\x7f-\xa0\u1680\u2000-\u200f\u2028-\u202f\u205f-\u2064\u3000\ufeff]/;
const VM_IDENT_FORBIDDEN_RE = /[\x00-\x20\x7f-\xa0\u1680\u2000-\u200f\u2028-\u202f\u205f-\u2064\u3000\ufeff*?\[\x22\x27]/;

function homeOk(h) {
  if (typeof h !== 'string' || !path.isAbsolute(h) || /[\x00-\x1f\x7f-\x9f]/.test(h)) return false;
  try { return fs.statSync(h).isDirectory(); } catch (_) { return false; }
}

function expandTilde(s) {
  if (s !== '~' && !s.startsWith('~/')) return s;
  const home = process.env.HOME;
  return homeOk(home) ? home + s.slice(1) : null;
}

function validateVm(vm) {
  if (vm === undefined) return [];
  if (!isPlainObject(vm)) return ['vm: must be an object'];
  const mode = Object.prototype.hasOwnProperty.call(vm, 'mode') ? vm.mode : 'local';
  if (!VM_MODES.includes(mode)) return [`vm.mode: must be one of [${VM_MODES.join(', ')}] (got ${JSON.stringify(mode)})`];
  const errors = [];
  if (mode !== 'remote') return errors;
  const r = isPlainObject(vm.remote) ? vm.remote : {};
  const ssh = typeof r.ssh === 'string' ? r.ssh : '';
  if (ssh === '') errors.push('vm.remote.ssh: must be a non-empty string when vm.mode=remote');
  else if (VM_FORBIDDEN_RE.test(ssh) || ssh.startsWith('-')) errors.push(`vm.remote.ssh: must not contain whitespace, a control character or start with "-" (got ${JSON.stringify(ssh)})`);
  const port = Object.prototype.hasOwnProperty.call(r, 'port') ? r.port : 22;
  const portOk = typeof port === 'number' ? Number.isInteger(port) : (typeof port === 'string' && /^[0-9]+$/.test(port));
  if (!portOk || Number(port) < 1 || Number(port) > 65535) errors.push(`vm.remote.port: must be an integer 1..65535 (got ${JSON.stringify(port)})`);
  const ident = r.identity === undefined || r.identity === null ? '~/.ssh/id_ed25519' : r.identity;
  if (typeof ident !== 'string' || ident === '') {
    errors.push(`vm.remote.identity: must be a non-empty string (got ${JSON.stringify(ident)})`);
  } else {
    const x = expandTilde(ident);
    if (x === null) errors.push('vm.remote.identity: ~ needs HOME to be an absolute, existing directory without control characters');
    else if (VM_IDENT_FORBIDDEN_RE.test(x) || x.startsWith('-')) errors.push(`vm.remote.identity: must not contain whitespace, a control character, a glob character (* ? [) or a quote, or start with "-" after ~ expansion (got ${JSON.stringify(ident)})`);
  }
  return errors;
}

const STRING = { type: 'string' };
const BOOLEAN = { type: 'boolean' };
const STRINGS = { type: 'stringArray' };
const RECORD = { type: 'record' };
const REGISTRY = { type: 'registry' };

function optionalObject(fields, extra) {
  const optional = Object.entries(fields).map(([key, spec]) => [key, { ...spec, optional: true }]);
  return { type: 'object', fields: Object.fromEntries(optional), ...extra };
}

const section = (spec) => ({ ...spec, optional: true, soft: true });

const SCHEMA = {
  type: 'object',
  fields: {
    version: { type: 'exact', value: CURRENT_VERSION },
    vm: { type: 'vm', optional: true },
    luna: {
      type: 'object',
      fields: {
        vaultPath: { type: 'string' },
        cadence: {
          type: 'object',
          fields: {
            enabled: { type: 'boolean' },
            schedules: {
              type: 'object',
              fields: {
                fetchHealth: scheduleFieldSpec(),
                harvest: scheduleFieldSpec(),
                synthesize: scheduleFieldSpec(),
                health: scheduleFieldSpec(),
              },
            },
            models: {
              type: 'object',
              fields: {
                harvest: { type: 'string' },
                synthesize: { type: 'string' },
                health: { type: 'string' },
              },
            },
          },
        },
        phi: {
          type: 'object',
          fields: { declared: { type: 'boolean' } },
        },
      },
    },
    bridge: {
      type: 'object',
      fields: {
        enabled: { type: 'boolean' },
        envPath: { type: 'string' },
        whisper: {
          type: 'object',
          fields: {
            cli: { type: 'stringOrNull' },
            model: { type: 'string' },
            modelPath: { type: 'string', optional: true, soft: true },
          },
        },
      },
    },
    jira: section(optionalObject({ sectorField: STRING })),
    reports: section(optionalObject({
      report_day: { type: 'enum', values: ['local', 'utc'] },
      shift_idle_min: { type: 'int', min: 1, max: 1440 },
      shift_cuts: { type: 'cuts' },
      shift_min_run_h: { type: 'hours' },
    })),
    overlays: section(optionalObject({ lanes: RECORD, critics: RECORD })),
    policy: section(optionalObject({
      guards: REGISTRY,
      limits: REGISTRY,
      workflowGuards: REGISTRY,
      peer_taint_scope: { type: 'taintScope' },
    }, { upperScalars: true })),
    features: section(REGISTRY),
    t3: section(optionalObject({ instance_allowlist: STRINGS, instance_narrow: STRINGS }, { open: true })),
    egress: section(optionalObject({ google_private_corpora_ok: BOOLEAN, firecrawl_base_url: { type: 'httpsUrl' } })),
    graphify: section(optionalObject({
      salus_ollama_cloud_ok: BOOLEAN,
      semantic_api_ok: BOOLEAN,
      choices: { type: 'graphChoices' },
    })),
    telegram: section(RECORD),
    api_lane: section(optionalObject({ judge_subscription_fallback_ok: BOOLEAN })),
    models: section(optionalObject({ gpt: STRING })),
    lane_grants: section({ type: 'map', values: STRINGS }),
    lane_grants_origin: section(STRING),
    lane_grants_hosts: section(RECORD),
  },
};

function isPlainObject(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v);
}

const CUT_PAIR = (v) => Array.isArray(v) && v.length === 2 && v.every((c) => typeof c === 'string' && TIME_RE.test(c)) && v[0] < v[1];

function isHttpsUrl(value) {
  try { return typeof value === 'string' && new URL(value).protocol === 'https:'; } catch (_) { return false; }
}

const RULES = {
  stringArray: [(v) => Array.isArray(v) && v.every((s) => typeof s === 'string'), 'must be an array of strings'],
  int: [(v, s) => Number.isInteger(v) && v >= s.min && v <= s.max, 'must be a whole number in range'],
  cuts: [CUT_PAIR, 'must be two "HH:MM" times, the first earlier'],
  hours: [(v) => typeof v === 'number' && v > 0 && v <= 24, 'must be hours above 0 and up to 24'],
  httpsUrl: [isHttpsUrl, 'must be an https URL'],
  taintScope: [(v) => v === 'off' || v === 'all' || RULES.stringArray[0](v), 'must be "off", "all" or an array of projects'],
  record: [(v) => isPlainObject(v), 'must be an object'],
};

function checkNode(value, spec, label, errors, unknown, soft) {
  switch (spec.type) {
    case 'object': {
      if (!isPlainObject(value)) {
        errors.push(`${label}: must be an object`);
        return;
      }
      const allowed = Object.keys(spec.fields);
      for (const key of allowed) {
        const fieldSpec = spec.fields[key];
        if (!Object.prototype.hasOwnProperty.call(value, key)) {
          if (!fieldSpec.optional) errors.push(`${label}.${key}: missing required field`);
          continue;
        }
        checkNode(value[key], fieldSpec, `${label}.${key}`, fieldSpec.soft ? soft : errors, unknown, soft);
      }
      for (const k of Object.keys(value)) {
        if (allowed.includes(k)) continue;
        if (spec.upperScalars && /^[A-Z][A-Z0-9_]*$/.test(k)) {
          if (!['string', 'number', 'boolean'].includes(typeof value[k])) errors.push(`${label}.${k}: must be a string, number or boolean`);
        } else if (!spec.open) {
          unknown.push(`${label}.${k}`.replace(/^\$\./, ''));
        }
      }
      break;
    }
    case 'map':
      if (!isPlainObject(value)) errors.push(`${label}: must be an object`);
      else for (const k of Object.keys(value)) checkNode(value[k], spec.values, `${label}.${k}`, errors, unknown, soft);
      break;
    case 'registry':
      break;
    case 'graphChoices':
      for (const e of require('./graph-choices.js').validateShape(value)) errors.push(`${label}: ${e}`);
      break;
    case 'string':
      if (typeof value !== 'string') errors.push(`${label}: must be a string (got ${JSON.stringify(value)})`);
      break;
    case 'boolean':
      if (typeof value !== 'boolean') errors.push(`${label}: must be a boolean (got ${JSON.stringify(value)})`);
      break;
    case 'stringOrNull':
      if (value !== null && typeof value !== 'string') errors.push(`${label}: must be a string or null (got ${JSON.stringify(value)})`);
      break;
    case 'exact':
      if (value !== spec.value) errors.push(`${label}: must be exactly ${JSON.stringify(spec.value)} (got ${JSON.stringify(value)})`);
      break;
    case 'time':
      if (typeof value !== 'string' || !TIME_RE.test(value)) errors.push(`${label}: must be an "HH:MM" 24h local-time string (got ${JSON.stringify(value)})`);
      break;
    case 'enum':
      if (!spec.values.includes(value)) errors.push(`${label}: must be one of [${spec.values.join(', ')}] (got ${JSON.stringify(value)})`);
      break;
    case 'vm':
      errors.push(...validateVm(value));
      break;
    default: {
      const rule = RULES[spec.type];
      if (!rule) errors.push(`${label}: <internal> unknown schema node type '${spec.type}'`);
      else if (!rule[0](value, spec)) errors.push(`${label}: ${rule[1]} (got ${JSON.stringify(value)})`);
    }
  }
}

function validateConfig(doc) {
  const errors = [];
  checkNode(doc, SCHEMA, '$', errors, [], []);
  return errors;
}

function unknownKeys(doc) {
  const unknown = [];
  checkNode(doc, SCHEMA, '$', [], unknown, []);
  return unknown;
}

const REGISTRY_BLOCKS = { guard: 'policy.guards', limit: 'policy.limits', workflowGuard: 'policy.workflowGuards', feature: 'features' };

function registryInvalid(doc) {
  const policy = isPlainObject(doc.policy) ? doc.policy : {};
  const blocks = [['policy.guards', policy.guards], ['policy.limits', policy.limits],
    ['policy.workflowGuards', policy.workflowGuards], ['features', doc.features]]
    .filter(([, value]) => value !== undefined && value !== null);
  if (blocks.length === 0) return [];
  const r = childProcess.spawnSync(process.execPath, [path.join(__dirname, '../../lib/policy.mjs'), 'validate-all'],
    { input: JSON.stringify({ policy, features: doc.features }), encoding: 'utf8', timeout: 30000 });
  try {
    if (r.status !== 0) throw new Error((r.stderr || '').trim() || String(r.error));
    return JSON.parse(r.stdout).filter((row) => !row.ok).map((row) => ({
      path: row.key ? `${REGISTRY_BLOCKS[row.kind]}.${row.key}` : REGISTRY_BLOCKS[row.kind],
      reason: row.reason,
    }));
  } catch (error) {
    const leaves = [];
    for (const [prefix, value] of blocks) collectLeaves(value, prefix, leaves);
    return leaves.map((leaf) => ({ path: leaf.path, reason: `policy evaluator unavailable: ${error.message}` }));
  }
}

function asInvalid(message) {
  const at = message.indexOf(': ');
  return { path: message.slice(0, at).replace(/^\$\./, ''), reason: message.slice(at + 2) };
}

function assess(doc) {
  const errors = [];
  const unknown = [];
  const soft = [];
  checkNode(doc, SCHEMA, '$', errors, unknown, soft);
  return { errors, unknown, invalid: [...soft.map(asInvalid), ...registryInvalid(doc)] };
}

function collectLeaves(value, prefix, out) {
  if (isPlainObject(value)) {
    for (const key of Object.keys(value)) collectLeaves(value[key], `${prefix}.${key}`, out);
  } else {
    out.push({ path: prefix.replace(/^\./, ''), value });
  }
}

function fillNode(value, dflt, spec, prefix, filled) {
  for (const key of Object.keys(spec.fields)) {
    const fieldSpec = spec.fields[key];
    if (!Object.prototype.hasOwnProperty.call(value, key)) {
      if (fieldSpec.optional) continue;
      value[key] = JSON.parse(JSON.stringify(dflt[key]));
      collectLeaves(value[key], `${prefix}.${key}`, filled);
    } else if (fieldSpec.type === 'object' && isPlainObject(value[key]) && isPlainObject(dflt[key])) {
      fillNode(value[key], dflt[key], fieldSpec, `${prefix}.${key}`, filled);
    }
  }
}

function fillDefaults(doc) {
  const filled = [];
  const copy = JSON.parse(JSON.stringify(doc));
  fillNode(copy, defaultConfig(), SCHEMA, '', filled);
  return { doc: copy, filled };
}

const MIGRATIONS = {
};

function migrate(doc, filePath) {
  if (!isPlainObject(doc)) {
    throw new Error(`luna-config: ${filePath} does not contain a config object (got ${JSON.stringify(doc)})`);
  }
  let current = doc;
  let hops = 0;
  while (current.version < CURRENT_VERSION) {
    const step = MIGRATIONS[current.version];
    if (!step) {
      throw new Error(`luna-config: no migration path from version ${current.version} in ${filePath}`);
    }
    current = step(current);
    hops += 1;
    if (hops > 100) {
      throw new Error(`luna-config: migration did not converge for ${filePath} after ${hops} hops`);
    }
  }
  if (current.version > CURRENT_VERSION) {
    throw new Error(
      `luna-config: ${filePath} declares version ${current.version}, newer than the highest version `
      + `this himmelctl build understands (${CURRENT_VERSION}); upgrade himmelctl before touching this file`
    );
  }
  return current;
}

function inspectFull() {
  const p = configPath();
  if (!fs.existsSync(p)) {
    return { file: p, doc: defaultConfig(), raw: null, existed: false, filled: [], unknown: [], errors: [], invalid: [] };
  }

  const raw = fs.readFileSync(p, 'utf8');
  let doc;
  try {
    doc = JSON.parse(raw);
  } catch (err) {
    throw new Error(`luna-config: malformed JSON in ${p}: ${err.message} — the file was NOT touched; `
      + `hand-fix: cp "${p}" "${p}.hand-fix.bak" && \${EDITOR:-vi} "${p}", then re-run himmelctl`);
  }

  const { doc: filledDoc, filled } = fillDefaults(migrate(doc, p));

  return { file: p, doc: filledDoc, raw: doc, existed: true, filled, ...assess(filledDoc) };
}

function inspect() {
  const { file, raw, errors, ...result } = inspectFull();
  if (errors.length > 0) {
    throw new Error(`luna-config: ${file} fails schema validation:\n  - ${errors.join('\n  - ')}`);
  }
  return result;
}

function load() {
  return inspect().doc;
}

function backupExisting(p) {
  const dir = path.dirname(p);
  const base = path.basename(p);
  const stamp = new Date().toISOString().replace(/[:.]/g, '-');
  const freshName = `${base}.bak-${stamp}`;
  const freshPath = path.join(dir, freshName);
  try {
    fs.copyFileSync(p, freshPath, fs.constants.COPYFILE_EXCL);
  } catch (err) {
    if (err.code !== 'EEXIST') throw err;
    if (fs.lstatSync(freshPath).isSymbolicLink()) {
      throw new Error(`luna-config: a symlink already exists at ${freshPath} — refusing to back up through it`);
    }
    const stagePath = `${freshPath}.stage-${process.pid}`;
    let stageRemovalRefused = false;
    try {
      try {
        fs.copyFileSync(p, stagePath, fs.constants.COPYFILE_EXCL);
      } catch (stageErr) {
        if (stageErr.code !== 'EEXIST') throw stageErr;
        if (fs.lstatSync(stagePath).isSymbolicLink()) {
          stageRemovalRefused = true;
          throw new Error(`a symlink already exists at ${stagePath} — refusing to stage the replacement backup through it`);
        }
        fs.unlinkSync(stagePath);
        fs.copyFileSync(p, stagePath, fs.constants.COPYFILE_EXCL);
      }
    } catch (stageFailure) {
      if (!stageRemovalRefused) removeTempBestEffort(stagePath);
      throw new Error(`luna-config: refusing to refresh the backup at ${freshPath} — staging copy to ${stagePath} failed: ${stageFailure.message}`);
    }
    try {
      fs.renameSync(stagePath, freshPath);
    } catch (err) {
      if (!stageRemovalRefused) removeTempBestEffort(stagePath);
      throw new Error(`luna-config: refusing to refresh the backup at ${freshPath} — rename from ${stagePath} failed: ${err.message}`);
    }
  }
  for (const f of fs.readdirSync(dir)) {
    if (f.startsWith(`${base}.bak-`) && f !== freshName) fs.unlinkSync(path.join(dir, f));
  }
}

function removeTempBestEffort(tmp) {
  try {
    if (fs.existsSync(tmp)) fs.unlinkSync(tmp);
  } catch (_e) {
  }
}

function recordSections(p, prior, doc, fileCreated) {
  const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
  for (const key of Object.keys(doc)) {
    try {
      const had = prior !== null && Object.prototype.hasOwnProperty.call(prior, key);
      if (had && same(prior[key], doc[key])) continue;
      const pointer = '/' + key.replace(/~/g, '~0').replace(/\//g, '~1');
      provLib.provRecord([had ? 'replace' : 'create', 'json-key', p, '--unit', pointer,
        ...(had ? ['--pre-json', JSON.stringify(prior[key]), '--backup'] : ['--pre-absent']),
        '--post-json', JSON.stringify(doc[key]), '--scope', 'user', '--class', 'state',
        '--field', `file_created=${fileCreated}`]);
    } catch (e) {
      console.error(`himmelctl: WARN: provenance ledger not updated for ${p} ${key} (${e.message})`);
    }
  }
}

function save(doc) {
  const p = configPath();
  const dir = path.dirname(p);
  fs.mkdirSync(dir, { recursive: true });

  const existed = fs.existsSync(p);
  const auditId = configAudit().pre(p, 'himmelctl luna-config');
  let prior = null;
  let preKnown = true;
  if (existed) {
    try {
      prior = JSON.parse(fs.readFileSync(p, 'utf8'));
      if (prior === null || typeof prior !== 'object' || Array.isArray(prior)) { prior = null; preKnown = false; }
    } catch (_e) { prior = null; preKnown = false; }
    backupExisting(p);
  }

  const tmp = `${p}.tmp-${process.pid}`;
  let tmpRemovalRefused = false;
  try {
    try {
      fs.writeFileSync(tmp, JSON.stringify(doc, null, 2) + '\n', { flag: 'wx' });
    } catch (err) {
      if (err.code !== 'EEXIST') throw err;
      if (fs.lstatSync(tmp).isSymbolicLink()) {
        tmpRemovalRefused = true;
        throw new Error(`a symlink already exists at ${tmp} — refusing to write through it`);
      }
      fs.unlinkSync(tmp);
      fs.writeFileSync(tmp, JSON.stringify(doc, null, 2) + '\n', { flag: 'wx' });
    }
  } catch (err) {
    if (!tmpRemovalRefused) removeTempBestEffort(tmp);
    throw new Error(`luna-config: refusing to save ${p} — write to ${tmp} failed: ${err.message}`);
  }

  let written;
  try {
    written = JSON.parse(fs.readFileSync(tmp, 'utf8'));
  } catch (err) {
    removeTempBestEffort(tmp);
    throw new Error(`luna-config: internal error — just-written ${tmp} failed to parse: ${err.message}`);
  }
  const errors = validateConfig(written);
  if (errors.length > 0) {
    removeTempBestEffort(tmp);
    throw new Error(`luna-config: refusing to save ${p} — schema violation(s):\n  - ${errors.join('\n  - ')}`);
  }

  try {
    fs.renameSync(tmp, p);
  } catch (err) {
    removeTempBestEffort(tmp);
    throw new Error(`luna-config: refusing to save ${p} — rename from ${tmp} failed: ${err.message}`);
  }
  configAudit().post(auditId, p, existed ? 'write' : 'create', 'himmelctl luna-config');
  if (preKnown) recordSections(p, prior, doc, !existed);
}

module.exports = { load, inspect, inspectFull, sections, isProtectedPath, save,migrate, validateConfig, validateVm, unknownKeys, defaultConfig, configPath, CURRENT_VERSION };
