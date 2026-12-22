'use strict';

const fs = require('node:fs');

function configFile(env = process.env) {
  if (env.HIMMEL_LUNA_CONFIG_PATH) return env.HIMMEL_LUNA_CONFIG_PATH;
  return require('./policy-home.cjs').policyConfigPath();
}

function readDoc(env = process.env) {
  const file = configFile(env);
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (err) {
    if (err.code === 'ENOENT') return null;
    throw Object.assign(new Error(`${file}: cannot be read (${err.code || err.message})`), { code: 'EUNIFIED' });
  }
  try {
    return JSON.parse(text);
  } catch (err) {
    throw Object.assign(new Error(`${file}: config.json is not valid JSON (${err.message})`), { code: 'EUNIFIED' });
  }
}

function unifiedLeaf(dotted, env = process.env) {
  let node = readDoc(env);
  for (const key of dotted.split('.')) {
    if (node === null || typeof node !== 'object' || !Object.prototype.hasOwnProperty.call(node, key)) return undefined;
    node = node[key];
  }
  return node;
}

function unifiedOverlay(name, env = process.env) {
  const v = unifiedLeaf(`overlays.${name}`, env);
  if (v === undefined || v === null) return undefined;
  if (typeof v !== 'object' || Array.isArray(v)) {
    throw Object.assign(new Error(`overlays.${name} in ${configFile(env)} must be an object`), { code: 'EUNIFIED' });
  }
  return Object.keys(v).length === 0 ? undefined : v;
}

function canon(v) {
  if (Array.isArray(v)) return v.map(canon);
  if (v !== null && typeof v === 'object') {
    return Object.fromEntries(Object.keys(v).sort().map((k) => [k, canon(v[k])]));
  }
  return v;
}

const same = (a, b) => JSON.stringify(canon(a)) === JSON.stringify(canon(b));

function pick({ unified, legacy, label }) {
  if (unified !== undefined && legacy !== undefined) {
    if (legacy !== null && typeof legacy === 'object' && !Array.isArray(legacy) && Object.keys(legacy).length === 0) return { value: unified, from: 'unified' };
    if (!same(unified, legacy)) {
      throw Object.assign(new Error(`conflict: ${label} hold different values — keep one (himmelctl config migrate --apply moves the legacy one)`), { code: 'ECONFLICT' });
    }
    return { value: unified, from: 'unified' };
  }
  if (unified !== undefined) return { value: unified, from: 'unified' };
  if (legacy !== undefined) return { value: legacy, from: 'legacy' };
  return { value: undefined, from: null };
}

module.exports = { configFile, readDoc, unifiedLeaf, unifiedOverlay, pick, same };
