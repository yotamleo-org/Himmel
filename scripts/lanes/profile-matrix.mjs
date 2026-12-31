#!/usr/bin/env node
// profile-matrix.mjs --write | --check | --json | --status [--root <dir>]: the Claude, Antigravity and Codex launch profile matrix.
// Exit 0 ok, 1 drift or an undecided or unclassed cell (each problem named on stderr), 2 usage or a malformed source.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

class Fatal extends Error {}

const HARNESSES = ['antigravity', 'codex'];
const SLICE = { antigravity: 'slice 2', codex: 'slice 3' };
const PAGE = 'docs/profiles-matrix.md';
const PATHS = {
  roles: 'scripts/lanes/plugin-profiles.json',
  matrix: 'scripts/lanes/profile-matrix.json',
  proof: 'scripts/lanes/profile-launch-proof.json',
  lanes: 'scripts/lanes/lanes.json',
  t3: 'scripts/verify/t3code-on-vm.sh',
  catalogGen: 'scripts/docs/gen-profiles-catalog.sh',
  agentsSkills: '.agents/skills',
  agentsExclude: '.agents/skills.json',
  registry: { antigravity: 'scripts/t3/antigravity-profiles.json', codex: 'scripts/codex/codex-profiles.json' },
};
const SKILL_LIMIT = 56;
const CONTEXT_KNOBS = ['contextMode', 'contextBudget'];
const ENTRY_KNOBS = ['t3Entry', 'replacedBy'];
const ROLE_FIELDS = new Set(['purpose', 'enable', 'drop', 'nativeDrop', 'mcpServers', 'denyTools', 'disallowedTools', 'artifact', 'disableWorkflows', 'gateAllow', 'vmLaunch', 'chiefAllow', 'readiness', 'uiProfile', ...CONTEXT_KNOBS, ...ENTRY_KNOBS]);
const TOOL_CLASSES = {
  denyTools: {
    claudeOnly: ['Artifact', 'AskUserQuestion', 'CronCreate', 'CronDelete', 'CronList', 'ScheduleWakeup', 'ReportFindings', 'SendFeedback', 'DesignSync', 'RemoteTrigger', 'NotebookEdit'],
    subagent: ['Agent', 'Task'],
    web: ['WebFetch', 'WebSearch'],
  },
  disallowedTools: { write: ['Write', 'Edit', 'NotebookEdit'] },
};
const ENFORCEMENTS = new Set(['absence', 'none', 'sandbox-read-only']);
const DECISION_KEYS = new Set(['state', 'via', 'reason', 'ticket', 'resolve', ...ENTRY_KNOBS]);
const DECISION_STATES = new Set(['generate', 'hand', 'not-applicable', 'missing']);
const LOCAL_SKILLS = {
  antigravity: { path: 'scripts/t3/agy-skills/skills', include: ['gemini-prompting'] },
  codex: { path: 'scripts/codex/profile-skills/skills', include: ['gpt-prompting'] },
};
const GRANT_TOKENS = ['environment', 'ARMAUTOMERGE', 'HIMMEL_CONSOLE', 'dangerously', '--yolo', 'danger-full-access', 'approval_policy=never']; // gitleaks:allow

const isObj = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const isStrList = (v) => Array.isArray(v) && v.every((x) => typeof x === 'string');
const uniq = (a) => [...new Set(a)];
const listOf = (v) => (isStrList(v) ? v : []);
const sortKeys = (v) => (Array.isArray(v) ? v.map(sortKeys)
  : isObj(v) ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, sortKeys(v[k])])) : v);
const canon = (v) => JSON.stringify(sortKeys(v));
const sha = (b) => crypto.createHash('sha256').update(b).digest('hex');
const noComments = (o) => Object.fromEntries(Object.entries(o).filter(([k]) => !k.startsWith('_comment')));
const cellKey = (p, h) => `${p}/${h}`;

function readJson(root, rel, optional = false) {
  let body;
  try {
    body = fs.readFileSync(path.join(root, rel), 'utf8');
  } catch (e) {
    if (optional && e.code === 'ENOENT') return undefined;
    throw new Fatal(`cannot read ${rel}: ${e.code ?? e.message}`);
  }
  try {
    return JSON.parse(body);
  } catch (e) {
    throw new Fatal(`malformed JSON in ${rel}: ${e.message}`);
  }
}

