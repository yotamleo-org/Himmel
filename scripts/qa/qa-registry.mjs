import { existsSync, readdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { HERE, REPO, SHA256, fail, isObject, readJson } from './qa-lib.mjs';

export const REGISTRY = join(HERE, 'model-registry.json');
const MODEL_KEYS = ['id', 'spec', 'config', 'sha256', 'expect', 'violates', 'controls', 'synced', 'replay', 'flags', 'report_target'];
const plain = (p) => typeof p === 'string' && p !== '' && !p.startsWith('/') && !p.split('/').some((s) => s === '' || s === '.' || s === '..');

const toMap = (list, field) => (Array.isArray(list) ? Object.fromEntries(list.map((x) => [x?.path, x?.[field]])) : null);
const toList = (map, field) => Object.entries(map).map(([path, value]) => ({ path, [field]: value }));

export function saveRegistry(reg, path) {
  const models = reg.models.map((m) => ({ ...m, sha256: toList(m.sha256, 'sha256'), synced: { ...m.synced, blobs: toList(m.synced.blobs, 'blob') } }));
  writeFileSync(path, `${JSON.stringify({ ...reg, models }, null, 2)}\n`);
}

export function loadRegistry(path = REGISTRY) {
  const reg = readJson(path);
  if (!isObject(reg) || reg.v !== 1 || !Array.isArray(reg.models) || !Array.isArray(reg.not_registered)) fail(`${path}: not a v1 model registry`);
  if (!isObject(reg.tlc) || !SHA256.test(reg.tlc.sha256 ?? '')) fail(`${path}: tlc.sha256 is missing`);
  const ids = new Set();
  for (const m of reg.models) {
    const bad = (why) => fail(`${path}: model ${m?.id ?? '?'}: ${why}`);
    if (!isObject(m) || !/^[a-z0-9-]+$/.test(m.id ?? '')) bad('bad id');
    if (ids.has(m.id)) bad('duplicate id');
    ids.add(m.id);
    for (const k of Object.keys(m)) if (!MODEL_KEYS.includes(k)) bad(`unknown field ${k}`);
    m.sha256 = toMap(m.sha256, 'sha256');
    if (isObject(m.synced)) m.synced.blobs = toMap(m.synced.blobs, 'blob');
    if (!['holds', 'witness'].includes(m.expect)) bad('expect is holds or witness');
    if (!isObject(m.synced?.blobs) || Object.keys(m.synced.blobs).length === 0) bad('no source path');
    for (const p of [m.spec, m.config, ...m.controls.flatMap((c) => [c.spec, c.config]), ...Object.keys(m.synced.blobs)]) if (!plain(p)) bad(`not a relative path: ${p}`);
    for (const p of [m.spec, m.config, ...m.controls.flatMap((c) => [c.spec, c.config])]) if (!SHA256.test(m.sha256?.[p] ?? '')) bad(`no sha256 for ${p}`);
    if (Object.keys(m.sha256).some((p) => p.startsWith('scripts/') && p.includes('*'))) bad('a model file in this repository is named without a wildcard');
    for (const r of m.replay) if (!Array.isArray(r.cmd) || r.cmd.length === 0 || r.cmd.some((a) => typeof a !== 'string')) bad('a replay needs a cmd list');
  }
  return reg;
}

export const sourcesOf = (model) => Object.keys(model.synced.blobs);

export const watchedPaths = (model) => [...sourcesOf(model), ...Object.keys(model.sha256).filter((p) => p.startsWith('scripts/'))];

/** Does a source of a path check, a file or a folder that ends with a slash, hold this path. */
export const covers = (source, path) => (source.endsWith('/') ? path.startsWith(source) : path === source);

export function modelsFor(reg, paths) {
  const set = new Set(paths);
  return reg.models.map((model) => ({ model, matched: watchedPaths(model).filter((p) => set.has(p)) })).filter((x) => x.matched.length > 0);
}

const segment = (s) => new RegExp(`^${s.split('*').map((x) => x.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('.*')}$`);

export function resolveInput(pattern, bucket, root = REPO) {
  let dirs = [pattern.startsWith('scripts/') ? root : bucket];
  if (!dirs[0]) return null;
  for (const seg of pattern.split('/')) {
    dirs = dirs.flatMap((d) => {
      if (!seg.includes('*')) return existsSync(join(d, seg)) ? [join(d, seg)] : [];
      return existsSync(d) ? readdirSync(d).filter((n) => segment(seg).test(n)).map((n) => join(d, n)) : [];
    });
  }
  if (dirs.length > 1) fail(`${pattern} matches ${dirs.length} files`);
  return dirs[0] ?? null;
}

const globRe = (p) => new RegExp(`^${p.split('**').map((half) => half.split('*').map((x) => x.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('[^/]*')).join('.*')}$`);

export function auditBucket(reg, bucket) {
  const known = [...reg.models.flatMap((m) => [m.spec, ...m.controls.map((c) => c.spec)]), ...reg.not_registered.map((r) => r.spec)].map(globRe);
  const found = ['model-check', 'specs'].filter((d) => existsSync(join(bucket, d)))
    .flatMap((d) => readdirSync(join(bucket, d), { recursive: true }).map((f) => `${d}/${f}`)).filter((f) => f.endsWith('.tla')).sort();
  const missing = reg.models.flatMap((m) => Object.keys(m.sha256)).filter((p, i, a) => a.indexOf(p) === i && resolveInput(p, bucket) === null);
  return { found: found.length, unregistered: found.filter((f) => !known.some((r) => r.test(f))), missing };
}
