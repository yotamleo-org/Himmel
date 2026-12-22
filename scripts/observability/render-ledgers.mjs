#!/usr/bin/env node
// standalone-cli: operator — render ledgers.json from registry.d/*.json by hand; test-ledgers-registry.sh runs --check
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const usage = () => {
  process.stderr.write('usage: render-ledgers.mjs (--write | --check) [--dir registry.d] [--out ledgers.json]\n');
  process.exit(64);
};

const args = process.argv.slice(2);
let mode = '';
let dir = path.join(here, 'registry.d');
let out = path.join(here, 'ledgers.json');
while (args.length) {
  const a = args.shift();
  if (a === '--write' || a === '--check') mode = a;
  else if (a === '--dir' && args.length) dir = args.shift();
  else if (a === '--out' && args.length) out = args.shift();
  else usage();
}
if (!mode) usage();

const die = (m) => { process.stderr.write(`render-ledgers: ${m}\n`); process.exit(1); };
const CLASSES = ['queue', 'audit', 'telemetry', 'state'];
const BOUND = /^(unbounded|max_bytes:[1-9][0-9]*|days:[1-9][0-9]*|drain|last-run|upsert)$/;

const files = fs.existsSync(dir) ? fs.readdirSync(dir).filter((f) => f.endsWith('.json')).sort() : [];
if (!files.length) die(`no fragments in ${dir}`);

let header = null;
const ledgers = [];
const ids = new Set();
for (const f of files) {
  let doc;
  try { doc = JSON.parse(fs.readFileSync(path.join(dir, f), 'utf8')); } catch (e) { die(`${f} does not parse: ${e.message}`); }
  if (!doc || typeof doc !== 'object' || !Array.isArray(doc.ledgers)) die(`${f} has no ledgers array`);
  const { ledgers: rows, ...head } = doc;
  if (header === null) header = head;
  else if (Object.keys(head).length) die(`${f} carries header keys ${Object.keys(head).join(',')}; only the first fragment may`);
  for (const r of rows) {
    if (!r || typeof r.id !== 'string' || !r.id) die(`${f} has a row without an id`);
    if (ids.has(r.id)) die(`duplicate ledger id ${r.id} (in ${f})`);
    ids.add(r.id);
    if (!CLASSES.includes(r.class)) die(`${r.id}: class must be one of ${CLASSES.join(', ')}`);
    if (typeof r.bound !== 'string' || !BOUND.test(r.bound)) die(`${r.id}: bound must match ${BOUND}`);
    ledgers.push(r);
  }
}
const rendered = `${JSON.stringify({ ...header, ledgers }, null, 2)}\n`;

if (mode === '--write') {
  fs.writeFileSync(out, rendered);
  process.stdout.write(`rendered ${ledgers.length} ledgers from ${files.length} fragments into ${out}\n`);
} else {
  const current = fs.existsSync(out) ? fs.readFileSync(out, 'utf8') : null;
  if (current !== rendered) die(`${out} has drifted from ${dir}; run render-ledgers.mjs --write`);
  process.stdout.write(`ledgers.json matches ${files.length} fragments (${ledgers.length} ledgers)\n`);
}
