#!/usr/bin/env node
/*
# standalone-cli: chief — recheck the TLA+ models a change touches and replay them on the real code
usage: qa-model-replay.mjs (--base <rev> --head <rev> | --files <path>...) [--model <id>...] [--bucket <dir>] [--out <dir>] [--pr <n> | --budget-s <n>] [--anchor <rev>] [--require-box] [--json] | inputs --base <rev> --head <rev> --out <new dir> [--repo <dir>] [--bucket <dir>] | audit --bucket <dir> | sync --model <id> --note <text> [--bucket <dir>]; exit 0 clear or out, 1 confirmed defect, 2 preexisting, model-only, inconclusive or error */
import { spawnSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, join, relative, resolve } from 'node:path';
import { REPO, atStop, blobOf, cli, commitOf, fail, git, mapLimit, parseFlags, runBounded, sha256 } from './qa-lib.mjs';
import { locked } from './qa-ledger.mjs';
import { validateBundle } from './qa-verdict.mjs';
import { selectInput } from './qa-select.mjs';
import { REGISTRY, auditBucket, loadRegistry, modelsFor, resolveInput, saveRegistry, sourcesOf } from './qa-registry.mjs';
import { isConfirmed, replayer, sandbox } from './qa-replay-side.mjs';
import { checkModel, toolchain } from './qa-tlc.mjs';

export const EXIT = { 'CLEAR-BOUNDED': 0, OUT: 0, CONFIRMED: 1, PREEXISTING: 2, 'MODEL-ONLY': 2, INCONCLUSIVE: 2 };
const VERSUS = { pass: 'CONFIRMED', breach: 'PREEXISTING' };

function decideReplay(tlc, broken) {
  if (broken.outcome === 'breach') {
    const verdict = VERSUS[broken.base?.outcome];
    if (verdict) return { verdict, reason: `${broken.cmd} breaks twice on head and the base run is ${broken.base.outcome}` };
    return { verdict: 'INCONCLUSIVE', reason: broken.base?.outcome === 'other-breach' ? `${broken.cmd} breaks on both sides, but not on the same assertions` : `${broken.cmd} breaks on head, but no base run says which side broke it`, infra: broken.base?.infra };
  }
  if (broken.outcome === 'flaky') return { verdict: 'INCONCLUSIVE', reason: `${broken.cmd} broke once, and the second run did not repeat that failure` };
  if (tlc.status === 'witness') return { verdict: 'MODEL-ONLY', reason: `${tlc.rules[0]} breaks in the model and was not replayed: ${broken.lines[0]}`, infra: broken.infra, replay: 'not-replayed' };
  return { verdict: 'INCONCLUSIVE', reason: `the real-code replay did not run: ${broken.lines[0]}`, infra: broken.infra };
}

const brokenOf = (steps) => steps.find(isConfirmed) ?? steps.find((s) => s.outcome === 'breach') ?? steps.find((s) => s.outcome !== 'pass');

export function decide({ model, tlc, drift, steps }) {
  const broken = brokenOf(steps);
  if (broken && isConfirmed(broken)) return decideReplay(tlc, broken);
  if (tlc.status === 'infra') return { verdict: 'INCONCLUSIVE', reason: tlc.detail, infra: tlc.infra };
  const idle = tlc.controls.findIndex((c) => c.status !== 'witness');
  if (idle >= 0) {
    const c = tlc.controls[idle];
    return { verdict: 'INCONCLUSIVE', reason: `planted control ${idle + 1} no longer breaks, so the model proves nothing`, infra: c.infra };
  }
  if (broken) return decideReplay(tlc, broken);
  if (tlc.status === 'witness') {
    const known = tlc.rules.every((r) => model.violates.includes(r)) ? 'known' : 'NEW';
    if (steps.length === 0) return { verdict: 'MODEL-ONLY', reason: `${known} witness ${tlc.rules[0]}, and no replay is registered`, replay: 'not-replayed' };
    return { verdict: 'MODEL-ONLY', reason: `${known} witness ${tlc.rules[0]} does not reproduce on the real code`, replay: 'refuted' };
  }
  if (steps.length === 0) return { verdict: 'INCONCLUSIVE', reason: 'the model holds, but no real-code replay is registered' };
  if (tlc.controls.length === 0) return { verdict: 'INCONCLUSIVE', reason: 'the model holds, but it has no planted control' };
  if (drift.length > 0) return { verdict: 'INCONCLUSIVE', reason: `the model was last matched to older code: ${drift.join(' ')}; re-read it, then run sync` };
  return { verdict: 'CLEAR-BOUNDED', reason: 'the model holds, its controls break and the real-code replay passes' };
}

