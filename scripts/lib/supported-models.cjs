#!/usr/bin/env node
'use strict';

const fs = require('node:fs');
const path = require('node:path');

const REPO_ROOT = path.resolve(__dirname, '..', '..');
const REPO_RELATIVE_PATH = 'scripts/models/supported-models.json';
const DEFAULT_LIST_PATH = path.join(REPO_ROOT, 'scripts', 'models', 'supported-models.json');
const DEFAULT_ALIASES_PATH = path.join(REPO_ROOT, 'scripts', 'lanes', 'routing-table.json');

const TOP_KEYS = new Set(['version', 'updated', 'family_defaults', 'models', 'bands', 'lines', 'family_patterns']);
const MODEL_KEYS = new Set(['id', 'family', 'line', 'version', 'status', 'lanes', 'provider_slugs', 'context_window', 'priced', 'rank']);
const BAND_KEYS = new Set(['name', 'from', 'efforts']);
const LINE_KEYS = new Set(['rank', 'provisional', 'why']);
const LINE_KEY_RE = /^[a-z][a-z0-9]*:[a-z0-9][a-z0-9-]*$/;
const EFFORTS = new Set(['low', 'medium', 'high', 'xhigh', 'max', 'persistent']);
const VERSION_RE = /^[0-9]{1,5}(?:\.[0-9]{1,5})?$/;
const DATE_RE = /^(\d{4})-(\d{2})-(\d{2})$/;

function isPlainObject(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v);
}

function isValidDate(s) {
  if (typeof s !== 'string') return false;
  const m = DATE_RE.exec(s);
  if (!m) return false;
  const y = Number(m[1]);
  const mo = Number(m[2]);
  const d = Number(m[3]);
  const dt = new Date(Date.UTC(y, mo - 1, d));
  return dt.getUTCFullYear() === y && dt.getUTCMonth() === mo - 1 && dt.getUTCDate() === d;
}

function parseVersionTuple(v) {
  if (v === null || v === undefined) return null;
  if (typeof v !== 'string' || !VERSION_RE.test(v)) return null;
  const parts = v.split('.');
  return [Number(parts[0]), parts.length > 1 ? Number(parts[1]) : 0];
}

function cmpVersion(a, b) {
  if (a[0] !== b[0]) return a[0] - b[0];
  return a[1] - b[1];
}

function verScore(v) {
  return v[0] * 1_000_000 + v[1];
}

function resolveListPath(opts) {
  if (opts && opts.file) return opts.file;
  if (process.env.SUPPORTED_MODELS_FILE) return process.env.SUPPORTED_MODELS_FILE;
  if (opts && opts.root) return path.join(opts.root, 'scripts', 'models', 'supported-models.json');
  return DEFAULT_LIST_PATH;
}

function resolveAliasesPath(opts) {
  if (opts && opts.aliasesFile) return { file: opts.aliasesFile, explicit: true };
  if (opts && opts.root) return { file: path.join(opts.root, 'scripts', 'lanes', 'routing-table.json'), explicit: false };
  return { file: DEFAULT_ALIASES_PATH, explicit: false };
}

function formatCaseC(given, targetPath, reason) {
  return `supported-models: refused: cannot verify ${given}: ${targetPath} ${reason}. Fix the list, or start the launching shell with SUPPORTED_MODEL_OK=1 to run it anyway.`;
}

function formatCaseA(given, nearestId) {
  return `supported-models: warning: ${given} is not a supported model. Nearest supported model: ${nearestId}.`;
}

function formatCaseB(given, family, currentIds) {
  return `supported-models: warning: ${given} is not a supported model (no supported model in family ${family || 'unknown'}). Supported current models: ${currentIds.join(', ')}. Add it to ${REPO_RELATIVE_PATH}.`;
}

const isRank = (v) => Number.isInteger(v) && v >= 0 && v <= 100;

