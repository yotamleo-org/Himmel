#!/usr/bin/env node
/*
# standalone-cli: chief — print which blackbox check a diff needs
usage: qa-select.mjs (--base <rev> --head <rev> | --files <path>...) [--repo <dir>] [--json]; exit 0 printed, 2 unreadable input */
import { spawnSync } from 'node:child_process';
import { join } from 'node:path';
import { HERE, REPO, cleanEnv, cli, diffPaths, fail, parseFlags, readJson } from './qa-lib.mjs';
import { covers, loadRegistry, modelsFor } from './qa-registry.mjs';

const ORDER = ['Q0', 'Q1', 'Q2', 'Q3'];

function runtimePaths(paths) {
  if (paths.length === 0) return new Set();
  const r = spawnSync('bash', [join(REPO, 'scripts/evidence/required.sh'), 'runtime', ...paths], { encoding: 'utf8', env: cleanEnv() });
  if (r.error || r.status !== 0) fail(`required.sh runtime failed: ${r.error?.message ?? r.stderr.trim()}`);
  return new Set(r.stdout.split('\n').filter(Boolean));
}

function plainPaths(paths) {
  const all = [...new Set(paths)].sort();
  for (const p of all) {
    if (p === '' || p.startsWith('/') || /[\n\0]/.test(p) || p.split('/').some((s) => s === '..' || s === '.')) fail(`not a plain repo-relative path: ${JSON.stringify(p)}`);
  }
  return all;
}

export function select(paths, { registry = loadRegistry(), triggers = readJson(join(HERE, 'qa-triggers.json')), floor = readJson(join(REPO, 'scripts/verify/live-targets.json')).floor } = {}) {
  const all = plainPaths(paths);
  const runtime = runtimePaths(all);
  const live = all.filter((p) => runtime.has(p));
  const rules = [];
  const add = (level, rule, matched, reason) => { if (matched.length > 0) rules.push({ level, rule, matched, reason }); };
  for (const t of triggers.rules) {
    const except = t.except ? new RegExp(t.except) : null;
    add(t.level, t.id, live.filter((p) => new RegExp(t.pattern).test(p) && !except?.test(p)), t.reason);
  }
  for (const { model, matched } of modelsFor(registry, all)) {
    add('Q2', `model:${model.id}`, matched, `covered by the registered TLA+ model ${model.id}`);
  }
  for (const c of registry.path_checks ?? []) {
    add('Q2', `path-check:${c.id}`, all.filter((p) => c.sources.some((s) => covers(s, p))), `the path check ${c.id} drives it along the bad paths of its TLA+ model`);
  }
  for (const target of new Set(floor.map((f) => f.target))) {
    const prefixes = floor.filter((f) => f.target === target && !f.prefix.startsWith('@')).map((f) => f.prefix);
    add('Q3', `live-target:${target}`, live.filter((p) => prefixes.some((f) => p.startsWith(f))), `live-targets.json sends it to ${target}`);
  }
  rules.sort((a, b) => ORDER.indexOf(b.level) - ORDER.indexOf(a.level) || (a.rule < b.rule ? -1 : 1));
  const counts = { changed: all.length, runtime: live.length };
  if (rules.length === 0) {
    const none = live.length === 0 ? 'only docs, tests or chore files changed' : 'no trigger rule matches a changed path';
    return { v: 1, level: 'Q0', levels: ['Q0'], rules, reason: all.length === 0 ? 'the diff is empty' : none, ...counts };
  }
  const levels = ORDER.filter((l) => rules.some((r) => r.level === l)).reverse();
  return { v: 1, level: levels[0], levels, rules, reason: rules[0].reason, ...counts };
}

export function selectInput(o, repo) {
  if (o.files) {
    if (o.base || o.head) fail('--files does not go with --base or --head');
    return { base: null, head: null, paths: o.files };
  }
  if (!o.base || !o.head) fail('give --base and --head, or --files');
  const d = diffPaths(repo, o.base, o.head);
  return { base: d.base, head: d.head, paths: d.changes.flatMap((c) => c.paths) };
}

await cli(import.meta, (argv) => {
  const o = parseFlags(argv, { value: ['base', 'head', 'repo'], list: ['files'], bool: ['json'] });
  const input = selectInput(o, o.repo ?? process.cwd());
  const r = { ...select(input.paths), base: input.base, head: input.head };
  if (o.json) process.stdout.write(`${JSON.stringify(r)}\n`);
  else {
    process.stdout.write(`${r.level} ${r.reason}\n`);
    for (const x of r.rules) process.stdout.write(`  ${x.level} ${x.rule}: ${x.matched.join(' ')} (${x.reason})\n`);
  }
  return 0;
});