function keep(out, files) {
  const kept = [];
  for (const f of files.filter((x) => x && existsSync(x))) {
    const name = `${kept.length + 1}-${basename(f)}`;
    copyFileSync(f, join(out, name));
    kept.push({ path: name, sha256: sha256(readFileSync(f)) });
  }
  return kept;
}

export function bundleFor({ model, matched, tlc, drift, steps, ctx, started, out }) {
  const d = decide({ model, tlc, drift, steps });
  const broken = brokenOf(steps);
  const last = broken ?? steps.at(-1);
  const breach = ['CONFIRMED', 'PREEXISTING'].includes(d.verdict);
  const ran = steps.flatMap((s) => [...s.runs, s.base]).filter((r) => r?.boxed !== undefined);
  const ended = new Date();
  const b = {
    v: 1, kind: 'qa-verdict', run_id: `replay-${ctx.head.slice(0, 12)}-${model.id}-${started.getTime()}`, ts: ended.toISOString(), phase: 'live', pr: ctx.pr, base: ctx.base, head: ctx.head, level: 'Q2',
    trigger: { rule: `model:${model.id}`, matched }, class: 'ordering', verdict: d.verdict, reason: d.reason,
    model: { id: model.id, expect: model.expect, status: tlc.status, rules: tlc.rules ?? [], states: tlc.states ?? null, witness: tlc.status === 'witness' ? `${tlc.rules[0]} breaks` : null, replay: d.replay ?? (breach ? 'reproduced' : null), drift, controls: tlc.controls.map((c) => c.status) },
    bounds: `${model.config}; ${tlc.states ?? '?'} distinct states${ran.length === 0 ? '' : `; replay ${ran.every((r) => r.boxed) ? 'without network or the home directory' : 'NOT sandboxed'}`}`,
    artifacts: keep(out, [tlc.log, tlc.report_log, ...tlc.controls.map((c) => c.log), ...steps.flatMap((s) => [...s.runs, s.base].map((r) => r?.log))]),
    timing: { started: started.toISOString(), ended: ended.toISOString(), wall_s: (ended - started) / 1000 }, cost: { usd: 0, tokens: 0, vm_hours: 0 },
  };
  if (d.infra) b.infra = d.infra;
  if (last) b.repro = { cmd: last.cmd, expected: 'exit 0, every assertion holds', actual: last.lines.slice(0, 5).join(' | ') || 'exit 0, every assertion holds', runs: last.runs.map((r) => ({ outcome: r.outcome, exit: r.exit ?? null })) };
  if (breach) {
    b.root = `${model.id}.${sha256([broken.cmd, ...[...broken.keys].sort()].join('\n')).slice(0, 12)}`;
    b.oracle = `the registered contract of ${model.id}, checked by ${broken.cmd}`;
    b.base_run = broken.base.outcome;
    b.control = { cmd: broken.cmd, side: 'base', passed: broken.base.outcome === 'pass', observed: `base run: ${broken.base.outcome}` };
  } else if (d.verdict === 'CLEAR-BOUNDED') {
    b.control = { cmd: `tlc -config ${model.controls[0].config}`, passed: true, observed: `${tlc.controls[0].rules[0]} breaks with the fault planted` };
  }
  writeFileSync(join(out, 'bundle.json'), `${JSON.stringify(b, null, 2)}\n`, { mode: 0o600 });
  const errors = validateBundle(b, out);
  if (errors.length > 0) fail(`${model.id}: the bundle is invalid: ${errors.join('; ')}`);
  return b;
}

const REPORT = { 0: { status: 'holds' }, 1: { status: 'witness' }, 3: { status: 'infra', infra: 'java-absent', detail: 'model-check-report.sh found no Java' } };

export function withReport(direct, report) {
  const kept = { log: direct.log, report_log: report.log, controls: direct.controls, started: direct.started };
  if (report.status === direct.status) return { ...direct, ...kept };
  if (report.status === 'infra') return { ...report, ...kept };
  return { status: 'infra', infra: 'tlc-error', detail: `the direct TLC run says ${direct.status} and model-check-report.sh says ${report.status}`, ...kept };
}