function validBands(bands) {
  if (!Array.isArray(bands) || bands.length === 0) return false;
  const names = new Set();
  let last = -1;
  for (const band of bands) {
    if (!isPlainObject(band) || Object.keys(band).some((k) => !BAND_KEYS.has(k))) return false;
    if (typeof band.name !== 'string' || !band.name || names.has(band.name)) return false;
    names.add(band.name);
    if (!isRank(band.from) || band.from <= last) return false;
    last = band.from;
    if (!Array.isArray(band.efforts) || band.efforts.length === 0) return false;
    if (band.efforts.some((e) => !EFFORTS.has(e)) || new Set(band.efforts).size !== band.efforts.length) return false;
  }
  return true;
}

function validLines(lines) {
  if (!isPlainObject(lines)) return false;
  return Object.entries(lines).every(([key, line]) =>
    LINE_KEY_RE.test(key)
    && isPlainObject(line)
    && Object.keys(line).every((k) => LINE_KEYS.has(k))
    && (line.rank === null || isRank(line.rank))
    && ['provisional', 'why'].every((k) => line[k] === undefined || typeof line[k] === 'string'));
}

function validPatterns(patterns) {
  if (!Array.isArray(patterns)) return false;
  return patterns.every((p) => {
    if (!isPlainObject(p) || Object.keys(p).some((k) => k !== 're' && k !== 'family')) return false;
    if (typeof p.re !== 'string' || !p.re || typeof p.family !== 'string' || !p.family) return false;
    try {
      new RegExp(p.re);
    } catch {
      return false;
    }
    return true;
  });
}

function validateSchema(data) {
  if (!isPlainObject(data)) return 'is malformed';
  for (const k of Object.keys(data)) {
    if (!TOP_KEYS.has(k)) return 'is malformed';
  }
  if (data.version !== 1) return 'is malformed';
  if (!isValidDate(data.updated)) return 'is malformed';
  if (!isPlainObject(data.family_defaults)) return 'is malformed';
  if (!Array.isArray(data.models)) return 'is malformed';
  if (data.models.length === 0) return 'lists no models';
  if (data.bands !== undefined && !validBands(data.bands)) return 'is malformed';
  if (data.lines !== undefined && !validLines(data.lines)) return 'is malformed';
  if (data.family_patterns !== undefined && !validPatterns(data.family_patterns)) return 'is malformed';

  const seenIds = new Set();
  const seenSlugs = new Set();
  const modelsById = new Map();
  const familiesInModels = new Set();
  const lineCurrent = new Map();
  const lineEntries = new Map();

  for (const entry of data.models) {
    if (!isPlainObject(entry)) return 'is malformed';
    for (const k of Object.keys(entry)) {
      if (!MODEL_KEYS.has(k)) return 'is malformed';
    }
    if (typeof entry.id !== 'string' || !entry.id || /\s/.test(entry.id) || entry.id !== entry.id.toLowerCase()) {
      return 'is malformed';
    }
    if (seenIds.has(entry.id)) return 'is malformed';
    seenIds.add(entry.id);

    if (typeof entry.family !== 'string' || !entry.family) return 'is malformed';
    if (typeof entry.line !== 'string' || !entry.line) return 'is malformed';
    if (entry.version === null) {
      if (/^(?:claude-(?:haiku|sonnet|opus|fable)-\d|gpt-\d|gemini-\d)/.test(entry.id)) {
        return 'is malformed';
      }
    } else if (parseVersionTuple(entry.version) === null) {
      return 'is malformed';
    }
    if (entry.status !== 'current' && entry.status !== 'selectable') return 'is malformed';

    if (entry.lanes !== undefined) {
      if (!Array.isArray(entry.lanes) || entry.lanes.length === 0) return 'is malformed';
      const seenLanes = new Set();
      for (const l of entry.lanes) {
        if (typeof l !== 'string' || !l || seenLanes.has(l)) return 'is malformed';
        seenLanes.add(l);
      }
    }

    if (entry.provider_slugs !== undefined) {
      if (!isPlainObject(entry.provider_slugs)) return 'is malformed';
      for (const [backend, slug] of Object.entries(entry.provider_slugs)) {
        if (!backend || typeof slug !== 'string' || !slug) return 'is malformed';
        const normSlug = slug.toLowerCase();
        if (seenSlugs.has(normSlug)) return 'is malformed';
        seenSlugs.add(normSlug);
      }
    }

    if (entry.context_window !== undefined && !(Number.isInteger(entry.context_window) && entry.context_window > 0)) return 'is malformed';
    if (entry.priced !== undefined && typeof entry.priced !== 'boolean') return 'is malformed';
    if (entry.rank !== undefined && !isRank(entry.rank)) return 'is malformed';

    modelsById.set(entry.id, entry);
    familiesInModels.add(entry.family);
    if (!lineEntries.has(entry.line)) lineEntries.set(entry.line, []);
    lineEntries.get(entry.line).push(entry);

    if (entry.status === 'current') {
      if (lineCurrent.has(entry.line)) return 'is malformed';
      lineCurrent.set(entry.line, entry);
    }
  }

  for (const [line, entries] of lineEntries.entries()) {
    const cur = lineCurrent.get(line);
    if (!cur) continue;
    const curVer = parseVersionTuple(cur.version);
    if (!curVer) continue;
    for (const other of entries) {
      if (other === cur) continue;
      const otherVer = parseVersionTuple(other.version);
      if (otherVer && cmpVersion(otherVer, curVer) > 0) return 'is malformed';
    }
  }

  for (const [fam, targetId] of Object.entries(data.family_defaults)) {
    if (!fam || typeof targetId !== 'string' || !targetId) return 'is malformed';
    const target = modelsById.get(targetId);
    if (!target || target.status !== 'current' || target.family !== fam || target.lanes !== undefined) {
      return 'is malformed';
    }
  }
  for (const fam of familiesInModels) {
    if (!Object.prototype.hasOwnProperty.call(data.family_defaults, fam)) return 'is malformed';
  }

  return null;
}

