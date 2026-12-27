// scripts/lanes/plugin-profiles.mjs
// Resolve a named plugin profile into an enabledPlugins settings
// object, injected per-dispatch via `claude --settings` (lever-b) so lane
// workers run lean while the operator's own ~/.claude stays full. Zero-dep ESM,
// mirroring resolve.mjs — the CI lanes-suite runs node --test over this dir.
// Consumed by the Bun spawn scripts (the lane spawn scripts import
// resolveProfileByName) and by a small CLI (measurement / launcher use).
import { readFileSync, existsSync, lstatSync, openSync, fstatSync, closeSync, realpathSync, constants } from 'node:fs';
import { basename, dirname, isAbsolute, join, resolve } from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { homedir } from 'node:os';
import { isMain } from '../lib/is-main.mjs';
let listingLib;
export async function loadListingLib() {
  return (listingLib ??= await import('./skill-listing.mjs'));
}

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));
const REGISTRY = process.env.PLUGIN_PROFILES_REGISTRY || join(SCRIPT_DIR, 'plugin-profiles.json');

const ID_RE = /^[A-Za-z0-9._-]+@[A-Za-z0-9._-]+$/;

const GATE_SCRIPT_RE = /^Bash\(bash scripts\/(?:handover\/queue-lock|handover\/worker-start|handover\/chief-kit\/inbox-send|cr\/(?:write-verdicts|clear-cr-marker|clear-review-marker|panel-first-pass|docs-audit-panel|ledger-append|impacted-suites|orphan-check|review-round|cr-scores)|check-ci)\.sh:\*\)$/;
const GATE_EXACT_RE = /^Bash\(bash scripts\/(?:cr\/(?:(?:doc-freshness-advisory|pr-check-context)\.sh|known-findings\.sh --diff|pr-check-env\.sh CR_CLAUDE_AGENTS)|handover\/resolve-active-item\.sh)\)$/;
const GATE_SUITE_RE = /^Bash\((?:SUITE_LOCK_WAIT=60 )?bash scripts\/quiet-run\.sh suite -- bash (?:scripts\/(?:handover\/chief-kit\/|(?:handover|cr|git|hooks|guardrails|lib|luna|ci)\/)?|templates\/luna-second-brain\/scripts\/)test-\*\.sh\)$/;
const GATE_ANCHOR_LITERAL = 'Bash(bash "$HIMMEL_REPO/scripts/handover/merge-on-green.sh":*)';
const GATE_ANCHOR_LITERAL_PR_CHECK_CONTEXT = 'Bash(bash "$HIMMEL_REPO/scripts/cr/pr-check-context.sh")';
const GATE_ANCHOR_LITERAL_PR_CHECK_STEP0 = 'Bash(bash "$HIMMEL_REPO/scripts/cr/pr-check-step0.sh")';
const GATE_ANCHOR_LITERALS = new Set([GATE_ANCHOR_LITERAL, GATE_ANCHOR_LITERAL_PR_CHECK_CONTEXT, GATE_ANCHOR_LITERAL_PR_CHECK_STEP0]);
const MAINTAINER_ENV = {
  'maintainer-hooks': { HIMMEL_MAINTAINER_ACTION: 'hook-edit', HIMMEL_HOOK_INTEGRITY_BYPASS_OK: '1' },
};
const envOf = (name, lane) => ((lane ?? 'native') === 'native' && Object.hasOwn(MAINTAINER_ENV, name) ? { env: { ...MAINTAINER_ENV[name] } } : {});
const WORKER_SESSION_PROFILES = new Set(['maintainer-hooks', 'lane-impl', 'worker-impl','worker-bus', 'worker-eval', 'worker-docs', 'worker-e2e', 'worker-vm', 'worker-gcp', 'lane-review', 'lane-content', 'chief-relay']);

export const READINESS_PROFILE = 'readiness';
export const READINESS_GRANTS = ['mcp__readiness__inspect', 'mcp__readiness__act'];
export const READINESS_DENY = ['Bash', 'Read', 'Write', 'Edit', 'NotebookEdit', 'Glob', 'Grep', 'WebFetch', 'WebSearch', 'Agent', 'Artifact'];
const READINESS_FORBIDDEN_KEYS = ['gateAllow', 'chiefAllow', 'vmLaunch', 'denyTools', 'disableWorkflows', 'nativeDrop', 'disallowedTools', 'artifact', 'previewBrowser'];
function validateReadinessSpec(errors, name, spec) {
  if (spec.readiness !== undefined && typeof spec.readiness !== 'boolean') errors.push(`profile "${name}" readiness must be a boolean`);
  if (spec.readiness === true && name !== READINESS_PROFILE) errors.push(`profile "${name}" readiness is restricted to the profile named ${READINESS_PROFILE}`);
  if (name !== READINESS_PROFILE) return;
  if (spec.readiness !== true) errors.push(`profile "${name}" must declare readiness: true (the role marker the resolver keys on)`);
  for (const key of READINESS_FORBIDDEN_KEYS) {
    if (spec[key] !== undefined) errors.push(`profile "${name}" must not declare ${key}: the role's whole tool surface is the two readiness grants`);
  }
  if (spec.enable.length !== 0) errors.push(`profile "${name}" enable must be empty: the role takes the floor plugins only`);
  if (!Array.isArray(spec.mcpServers) || spec.mcpServers.length !== 0) {
    errors.push(`profile "${name}" mcpServers must be the empty list: the strict adapter config is generated per launch attempt, never copied from a user, plugin or catalog source`);
  }
}

const TOOL_TRIM_PROTECTED = new Set(['SendMessage', 'ListAgents', 'Bash', 'Read', 'Edit', 'Write', 'Agent', 'Task', 'REPL']);
const BARE_TOOL_RE = /^[A-Za-z][A-Za-z0-9_]*$/;
const RELAY_SHAPED_PROFILES = new Set(['t3-relay']);
const RELAY_DENIABLE = new Set(['Agent', 'Task']);

const VM_LAUNCH_RULE_RE = /^Bash\(bash scripts\/vm\/launch-guest\.sh:\*\)$/;
function validateVmLaunchAllow(errors, rules) {
  if (rules === undefined) return;
  if (!Array.isArray(rules) || rules.length === 0 || !rules.every((r) => typeof r === 'string' && VM_LAUNCH_RULE_RE.test(r))) {
    errors.push('vmLaunchAllow must be a non-empty array holding only the launch-guest script rule');
  }
}

const CHIEF_RULE_RE = /^Bash\(bash scripts\/handover\/(?:chief-kit\/(?:go|ready-check|ready-go)|merge-on-green|merge-fork-pr)\.sh:\*\)$/;
function validateChiefAllow(errors, rules) {
  if (rules === undefined) return;
  if (!Array.isArray(rules) || rules.length === 0) {
    errors.push('chiefAllow must be a non-empty array of Bash rules');
    return;
  }
  for (const rule of rules) {
    if (typeof rule !== 'string' || !CHIEF_RULE_RE.test(rule)) {
      errors.push(`chiefAllow rule ${JSON.stringify(rule)} must be a chief go or merge script path plus :*`);
    }
  }
}

const CAPABILITIES = ['go', 'merge', 'ship', 'fleet', 'release', 'infra', 'housekeeping'];
function validateRuleCapabilities(errors, registry) {
  const lists = ['gateAllow', 'vmLaunchAllow', 'chiefAllow'].filter((key) => Array.isArray(registry?.[key]));
  const tags = registry?.ruleCapabilities;
  const tagsOk = tags !== null && typeof tags === 'object' && !Array.isArray(tags);
  if (lists.length && !tagsOk) {
    errors.push('ruleCapabilities must be an object mapping every gate rule to its capability');
    return;
  }
  if (tagsOk) {
    for (const [rule, capability] of Object.entries(tags)) {
      if (!CAPABILITIES.includes(capability)) errors.push(`ruleCapabilities capability ${JSON.stringify(capability)} for ${JSON.stringify(rule)} must be one of ${CAPABILITIES.join(', ')}`);
    }
  }
  for (const key of lists) {
    for (const rule of registry[key]) {
      if (typeof rule === 'string' && !CAPABILITIES.includes(Object.hasOwn(tags, rule) ? tags[rule] : undefined)) {
        errors.push(`${key} rule ${JSON.stringify(rule)} must carry a capability in ruleCapabilities (one of ${CAPABILITIES.join(', ')})`);
      }
    }
  }
}