export async function reportModel({ model, bucket, root, pr, dir, script = join(REPO, 'scripts/handover/chief-kit/model-check-report.sh') }) {
  const spec = resolveInput(model.spec, bucket, root);
  if (spec === null) return { status: 'infra', infra: 'model-absent', detail: `${model.spec} is not on this machine`, log: null };
  mkdirSync(dir, { recursive: true });
  const log = join(dir, 'model-check-report.log');
  const r = await runBounded(['bash', script, String(pr), model.report_target, spec, join(dirname(spec), 'view.mjs')], { cwd: REPO, env: process.env, timeoutS: 420, log });
  return { ...(REPORT[r.exit] ?? { status: 'infra', infra: 'tlc-incomplete', detail: `model-check-report.sh exit ${r.exit}` }), log };
}

function driftOf(model, repo, head) {
  return sourcesOf(model).filter((p) => blobOf(repo, head, p) !== model.synced.blobs[p]);
}

function modelsAt(repo, commit, models, dir) {
  for (const p of new Set(models.flatMap((m) => Object.keys(m.sha256)).filter((x) => x.startsWith('scripts/')))) {
    if (blobOf(repo, commit, p) === null) continue;
    mkdirSync(dirname(join(dir, p)), { recursive: true });
    writeFileSync(join(dir, p), git(repo, ['cat-file', 'blob', `${commit}:${p}`], { raw: true }));
  }
  return dir;
}

/** A run for a change reads this repository's model files from main's commit, never from the change. */
function mainModels(ctx, models, dir) {
  if (ctx.anchor) return modelsAt(ctx.repo, ctx.anchor, models, dir);
  if (!models.some((m) => Object.keys(m.sha256).some((p) => p.startsWith('scripts/')))) return dir;
  return modelsAt(REPO, commitOf(REPO, 'HEAD'), models, dir);
}

const changedModelFiles = (model, ctx) => (ctx.base === null ? [] : Object.keys(model.sha256).filter((p) => p.startsWith('scripts/') && blobOf(ctx.repo, ctx.base, p) !== blobOf(ctx.repo, ctx.head, p)));

async function checkAll({ picked, registry, ctx, out, work, requireBox }) {
  const tools = await toolchain(registry.tlc, work);
  const root = mainModels(ctx, picked.map((p) => p.model), join(work, 'main-models'));
  const checks = await mapLimit(picked, 2, async ({ model }) => {
    const started = new Date();
    const dir = join(work, 'tlc', model.id);
    const direct = await checkModel({ model, bucket: ctx.bucket, root, tools, limits: registry.tlc, dir, until: ctx.until });
    if (ctx.pr === null || !model.report_target || direct.status === 'infra') return { started, tlc: direct };
    return { started, tlc: withReport(direct, await reportModel({ model, bucket: ctx.bucket, root, pr: ctx.pr, dir })) };
  });
  const replay = replayer({ repo: ctx.repo, base: ctx.base, head: ctx.head, work, settings: registry.replay, until: ctx.until, requireBox });
  const bundles = [];
  for (const [i, { model, matched }] of picked.entries()) {
    const { started, tlc } = checks[i];
    const steps = await replay(model);
    const dir = join(out, model.id);
    const b = bundleFor({ model, matched, tlc, drift: driftOf(model, ctx.repo, ctx.head), steps, ctx, started, out: dir });
    bundles.push({ id: model.id, verdict: b.verdict, reason: b.reason, infra: b.infra ?? steps.map((s) => s.infra ?? s.base?.infra).find(Boolean) ?? null, bundle: join(dir, 'bundle.json'), started: tlc.started === true, file: tlc.file ?? null, files: tlc.started ? model.sha256 : null, changed: changedModelFiles(model, ctx) });
  }
  return bundles;
}

export const overall = (verdicts) => ['CONFIRMED', 'INCONCLUSIVE', 'MODEL-ONLY', 'PREEXISTING', 'CLEAR-BOUNDED'].find((v) => verdicts.includes(v)) ?? 'OUT';

function handoverBucket() {
  const script = '. scripts/lib/handover-path.sh && . scripts/lib/user-slug.sh && . scripts/lib/load-dotenv.sh && load_dotenv --root "$(_load_dotenv_primary_for "$PWD")" HANDOVER_DIR USER_SLUG && printf "%s/%s/himmel" "$(handover_root)" "$(user_slug)"';
  const r = spawnSync('bash', ['-c', script], { cwd: REPO, encoding: 'utf8' });
  const path = r.status === 0 ? r.stdout.trim() : '';
  return path.startsWith('/') && existsSync(path) ? path : null;
}