function loadAliases(opts) {
  const { file, explicit } = resolveAliasesPath(opts);
  let raw;
  try {
    raw = fs.readFileSync(file, 'utf8');
  } catch (err) {
    if (!explicit && err && err.code === 'ENOENT') {
      return { ok: true, aliases: Object.create(null) };
    }
    return { ok: false, path: file, reason: 'cannot be read' };
  }
  let parsed;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return { ok: false, path: file, reason: 'is malformed' };
  }
  if (!isPlainObject(parsed)) return { ok: false, path: file, reason: 'is malformed' };
  if (parsed.alias === undefined) return { ok: true, aliases: Object.create(null) };
  if (!isPlainObject(parsed.alias)) return { ok: false, path: file, reason: 'is malformed' };
  const aliases = Object.create(null);
  for (const [k, v] of Object.entries(parsed.alias)) {
    if (typeof v === 'string' && v) aliases[k.toLowerCase()] = v.toLowerCase();
  }
  return { ok: true, aliases };
}

function readPreferredGpt(env = process.env) {
  const dir = env.HIMMEL_CONFIG_DIR || path.join(env.HOME || require('node:os').homedir(), '.himmel');
  try {
    const v = JSON.parse(fs.readFileSync(path.join(dir, 'config.json'), 'utf8'))?.models?.gpt;
    return typeof v === 'string' && v ? v : null;
  } catch {
    return null;
  }
}

function isCurrentGpt(modelsById, id) {
  const e = modelsById.get(id);
  return Boolean(e && e.family === 'gpt' && e.status === 'current');
}

function preferredGptModel(opts) {
  const want = readPreferredGpt();
  if (!want) return null;
  const loaded = loadSupportedModels(opts);
  return loaded.ok && isCurrentGpt(loaded.modelsById, want) ? want : null;
}

let warnedGpt = null;
function gptFamilyDefault(data, modelsById) {
  const shipped = data.family_defaults.gpt;
  const want = readPreferredGpt();
  if (!want) return shipped;
  if (isCurrentGpt(modelsById, want)) return want;
  if (warnedGpt !== want) {
    warnedGpt = want;
    process.stderr.write(`supported-models: models.gpt "${want}" in config.json is not a current gpt model; using ${shipped}\n`);
  }
  return shipped;
}