function validateGateAllow(errors, rules) {
  if (rules === undefined) return;
  if (!Array.isArray(rules) || rules.length === 0) {
    errors.push('gateAllow must be a non-empty array of Bash rules');
    return;
  }
  for (const rule of rules) {
    if (GATE_ANCHOR_LITERALS.has(rule)) continue;
    if (typeof rule !== 'string' || /[\r\n]/.test(rule)
      || ['--force', '--no-verify', '--amend', 'reset --hard', 'origin main', '..', '$'].some((s) => rule.includes(s))
      || ![GATE_SCRIPT_RE, GATE_EXACT_RE, GATE_SUITE_RE].some((re) => re.test(rule))) {
      errors.push(`gateAllow rule ${JSON.stringify(rule)} must name a guarded himmel gate or a literal-directory test-* suite`);
    }
  }
}

// plain value ("npx", "http://localhost:8181/mcp", a filesystem path) is
const SECRET_SHAPE_RE = /sk-[A-Za-z0-9]{10,}|gh[pousr]_[A-Za-z0-9]{10,}|xox[baprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{12,}|Bearer\s+\S+/;
const REPO_TOKEN = '${HIMMEL_REPO}';
function credentialLiteralIssue(value) {
  for (const token of value.replaceAll(REPO_TOKEN, '').match(/\$\w*/g) ?? []) {
    if (!/^\$[A-Za-z_][A-Za-z0-9_]*$/.test(token)) return `contains a malformed $-interpolation "${token}" (an embedded $VAR is fine, but this token isn't one — expected $ followed by a variable name)`;
  }
  if (SECRET_SHAPE_RE.test(value)) return 'looks like it contains an embedded credential literal';
  return null;
}

export function loadRegistry(path = REGISTRY) {
  return JSON.parse(readFileSync(path, 'utf8'));
}

const LOCAL_PROFILE_KEYS = new Set([
  'autocompact', 'sonnetAutocompact', 'opusAutocompact', 'sonnetContextShare', 'opusContextShare',
  'sonnetContextGuard', 'opusContextGuard', 'contextMode',
]);
export function localOverridePath(env = process.env) {
  return join(env.HIMMEL_CONFIG_DIR || join(homedir(), '.himmel'), 'plugin-profiles.local.json');
}
const isPlainObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
export function loadEffectiveRegistry(opts) {
  return loadOverlay(opts).registry;
}
function loadOverlay({ path = REGISTRY, localPath = localOverridePath() } = {}) {
  const registry = loadRegistry(path);
  const fail = (msg) => { throw new Error(`plugin-profiles: local override ${localPath}: ${msg}`); };
  if (constants.O_NOFOLLOW === undefined) {
    if (lstatSync(localPath, { throwIfNoEntry: false }) === undefined) return { registry, local: null };
    fail('cannot be opened without following links on this platform; refusing it');
  }
  let fd;
  try { fd = openSync(localPath, constants.O_RDONLY | constants.O_NOFOLLOW | (constants.O_NONBLOCK ?? 0)); } catch (e) {
    if (e?.code === 'ENOENT') return { registry, local: null };
    if (e?.code === 'ELOOP') fail('is a symlink; refusing it');
    throw new Error(`plugin-profiles: cannot open local override ${localPath}: ${e?.message ?? e}`);
  }
  let text;
  try {
    if (!fstatSync(fd).isFile()) fail('is not a regular file');
    text = readFileSync(fd, 'utf8');
  } finally { closeSync(fd); }
  let local;
  try { local = JSON.parse(text); } catch (e) { fail(`invalid JSON (${e?.message ?? e})`); }
  if (!isPlainObject(local)) fail('must be a JSON object');
  for (const key of Object.keys(local)) {
    if (key !== 'profiles' && key !== 't3RoleLimits') fail(`key "${key}" is not allowed (only profiles and t3RoleLimits)`);
  }
  const merged = structuredClone(registry);
  if (local.profiles !== undefined) {
    if (!isPlainObject(local.profiles)) fail('profiles must be an object');
    for (const [name, fields] of Object.entries(local.profiles)) {
      if (!Object.hasOwn(merged.profiles ?? {}, name) || !isPlainObject(merged.profiles[name])) fail(`profile "${name}" is not in the registry`);
      if (!isPlainObject(fields)) fail(`profile "${name}" must be an object`);
      for (const key of Object.keys(fields)) {
        if (!LOCAL_PROFILE_KEYS.has(key)) fail(`profile "${name}" key "${key}" is not a context-tuning field`);
        if (key !== 'autocompact' && !Object.hasOwn(merged.profiles[name], key)) fail(`profile "${name}" does not carry "${key}" in the committed registry, so a local file cannot add it`);
      }
      Object.assign(merged.profiles[name], fields);
    }
  }
  if (local.t3RoleLimits !== undefined) {
    if (!isPlainObject(local.t3RoleLimits)) fail('t3RoleLimits must be an object');
    for (const role of Object.keys(local.t3RoleLimits)) {
      if (!Object.hasOwn(merged.t3RoleLimits ?? {}, role)) fail(`t3RoleLimits role "${role}" is not in the registry`);
    }
    Object.assign(merged.t3RoleLimits, local.t3RoleLimits);
  }
  const errors = validateRegistry(merged, { requireT3RoleLimits: true });
  if (errors.length) fail(`out-of-bounds value:\n  - ${errors.join('\n  - ')}`);
  return { registry: merged, local };
}

export function t3EffectiveLimits(opts) {
  const { registry, local } = loadOverlay(opts);
  const profiles = Object.fromEntries(Object.entries(registry.profiles).map(([name, spec]) => {
    if (spec === null) return [name, null];
    const set = local?.profiles?.[name] ?? {};
    const localContextOverride = Object.hasOwn(set, 'autocompact') || Object.hasOwn(set, 'contextMode');
    const autocompact = !Object.hasOwn(set, 'autocompact') && set.contextMode === '1m' ? 1000000 : spec.autocompact ?? 200000;
    return [name, { contextMode: spec.contextMode ?? 'standard', autocompact, localContextOverride }];
  }));
  const warnings = Object.hasOwn(local?.t3RoleLimits ?? {}, 'design')
    ? ['plugin-profiles: warning: t3RoleLimits.design in plugin-profiles.local.json is deprecated and unused; set profiles.<name>.autocompact or t3RoleLimits.{claude_standard,antigravity_worker,codex_worker} instead']
    : [];
  return { limits: { t3RoleLimits: registry.t3RoleLimits, profiles }, warnings };
}

export function parseAddPlugins(csv) {
  if (!csv) return [];
  return csv.split(',').map((s) => s.trim()).filter(Boolean);
}

export function readEnabledPluginIds(home, cwd, configDir) {
  const files = [join(configDir || join(home, '.claude'), 'settings.json')];
  if (cwd) {
    let d = resolve(cwd);
    for (;;) {
      files.push(join(d, '.claude', 'settings.json'), join(d, '.claude', 'settings.local.json'));
      const parent = dirname(d);
      if (parent === d) break;
      d = parent;
    }
  }
  const ids = new Set();
  for (const f of files) {
    if (!existsSync(f)) continue;
    let j;
    try { j = JSON.parse(readFileSync(f, 'utf8')); }
    catch (e) {
      throw new Error(`plugin-profiles: cannot determine the active plugin universe — ${f} is unreadable/unparseable (${e?.message ?? e}). Refusing rather than injecting a profile that may leave unknown plugins enabled.`);
    }
    const m = j?.enabledPlugins;
    if (m && typeof m === 'object' && !Array.isArray(m)) for (const k of Object.keys(m)) ids.add(k);
  }
  return [...ids];
}

const OPERATOR_INSTANCE_RE = /^(?!\.\.?$)[A-Za-z0-9._-]+$/;
const canonical = (p) => {
  let rest = '';
  let cur = resolve(p);
  while (!existsSync(cur)) {
    const parent = dirname(cur);
    if (parent === cur) return resolve(p);
    rest = join(basename(cur), rest);
    cur = parent;
  }
  return join(realpathSync(cur), rest);
};
const within = (root, p) => { if (!isAbsolute(p) || p.split('/').some((s) => s === '.' || s === '..')) return false; const r = canonical(root); const x = canonical(p); return x === r || x.startsWith(r + '/'); };

export function assertOperatorInputs({ home, configDir, anchor }) {
  const readJson = (f) => {
    if (!existsSync(f)) return null;
    try { return JSON.parse(readFileSync(f, 'utf8')); }
    catch (e) { throw new Error(`plugin-profiles: ${f} is unreadable/unparseable (${e?.message ?? e})`); }
  };
  const pluginsDir = join(configDir || join(home, '.claude'), 'plugins');
  const sharedPluginsDir = join(home, '.claude', 'plugins');
  const inStore = (p) => within(pluginsDir, p) || within(sharedPluginsDir, p);
  const cfgFile = join(home, '.himmel', 'config.json');
  const t3 = readJson(cfgFile)?.t3;
  for (const key of ['relay_instances', 'instance_narrow']) {
    const ids = t3?.[key];
    if (ids === undefined) continue;
    if (!Array.isArray(ids) || !ids.every((i) => typeof i === 'string' && OPERATOR_INSTANCE_RE.test(i))) {
      throw new Error(`plugin-profiles: ${cfgFile} .t3.${key} must be an array of plain instance ids`);
    }
  }
  const installedFile = join(pluginsDir, 'installed_plugins.json');
  const installed = readJson(installedFile);
  const plugins = installed?.plugins ?? installed;
  if (plugins && typeof plugins === 'object') {
    for (const [id, rows] of Object.entries(plugins)) {
      if (id === 'version') continue;
      if (!ID_RE.test(id)) throw new Error(`plugin-profiles: ${installedFile} id "${id}" is not a plugin@marketplace id`);
      for (const row of Array.isArray(rows) ? rows : []) {
        if (typeof row?.installPath === 'string' && !inStore(row.installPath)) {
          throw new Error(`plugin-profiles: ${installedFile} "${id}" installPath ${row.installPath} is outside ${pluginsDir} and ${sharedPluginsDir}`);
        }
      }
    }
  }
  const marketsFile = join(pluginsDir, 'known_marketplaces.json');
  const markets = readJson(marketsFile);
  if (markets && typeof markets === 'object') {
    for (const [name, row] of Object.entries(markets)) {
      const loc = row?.installLocation;
      if (typeof loc !== 'string') continue;
      if (!inStore(loc) && !(anchor && within(anchor, loc))) {
        throw new Error(`plugin-profiles: ${marketsFile} "${name}" installLocation ${loc} is outside ${pluginsDir}, ${sharedPluginsDir} and the primary checkout`);
      }
    }
  }
}

function validateIdList(errors, ids, catalogSet, label, missingSuffix = '') {
  for (const id of ids) {
    if (!ID_RE.test(id)) errors.push(`${label} id "${id}" is not a valid plugin@marketplace id`);
    if (!catalogSet.has(id)) errors.push(`${label} id "${id}" is missing from catalog${missingSuffix}`);
  }
}
function checkNoDuplicates(errors, ids, message) {
  if (ids.length !== new Set(ids).size) errors.push(message);
}

function validateToolTrim(errors, name, spec) {
  if (spec.denyTools === undefined && spec.disableWorkflows === undefined) return;
  if (name !== 'bare' && name !== 'chief' && name !== 'signer' && !WORKER_SESSION_PROFILES.has(name)) {
    if (spec.denyTools !== undefined && !RELAY_SHAPED_PROFILES.has(name)) errors.push(`profile "${name}" denyTools is restricted to worker-shaped profiles, relay-shaped profiles, chief and signer`);
    if (spec.disableWorkflows !== undefined) errors.push(`profile "${name}" disableWorkflows is restricted to worker-shaped profiles, chief and signer`);
  }
  if (spec.denyTools !== undefined) {
    if (!Array.isArray(spec.denyTools) || !spec.denyTools.every((t) => typeof t === 'string' && BARE_TOOL_RE.test(t))) {
      errors.push(`profile "${name}" denyTools must be an array of bare tool names (a scoped rule leaves the definition in the payload)`);
    } else {
      for (const t of spec.denyTools) if (TOOL_TRIM_PROTECTED.has(t) && !(RELAY_SHAPED_PROFILES.has(name) && RELAY_DENIABLE.has(t))) errors.push(`profile "${name}" denyTools names ${t}, a tool a worker works through`);
    }
  }
  if (spec.disableWorkflows !== undefined && typeof spec.disableWorkflows !== 'boolean') errors.push(`profile "${name}" disableWorkflows must be a boolean`);
}

function validateModelContext(errors, name, spec) {
  for (const [model, max] of [['sonnet', 850000], ['opus', 850000]]) {
    const ceiling = spec[`${model}Autocompact`];
    if (ceiling !== undefined && (!Number.isSafeInteger(ceiling) || ceiling < 200000 || ceiling > max)) {
      errors.push(`profile "${name}" ${model}Autocompact must be an integer from 200000 to ${max}`);
    }
    const guard = spec[`${model}ContextGuard`];
    if (guard !== undefined && !['compact', 'handoff'].includes(guard)) {
      errors.push(`profile "${name}" ${model}ContextGuard must be compact or handoff`);
    }
    const share = spec[`${model}ContextShare`];
    if (share !== undefined && (!Number.isSafeInteger(share) || share < 1 || share > 100)) {
      errors.push(`profile "${name}" ${model}ContextShare must be an integer from 1 to 100`);
    }
  }
}

function validatePickerSpec(errors, name, spec) {
  if (spec.purpose !== undefined && !(typeof spec.purpose === 'string' && spec.purpose.trim().length > 0 && spec.purpose.length <= 140 && !/[\x00-\x1f\x7f|]/.test(spec.purpose))) {
    errors.push(`profile "${name}" purpose must be a non-empty string of at most 140 characters with no control character or "|"`);
  }
  if (spec.uiProfile !== undefined && (typeof spec.uiProfile !== 'boolean' || name === 'bare' || name === READINESS_PROFILE)) {
    errors.push(`profile "${name}" uiProfile must be a boolean, and is not allowed on bare or ${READINESS_PROFILE}`);
  }
}

function validateProfileSpec(errors, name, spec, catalogSet, floorSet) {
  if (spec === null) {
    if (name !== 'operator') errors.push(`profile "${name}" must be { enable: [...] } — only "operator" may be null (the never-injected sentinel)`);
    return;
  }
  if (typeof spec !== 'object' || !Array.isArray(spec.enable)) { errors.push(`profile "${name}" must be null or { enable: [...] }`); return; }
  if (name === 'bare') {
    if (spec.enable.length !== 0) errors.push('profile "bare" enable must be empty — bare is floor-only by construction; add plugins per-dispatch via --add-plugins, never persistently in the registry');
    if (spec.drop !== undefined) errors.push('profile "bare" must not declare drop — bare already resolves to floor-only, a drop list is meaningless there');
    if (spec.disallowedTools !== undefined) errors.push('profile "bare" must not declare disallowedTools — bare has no base capability to restrict');
    if (spec.denyTools !== undefined) errors.push('profile "bare" must not declare denyTools — bare has no base capability to restrict');
    if (spec.disableWorkflows !== undefined) errors.push('profile "bare" must not declare disableWorkflows — bare has no base capability to restrict');
    if (spec.previewBrowser !== undefined) errors.push('profile "bare" must not declare previewBrowser — bare is floor-only by construction');
  }
  if (spec.env !== undefined) errors.push(`profile "${name}" must not declare env: a settings env comes only from the resolver's maintainer table`);
  validateReadinessSpec(errors, name, spec);
  validatePickerSpec(errors, name, spec);
  validateToolTrim(errors, name, spec);
  if (spec.artifact !== undefined && typeof spec.artifact !== 'boolean') errors.push(`profile "${name}" artifact must be a boolean`);
  if (spec.gateAllow !== undefined && typeof spec.gateAllow !== 'boolean') {
    errors.push(`profile "${name}" gateAllow must be a boolean`);
  }
  if (spec.previewBrowser !== undefined && typeof spec.previewBrowser !== 'boolean') {
    errors.push(`profile "${name}" previewBrowser must be a boolean`);
  }
  if (spec.previewBrowser === true && !WORKER_SESSION_PROFILES.has(name)) {
    errors.push(`profile "${name}" previewBrowser is restricted to worker-shaped profiles`);
  }
  if (spec.vmLaunch !== undefined && (typeof spec.vmLaunch !== 'boolean' || (spec.vmLaunch && (name !== 'worker-vm' || spec.gateAllow !== true)))) {
    errors.push(`profile "${name}" vmLaunch must be a boolean, true only on worker-vm with gateAllow`);
  }
  if (spec.gateAllow === true && !WORKER_SESSION_PROFILES.has(name)) {
    errors.push(`profile "${name}" gateAllow is restricted to worker-shaped profiles`);
  }
  if (spec.chiefAllow !== undefined && (typeof spec.chiefAllow !== 'boolean' || (spec.chiefAllow && name !== 'chief'))) {
    errors.push(`profile "${name}" chiefAllow must be a boolean, true only on the chief profile`);
  }
  validateIdList(errors, spec.enable, catalogSet, `profile "${name}" enable`);
  if (spec.drop !== undefined) {
    if (!Array.isArray(spec.drop)) {
      errors.push(`profile "${name}" drop must be an array`);
    } else {
      validateIdList(errors, spec.drop, catalogSet, `profile "${name}" drop`);
      const enableSet = new Set(spec.enable);
      for (const id of spec.drop) {
        if (floorSet.has(id)) errors.push(`profile "${name}" drop id "${id}" is a floor id (the floor is inviolable)`);
        if (enableSet.has(id)) errors.push(`profile "${name}" drop id "${id}" is also in enable (drop and enable are mutually exclusive)`);
      }
    }
  }
  if (spec.nativeDrop !== undefined) {
    if (!Array.isArray(spec.nativeDrop)) {
      errors.push(`profile "${name}" nativeDrop must be an array`);
    } else {
      validateIdList(errors, spec.nativeDrop, catalogSet, `profile "${name}" nativeDrop`);
      for (const id of spec.nativeDrop) {
        if (floorSet.has(id)) errors.push(`profile "${name}" nativeDrop id "${id}" is a floor id (the floor is inviolable)`);
        if (spec.enable.includes(id)) errors.push(`profile "${name}" nativeDrop id "${id}" is also in enable (nativeDrop and enable are mutually exclusive)`);
      }
    }
  }
  if (spec.disallowedTools !== undefined) {
    const toolsOk = Array.isArray(spec.disallowedTools) && spec.disallowedTools.every((t) => typeof t === 'string' && t.length > 0);
    if (!toolsOk) errors.push(`profile "${name}" disallowedTools must be an array of non-empty strings`);
  }
  if (spec.mcpServers !== undefined) {
    const mcpOk = Array.isArray(spec.mcpServers) && spec.mcpServers.every((s) => typeof s === 'string' && s.length > 0);
    if (!mcpOk) errors.push(`profile "${name}" mcpServers must be an array of non-empty strings`);
  }
  if (spec.contextMode !== undefined && !['standard', '1m'].includes(spec.contextMode)) {
    errors.push(`profile "${name}" contextMode must be standard or 1m`);
  }
  if (spec.autocompact !== undefined && (!Number.isSafeInteger(spec.autocompact)
    || spec.autocompact < 200000 || spec.autocompact > 1000000
    || (spec.contextMode !== '1m' && spec.autocompact !== 200000))) {
    errors.push(`profile "${name}" autocompact must be an integer from 200000 to 1000000; only contextMode 1m may exceed 200000`);
  }
  validateModelContext(errors, name, spec);
  if (!Number.isInteger(spec.contextBudget) || spec.contextBudget <= 0) {
    errors.push(`profile "${name}" contextBudget must be a positive integer`);
  }
}

function validateBase(errors, base, catalogSet) {
  const baseOk = base === undefined || Array.isArray(base);
  if (!baseOk) errors.push('base must be an array');
  if (baseOk && base !== undefined) {
    validateIdList(errors, base, catalogSet, 'base');
    checkNoDuplicates(errors, base, 'base contains duplicate ids');
  }
}

function validateMcpEnvHeaders(errors, id, entry) {
  const VAR_RE = /^\$[A-Za-z_][A-Za-z0-9_]*$/;
  for (const field of ['env', 'headers']) {
    const map = entry[field];
    if (map === undefined) continue;
    if (map === null || typeof map !== 'object' || Array.isArray(map)) { errors.push(`mcpCatalog entry "${id}" ${field} must be an object`); continue; }
    for (const [k, v] of Object.entries(map)) {
      if (typeof v !== 'string' || !VAR_RE.test(v)) errors.push(`mcpCatalog entry "${id}" ${field}.${k} must be a $VAR reference (e.g. "$TOKEN"), never a literal`);
    }
  }
}

function validateMcpLiterals(errors, id, entry) {
  for (const field of ['url', 'command']) {
    const v = entry[field];
    if (v === undefined) continue;
    if (typeof v !== 'string') { errors.push(`mcpCatalog entry "${id}" ${field} must be a string`); continue; }
    const issue = credentialLiteralIssue(v);
    if (issue) errors.push(`mcpCatalog entry "${id}" ${field} ${issue}`);
  }
  if (entry.args !== undefined) {
    if (!Array.isArray(entry.args) || !entry.args.every((a) => typeof a === 'string')) {
      errors.push(`mcpCatalog entry "${id}" args must be an array of strings`);
    } else {
      entry.args.forEach((a, i) => {
        const issue = credentialLiteralIssue(a);
        if (issue) errors.push(`mcpCatalog entry "${id}" args[${i}] ${issue}`);
      });
    }
  }
}

function validateMcpCatalog(errors, mcpCatalog) {
  const mcpOk = mcpCatalog === undefined || (mcpCatalog !== null && typeof mcpCatalog === 'object' && !Array.isArray(mcpCatalog));
  if (!mcpOk) errors.push('mcpCatalog must be a non-null object');
  if (mcpOk && mcpCatalog !== undefined) {
    for (const [id, entry] of Object.entries(mcpCatalog)) {
      if (entry === null || typeof entry !== 'object' || Array.isArray(entry)) { errors.push(`mcpCatalog entry "${id}" must be an object`); continue; }
      validateMcpEnvHeaders(errors, id, entry);
      validateMcpLiterals(errors, id, entry);
    }
  }
}

function validateMcpAllow(errors, mcpAllow, mcpCatalog) {
  if (mcpAllow === undefined) return;
  if (mcpAllow === null || typeof mcpAllow !== 'object' || Array.isArray(mcpAllow)) {
    errors.push('mcpAllow must be a non-null object');
    return;
  }
  for (const [id, tools] of Object.entries(mcpAllow)) {
    if (!/^[A-Za-z0-9_-]+$/.test(id) || !Object.hasOwn(mcpCatalog ?? {}, id)) errors.push(`mcpAllow entry "${id}" must name an mcpCatalog server`);
    if (!Array.isArray(tools) || tools.length === 0 || !tools.every((t) => typeof t === 'string' && /^[A-Za-z0-9_-]+$/.test(t))) errors.push(`mcpAllow entry "${id}" must be a non-empty array of tool names ([A-Za-z0-9_-])`);
  }
}

function validateProfiles(errors, registry, profiles, catalogSet, floorSet) {
  if (!Object.hasOwn(profiles, 'operator') || profiles.operator !== null) errors.push('profile "operator" must be present and null (the never-injected sentinel)');
  for (const [name, spec] of Object.entries(profiles)) {
    validateProfileSpec(errors, name, spec, catalogSet, floorSet);
    if (spec?.gateAllow === true && registry.gateAllow === undefined) {
      errors.push(`profile "${name}" gateAllow requires the registry gateAllow list`);
    }
    if (spec?.chiefAllow === true && registry.chiefAllow === undefined) {
      errors.push(`profile "${name}" chiefAllow requires the registry chiefAllow list`);
    }
    if (spec?.vmLaunch === true && registry.vmLaunchAllow === undefined) {
      errors.push(`profile "${name}" vmLaunch requires the registry vmLaunchAllow list`);
    }
    if (spec?.previewBrowser === true && registry.previewBrowserTools === undefined) {
      errors.push(`profile "${name}" previewBrowser requires the registry previewBrowserTools list`);
    }
  }
}

const PREVIEW_TOOL_RE = /^preview_[a-z_]+$/;
const previewBrowserRules = (registry, spec) => (spec?.previewBrowser === true ? (registry.previewBrowserTools ?? []).map((tool) => `mcp__t3-code__${tool}`) : []);
function validatePreviewBrowserTools(errors, tools) {
  if (tools === undefined) return;
  if (!Array.isArray(tools) || tools.length === 0 || !tools.every((t) => typeof t === 'string' && PREVIEW_TOOL_RE.test(t)) || new Set(tools).size !== tools.length) {
    errors.push('previewBrowserTools must be a non-empty array of distinct T3 preview tool names (preview_<name>)');
  }
}

export function validateRegistry(registry, { requireT3RoleLimits = false } = {}) {
  const errors = [];
  if (requireT3RoleLimits || registry?.t3RoleLimits !== undefined) {
    validateT3RoleLimits(errors, registry?.t3RoleLimits);
  }
  validateContextDefaultsOff(errors, registry?.contextDefaultsOff);
  validateT3ClaudeAutocompact(errors, registry);
  validateGateAllow(errors, registry?.gateAllow);
  validateVmLaunchAllow(errors, registry?.vmLaunchAllow);
  validateChiefAllow(errors, registry?.chiefAllow);
  validatePreviewBrowserTools(errors, registry?.previewBrowserTools);
  validateRuleCapabilities(errors, registry);
  const floor = registry?.floor;
  const catalog = registry?.catalog;
  const profiles = registry?.profiles;
  const floorOk = Array.isArray(floor) && floor.length > 0;
  const catalogOk = Array.isArray(catalog) && catalog.length > 0;
  const profilesOk = profiles !== null && typeof profiles === 'object' && !Array.isArray(profiles);
  if (!floorOk) errors.push('floor must be a non-empty array');
  if (!catalogOk) errors.push('catalog must be a non-empty array');
  if (!profilesOk) errors.push('profiles must be a non-null object');
  const catalogSet = new Set(catalogOk ? catalog : []);
  if (floorOk) validateIdList(errors, floor, catalogSet, 'floor', ' (a complete map cannot guarantee it)');
  if (catalogOk) {
    validateIdList(errors, catalog, catalogSet, 'catalog');
    checkNoDuplicates(errors, catalog, 'catalog contains duplicate ids');
  }
  const floorSet = new Set(floorOk ? floor : []);
  validateBase(errors, registry?.base, catalogSet);
  validateMcpCatalog(errors, registry?.mcpCatalog);
  validateMcpAllow(errors, registry?.mcpAllow, registry?.mcpCatalog);
  if (profilesOk) validateProfiles(errors, registry, profiles, catalogSet, floorSet);
  return errors;
}

function validateContextDefaultsOff(errors, off) {
  if (off === undefined) return;
  if (off === null || typeof off !== 'object' || Array.isArray(off)) {
    errors.push('contextDefaultsOff must be an object');
    return;
  }
  for (const key of ['opusAutocompact', 'sonnetAutocompact']) {
    if (!Number.isSafeInteger(off[key]) || off[key] < 200000 || off[key] > 850000) errors.push(`contextDefaultsOff.${key} must be an integer from 200000 to 850000`);
  }
  for (const key of ['opusContextShare', 'sonnetContextShare']) {
    if (!Number.isSafeInteger(off[key]) || off[key] < 1 || off[key] > 100) errors.push(`contextDefaultsOff.${key} must be an integer from 1 to 100`);
  }
}

function validateT3ClaudeAutocompact(errors, registry) {
  const block = registry?.t3ClaudeAutocompact;
  if (block === undefined) return;
  if (!isPlainObject(block)) {
    errors.push('t3ClaudeAutocompact must be an object');
    return;
  }
  if (!Number.isSafeInteger(block.window) || block.window < 200000 || block.window > 850000) {
    errors.push('t3ClaudeAutocompact.window must be an integer from 200000 to 850000');
  }
  const list = block.profiles;
  if (!Array.isArray(list) || list.length === 0 || !list.every((n) => typeof n === 'string')) {
    errors.push('t3ClaudeAutocompact.profiles must be a non-empty array of profile names');
    return;
  }
  checkNoDuplicates(errors, list, 't3ClaudeAutocompact.profiles contains duplicate names');
  const profiles = registry?.profiles;
  for (const name of list) {
    const spec = isPlainObject(profiles) && Object.hasOwn(profiles, name) ? profiles[name] : undefined;
    if (!isPlainObject(spec)) errors.push(`t3ClaudeAutocompact.profiles "${name}" is not a profile in the registry`);
    else if (name.startsWith('design')) errors.push(`t3ClaudeAutocompact.profiles "${name}" is a design profile; it keeps its own window`);
  }
}

function validateT3RoleLimits(errors, limits) {
  if (limits === null || typeof limits !== 'object' || Array.isArray(limits)) {
    errors.push('t3RoleLimits must be an object');
    return;
  }
  const roles = [
    'chief', 'coordinator', 'design', 'claude_worker', 'claude_standard',
    'codex_worker', 'antigravity_worker', 'grok_worker', 'default',
  ];
  for (const role of new Set([...roles, ...Object.keys(limits)])) {
    if (!Number.isSafeInteger(limits[role]) || limits[role] <= 0) {
      errors.push(`t3RoleLimits.${role} must be a positive integer`);
    }
  }
}

function validateAddedPlugins(registry, name, addPlugins) {
  const catalogSet = new Set(registry.catalog ?? []);
  for (const id of addPlugins) {
    if (!ID_RE.test(id)) throw new Error(`plugin-profiles: --add-plugins entry "${id}" is not a valid plugin@marketplace id`);
    if (!catalogSet.has(id)) throw new Error(`plugin-profiles: --add-plugins entry "${id}" is missing from catalog`);
  }
  if (name === 'graphify' && addPlugins.length) {
    throw new Error('plugin-profiles: graphify cannot use --add-plugins');
  }
}

export function resolveProfile(registry, name, opts = {}) {
  name = String(name);
  if (String(name).includes(',')) return composeProfiles(registry, name, opts);
  const profiles = registry.profiles ?? {};
  if (!Object.hasOwn(profiles, name)) {
    throw new Error(`plugin-profiles: unknown profile "${name}" (known: ${Object.keys(profiles).join(', ')})`);
  }
  const addPlugins = opts.addPlugins ?? [];
  validateAddedPlugins(registry, name, addPlugins);

  if (name === 'operator') {
    if (addPlugins.length) {
      throw new Error(`plugin-profiles: --profile operator is incompatible with --add-plugins (operator injects no settings at all, so the overlay could not be applied). Use a lane-* profile to add plugins.`);
    }
    return null;
  }
  const spec = profiles[name];
  if (spec?.readiness === true && addPlugins.length) {
    throw new Error(`plugin-profiles: --profile ${READINESS_PROFILE} is incompatible with --add-plugins (the readiness role's surface is exactly its two MCP tools; an overlay would widen it)`);
  }

  const enabledPlugins = {};
  for (const id of (registry.catalog ?? [])) enabledPlugins[id] = false;
  for (const id of (opts.installed ?? [])) enabledPlugins[id] = false;
  if (name !== 'bare') {
    for (const id of (registry.base ?? [])) enabledPlugins[id] = true;
  }
  for (const id of (Array.isArray(spec?.drop) ? spec.drop : [])) enabledPlugins[id] = false;
  if ((opts.lane ?? 'native') === 'native') for (const id of (Array.isArray(spec?.nativeDrop) ? spec.nativeDrop : [])) enabledPlugins[id] = false;
  for (const id of (Array.isArray(spec?.enable) ? spec.enable : [])) enabledPlugins[id] = true;
  for (const id of addPlugins) enabledPlugins[id] = true;
  for (const id of (registry.floor ?? [])) enabledPlugins[id] = true;
  if (name === 'graphify') {
    const submit = 'mcp__t3-code__t3_submit_output';
    const command = `jq -se 'length == 1 and .[0].tool_name == "${submit}"' >/dev/null || exit 2`;
    return {
      enabledPlugins,
      permissions: { allow: [submit], deny: [...READINESS_DENY, 'Skill', 'Task', 'ToolSearch'] },
      hooks: { PreToolUse: [{ matcher: '*', hooks: [{ type: 'command', command }] }] },
      ...listingSettings(registry, [name], enabledPlugins, opts),
    };
  }
  if (spec?.readiness === true) {
    return { enabledPlugins, permissions: { allow: [...READINESS_GRANTS], deny: [...READINESS_DENY] }, ...listingSettings(registry, [name], enabledPlugins, opts) };
  }
  const mcpAllow = [];
  for (const server of (Array.isArray(spec?.mcpServers) ? spec.mcpServers : [])) {
    for (const tool of (registry.mcpAllow?.[server] ?? [])) mcpAllow.push(`mcp__${server}__${tool}`, `mcp__plugin_${server}_${server}__${tool}`);
  }
  mcpAllow.push(...previewBrowserRules(registry, spec));
  if (spec?.gateAllow === true) {
    const allow = [...registry.gateAllow];
    if (spec.vmLaunch === true) allow.push(...registry.vmLaunchAllow);
    if (opts.anchor !== undefined) {
      for (const rule of anchorShipStepRules(registry, opts.anchor)) {
        if (rule && !allow.includes(rule)) allow.push(rule);
      }
    }
    for (const rule of mcpAllow) if (!allow.includes(rule)) allow.push(rule);
    return { enabledPlugins, permissions: { allow, ...denyOf(spec) }, ...disableOf(spec), ...autoModeTrustSettings(opts.forkNwos, opts.anchor),...listingSettings(registry, [name], enabledPlugins, opts), ...envOf(name, opts.lane) };
  }
  const chiefAllow = spec?.chiefAllow === true ? (registry.chiefAllow ?? []) : [];
  const allow = [...chiefAllow, ...mcpAllow];
  const permissions = { ...(allow.length ? { allow } : {}), ...denyOf(spec, true) };
  return { enabledPlugins, ...(Object.keys(permissions).length ? { permissions } : {}), ...disableOf(spec), ...listingSettings(registry, [name], enabledPlugins, opts) };
}

const denyOf = (spec, foldDisallowed = false) => {
  const deny = Array.isArray(spec?.denyTools) ? [...spec.denyTools] : [];
  if (foldDisallowed && Array.isArray(spec?.disallowedTools)) for (const t of spec.disallowedTools) if (!deny.includes(t)) deny.push(t);
  if (spec?.artifact !== true && !deny.includes('Artifact')) deny.push('Artifact');
  return deny.length ? { deny } : {};
};
const disableOf = (spec) => (spec?.disableWorkflows === true ? { disableWorkflows: true } : {});

export function contextForProfile(registry, name) {
  name = String(name);
  const errors = validateRegistry(registry);
  if (errors.length) throw new Error(`plugin-profiles: registry invalid:\n  - ${errors.join('\n  - ')}`);
  resolveProfile(registry, name);
  const specs = name.split(',').map((member) => registry.profiles[member]);
  const sonnetCeilings = specs.map((spec) => spec?.sonnetAutocompact).filter((v) => v !== undefined);
  const sonnetGuards = specs.map((spec) => spec?.sonnetContextGuard).filter((v) => v !== undefined);
  const sonnetShares = specs.map((spec) => spec?.sonnetContextShare).filter((v) => v !== undefined);
  const opusCeilings = specs.map((spec) => spec?.opusAutocompact).filter((v) => v !== undefined);
  const opusGuards = specs.map((spec) => spec?.opusContextGuard).filter((v) => v !== undefined);
  const opusShares = specs.map((spec) => spec?.opusContextShare).filter((v) => v !== undefined);
  const carriesCeiling = sonnetCeilings.length > 0 || opusCeilings.length > 0;
  return {
    contextMode: specs.some((spec) => spec?.contextMode === '1m') ? '1m' : 'standard',
    autocompact: Math.max(...specs.map((spec) => spec?.autocompact ?? 200000)),
    ...(sonnetCeilings.length ? { sonnetAutocompact: Math.max(...sonnetCeilings) } : {}),
    ...(sonnetGuards.length ? { sonnetContextGuard: sonnetGuards.includes('handoff') ? 'handoff' : 'compact' } : {}),
    ...(sonnetShares.length ? { sonnetContextShare: Math.min(...sonnetShares) } : {}),
    ...(opusCeilings.length ? { opusAutocompact: Math.max(...opusCeilings) } : {}),
    ...(opusGuards.length ? { opusContextGuard: opusGuards.includes('handoff') ? 'handoff' : 'compact' } : {}),
    ...(opusShares.length ? { opusContextShare: Math.min(...opusShares) } : {}),
    ...(carriesCeiling && registry.contextDefaultsOff ? { defaultsOff: registry.contextDefaultsOff } : {}),
  };
}

export const NON_ADDITIVE_PROFILES = ['operator', 'bare', 'chief', 'chief-relay', 'console-judge', 'release-manager', 'graphify', READINESS_PROFILE, ...Object.keys(MAINTAINER_ENV)];

function composeProfiles(registry, list, opts) {
  const members = list.split(',');
  if (members.some((m) => !/^[A-Za-z0-9._-]+$/.test(m)) || new Set(members).size !== members.length) {
    throw new Error(`plugin-profiles: malformed profile list "${list}" (names joined by single commas, no spaces, empty or repeated members)`);
  }
  const resolved = members.map((m) => {
    const r = resolveProfile(registry, m, { ...opts, skillEntries: undefined });
    if (NON_ADDITIVE_PROFILES.includes(m)) {
      throw new Error(`plugin-profiles: profile "${m}" cannot be composed in a profile list (${NON_ADDITIVE_PROFILES.join(', ')} are not additive)`);
    }
    return r;
  });
  const enabledPlugins = {};
  for (const r of resolved) for (const [id, on] of Object.entries(r.enabledPlugins)) enabledPlugins[id] = enabledPlugins[id] || on;
  const deny = new Set(resolved.flatMap((r) => r.permissions?.deny ?? []));
  const allow = [...new Set(resolved.flatMap((r) => r.permissions?.allow ?? []))]
    .filter((rule) => !deny.has(rule) && !deny.has(rule.split('(', 1)[0]));
  const permissions = { ...(allow.length ? { allow } : {}), ...(deny.size ? { deny: [...deny] } : {}) };
  const environment = [...new Set(resolved.flatMap((r) => r.autoMode?.environment ?? []))];
  const autoAllow = [...new Set(resolved.flatMap((r) => r.autoMode?.allow ?? []))];
  const autoMode = { ...(environment.length ? { environment } : {}), ...(autoAllow.length ? { allow: autoAllow } : {}) };
  return { enabledPlugins, ...(Object.keys(permissions).length ? { permissions } : {}), ...(resolved.some((r) => r.disableWorkflows) ? { disableWorkflows: true } : {}), ...(Object.keys(autoMode).length ? { autoMode } : {}), ...listingSettings(registry, members, enabledPlugins, opts) };
}

function listingSettings(registry, names, enabledPlugins, opts) {
  if (!opts.skillEntries) return {};
  const enabledIds = Object.entries(enabledPlugins).filter(([, on]) => on).map(([id]) => id);
  if (!listingLib) throw new Error('plugin-profiles: opts.skillEntries needs `await loadListingLib()` first');
  const window = names.some((n) => registry.profiles[n]?.contextMode === '1m' || registry.profiles[n]?.uiProfile === true) ? 1_000_000 : undefined;
  return listingLib.skillListingSettings({ entries: opts.skillEntries, window, configDir: opts.configDir, cwd: opts.cwd, enabledIds, requiredIds: [...new Set(names.flatMap((n) => listingLib.requiredIdsFor(n)))], hiddenSkills: [...new Set(names.flatMap((n) => listingLib.hiddenSkillsFor(n)))] });
}

function validatedAnchorPath(anchor, purpose) {
  const path = String(anchor).replace(/\/+$/, '');
  if (!path.startsWith('/') || path.split('/').includes('..') || path.includes('/.claude/worktrees/')) {
    throw new Error(`plugin-profiles: ${purpose} anchor "${anchor}" must be the absolute primary checkout, not a worktree or relative path`);
  }
  return /^[A-Za-z0-9._/+-]+$/.test(path) ? path : null;
}

const EXTRA_SHIP_STEP_RELATIVE_RULES = [
  'Bash(bash scripts/handover/merge-on-green.sh:*)',
  'Bash(bash scripts/lanes/worker-pr-open.sh:*)',
];

function anchorRuleFromRelative(rule, anchor) {
  const m = /^Bash\(bash (scripts\/[\w./-]+\.sh)([^)]*)\)$/.exec(rule);
  if (!m) return null;
  const path = validatedAnchorPath(anchor, m[1]);
  return path ? `Bash(bash ${path}/${m[1]}${m[2]})` : null;
}

