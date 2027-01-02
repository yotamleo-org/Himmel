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

const isLink = (file) => Boolean(fs.lstatSync(file, { throwIfNoEntry: false })?.isSymbolicLink());

function refuseLink(file) {
  if (isLink(file)) throw new Error(`${path.basename(file)} is a link and stays as it is; change the file it leads to`);
}

function replaceFile(file, text) {
  const tmp = `${file}.tmp-${process.pid}`;
  const fd = fs.openSync(tmp, 'wx');
  try {
    try {
      fs.writeFileSync(fd, text);
    } finally {
      fs.closeSync(fd);
    }
    fs.renameSync(tmp, file);
  } catch (e) {
    fs.rmSync(tmp, { force: true });
    throw e;
  }
}

function readText(file) {
  try {
    return fs.readFileSync(file, 'utf8');
  } catch (e) {
    if (e.code === 'ENOENT' && !isLink(file)) return null;
    throw new Error(`${path.basename(file)} cannot be read (${e.code || e.message})`);
  }
}

async function own(vault, name) {
  if (!isForm(name)) {
    const value = (await settings()).loadSources(vault)[sourceOf(name)];
    return value === undefined ? null : value ? 'on' : 'off';
  }
  const lib = await forms();
  const text = readText(lib.ownPlaces(vault, kindOf(name))[0].path);
  return text === null ? null : lib.cleanForm(text);
}

function widerForm(lib, vault, kind, value) {
  try {
    return lib.ownForm(vault, kind, lib.ownPlaces(vault, kind).slice(1));
  } catch (e) {
    if (value === null) throw e;
    return null;
  }
}

function faultOf(lib, vault, kind, value) {
  try {
    if (value !== null) lib.checkForm(lib.ownPlaces(vault, kind)[0].name, value);
    return {};
  } catch (e) {
    return { broken: e.message };
  }
}

async function read(vault, name) {
  const value = await own(vault, name);
  const layer = value === null ? 'default' : 'vault';
  if (!isForm(name)) return { value, layer };
  const lib = await forms();
  const kind = kindOf(name);
  const wider = widerForm(lib, vault, kind, value);
  return { value, layer, default: wider ? wider.form : lib.himmelForm(kind), ...(wider ? { from: wider.name } : {}), ...faultOf(lib, vault, kind, value) };
}

async function writeSources(vault, change) {
  const lib = await settings();
  const sources = { ...lib.loadSources(vault) };
  const file = path.join(vault, lib.SETTINGS_FILE);
  refuseLink(file);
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
    refuseLink(place.path);
    if (dryRun) return place.path;
    fs.mkdirSync(path.dirname(place.path), { recursive: true });
    replaceFile(place.path, `${form}\n`);
    return place.path;
  }
  if (text !== 'on' && text !== 'off') throw new Error(`${name} must be 'on' or 'off' (got '${text}')`);
  const file = path.join(vault, (await settings()).SETTINGS_FILE);
  refuseLink(file);
  if (dryRun) return file;
  return writeSources(vault, (sources) => { sources[sourceOf(name)] = text === 'on'; });
}

async function reset(vault, name) {
  if (!isForm(name)) return writeSources(vault, (sources) => { delete sources[sourceOf(name)]; });
  const file = (await forms()).ownPlaces(vault, kindOf(name))[0].path;
  refuseLink(file);
  fs.rmSync(file, { force: true });
  return file;
}

module.exports = { isForm, own, read, set, reset };
