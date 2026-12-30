import { readFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

export const K = 5;
export const CAP_MAX = 100000;

const PRIORITY_MAX = 1000;
const PR_MAX = 2 ** 31;
const SIZES = ['XS', 'S', 'M', 'L', 'XL'];
const ID_RE = /^[a-z0-9][a-z0-9_-]*$/;
const KEY_RE = /^[A-Z][A-Z0-9]*-[0-9]+$/;
const TS_RE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/;

export class PoolBudgetInputError extends Error {
  constructor(message) {
    super(message);
    this.name = 'PoolBudgetInputError';
  }
}

const fail = (message) => { throw new PoolBudgetInputError(message); };
const isObj = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const isInt = (v, lo, hi) => Number.isSafeInteger(v) && v >= lo && v <= hi;

function checkKeys(obj, allowed, where, required = allowed) {
  if (!isObj(obj)) fail(`${where} must be an object`);
  for (const k of Object.keys(obj)) if (!allowed.includes(k)) fail(`${where}: unknown key ${JSON.stringify(k)}`);
  for (const k of required) if (!(k in obj)) fail(`${where}: missing key ${JSON.stringify(k)}`);
}

function checkCap(n, name) {
  if (!isInt(n, 1, CAP_MAX)) fail(`${name} must be an integer from 1 to ${CAP_MAX}`);
  return n;
}

function checkTimestamp(s, where) {
  if (typeof s !== 'string' || !TS_RE.test(s)) fail(`${where} must be YYYY-MM-DDTHH:MM:SSZ`);
  const t = Date.parse(s);
  if (Number.isNaN(t) || new Date(t).toISOString().slice(0, 19) + 'Z' !== s) fail(`${where} is not a real timestamp`);
  return s;
}

const DEFAULT_TRACKS = [{ id: 'default', priority: 0, floor_pct: 0 }];

function validateTracks(tracks) {
  if (tracks === undefined) return DEFAULT_TRACKS.map((t) => ({ ...t }));
  if (!Array.isArray(tracks) || tracks.length === 0) fail('tracks must be a non-empty array');
  const seen = new Set();
  let sum = 0;
  const out = tracks.map((t, i) => {
    checkKeys(t, ['id', 'priority', 'floor_pct'], `tracks[${i}]`);
    if (typeof t.id !== 'string' || !ID_RE.test(t.id)) fail(`tracks[${i}].id is invalid`);
    if (seen.has(t.id)) fail(`tracks[${i}].id ${t.id} is duplicated`);
    seen.add(t.id);
    if (!isInt(t.priority, 0, PRIORITY_MAX)) fail(`tracks[${i}].priority must be an integer from 0 to ${PRIORITY_MAX}`);
    if (!isInt(t.floor_pct, 0, 100)) fail(`tracks[${i}].floor_pct must be an integer from 0 to 100`);
    sum += t.floor_pct;
    return { id: t.id, priority: t.priority, floor_pct: t.floor_pct };
  });
  if (sum > 100) fail(`floor_pct sums to ${sum}, above 100`);
  return out;
}

function validateFocus(focus, tracks) {
  if (focus === undefined || focus === null) return null;
  checkKeys(focus, ['track', 'embargo'], 'focus');
  if (!tracks.some((t) => t.id === focus.track)) fail(`focus.track ${JSON.stringify(focus.track)} is not a track`);
  if (typeof focus.embargo !== 'boolean') fail('focus.embargo must be a boolean');
  return { track: focus.track, embargo: focus.embargo };
}

const byPriorityId = (a, b) => a.priority - b.priority || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);