function loadSources(root) {
  const roles = readJson(root, PATHS.roles);
  if (!isObj(roles) || !isObj(roles.profiles)) throw new Fatal(`${PATHS.roles} has no profiles object`);
  const base = roles.base ?? [];
  const floor = roles.floor ?? [];
  if (!isStrList(base) || !isStrList(floor)) throw new Fatal(`${PATHS.roles} base and floor must be lists of plugin ids`);
  const matrix = readJson(root, PATHS.matrix);
  if (!isObj(matrix) || !isObj(matrix.harnesses) || !isObj(matrix.decisions) || !isObj(matrix.pluginPortability)) {
    throw new Fatal(`${PATHS.matrix} needs harnesses, decisions and pluginPortability objects`);
  }
  for (const h of HARNESSES) {
    const hv = matrix.harnesses[h];
    if (!isObj(hv)) throw new Fatal(`${PATHS.matrix} has no harnesses.${h}`);
    if (typeof hv.emit !== 'boolean') throw new Fatal(`harnesses.${h}.emit must be a boolean`);
    for (const k of ['version', 'sweepModel', 'lane']) if (typeof hv[k] !== 'string' || hv[k] === '') throw new Fatal(`harnesses.${h}.${k} must be a non-empty string`);
    if (!isStrList(hv.wiringFiles) || hv.wiringFiles.length === 0) throw new Fatal(`harnesses.${h}.wiringFiles must be a non-empty list of paths`);
    if (hv.baseMcp !== undefined && !isStrList(hv.baseMcp)) throw new Fatal(`harnesses.${h}.baseMcp must be a list of server names`);
    if (!isObj(hv.restrictionMap)) throw new Fatal(`harnesses.${h}.restrictionMap must be an object`);
    for (const [field, rows] of Object.entries(hv.restrictionMap)) {
      if (!isObj(TOOL_CLASSES[field])) throw new Fatal(`harnesses.${h}.restrictionMap names unknown field ${field}`);
      if (!isObj(rows)) throw new Fatal(`harnesses.${h}.restrictionMap.${field} must be an object`);
      for (const [cls, enforcement] of Object.entries(rows)) {
        if (!(cls in TOOL_CLASSES[field])) throw new Fatal(`harnesses.${h}.restrictionMap.${field} names unknown class ${cls}`);
        if (!ENFORCEMENTS.has(enforcement)) throw new Fatal(`harnesses.${h}.restrictionMap.${field}.${cls}: ${enforcement} is not an enforcement`);
        if (enforcement === 'sandbox-read-only' && h !== 'codex') throw new Fatal(`harnesses.${h}.restrictionMap.${field}.${cls}: only codex can emit a read-only sandbox`);
      }
    }
  }
  const registries = {};
  for (const h of HARNESSES) {
    registries[h] = readJson(root, PATHS.registry[h]);
    if (!isObj(registries[h]) || !isObj(registries[h].profiles)) throw new Fatal(`${PATHS.registry[h]} has no profiles object`);
  }
  const denied = registries.antigravity.deniedRoles;
  if (!isStrList(denied)) throw new Fatal(`${PATHS.registry.antigravity} deniedRoles must be a list of role names`);
  const lanes = readJson(root, PATHS.lanes);
  if (!isObj(lanes) || !Array.isArray(lanes.lanes)) throw new Fatal(`${PATHS.lanes} has no lanes list`);
  let t3Text;
  try {
    t3Text = fs.readFileSync(path.join(root, PATHS.t3), 'utf8');
  } catch (e) {
    throw new Fatal(`cannot read ${PATHS.t3}: ${e.code ?? e.message}`);
  }
  const t3Match = /^TC_VERSION="([^"]+)"/m.exec(t3Text);
  if (!t3Match) throw new Fatal(`${PATHS.t3} has no TC_VERSION line`);
  const proof = readJson(root, PATHS.proof, true) ?? { cells: {} };
  if (!isObj(proof) || !isObj(proof.cells)) throw new Fatal(`${PATHS.proof} needs a cells object`);
  const workspace = matrix.harnesses.antigravity.emit ? loadWorkspace(root) : null;
  return { roles, base, floor, matrix, registries, denied, lanes: lanes.lanes, t3: t3Match[1], proof, workspace };
}

function loadWorkspace(root) {
  const cfg = readJson(root, PATHS.agentsExclude);
  if (!isObj(cfg) || !isStrList(cfg.exclude)) throw new Fatal(`${PATHS.agentsExclude} needs an exclude list`);
  const dir = path.join(root, PATHS.agentsSkills);
  let names;
  try {
    names = fs.readdirSync(dir);
  } catch (e) {
    throw new Fatal(`cannot read ${PATHS.agentsSkills}: ${e.code ?? e.message}`);
  }
  const skills = names.filter((n) => !cfg.exclude.includes(n) && fs.existsSync(path.join(dir, n, 'SKILL.md'))).sort();
  return { skills };
}

function wiringOf(root, hv, problems, h) {
  const parts = [];
  let missing = false;
  for (const rel of hv.wiringFiles) {
    let bytes;
    try {
      bytes = fs.readFileSync(path.join(root, rel));
    } catch {
      problems.push(`${h}: wiringFiles path is missing: ${rel}`);
      missing = true;
      continue;
    }
    parts.push(Buffer.from(rel), Buffer.from([0]), bytes, Buffer.from([0]));
  }
  return missing ? null : sha(Buffer.concat(parts));
}

function checkRole(st, name, role) {
  if (role === null) {
    if (!st.denied.includes(name)) throw new Fatal(`${PATHS.roles}: profile ${name} is null but is not in deniedRoles`);
    return;
  }
  if (!isObj(role)) throw new Fatal(`${PATHS.roles}: profile ${name} must be an object or null`);
  for (const field of Object.keys(role)) {
    if (field.startsWith('_comment')) continue;
    if (!ROLE_FIELDS.has(field)) st.problems.push(`${name}.${field}: unknown role field, class it in profile-matrix.mjs`);
  }
  for (const field of ['enable', 'drop', 'nativeDrop', 'mcpServers', 'denyTools', 'disallowedTools']) {
    if (role[field] !== undefined && !isStrList(role[field])) st.problems.push(`${name}.${field}: must be a list of strings`);
  }
  for (const field of Object.keys(TOOL_CLASSES)) {
    for (const value of listOf(role[field])) {
      const known = Object.values(TOOL_CLASSES[field]).some((list) => list.includes(value));
      if (!known) st.problems.push(`${name}.${field} ${value}: tool is not classed in profile-matrix.mjs`);
    }
  }
}

