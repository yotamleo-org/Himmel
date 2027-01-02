'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');

const LIB = path.join(__dirname, '..', '..', '..', 'marketplace', 'plugins', 'obsidian-triage', 'tools', 'lib');
const settings = () => import(pathToFileURL(path.join(LIB, 'clip-settings.mjs')).href);
const forms = () => import(pathToFileURL(path.join(LIB, 'clip-template.mjs')).href);
const FORM = 'clips.form.';
const isForm = (name) => name.startsWith(FORM);
const kindOf = (name) => name.slice(FORM.length);
const sourceOf = (name) => name.slice('clips.'.length);

function replaceFile(file, text) {
  const tmp = `${file}.tmp-${process.pid}`;
  try {
    fs.writeFileSync(tmp, text, { flag: 'wx' });
    fs.renameSync(tmp, file);
  } finally {
    fs.rmSync(tmp, { force: true });
  }
}

function readText(file) {
  try {
    return fs.readFileSync(file, 'utf8');
  } catch (e) {
    if (e.code === 'ENOENT') return null;
    throw new Error(`${path.basename(file)} cannot be read (${e.code || e.message})`);
  }
}

async function read(vault, name) {
  if (!isForm(name)) {
    const value = (await settings()).loadSources(vault)[sourceOf(name)];
    return value === undefined ? { value: null, layer: 'default' } : { value: value ? 'on' : 'off', layer: 'vault' };
  }
  const lib = await forms();
  const kind = kindOf(name);
  const text = readText(lib.ownPlaces(vault, kind)[0].path);
  if (text !== null) return { value: lib.cleanForm(text), layer: 'vault', default: lib.himmelForm(kind) };
  const wider = lib.ownForm(vault, kind);
  return { value: null, layer: 'default', default: wider ? wider.form : lib.himmelForm(kind), ...(wider ? { from: wider.name } : {}) };
}

async function writeSources(vault, change) {
  const lib = await settings();
  const sources = { ...lib.loadSources(vault) };
  const file = path.join(vault, lib.SETTINGS_FILE);
  const doc = JSON.parse(readText(file) || '{}');
  change(sources);
  replaceFile(file, `${JSON.stringify({ ...doc, sources }, null, 2)}\n`);
  return file;
}

async function set(vault, name, text, { dryRun = false } = {}) {
  if (isForm(name)) {
    const lib = await forms();
    const form = lib.cleanForm(text);
    const place = lib.ownPlaces(vault, kindOf(name))[0];
    lib.checkForm(place.name, form);
    readText(place.path);
    if (dryRun) return place.path;
    fs.mkdirSync(path.dirname(place.path), { recursive: true });
    replaceFile(place.path, `${form}\n`);
    return place.path;
  }
  if (text !== 'on' && text !== 'off') throw new Error(`${name} must be 'on' or 'off' (got '${text}')`);
  if (dryRun) return path.join(vault, (await settings()).SETTINGS_FILE);
  return writeSources(vault, (sources) => { sources[sourceOf(name)] = text === 'on'; });
}

async function reset(vault, name) {
  if (!isForm(name)) return writeSources(vault, (sources) => { delete sources[sourceOf(name)]; });
  const file = (await forms()).ownPlaces(vault, kindOf(name))[0].path;
  fs.rmSync(file, { force: true });
  return file;
}

module.exports = { isForm, read, set, reset };
