#!/usr/bin/env node
// scripts/lib/gen-commands-catalog.mjs.
//
// docs/commands-catalog.md rows for a command backed by `.claude/commands/<name>.md`
// carry a machine-generated Description column (byte-equal to that command's
// frontmatter `description:`) plus a hand-written Notes column for why/when
// context. Rows for a command with NO `.claude/commands/<name>.md` (plugin-
// sourced entries, e.g. the Clipper pipeline / Plugin skills sections) are
// exempt — left exactly as written.
//
// Usage:
//   node scripts/lib/gen-commands-catalog.mjs check   # CI: exit 1 on drift
//   node scripts/lib/gen-commands-catalog.mjs write   # regenerate in place
//   node scripts/lib/gen-commands-catalog.mjs check --staged  # pre-commit: read the STAGED blobs
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync, readdirSync } from 'node:fs';
import { join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { isMain } from './is-main.mjs';

export function frontmatterDescription(text) {
  const m = text.match(/^﻿?---[ \t]*\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)/);
  if (!m) return '';
  const dm = m[1].match(/^description:\s*(.*)$/m);
  return dm ? dm[1].trim() : '';
}

export function loadGenerated(cmdDir) {
  const map = new Map();
  for (const entry of readdirSync(cmdDir)) {
    if (!entry.endsWith('.md')) continue;
    map.set(entry.slice(0, -'.md'.length), frontmatterDescription(readFileSync(join(cmdDir, entry), 'utf8')));
  }
  return map;
}

const EXEMPT_SECTIONS = new Set([
  'Clipper pipeline (obsidian-triage plugin)',
  'Plugin skills & ops (himmel-ops, obsidian-triage)',
]);

export function loadGeneratedStaged(root, cmdDirRelative) {
  const map = new Map();
  const listing = execFileSync('git', ['ls-files', '--cached', '-z', `${cmdDirRelative}/*.md`], { cwd: root, encoding: 'utf8' });
  for (const path of listing.split('\0')) {
    if (!path) continue;
    const name = path.slice(cmdDirRelative.length + 1, -'.md'.length);
    if (name.includes('/')) continue;
    const blob = execFileSync('git', ['show', `:${path}`], { cwd: root, encoding: 'utf8' });
    map.set(name, frontmatterDescription(blob));
  }
  return map;
}

const ROW_START_RE = /^\| \//;
const escapeCell = (s) => s.replace(/\\/g, '\\\\').replace(/\|/g, '\\|');
const unescapeCell = (s) => s.replace(/\\\|/g, '|').replace(/\\\\/g, '\\');

const TAG_RE = / \((himmel-ops|obsidian-triage|[\w-]+ plugin)\)$/;

function splitUnescaped(s) {
  const cells = [];
  let cur = '';
  for (let i = 0; i < s.length; i++) {
    const ch = s[i];
    if (ch === '\\' && i + 1 < s.length) {
      cur += ch + s[i + 1];
      i++;
    } else if (ch === '|') {
      cells.push(cur);
      cur = '';
    } else {
      cur += ch;
    }
  }
  cells.push(cur);
  return cells;
}

function parseRow(line) {
  const rawCells = splitUnescaped(line.trim().slice(1));
  if (rawCells.length > 1 && rawCells[rawCells.length - 1] === '') rawCells.pop();
  const cells = rawCells.map((c) => unescapeCell(c.trim()));
  const nameMatch = cells[0].match(/^\/(\S+)/);
  return { name: nameMatch ? nameMatch[1] : '', tagged: TAG_RE.test(cells[0]), cells };
}

function buildLine(cells) {
  return `| ${cells.map(escapeCell).join(' | ')} |`;
}

