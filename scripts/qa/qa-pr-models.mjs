#!/usr/bin/env node
/* usage: qa-pr-models.mjs pick|run --base <rev> --head <rev> [--repo <dir>]
pick: does the change touch a formal model that can run here (models=true|false). run: runs them (said=clear|broken|unchecked).
Both write their answer to GITHUB_OUTPUT too. exit 0 answered, 2 error */
import { spawnSync } from 'node:child_process';
import { appendFileSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { HERE, blobOf, cli, diffPaths, fail, git, parseFlags } from './qa-lib.mjs';
import { loadRegistry, modelsFor } from './qa-registry.mjs';

const REGISTRY = 'scripts/qa/model-registry.json';
const FROM_REPLAY = { 'CLEAR-BOUNDED': 'clear', CONFIRMED: 'broken' };
const FROM_EXIT = { 0: 'clear', 1: 'broken' };
const TITLE = { clear: 'holds', broken: 'BROKEN', unchecked: 'NOT CHECKED' };
const MARK = { clear: '', broken: '::error title=formal model::', unchecked: '::warning title=formal model::' };
const covers = (source, path) => (source.endsWith('/') ? path.startsWith(source) : path === source);

function registryAt(repo, commit) {
  if (blobOf(repo, commit, REGISTRY) === null) return { models: [] };
  const dir = mkdtempSync(join(tmpdir(), 'qa-pr-models-'));
  try {
    writeFileSync(join(dir, 'registry.json'), git(repo, ['cat-file', 'blob', `${commit}:${REGISTRY}`], { raw: true }));
    return loadRegistry(join(dir, 'registry.json'));
  } finally { rmSync(dir, { recursive: true, force: true }); }
}

function whyNot(model) {
  if (!model.spec.startsWith('scripts/')) return 'its model is not in this repository';
  return model.replay.length === 0 ? 'it has no replay on the real code' : null;
}

function touched(repo, base, head) {
  const diff = diffPaths(repo, base, head);
  const paths = diff.changes.flatMap((c) => c.paths);
  const registry = registryAt(repo, diff.head);
  const hit = new Set(modelsFor(registry, paths).map((x) => x.model.id));
  if (paths.includes(REGISTRY)) {
    const before = new Map(registryAt(repo, diff.base).models.map((m) => [m.id, JSON.stringify(m)]));
    for (const m of registry.models) if (before.get(m.id) !== JSON.stringify(m)) hit.add(m.id);
  }
  const models = registry.models.filter((m) => hit.has(m.id)).map((m) => ({ id: m.id, why: whyNot(m) }));
  return {
    base: diff.base, head: diff.head,
    idle: models.filter((m) => m.why).map((m) => ({ id: m.id, said: 'unchecked', why: m.why })),
    replays: models.filter((m) => !m.why).map((m) => m.id),
    checks: (registry.path_checks ?? []).filter((c) => paths.some((p) => c.sources.some((s) => covers(s, p)))),
  };
}

function replayed(repo, { base, head, replays }) {
  if (replays.length === 0) return [];
  const args = ['--repo', repo, '--registry', join(repo, REGISTRY), '--base', base, '--head', head, '--anchor', head, '--budget-s', '900', '--json', '--model', ...replays];
  const r = spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), ...args], { encoding: 'utf8' });
  process.stderr.write(r.stderr);
  let models;
  try { models = JSON.parse(r.stdout).models; } catch {
    const why = `the replay gave no answer: ${r.stderr.trim().split('\n').pop()}`;
    return replays.map((id) => ({ id, said: 'unchecked', why }));
  }
  return models.map((m) => {
    const said = FROM_REPLAY[m.verdict] ?? 'unchecked';
    const seen = said === 'broken' ? `; ${JSON.parse(readFileSync(m.bundle, 'utf8')).repro.actual}` : '';
    return { id: m.id, said, why: m.reason + seen };
  });
}

function followed(repo, check) {
  const r = spawnSync(check.cmd[0], check.cmd.slice(1), { cwd: repo, encoding: 'utf8', timeout: 900_000, maxBuffer: 64 * 1024 * 1024 });
  process.stdout.write(`${r.stdout}${r.stderr}`);
  const said = FROM_EXIT[r.status] ?? 'unchecked';
  if (said === 'clear') return { id: check.id, said, why: 'the real code stops every bad path of the model' };
  const lines = `${r.stdout}\n${r.stderr}`.split('\n').filter(Boolean);
  const named = lines.filter((l) => /^(FAIL|OLD) - /.test(l));
  const why = (named.length > 0 ? named : lines.slice(-1)).join('; ');
  return { id: check.id, said, why: why || `${check.cmd.join(' ')} ended with ${r.status ?? r.signal}` };
}

function tell(rows) {
  for (const { id, said, why } of rows) {
    const text = `${id}: ${TITLE[said]}: ${why.replace(/\s+/g, ' ').slice(0, 600)}`;
    process.stdout.write(`${MARK[said]}${text}\n`);
    if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, `- ${text}\n`);
  }
}

function answer(line) {
  process.stdout.write(`${line}\n`);
  if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, `${line}\n`);
  return 0;
}

await cli(import.meta, ([mode, ...argv]) => {
  const o = parseFlags(argv, { value: ['base', 'head', 'repo'] });
  if (!['pick', 'run'].includes(mode) || !o.base || !o.head) fail('usage: qa-pr-models.mjs pick|run --base <rev> --head <rev> [--repo <dir>]');
  const repo = resolve(o.repo ?? process.cwd());
  const t = touched(repo, o.base, o.head);
  const can = t.replays.length + t.checks.length > 0;
  if (mode === 'pick') {
    if (!can) tell(t.idle);
    return answer(`models=${can}`);
  }
  const rows = [...t.idle, ...replayed(repo, t), ...t.checks.map((c) => followed(repo, c))];
  tell(rows);
  return answer(`said=${['broken', 'unchecked', 'clear'].find((s) => rows.some((r) => r.said === s)) ?? 'unchecked'}`);
});