function loadSupportedModels(opts) {
  const listPath = resolveListPath(opts);
  let raw;
  try {
    raw = fs.readFileSync(listPath, 'utf8');
  } catch {
    return { ok: false, exitCode: 2, path: listPath, reason: 'cannot be read' };
  }
  let data;
  try {
    data = JSON.parse(raw);
  } catch {
    return { ok: false, exitCode: 2, path: listPath, reason: 'is malformed' };
  }
  const schemaErr = validateSchema(data);
  if (schemaErr) {
    return { ok: false, exitCode: 2, path: listPath, reason: schemaErr };
  }
  const aliasLoad = loadAliases(opts);
  if (!aliasLoad.ok) {
    return { ok: false, exitCode: 2, path: aliasLoad.path, reason: aliasLoad.reason };
  }
  const modelsById = new Map();
  for (const entry of data.models) {
    modelsById.set(entry.id, entry);
  }
  return { ok: true, path: listPath, data, modelsById, aliases: aliasLoad.aliases };
}

function isAllowedOnLane(entry, lane) {
  if (!entry.lanes) return true;
  if (!lane) return false;
  return entry.lanes.includes(lane);
}

function normalizeLane(lane) {
  if (typeof lane !== 'string') return '';
  return lane.trim().toLowerCase();
}

function parseCandidate(norm) {
  const stripped = norm.replace(/-\d{6,}$/, '');
  if (stripped.startsWith('claude-')) {
    const m = /^claude-([a-z][a-z0-9]*)(?:-(\d+)(?:-(\d+))?)?(?:-.*)?$/.exec(stripped);
    if (m) {
      const subfam = m[1];
      const version = m[2] !== undefined ? [Number(m[2]), m[3] !== undefined ? Number(m[3]) : 0] : null;
      return { family: subfam, line: `claude:${subfam}`, version };
    }
    return { family: 'claude', line: null, version: null };
  }

  const verMatch = /^([a-z][a-z0-9]*)-(\d+)(?:\.(\d+))?(?:-([a-z][a-z0-9]*))?(?:-.*)?$/.exec(stripped);
  if (verMatch) {
    const prefix = verMatch[1];
    const version = [Number(verMatch[2]), verMatch[3] !== undefined ? Number(verMatch[3]) : 0];
    const tier = verMatch[4] || null;
    return { family: prefix, line: tier ? `${prefix}:${tier}` : null, version };
  }

  const prefixMatch = /^([a-z][a-z0-9]*)(?:-([a-z][a-z0-9]*))?/.exec(stripped);
  if (prefixMatch) {
    const prefix = prefixMatch[1];
    const second = prefixMatch[2] || null;
    if (['haiku', 'sonnet', 'opus', 'fable'].includes(prefix)) {
      return { family: prefix, line: `claude:${prefix}`, version: null };
    }
    return { family: prefix, line: second ? `${prefix}:${second}` : null, version: null };
  }

  return { family: null, line: null, version: null };
}

function findNearestFromLoaded(loaded, norm, lane) {
  const { data, modelsById } = loaded;
  const cand = parseCandidate(norm);
  const allowed = data.models.filter((m) => isAllowedOnLane(m, lane));

  if (cand.line) {
    const stepA = allowed.find((m) => m.line === cand.line && m.status === 'current');
    if (stepA) return { id: stepA.id, family: cand.family };

    const sameLine = allowed.filter((m) => m.line === cand.line);
    if (sameLine.length > 0) {
      let best = null;
      let bestDist = Infinity;
      let bestVer = null;
      for (const m of sameLine) {
        const mv = parseVersionTuple(m.version);
        if (cand.version && mv) {
          const dist = Math.abs(verScore(mv) - verScore(cand.version));
          if (dist < bestDist || (dist === bestDist && bestVer && cmpVersion(mv, bestVer) > 0)) {
            best = m;
            bestDist = dist;
            bestVer = mv;
          }
        } else if (!best) {
          best = m;
          bestVer = mv;
        } else if (mv && (!bestVer || cmpVersion(mv, bestVer) > 0)) {
          best = m;
          bestVer = mv;
        }
      }
      if (best) return { id: best.id, family: cand.family };
    }
  }

  if (cand.family && Object.prototype.hasOwnProperty.call(data.family_defaults, cand.family)) {
    const defId = cand.family === 'gpt' ? gptFamilyDefault(data, modelsById) : data.family_defaults[cand.family];
    const defEntry = modelsById.get(defId);
    if (defEntry && isAllowedOnLane(defEntry, lane)) {
      return { id: defEntry.id, family: cand.family };
    }
  }

  return { id: null, family: cand.family };
}