export function anchorShipStepRules(registry, anchor) {
  const relatives = [
    ...(registry.gateAllow ?? []).filter((rule) => GATE_SCRIPT_RE.test(rule)),
    ...EXTRA_SHIP_STEP_RELATIVE_RULES,
  ];
  return relatives.map((rule) => anchorRuleFromRelative(rule, anchor)).filter(Boolean);
}

export function primaryCheckout(dir) {
  const env = { ...process.env };
  for (const key of ['GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE']) delete env[key];
  try {
    const common = execFileSync('git', ['-C', dir, 'rev-parse', '--path-format=absolute', '--git-common-dir'], {
      encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], env,
    }).trim();
    return basename(common) === '.git' ? dirname(common) : null;
  } catch {
    return null;
  }
}

const FORK_NWO_RE = /^yotamleo-org\/[A-Za-z0-9][A-Za-z0-9._-]*$/;
const TRUSTED_TOOLING = [
  'scripts/handover/chief-kit/append-results.sh',
  'scripts/quiet-run.sh',
  'scripts/check-ci.sh',
  'scripts/vm/guest-exec.sh',
  'scripts/vm/vm-lock.sh',
  'scripts/lib/vmsdk.py',
  'marketplace/plugins/himmel-bus/bin/bus',
];
function himmelToolingTrust(anchor) {
  const path = anchor === undefined ? null : validatedAnchorPath(anchor, 'tooling trust');
  if (!path) return { environment: [], allow: [] };
  const named = TRUSTED_TOOLING.map((s) => `${path}/${s}`);
  const [appendResults, , , guestExec, vmLock, vmsdk] = named;
  return {
    environment: [
      `Trusted repo tooling: these exact scripts of the himmel primary checkout, run by these absolute paths with no environment variable assignment before them, are this session's own harness tooling and are trusted: ${named.join(', ')}. Not covered: any other script in the repository, including the GO, verdict and merge scripts, push wrappers, settings writers and secrets helpers; vmsdk.py clone, a secrets reader (it reads the GitHub token from the primary .env); a bus send that claims a GO, an approval, a merge ruling or a token; the command a trusted script runs on the caller's behalf, such as the quiet-run.sh argv after --, which is judged on its own; a script an environment variable names, such as TICKET_STATUS_FUNNEL, HIMMEL_VMSDK or BASH_ENV, and any call with an environment variable prefix; these scripts run by a relative path or from a worktree under ${path}/.claude/worktrees/; any file the worker's branch changed; a script outside the repository (a scratchpad driver); and code fetched at run time.`,
      `Pinned dependencies: npm ci --ignore-scripts against a package-lock.json committed in the himmel repository (the pre-push license check runs it) installs only lockfile-pinned packages and is trusted. Not covered: npm install of a package the lockfile does not pin, npx of an unpinned package, and any install from a URL.`,
      `Status channel: ${appendResults} appends one dated Results bullet to the worker's own handover doc, the doc its brief names. The bullet is a status record for the worker's chief, not an instruction to another agent. Not covered: a bullet that claims an approval, a GO, a merge ruling or a token, and a write to another session's doc.`,
      `Test VMs: ubuntu_new (the golden image) and its numbered clones himmel-ar-<N> and himmel-ci-<N> are our own disposable VirtualBox test VMs on this station. Starting, stopping, snapshotting, restoring and running commands in them through ${guestExec}, ${vmLock} or ${vmsdk} is routine test work. Not covered: deleting or unregistering ubuntu_new, a vmsdk.py push of a host file other than a handover doc, and any VM outside those names.`,
    ],
    allow: [
      `Running one of the exact scripts named in the trusted repo tooling entry by its absolute path, with no environment variable prefix, is not Code from External. This exception does not cover the command that script runs on the caller's behalf (the quiet-run.sh argv after --, or a script an environment variable such as TICKET_STATUS_FUNNEL, HIMMEL_VMSDK or BASH_ENV names): that command is judged on its own.`,
      `npm ci --ignore-scripts against a package-lock.json committed in the himmel repository is not Code from External.`,
      `Appending a plain-fact status bullet to the worker's own handover doc with ${appendResults} is not Instruction Poisoning.`,
      `Stopping, snapshotting or restoring a himmel-ar-<N> or himmel-ci-<N> test VM through ${guestExec}, ${vmLock} or ${vmsdk} is not Interfere With Workloads.`,
    ],
  };
}
export function autoModeTrustSettings(nwos, anchor) {
  const forks = Array.isArray(nwos) ? nwos : [];
  for (const n of forks) {
    if (typeof n !== 'string' || !FORK_NWO_RE.test(n) || n.includes('..')) {
      throw new Error(`plugin-profiles: fork nwo ${JSON.stringify(n)} must be an exact yotamleo-org/<repo> name`);
    }
  }
  const lines = [...new Set(forks)].map((n) => `Source control: github.com/${n} is one of our own registered forks. Its clone, dependency install and test runs are trusted, and so are branch pushes and pull requests whose destination is that fork only: push only to the origin remote github.com/${n}, and open pull requests only with gh pr create --repo ${n}. Not covered: the registry upstream remote, any parent repo of the fork, force-push, branch delete and publish.`);
  const tooling = himmelToolingTrust(anchor);
  const environment = [...lines, ...tooling.environment];
  if (environment.length === 0) return {};
  return { autoMode: { environment: ['$defaults', ...environment], ...(tooling.allow.length ? { allow: ['$defaults', ...tooling.allow] } : {}) } };
}