function checkPortability(st) {
  const { base, floor, matrix, rolesByName, names } = st;
  const needPlugins = uniq([...base, ...floor, ...names.flatMap((n) => listOf(rolesByName[n]?.enable))]);
  for (const id of needPlugins) {
    const row = matrix.pluginPortability[id];
    if (!isObj(row)) st.problems.push(`${id}: no pluginPortability row`);
    else if (!isStrList(row.skills) || !isStrList(row.claudeOnly ?? []) || !isStrList(row.mcp ?? [])) st.problems.push(`${id}: pluginPortability row needs skills, claudeOnly and mcp lists`);
  }
}

function checkWiring(st) {
  const wiring = {};
  for (const h of HARNESSES) {
    const hv = st.matrix.harnesses[h];
    wiring[h] = wiringOf(st.root, hv, st.problems, h);
    const lane = st.src.lanes.find((l) => l.id === hv.lane);
    if (!lane) st.problems.push(`${h}: lane ${hv.lane} is not a row of ${PATHS.lanes}`);
    else if (!Array.isArray(lane.models) || !lane.models.some((m) => m.id === hv.sweepModel)) st.problems.push(`${h}: sweepModel ${hv.sweepModel} is not a model id of lane ${hv.lane}`);
  }
  return wiring;
}

function checkDecisionNames(st) {
  for (const [name, byHarness] of Object.entries(st.matrix.decisions)) {
    if (!(name in st.rolesByName)) st.problems.push(`decision for ${name}: no such Claude launch profile, remove the decision`);
    if (!isObj(byHarness)) {
      st.problems.push(`decision for ${name}: must be an object keyed by harness`);
      continue;
    }
    for (const key of Object.keys(byHarness)) if (!HARNESSES.includes(key)) st.problems.push(`decision for ${name}: unknown harness ${key}`);
  }
}

function checkRegistries(st) {
  for (const h of HARNESSES) {
    for (const [name, entry] of Object.entries(st.registries[h].profiles)) {
      if (!isObj(entry)) throw new Fatal(`${PATHS.registry[h]}: profile ${name} must be an object`);
      if ('generated' in entry && entry.generated !== true) st.problems.push(`${h} entry ${name}: generated must be true or absent`);
      if (entry.generated !== true) for (const f of entry.fromProfiles ?? []) if (!(f in st.rolesByName)) st.problems.push(`${h} entry ${name}: unknown fromProfile ${f}`);
      if (!st.matrix.harnesses[h].emit && entry.generated === true) st.problems.push(`${h} entry ${name}: generated entry present while ${h} emit is false, remove it or set emit true`);
    }
  }
}

function handEntry(st, h, name) {
  const e = st.registries[h].profiles[name];
  return isObj(e) && e.generated !== true ? e : undefined;
}

function restrictionFor(st, h, role) {
  const rm = st.matrix.harnesses[h].restrictionMap;
  let sandbox = null;
  for (const field of Object.keys(TOOL_CLASSES)) {
    for (const value of listOf(role[field])) {
      const cls = Object.entries(TOOL_CLASSES[field]).find(([, list]) => list.includes(value))?.[0];
      const enforcement = cls ? (rm[field]?.[cls] ?? 'none') : 'none';
      if (enforcement === 'none') return { blocked: `restriction ${field} has no enforcement on ${h}` };
      if (enforcement === 'sandbox-read-only') sandbox = { field, mode: 'read-only' };
    }
  }
  return { blocked: null, sandbox };
}

function handBlocker(st, cell) {
  const { harness: h, role, dec } = cell;
  const { blocked, sandbox } = restrictionFor(st, h, role);
  if (blocked) return blocked;
  const entry = cell.builtin ? {} : handEntry(st, h, dec.via);
  if (sandbox && entry.sandbox !== sandbox.mode) return `restriction ${sandbox.field} has no enforcement on ${h}: hand profile ${dec.via} sets no ${sandbox.mode} sandbox`;
  return null;
}

function rowOf(st, id) {
  return isObj(st.matrix.pluginPortability[id]) ? st.matrix.pluginPortability[id] : { skills: [], claudeOnly: [], mcp: [] };
}

function rolePlugins(st, name, role, mode) {
  if (mode !== 'role') return uniq(listOf(role.enable));
  const dropped = listOf(role.drop);
  const kept = name === 'bare' ? [] : st.base.filter((id) => !dropped.includes(id));
  return uniq([...kept, ...listOf(role.enable), ...st.floor]);
}

function catalogAllowed(st, n) {
  const c = st.catalog[n];
  return isObj(c) && !JSON.stringify(c).replaceAll('${HIMMEL_REPO}', '').includes('${');
}

function wantedMcp(st, role, plugins) {
  return uniq([...listOf(role.mcpServers), ...plugins.flatMap((id) => rowOf(st, id).mcp ?? [])]);
}

function cloneLocal(spec) {
  return { ...spec, include: [...spec.include] };
}