function matchModel(loaded, rawModel, lane) {
  let norm = rawModel.trim().toLowerCase();
  norm = norm.replace(/\[[^\]]*\]$/, '');

  for (const entry of loaded.data.models) {
    if (!entry.provider_slugs) continue;
    for (const slug of Object.values(entry.provider_slugs)) {
      if (slug.toLowerCase() === norm) {
        if (isAllowedOnLane(entry, lane)) {
          return { matched: true, entry, norm };
        }
        const slashIdx = norm.lastIndexOf('/');
        let base = slashIdx !== -1 ? norm.slice(slashIdx + 1) : norm;
        if (base.startsWith('claude-')) base = base.replace(/\./g, '-');
        return { matched: false, entry: null, norm: base };
      }
    }
  }

  const slashIdx = norm.lastIndexOf('/');
  if (slashIdx !== -1) norm = norm.slice(slashIdx + 1);
  if (norm.startsWith('claude-')) norm = norm.replace(/\./g, '-');

  const resolvedId = loaded.aliases[norm] || norm;
  const entry = loaded.modelsById.get(resolvedId);
  if (entry && isAllowedOnLane(entry, lane)) {
    return { matched: true, entry, norm };
  }
  return { matched: false, entry: null, norm };
}

function check(rawModel, opts) {
  const given = typeof rawModel === 'string' ? rawModel.trim() : '';
  if (given === '') {
    return { ok: true, empty: true, id: null, exitCode: 0 };
  }
  const loaded = loadSupportedModels(opts);
  if (!loaded.ok) {
    return {
      ok: false,
      code: 'unreadable',
      exitCode: 2,
      path: loaded.path,
      reason: loaded.reason,
      message: formatCaseC(given, loaded.path, loaded.reason),
    };
  }
  const lane = normalizeLane(opts && opts.lane);
  const res = matchModel(loaded, given, lane);
  if (res.matched) {
    return { ok: true, id: res.entry.id, entry: res.entry, exitCode: 0 };
  }
  const near = findNearestFromLoaded(loaded, res.norm, lane);
  if (near.id) {
    return {
      ok: false,
      code: 'unsupported',
      exitCode: 3,
      nearest: near.id,
      family: near.family,
      message: formatCaseA(given, near.id),
    };
  }
  const currentForLane = loaded.data.models
    .filter((m) => m.status === 'current' && isAllowedOnLane(m, lane))
    .map((m) => m.id);
  const currentIds = currentForLane.length > 0
    ? currentForLane
    : loaded.data.models.filter((m) => m.status === 'current').map((m) => m.id);
  return {
    ok: false,
    code: 'unsupported',
    exitCode: 3,
    nearest: null,
    family: near.family,
    message: formatCaseB(given, near.family, currentIds),
  };
}

function list(opts) {
  const loaded = loadSupportedModels(opts);
  if (!loaded.ok) {
    return {
      ok: false,
      exitCode: 2,
      path: loaded.path,
      reason: loaded.reason,
      message: formatCaseC('list', loaded.path, loaded.reason),
    };
  }
  const currentOnly = Boolean(opts && opts.current);
  const lane = normalizeLane(opts && opts.lane);
  const family = opts && typeof opts.family === 'string' ? opts.family.trim().toLowerCase() : '';
  const hasLaneFilter = Boolean(opts && opts.lane !== undefined && opts.lane !== null && String(opts.lane).trim() !== '');
  const models = loaded.data.models.filter((m) => {
    if (currentOnly && m.status !== 'current') return false;
    if (family && m.family !== family) return false;
    if (hasLaneFilter && !isAllowedOnLane(m, lane)) return false;
    return true;
  });
  return { ok: true, exitCode: 0, models, ids: models.map((m) => m.id) };
}