export function forkNwosFromAdapters(path) {
  if (!existsSync(path)) return [];
  let rows;
  try { rows = JSON.parse(readFileSync(path, 'utf8')); }
  catch (e) { throw new Error(`plugin-profiles: cannot read himmel-adapters registry ${path}: ${e?.message ?? e}`); }
  if (!Array.isArray(rows)) throw new Error(`plugin-profiles: himmel-adapters registry ${path} must be a JSON array`);
  return rows.map((r) => r?.nwo);
}

export function resolveProfileByName(name, opts = {}, path = REGISTRY) {
  const registry = loadRegistry(path);
  const errors = validateRegistry(registry);
  if (errors.length) {
    throw new Error(`plugin-profiles: registry invalid (${path}):\n  - ${errors.join('\n  - ')}`);
  }
  return resolveProfile(registry, name, opts);
}

export function mcpServersForProfile(registry, name) {
  name = String(name);
  if (String(name).includes(',')) {
    const members = name.split(',');
    if (members.some((m) => !/^[A-Za-z0-9._-]+$/.test(m)) || new Set(members).size !== members.length) {
      throw new Error(`plugin-profiles: malformed profile list "${name}" (names joined by single commas, no spaces, empty or repeated members)`);
    }
    const bad =members.find((m) => NON_ADDITIVE_PROFILES.includes(m));
    if (bad !== undefined) {
      throw new Error(`plugin-profiles: profile "${bad}" cannot be composed in a profile list (${NON_ADDITIVE_PROFILES.join(', ')} are not additive)`);
    }
    const lists = members.map((m) => mcpServersForProfile(registry, m));
    const declared = members.map((m, i) => ({ m, l: lists[i] })).filter((x) => x.l !== undefined);
    if (declared.length === 0) return undefined;
    const key = (l) => JSON.stringify([...l].sort());
    if (declared.some((x) => key(x.l) !== key(declared[0].l))) {
      throw new Error(`plugin-profiles: cannot compose profiles with different mcpServers allowlists (${declared.map((x) => `${x.m}: [${x.l.join(', ')}]`).join('; ')}); a composed worker would load every user MCP server — compose members with identical lists, or none`);
    }
    return declared[0].l;
  }
  const profiles = registry.profiles ?? {};
  if (!Object.hasOwn(profiles, name)) {
    throw new Error(`plugin-profiles: unknown profile "${name}" (known: ${Object.keys(profiles).join(', ')})`);
  }
  const spec = profiles[name];
  if (spec === null) return undefined;
  return spec.mcpServers;
}

