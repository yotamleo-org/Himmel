'use strict';

const fs = require('fs');
const path = require('path');
const { pathToFileURL } = require('url');

const SETTINGS = path.join(__dirname, '..', '..', '..', 'marketplace', 'plugins', 'obsidian-triage', 'tools', 'lib', 'clip-settings.mjs');
const settings = () => import(pathToFileURL(SETTINGS).href);
const TEMPLATE = 'clips.template';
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
  const lib = await settings();
  const value = name === TEMPLATE ? readText(path.join(vault, lib.TEMPLATE_FILE)) : lib.loadSources(vault)[sourceOf(name)];
  if (value === null || value === undefined) return { value: null, layer: 'default' };
  return { value: name === TEMPLATE ? lib.cleanTemplate(value) : value ? 'on' : 'off', layer: 'vault' };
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
  const lib = await settings();
  if (name === TEMPLATE) {
    const template = lib.cleanTemplate(text);
    lib.checkTemplate(template);
    const file = path.join(vault, lib.TEMPLATE_FILE);
    readText(file);
    if (!dryRun) replaceFile(file, `${template}\n`);
    return file;
  }
  if (text !== 'on' && text !== 'off') throw new Error(`${name} must be 'on' or 'off' (got '${text}')`);
  if (dryRun) return path.join(vault, lib.SETTINGS_FILE);
  return writeSources(vault, (sources) => { sources[sourceOf(name)] = text === 'on'; });
}

async function reset(vault, name) {
  const lib = await settings();
  if (name !== TEMPLATE) return writeSources(vault, (sources) => { delete sources[sourceOf(name)]; });
  const file = path.join(vault, lib.TEMPLATE_FILE);
  fs.rmSync(file, { force: true });
  return file;
}

module.exports = { TEMPLATE, read, set, reset };