function nearest(rawModel, opts) {
  const given = typeof rawModel === 'string' ? rawModel.trim() : '';
  if (given === '') {
    return { ok: true, id: null, family: null, exitCode: 0 };
  }
  const loaded = loadSupportedModels(opts);
  if (!loaded.ok) {
    return {
      ok: false,
      exitCode: 2,
      path: loaded.path,
      reason: loaded.reason,
      message: formatCaseC(given, loaded.path, loaded.reason),
    };
  }
  const lane = normalizeLane(opts && opts.lane);
  const res = matchModel(loaded, given, lane);
  if (res.matched) {
    return { ok: true, id: res.entry.id, family: res.entry.family, exitCode: 0 };
  }
  const near = findNearestFromLoaded(loaded, res.norm, lane);
  return { ok: true, id: near.id, family: near.family, exitCode: near.id ? 0 : 1 };
}

function resolveModel(rawModel, opts) {
  return check(rawModel, opts);
}

function formatBypassNotice(given, detail) {
  return `supported-models: off (SUPPORTED_MODEL_OK=1): ${given} bypassed (${detail})`;
}

function parseCliArgs(argv) {
  const cmd = argv[0];
  const opts = {};
  let hasModel = false;
  for (let i = 1; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--model') {
      if (i + 1 >= argv.length) return { error: 'missing value for --model' };
      opts.model = argv[++i];
      hasModel = true;
    } else if (arg === '--lane') {
      if (i + 1 >= argv.length) return { error: 'missing value for --lane' };
      opts.lane = argv[++i];
    } else if (arg === '--family') {
      if (i + 1 >= argv.length) return { error: 'missing value for --family' };
      opts.family = argv[++i];
    } else if (arg === '--file') {
      if (i + 1 >= argv.length) return { error: 'missing value for --file' };
      opts.file = argv[++i];
    } else if (arg === '--aliases') {
      if (i + 1 >= argv.length) return { error: 'missing value for --aliases' };
      opts.aliasesFile = argv[++i];
    } else if (arg === '--current') {
      opts.current = true;
    } else {
      return { error: `unknown argument: ${arg}` };
    }
  }
  return { cmd, opts, hasModel };
}

function usage() {
  process.stderr.write(
    'usage: supported-models.cjs check --model <model> [--lane <lane>] | list [--current] [--lane <lane>] [--family <family>] | nearest --model <model> [--lane <lane>] | resolve --model <model> [--lane <lane>] | path\n',
  );
  process.exit(2);
}

function runCli(argv) {
  const parsed = parseCliArgs(argv);
  if (parsed.error || !parsed.cmd) usage();
  const { cmd, opts, hasModel } = parsed;

  if (cmd === 'path') {
    process.stdout.write(`${REPO_RELATIVE_PATH}\n`);
    process.exit(0);
  }
  if (cmd === 'check') {
    if (!hasModel) usage();
    const res = check(opts.model, opts);
    if (!res.ok) {
      process.stderr.write(`${res.message}\n`);
      process.exit(res.code === 'unsupported' ? 0 : res.exitCode);
    }
    process.exit(0);
  }
  if (cmd === 'resolve') {
    if (!hasModel) usage();
    const res = resolveModel(opts.model, opts);
    if (!res.ok) {
      process.stderr.write(`${res.message}\n`);
      process.exit(res.exitCode);
    }
    if (res.id) process.stdout.write(`${res.id}\n`);
    process.exit(0);
  }
  if (cmd === 'nearest') {
    if (!hasModel) usage();
    const res = nearest(opts.model, opts);
    if (!res.ok) {
      process.stderr.write(`${res.message}\n`);
      process.exit(res.exitCode);
    }
    if (res.id) process.stdout.write(`${res.id}\n`);
    process.exit(res.exitCode);
  }
  if (cmd === 'list') {
    const res = list(opts);
    if (!res.ok) {
      process.stderr.write(`${res.message}\n`);
      process.exit(res.exitCode);
    }
    if (res.ids.length > 0) process.stdout.write(`${res.ids.join('\n')}\n`);
    process.exit(0);
  }
  usage();
}

if (require.main === module) {
  runCli(process.argv.slice(2));
}

module.exports = {
  REPO_RELATIVE_PATH,
  resolveListPath,
  loadSupportedModels,
  validateSchema,
  preferredGptModel,
  check,
  list,
  nearest,
  resolveModel,
  formatBypassNotice,
};