function buildGenerated(st, h, profile, role, dec, restriction) {
  const entry = { generated: true, purpose: role.purpose ?? '', fromProfiles: [profile], resolve: dec.resolve };
  if (dec.resolve === 'role') {
    entry.skillAllow = [...(st.workerAllow ?? [])];
    entry.allowPluginSkills = [...listOf(role.enable)];
  }
  const wanted = wantedMcp(st, role, rolePlugins(st, profile, role, dec.resolve));
  if (h === 'antigravity') {
    entry.localSkills = [cloneLocal(LOCAL_SKILLS.antigravity)];
    entry.catalogMcpServers = wanted.filter((n) => n !== 'himmel-bus' && catalogAllowed(st, n));
    entry.optionalMcpServers = [];
    entry.mcpServers = {};
  } else {
    entry.dropSkills = ['gemini-prompting'];
    entry.requireSkills = ['gpt-prompting'];
    entry.localSkills = [cloneLocal(LOCAL_SKILLS.codex)];
    entry.mcpServers = Object.fromEntries(wanted.filter((n) => isObj(st.catalog[n])).map((n) => [n, JSON.parse(JSON.stringify(st.catalog[n]))]));
    if (restriction.sandbox) {
      entry.sandbox = restriction.sandbox.mode;
      entry.purpose = `${entry.purpose} (read-only unproven; no shell network)`;
    }
  }
  if (role.uiProfile === true) entry.uiProfile = true;
  if (st.matrix.harnesses[h].t3Entry === false || dec.t3Entry === false) entry.t3Entry = false;
  if (dec.replacedBy !== undefined) entry.replacedBy = dec.replacedBy;
  return entry;
}

function declaredOf(st, h, entry) {
  if (h === 'antigravity') {
    return new Set([...Object.keys(entry.mcpServers ?? {}), ...(entry.catalogMcpServers ?? []), ...(entry.optionalMcpServers ?? []).filter((n) => catalogAllowed(st, n))]);
  }
  return new Set([...Object.keys(entry.mcpServers ?? {}), ...(st.matrix.harnesses.codex.baseMcp ?? [])]);
}

function addLocals(skills, entry) {
  for (const l of entry.localSkills ?? []) for (const n of l.include ?? []) skills.add(n);
}

function viewFromAgy(st, name, entry) {
  const parent = viewOf(st, 'antigravity', entry.fromAgy);
  if (!parent) {
    st.problems.push(`codex entry ${name}: fromAgy ${entry.fromAgy} is not an Antigravity profile`);
    return null;
  }
  const dropped = entry.dropSkills ?? [];
  const skills = new Set([...parent.skills].filter((s) => !dropped.includes(s)));
  addLocals(skills, entry);
  return { resolve: parent.resolve, plugins: parent.plugins, skills, declaredMcp: declaredOf(st, 'codex', entry) };
}

function stagedSkills(st, entry, selected) {
  const origin = new Map();
  for (const id of selected) for (const s of rowOf(st, id).skills ?? []) origin.set(s, [...(origin.get(s) ?? []), id]);
  let staged = [...origin.keys()];
  if (Array.isArray(entry.skillAllow)) {
    const viaPlugin = entry.allowPluginSkills ?? [];
    staged = staged.filter((s) => entry.skillAllow.includes(s) || origin.get(s).some((id) => viaPlugin.includes(id)));
  }
  return staged.filter((s) => !(entry.excludeSkills ?? []).includes(s));
}

function viewFromProfiles(st, h, name, entry) {
  const resolve = entry.resolve ?? (h === 'antigravity' && (name === 'worker' || name === 'chief') ? 'role' : 'addon');
  if (h === 'codex' && !Array.isArray(entry.fromProfiles)) {
    st.problems.push(`codex entry ${name}: needs fromAgy or fromProfiles`);
    return null;
  }
  const plugins = [];
  for (const f of entry.fromProfiles ?? []) {
    const r = st.rolesByName[f];
    if (isObj(r)) plugins.push(...rolePlugins(st, f, r, resolve));
  }
  const selected = uniq(plugins).filter((id) => !(entry.excludePlugins ?? []).includes(id));
  const skills = new Set(stagedSkills(st, entry, selected));
  addLocals(skills, entry);
  for (const p of entry.pinnedSkills ?? []) for (const n of p.include ?? []) skills.add(n);
  for (const p of entry.rootPinnedSkills ?? []) skills.add(p.name);
  return { resolve, plugins: selected, skills, declaredMcp: declaredOf(st, h, entry) };
}

function viewOf(st, h, name) {
  const key = `${h}:${name}`;
  if (key in st.views) return st.views[key];
  st.views[key] = null;
  const entry = st.finalEntries[h].get(name);
  if (!entry) return null;
  const view = h === 'codex' && typeof entry.fromAgy === 'string' ? viewFromAgy(st, name, entry) : viewFromProfiles(st, h, name, entry);
  st.views[key] = view;
  return view;
}

function newCell(st, profile, role, h) {
  const k = cellKey(profile, h);
  return { profile, harness: h, key: k, dec: st.matrix.decisions[profile]?.[h], role, state: null, reason: null, ticket: null, instance: null, entryName: null, entry: null, builtin: false, via: null };
}

function validDecision(st, cell) {
  const { key: k, dec } = cell;
  if (!isObj(dec) || !DECISION_STATES.has(dec.state)) {
    st.problems.push(`${k}: decision needs a state of generate, hand, not-applicable or missing`);
    return false;
  }
  if ('unsupported' in dec) st.problems.push(`${k}: a decision may not carry unsupported, the generator computes it`);
  for (const key of Object.keys(dec)) if (!DECISION_KEYS.has(key) && key !== 'unsupported') st.problems.push(`${k}: unknown decision key ${key}`);
  return true;
}

const hasText = (v) => typeof v === 'string' && v.trim() !== '';