function context(o) {
  const repo = resolve(o.repo ?? process.cwd());
  const input = selectInput(o, repo);
  if (o.pr !== undefined && !/^[1-9][0-9]*$/.test(o.pr)) fail('--pr is a pull request number');
  if (o['budget-s'] !== undefined && (o.pr !== undefined || !/^[1-9][0-9]*$/.test(o['budget-s']))) fail('--budget-s is a number of seconds and does not go with --pr');
  const until = o['budget-s'] ? Date.now() + Number(o['budget-s']) * 1000 : Infinity;
  const ctx = { until, repo, base: input.base, head: input.head, paths: input.paths, pr: o.pr ? Number(o.pr) : null, bucket: o.bucket ? resolve(o.bucket) : handoverBucket(), anchor: o.anchor ? commitOf(repo, o.anchor) : null };
  if (o.files) {
    if (o.files.length > 0 && git(repo, ['status', '--porcelain', '--', ...o.files.map((f) => `:(literal)${f}`)]) !== '') fail('commit the listed files first: the evidence is bound to a commit');
    ctx.head = commitOf(repo, 'HEAD');
    const main = ['refs/remotes/origin/main', 'refs/heads/main'].find((r) => git(repo, ['for-each-ref', '--format=%(refname)', r]) !== '');
    try { ctx.base = main ? git(repo, ['merge-base', main, 'HEAD']) : null; } catch { ctx.base = null; }
  }
  return ctx;
}

function choose(registry, paths, wanted) {
  for (const id of wanted ?? []) if (!registry.models.some((m) => m.id === id)) fail(`no registered model ${id}`);
  const hit = modelsFor(registry, paths);
  if (!wanted) return hit;
  return registry.models.filter((m) => wanted.includes(m.id)).map((model) => hit.find((h) => h.model === model) ?? { model, matched: [] });
}

/** The caller's TMPDIR when it is on disk, else the station's disk scratch root, else the system's temp folder. */
function scratchRoot() {
  const ask = '. "$1" || exit; if [ -n "${TMPDIR:-}" ] && ! himmel_tmp_ram "$TMPDIR"; then printf "%s" "$TMPDIR"; else himmel_tmp_root; fi';
  const r = spawnSync('bash', ['-c', ask, 'qa-model-replay', join(REPO, 'scripts/lib/himmel-tmp.sh')], { encoding: 'utf8' });
  const root = r.status === 0 ? r.stdout.trim() : tmpdir();
  mkdirSync(root, { recursive: true, mode: 0o700 });
  return root;
}

function claim(dir) {
  try { mkdirSync(dir, { mode: 0o700 }); } catch (e) {
    if (e.code !== 'EEXIST') throw e;
    fail(`${dir} is already there: name a new --out`);
  }
}

async function run(argv) {
  const o = parseFlags(argv, { value: ['base', 'head', 'repo', 'bucket', 'out', 'registry', 'pr', 'budget-s', 'anchor'], list: ['files', 'model'], bool: ['json', 'require-box'] });
  const registry = loadRegistry(o.registry);
  const ctx = context(o);
  const picked = choose(registry, ctx.paths, o.model);
  const result = { v: 1, verdict: 'OUT', exit: 0, base: ctx.base, head: ctx.head, out: null, models: [] };
  if (picked.length > 0) {
    const scratch = scratchRoot();
    const out = o.out ? resolve(o.out) : mkdtempSync(join(scratch, 'qa-replay-'));
    mkdirSync(out, { recursive: true, mode: 0o700 });
    for (const { model } of picked) claim(join(out, model.id));
    const work = mkdtempSync(join(scratch, 'qa-work-'));
    atStop.add(() => { for (const d of o.out ? [work] : [work, out]) rmSync(d, { recursive: true, force: true, maxRetries: 5 }); });
    try {
      if (o['require-box'] && sandbox({ writable: [work], readable: [] }) === null) fail('no box without a network can be made here: nothing of the change was started');
      result.models = await checkAll({ picked, registry, ctx, out, work, requireBox: o['require-box'] === true });
      result.verdict = overall(result.models.map((m) => m.verdict));
      result.exit = EXIT[result.verdict];
      result.out = out;
    } finally { rmSync(work, { recursive: true, force: true }); }
  }
  if (o.json) process.stdout.write(`${JSON.stringify(result)}\n`);
  else {
    for (const m of result.models) process.stdout.write(`${m.verdict} ${m.id}: ${m.reason}\n`);
    process.stdout.write(`qa-model-replay: verdict=${result.verdict} exit=${result.exit} models=${result.models.length}${result.out ? ` out=${result.out}` : ''}\n`);
  }
  return result.exit;
}

