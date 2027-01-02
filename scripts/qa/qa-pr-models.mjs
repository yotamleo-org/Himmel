#!/usr/bin/env node
/* usage: qa-pr-models.mjs pick|run --base <rev> --head <rev> [--repo <dir>] [--require-box]
pick: does the change touch a formal model that can run here (models=true|false). run: runs them (said=clear|broken|old|unchecked).
Both write their answer to GITHUB_OUTPUT too. exit 0 answered, 2 error */
import { spawnSync } from 'node:child_process';
import { appendFileSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { HERE, blobOf, cli, diffPaths, fail, git, parseFlags } from './qa-lib.mjs';
import { loadRegistry, modelsFor, sourcesOf } from './qa-registry.mjs';

const REGISTRY = 'scripts/qa/model-registry.json';
const FROM_REPLAY = { 'CLEAR-BOUNDED': 'clear', CONFIRMED: 'broken' };
const FROM_EXIT = { 0: 'clear', 1: 'broken', 4: 'old' };
const TITLE = { clear: 'holds', broken: 'BROKEN', old: 'OLD', outside: 'NOT CHECKED', unchecked: 'NOT CHECKED' };
const MARK = { clear: '- ', broken: '::error title=formal model::', old: '::error title=formal model::', outside: '::warning title=formal model::', unchecked: '::warning title=formal model::' };
const OUTSIDE = 'its model is not in this repository';
const GONE = 'this change takes its entry out of the registry';
const covers = (source, path) => (source.endsWith('/') ? path.startsWith(source) : path === source);

function registryAt(repo, commit) {
  if (blobOf(repo, commit, REGISTRY) === null) return { models: [] };
  const dir = mkdtempSync(join(tmpdir(), 'qa-pr-models-'));
  try {
    writeFileSync(join(dir, 'models.json'), git(repo, ['cat-file', 'blob', `${commit}:${REGISTRY}`], { raw: true }));
    return loadRegistry(join(dir, 'models.json'));
  } finally { rmSync(dir, { recursive: true, force: true }); }
}

const quoted = (log) => log.replace(/^/gm, '| ').replaceAll('##[', '## [');

function whyNot(model, old, paths) {
  if (!model) return GONE;
  if (old && sourcesOf(old).some((p) => paths.includes(p) && !sourcesOf(model).includes(p))) return 'this change takes a file it touches off its list';
  if (!model.spec.startsWith('scripts/')) return old?.spec.startsWith('scripts/') ? 'this change moves its model out of the repository' : OUTSIDE;
  return model.replay.length === 0 ? 'it has no replay on the real code' : null;
}

function touched(repo, base, head) {
  const diff = diffPaths(repo, base, head);
  const paths = diff.changes.flatMap((c) => c.paths);
  const registry = registryAt(repo, diff.head);
  const before = paths.includes(REGISTRY) ? registryAt(repo, diff.base) : registry;
  const hit = new Set([registry, before].flatMap((r) => modelsFor(r, paths)).map((x) => x.model.id));
  const known = new Map(before.models.map((m) => [m.id, JSON.stringify(m)]));
  for (const m of registry.models) if (known.get(m.id) !== JSON.stringify(m)) hit.add(m.id);
  const models = [...hit].map((id) => ({ id, why: whyNot(registry.models.find((m) => m.id === id), before.models.find((m) => m.id === id), paths) }));
  const now = registry.path_checks ?? [];
  const followed = new Set([...now, ...(before.path_checks ?? [])].filter((c) => paths.some((p) => c.sources.some((s) => covers(s, p)))).map((c) => c.id));
  const gone = [...followed].filter((id) => !now.some((c) => c.id === id)).map((id) => ({ id, why: GONE }));
  return {
    base: diff.base, head: diff.head,
    idle: [...models, ...gone].filter((m) => m.why).map((m) => ({ id: m.id, said: m.why === OUTSIDE ? 'outside' : 'unchecked', why: m.why })),
    moved: new Map(registry.models.map((m) => [m.id, sourcesOf(m).filter((p) => blobOf(repo, diff.head, p) !== m.synced.blobs[p])])),
    replays: models.filter((m) => !m.why).map((m) => m.id),
    checks: now.filter((c) => followed.has(c.id)),
  };
}

function replayed(repo, t, box) {
  if (t.replays.length === 0) return [];
  const out = mkdtempSync(join(tmpdir(), 'qa-pr-models-'));
  try { return replayedInto(out, repo, t, box); } finally { rmSync(out, { recursive: true, force: true }); }
}

function replayedInto(out, repo, { base, head, moved, replays }, box) {
  const args = [...(box ? ['--require-box'] : []), '--out', out, '--repo', repo, '--registry', join(repo, REGISTRY), '--base', base, '--head', head, '--anchor', head, '--budget-s', '900', '--json', '--model', ...replays];
  const r = spawnSync(process.execPath, [join(HERE, 'qa-model-replay.mjs'), ...args], { encoding: 'utf8' });
  process.stderr.write(quoted(r.stderr));
  const old = (id) => moved.get(id).length > 0 && { id, said: 'old', why: `its code has moved: ${moved.get(id).join(' ')}. Read the model against it, change the model if a step differs, then commit what this writes: node scripts/qa/qa-model-replay.mjs sync --model ${id} --note "<what you read>"` };
  let models;
  try { models = JSON.parse(r.stdout).models; } catch {
    const why = `the replay gave no answer: ${r.stderr.trim().split('\n').pop()}`;
    return replays.map((id) => old(id) || { id, said: 'unchecked', why });
  }
  return models.map((m) => {
    const said = FROM_REPLAY[m.verdict] ?? 'unchecked';
    if (said !== 'broken') return old(m.id) || { id: m.id, said, why: m.reason };
    const { model, repro } = JSON.parse(readFileSync(m.bundle, 'utf8'));
    const why = `${m.reason}; ${repro.actual}`;
    return model.status === 'infra' || model.controls.some((c) => c !== 'witness') ? old(m.id) || { id: m.id, said: 'unchecked', why: `the model checker gave no full result; ${why}` } : { id: m.id, said, why };
  });
}

function followed(repo, check) {
  const r = spawnSync(check.cmd[0], check.cmd.slice(1), { cwd: repo, encoding: 'utf8', env: { ...process.env, GITHUB_OUTPUT: '', GITHUB_STEP_SUMMARY: '' }, timeout: 900_000, maxBuffer: 64 * 1024 * 1024 });
  process.stdout.write(`${quoted(`${r.stdout}${r.stderr}`)}\n`);
  const said = FROM_EXIT[r.status] ?? 'unchecked';
  if (said === 'clear') return { id: check.id, said, why: 'the real code stops every bad path of the model' };
  const lines = `${r.stdout}\n${r.stderr}`.split('\n').filter(Boolean);
  const named = lines.filter((l) => /^(FAIL|OLD|NO ANSWER) - /.test(l));
  const why = (named.length > 0 ? named : lines.slice(-1)).join('; ');
  return { id: check.id, said, why: why || `${check.cmd.join(' ')} ended with ${r.status ?? r.signal}` };
}

function tell(rows) {
  for (const { id, said, why } of rows) {
    const text = `${id}: ${TITLE[said]}: ${why.slice(0, 600)}`.replace(/\s+/g, ' ').replaceAll('##[', '## [');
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
  const o = parseFlags(argv, { value: ['base', 'head', 'repo'], bool: ['require-box'] });
  if (!['pick', 'run'].includes(mode) || !o.base || !o.head) fail('usage: qa-pr-models.mjs pick|run --base <rev> --head <rev> [--repo <dir>] [--require-box]');
  const repo = resolve(o.repo ?? process.cwd());
  const t = touched(repo, o.base, o.head);
  const can = t.replays.length + t.checks.length > 0;
  if (mode === 'pick') {
    if (!can) tell(t.idle);
    return answer(`models=${can}`);
  }
  const rows = [...t.idle, ...replayed(repo, t, o['require-box']), ...t.checks.map((c) => followed(repo, c))];
  tell(rows);
  return answer(`said=${['broken', 'old', 'unchecked', 'clear'].find((s) => rows.some((r) => r.said === s)) ?? 'unchecked'}`);
});
