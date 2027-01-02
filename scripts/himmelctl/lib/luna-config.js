'use strict';

const childProcess = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const provLib = require('./provenance.js');
const configAudit = () => require('../../lib/config-audit.cjs');
const settingsHistory = require('./settings-history.js');

const CURRENT_VERSION = 1;

function configReadPath() {
  if (process.env.HIMMEL_LUNA_CONFIG_PATH) return process.env.HIMMEL_LUNA_CONFIG_PATH;
  return require('../../lib/policy-home.cjs').policyConfigPath();
}

function realDir(dir) {
  try { return fs.realpathSync(dir); } catch (_) { return path.resolve(dir); }
}

function homeMoved(file, home) {
  return Object.assign(new Error(`luna-config: ${file} is not handed out for writing to ${process.argv[1] || 'an inline script'}: `
    + `HOME (${home}) is not the account home; set HIMMEL_LUNA_CONFIG_PATH to the file you mean`), { code: 'EHOMEMOVED' });
}

function configPath() {
  const file = configReadPath();
  const home = process.env.HOME;
  const moved = !process.env.HIMMEL_LUNA_CONFIG_PATH && home && realDir(home) !== realDir(path.dirname(path.dirname(file)));
  if (moved) throw homeMoved(file, home);
  return file;
}

let sectionCache = null;

function sections() {
  if (!sectionCache) sectionCache = JSON.parse(fs.readFileSync(path.join(__dirname, 'config-keys.json'), 'utf8')).sections;
  return sectionCache;
}

function isProtectedKeys(keys) {
  return !sections().some((e) => e.protected === false && e.path.split('.').every((part, i) => keys[i] === part));
}

const isProtectedPath = (dotted) => isProtectedKeys(dotted.split('.'));

const routedModels = new Map();