export function floors(tracks, cap, focus) {
  checkCap(cap, 'cap');
  const ts = validateTracks(tracks);
  const foc = validateFocus(focus, ts);
  const entries = ts.slice().sort(byPriorityId).map((t) => ({ id: t.id, q: t.floor_pct * cap }));
  const sum = ts.reduce((s, t) => s + t.floor_pct, 0);
  entries.push({ id: null, q: (100 - sum) * cap });
  for (const e of entries) {
    e.base = Math.floor(e.q / 100);
    e.rem = e.q % 100;
  }
  let left = cap - entries.reduce((s, e) => s + e.base, 0);
  const ranked = entries.map((e, i) => ({ e, i })).sort((a, b) => b.e.rem - a.e.rem || a.i - b.i);
  for (const { e } of ranked) {
    if (left <= 0) break;
    e.base += 1;
    left -= 1;
  }
  const base = {};
  let surplus = 0;
  for (const e of entries) {
    if (e.id === null) surplus = e.base;
    else base[e.id] = e.base;
  }
  const effective = {};
  for (const t of ts) effective[t.id] = foc ? (t.id === foc.track ? cap : 0) : base[t.id];
  return { base, surplus, effective };
}

function validateState(state) {
  checkKeys(state, ['v', 'tracks', 'focus', 'fairness', 'build', 'parked', 'waiting'], 'state', ['v']);
  if (state.v !== 1) fail('state.v must be 1');
  const tracks = validateTracks(state.tracks);
  const trackIds = new Set(tracks.map((t) => t.id));
  const focus = validateFocus(state.focus, tracks);
  const keys = new Set();
  const prs = new Set();
  const list = (name, v) => {
    if (v === undefined) return [];
    if (!Array.isArray(v)) fail(`${name} must be an array`);
    return v;
  };
  const common = (item, where) => {
    if (typeof item.key !== 'string' || !KEY_RE.test(item.key)) fail(`${where}.key is invalid`);
    if (keys.has(item.key)) fail(`${where}.key ${item.key} is duplicated`);
    keys.add(item.key);
    if (typeof item.track !== 'string' || !trackIds.has(item.track)) fail(`${where}.track is not a track`);
  };
  const bool = (item, name, where) => {
    if (typeof item[name] !== 'boolean') fail(`${where}.${name} must be a boolean`);
  };
  const build = list('build', state.build).map((it, i) => {
    const w = `build[${i}]`;
    checkKeys(it, ['key', 'track', 'ready_to_park'], w);
    common(it, w);
    bool(it, 'ready_to_park', w);
    return { key: it.key, track: it.track, ready_to_park: it.ready_to_park };
  });
  const parked = list('parked', state.parked).map((it, i) => {
    const w = `parked[${i}]`;
    checkKeys(it, ['key', 'track', 'pr', 'ready', 'interacting', 'parked_at', 'draining'], w);
    common(it, w);
    if (!isInt(it.pr, 1, PR_MAX)) fail(`${w}.pr must be an integer from 1 to ${PR_MAX}`);
    if (prs.has(it.pr)) fail(`${w}.pr ${it.pr} is duplicated`);
    prs.add(it.pr);
    for (const b of ['ready', 'interacting', 'draining']) bool(it, b, w);
    checkTimestamp(it.parked_at, `${w}.parked_at`);
    return { key: it.key, track: it.track, pr: it.pr, ready: it.ready, interacting: it.interacting, parked_at: it.parked_at, draining: it.draining };
  });
  const waiting = list('waiting', state.waiting).map((it, i) => {
    const w = `waiting[${i}]`;
    checkKeys(it, ['key', 'track', 'size', 'since'], w);
    common(it, w);
    if (!SIZES.includes(it.size)) fail(`${w}.size must be one of ${SIZES.join('|')}`);
    checkTimestamp(it.since, `${w}.since`);
    return { key: it.key, track: it.track, size: it.size, since: it.since };
  });
  let fairness = { contender: null, streak: 0 };
  if (state.fairness !== undefined && state.fairness !== null) {
    checkKeys(state.fairness, ['contender', 'streak']);
    const f = state.fairness;
    if (!isInt(f.streak, 0, K - 1)) fail(`fairness.streak must be an integer from 0 to ${K - 1}`);
    let contender = null;
    if (f.contender !== null) {
      checkKeys(f.contender, ['key', 'since'], 'fairness.contender');
      if (typeof f.contender.key !== 'string' || !KEY_RE.test(f.contender.key)) fail('fairness.contender.key is invalid');
      checkTimestamp(f.contender.since, 'fairness.contender.since');
      contender = { key: f.contender.key, since: f.contender.since };
    }
    fairness = { contender, streak: f.streak };
  }
  return { tracks, focus, fairness, build, parked, waiting };
}

