import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const { loadSupportedModels, validateSchema } = createRequire(import.meta.url)('../lib/supported-models.cjs');

const FRONTIER_PATH = fileURLToPath(new URL('./frontier.json', import.meta.url));
const readFrontierFile = () => JSON.parse(readFileSync(FRONTIER_PATH, 'utf8'));

const OVERLAY_KEYS = new Set(['version', 'bands', 'lines', 'models', 'frontier']);
const POINT_KEYS = new Set(['model', 'effort', 'effort_source', 'benchmark', 'score', 'cost_per_task_usd', 'source', 'retrieved', 'vendor_sourced', 'kinds']);
const POINT_EFFORTS = new Set([null, 'top', 'low', 'medium', 'high', 'xhigh', 'max', 'persistent']);
const EFFORT_SOURCES = new Set(['stated', 'vendor-claim', 'top', 'unstated']);
const isPlainObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const prefixOf = (line) => line.slice(0, line.indexOf(':'));
const isText = (v) => typeof v === 'string' && v !== '';
const isPositive = (v) => Number.isFinite(v) && v > 0;

export function pointProblem(p, benchmarks) {
  if (!isPlainObject(p)) return 'is not an object';
  const unknown = Object.keys(p).find((k) => !POINT_KEYS.has(k));
  if (unknown) return `has the unknown key ${unknown}`;
  if (!isText(p.model)) return 'has no model';
  if (!POINT_EFFORTS.has(p.effort)) return `has the effort ${JSON.stringify(p.effort)}`;
  if (!EFFORT_SOURCES.has(p.effort_source)) return `has the effort_source ${JSON.stringify(p.effort_source)}`;
  if (!isText(p.benchmark) || !Object.hasOwn(benchmarks, p.benchmark)) return `names the unknown benchmark ${JSON.stringify(p.benchmark)}`;
  if (!isPositive(p.score)) return 'has a score that is not a number above 0';
  if (p.cost_per_task_usd !== null && !isPositive(p.cost_per_task_usd)) return 'has a cost_per_task_usd that is neither null nor a number above 0';
  if (!isText(p.source) || !/^\d{4}-\d{2}-\d{2}$/.test(p.retrieved)) return 'has no source or retrieved date';
  if (typeof p.vendor_sourced !== 'boolean') return 'has no boolean vendor_sourced';
  if (p.kinds !== undefined && !(Array.isArray(p.kinds) && p.kinds.every(isText))) return 'has kinds that is not a list of kinds';
  return null;
}

const pointKey = (p) => JSON.stringify([p.model, p.effort, p.benchmark]);

export function shadowedPoints(points) {
  const independent = new Set(points.filter((p) => p.vendor_sourced === false).map(pointKey));
  return points.filter((p) => p.vendor_sourced === true && independent.has(pointKey(p)));
}

function overlayPoints(frontier) {
  if (frontier === undefined) return [];
  if (!isPlainObject(frontier) || Object.keys(frontier).some((k) => k !== 'points') || !Array.isArray(frontier.points)) return null;
  if (!frontier.points.length) return [];
  const { benchmarks } = readFrontierFile();
  return frontier.points.every((p) => pointProblem(p, benchmarks) === null) ? frontier.points : null;
}

function mergeBy(key, shipped, extra) {
  const out = new Map(shipped.map((e) => [e[key], e]));
  for (const e of extra) out.set(e[key], { ...out.get(e[key]), ...e });
  return [...out.values()];
}

function mergeOverlay(data, overlay) {
  if (!isPlainObject(overlay) || Object.keys(overlay).some((k) => !OVERLAY_KEYS.has(k))) return null;
  if (overlay.version !== undefined && overlay.version !== 1) return null;
  const { bands = [], models = [], lines = {} } = overlay;
  if (!Array.isArray(bands) || !Array.isArray(models) || !isPlainObject(lines)) return null;
  if (![...bands, ...models].every(isPlainObject) || !Object.values(lines).every(isPlainObject)) return null;
  const merged = {
    ...data,
    bands: mergeBy('name', data.bands ?? [], bands).sort((a, b) => a.from - b.from),
    lines: { ...data.lines },
    models: mergeBy('id', data.models, models),
  };
  for (const [name, line] of Object.entries(lines)) merged.lines[name] = { ...merged.lines[name], ...line };
  if (models.some((m) => m.line !== undefined && !Object.hasOwn(merged.lines, m.line))) return null;
  const points = overlayPoints(overlay.frontier);
  return points !== null && validateSchema(merged) === null ? { data: merged, points } : null;
}

const warned = new Set();

export function loadModelData({ overlayPath = process.env.HIMMEL_MODELS_OVERLAY } = {}) {
  const loaded = loadSupportedModels();
  if (!loaded.ok) throw new Error(`model data ${loaded.path} ${loaded.reason}`);
  const shipped = { data: loaded.data, points: [], warnings: [] };
  if (!overlayPath) return shipped;
  let merged = null;
  try {
    merged = mergeOverlay(loaded.data, JSON.parse(readFileSync(overlayPath, 'utf8')));
  } catch {
    merged = null;
  }
  if (merged) return { ...merged, warnings: [] };
  const warning = `model-data: overlay ignored (unreadable or invalid): ${overlayPath}`;
  if (!warned.has(warning)) {
    warned.add(warning);
    process.stderr.write(`${warning}\n`);
  }
  return { ...shipped, warnings: [warning] };
}

export function loadFrontier(options) {
  const shipped = readFrontierFile();
  const { data, points, warnings } = loadModelData(options);
  const replaced = new Set(points.map(pointKey));
  return { frontier: { ...shipped, points: [...shipped.points.filter((p) => !replaced.has(pointKey(p))), ...points] }, data, warnings };
}

