#!/usr/bin/env node
// scripts/lanes/build-class.mjs - the class of a build: many-file, spec-backed, bug-fix or ordinary.
import { readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { isMain } from '../lib/is-main.mjs';

export const MANY_FILES = 5;

export function classify({ codeFiles, ticketType, hasSpec }) {
  if (codeFiles >= MANY_FILES) return 'many-file';
  if (hasSpec) return 'spec-backed';
  if (String(ticketType ?? '').trim().toLowerCase() === 'bug') return 'bug-fix';
  return 'ordinary';
}

const KEY = /^[A-Z][A-Z0-9]*-\d+$/;

function frontmatter(text) {
  const m = text.match(/^---\n([\s\S]*?)\n---(\n|$)/);
  return m ? m[1] : '';
}

function listedKeys(dir) {
  let names;
  try {
    names = readdirSync(dir).filter((n) => n.endsWith('.md'));
  } catch {
    return new Set();
  }
  const keys = new Set();
  for (const n of names) {
    let head;
    try {
      head = frontmatter(readFileSync(join(dir, n), 'utf8'));
    } catch {
      continue;
    }
    const line = head.match(/^tickets:[ \t]*(.*)$/m);
    if (line) for (const k of line[1].match(/[A-Z][A-Z0-9]*-\d+/g) ?? []) keys.add(k);
  }
  return keys;
}

function linkedKeys(mirrorDir, key) {
  let text;
  try {
    text = readFileSync(join(mirrorDir, `${key}.md`), 'utf8');
  } catch {
    return [];
  }
  const relates = frontmatter(text).match(/^ {2}relates:[ \t]*(\[.*\])[ \t]*$/m);
  if (!relates) return [];
  let items;
  try {
    items = JSON.parse(relates[1]);
  } catch {
    return [];
  }
  return items.map((s) => String(s).match(/^relates to ([A-Z][A-Z0-9]*-\d+)$/)?.[1]).filter(Boolean);
}

export function hasDesignSpec(ticketKey, mirrorDir, specsDir) {
  const named = listedKeys(specsDir);
  return named.has(ticketKey) || linkedKeys(mirrorDir, ticketKey).some((k) => named.has(k));
}

function main(argv) {
  if (['-h', '--help'].includes(argv[0])) {
    process.stdout.write(`build-class.mjs - the class of a build: many-file, spec-backed, bug-fix or ordinary.

usage: build-class.mjs --code-files N --type TYPE --spec yes|no
           prints the class; the first that fits: five or more code files, a design spec, type Bug
       build-class.mjs --ticket KEY --mirror DIR --specs DIR
           yes when a design spec names the ticket or one it is linked to in the mirror, else no

exit: 0 the answer is printed; 2 usage
`);
    return 0;
  }
  const a = {};
  for (let i = 0; i < argv.length; i += 2) {
    if (!argv[i].startsWith('--') || i + 1 >= argv.length) return usage(`bad argument ${argv[i]}`);
    a[argv[i].slice(2)] = argv[i + 1];
  }
  if (a.ticket !== undefined) {
    if (!KEY.test(a.ticket) || !a.mirror || !a.specs) return usage('--ticket KEY needs --mirror DIR and --specs DIR');
    console.log(hasDesignSpec(a.ticket, a.mirror, a.specs) ? 'yes' : 'no');
    return 0;
  }
  const n = Number(a['code-files']);
  if (!/^\d+$/.test(a['code-files'] ?? '') || a.type === undefined || !['yes', 'no'].includes(a.spec)) {
    return usage('need --code-files N --type TYPE --spec yes|no');
  }
  console.log(classify({ codeFiles: n, ticketType: a.type, hasSpec: a.spec === 'yes' }));
  return 0;
}

function usage(why) {
  console.error(`build-class: ${why}`);
  return 2;
}

if (isMain(import.meta.url)) process.exit(main(process.argv.slice(2)));