const cmpStr = (a, b) => (a < b ? -1 : a > b ? 1 : 0);

export function plan(state, caps) {
  if (!isObj(caps)) fail('caps must be an object');
  const uncapped = caps.build_wip === null;
  const buildWip = uncapped ? Infinity : checkCap(caps.build_wip, 'build_wip');
  const parkedPr = caps.parked_pr === null ? Infinity : checkCap(caps.parked_pr, 'parked_pr');
  if (caps.worktree_ceiling !== undefined && caps.worktree_ceiling !== null) checkCap(caps.worktree_ceiling, 'worktree_ceiling');
  const { tracks, focus, fairness, build, parked, waiting } = validateState(state);
  const embargo = focus !== null && focus.embargo;

  const prio = Object.fromEntries(tracks.map((t) => [t.id, t.priority]));
  const noShares = Object.fromEntries(tracks.map((t) => [t.id, 0]));
  const fl = uncapped
    ? { base: noShares, surplus: 0, effective: focus ? { ...noShares, [focus.track]: CAP_MAX } : noShares }
    : floors(tracks, buildWip, focus);
  const baseFloors = uncapped ? noShares : floors(tracks, buildWip, null).base;
  const used = Object.fromEntries(tracks.map((t) => [t.id, 0]));
  for (const b of build) used[b.track] += 1;
  const demand = Object.fromEntries(tracks.map((t) => [t.id, false]));
  for (const w of waiting) demand[w.track] = true;

  const buildUsed = build.length;
  const parkedUsed = parked.length;
  const overFloor = {};
  const owed = {};
  for (const t of tracks) {
    overFloor[t.id] = Math.max(0, used[t.id] - fl.effective[t.id]);
    if (demand[t.id] && fl.effective[t.id] > used[t.id]) owed[t.id] = fl.effective[t.id] - used[t.id];
  }
  const overCap = { build: Math.max(0, buildUsed - buildWip), parked: Math.max(0, parkedUsed - parkedPr) };

  const candidates = waiting.slice().sort((a, b) => prio[a.track] - prio[b.track] || cmpStr(a.since, b.since) || cmpStr(a.key, b.key));

  const pct = Object.fromEntries(tracks.map((t) => [t.id, t.floor_pct]));
  const eligible = (id) => pct[id] > 0 && baseFloors[id] === 0 && used[id] === 0;
  const contenderItem = waiting
    .filter((w) => (w.size === 'XS' || w.size === 'S') && eligible(w.track))
    .sort((a, b) => cmpStr(a.since, b.since) || cmpStr(a.key, b.key))[0] ?? null;
  const contender = contenderItem ? { key: contenderItem.key, since: contenderItem.since } : null;
  let fairnessReset;
  if (contender === null || embargo) fairnessReset = { contender: null, streak: 0 };
  else if (fairness.contender === null || fairness.contender.key !== contender.key || fairness.contender.since !== contender.since) {
    fairnessReset = { contender, streak: 0 };
  } else fairnessReset = { contender: { ...fairness.contender }, streak: fairness.streak };

  const blocked = [];
  let launch = null;
  if (buildUsed >= buildWip) blocked.push(buildUsed > buildWip ? 'build-over-cap' : 'build-full');
  else if (!embargo && contenderItem && fairnessReset.streak >= K - 1) {
    launch = { key: contenderItem.key, track: contenderItem.track, kind: 'fairness' };
  } else {
    const floorPick = candidates.find((c) => used[c.track] < fl.effective[c.track]);
    if (floorPick) launch = { key: floorPick.key, track: floorPick.track, kind: 'floor' };
    else {
      const owedTotal = Object.values(owed).reduce((s, n) => s + n, 0);
      const loanPick = candidates.find((c) => buildWip - buildUsed - (owedTotal - (owed[c.track] ?? 0)) > 0);
      if (loanPick) launch = { key: loanPick.key, track: loanPick.track, kind: 'loan' };
      else if (candidates.length > 0) blocked.push('protected');
    }
  }

  let fairnessOnCommit = fairnessReset;
  if (embargo) fairnessOnCommit = { contender: null, streak: 0 };
  else if (launch !== null && fairnessReset.contender !== null) {
    if (launch.kind === 'fairness' || launch.key === contender.key || launch.track === contenderItem.track) {
      fairnessOnCommit = { contender: null, streak: 0 };
    } else {
      fairnessOnCommit = { contender: { ...fairnessReset.contender }, streak: Math.min(fairnessReset.streak + 1, K - 1) };
    }
  }

  const park = [];
  const parkRefused = [];
  const parkers = build.filter((b) => b.ready_to_park).sort((a, b) => prio[a.track] - prio[b.track] || cmpStr(a.key, b.key));
  for (const b of parkers) {
    if (parkedUsed + park.length < parkedPr) park.push(b.key);
    else parkRefused.push({ key: b.key, reason: 'parked-full' });
  }

  let drain = null;
  if (embargo && parkedUsed >= parkedPr) {
    const inFlight = parked.filter((p) => p.draining).sort((a, b) => a.pr - b.pr)[0];
    if (inFlight) blocked.push(`drain-in-flight:${inFlight.pr}`);
    else if (!parkers.length) blocked.push('no-ready-parker');
    else if (!parked.some((p) => p.track === focus.track && p.ready && !p.interacting)) {
      const pick = parked
        .filter((p) => p.ready && !p.interacting && p.track !== focus.track)
        .sort((a, b) => cmpStr(a.parked_at, b.parked_at) || a.pr - b.pr)[0];
      if (pick) drain = { pr: pick.pr, key: pick.key, reason: 'embargo-parked-full' };
      else blocked.push('no-ready-drainable');
    }
  }

  const outCaps = { build_wip: caps.build_wip, parked_pr: caps.parked_pr };
  if (caps.worktree_ceiling !== undefined) outCaps.worktree_ceiling = caps.worktree_ceiling;
  return {
    caps: outCaps,
    base_floors: baseFloors,
    surplus: fl.surplus,
    floors: fl.effective,
    used,
    over_floor: overFloor,
    owed,
    over_cap: overCap,
    park,
    park_refused: parkRefused,
    drain,
    launch,
    blocked,
    fairness_reset: fairnessReset,
    fairness_on_commit: fairnessOnCommit,
  };
}