function decideNotApplicable(st, cell) {
  if (!hasText(cell.dec.reason)) st.problems.push(`${cell.key}: a not-applicable decision needs a reason`);
  cell.state = 'not-applicable';
  cell.reason = cell.dec.reason ?? '';
}

function decideMissing(st, cell) {
  const { dec, key: k } = cell;
  if (!hasText(dec.reason)) st.problems.push(`${k}: a missing decision needs a reason`);
  if (dec.ticket !== undefined && (typeof dec.ticket !== 'string' || !/^HIMMEL-\d+$/.test(dec.ticket))) st.problems.push(`${k}: a missing decision ticket must read HIMMEL-<n>`);
  cell.state = 'missing';
  cell.reason = dec.reason ?? '';
  cell.ticket = dec.ticket ?? null;
}

function decideHand(st, cell) {
  const { dec, key: k, harness: h } = cell;
  if (typeof dec.via !== 'string' || dec.via === '') {
    st.problems.push(`${k}: a hand decision needs via (a registry profile or the built-in ${h})`);
    return;
  }
  cell.state = 'hand';
  cell.via = dec.via;
  if (dec.via === h) {
    cell.builtin = true;
    cell.instance = h;
  } else if (handEntry(st, h, dec.via)) {
    cell.entryName = dec.via;
    cell.instance = `${h}_${dec.via}`;
  } else {
    st.problems.push(`${k}: hand via ${dec.via} is not a hand ${h} registry profile`);
    cell.state = null;
    return;
  }
  const blocked = handBlocker(st, cell);
  if (blocked) Object.assign(cell, { state: 'not-applicable', reason: blocked });
}

function purposeOk(purpose) {
  return typeof purpose === 'string' && purpose.trim() !== '' && purpose.length <= 140 && !/[|\u0000-\u001f\u007f]/.test(purpose);
}

function generateBlocker(st, cell) {
  const { key: k, harness: h, dec, profile } = cell;
  if (dec.resolve === 'role' && st.workerAllow === null) return `${k}: a role-shaped profile copies the hand worker skillAllow, and ${PATHS.registry.antigravity} has none`;
  if (handEntry(st, h, profile)) return `${k}: the ${h} registry already has a hand entry named ${profile}`;
  return null;
}

function decideGenerate(st, cell, generated, pending) {
  const { key: k, harness: h, dec, profile, role } = cell;
  if (dec.resolve !== 'role' && dec.resolve !== 'addon') {
    st.problems.push(`${k}: a generate decision needs resolve role or addon`);
    return;
  }
  const restriction = restrictionFor(st, h, role);
  if (restriction.blocked) {
    cell.state = 'not-applicable';
    cell.reason = restriction.blocked;
    return;
  }
  const blocker = generateBlocker(st, cell);
  if (blocker) {
    st.problems.push(blocker);
    return;
  }
  const entry = buildGenerated(st, h, profile, role, dec, restriction);
  if (!purposeOk(entry.purpose)) st.problems.push(`${k}: the role purpose cannot be copied into a registry entry (1 to 140 characters, no pipe or control character)`);
  cell.state = 'generate';
  cell.entryName = profile;
  cell.instance = `${h}_${profile}`;
  cell.entry = entry;
  generated[h].push({ name: profile, entry });
  pending.push(cell);
}

function decideCell(st, cell, generated, pending) {
  const { profile, key: k, dec } = cell;
  if (st.denied.includes(profile)) {
    if (dec && (dec.state === 'generate' || dec.state === 'hand')) st.problems.push(`${k}: ${profile} is in deniedRoles and can never be ${dec.state}d`);
    cell.state = 'not-applicable';
    cell.reason = 'deniedRoles';
    return;
  }
  if (dec === undefined) {
    st.problems.push(`${k}: no decision recorded`);
    return;
  }
  if (!validDecision(st, cell)) return;
  const decide = { 'not-applicable': decideNotApplicable, missing: decideMissing, hand: decideHand, generate: decideGenerate }[dec.state];
  decide(st, cell, generated, pending);
}

function decideAll(st) {
  const cells = [];
  const generated = { antigravity: [], codex: [] };
  const pending = [];
  for (const [profile, role] of Object.entries(st.rolesByName)) {
    for (const h of HARNESSES) {
      const cell = newCell(st, profile, role, h);
      cells.push(cell);
      decideCell(st, cell, generated, pending);
    }
  }
  for (const h of HARNESSES) {
    for (const [name, entry] of Object.entries(st.registries[h].profiles)) if (entry.generated !== true) st.finalEntries[h].set(name, entry);
    for (const g of generated[h]) st.finalEntries[h].set(g.name, g.entry);
  }
  return { cells, generated, pending };
}

function archetypeOf(h, entry, name, view) {
  if (name === 'chief' && h === 'antigravity') return 'chief';
  if (entry.sandbox === 'read-only') return 'read-only';
  const required = h === 'antigravity' ? [...(entry.catalogMcpServers ?? []), ...Object.keys(entry.mcpServers ?? {})] : Object.keys(entry.mcpServers ?? {});
  if (required.includes('playwright')) return 'mcp-browser';
  return view.resolve === 'role' ? 'role-worker' : 'addon-ui';
}