/** Copies out exactly the files that the covering models' entries name outside this repository, each only with its registered sum. */
function inputs(argv) {
  const o = parseFlags(argv, { value: ['base', 'head', 'repo', 'bucket', 'registry', 'out'] });
  if (!o.base || !o.head || !o.out) fail('inputs needs --base, --head and --out');
  const registry = loadRegistry(o.registry);
  const picked = modelsFor(registry, selectInput(o, resolve(o.repo ?? process.cwd())).paths);
  const bucket = o.bucket ? resolve(o.bucket) : handoverBucket();
  const out = resolve(o.out);
  claim(out);
  try {
    for (const { model } of picked) {
      for (const [pattern, want] of Object.entries(model.sha256)) {
        if (pattern.startsWith('scripts/')) continue;
        const path = resolveInput(pattern, bucket) ?? fail(`${pattern} is not on this machine`);
        const bytes = readFileSync(path);
        if (sha256(bytes) !== want) fail(`${pattern} is not the registered version`);
        const to = join(out, relative(bucket, path));
        mkdirSync(dirname(to), { recursive: true, mode: 0o700 });
        writeFileSync(to, bytes, { mode: 0o600 });
      }
    }
  } catch (e) {
    rmSync(out, { recursive: true, force: true });
    throw e;
  }
  return 0;
}

function audit(argv) {
  const o = parseFlags(argv, { value: ['bucket', 'registry', 'repo'] });
  const bucket = o.bucket ? resolve(o.bucket) : handoverBucket();
  if (bucket === null || !existsSync(bucket)) fail('no state bucket: pass --bucket');
  const registry = loadRegistry(o.registry);
  const r = auditBucket(registry, bucket);
  const repo = resolve(o.repo ?? REPO);
  const head = commitOf(repo, 'HEAD');
  const stale = registry.models.map((m) => [m.id, driftOf(m, repo, head)]).filter(([, moved]) => moved.length > 0);
  for (const [id, moved] of stale) process.stdout.write(`stale ${id}: ${moved.join(' ')}\n`);
  for (const f of r.unregistered) process.stdout.write(`unregistered ${f}\n`);
  for (const f of r.missing) process.stdout.write(`missing ${f}\n`);
  process.stdout.write(`qa-model-replay: ${r.found} model files, ${r.unregistered.length} unregistered, ${r.missing.length} missing, ${stale.length} stale\n`);
  return r.unregistered.length + r.missing.length > 0 ? 2 : 0;
}

export function recordSync(path, model, synced) {
  locked(path, () => {
    const latest = loadRegistry(path);
    const entry = latest.models.find((m) => m.id === model.id);
    if (JSON.stringify(entry) !== JSON.stringify(model)) fail(`${model.id} changed while sync ran: run it again`);
    entry.synced = synced;
    saveRegistry(latest, path);
  });
}

async function sync(argv) {
  const o = parseFlags(argv, { value: ['model', 'note', 'bucket', 'registry', 'repo'] });
  const path = o.registry ?? REGISTRY;
  const registry = loadRegistry(path);
  const model = registry.models.find((m) => m.id === o.model) ?? fail(`no registered model ${o.model}`);
  if ((o.note ?? '').trim().length < 20) fail('--note says what was re-read and what still matches, in 20 characters or more');
  const repo = resolve(o.repo ?? process.cwd());
  const head = commitOf(repo, 'HEAD');
  const work = mkdtempSync(join(scratchRoot(), 'qa-sync-'));
  atStop.add(() => rmSync(work, { recursive: true, force: true, maxRetries: 5 }));
  try {
    const tools = await toolchain(registry.tlc, work);
    const root = modelsAt(repo, head, [model], join(work, 'head-models'));
    const tlc = await checkModel({ model, root, bucket: o.bucket ? resolve(o.bucket) : handoverBucket(), tools, limits: registry.tlc, dir: join(work, 'tlc') });
    const steps = tlc.status === 'infra' ? [] : await replayer({ repo, base: null, head, work, settings: registry.replay })(model);
    const d = decide({ model, tlc, drift: [], steps });
    process.stdout.write(`${d.verdict} ${model.id}: ${d.reason}\n`);
    if (d.verdict !== 'CLEAR-BOUNDED') return 2;
    recordSync(path, model, { commit: head, blobs: Object.fromEntries(sourcesOf(model).map((p) => [p, blobOf(repo, head, p)])), note: o.note.trim() });
    return 0;
  } finally { rmSync(work, { recursive: true, force: true }); }
}

await cli(import.meta, (argv) => {
  if (argv[0] === 'inputs') return inputs(argv.slice(1));
  if (argv[0] === 'audit') return audit(argv.slice(1));
  if (argv[0] === 'sync') return sync(argv.slice(1));
  return run(argv);
});