const READER = join(dirname(fileURLToPath(import.meta.url)), '..', 'lib', 'worktree-ceiling.sh');
const defaultWarn = (m) => process.stderr.write(`${m}\n`);

function capValue(v) {
  if (typeof v === 'number') return v;
  if (typeof v === 'string' && /^[0-9]{1,16}$/.test(v)) return Number(v);
  return NaN;
}

export function resolveCaps({ env = process.env, configDir, ceilingCmd, ceiling, warn = defaultWarn } = {}) {
  const dir = configDir ?? (env.HIMMEL_CONFIG_DIR || join(env.HOME ?? '', '.himmel'));
  let policy = {};
  const file = join(dir, 'config.json');
  let text = null;
  try {
    text = readFileSync(file, 'utf8');
  } catch (e) {
    if (e.code !== 'ENOENT') warn(`pool-budget: ${file} cannot be read; using the environment or the defaults`);
  }
  if (text !== null) {
    try {
      const doc = JSON.parse(text);
      const raw = isObj(doc) ? doc.policy : undefined;
      if (raw !== undefined && raw !== null && !isObj(raw)) throw new Error('policy');
      policy = raw ?? {};
    } catch {
      warn(`pool-budget: ${file} cannot be read; using the environment or the defaults`);
    }
  }
  const sources = {};
  const cap = (key, field, dflt) => {
    const tries = [['config', policy[key]], ['env', env[key]]];
    for (const [source, v] of tries) {
      if (v === undefined || v === null) continue;
      const n = capValue(v);
      if (isInt(n, 1, CAP_MAX)) { sources[field] = source; return n; }
      warn(`pool-budget: ${key} from ${source} is not an integer from 1 to ${CAP_MAX}; ignored`);
    }
    sources[field] = 'default';
    return dflt;
  };
  const buildWip = cap('HIMMEL_BUILD_WIP_CAP', 'build_wip', null);
  const parkedPr = cap('HIMMEL_PARKED_PR_CAP', 'parked_pr', null);

  const wg = isObj(policy.workflowGuards) ? policy.workflowGuards : null;
  const ceilingEnabled = wg !== null && wg.worktree_ceiling === true;
  let ceilingN = null;
  if (ceiling === null) {
    sources.worktree_ceiling = 'skipped';
  } else if (ceiling !== undefined) {
    ceilingN = checkCap(ceiling, 'ceiling');
    sources.worktree_ceiling = 'flag';
  } else if (!ceilingEnabled && ceilingCmd === undefined) {
    sources.worktree_ceiling = 'disabled';
  } else {
    const [cmd, ...args] = ceilingCmd ?? ['bash', READER, 'ceiling'];
    const r = spawnSync(cmd, args, { env, encoding: 'utf8', shell: false, timeout: 30000, stdio: ['ignore', 'pipe', 'pipe'] });
    if (r.stderr) process.stderr.write(r.stderr);
    if (r.error || r.status !== 0) fail(`ceiling command failed: ${r.error ? r.error.message : `exit ${r.status}`}`);
    const out = r.stdout.replace(/\n$/, '');
    if (!/^[0-9]{1,16}$/.test(out)) fail(`ceiling command printed ${JSON.stringify(out.slice(0, 40))}, not one integer`);
    ceilingN = checkCap(Number(out), 'ceiling');
    sources.worktree_ceiling = 'command';
  }
  if (ceilingN !== null && (buildWip ?? 0) + (parkedPr ?? 0) > ceilingN) {
    fail(`build_wip ${buildWip ?? 0} + parked_pr ${parkedPr ?? 0} exceeds worktree_ceiling ${ceilingN}`);
  }
  return { build_wip: buildWip, parked_pr: parkedPr, worktree_ceiling: ceilingN, sources };
}