export const deriveClasses = (bands) => bands.map((b) => b.name);
export const deriveLadder = (bands) => bands.flatMap((b) => b.efforts.map((e) => `${b.name}:${e}`));

export function derivedRungs() {
  let bands;
  try {
    ({ bands } = loadModelData().data);
  } catch {
    return null;
  }
  return bands ? { classes: deriveClasses(bands), ladder: deriveLadder(bands) } : null;
}

const bandIndex = (bands, rank) => (rank === null ? -1 : bands.findLastIndex((b) => b.from <= rank));
const lineRank = (data, line) => data.lines?.[line]?.rank ?? null;
const rankOf = (data, entry) => entry.rank ?? lineRank(data, entry.line);

function describe(data, { id, registered, family, line, rank, warnings, band }) {
  const bands = data.bands ?? [];
  return { id, registered, family, line, rank, band: bands[bandIndex(bands, rank)]?.name ?? band, warnings };
}

export function resolveModelId(data, raw) {
  const id = String(raw).trim().toLowerCase().replace(/\[[^\]]*\]$/, '');
  const hit = data.models.find((m) => m.id === id);
  if (hit) return describe(data, { id, registered: true, family: prefixOf(hit.line), line: hit.line, rank: rankOf(data, hit), warnings: [], band: 'unranked' });
  const pattern = (data.family_patterns ?? []).find((p) => new RegExp(p.re).test(id));
  if (!pattern) return describe(data, { id, registered: false, family: 'unknown', line: null, rank: null, warnings: ['unregistered-model', 'unknown-family'], band: 'unknown' });
  const { family } = pattern;
  let rest = id.replace(new RegExp(pattern.re), '');
  if (family === 'claude') rest = rest.replace(/^claude-/, '');
  const name = rest.split('-').filter((t) => !/^\d+(\.\d+)?$/.test(t)).join('-');
  const line = data.lines?.[`${family}:${name}`] ? `${family}:${name}` : null;
  const rank = line ? lineRank(data, line) : null;
  return describe(data, { id, registered: false, family, line, rank, warnings: ['unregistered-model'], band: line ? 'unranked' : 'unknown' });
}

function modelOfLine(data, line) {
  const models = data.models.filter((m) => m.line === line);
  return models.find((m) => m.status === 'current') ?? models[0] ?? null;
}

function pickInFamily(data, asked, family) {
  const bands = data.bands ?? [];
  const lines = Object.keys(data.lines ?? {})
    .filter((line) => prefixOf(line) === family)
    .map((line) => {
      const model = modelOfLine(data, line);
      const rank = model ? rankOf(data, model) : lineRank(data, line);
      return { line, rank, model: model?.id ?? null, at: bandIndex(bands, rank) };
    })
    .filter((c) => c.at >= 0);
  const at = bandIndex(bands, asked.rank);
  const order = [at, ...bands.map((_, i) => at - 1 - i), ...bands.map((_, i) => at + 1 + i)];
  for (const i of order) {
    const inBand = lines.filter((c) => c.at === i);
    if (!inBand.length) continue;
    const [best] = inBand.sort((a, b) => Math.abs(a.rank - asked.rank) - Math.abs(b.rank - asked.rank) || a.rank - b.rank);
    return { family, line: best.line, model: best.model, rank: best.rank, band: i === at ? 'same' : 'nearest' };
  }
  return { family, line: null, model: null, rank: null, band: null };
}

export function sameTier(data, subject, family) {
  const asLine = data.lines && Object.hasOwn(data.lines, subject) ? data.lines[subject] : null;
  const asked = asLine
    ? { id: subject, rank: asLine.rank, warnings: [] }
    : resolveModelId(data, subject);
  const prefixes = [...new Set(Object.keys(data.lines ?? {}).map(prefixOf))];
  const none = (warning) => ({ asked: asked.id, family: family ?? null, model: null, line: null, warnings: [...asked.warnings, warning] });
  if (family !== undefined && !prefixes.includes(family)) return none('unknown-family');
  if (asked.rank === null) return none('unranked');
  if (family !== undefined) return { asked: asked.id, ...pickInFamily(data, asked, family), warnings: asked.warnings };
  return { asked: asked.id, families: Object.fromEntries(prefixes.map((p) => [p, pickInFamily(data, asked, p)])), warnings: asked.warnings };
}

export function showLadder(data) {
  const bands = data.bands ?? [];
  const lines = Object.entries(data.lines ?? {}).map(([line, { rank }]) => ({
    line, rank, band: bands[bandIndex(bands, rank)]?.name ?? 'unranked', model: modelOfLine(data, line)?.id ?? null,
  }));
  return { bands, classes: deriveClasses(bands), ladder: deriveLadder(bands), lines };
}

export function ladderNotes(registry, data = loadModelData().data) {
  const notes = [];
  const byId = new Map(data.models.map((m) => [m.id, m]));
  for (const lane of registry.lanes ?? []) {
    for (const m of lane.models ?? []) {
      const entry = byId.get(m.id);
      if (!entry || !m.model_class || m.model_class === 'none') continue;
      const band = data.bands?.[bandIndex(data.bands, rankOf(data, entry))]?.name;
      if (band && band !== m.model_class) notes.push(`lane ${lane.id} ranks ${m.id} ${m.model_class}; the ladder says ${band}`);
    }
  }
  for (const [line, { provisional }] of Object.entries(data.lines ?? {})) {
    if (provisional) notes.push(`${line} is provisional: ${provisional}`);
  }
  return notes;
}
