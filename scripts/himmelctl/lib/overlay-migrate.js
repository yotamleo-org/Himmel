'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const overlay = require('../../lib/unified-overlay.cjs');

const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);

function cacheDir(env) {
  return env.HIMMELCTL_CACHE_DIR || path.join(env.HOME || os.homedir(), '.claude', 'himmel');
}

const SOURCES = [
  {
    keys: ['overlays', 'lanes'],
    label: 'lanes.local.json',
    files: (env, root) => [path.join(cacheDir(env), 'lanes.local.json'), path.join(root, 'scripts', 'lanes', 'lanes.local.json')],
  },
  {
    keys: ['overlays', 'critics'],
    label: 'critics.local.json',
    files: (env, root) => [path.join(cacheDir(env), 'critics.local.json'), path.join(root, 'scripts', 'cr', 'critics.local.json')],
  },
  { keys: ['egress', 'firecrawl_base_url'], label: 'FIRECRAWL_BASE_URL', envName: 'FIRECRAWL_BASE_URL' },
  { keys: ['bridge', 'whisper', 'modelPath'], label: 'WHISPER_MODEL', envName: 'WHISPER_MODEL' },
];

const dig = (doc, keys) => keys.reduce((node, key) => (isObject(node) && Object.prototype.hasOwnProperty.call(node, key) ? node[key] : undefined), doc);

function readLegacy(source, env, root) {
  if (source.envName) {
    const text = (env[source.envName] || '').trim();
    return text === '' ? { value: undefined } : { value: text, from: `$${source.envName}` };
  }
  const file = source.files(env, root).find((f) => fs.existsSync(f));
  if (!file) return { value: undefined };
  let value;
  try {
    value = JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (e) {
    return { error: `${file}: not valid JSON (${e.message})` };
  }
  if (!isObject(value)) return { error: `${file}: must hold a JSON object` };
  if (Object.keys(value).length === 0) return { value: undefined };
  return { value, from: file };
}

function plan({ env = process.env, root, raw }) {
  const items = [];
  const conflicts = [];
  const errors = [];
  for (const source of SOURCES) {
    const dotted = source.keys.join('.');
    const legacy = readLegacy(source, env, root);
    if (legacy.error) {
      errors.push(legacy.error);
      continue;
    }
    if (legacy.value === undefined) continue;
    const current = dig(raw || {}, source.keys);
    const unset = current === undefined || (isObject(current) && Object.keys(current).length === 0);
    if (unset) items.push({ keys: source.keys, dotted, from: legacy.from, value: legacy.value, action: 'set' });
    else if (overlay.same(current, legacy.value)) items.push({ keys: source.keys, dotted, from: legacy.from, value: legacy.value, action: 'already' });
    else conflicts.push(`${dotted} in config.json differs from ${legacy.from}; keep one, then re-run`);
  }
  return { items, conflicts, errors };
}

module.exports = { plan, SOURCES };