function scanPlugins(st, plugins, view) {
  const scan = { unsupportedPlugins: [], unsupportedSkills: new Set(), claudeOnly: [], loadedPlugins: [], roleSkills: new Set() };
  for (const id of plugins) {
    const row = rowOf(st, id);
    const skills = row.skills ?? [];
    for (const s of skills) scan.roleSkills.add(s);
    const whole = skills.length > 0 ? !skills.some((s) => view.skills.has(s)) : !view.plugins.includes(id);
    if (whole) {
      scan.unsupportedPlugins.push(`plugin:${id}`);
      continue;
    }
    scan.loadedPlugins.push(id);
    for (const s of skills) if (!view.skills.has(s)) scan.unsupportedSkills.add(s);
    for (const surface of row.claudeOnly ?? []) scan.claudeOnly.push(`claude-only:${id}:${surface}`);
  }
  return scan;
}

function fieldItemsOf(role) {
  return [...(role.artifact === true ? ['field:Artifact'] : []), ...CONTEXT_KNOBS.filter((k) => k in role).map((k) => `field:${k}`)];
}

function rolePlan(st, cell) {
  const { profile, role, harness: h } = cell;
  const fieldItems = fieldItemsOf(role);
  if (cell.builtin) return { unsupported: fieldItems, expected: { skills: [], mcp: [] }, view: null, archetype: 'bare', entry: { builtin: h } };
  const entry = cell.entry ?? st.finalEntries[h].get(cell.entryName);
  const view = viewOf(st, h, cell.entryName ?? profile);
  if (!entry || !view) return null;
  const scan = scanPlugins(st, rolePlugins(st, profile, role, view.resolve), view);
  const wanted = wantedMcp(st, role, scan.loadedPlugins);
  const mcpGap = wanted.filter((n) => !view.declaredMcp.has(n)).sort();
  return {
    unsupported: [...scan.unsupportedPlugins, ...[...scan.unsupportedSkills].sort().map((s) => `skill:${s}`), ...scan.claudeOnly, ...mcpGap.map((n) => `mcp:${n}`), ...fieldItems],
    expected: { skills: [...scan.roleSkills].filter((s) => view.skills.has(s)).sort(), mcp: wanted.filter((n) => view.declaredMcp.has(n)).sort() },
    view,
    archetype: archetypeOf(h, entry, cell.entryName ?? profile, view),
    entry,
  };
}

const withoutPurpose = (entry) => Object.fromEntries(Object.entries(entry).filter(([k]) => k !== 'purpose'));
const withoutEntryKnobs = (o) => Object.fromEntries(Object.entries(o).filter(([k]) => !ENTRY_KNOBS.includes(k)));

function parentInputs(st, h, entry) {
  if (h !== 'codex' || typeof entry.fromAgy !== 'string') return {};
  const view = viewOf(st, 'antigravity', entry.fromAgy);
  return { parent: { entry: withoutEntryKnobs(withoutPurpose(st.finalEntries.antigravity.get(entry.fromAgy))), plugins: [...view.plugins].sort(), skills: [...view.skills].sort() } };
}

function planAll(st, cells) {
  for (const cell of cells) {
    cell.out = { unsupported: [], expected: { skills: [], mcp: [] }, archetype: null, entryHash: null };
    if (cell.state !== 'generate' && cell.state !== 'hand') continue;
    const plan = rolePlan(st, cell);
    if (!plan) {
      cell.state = null;
      continue;
    }
    cell.out = { unsupported: plan.unsupported, expected: plan.expected, archetype: plan.archetype, view: plan.view };
    if (cell.harness === 'codex' && cell.state === 'generate') plan.entry.expectedSkills = plan.expected.skills;
    const parent = parentInputs(st, cell.harness, plan.entry);
    cell.out.entryHash = sha(canon({ entry: withoutEntryKnobs(withoutPurpose(plan.entry)), ...parent, role: withoutEntryKnobs(noComments(cell.role)), decision: withoutEntryKnobs(cell.dec) }));
  }
}

function checkBudgetAndGrants(st, pending, generated) {
  if (st.matrix.harnesses.antigravity.emit) {
    for (const cell of pending) {
      if (cell.harness !== 'antigravity' || cell.state !== 'generate' || !cell.out.view) continue;
      const count = new Set([...cell.out.view.skills, ...st.src.workspace.skills]).size;
      if (count > SKILL_LIMIT) st.problems.push(`${cell.key}: skill listing count ${count} is above the ${SKILL_LIMIT} an agy thread lists`);
    }
  }
  for (const h of HARNESSES) {
    for (const g of generated[h]) {
      const body = JSON.stringify({ ...g.entry, purpose: undefined });
      for (const token of GRANT_TOKENS) if (body.includes(token)) st.problems.push(`${cellKey(g.name, h)}: a generated entry may not carry ${token}`);
    }
  }
}

function proofOf(st, cell, wiring) {
  const h = cell.harness;
  const hv = st.matrix.harnesses[h];
  if (!(cell.state === 'generate' || cell.state === 'hand') || !(cell.state === 'hand' || hv.emit)) return ['none', null];
  const row = st.proof.cells[cell.key];
  if (!isObj(row) || row.verdict !== 'PASS') return ['unproven', 'never'];
  if (row.entryHash !== cell.out.entryHash) return ['unproven', 'entry'];
  if (row.wiringHash !== wiring[h]) return ['unproven', 'wiring'];
  if (row.t3 !== st.src.t3) return ['unproven', 't3'];
  if (row.harness !== hv.version) return ['unproven', 'harness'];
  return ['present', null];
}

