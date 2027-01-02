#!/usr/bin/env node
// What a change needs first: 1 nothing extra, 2 a plan first, 3 tried and designed first.
// node level.mjs < change.json, or from git: node level.mjs --diff <base> [<commit>]
import { execFileSync } from 'node:child_process';
import { readFileSync, realpathSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const LINES = { large: 200, risky: 50 };
const SPREAD_FILES = 10;
const SPREAD_FOLDERS = 3;
const LARGE_PAGE = 300;

const TEST = /(^|\/)(tests?|__tests__|fixtures|evidence|eval)\/|(^|\/)test[-_]|[._-](test|spec)\.|(^|\/)testlib/i;
const NO_PROGRAM = /\.(md|mdx|txt|rst|svg|png|jpe?g|gif|pdf)$|(^|\/)docs\/|\.(lock|lockb|sum)$|(^|\/)(package-lock\.json|[^/]*baseline[^/]*\.tsv|[^/]*catalog[^/]*\.json)$/i;
const SETUP = /install|updat|upgrad|setup|adopt|migrat/i;
const PAGE = /\.(html|css|scss|tsx|jsx|vue|svelte)$|(^|\/)(public|site|web|[^/]*ui)\//i;

export const isProgram = (path) => !TEST.test(path) && !NO_PROGRAM.test(path);

// raised: the questions answered with yes, each as [the level it can reach, its words]
export function workLevel({ files, lines, raised = [], limits = LINES }) {
  const program = files.filter(([path]) => isProgram(path));
  const added = program.length && lines !== undefined ? lines : program.reduce((sum, [, n]) => sum + n, 0);
  const folders = new Set(program.map(([path]) => path.split('/').slice(0, -1).slice(0, 2).join('/'))).size;
  const pageLines = lines === undefined
    ? program.filter(([path]) => PAGE.test(path)).reduce((sum, [, n]) => sum + n, 0)
    : program.filter(([path]) => PAGE.test(path)).length * 2 >= program.length ? lines : 0;
  const large = added >= limits.large;
  const risky = added >= limits.risky;
  const why = [];
  if (large) why.push(`${added} new lines of program code`);
  const spread = program.length >= SPREAD_FILES && folders >= SPREAD_FOLDERS;
  if (large && spread) why.push(`${program.length} program files in ${folders} folders`);
  if (large && pageLines >= LARGE_PAGE) why.push('most of it in a page that users see');
  const setup = risky && program.some(([path]) => SETUP.test(path));
  if (setup && !large) why.push(`${added} new lines, and it touches installing, setting up or updating`);
  if (risky) why.push(...raised.map(([, words]) => `yes to "${words}"`));
  const level = large && (spread || pageLines >= LARGE_PAGE || raised.some(([reach]) => reach === 3)) ? 3 : why.length ? 2 : 1;
  return { level, why: why.join('; ') || 'small, and nothing risky in it', lines: added, files: program.length };
}

export function diffFiles(base, commit) {
  const git = (...args) => execFileSync('git', args, { encoding: 'utf8', maxBuffer: 1 << 28 });
  const from = git('merge-base', base, commit ?? 'HEAD').trim();
  const rows = git('diff', '--numstat', '--no-renames', '-z', from, ...(commit ? [commit] : [])).split('\0').filter(Boolean);
  return rows.map((row) => {
    const [n, , ...path] = row.split('\t');
    return [path.join('\t'), n === '-' ? 0 : Number(n)];
  });
}

function main(argv) {
  if (argv[0] === '--diff' && argv[1] && argv.length <= 3) return workLevel({ files: diffFiles(argv[1], argv[2]) });
  if (argv.length) throw new Error('usage: level.mjs --diff <base> [<commit>], or a change as JSON on stdin');
  const change = JSON.parse(readFileSync(0, 'utf8'));
  const ok = Array.isArray(change?.files) && change.files.every((f) => Array.isArray(f) && typeof f[0] === 'string' && Number.isInteger(f[1]));
  if (!ok) throw new Error('"files" must be a list of [path, added lines]');
  return workLevel(change);
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    console.log(JSON.stringify(main(process.argv.slice(2))));
  } catch (e) {
    console.error(`level: ${e.message}`);
    process.exitCode = 2;
  }
}
