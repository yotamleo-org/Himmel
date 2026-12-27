#!/usr/bin/env node
// judge-claims.cjs <repo> <ref> <tree list> [<rulings ledger>] < claims: prints the claims that name a missing script flag (F) or decision number (D).
'use strict';

const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path').posix;

const [repo, ref, treeFile, rulings = ''] = process.argv.slice(2);
const tree = new Set(fs.readFileSync(treeFile, 'utf8').split('\n').filter(Boolean));
const claims = fs.readFileSync(0, 'utf8').split('\n').filter(Boolean).map((l) => l.split('\t'));

const byBase = new Map();
for (const f of tree) byBase.set(path.basename(f), [...(byBase.get(path.basename(f)) ?? []), f]);

function once(fn) {
  const kept = new Map();
  return (key) => {
    if (!kept.has(key)) kept.set(key, fn(key));
    return kept.get(key);
  };
}

const texts = new Map();
function load(files) {
  const want = [...new Set(files)].filter((f) => !texts.has(f));
  if (!want.length) return;
  const buf = execFileSync('git', ['-C', repo, 'cat-file', '--batch'], {
    input: want.map((f) => `${ref}:${f}\n`).join(''), maxBuffer: 1 << 28,
  });
  let at = 0;
  for (const f of want) {
    const eol = buf.indexOf(10, at);
    const [, type, size] = buf.toString('utf8', at, eol).split(' ');
    if (type !== 'blob') throw new Error(`cannot read ${f} at ${ref}`);
    texts.set(f, buf.toString('utf8', eol + 1, eol + 1 + Number(size)));
    at = eol + 1 + Number(size) + 1;
  }
}

function language(file) {
  if (/\.(sh|bash)$/.test(file)) return 'shell';
  if (/\.([cm]?js|ts)$/.test(file)) return 'js';
  if (/\.py$/.test(file)) return 'python';
  const first = (texts.get(file) ?? '').split('\n', 1)[0];
  if (!first.startsWith('#!')) return '';
  if (/python/.test(first)) return 'python';
  return /node|bun/.test(first) ? 'js' : 'shell';
}

const codeLines = once((file) => spoken(file).split('\n'));

function locate(from, spec) {
  const rel = spec.replace(/^\/+/, '');
  const near = [path.join(path.dirname(from), rel), path.normalize(rel)].find((p) => tree.has(p));
  return near ? [near] : (byBase.get(path.basename(rel)) ?? []);
}

function named(file, lines = codeLines(file)) {
  const plain = lines.join('\n').replace(/\$\{?\w+\}?/g, '');
  const refs = plain.match(/[\w@+./-]*[\w@+-]\.(?:sh|bash|[cm]?js|ts|py)\b/g) ?? [];
  return refs.flatMap((r) => locate(file, r)).filter((f) => f !== file);
}

