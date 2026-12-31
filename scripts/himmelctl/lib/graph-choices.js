#!/usr/bin/env node
// graph-choices.js role|route [--state]|listed <abs>: reads graphify.choices in ~/.himmel/config.json for the
// egress fence (scripts/guardrails/graphify-fence.sh). Seams: HIMMEL_CONFIG_DIR, HIMMEL_CONFIG_AUDIT_DIR, GRAPHMAP_BAT_DIR.
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');

function homeDir() { return process.env.HOME || os.homedir(); }
function stationDir() { return process.env.HIMMEL_CONFIG_DIR || path.join(homeDir(), '.himmel'); }
function configFile() { return path.join(stationDir(), 'config.json'); }

const plainObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const own = (o, k) => Object.prototype.hasOwnProperty.call(o, k);

const sha256 = (text) => crypto.createHash('sha256').update(text).digest('hex');
const TRUE_DIGEST = sha256('true');

function runnerDir() { return process.env.GRAPHMAP_BAT_DIR || path.join(homeDir(), '.claude', 'graphmap-cadence'); }
function auditDir() { return process.env.HIMMEL_CONFIG_AUDIT_DIR || path.join(stationDir(), 'state', 'config-audit'); }

function readRegular(file, max = 4 * 1024 * 1024) {
  try {
    const st = fs.lstatSync(file);
    if (!st.isFile() || st.size > max) return null;
    return fs.readFileSync(file, 'utf8');
  } catch { return null; }
}

function readJsonRegular(file) {
  const text = readRegular(file);
  if (text === null) return undefined;
  try { return JSON.parse(text); } catch { return undefined; }
}

const RUNNER_NAME = /^graphmap-[A-Za-z0-9._-]+\.sh$/;
const PUBLISH_RUNNER = 'graphmap-publish-himmel.sh';

function laneRunners() {
  let names;
  try { names = fs.readdirSync(runnerDir()); } catch { return []; }
  const out = [];
  for (const name of names.filter((n) => RUNNER_NAME.test(n)).sort()) {
    const text = readRegular(path.join(runnerDir(), name), 1024 * 1024);
    if (text === null || !text.includes('HIMMEL_API_LANE=on')) continue;
    out.push(name);
  }
  return out;
}

function publisherFootprint() {
  const armedPublishRunner = laneRunners().includes(PUBLISH_RUNNER);
  const w = readJsonRegular(path.join(auditDir(), 'watch.json'));
  const d = plainObject(w) && plainObject(w['config.json']) ? w['config.json'].digests : null;
  const healthyReadHeldKey = plainObject(d) && d['graphify.semantic_api_ok'] === TRUE_DIGEST;
  return { armedPublishRunner, healthyReadHeldKey, any: armedPublishRunner || healthyReadHeldKey };
}

function missingStation() {
  return publisherFootprint().any ? { role: 'unreadable', cause: 'missing' } : { role: 'adopter', cause: '', doc: {} };
}

function readStation() {
  const dir = stationDir();
  const file = configFile();
  let st;
  try {
    if (fs.lstatSync(dir).isSymbolicLink()) return { role: 'unreadable', cause: 'symlink' };
  } catch (e) {
    if (e && e.code === 'ENOENT') return missingStation();
    return { role: 'unreadable', cause: 'mode' };
  }
  try { st = fs.lstatSync(file); } catch (e) {
    if (e && e.code === 'ENOENT') return missingStation();
    return { role: 'unreadable', cause: 'mode' };
  }
  if (st.isSymbolicLink()) return { role: 'unreadable', cause: 'symlink' };
  if (!st.isFile()) return { role: 'unreadable', cause: 'not-a-file' };
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch { return { role: 'unreadable', cause: 'mode' }; }
  if (text.trim() === '') return { role: 'unreadable', cause: 'empty' };
  let doc;
  try { doc = JSON.parse(text); } catch { return { role: 'unreadable', cause: 'not-json' }; }
  if (!plainObject(doc)) return { role: 'unreadable', cause: 'not-json' };
  if (own(doc, 'graphify') && !plainObject(doc.graphify)) return { role: 'unreadable', cause: 'graphify-shape' };
  const g = doc.graphify || {};
  if (g.semantic_api_ok === true) return { role: 'publisher', cause: '', doc };
  if (publisherFootprint().any) {
    if (own(g, 'semantic_api_ok') && typeof g.semantic_api_ok !== 'boolean') return { role: 'unreadable', cause: 'graphify-shape' };
    return { role: 'unreadable', cause: 'publisher-key-lost' };
  }
  return { role: 'adopter', cause: '', doc };
}

const LETTER = /^[A-Z]$/;
const NAME = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;
const isRouteValue = (v) => v === 'subscription' || (typeof v === 'string' && LETTER.test(v));