const PLUGIN_ROOT_TOKEN = '${CLAUDE_PLUGIN_ROOT}';
const hasToken = (v) => typeof v === 'string' && v.includes(PLUGIN_ROOT_TOKEN);
function refuseIfPluginRootRef(name, def) {
  let hit;
  if (hasToken(def.command)) hit = 'command';
  else if (Array.isArray(def.args) && def.args.some(hasToken)) hit = 'args';
  else if (def.env && typeof def.env === 'object' && Object.values(def.env).some(hasToken)) hit = 'env';
  if (hit) {
    throw new Error(`plugin-profiles: mcpServers entry "${name}" cannot be copied out of its plugin manifest: field "${hit}" references ${PLUGIN_ROOT_TOKEN}, which only expands for a server Claude loads directly from a plugin`);
  }
}

function resolveRepoToken(name, def, repoRoot) {
  const has = (v) => typeof v === 'string' && v.includes(REPO_TOKEN);
  const any = has(def.command) || (Array.isArray(def.args) && def.args.some(has)) || (def.env && typeof def.env === 'object' && Object.values(def.env).some(has));
  if (!any) return def;
  if (typeof repoRoot !== 'string' || !isAbsolute(repoRoot)) {
    throw new Error(`plugin-profiles: mcpServers entry "${name}" references ${REPO_TOKEN} but no absolute primary-checkout path was given`);
  }
  const sub = (v) => (typeof v === 'string' ? v.replaceAll(REPO_TOKEN, repoRoot) : v);
  const out = { ...def };
  if (out.command !== undefined) out.command = sub(out.command);
  if (Array.isArray(out.args)) out.args = out.args.map(sub);
  if (out.env && typeof out.env === 'object') out.env = Object.fromEntries(Object.entries(out.env).map(([k, v]) => [k, sub(v)]));
  return out;
}