function jsonCellOf(st, cell, wiring) {
  const h = cell.harness;
  const launchable = cell.state === 'generate' || cell.state === 'hand';
  const pendingSlice = cell.state === 'generate' && !st.matrix.harnesses[h].emit;
  const [proof, why] = proofOf(st, cell, wiring);
  return {
    profile: cell.profile,
    harness: h,
    decision: cell.state,
    proof,
    why,
    instance: launchable ? cell.instance : null,
    archetype: launchable ? cell.out.archetype : null,
    entryHash: launchable ? cell.out.entryHash : null,
    unsupported: launchable ? cell.out.unsupported : [],
    expected: launchable ? cell.out.expected : { skills: [], mcp: [] },
    reason: pendingSlice ? `generation lands in ${SLICE[h]}` : cell.reason,
    ticket: cell.ticket,
    ...(launchable && st.finalEntries[h].get(cell.instance.slice(h.length + 1))?.t3Entry === false && { t3Entry: false }),
  };
}

function analyze(root) {
  const src = loadSources(root);
  const st = {
    root, src, problems: [], base: src.base, floor: src.floor, matrix: src.matrix, registries: src.registries, denied: src.denied, proof: src.proof,
    catalog: isObj(src.roles.mcpCatalog) ? src.roles.mcpCatalog : {},
    rolesByName: src.roles.profiles, names: Object.keys(src.roles.profiles), views: {},
    finalEntries: { antigravity: new Map(), codex: new Map() },
    workerAllow: null,
  };
  for (const [name, role] of Object.entries(st.rolesByName)) checkRole(st, name, role);
  checkPortability(st);
  const wiring = checkWiring(st);
  checkDecisionNames(st);
  checkRegistries(st);
  const worker = handEntry(st, 'antigravity', 'worker');
  st.workerAllow = worker && isStrList(worker.skillAllow) ? worker.skillAllow : null;
  const { cells, generated, pending } = decideAll(st);
  planAll(st, cells);
  checkBudgetAndGrants(st, pending, generated);
  const harnessOut = {};
  for (const h of HARNESSES) {
    const hv = st.matrix.harnesses[h];
    harnessOut[h] = { emit: hv.emit, version: hv.version, sweepModel: hv.sweepModel, wiringHash: wiring[h] };
  }
  const known = new Set(cells.map((c) => c.key));
  const orphans = Object.keys(src.proof.cells).filter((k) => !known.has(k)).sort();
  const jsonCells = cells.map((cell) => jsonCellOf(st, cell, wiring));
  const json = { schema: 1, t3: src.t3, harnesses: harnessOut, cells: jsonCells, orphans };
  return { root, src, problems: st.problems, cells, jsonCells, json, generated, rolesByName: st.rolesByName, matrix: st.matrix, registries: st.registries, names: st.names };
}

function renderPage(ctx) {
  const { cells, jsonCells, matrix, names } = ctx;
  const esc = (s) => String(s).replaceAll('|', '\\|').replaceAll('\n', ' ');
  const text = (i) => {
    const c = cells[i];
    const j = jsonCells[i];
    const h = c.harness;
    if (c.state === 'generate' && !matrix.harnesses[h].emit) return `missing: ${j.reason}`;
    if (c.state === 'not-applicable') return `not-applicable: ${c.reason}`;
    if (c.state === 'missing') return `missing: ${c.reason}${c.ticket ? ` (${c.ticket})` : ''}`;
    const via = c.state === 'hand' && c.via ? ` (via ${c.via})` : '';
    const list = j.unsupported.length ? `; unsupported: ${j.unsupported.join(', ')}` : '';
    const residual = c.out.view?.resolve === 'addon' ? '; add-on: the role base and floor skills are not carried (accepted residual)' : '';
    const limits = c.entry?.sandbox === 'read-only' ? '; read-only: unproven until sweep row R4 passes; no network from the shell' : '';
    return `${c.state}: \`${j.instance}\`${via}${limits}${list}${residual}`;
  };
  const lines = [
    '# Profile matrix', '',
    'Generated by `node scripts/lanes/profile-matrix.mjs --write`; do not edit by hand. `--check` fails when this page is stale.',
    'Which Claude launch profile runs on Antigravity and Codex, and why. One decision per profile and harness; the lists name what the harness profile does not load.',
    'This page shows no proof state. Run `node scripts/lanes/profile-matrix.mjs --status` for the live proof view: which cell a live launch has proven at its current entry, wiring and version pins.', '',
    '| Claude | Antigravity | Codex |', '|---|---|---|',
  ];
  for (const name of names) {
    const row = HARNESSES.map((h) => esc(text(cells.findIndex((c) => c.profile === name && c.harness === h))));
    lines.push(`| \`${name}\` | ${row[0]} | ${row[1]} |`);
  }
  lines.push('', '## Legend', '',
    '- `generate`: a registry entry written by this generator from the Claude role.',
    '- `hand`: an existing hand-written profile, bundle or built-in covers the cell.',
    '- `not-applicable`: the harness cannot offer the profile; the reason says why.',
    '- `missing`: not offered yet; the reason and ticket say when. A generate cell shows `missing` until its harness slice emits.',
    '- `unsupported`: `plugin:` a whole plugin that does not load, `skill:` a role skill that does not, `claude-only:` a plugin surface only Claude has, `mcp:` a server the entry does not declare, `field:` a role field the harness does not carry.');
  return `${lines.join('\n')}\n`;
}