function absoluteClean(p) {
  if (typeof p !== 'string' || !path.isAbsolute(p) || p.includes('\0')) return false;
  return !p.split(/[\\/]/).some((part) => part === '.' || part === '..');
}

function validateShape(choices) {
  const errors = [];
  if (!plainObject(choices)) return ['graphify.choices is not an object'];
  if (choices.version !== 1) errors.push('version is not 1');
  if (own(choices, 'corpora')) {
    if (!Array.isArray(choices.corpora)) errors.push('corpora is not a list');
    else {
      const seen = new Set();
      choices.corpora.forEach((c, i) => {
        if (!plainObject(c)) { errors.push(`corpus ${i + 1} is not an object`); return; }
        if (typeof c.name !== 'string' || !NAME.test(c.name)) errors.push(`corpus ${i + 1} has a name that is not letters, digits, dot, dash or underscore starting with a letter or digit`);
        else if (seen.has(c.name)) errors.push(`corpus ${i + 1} repeats a name`);
        else seen.add(c.name);
        if (!absoluteClean(c.root)) errors.push(`corpus ${i + 1} has a root that is not an absolute path without . or .. parts`);
      });
    }
  }
  const hasPrimary = own(choices, 'primary');
  const fallbacks = own(choices, 'fallbacks') ? choices.fallbacks : [];
  if (!Array.isArray(fallbacks)) errors.push('fallbacks is not a list');
  if (hasPrimary && choices.primary !== 'none' && !isRouteValue(choices.primary)) errors.push('primary is not none, subscription or one capital letter');
  const fb = Array.isArray(fallbacks) ? fallbacks : [];
  fb.forEach((v, i) => { if (!isRouteValue(v)) errors.push(`fallback ${i + 1} is not subscription or one capital letter`); });
  if (!hasPrimary && fb.length > 0) errors.push('fallbacks are set without a primary');
  if (choices.primary === 'none' && fb.length > 0) errors.push('primary none takes no fallbacks');
  const route = (hasPrimary && choices.primary !== 'none' ? [choices.primary] : []).concat(fb);
  if (new Set(route).size !== route.length) errors.push('a route value appears more than once');
  if (route.some((v) => typeof v === 'string' && LETTER.test(v))) {
    const cap = choices.max_usd_per_pass;
    if (typeof cap !== 'number' || !Number.isFinite(cap) || cap < 0.25) errors.push('max_usd_per_pass is missing or under 0.25 while an API account is in the route');
  } else if (own(choices, 'max_usd_per_pass')) {
    const cap = choices.max_usd_per_pass;
    if (typeof cap !== 'number' || !Number.isFinite(cap) || cap < 0.25) errors.push('max_usd_per_pass is under 0.25 or not a number');
  }
  return errors;
}

function route(station = readStation()) {
  if (station.role === 'unreadable') return { state: 'unreadable', corpora: [], order: [], max_usd_per_pass: null, errors: [] };
  const g = station.doc.graphify || {};
  if (!own(g, 'choices')) return { state: 'default', corpora: [], order: ['subscription'], max_usd_per_pass: null, errors: [] };
  const c = g.choices;
  const errors = validateShape(c);
  if (errors.length) return { state: 'invalid', corpora: [], order: [], max_usd_per_pass: null, errors };
  const corpora = (c.corpora || []).map((x) => ({ name: x.name, root: x.root }));
  const cap = own(c, 'max_usd_per_pass') ? c.max_usd_per_pass : null;
  if (!own(c, 'primary')) return { state: 'default', corpora, order: ['subscription'], max_usd_per_pass: cap, errors: [] };
  if (c.primary === 'none') return { state: 'none', corpora, order: [], max_usd_per_pass: cap, errors: [] };
  return { state: 'set', corpora, order: [c.primary].concat(c.fallbacks || []), max_usd_per_pass: cap, errors: [] };
}

function realOrSelf(p) { try { return fs.realpathSync(p); } catch { return p; } }

function main(argv) {
  const [verb, ...args] = argv;
  const say = (s) => process.stdout.write(`${s}\n`);
  switch (verb) {
    case 'role': say(readStation().role); return 0;
    case 'route': {
      const r = route();
      if (args[0] === '--state') say(r.state); else say(JSON.stringify(r));
      return 0;
    }
    case 'listed': {
      if (!args[0] || !path.isAbsolute(args[0])) return 1;
      const want = realOrSelf(args[0]);
      return route().corpora.some((c) => realOrSelf(c.root) === want) ? 0 : 1;
    }
    default:
      process.stderr.write('usage: graph-choices.js role|route [--state]|listed <abs>\n');
      return 2;
  }
}

module.exports = { validateShape, route, readStation };

if (require.main === module) process.exitCode = main(process.argv.slice(2));