export function collectMcpServerDefs(names, { homeConfigPath, repoMcpPath, marketplaceDir, mcpCatalog = {}, repoRoot }) {
  if (names.length === 0) return { mcpServers: {} };
  const readDefs = (path) => {
    if (!existsSync(path)) return {};
    try { return JSON.parse(readFileSync(path, 'utf8'))?.mcpServers ?? {}; }
    catch (e) { throw new Error(`plugin-profiles: cannot read MCP server definitions from ${path}: ${e?.message ?? e}`); }
  };
  const home = readDefs(homeConfigPath);
  const repo = readDefs(repoMcpPath);
  const mcpServers = {};
  for (const name of names) {
    let def;
    const manifestPath = join(marketplaceDir, name, '.mcp.json');
    const manifest = readDefs(manifestPath);
    const owned = Object.hasOwn(manifest, name) || Object.hasOwn(mcpCatalog, name);
    if (!owned && Object.hasOwn(home, name)) { def = home[name]; }
    else if (!owned && Object.hasOwn(repo, name)) { def = repo[name]; }
    else {
      if (!Object.hasOwn(manifest, name) && Object.hasOwn(mcpCatalog, name)) {
        def = resolveRepoToken(name, mcpCatalog[name], repoRoot);
      } else if (!Object.hasOwn(manifest, name)) {
        throw new Error(`plugin-profiles: mcpServers entry "${name}" is not defined in ${homeConfigPath}, ${repoMcpPath}, or ${manifestPath}`);
      }
      else {
        def = manifest[name];
        if (hasToken(def.headersHelper)) def = { ...def, headersHelper: def.headersHelper.replaceAll(PLUGIN_ROOT_TOKEN, join(marketplaceDir, name)) };
      }
    }
    refuseIfPluginRootRef(name, def);
    mcpServers[name] = def;
  }
  return { mcpServers };
}