function registryText(ctx, h) {
  const reg = ctx.registries[h];
  const profiles = {};
  for (const [name, entry] of Object.entries(reg.profiles)) if (entry.generated !== true) profiles[name] = entry;
  for (const g of ctx.generated[h]) profiles[g.name] = g.entry;
  return `${JSON.stringify({ ...reg, profiles }, null, 2)}\n`;
}

function driftOf(ctx) {
  const drift = [];
  const pageFile = path.join(ctx.root, PAGE);
  const want = renderPage(ctx);
  let have = null;
  try {
    have = fs.readFileSync(pageFile, 'utf8');
  } catch {
    have = null;
  }
  if (have !== want) drift.push(`${PAGE}: ${have === null ? 'is missing' : 'is stale'}, run: node scripts/lanes/profile-matrix.mjs --write`);
  for (const h of HARNESSES) {
    if (!ctx.matrix.harnesses[h].emit) continue;
    const actual = Object.entries(ctx.registries[h].profiles).filter(([, e]) => e.generated === true);
    const expected = new Map(ctx.generated[h].map((g) => [g.name, g.entry]));
    for (const [name, entry] of actual) {
      if (!expected.has(name)) drift.push(`${PATHS.registry[h]}: generated entry ${name} is no longer produced by the generator, run --write`);
      else if (canon(entry) !== canon(expected.get(name))) drift.push(`${PATHS.registry[h]}: generated entry ${name} differs from the generator output, run --write and never edit it by hand`);
    }
    for (const name of expected.keys()) if (!actual.some(([n]) => n === name)) drift.push(`${PATHS.registry[h]}: generated entry ${name} is missing, run --write`);
  }
  return drift;
}

function renderStatus(ctx) {
  const rows = ['| profile | harness | state | instance | proof | why |', '|---|---|---|---|---|---|'];
  for (const j of ctx.jsonCells) {
    const why = j.proof === 'unproven' ? ({ entry: 'entry changed', wiring: 'wiring changed', t3: 'T3 pin changed', harness: 'harness pin changed', never: 'never launched' })[j.why] : (j.reason ?? '');
    rows.push(`| \`${j.profile}\` | ${j.harness} | ${j.decision} | ${j.instance ? `\`${j.instance}\`` : '-'} | ${j.proof === 'none' ? j.decision === 'generate' || j.decision === 'hand' ? 'none' : j.decision : j.proof} | ${String(why).replaceAll('|', '\\|')} |`);
  }
  for (const k of ctx.json.orphans) rows.push(`| \`${k}\` | - | orphan | - | orphan | proof row has no matching cell |`);
  return `${rows.join('\n')}\n`;
}

function main(argv) {
  let mode = null;
  let root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (['--write', '--check', '--json', '--status'].includes(a)) {
      if (mode && mode !== a) throw new Fatal('only one of --write, --check, --json, --status');
      mode = a;
    } else if (a === '--root') {
      if (i + 1 >= argv.length) throw new Fatal('--root needs a directory');
      root = path.resolve(argv[++i]);
    } else {
      throw new Fatal(`usage: profile-matrix.mjs --write | --check | --json | --status [--root <dir>] (got ${a})`);
    }
  }
  if (!mode) throw new Fatal('usage: profile-matrix.mjs --write | --check | --json | --status [--root <dir>]');
  const ctx = analyze(root);
  const fail = (lines) => {
    for (const line of lines) process.stderr.write(`profile-matrix: ${line}\n`);
    return 1;
  };
  if (ctx.problems.length > 0) return fail(ctx.problems);
  if (mode === '--check') {
    const drift = driftOf(ctx);
    if (drift.length > 0) return fail(drift);
    process.stdout.write(`profile-matrix: ${ctx.cells.length} cells decided, page and generated entries current\n`);
    return 0;
  }
  if (mode === '--json') {
    process.stdout.write(`${JSON.stringify(ctx.json, null, 2)}\n`);
    return 0;
  }
  if (mode === '--status') {
    process.stdout.write(renderStatus(ctx));
    return 0;
  }
  fs.mkdirSync(path.join(root, 'docs'), { recursive: true });
  fs.writeFileSync(path.join(root, PAGE), renderPage(ctx));
  let wroteRegistry = false;
  for (const h of HARNESSES) {
    if (!ctx.matrix.harnesses[h].emit) continue;
    fs.writeFileSync(path.join(root, PATHS.registry[h]), registryText(ctx, h));
    wroteRegistry = true;
  }
  if (wroteRegistry) {
    const gen = path.join(root, PATHS.catalogGen);
    if (!fs.existsSync(gen)) throw new Fatal(`cannot regenerate the catalog: ${PATHS.catalogGen} is missing`);
    const bashBin = createRequire(import.meta.url)('../hooks/run-hook-with-bash.js').resolveBash();
    const r = spawnSync(bashBin, [gen, '--root', root], { cwd: root, encoding: 'utf8' });
    if (r.status !== 0) return fail([`${PATHS.catalogGen} exited ${r.status}`, (r.stderr || r.stdout || '').trim()]);
  }
  process.stdout.write(`profile-matrix: wrote ${PAGE}${wroteRegistry ? ' and the generated registry entries' : ''}\n`);
  return 0;
}

try {
  process.exitCode = main(process.argv.slice(2));
} catch (e) {
  if (!(e instanceof Fatal)) throw e;
  process.stderr.write(`profile-matrix: ${e.message}\n`);
  process.exitCode = 2;
}
