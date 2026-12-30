#!/usr/bin/env node
/*
# standalone-cli: operator — review staged files before a commit
usage: node scripts/new-file-lists.mjs [--staged | --range <base> [--tip <ref>]] */
import { execFile, execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { loadTrust } from './lanes/cloud-route.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const version = 'scripts/jira/src/release/version-write-lists.ts';
const writers = 'scripts/jira/src/release/version-writes.ts';
const telegram = 'scripts/telegram/test-message-classes.sh';
const table = 'scripts/telegram/message-classes.json';
const bridge = 'docs/internals/telegram-bridge.md';
const review = 'scripts/cr/test-pr-check-run.sh';
const embeddedLists = [version, writers, telegram, review];
const scratch = 'scripts/lint/no-tmp-literal-allow.tsv';
const literalCheck = 'scripts/lint/check-no-tmp-literal.sh';
const pages = 'site/allowlist.txt';
const site = 'site/astro.config.mjs';
const mode = '--list-new-files';
const until = Date.now() + 8500;
const timeout = () => Math.max(1, until - Date.now());
const git = (args, input) => execFileSync('git', args, {
  input, timeout: timeout(), maxBuffer: 128 * 1024 * 1024, stdio: ['pipe', 'pipe', 'pipe'],
});
const lines = (s) => s.split('\n').filter(Boolean);
const quote = (s) => "'" + s.replaceAll('\\', '\\\\').replaceAll("'", "\\'") + "'";
const ere = (s) => s.replace(/[\\.^$|?*+()[\]{}]/g, '\\$&');

function revisions(args) {
  if (!args.length || (args.length === 1 && args[0] === '--staged')) return { diff: ['--cached'], tip: '', range: [] };
  if (args[0] !== '--range' || !(args.length === 2 || (args.length === 4 && args[2] === '--tip'))) {
    throw new Error('usage: node scripts/new-file-lists.mjs [--staged | --range <base> [--tip <ref>]]');
  }
  const commit = (ref) => git(['rev-parse', '--verify', '--end-of-options', ref + '^{commit}']).toString().trim();
  const tip = commit(args[3] ?? 'HEAD');
  const base = git(['merge-base', commit(args[1]), tip]).toString().trim();
  return { diff: [base, tip], tip, range: ['--range', base, '--tip', tip] };
}

function snapshot(dir, { diff, tip }) {
  const raw = git(['diff', ...diff, '--raw', '--no-abbrev', '-z', '--no-renames', '--no-ext-diff', '--no-textconv', '--diff-filter=A', '--']);
  const fields = new TextDecoder('utf-8', { fatal: true }).decode(raw).split('\0');
  const blobs = new Map();
  const links = new Set();
  for (let i = 0; i < fields.length - 1; i += 2) {
    const [, type, , id] = fields[i].split(' ');
    const file = fields[i + 1];
    if (type === '120000') links.add(file);
    if (!/^100(644|755)$/.test(type)) continue;
    if (/[\x00-\x1f\x7f\\]/.test(file) || file.split('/').some((p) => !p || p === '.' || p === '..')) {
      throw new Error('unsupported path');
    }
    blobs.set(file, id);
  }
  const added = new Set(blobs.keys());
  const lists = [table, bridge, scratch, pages, site];
  lists.push(...embeddedLists);
  for (const file of lists) blobs.set(file, tip + ':' + file);
  const data = git(['cat-file', '--batch'], [...blobs.values()].join('\n') + '\n');
  const missing = new Set();
  let pos = 0;
  for (const file of blobs.keys()) {
    const end = data.indexOf(10, pos);
    if (end < 0) throw new Error('incomplete snapshot');
    const header = data.toString('utf8', pos, end);
    pos = end + 1;
    if (header.endsWith(' missing')) {
      if (added.has(file)) throw new Error('unreadable file');
      missing.add(file);
      continue;
    }
    const match = header.match(/^[a-f0-9]+ blob (\d+)$/);
    if (!match) throw new Error('expected a file');
    const size = Number(match[1]);
    if (data[pos + size] !== 10) throw new Error('incomplete file');
    const content = data.subarray(pos, pos + size);
    pos += size + 1;
    const dest = join(dir, file);
    mkdirSync(dirname(dest), { recursive: true });
    writeFileSync(dest, content, { flag: 'wx', mode: 0o600 });
  }
  return { added, links, missing };
}

function changedLists(dir, tip) {
  if (!tip && process.cwd() === root) {
    const diff = git(['diff', '--name-only', '-z', '--no-ext-diff', '--no-textconv', '--', ...embeddedLists]);
    return new Set(diff.toString().split('\0'));
  }
  return new Set(embeddedLists.filter((file) => {
    try {
      return !readFileSync(join(dir, file)).equals(readFileSync(join(root, file)));
    } catch {
      return true;
    }
  }));
}

function run(cmd, args, input, dir) {
  return new Promise((ok, fail) => {
    const proc = execFile(cmd, args, {
      timeout: timeout(), maxBuffer: 8 * 1024 * 1024, env: { ...process.env, TMPDIR: dir },
    }, (error, stdout) => error ? fail(error) : ok(stdout));
    proc.stdin.on('error', fail);
    proc.stdin.end(input);
  });
}

async function report(dir, revs) {
  const { added, links, missing } = snapshot(dir, revs);
  const names = [...added].map((s) => s + '\n').join('');
  const changed = changedLists(dir, revs.tip);
  const gaps = new Set();
  const errors = [];
  let trusted;
  try {
    const lists = ['ci-trust-paths.txt', 'core-paths.txt'].map((f) => loadTrust(join(root, 'scripts/ci', f)));
    if (lists.some((l) => !l.length)) throw new Error('empty list');
    trusted = lists.flat();
  } catch {
    errors.push('cannot run protection check (scripts/ci/ci-trust-paths.txt and scripts/ci/core-paths.txt)');
  }
  function destination(file) {
    if (!trusted) return file + ' [protection unknown]';
    return trusted.some((re) => re.test(file)) ? file + ' [protected — bring a patch]' : file;
  }
  function add(file, list, reason, row) {
    if (!file || /[\x00-\x1f\x7f]/.test(file + reason) || /[\r\n\x1b]/.test(row)) throw new Error('invalid row');
    gaps.add(file + ' → ' + destination(list) + ' (' + reason + ')\n  ' + row);
  }
  async function check(script, deps, collect, args = []) {
    const stale = (script === version ? [version, writers] : [script]).filter((file) => changed.has(file) || missing.has(file));
    if (stale.length) {
      const reason = revs.tip ? 'list differs from tip in ' :
        process.cwd() === root ? 'unstaged list changes in ' : 'list differs from the index in ';
      errors.push('cannot run ' + script + ' — ' + reason + stale.join(', '));
      return;
    }
    const absent = deps.filter((file) => missing.has(file));
    if (absent.length) {
      errors.push('cannot run ' + script + ' — missing ' + absent.join(', '));
      return;
    }
    const path = join(root, script);
    const bun = script === version;
    const program = bun ? 'bun' : 'bash';
    try {
      if (!readFileSync(path, 'utf8').includes(mode)) throw new Error('list mode unavailable');
      const flags = bun ? ['--no-install', '--no-env-file'] : [];
      const result = await run(program, [...flags, path, mode, dir, ...args], script === literalCheck ? '' : names, dir);
      collect(result);
    } catch (e) {
      const cause = e.code === 'ENOENT' ? 'missing tool or script (' + program + ')' :
        e.killed ? 'time limit' : e.message === 'list mode unavailable' ? e.message : 'check failed or returned invalid data';
      errors.push('cannot run ' + script + ' — ' + cause);
    }
  }

  await Promise.all([
    check(version, [], (out) => {
      for (const [file, kind] of JSON.parse(out)) {
        if (!added.has(file)) throw new Error('unknown file');
        if (kind === 'reader') add(file, version, 'READ_ONLY if this only reads', quote(file) + ',');
        else if (kind === 'writer') add(file, writers, 'WRITER_TABLE for a manual write, or READ_ONLY in ' + version + ' if it only reads or quotes one', "{ site: " + quote(file) + ", mechanism: 'hand', machine: false },");
        else throw new Error('invalid classification');
      }
    }),
    check(telegram, [table, bridge], (out) => {
      for (const [type, sender, kind, cls] of JSON.parse(out)) {
        const sample = kind + ' needs attention. Blocks: the current run. Do: check the sender';
        if (type === 'kind') {
          const row = { kind, class: cls, group: 'needs-you', sender, sample };
          add(sender, table, 'kinds — confirm routing and wording', JSON.stringify(row) + ',');
        } else if (type === 'doc') {
          const description = { silent: 'Handled locally.', monitor: 'Reported to the monitoring chat.', escalate: 'Needs the operator’s attention.' }[cls];
          if (!description) throw new Error('unknown message class');
          const cells = ['`' + kind + '`', cls, '`' + sender.replaceAll('|', '\\|') + '`', description];
          add(sender, bridge, 'message class', '| ' + cells.join(' | ') + ' |');
        } else if (type === 'variable') {
          add(sender, telegram, 'VARIABLE_SITES — enumerate kinds unless this forwards validated kinds', JSON.stringify(sender) + ': [],');
        } else throw new Error('invalid message class');
      }
    }),
    check(review, [], (out) => {
      const row = lines(readFileSync(join(root, 'scripts/lint/ticket-ref-allow.tsv'), 'utf8')).find((s) => s.startsWith('test\t'));
      const pattern = row?.split('\t')[1];
      if (!pattern) throw new Error('missing test path rule');
      const isTest = new RegExp(pattern);
      for (const line of lines(out)) {
        const [file, owner] = line.split('\t');
        if (!added.has(file) || !owner) throw new Error('invalid finding');
        if (isTest.test(file)) {
          const literal = "'" + file.replaceAll("'", "'\\''") + "'";
          add(file, review, 'inv7_exempt — fixture data only', literal + ') return 0 ;;');
        } else {
          add(file, review, 'invariant 7 — send the rows to ' + destination(owner), 'bash ' + owner + ' batch --ops-file "$ops"');
        }
      }
    }),
    check(literalCheck, [scratch], (out) => {
      for (const line of lines(out.replaceAll('\r\n', '\n'))) {
        const [, file, number, hit] = line.match(/^([^\t]+)\t(\d+)\t(.+)$/);
        if (!added.has(file) && !links.has(file)) throw new Error('invalid finding');
        const pattern = ere(hit).replaceAll('/', '/+').replaceAll('\t', '[[:blank:]]');
        add(file + ':' + number, scratch, 'prefer TMPDIR, use only for a required literal', '^' + ere(file) + '$\t' + pattern + '\tnames a fixed system scratch directory');
      }
    }, revs.range),
    check('scripts/ci/test-site-sidebar-slugs.sh', [pages, site], (out) => {
      for (const file of lines(out)) {
        if (!added.has(file)) throw new Error('invalid page');
        add(file, pages, 'sidebar link', file.slice('docs/'.length));
      }
    }, revs.tip ? [revs.tip] : []),
  ]);
  const result = [...gaps].sort().concat(errors.sort());
  console.log(result.join('\n') || 'No missing list entries.');
  process.exitCode = errors.length ? 2 : gaps.size ? 1 : 0;
}

let dir;
try {
  process.chdir(git(['rev-parse', '--show-toplevel']).toString().replace(/\n$/, ''));
  const revs = revisions(process.argv.slice(2));
  dir = mkdtempSync(resolve(tmpdir(), 'new-file-lists-'));
  await report(dir, revs);
} catch (e) {
  console.error(e.message.startsWith('usage:') ? e.message : 'cannot run list checks — unreadable Git change, path or scratch directory');
  process.exitCode = 2;
} finally {
  if (dir) rmSync(dir, { recursive: true, force: true });
}
