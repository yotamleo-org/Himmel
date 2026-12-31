#!/usr/bin/env node
// ui-names.mjs — the shared UI glossary: internal names to the plain-English names a user reads.
// Fail closed: a malformed glossary throws, never half-loads. CLI: ui-names.mjs validate | dump | step <internal> | word <internal> | label <internal>  (+ --file <path>, --fallback)
import { readFileSync } from 'node:fs';
import { isMain } from './is-main.mjs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

export const DEFAULT_GLOSSARY_PATH = join(dirname(fileURLToPath(import.meta.url)), 'ui-names.json');

function checkRows(data, field) {
  const rows = data[field];
  if (!Array.isArray(rows)) throw new Error(`glossary field "${field}" must be an array`);
  const seen = new Set();
  rows.forEach((row, i) => {
    const at = `${field}[${i}]`;
    if (row === null || typeof row !== 'object' || Array.isArray(row)) {
      throw new Error(`glossary ${at} must be an object`);
    }
    for (const key of ['internal', 'ui']) {
      if (typeof row[key] !== 'string' || row[key].trim() === '') {
        throw new Error(`glossary ${at}.${key} must be a non-empty string`);
      }
    }
    if (row.note !== undefined && typeof row.note !== 'string') {
      throw new Error(`glossary ${at}.note must be a string when present`);
    }
    const names = namesOf(field, row.internal);
    if (names.some((a) => a === '')) throw new Error(`glossary ${at}.internal "${row.internal}" has an empty alias`);
    if (new Set(names).size !== names.length) throw new Error(`glossary ${at}.internal "${row.internal}" repeats an alias (duplicate)`);
    if (names.some((a) => seen.has(a))) throw new Error(`glossary ${at}.internal "${row.internal}" is a duplicate`);
    namesOf(field, row.internal).forEach((a) => seen.add(a));
  });
}

function checkLabelMap(data, field) {
  const map = data[field];
  if (map === undefined) return;
  if (map === null || typeof map !== 'object' || Array.isArray(map)) {
    throw new Error(`glossary field "${field}" must be an object`);
  }
  for (const [k, v] of Object.entries(map)) {
    if (typeof v !== 'string' || v.trim() === '') {
      throw new Error(`glossary ${field}.${k} must be a non-empty string`);
    }
  }
}

export function validateGlossary(data) {
  if (data === null || typeof data !== 'object' || Array.isArray(data)) {
    throw new Error('glossary must be a JSON object');
  }
  checkRows(data, 'steps');
  checkRows(data, 'words');
  checkLabelMap(data, 'stageLabels');
  checkLabelMap(data, 'stepLabels');
  return data;
}

export function loadGlossary(path = DEFAULT_GLOSSARY_PATH) {
  let parsed;
  try {
    parsed = JSON.parse(readFileSync(path, 'utf8'));
  } catch (e) {
    throw new Error(`glossary ${path} unreadable: ${e.message}`);
  }
  return validateGlossary(parsed);
}

const aliases = (internal) => internal.split(',').map((s) => s.trim());
const namesOf = (field, internal) => (field === 'words' ? aliases(internal) : [internal]);

export function uiStepName(internal, glossary = loadGlossary()) {
  const row = glossary.steps.find((r) => r.internal === internal);
  return row ? row.ui : undefined;
}

export function uiWordName(internal, glossary = loadGlossary()) {
  const row = glossary.words.find((r) => r.internal === internal || aliases(r.internal).includes(internal));
  return row ? row.ui : undefined;
}

export function formatDisplayLabel(internal, glossary = loadGlossary()) {
  return uiWordName(internal, glossary) ?? uiStepName(internal, glossary) ?? internal;
}

function cli(argv) {
  const args = [...argv];
  let file;
  let fallback = false;
  const rest = [];
  while (args.length) {
    const a = args.shift();
    if (a === '--file') {
      file = args.shift();
      if (!file) throw Object.assign(new Error('--file needs a path'), { usage: true });
    } else if (a === '--fallback') fallback = true;
    else rest.push(a);
  }
  const [cmd, key, ...extra] = rest;
  const usage = () => Object.assign(
    new Error('usage: ui-names.mjs validate | dump | step <internal> | word <internal> | label <internal> [--file <path>] [--fallback]'),
    { usage: true },
  );
  if (extra.length) throw usage();
  const known = (cmd === 'validate' || cmd === 'dump') ? key === undefined : (cmd === 'step' || cmd === 'word' || cmd === 'label') && key !== undefined;
  if (!known) throw usage();
  const g = loadGlossary(file);
  if (cmd === 'validate') return { out: `ui-names OK (${g.steps.length} steps, ${g.words.length} words)`, code: 0 };
  if (cmd === 'dump') return { out: JSON.stringify(g, null, 2), code: 0 };
  if (cmd === 'label') return { out: formatDisplayLabel(key, g), code: 0 };
  const ui = (cmd === 'step' ? uiStepName : uiWordName)(key, g);
  if (ui !== undefined) return { out: ui, code: 0 };
  if (fallback) return { out: key, code: 0 };
  return { err: `ui-names: unknown ${cmd} "${key}"`, code: 1 };
}

if (isMain(import.meta.url)) {
  try {
    const r = cli(process.argv.slice(2));
    if (r.out !== undefined) console.log(r.out);
    if (r.err) console.error(r.err);
    process.exitCode = r.code;
  } catch (e) {
    console.error(`ui-names: ${e.message}`);
    process.exitCode = 2;
  }
}