export function regenerateCatalog(catalogText, generated, mode) {
  const lines = catalogText.split(/\r?\n/);
  const violations = [];
  const seen = new Set();
  let inTable = false;
  let inTableThreeCol = false;
  let section = '';

  const out = [];
  for (const line of lines) {
    const headingMatch = line.match(/^## (.+)$/);
    if (headingMatch) section = headingMatch[1];

    if (line.trim() === '') { inTable = false; inTableThreeCol = false; out.push(line); continue; }
    if (!ROW_START_RE.test(line)) {
      if (line === '| Command | What it does |' || line === '| Command | Description | Notes |') {
        inTable = true;
        inTableThreeCol = line === '| Command | Description | Notes |';
        out.push(mode === 'write' ? '| Command | Description | Notes |' : line);
      } else if (line.startsWith('|---')) {
        out.push(mode === 'write' && inTable ? '|---|---|---|' : line);
      } else {
        if (line.startsWith('|')) { inTable = false; inTableThreeCol = false; }
        out.push(line);
      }
      continue;
    }

    const { name, tagged, cells } = parseRow(line);
    if (!generated.has(name)) {
      const exempt = tagged || EXEMPT_SECTIONS.has(section);
      if (!exempt) {
        if (mode === 'check') violations.push({ name, have: '<orphaned row>', want: '<removed — run write to drop this row>' });
        else continue;
        out.push(line);
        continue;
      }
      if (mode === 'check' && inTableThreeCol && cells.length < 3) {
        violations.push({ name, have: '<unpadded exempt row>', want: '<run write to pad it with an empty Notes cell>' });
      }
      out.push(mode === 'write' && inTable && cells.length < 3 ? buildLine([...cells, '']) : line);
      continue;
    }
    if (mode === 'check' && seen.has(name)) {
      violations.push({ name, have: '<duplicate row>', want: '<remove the extra row>' });
      out.push(line);
      continue;
    }
    seen.add(name);

    const want = generated.get(name);
    const have = cells[1] ?? '';
    if (mode === 'check') {
      if (have !== want) violations.push({ name, have, want });
      else if (cells.length < 3) violations.push({ name, have: '<legacy 2-column row>', want: '<run write to migrate to 3 columns>' });
      else if (cells.length > 3) violations.push({ name, have: '<unescaped pipe in row>', want: '<run write to re-escape it, or fix by hand: escape the literal "|" as "\\|">' });
      out.push(line);
      continue;
    }
    const notes = cells.length >= 3 ? cells.slice(2).join(' | ') : (have === want ? '' : have);
    out.push(buildLine([cells[0], want, notes]));
  }

  if (mode === 'check') {
    for (const name of generated.keys()) {
      if (!seen.has(name)) violations.push({ name, have: '<no catalog row>', want: generated.get(name) });
    }
  }

  const text = out.join('\n');
  return { text, violations, changed: text !== catalogText };
}

function main(mode, staged) {
  const root = resolve(join(fileURLToPath(import.meta.url), '..', '..', '..'));
  const catalogPath = join(root, 'docs/commands-catalog.md');
  const cmdDir = join(root, '.claude/commands');
  const catalogText = staged
    ? execFileSync('git', ['show', `:${relative(root, catalogPath).replace(/\\/g, '/')}`], { cwd: root, encoding: 'utf8' })
    : readFileSync(catalogPath, 'utf8');
  const generated = staged ? loadGeneratedStaged(root, '.claude/commands') : loadGenerated(cmdDir);
  const { text, violations, changed } = regenerateCatalog(catalogText, generated, mode);

  if (mode === 'check') {
    if (violations.length === 0) return 0;
    for (const v of violations) {
      if (v.have === '<no catalog row>') {
        console.error(`gen-commands-catalog: /${v.name} has no row in docs/commands-catalog.md — add one by hand (Command | Description | Notes), Description = "${v.want}"\n`);
      } else if (v.have === '<orphaned row>') {
        console.error(`gen-commands-catalog: /${v.name}'s row has no matching .claude/commands/${v.name}.md — run write to drop it\n`);
      } else if (v.have === '<duplicate row>') {
        console.error(`gen-commands-catalog: /${v.name} has more than one row in docs/commands-catalog.md — remove the extra one by hand\n`);
      } else if (v.have === '<legacy 2-column row>') {
        console.error(`gen-commands-catalog: /${v.name}'s row is still 2-column even though its Description matches frontmatter — run write to migrate it to 3 columns\n`);
      } else if (v.have === '<unescaped pipe in row>') {
        console.error(`gen-commands-catalog: /${v.name}'s row has an unescaped "|" splitting it into extra columns — run write to re-escape it, or fix by hand: escape the literal "|" as "\\|"\n`);
      } else if (v.have === '<unpadded exempt row>') {
        console.error(`gen-commands-catalog: /${v.name}'s row is still 2-column inside an already-3-column table — run write to pad it with an empty Notes cell\n`);
      } else {
        console.error(`gen-commands-catalog: ${v.name}: catalog says\n  "${v.have}"\nfrontmatter says\n  "${v.want}"\n`);
      }
    }
    console.error(`gen-commands-catalog: ${violations.length} row(s) drifted, missing, or orphaned. For a drifted/orphaned row: node scripts/lib/gen-commands-catalog.mjs write. For a missing row: add it by hand.`);
    return 1;
  }
  if (changed) writeFileSync(catalogPath, text);
  return 0;
}

if (isMain(import.meta.url)) {
  const args = process.argv.slice(2);
  const staged = args.includes('--staged');
  const mode = args.find((a) => a === 'check' || a === 'write');
  if (!mode) {
    console.error('usage: node scripts/lib/gen-commands-catalog.mjs <check|write> [--staged]');
    process.exitCode = 2;
  } else if (staged && mode !== 'check') {
    console.error('gen-commands-catalog: --staged is only valid with check (write always regenerates the working tree)');
    process.exitCode = 2;
  } else {
    process.exitCode = main(mode, staged);
  }
}