const USAGE = 'usage: pool-budget.mjs plan --state <file> [--ceiling <n>] | room --build <n> --parked <n>';

function room(rest, env) {
  const used = {};
  for (let i = 0; i < rest.length; i += 2) {
    const name = { '--build': 'build', '--parked': 'parked' }[rest[i]];
    if (name === undefined || name in used || !/^[0-9]{1,9}$/.test(rest[i + 1] ?? '')) fail(USAGE);
    used[name] = Number(rest[i + 1]);
  }
  if (!('build' in used && 'parked' in used)) fail(USAGE);
  const caps = resolveCaps({ env, ceiling: null });
  const side = (n, field) => ({ used: n, cap: caps[field], room: caps[field] === null ? null : Math.max(0, caps[field] - n), source: caps.sources[field] });
  return { build: side(used.build, 'build_wip'), parked: side(used.parked, 'parked_pr') };
}

function cli(argv, env) {
  const [cmd, ...rest] = argv;
  if (cmd === 'room') return room(rest, env);
  if (cmd !== 'plan') fail(USAGE);
  let stateFile;
  let ceiling;
  for (let i = 0; i < rest.length; i += 2) {
    const v = rest[i + 1];
    if (rest[i] === '--state' && v !== undefined && stateFile === undefined) stateFile = v;
    else if (rest[i] === '--ceiling' && v !== undefined && ceiling === undefined) {
      if (!/^[0-9]{1,16}$/.test(v)) fail('--ceiling must be an integer');
      ceiling = Number(v);
    } else fail(USAGE);
  }
  if (stateFile === undefined) fail('--state is required');
  let state;
  try {
    state = JSON.parse(readFileSync(stateFile, 'utf8'));
  } catch (e) {
    fail(`state file ${e instanceof SyntaxError ? 'is not valid JSON' : 'cannot be read'}`);
  }
  const { build_wip, parked_pr, worktree_ceiling } = resolveCaps({ env, ceiling });
  return plan(state, { build_wip, parked_pr, worktree_ceiling });
}

if (import.meta.main || (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url))) {
  try {
    process.stdout.write(`${JSON.stringify(cli(process.argv.slice(2), process.env))}\n`);
  } catch (e) {
    if (!(e instanceof PoolBudgetInputError)) throw e;
    process.stderr.write(`pool-budget: ${e.message.replace(/\s+/g, ' ')}\n`);
    process.exitCode = 2;
  }
}