const imported = once((file) => {
  if (language(file) === 'shell') return [];
  const text = texts.get(file);
  const dir = path.dirname(file);
  if (language(file) === 'python') {
    return [...text.matchAll(/^\s*(?:from|import)\s+(\w+)/gm)].map((m) => path.join(dir, `${m[1]}.py`)).filter((f) => tree.has(f));
  }
  const specs = [...text.matchAll(/(?:from|import|require\()\s*\(?['"](\.[^'"]+)['"]/g)].map((m) => path.join(dir, m[1]));
  return specs.flatMap((s) => [s, `${s}.js`, `${s}.cjs`, `${s}.mjs`, `${s}.ts`, s.replace(/\.js$/, '.ts'), `${s}/index.js`].filter((f) => tree.has(f)));
});

function follow(files, more) {
  const all = new Set(files);
  for (let next = files; next.length;) {
    load(next);
    next = next.flatMap(more).filter((f) => !all.has(f));
    next.forEach((f) => all.add(f));
  }
  return [...all];
}

const sourced = (file) => (language(file) === 'shell' ? named(file, codeLines(file).filter((l) => /(^\s*|[;&|{]\s*)(\.|source)\s+\S/.test(l))) : []);

const program = once((file) => follow([file], imported));
const children = once((script) => [...new Set(program(script).flatMap((f) => named(f)))]);

const escape = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const word = (s) => new RegExp(`(?<![\\w-])${escape(s)}(?![\\w-])`);

function spellings(name) {
  const own = [name, name.replace(/-/g, '_'), name.replace(/-(\w)/g, (_, c) => c.toUpperCase())];
  return name.startsWith('no-') ? [...own, ...spellings(name.slice(3))] : own;
}

const spoken = once((file) => {
  const comment = ['shell', 'python'].includes(language(file)) ? /^\s*#/ : /^\s*(\/\/|\/\*|\*\s)/;
  return texts.get(file).split('\n').filter((l) => !comment.test(l)).join('\n');
});

function has(file, flag) {
  const text = spoken(file);
  if (word(flag).test(text)) return true;
  if ([...text.matchAll(/(--[\w-]+)\*/g)].some((m) => flag.startsWith(m[1]))) return true;
  return language(file) !== 'shell' && spellings(flag.slice(2)).some((s) => word(s).test(text));
}

const ALL_ARGS = /\$[@*]|\$\{[@*]/;

function topLevel(lines) {
  const top = [];
  const bodies = new Map();
  let open = '';
  let indent = '';
  for (const line of lines) {
    const start = open ? null : /^(\s*)(?:function\s+)?([\w:-]+)\s*\(\)\s*[{(]/.exec(line);
    if (start) {
      [, indent, open] = start;
      bodies.set(open, []);
    }
    if (open) bodies.get(open).push(start ? line.slice(start[0].length) : line);
    else top.push(line);
    if (open && (start ? /[})]\s*$/.test(line) : line.startsWith(indent) && /^[})]/.test(line.slice(indent.length)))) open = '';
  }
  return { top, bodies };
}

function handsOnInShell(file) {
  const { top, bodies } = topLevel(codeLines(file));
  const seen = new Set();
  const out = [];
  const visit = (lines) => {
    for (const line of lines) {
      if (/\+=\([^)]*\$|=\([^)]*\$\{?[1@*]/.test(line) || /\$\{\w+#--/.test(line) || /\^--["']?[([]|--["']?\$/.test(line)) out.push('');
      if (!ALL_ARGS.test(line) || /\bfor\s+\w+\s+in\s+"\$@"/.test(line) || /\bset\s+--\s/.test(line)) continue;
      const callee = [...bodies.keys()].find((f) => new RegExp(`(^|[\\s;&|(!])${escape(f)}\\s[^;&|]*\\$[@*{]`).test(line));
      if (!callee) out.push(line);
      else if (!seen.has(callee)) {
        seen.add(callee);
        visit(bodies.get(callee));
      }
    }
  };
  visit(top);
  return out;
}

function handsOnInJs(text) {
  if (/\.\.\.\s*(process\.)?(argv|args|rest|extra|passthrough)\b|(spawn|exec)\w*\([^;]*process\.argv/.test(text)) return [''];
  const held = [...text.matchAll(/\b([A-Za-z_]\w*)\s*=\s*process\.argv\.slice\(/g)].map((m) => m[1]);
  return held.some((n) => new RegExp(`(spawn|exec)\\w*\\((?:[^;()]|\\([^()]*\\))*(\\.\\.\\.\\s*|,\\s*|concat\\()${n}(\\.slice\\(\\d*\\))?\\s*[,)\\]]`).test(text)) ? [''] : [];
}

const handsOn = once((file) => {
  const text = texts.get(file);
  switch (language(file)) {
    case 'shell': return handsOnInShell(file);
    case 'js': return handsOnInJs(text);
    case 'python': return /parse_known_args|REMAINDER|(\*|\+\s*)sys\.argv/.test(text) ? [''] : [];
    default: return [''];
  }
});

const isClosed = once((script) => {
  const targets = program(script).flatMap(handsOn).map((line) => (line ? named(script, [line]) : []));
  return targets.every((t) => t.length && t.every((f) => program(f).every((x) => !handsOn(x).length)));
});

function flagIsDead(script, flag) {
  if (follow([script, ...children(script)].flatMap((f) => program(f)), sourced).some((f) => has(f, flag))) return false;
  return isClosed(script);
}

function readRulings() {
  const ids = fs.readFileSync(rulings, 'utf8').split('\n').filter((l) => l.trim()).map((l) => JSON.parse(l).id);
  if (!ids.length || !ids.every(Number.isInteger)) throw new Error('no usable row');
  const filed = fs.readdirSync(path.dirname(rulings)).map((f) => /^verbatim-decision-(\d+)-/.exec(f));
  const records = [...tree].map((f) => /^docs\/decisions\/(\d+)-/.exec(f));
  const known = new Set([...ids, ...[...filed, ...records].filter(Boolean).map((m) => Number(m[1]))]);
  return { known, first: ids.reduce((a, b) => Math.min(a, b)) };
}

function decisionJudge() {
  if (!claims.some(([kind]) => kind === 'D')) return () => false;
  try {
    const { known, first } = readRulings();
    return (n) => n >= first && !known.has(n);
  } catch {
    const where = rulings ? ` at ${rulings}` : '; set MEMORY_TRUTH_RULINGS';
    process.stderr.write(`memory-truth: dead-decision is not configured: no usable rulings ledger${where}\n`);
    return () => false;
  }
}

const scripts = [...new Set(claims.filter(([kind]) => kind === 'F').map((c) => c[3].split(' ')[0]))];
follow(scripts, imported);
follow([...new Set(scripts.flatMap(children))], imported);
const decisionIsDead = decisionJudge();
const dead = claims.filter(([kind, , , token]) => (kind === 'D' ? decisionIsDead(Number(token)) : flagIsDead(...token.split(' '))));
process.stdout.write(dead.map((c) => `${c.join('\t')}\n`).join(''));