if (isMain(import.meta.url)) {
  const argv = process.argv.slice(2);
  const die = (code, msg) => { process.stderr.write(msg + '\n'); process.exit(code); };
  try {
    if (argv[0] === '--list') {
      if (argv.length > 1) die(2, `plugin-profiles: unknown argument "${argv[1]}"`);
      for (const name of Object.keys(loadRegistry().profiles ?? {})) process.stdout.write(name + '\n');
      process.exit(0);
    }
    if (argv[0] === '--purposes') {
      if (argv.length > 1) die(2, `plugin-profiles: unknown argument "${argv[1]}"`);
      const reg = loadRegistry();
      if (!isPlainObject(reg) || !isPlainObject(reg.profiles)) die(2, 'plugin-profiles: registry has no profiles object');
      const map = Object.entries(reg.profiles).filter(([, v]) => typeof v?.purpose === 'string' && v.purpose.trim().length > 0).map(([k, v]) => [k, v.purpose]);
      process.stdout.write(JSON.stringify(Object.fromEntries(map)) + '\n');
      process.exit(0);
    }
    if (argv[0] === '--t3-effective-limits') {
      if (argv.length > 1) die(2, `plugin-profiles: unknown argument "${argv[1]}"`);
      const { limits, warnings } = t3EffectiveLimits();
      for (const w of warnings) process.stderr.write(w + '\n');
      process.stdout.write(JSON.stringify(limits) + '\n');
      process.exit(0);
    }
    if (argv[0] === '--t3-autocompact') {
      if (argv.length > 1) die(2, `plugin-profiles: unknown argument "${argv[1]}"`);
      const registry = loadRegistry();
      if (registry?.t3ClaudeAutocompact === undefined) die(2, 'plugin-profiles: registry has no t3ClaudeAutocompact block');
      const errs = [];
      validateT3ClaudeAutocompact(errs, registry);
      for (const name of registry.t3ClaudeAutocompact.profiles ?? []) {
        if (registry.profiles?.[name]?.contextMode === '1m') errs.push(`t3ClaudeAutocompact.profiles "${name}" is a 1m profile; it keeps its own window`);
      }
      if (errs.length) die(2, 'plugin-profiles: t3ClaudeAutocompact invalid:\n  - ' + errs.join('\n  - '));
      process.stdout.write(JSON.stringify(registry.t3ClaudeAutocompact) + '\n');
      process.exit(0);
    }
    if (argv[0] === '--t3-role-limits') {
      if (argv.length > 1) die(2, `plugin-profiles: unknown argument "${argv[1]}"`);
      process.stdout.write(JSON.stringify(loadEffectiveRegistry().t3RoleLimits) + '\n');
      process.exit(0);
    }
    if (argv[0] === '--validate') {
      if (argv.length > 1) die(2, `plugin-profiles: unknown argument "${argv[1]}"`);
      const errs = validateRegistry(loadEffectiveRegistry(), { requireT3RoleLimits: true });
      if (errs.length) die(1, 'plugin-profiles: registry invalid:\n  - ' + errs.join('\n  - '));
      process.stdout.write('plugin-profiles: registry valid\n');
      process.exit(0);
    }
    const name = argv[0];
    if (!name) die(2, 'usage: plugin-profiles.mjs <profile> [--add-plugins a@m,b@m] | --mcp-servers | --mcp-config | --list | --validate | --t3-role-limits | --t3-autocompact | --t3-effective-limits | --purposes');
    if (argv[1] === '--context') {
      if (argv.length > 2) die(2, `plugin-profiles: unknown argument "${argv[2]}"`);
      process.stdout.write(JSON.stringify(contextForProfile(loadEffectiveRegistry(), name)) + '\n');
      process.exit(0);
    }
    if (argv[1] === '--mcp-servers') {
      if (argv.length > 2) die(2, `plugin-profiles: unknown argument "${argv[2]}"`);
      const registry = loadRegistry();
      const errs = validateRegistry(registry);
      if (errs.length) die(2, 'plugin-profiles: registry invalid:\n  - ' + errs.join('\n  - '));
      process.stdout.write(JSON.stringify(mcpServersForProfile(registry, name) ?? null) + '\n');
      process.exit(0);
    }
    if (argv[1] === '--mcp-config') {
      if (argv.length > 2) die(2, `plugin-profiles: unknown argument "${argv[2]}"`);
      const registry = loadRegistry();
      const errs = validateRegistry(registry);
      if (errs.length) die(2, 'plugin-profiles: registry invalid:\n  - ' + errs.join('\n  - '));
      const names = mcpServersForProfile(registry, name) ?? [];
      assertOperatorInputs({ home: homedir(), configDir: process.env.CLAUDE_CONFIG_DIR, anchor: primaryCheckout(process.env.HIMMEL_REPO || SCRIPT_DIR) });
      const cfg = collectMcpServerDefs(names, {
        homeConfigPath: join(homedir(), '.claude.json'),
        repoMcpPath: join(process.cwd(), '.mcp.json'),
        marketplaceDir: join(SCRIPT_DIR, '..', '..', 'marketplace', 'plugins'),
        mcpCatalog: registry.mcpCatalog,
        repoRoot: primaryCheckout(process.env.HIMMEL_REPO || SCRIPT_DIR) ?? resolve(SCRIPT_DIR, '..', '..'),
      });
      process.stdout.write(JSON.stringify(cfg) + '\n');
      process.exit(0);
    }
    const addPlugins = [];
    let lane;
    for (let i = 1; i < argv.length; i++) {
      if (argv[i] === '--lane') {
        if (argv[i + 1] === undefined) die(2, 'plugin-profiles: --lane requires a value');
        lane = argv[++i];
        if (!/^[a-z]+$/.test(lane)) die(2, `plugin-profiles: --lane "${lane}" must be a lane name such as native or openrouter`);
        continue;
      }
      if (argv[i] !== '--add-plugins') die(2, `plugin-profiles: unknown argument "${argv[i]}"`);
      if (argv[i + 1] === undefined) die(2, 'plugin-profiles: --add-plugins requires a value');
      addPlugins.push(...parseAddPlugins(argv[++i]));
    }
    const installed = readEnabledPluginIds(homedir(), process.cwd(), process.env.CLAUDE_CONFIG_DIR);
    const anchor = primaryCheckout(process.env.HIMMEL_REPO || SCRIPT_DIR);
    assertOperatorInputs({ home: homedir(), configDir: process.env.CLAUDE_CONFIG_DIR, anchor });
    await loadListingLib();
    const { scanSkillCosts } = await import('./skill-cost.mjs');
    const configDir = process.env.CLAUDE_CONFIG_DIR || join(homedir(), '.claude');
    const skillEntries = scanSkillCosts({ cwd: process.cwd(), configDir }).entries;
    const adaptersPath = process.env.PLUGIN_PROFILES_ADAPTERS || (anchor ? join(anchor, 'scripts', 'guardrails', 'himmel-adapters.json') : null);
    const forkNwos = adaptersPath ? forkNwosFromAdapters(adaptersPath) : [];
    const settings = resolveProfileByName(name, { addPlugins, lane, installed, anchor: anchor ?? undefined, forkNwos, skillEntries, configDir, cwd: process.cwd() });
    if (settings === null) process.exit(0);
    process.stdout.write(JSON.stringify(settings) + '\n');
  } catch (e) {
    die(2, `plugin-profiles: ${e?.message ?? e}`);
  }
}