function routedModel(kind) {
  const script = process.env.LUNA_CONFIG_ROUTE_MJS || path.join(__dirname, '..', '..', 'lanes', 'route.mjs');
  const key = `${script}\n${kind}`;
  if (routedModels.has(key)) return routedModels.get(key);
  let model = null;
  try {
    const out = childProcess.execFileSync(process.execPath, [script, 'ask', '--kind', kind, '--no-lanes'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
    model = JSON.parse(out).model;
  } catch (_) {
    model = null;
  }
  if (typeof model !== 'string' || model === '') throw new Error(`luna-config: route.mjs gave no model for kind ${kind}; no default cadence model is written`);
  routedModels.set(key, model);
  return model;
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
        models: { harvest: routedModel('pipeline-harvest'), synthesize: routedModel('pipeline-synthesize'), health: routedModel('pipeline-health') },
      },
      phi: { declared: false },
    },
    bridge: {
      enabled: false,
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

const VM_POOL_NAME_RE = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;

const PLACE_KINDS = ['local-vm', 'ssh', 'google', 'boat', 'instabox'];
const placeText = (v) => typeof v === 'string' && v !== '' && !/[\x00-\x1f\x7f]/.test(v);
const placePlain = (v) => placeText(v) && !v.startsWith('-');
const placeCount = (v) => Number.isInteger(v) && v >= 1;
const placeName = (v) => typeof v === 'string' && /^[A-Za-z0-9][A-Za-z0-9_-]*$/.test(v);
const placeNever = (v) => Array.isArray(v) && v.every((s) => s === 'unpublished' || s === 'internal');
const PLACE_COMMON = { atOnce: placeCount, startsPerDay: placeCount };
const PLACE_FIELDS = {
  boat: { never: placeNever, snapshot: placeName },
  ssh: {
    ssh: (v) => placePlain(v) && !/\s/.test(v),
    port: (v) => placeCount(v) && v <= 65535,
    identity: placePlain,
    t3EnvironmentId: (v) => typeof v === 'string' && /^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$/.test(v),
  },
  instabox: {
    never: placeNever,
    maxCredit: (v) => typeof v === 'number' && Number.isFinite(v) && v > 0,
    org: placeName,
    snapshot: placeName,
    policyDir: (v) => placeText(v) && v.startsWith('/'),
    repository: (v) => typeof v === 'string' && /^https:\/\/github\.com\/[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(v) && !v.endsWith('.git'),
  },
};
const PLACE_REQUIRED = { ssh: ['ssh'], instabox: ['org', 'repository', 'policyDir', 'atOnce', 'startsPerDay'] };

function validatePlaces(places) {
  if (places === undefined) return [];
  if (!Array.isArray(places)) return ['vm.places: must be a list'];
  const errors = [];
  const seen = new Set();
  places.forEach((e, i) => {
    const at = `vm.places[${i}]`;
    if (!isPlainObject(e)) { errors.push(`${at}: must be an object`); return; }
    if (!PLACE_KINDS.includes(e.kind)) { errors.push(`${at}.kind: must be one of [${PLACE_KINDS.join(', ')}] (got ${JSON.stringify(e.kind)})`); return; }
    if (seen.has(e.kind)) errors.push(`${at}.kind: ${e.kind} is listed twice`);
    seen.add(e.kind);
    const rules = { ...PLACE_COMMON, ...PLACE_FIELDS[e.kind] };
    for (const k of PLACE_REQUIRED[e.kind] || []) if (!Object.prototype.hasOwnProperty.call(e, k)) errors.push(`${at}.${k}: is required for ${e.kind}`);
    for (const [k, v] of Object.entries(e)) {
      if (k === 'kind') continue;
      if (!Object.prototype.hasOwnProperty.call(rules, k)) errors.push(`${at}.${k}: unknown field for ${e.kind}`);
      else if (!rules[k](v)) errors.push(`${at}.${k}: is not valid (got ${JSON.stringify(v)})`);
    }
  });
  return errors;
}

function validateRentedMac(mac, errors) {
  if (mac === undefined) return;
  if (!isPlainObject(mac)) {
    errors.push('vm.rentedMac: must be an object');
    return;
  }
  if (!placeName(mac.snapshot)) errors.push(`vm.rentedMac.snapshot: must be a plain name (got ${JSON.stringify(mac.snapshot)})`);
  if (!placeCount(mac.minutesPerDay)) errors.push(`vm.rentedMac.minutesPerDay: must be a positive integer (got ${JSON.stringify(mac.minutesPerDay)})`);
}

function validateVmPool(pool, errors) {
  if (pool === undefined) return;
  if (!isPlainObject(pool)) {
    errors.push('vm.pool: must be an object');
    return;
  }
  for (const k of ['source', 'snapshot', 'prefix']) {
    if (Object.prototype.hasOwnProperty.call(pool, k) && !(typeof pool[k] === 'string' && VM_POOL_NAME_RE.test(pool[k]))) {
      errors.push(`vm.pool.${k}: must be a plain name of letters, digits, . _ - (got ${JSON.stringify(pool[k])})`);
    }
  }
  if (Object.prototype.hasOwnProperty.call(pool, 'max') && !(Number.isInteger(pool.max) && pool.max >= 1)) {
    errors.push(`vm.pool.max: must be a positive integer (got ${JSON.stringify(pool.max)})`);
  }
}

function validateVmRegistry(registry, errors) {
  if (registry === undefined) return;
  if (!isPlainObject(registry)) {
    errors.push('vm.registry: must be an object');
    return;
  }
  for (const [name, e] of Object.entries(registry)) {
    if (!isPlainObject(e) || typeof e.os !== 'string' || e.os.trim() === '' || !Number.isInteger(e.ssh_port) || e.ssh_port < 1 || e.ssh_port > 65535) {
      errors.push(`vm.registry.${name}: must be an object with a non-empty os and an integer ssh_port 1..65535`);
    }
  }
}

function validateVmRemote(remote, errors) {
  const r = isPlainObject(remote) ? remote : {};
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
}

function validateVm(vm) {
  if (vm === undefined) return [];
  if (!isPlainObject(vm)) return ['vm: must be an object'];
  const mode = Object.prototype.hasOwnProperty.call(vm, 'mode') ? vm.mode : 'local';
  if (!VM_MODES.includes(mode)) return [`vm.mode: must be one of [${VM_MODES.join(', ')}] (got ${JSON.stringify(mode)})`];
  const errors = validatePlaces(vm.places);
  validateVmPool(vm.pool, errors);
  validateVmRegistry(vm.registry, errors);
  validateRentedMac(vm.rentedMac, errors);
  if (mode === 'remote') validateVmRemote(vm.remote, errors);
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
    vm: { type: 'vm', optional: true, fields: { mode: { type: 'enum' }, pool: { type: 'object', fields: { source: { type: 'string' }, snapshot: { type: 'string' }, prefix: { type: 'string' }, max: { type: 'int' } } }, registry: RECORD, places: { type: 'free' }, rentedMac: { type: 'object', fields: { snapshot: { type: 'string' }, minutesPerDay: { type: 'int' } } }, remote: { type: 'object', fields: { ssh: { type: 'string' }, port: { type: 'int' }, identity: { type: 'string' } } } } },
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
        envPath: { type: 'string', optional: true },
        whisper: {
          type: 'object',
          optional: true,
          fields: {
            cli: { type: 'stringOrNull', optional: true },
            model: { type: 'string', optional: true },
            modelPath: { type: 'string', optional: true, soft: true },
          },
        },
      },
    },
    jira: section(optionalObject({ sectorAreas: STRINGS, sectorField: STRING })),
    station: section(optionalObject({ heal: { type: 'enum', values: ['on', 'off'] } })),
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
      specSignerPolicy: { type: 'enum', values: ['chief-default', 'explicit-only', 'always-operator'] },
    }, { upperScalars: true })),
    features: section(REGISTRY),
    t3: section(optionalObject({ instance_allowlist: STRINGS, instance_narrow: STRINGS }, { open: true })),
    egress: section(optionalObject({ google_private_corpora_ok: BOOLEAN, openrouter_salus_blocked: { type: 'salusBlocklist' }, firecrawl_base_url: { type: 'httpsUrl' }, x_api_posts_per_month: { type: 'int', min: 1, max: 10000 } })),
    graphify: section(optionalObject({
      salus_ollama_cloud_ok: BOOLEAN,
      semantic_api_ok: BOOLEAN,
      choices: { type: 'graphChoices' },
    })),
    telegram: section(RECORD),
    keys: section(optionalObject({ store: { type: 'enum', values: ['keyring', '1password', 'bitwarden'] }, organization: STRING, region: { type: 'enum', values: ['com', 'eu'] } })),
    api_lane: section(optionalObject({ judge_subscription_fallback_ok: BOOLEAN })),
    models: section(optionalObject({ gpt: STRING })),
    lane_grants: section({ type: 'map', values: STRINGS }),
    lane_grants_origin: section(STRING),
    lane_grants_hosts: section(RECORD),
  },
};

const FREE = { type: 'free' };

function pathSpec(keys) {
  let node = SCHEMA;
  for (const key of keys) {
    if (!key || key === '__proto__') return null;
    if (node.type === 'object' || node.type === 'vm') {
      if (Object.prototype.hasOwnProperty.call(node.fields, key)) node = node.fields[key];
      else if (node.upperScalars && /^[A-Z][A-Z0-9_]*$/.test(key)) node = { type: 'string' };
      else if (node.open) node = FREE;
      else return null;
    } else if (node.type === 'map') node = node.values;
    else if (node.type === 'record' || node.type === 'graphChoices' || node.type === 'free') node = FREE;
    else if (node.type !== 'registry') return null;
  }
  return node;
}

function isPlainObject(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v);
}

const CUT_PAIR = (v) => Array.isArray(v) && v.length === 2 && v.every((c) => typeof c === 'string' && TIME_RE.test(c)) && v[0] < v[1];

function isHttpsUrl(value) {
  try { return typeof value === 'string' && new URL(value).protocol === 'https:'; } catch (_) { return false; }
}

const RULES = {
  stringArray: [(v) => Array.isArray(v) && v.every((s) => typeof s === 'string'), 'must be an array of strings'],
  salusBlocklist: [(v) => Array.isArray(v) && v.every(require('../../lib/salus-blocklist-entry.cjs').isBlocklistEntry), 'must be an array of vendor or vendor/model names'],
  int: [(v, s) => Number.isInteger(v) && v >= s.min && v <= s.max, 'must be a whole number in range'],
  cuts: [CUT_PAIR, 'must be two "HH:MM" times, the first earlier'],
  hours: [(v) => typeof v === 'number' && v > 0 && v <= 24, 'must be hours above 0 and up to 24'],
  httpsUrl: [isHttpsUrl, 'must be an https URL'],
  taintScope: [(v) => v === 'off' || v === 'all' || RULES.stringArray[0](v), 'must be "off", "all" or an array of projects'],
  record: [(v) => isPlainObject(v), 'must be an object'],
};

function checkLeafNode(value, spec, label, errors) {
  switch (spec.type) {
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
    default:
      checkLeafNode(value, spec, label, errors);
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

function remember(result) {
  snapshots.set(result.doc, JSON.stringify(result.doc));
  return result;
}

function inspectFull() {
  const p = configReadPath();
  if (!fs.existsSync(p)) {
    return remember({ file: p, doc: defaultConfig(), raw: null, existed: false, filled: [], unknown: [], errors: [], invalid: [] });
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

  return remember({ file: p, doc: filledDoc, raw: doc, existed: true, filled, ...assess(filledDoc) });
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

const snapshots = new WeakMap();
const clone = (value) => JSON.parse(JSON.stringify(value));
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const own = (object, key) => Object.prototype.hasOwnProperty.call(object, key);

function leafKeys(before, after, keys, out) {
  const wasObject = isPlainObject(before);
  const isObject = isPlainObject(after);
  if (!wasObject && !isObject) {
    if (!same(before, after)) out.push(keys);
    return out;
  }
  const a = wasObject ? before : {};
  const b = isObject ? after : {};
  const start = out.length;
  for (const key of new Set([...Object.keys(a), ...Object.keys(b)])) {
    leafKeys(own(a, key) ? a[key] : undefined, own(b, key) ? b[key] : undefined, [...keys, key], out);
  }
  const retyped = (!wasObject && before !== undefined) || (!isObject && after !== undefined);
  if (retyped || (out.length === start && wasObject !== isObject)) out.push(keys);
  return out;
}

function changedLeaves(before, after) {
  return leafKeys(before, after, [], []).map((keys) => keys.join('.'));
}

function applyDelta(target, before, after) {
  for (const key of new Set([...Object.keys(before), ...Object.keys(after)])) {
    if (!own(after, key)) { delete target[key]; continue; }
    const had = own(before, key);
    if (had && same(before[key], after[key])) continue;
    if (had && isPlainObject(before[key]) && isPlainObject(after[key])) {
      if (!own(target, key) || !isPlainObject(target[key])) target[key] = {};
      applyDelta(target[key], before[key], after[key]);
    } else {
      target[key] = clone(after[key]);
    }
  }
  return target;
}

const effective = (raw, p) => (raw === null ? defaultConfig() : fillDefaults(migrate(raw, p)).doc);

function hasUnsafeInteger(text) {
  const bare = text.replace(/"(?:\\.|[^"\\])*"/g, '""');
  const limit = 2n ** 53n;
  return (bare.match(/-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/g) || [])
    .some((n) => /^-?\d+$/.test(n) && (BigInt(n) > limit || BigInt(n) < -limit));
}

function readRaw(p) {
  if (!fs.existsSync(p)) return null;
  const text = fs.readFileSync(p, 'utf8');
  let raw;
  try {
    raw = JSON.parse(text);
  } catch (err) {
    throw new Error(`luna-config: refusing to save ${p} — it holds malformed JSON: ${err.message}`);
  }
  if (hasUnsafeInteger(text)) {
    throw new Error(`luna-config: refusing to save ${p} — it holds an integer beyond 2^53, which a rewrite would change; hand-edit that value first`);
  }
  return raw;
}

function invalidConfig(message) {
  return Object.assign(new Error(message), { code: 'EINVALID_CONFIG' });
}

function validateChange(p, before, after, changed, quiet) {
  const touched = (at) => changed.some((leaf) => leaf === at || leaf.startsWith(`${at}.`) || at.startsWith(`${leaf}.`));
  const errors = [];
  const soft = [];
  checkNode(before, SCHEMA, '$', errors, [], soft);
  const standing = new Set([...errors, ...soft]);
  const next = { errors: [], unknown: [], soft: [] };
  checkNode(after, SCHEMA, '$', next.errors, next.unknown, next.soft);
  const structural = [...next.errors, ...next.soft];
  const registry = registryInvalid(after);
  const refused = [
    ...structural.filter((m) => !standing.has(m) || touched(asInvalid(m).path)).map(asInvalid),
    ...registry.filter((entry) => touched(entry.path)),
  ];
  if (refused.length > 0) {
    const lines = refused.map((e) => `${e.path}: ${e.reason}`);
    throw invalidConfig(`luna-config: refusing to save ${p} — schema violation(s):\n  - ${lines.join('\n  - ')}`);
  }
  const untouched = [...structural.map(asInvalid), ...registry].map((e) => e.path);
  if (untouched.length > 0 && !quiet) {
    console.error(`luna-config: WARN: ${p} holds invalid entries this write does not touch: ${untouched.join(', ')}`);
  }
}

function writeAtomic(p, doc, existed, beforeRename = () => {}) {
  const tmp = `${p}.tmp-${process.pid}`;
  const text = JSON.stringify(doc, null, 2) + '\n';
  let tmpRemovalRefused = false;
  try {
    try {
      fs.writeFileSync(tmp, text, { flag: 'wx', mode: 0o600 });
    } catch (err) {
      if (err.code !== 'EEXIST') throw err;
      if (fs.lstatSync(tmp).isSymbolicLink()) {
        tmpRemovalRefused = true;
        throw new Error(`a symlink already exists at ${tmp} — refusing to write through it`);
      }
      fs.unlinkSync(tmp);
      fs.writeFileSync(tmp, text, { flag: 'wx', mode: 0o600 });
    }
    if (existed) fs.chmodSync(tmp, fs.statSync(p).mode & 0o777);
  } catch (err) {
    if (!tmpRemovalRefused) removeTempBestEffort(tmp);
    throw new Error(`luna-config: refusing to save ${p} — write to ${tmp} failed: ${err.message}`);
  }
  beforeRename(tmp);
  try {
    fs.renameSync(tmp, p);
  } catch (err) {
    removeTempBestEffort(tmp);
    throw new Error(`luna-config: refusing to save ${p} — rename from ${tmp} failed: ${err.message}`);
  }
}

function plan(p, mutator, quiet) {
  const raw = readRaw(p);
  const existed = raw !== null;
  const prior = existed ? clone(raw) : null;
  const before = effective(raw === null ? null : clone(raw), p);
  const start = existed ? raw : defaultConfig();
  const next = mutator(start, { existed }) || start;
  if (existed && same(prior, next)) return { existed, prior, next, keys: null };

  const after = effective(clone(next), p);
  const keys = leafKeys(before, after, [], []);
  validateChange(p, before, after, keys.map((k) => k.join('.')), quiet);
  return { existed, prior, next, keys, before, after };
}

function preview(mutator, { file = configReadPath() } = {}) {
  const { keys } = plan(file, mutator, true);
  return { changed: (keys || []).map((k) => k.join('.')) };
}

const valueAt = (doc, keys) => keys.reduce((node, key) => (isPlainObject(node) && own(node, key) ? node[key] : undefined), doc);

function writeLocked(p, mutator, script) {
  const { existed, prior, next, keys, before, after } = plan(p, mutator, false);
  if (!keys) return { changed: [], backupId: '', audited: true };

  const guarded = keys.filter(isProtectedKeys).map((k) => k.join('.'));
  if (guarded.length > 0) {
    const gate = require('./operator-gate.js').check({ requireTty: false });
    if (!gate.ok) throw Object.assign(new Error(`luna-config: ${guarded.join(', ')} is operator-only: ${gate.reasons.join('; ')}`), { code: 'EOPERATOR' });
  }

  let backupId = '';
  try {
    if (path.basename(p) === 'config.json') backupId = configAudit().preStrict(p, script);
  } catch (err) {
    if (guarded.length > 0) throw new Error(`luna-config: refusing to save ${p} — no backup: ${err.message}`);
    console.error(`luna-config: WARN: writing ${p} without an audit backup: ${err.message}`);
  }
  if (existed) backupExisting(p);
  const action = existed ? 'write' : 'create';
  let recorded = '';
  writeAtomic(p, next, existed, (tmp) => { if (path.basename(p) === 'config.json') recorded = configAudit().stagedStrict(backupId, p, tmp, action, script); });

  let audited = false;
  if (backupId) {
    const row = configAudit().postStrict(p, script, backupId, action, recorded);
    audited = row.ok;
    if (!row.ok) {
      const level = guarded.length > 0 ? 'ERROR' : 'WARN';
      console.error(`luna-config: ${level} committed but unaudited, backup ${backupId}: ${row.reason}`);
    }
  }
  if (!existed || isPlainObject(prior)) recordSections(p, prior, next, !existed);
  settingsHistory.record(keys.map((k) => ({
    name: k.join('.'), layer: 'config', keys: k, wasDefault: valueAt(prior, k) === undefined, from: valueAt(before, k), to: valueAt(after, k),
  })), path.dirname(path.resolve(p)));
  return { changed: keys.map((k) => k.join('.')), backupId, audited };
}

function update(mutator, { reason = 'himmelctl luna-config', file = configPath() } = {}) {
  const p = file;
  fs.mkdirSync(path.dirname(p), { recursive: true, mode: 0o700 });
  try {
    configAudit().lock(p);
  } catch (err) {
    throw new Error(`luna-config: refusing to save ${p} — ${err.message}`);
  }
  try {
    return writeLocked(p, mutator, reason);
  } finally {
    try {
      configAudit().unlock(p);
    } catch (err) {
      console.error(`luna-config: WARN: ${err.message}`);
    }
  }
}

function save(doc, { fill = false } = {}) {
  const snapshot = snapshots.get(doc);
  const result = update((raw, { existed }) => {
    if (!existed) return clone(doc);
    let base = snapshot && JSON.parse(snapshot);
    if (!base) {
      console.error('luna-config: WARN: save() of a document that was not loaded; writing its difference from the file');
      base = fillDefaults(raw).doc;
    }
    const next = applyDelta(raw, base, clone(doc));
    return fill ? fillDefaults(next).doc : next;
  });
  snapshots.set(doc, JSON.stringify(doc));
  return result;
}

const dig = (doc, keys) => keys.reduce((node, key) => (isPlainObject(node) && Object.prototype.hasOwnProperty.call(node, key) ? node[key] : undefined), doc);

function setLeaf(doc, keys, value) {
  let node = doc;
  keys.slice(0, -1).forEach((key, i) => {
    if (!Object.prototype.hasOwnProperty.call(node, key) || node[key] === null) node[key] = {};
    if (!isPlainObject(node[key])) throw Object.assign(new Error(`${keys.slice(0, i + 1).join('.')} is not an object in config.json`), { code: 'EINVALID_CONFIG' });
    node = node[key];
  });
  node[keys[keys.length - 1]] = value;
}

function dropLeaf(doc, keys) {
  const parent = dig(doc, keys.slice(0, -1));
  if (isPlainObject(parent)) delete parent[keys[keys.length - 1]];
}

module.exports = {
  dig, setLeaf, dropLeaf,
  load, inspect, inspectFull, sections, isProtectedPath, pathSpec, preview, update, save, changedLeaves, migrate,
  validateConfig, validateVm, unknownKeys, defaultConfig, configPath, configReadPath, CURRENT_VERSION,
};
