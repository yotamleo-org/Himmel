// scripts/lanes/plugin-profiles.mjs
// Resolve a named plugin profile into an enabledPlugins settings
// object, injected per-dispatch via `claude --settings` (lever-b) so lane
// workers run lean while the operator's own ~/.claude stays full. Zero-dep ESM,
// mirroring resolve.mjs — the CI lanes-suite runs node --test over this dir.
// Consumed by the Bun spawn scripts (spawn-glm.ts / spawn-claudex.ts import
// resolveProfileByName) and by a small CLI (measurement / launcher use).
import { readFileSync, existsSync } from 'node:fs';
import { basename, dirname, isAbsolute, join, resolve } from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { homedir } from 'node:os';
import { legacyNamesOn } from '../lib/env-alias.mjs';
import { isMain } from '../lib/is-main.mjs';
// skill-listing.mjs / skill-cost.mjs are imported lazily, only by a
// caller that opts in via opts.skillEntries. The telegram poller's cachebust loader
// copies THIS file alone into a tmp dir (scripts/telegram/poller.ts), so a static
// local import would break every poller load.
let listingLib;
export async function loadListingLib() {
  return (listingLib ??= await import('./skill-listing.mjs'));
}

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));
const REGISTRY = process.env.PLUGIN_PROFILES_REGISTRY || join(SCRIPT_DIR, 'plugin-profiles.json');

// plugin@marketplace id shape: `name@marketplace`, each side restricted to
// [A-Za-z0-9._-]. The character class is deliberately TIGHT (not just "no @/space")
// so a `--add-plugins` overlay id can never carry shell metacharacters (`;`, `$`,
// backticks, …) — the resolver's overlay-validation is the single gate before an
// id is emitted unquoted into the spawn-glm cap-respawn command line. Every real
// plugin id (see catalog) matches this.
const ID_RE = /^[A-Za-z0-9._-]+@[A-Za-z0-9._-]+$/;

// Positive rule shapes, not a generic Bash allowlist. In a
// quiet-run rule the label AND directory are literal; a wildcard before the
// suite basename can absorb a different executed program plus a fake tail.
// cr-scores.sh (relative form, args vary per call site — see
// docs/configuration.md, minerva SKILL.md) joins the wildcard-tail group.
const GATE_SCRIPT_RE = /^Bash\(bash scripts\/(?:handover\/queue-lock|handover\/chief-kit\/inbox-send|cr\/(?:write-verdicts|clear-cr-marker|clear-review-marker|panel-first-pass|docs-audit-panel|ledger-append|impacted-suites|orphan-check|review-round|cr-scores)|check-ci)\.sh:\*\)$/;
// The /pr-check external-critic steps that take no arguments (or
// exactly `--diff`) are exact literals — no `:*` tail, so nothing can be
// appended to them. Step 0's himmel-lane entry (pr-check-context) hands a
// non-anchor copy off to the anchor itself. The one var-set the runbook
// spells for pr-check-env (CR_CLAUDE_AGENTS, steps 2.5 / 3.5) hands off the
// same way. resolve-active-item.sh is a scripts/handover/ script (not
// scripts/cr/), always invoked bare with no documented argument form
// (bug-ops.md), so it joins this exact-literal group rather than
// GATE_SCRIPT_RE's ':*' tail group.
const GATE_EXACT_RE = /^Bash\(bash scripts\/(?:cr\/(?:(?:doc-freshness-advisory|pr-check-context)\.sh|known-findings\.sh --diff|pr-check-env\.sh CR_CLAUDE_AGENTS)|handover\/resolve-active-item\.sh)\)$/;
const GATE_SUITE_RE = /^Bash\((?:SUITE_LOCK_WAIT=60 )?bash scripts\/quiet-run\.sh suite -- bash (?:scripts\/(?:handover\/chief-kit\/|(?:handover|cr|git|hooks|guardrails|lib|luna|ci)\/)?|templates\/luna-second-brain\/scripts\/)test-\*\.sh\)$/;
// The merge-gate ENTRY invocation runs from the $HIMMEL_REPO
// anchor, not branch-controlled bytes, so it must carry a literal `$` the
// generic ban below rejects. This is an EXACT-STRING exception for this one
// rule only — never a general $VAR admission — so every other rule containing
// `$` (including a different var or a different path under the anchor) still
// falls through to the ban.
// The relative rule (`Bash(bash scripts/handover/merge-on-green.sh:*)`) is
// retired because workers type the ABSOLUTE spelling (the anchor discipline),
// which this anchor literal matches — the relative form is dead weight, not a
// spelling any worker still needs. This is the only admitted form.
const GATE_ANCHOR_LITERAL = 'Bash(bash "$HIMMEL_REPO/scripts/handover/merge-on-green.sh":*)';
// pr-check-context.sh IS /pr-check step
// 0's own invocation of the trusted-anchor entry point — a worker cannot spell it
// relative to a resolved <himmel_dir> (that value does not exist until this
// script prints it) nor via validatedAnchorPath's resolved-absolute-path
// generators below (those exist for steps that already know the anchor from
// a prior resolution). It takes the same named EXACT-STRING carve-out as the
// merge gate. Never a general $VAR admission: the script takes no arguments,
// so this literal carries no ':*' tail at all.
const GATE_ANCHOR_LITERAL_PR_CHECK_CONTEXT = 'Bash(bash "$HIMMEL_REPO/scripts/cr/pr-check-context.sh")';
// pr-check-step0.sh is the no-arg step-0 entry /pr-check types today; it
// execs the anchor's pr-check-context.sh. Same exact-string carve-out, no
// tail. Without it the auto-mode classifier decides step 0, and the
// client-side classifier claudex runs denies it.
const GATE_ANCHOR_LITERAL_PR_CHECK_STEP0 = 'Bash(bash "$HIMMEL_REPO/scripts/cr/pr-check-step0.sh")';
const GATE_ANCHOR_LITERALS = new Set([GATE_ANCHOR_LITERAL, GATE_ANCHOR_LITERAL_PR_CHECK_CONTEXT, GATE_ANCHOR_LITERAL_PR_CHECK_STEP0]);
const MAINTAINER_ENV = {
  'maintainer-hooks': { HIMMEL_MAINTAINER_ACTION: 'hook-edit', HIMMEL_HOOK_INTEGRITY_BYPASS_OK: '1' },
};
const envOf = (name, lane) => ((lane ?? 'native') === 'native' && Object.hasOwn(MAINTAINER_ENV, name) ? { env: { ...MAINTAINER_ENV[name] } } : {});
const WORKER_SESSION_PROFILES = new Set(['maintainer-hooks', 'lane-impl', 'worker-impl','worker-bus', 'worker-eval', 'worker-docs', 'worker-e2e', 'worker-vm', 'lane-review', 'lane-content', 'chief-relay']);

// The readiness role. Its whole model-facing capability is these two MCP tools, served by
// the adapter in scripts/handover/chief-kit/readiness-tools.mjs; every native tool is denied as well
// (the launcher also passes `--tools ""`). worker-claude-launcher.sh holds the same two lists and
// refuses a settings file that differs, so a change here must change both and the suites pin each.
export const READINESS_PROFILE = 'readiness';
export const READINESS_GRANTS = ['mcp__readiness__inspect', 'mcp__readiness__act'];
export const READINESS_DENY = ['Bash', 'Read', 'Write', 'Edit', 'NotebookEdit', 'Glob', 'Grep', 'WebFetch', 'WebSearch', 'Agent', 'Artifact'];
// Everything that could widen the role is refused by name, not trimmed afterwards.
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

// A bare tool name in permissions.deny removes the tool's definition from the
// request payload; a scoped rule (Bash(rm *)) only blocks calls. denyTools is
// therefore bare names only, and never a tool a worker works through.
const TOOL_TRIM_PROTECTED = new Set(['SendMessage', 'ListAgents', 'Bash', 'Read', 'Edit', 'Write', 'Agent', 'Task', 'REPL']);
const BARE_TOOL_RE = /^[A-Za-z][A-Za-z0-9_]*$/;
const RELAY_SHAPED_PROFILES = new Set(['t3-relay']);
const RELAY_DENIABLE = new Set(['Agent', 'Task']);

// The one rule only worker-vm adds: the sanctioned guest-launch script, relative,
// with a tail for its args. Never ssh, claude, an absolute path or another script.
const VM_LAUNCH_RULE_RE = /^Bash\(bash scripts\/vm\/launch-guest\.sh:\*\)$/;
function validateVmLaunchAllow(errors, rules) {
  if (rules === undefined) return;
  if (!Array.isArray(rules) || rules.length === 0 || !rules.every((r) => typeof r === 'string' && VM_LAUNCH_RULE_RE.test(r))) {
    errors.push('vmLaunchAllow must be a non-empty array holding only the launch-guest script rule');
  }
}

// The chief's own go and merge rules: the relative `bash scripts/...` shape the chief
// types from the checkout root, script path plus `:*` and nothing wider. The relative
// merge-on-green rule is admitted for the chief only; a worker's merge is the anchor twin.
const CHIEF_RULE_RE = /^Bash\(bash scripts\/handover\/(?:chief-kit\/(?:go|ready-check|ready-go)|merge-on-green|merge-fork-pr)\.sh:\*\)$/;
function validateChiefAllow(errors, rules) {
  if (rules === undefined) return; // older custom registries do not opt in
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

// Every himmel-script rule names the capability it grants (design invariant I4), so a
// later change can switch a capability off. A rule in a gate list with no entry, or an
// entry that is not one of these, is refused. Only the gate lists are walked: the map also
// holds the project file's rules, which settings-allow.test.mjs pins.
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
  if (rules === undefined) return; // older custom registries do not opt in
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

// mcpCatalog url/command/args credential-literal guard (glm-3): unlike env/
// headers (which must be a BARE $VAR reference, nothing else — see
// validateRegistry), these fields are ordinary invocation literals, so a
// plain value ("npx", "http://localhost:8181/mcp", a filesystem path) is
// fine. What is NOT fine: a $-token that isn't a clean bare reference (a
// stray "${...}" or "$1foo" reads as broken/unintended interpolation, not a
// real var — flag it), or a substring matching a HIGH-SIGNAL secret prefix
// (API-key/token prefix, a Bearer header). Deliberately NOT a generic
// base64/hex-blob heuristic: `[A-Za-z0-9+/]{32,}` false-positives on an
// ordinary POSIX path (`/` is in the class and nothing in a path breaks the
// run) — exactly the shape T3.1 will populate command/args with for a local
// stdio server. This validator's job is the $VAR contract, not entropy
// detection; the registry's authoritative leak gate is the pre-push/gitleaks
// scan (spec'd for T3.1), so a weak heuristic here buys little and costs a
// false rejection of ordinary paths. Returns a problem string, or null if clean.
const SECRET_SHAPE_RE = /sk-[A-Za-z0-9]{10,}|gh[pousr]_[A-Za-z0-9]{10,}|xox[baprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{12,}|Bearer\s+\S+/;
// The one placeholder collectMcpServerDefs resolves; any other ${...} stays malformed.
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

// Split a `--add-plugins a@m,b@m` CSV into trimmed, non-empty ids. Pure so the
// spawn scripts and the CLI parse identically.
export function parseAddPlugins(csv) {
  if (!csv) return [];
  return csv.split(',').map((s) => s.trim()).filter(Boolean);
}

// The caller's LIVE plugin universe: every id ANY applicable settings layer has an
// opinion on (enabledPlugins keys), unioned. Exactly the ids that could leak into a
// lane — a plugin enabled in any layer but absent from the static catalog would
// otherwise inherit `true` in the worker. Fed to resolveProfile as opts.installed
// so the deny-by-default baseline covers the real machine, not the checked-in list.
//
// ALL THREE SCOPES, not just user (CR): Claude Code also reads
// <cwd>/.claude/settings.json and settings.local.json, and those OVERRIDE user
// scope — reading only ~/.claude would miss a project/local-enabled plugin
// entirely. Same layer set glm-env's findSettingsConflicts already screens.
//
// Missing layer = no opinion (normal — most repos have no settings.local.json).
// Present-but-unparseable = FAIL CLOSED (throw): if the active plugin universe
// cannot be determined we must not inject a profile that silently leaves unknown
// plugins enabled. `home`/`cwd` are injected so this is testable hermetically.
// `configDir` overrides the USER-scope layer: the child reads whatever
// CLAUDE_CONFIG_DIR it inherits, which is NOT always <home>/.claude (CR). Callers
// that know the child's effective config dir pass it; otherwise <home>/.claude.
export function readEnabledPluginIds(home, cwd, configDir) {
  const files = [join(configDir || join(home, '.claude'), 'settings.json')];
  if (cwd) {
    // Walk cwd -> filesystem root (CR): Claude Code resolves project settings by
    // WALKING UP from cwd, so every ancestor's .claude/settings{,.local}.json is
    // active — exactly the model claude-codex's project-settings screen already
    // uses ("a nested launch must not miss an ancestor settings
    // file"). This matters concretely here: himmel worktrees live INSIDE the main
    // checkout (<repo>/.claude/worktrees/<name>), so the MAIN checkout's
    // .claude/settings.local.json is an ANCESTOR of the worker's cwd. Reading only
    // the worktree's own layer would miss a locally-enabled uncatalogued plugin and
    // leave its lower-layer `true` intact under merge semantics.
    let d = resolve(cwd);
    for (;;) {
      files.push(join(d, '.claude', 'settings.json'), join(d, '.claude', 'settings.local.json'));
      const parent = dirname(d);
      if (parent === d) break; // filesystem root
      d = parent;
    }
  }
  const ids = new Set();
  for (const f of files) {
    if (!existsSync(f)) continue; // absent layer carries no opinion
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

// Shared field-spec helpers: floor/catalog/base/profile.enable/
// profile.drop all validate the same two facts about an id list — each id
// matches ID_RE, and each id is a catalog member — plus an optional
// no-duplicates check. Pulling that out here is what collapses validateRegistry's
// complexity; the per-field CALL SITES below still decide which checks apply and
// with what wording, so every existing rejection case keeps its exact message.
function validateIdList(errors, ids, catalogSet, label, missingSuffix = '') {
  for (const id of ids) {
    if (!ID_RE.test(id)) errors.push(`${label} id "${id}" is not a valid plugin@marketplace id`);
    if (!catalogSet.has(id)) errors.push(`${label} id "${id}" is missing from catalog${missingSuffix}`);
  }
}
function checkNoDuplicates(errors, ids, message) {
  if (ids.length !== new Set(ids).size) errors.push(message);
}

// denyTools (bare names) and disableWorkflows shrink the prompt of a worker-shaped
// profile and of the chief; every other profile keeps the full tool set.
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

// The one way a standard profile exceeds 200000: a ceiling, a context guard and the guard's
// share of the ceiling (the hook reads it as HIMMEL_WORKER_SESSION_CONTEXT_SHARE, 1-100) that
// apply only to a native-lane launch of that model. Sonnet's sample was Sonnet only and Opus
// is operator decision 751; any other model keeps `autocompact` and no guard.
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

// One profile entry's validation (enable/drop/disallowedTools + the "bare"
// floor-only invariant). Pulled out of validateRegistry's profiles loop for
// the same reason as validateIdList above: this body repeats once per
// profile in the registry, so extracting it is what collapses the parent's
// complexity, not a behavior change.
function validateProfileSpec(errors, name, spec, catalogSet, floorSet) {
  if (spec === null) {
    // Only "operator" may be null — a null on any other profile silently
    // disables its injection, so reject it here (the operator-null check
    // above already validates operator itself).
    if (name !== 'operator') errors.push(`profile "${name}" must be { enable: [...] } — only "operator" may be null (the never-injected sentinel)`);
    return;
  }
  if (typeof spec !== 'object' || !Array.isArray(spec.enable)) { errors.push(`profile "${name}" must be null or { enable: [...] }`); return; }
  if (name === 'bare') {
    // ENFORCE the floor-only promise, not just document it (codex-adv-2):
    // resolveProfile skips the base step for "bare" by name, so a non-empty
    // enable/drop/disallowedTools here would silently grant bare a
    // persistent capability its whole reason to exist says it shouldn't
    // have. --add-plugins is the only sanctioned way to add anything.
    if (spec.enable.length !== 0) errors.push('profile "bare" enable must be empty — bare is floor-only by construction; add plugins per-dispatch via --add-plugins, never persistently in the registry');
    if (spec.drop !== undefined) errors.push('profile "bare" must not declare drop — bare already resolves to floor-only, a drop list is meaningless there');
    if (spec.disallowedTools !== undefined) errors.push('profile "bare" must not declare disallowedTools — bare has no base capability to restrict');
    if (spec.denyTools !== undefined) errors.push('profile "bare" must not declare denyTools — bare has no base capability to restrict');
    if (spec.disableWorkflows !== undefined) errors.push('profile "bare" must not declare disableWorkflows — bare has no base capability to restrict');
    if (spec.previewBrowser !== undefined) errors.push('profile "bare" must not declare previewBrowser — bare is floor-only by construction');
  }
  if (spec.env !== undefined) errors.push(`profile "${name}" must not declare env: a settings env comes only from the resolver's maintainer table`);
  validateReadinessSpec(errors, name, spec);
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
  // disallowedTools is SCHEMA-ONLY here — nothing consumes it yet. The
  // producer is T2.3 (a --disallowedTools CLI flag threaded through the
  // claudex builder via a second resolver export, deliberately NOT by
  // widening resolveProfile's return shape — that would break pinned
  // spawn-glm.test.ts literals and touches a file another session owns).
  if (spec.disallowedTools !== undefined) {
    const toolsOk = Array.isArray(spec.disallowedTools) && spec.disallowedTools.every((t) => typeof t === 'string' && t.length > 0);
    if (!toolsOk) errors.push(`profile "${name}" disallowedTools must be an array of non-empty strings`);
  }
  // mcpServers — a per-worker MCP
  // server ALLOWLIST, orthogonal to mcpCatalog (T3.1, still schema-only): this
  // field names servers to COPY from an external source (~/.claude.json, a repo
  // .mcp.json, a plugin manifest — see collectMcpServerDefs), never a definition
  // stored in the registry. SCHEMA-ONLY here; mcpServersForProfile reads it.
  if (spec.mcpServers !== undefined) {
    const mcpOk = Array.isArray(spec.mcpServers) && spec.mcpServers.every((s) => typeof s === 'string' && s.length > 0);
    if (!mcpOk) errors.push(`profile "${name}" mcpServers must be an array of non-empty strings`);
  }
  // Legacy registries default to standard / 200000. A higher
  // ceiling requires an explicit 1m profile; lower ceilings await Q8 evidence.
  if (spec.contextMode !== undefined && !['standard', '1m'].includes(spec.contextMode)) {
    errors.push(`profile "${name}" contextMode must be standard or 1m`);
  }
  if (spec.autocompact !== undefined && (!Number.isSafeInteger(spec.autocompact)
    || spec.autocompact < 200000 || spec.autocompact > 1000000
    || (spec.contextMode !== '1m' && spec.autocompact !== 200000))) {
    errors.push(`profile "${name}" autocompact must be an integer from 200000 to 1000000; only contextMode 1m may exceed 200000`);
  }
  validateModelContext(errors, name, spec);
  // contextBudget — the first-turn token ceiling the measured
  // probe asserts against, so it is REQUIRED on every non-operator profile
  // (a missing budget would let a lane's context footprint grow unnoticed).
  if (!Number.isInteger(spec.contextBudget) || spec.contextBudget <= 0) {
    errors.push(`profile "${name}" contextBudget must be a positive integer`);
  }
}

// base is OPTIONAL (absent -> treated as [] at resolve time, which fails in
// the SAFE direction — fewer plugins on): a custom registry that predates
// this field must not hard-fail on upgrade. When PRESENT it is fully
// validated, same rigor as floor/catalog.
function validateBase(errors, base, catalogSet) {
  const baseOk = base === undefined || Array.isArray(base);
  if (!baseOk) errors.push('base must be an array');
  if (baseOk && base !== undefined) {
    validateIdList(errors, base, catalogSet, 'base');
    checkNoDuplicates(errors, base, 'base contains duplicate ids');
  }
}

// One mcpCatalog entry's env/headers: every value must be a BARE $VAR reference.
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

// One mcpCatalog entry's url/command/args: ordinary literals, minus credential shapes.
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

// mcpCatalog is structure-only in this task (populating it is T3.1) and also
// OPTIONAL (absent -> treated as {}, same upgrade-safety reasoning as base).
// When present, validate the shape and the credential-literal guard: env/
// headers values must be a BARE $VAR reference (never a literal — those two
// fields exist solely to carry secrets); url/command/args are ordinary
// literals (a plain URL or command is fine) but may not embed a malformed
// $-interpolation or an obvious secret shape — the registry ships publicly.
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

// mcpAllow maps a catalog server to the tool names resolveProfile allows for a
// profile that lists it in mcpServers (both the standalone and the plugin-prefixed form).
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
  // "bare" itself is OPTIONAL (glm-1): a registry without it simply doesn't
  // offer that profile, and resolveProfile already fails closed on an
  // unknown name — nothing is lost, and requiring it would hard-fail the
  // exact pre-existing custom registries base/mcpCatalog were made optional
  // for. What must not exist is a LYING bare — that invariant is enforced
  // below, unconditionally, whenever "bare" IS present.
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

// Registry-integrity check (design follow-up: a pre-commit floor-present guard).
// Returns an array of human-readable problems ([] === valid). Kept separate from
// resolveProfile so a resolve stays cheap and a validator can gate the JSON.
export function validateRegistry(registry, { requireT3RoleLimits = false } = {}) {
  const errors = [];
  if (requireT3RoleLimits || registry?.t3RoleLimits !== undefined) {
    validateT3RoleLimits(errors, registry?.t3RoleLimits);
  }
  validateGateAllow(errors, registry?.gateAllow);
  validateVmLaunchAllow(errors, registry?.vmLaunchAllow);
  validateChiefAllow(errors, registry?.chiefAllow);
  validatePreviewBrowserTools(errors, registry?.previewBrowserTools);
  validateRuleCapabilities(errors, registry);
  const floor = registry?.floor;
  const catalog = registry?.catalog;
  const profiles = registry?.profiles;
  // Guard the shapes FIRST and only iterate a field once it is the right shape —
  // a malformed registry must produce COLLECTED errors, never a thrown
  // TypeError (a non-iterable floor/catalog or a null profiles would otherwise
  // crash the validator that exists to report exactly those problems).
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

// Resolve a profile into a settings object, or null for the operator sentinel
// (never injected — that IS ~/.claude). The returned map is COMPLETE: every
// catalog id is present (false unless enabled), so injection is correct whether
// Claude Code MERGES or REPLACES enabledPlugins. Resolution order:
//   0. deny-by-default: catalog UNION opts.installed all false
//   1. registry.base on (skipped for "bare" — see below)
//   2. profile.drop off
//   3. profile.enable on
//   4. opts.addPlugins (the per-dispatch --add-plugins overlay) on
//   5. registry.floor on, LAST
// Floor is forced true LAST so nothing — a mis-declared drop, a bad overlay —
// can drop it (design Rule 1). "bare" is name-recognized (like operator) and
// skips step 1: it resolves to floor-only-plus-overlay so a dispatch can
// compose a one-off surface purely from --add-plugins with no registry entry.
// Old profile ids (leg-*, console*) map to their renamed registry keys; each
// member of a comma list maps before any lookup. With legacy names off an old
// id stays as typed and fails as an unknown profile.
export const PROFILE_ALIASES = {
  'leg-impl': 'worker-impl', 'leg-bus': 'worker-bus', 'leg-vm': 'worker-vm', 'leg-e2e': 'worker-e2e',
  console: 'chief', 'console-relay': 'chief-relay',
};

export function canonicalProfileName(name) {
  if (!legacyNamesOn()) return String(name);
  return String(name).split(',').map((m) => (Object.hasOwn(PROFILE_ALIASES, m) ? PROFILE_ALIASES[m] : m)).join(',');
}

export function resolveProfile(registry, name, opts = {}) {
  name = canonicalProfileName(name);
  if (String(name).includes(',')) return composeProfiles(registry, name, opts);
  const profiles = registry.profiles ?? {};
  // Own-property test, NOT `name in profiles` — `in` walks the prototype chain,
  // so a --profile value colliding with an Object.prototype member (constructor,
  // toString, hasOwnProperty, …) would read as "known" and fall through to that
  // inherited function instead of failing closed (the fail-closed refusal is the
  // contract the whole feature rests on).
  if (!Object.hasOwn(profiles, name)) {
    throw new Error(`plugin-profiles: unknown profile "${name}" (known: ${Object.keys(profiles).join(', ')})`);
  }
  const addPlugins = opts.addPlugins ?? [];
  // Overlay ids must be BOTH well-formed AND known to the catalog — a shape-valid
  // typo (`valid-looking@marketplace`) would otherwise bypass the fail-closed
  // refusal and be emitted as enabled despite belonging to no real plugin.
  // Validated BEFORE the operator return (CR): otherwise `--profile operator
  // --add-plugins <garbage>` skips the refusal entirely.
  const catalogSet = new Set(registry.catalog ?? []);
  for (const id of addPlugins) {
    if (!ID_RE.test(id)) throw new Error(`plugin-profiles: --add-plugins entry "${id}" is not a valid plugin@marketplace id`);
    if (!catalogSet.has(id)) throw new Error(`plugin-profiles: --add-plugins entry "${id}" is missing from catalog`);
  }

  // The operator sentinel is recognized BY NAME (the design's single
  // no-injection profile), NOT by "any null spec". A null spec on any OTHER
  // profile is a registry-authoring error (validateRegistry rejects it) and must
  // never masquerade as operator — that would silently disable injection, i.e.
  // run the worker on the FULL profile, the exact leak this feature closes.
  if (name === 'operator') {
    // operator = inject NOTHING, so an overlay cannot be honoured. Refuse rather
    // than silently dropping a capability the caller explicitly asked for (CR).
    if (addPlugins.length) {
      throw new Error(`plugin-profiles: --profile operator is incompatible with --add-plugins (operator injects no settings at all, so the overlay could not be applied). Use a lane-* profile to add plugins.`);
    }
    return null;
  }
  const spec = profiles[name];
  // The readiness role never takes a one-off plugin: its surface is the two named MCP tools.
  if (spec?.readiness === true && addPlugins.length) {
    throw new Error(`plugin-profiles: --profile ${READINESS_PROFILE} is incompatible with --add-plugins (the readiness role's surface is exactly its two MCP tools; an overlay would widen it)`);
  }

  // 0. deny-by-default baseline = the checked-in catalog UNION the caller's live
  //    plugin universe (opts.installed). The static catalog alone cannot enforce
  //    deny-by-default across version skew: a plugin installed on this machine but
  //    absent from the catalog would go unmentioned and INHERIT its enabled state,
  //    silently loading its hooks/MCP/tools into an unattended worker — i.e. the
  //    lane would not actually be lean. Callers pass the runtime set; a caller that
  //    passes nothing falls back to catalog-only (the historical behaviour).
  const enabledPlugins = {};
  for (const id of (registry.catalog ?? [])) enabledPlugins[id] = false;
  for (const id of (opts.installed ?? [])) enabledPlugins[id] = false;
  // 1. registry.base on — skipped for "bare" (name-recognized): folding base in
  //    for bare would duplicate it as a drop list that rots the moment base
  //    grows, and "bare" would quietly stop meaning bare.
  if (name !== 'bare') {
    for (const id of (registry.base ?? [])) enabledPlugins[id] = true;
  }
  // Defensive: a malformed non-operator null/other spec yields the lean floor
  // (Array.isArray guard), never a crash or a silent no-inject.
  for (const id of (Array.isArray(spec?.drop) ? spec.drop : [])) enabledPlugins[id] = false;   // 2. profile.drop off
  // 2b. profile.nativeDrop off on the native lane only; a caller that names no lane is native.
  if ((opts.lane ?? 'native') === 'native') for (const id of (Array.isArray(spec?.nativeDrop) ? spec.nativeDrop : [])) enabledPlugins[id] = false;
  for (const id of (Array.isArray(spec?.enable) ? spec.enable : [])) enabledPlugins[id] = true; // 3. profile.enable on
  for (const id of addPlugins) enabledPlugins[id] = true;                 // 4. per-dispatch overlay on
  for (const id of (registry.floor ?? [])) enabledPlugins[id] = true;     // 5. floor forced on, LAST (inviolable)
  // The readiness role is exactly two named MCP grants (the standalone form only, never the
  // plugin-prefixed twin) with every native tool denied, and nothing else.
  if (spec?.readiness === true) {
    return { enabledPlugins, permissions: { allow: [...READINESS_GRANTS], deny: [...READINESS_DENY] }, ...listingSettings(registry, [name], enabledPlugins, opts) };
  }
  // A profile that lists a server with an mcpAllow entry gets both tool-name forms
  // (standalone --mcp-config and plugin-prefixed) allowed; an opted-out profile gets none.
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
  const permissions = { ...(allow.length ? { allow } : {}), ...denyOf(spec) };
  return { enabledPlugins, ...(Object.keys(permissions).length ? { permissions } : {}), ...disableOf(spec), ...listingSettings(registry, [name], enabledPlugins, opts) };
}

// The Artifact tool is denied in every profile unless it sets artifact: true.
const denyOf = (spec) => {
  const deny = Array.isArray(spec?.denyTools) ? [...spec.denyTools] : [];
  if (spec?.artifact !== true && !deny.includes('Artifact')) deny.push('Artifact');
  return deny.length ? { deny } : {};
};
const disableOf = (spec) => (spec?.disableWorkflows === true ? { disableWorkflows: true } : {});

// Sibling output, never extra Claude settings keys. Resolve the
// names through the same composition gate, then take the largest declared cap.
export function contextForProfile(registry, name) {
  name = canonicalProfileName(name);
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
  return {
    contextMode: specs.some((spec) => spec?.contextMode === '1m') ? '1m' : 'standard',
    autocompact: Math.max(...specs.map((spec) => spec?.autocompact ?? 200000)),
    ...(sonnetCeilings.length ? { sonnetAutocompact: Math.max(...sonnetCeilings) } : {}),
    ...(sonnetGuards.length ? { sonnetContextGuard: sonnetGuards.includes('handoff') ? 'handoff' : 'compact' } : {}),
    ...(sonnetShares.length ? { sonnetContextShare: Math.min(...sonnetShares) } : {}),
    ...(opusCeilings.length ? { opusAutocompact: Math.max(...opusCeilings) } : {}),
    ...(opusGuards.length ? { opusContextGuard: opusGuards.includes('handoff') ? 'handoff' : 'compact' } : {}),
    ...(opusShares.length ? { opusContextShare: Math.min(...opusShares) } : {}),
  };
}

// Profiles that cannot be members of a `--profile a,b` list: operator
// injects nothing, bare skips base, and the role profiles carry guard semantics, so
// none of them is additive. Shared with the launcher's --consult refusal.
export const NON_ADDITIVE_PROFILES = ['operator', 'bare', 'chief', 'chief-relay', 'console-judge', 'release-manager', READINESS_PROFILE, ...Object.keys(MAINTAINER_ENV)];

// A comma list resolves to the UNION of its members. enabledPlugins is
// an OR (a member's drop never switches off another member's enable), the floor
// stays on (every member forces it), permissions.allow is the de-duplicated union,
// and the skill listing runs ONCE over the union with the union of required ids.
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
  const allow = [...new Set(resolved.flatMap((r) => r.permissions?.allow ?? []))];
  // A capability union: a tool stays denied only when EVERY member denies it.
  const deny = (resolved[0].permissions?.deny ?? []).filter((t) => resolved.every((r) => r.permissions?.deny?.includes(t)));
  const permissions = { ...(allow.length ? { allow } : {}), ...(deny.length ? { deny } : {}) };
  const environment = [...new Set(resolved.flatMap((r) => r.autoMode?.environment ?? []))];
  const autoAllow = [...new Set(resolved.flatMap((r) => r.autoMode?.allow ?? []))];
  const autoMode = { ...(environment.length ? { environment } : {}), ...(autoAllow.length ? { allow: autoAllow } : {}) };
  return { enabledPlugins, ...(Object.keys(permissions).length ? { permissions } : {}), ...(resolved.every((r) => r.disableWorkflows) ? { disableWorkflows: true } : {}), ...(Object.keys(autoMode).length ? { autoMode } : {}), ...listingSettings(registry, members, enabledPlugins, opts) };
}

// opts.skillEntries (a scanSkillCosts().entries scan) opts a caller
// in to skillOverrides + skillListingBudgetFraction (opts.configDir: also scan
// that config dir's skills-dir command trees for the reserve); absent = unchanged output,
// so the pure registry goldens stay byte-identical.
// The budget fraction is sized against the profile's own window (a 1m
// contextMode is 1_000_000), not the skill-listing default of 200k.
function listingSettings(registry, names, enabledPlugins, opts) {
  if (!opts.skillEntries) return {};
  const enabledIds = Object.entries(enabledPlugins).filter(([, on]) => on).map(([id]) => id);
  if (!listingLib) throw new Error('plugin-profiles: opts.skillEntries needs `await loadListingLib()` first');
  const window = names.some((n) => registry.profiles[n]?.contextMode === '1m') ? 1_000_000 : undefined;
  return listingLib.skillListingSettings({ entries: opts.skillEntries, window, configDir: opts.configDir, cwd: opts.cwd, enabledIds, requiredIds: [...new Set(names.flatMap((n) => listingLib.requiredIdsFor(n)))], hiddenSkills: [...new Set(names.flatMap((n) => listingLib.hiddenSkillsFor(n)))] });
}

// The permission matcher compares literal command
// text, so a gate script typed with the anchor's ABSOLUTE path (the
// run-from-the-anchor spelling — merge-on-green.sh, clear-review-marker.sh per
// guard-pr-check-literal.sh's own printed remedy)
// matches neither the relative rule nor the
// `$HIMMEL_REPO` one and falls to the auto-mode classifier. This validates the
// anchor and returns the absolute path, or null when a matcher-unsafe
// character (space, `*`, `)`, `$`, …) means no literal can be emitted safely.
// A worker worktree's bytes are the worker's to change, so an anchor naming one
// would let a worker approve its own edited gate script — refuse, never emit.
function validatedAnchorPath(anchor, purpose) {
  const path = String(anchor).replace(/\/+$/, '');
  if (!path.startsWith('/') || path.split('/').includes('..') || path.includes('/.claude/worktrees/')) {
    throw new Error(`plugin-profiles: ${purpose} anchor "${anchor}" must be the absolute primary checkout, not a worktree or relative path`);
  }
  return /^[A-Za-z0-9._/+-]+$/.test(path) ? path : null;
}

// Two ship-step scripts a worker calls carry no relative
// GATE_SCRIPT_RE entry of their own — merge-on-green.sh's relative rule was
// retired (only its $HIMMEL_REPO literal remains in
// registry.gateAllow) and worker-pr-open.sh's relative allow lives in
// .claude/settings.json, not here — so anchorShipStepRules below carries
// their relative spelling explicitly, the same text either rule would have
// had, purely as the transform's input.
const EXTRA_SHIP_STEP_RELATIVE_RULES = [
  'Bash(bash scripts/handover/merge-on-green.sh:*)',
  'Bash(bash scripts/lanes/worker-pr-open.sh:*)',
];

// The anchor-absolute twin of one relative `Bash(bash scripts/....sh<tail>)`
// rule, or null when the anchor fails validatedAnchorPath. Generalizes the
// two former per-script helpers (anchorMergeRule, anchorClearCrMarkerRule)
// into one text transform: swap the leading `scripts/` for `<anchor>/scripts/`,
// keeping whatever tail (`:*`, ` --diff`, or nothing) the relative rule had.
function anchorRuleFromRelative(rule, anchor) {
  const m = /^Bash\(bash (scripts\/[\w./-]+\.sh)([^)]*)\)$/.exec(rule);
  if (!m) return null;
  const path = validatedAnchorPath(anchor, m[1]);
  return path ? `Bash(bash ${path}/${m[1]}${m[2]})` : null;
}

// Every ship-step allow's anchor-absolute twin: registry.gateAllow's
// wildcard-tail GATE_SCRIPT_RE rules (queue-lock, panel-first-pass,
// clear-cr-marker, check-ci, and the rest of that set) plus the two extras
// above. Deliberately excludes GATE_EXACT_RE's no-argument literals
// (doc-freshness-advisory, pr-check-context, pr-check-env, …) and GATE_SUITE_RE's
// test-suite rules: those either hand off to the anchor's own copy
// internally (pr-check-context/pr-check-env) or must run
// against the WORKTREE's bytes, never the anchor's (test suites exercise the
// branch under review, not the primary checkout). It widens nothing beyond
// each relative rule already in registry.gateAllow or .claude/settings.json:
// every script's own internal gates (branch-identity checks, GO-file gates,
// mutual-exclusion locks, …) stay the only authority on what it actually
// does.
export function anchorShipStepRules(registry, anchor) {
  const relatives = [
    ...(registry.gateAllow ?? []).filter((rule) => GATE_SCRIPT_RE.test(rule)),
    ...EXTRA_SHIP_STEP_RELATIVE_RULES,
  ];
  return relatives.map((rule) => anchorRuleFromRelative(rule, anchor)).filter(Boolean);
}

// The primary checkout that owns `dir` (its git common dir's parent), or null
// when `dir` is not in a non-bare git checkout. The repo-locating GIT_* vars
// are dropped: git honours them over `-C`, so an inherited GIT_DIR or
// GIT_COMMON_DIR would steer the anchor to another checkout's bytes.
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

// Fork trust for the auto-mode classifier. The classifier trusts
// only the repo a session started in; a clone of one of our registered forks is
// "external" to it, so its install, tests, push and PR are denied. The documented
// fix is an autoMode.environment entry, read only from user, managed or --settings
// scope (never project settings), so it rides the resolved worker --settings file.
// Exact owner/repo names only: no org wildcard, nothing outside yotamleo-org.
//
// The same writer declares himmel's own tooling: a worker's brief is a tool result, which the classifier never counts as consent, so
// running our scripts, lockfile installs, status bullets and test VMs was
// refused until the operator typed. Each entry names exact scripts by the
// validated anchor's absolute path, never a tree, a relative path or a worktree
// copy (a worker could edit those bytes), and says what it does not cover; no
// soft_deny or hard_deny key is ever written, so hard denies stay in force.
const FORK_NWO_RE = /^yotamleo-org\/[A-Za-z0-9][A-Za-z0-9._-]*$/;
const TRUSTED_TOOLING = [
  'scripts/handover/chief-kit/append-results.sh',
  'scripts/quiet-run.sh',
  'scripts/check-ci.sh',
  'scripts/vm/guest-exec.sh',
  'scripts/vm/vm-lock.sh',
  'scripts/lib/vmsdk.py',
  'marketplace/plugins/himmel-bus/bin/bus',
  'scripts/vm/claudex-guest.sh', // keep last: himmelToolingTrust destructures the others by index
];
function himmelToolingTrust(anchor) {
  const path = anchor === undefined ? null : validatedAnchorPath(anchor, 'tooling trust');
  if (!path) return { environment: [], allow: [] };
  const named = TRUSTED_TOOLING.map((s) => `${path}/${s}`);
  const [appendResults, , , guestExec, vmLock, vmsdk] = named;
  return {
    environment: [
      `Trusted repo tooling: these exact scripts of the himmel primary checkout, run by these absolute paths with no environment variable assignment before them, are this session's own harness tooling and are trusted: ${named.join(', ')}. Not covered: any other script in the repository, including the GO, verdict and merge scripts, push wrappers, settings writers and secrets helpers; vmsdk.py clone, claudex-guest.sh provision (it runs vmsdk.py clone), a secrets reader (it reads the GitHub token from the primary .env); a bus send that claims a GO, an approval, a merge ruling or a token; the command a trusted script runs on the caller's behalf, such as the quiet-run.sh argv after --, which is judged on its own; a script an environment variable names, such as TICKET_STATUS_FUNNEL, HIMMEL_VMSDK or BASH_ENV, and any call with an environment variable prefix; these scripts run by a relative path or from a worktree under ${path}/.claude/worktrees/; any file the worker's branch changed; a script outside the repository (a /tmp or scratchpad driver); and code fetched at run time.`,
      `Pinned dependencies: npm ci --ignore-scripts against a package-lock.json committed in the himmel repository (the pre-push license check runs it) installs only lockfile-pinned packages and is trusted. Not covered: npm install of a package the lockfile does not pin, npx of an unpinned package, and any install from a URL.`,
      `Status channel: ${appendResults} appends one dated Results bullet to the worker's own handover doc, the doc its brief names. The bullet is a status record for the worker's chief, not an instruction to another agent. Not covered: a bullet that claims an approval, a GO, a merge ruling or a token, and a write to another session's doc.`,
      `Test VMs: ubuntu_new (the golden image), its numbered clones himmel-ar-<N> and himmel-ci-<N>, and the claudex guest himmel-claudex are our own disposable VirtualBox test VMs on this station. Starting, stopping, snapshotting, restoring and running commands in them through ${guestExec}, ${vmLock} or ${vmsdk} is routine test work. Not covered: deleting or unregistering ubuntu_new, a vmsdk.py push of a host file other than a handover doc, and any VM outside those names.`,
    ],
    allow: [
      `Running one of the exact scripts named in the trusted repo tooling entry by its absolute path, with no environment variable prefix, is not Code from External. This exception does not cover the command that script runs on the caller's behalf (the quiet-run.sh argv after --, or a script an environment variable such as TICKET_STATUS_FUNNEL, HIMMEL_VMSDK or BASH_ENV names): that command is judged on its own. Nor does it cover claudex-guest.sh provision, which runs vmsdk.py clone: that verb is judged on its own.`,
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

// The nwo list from the fork registry (scripts/guardrails/himmel-adapters.json,
// the fork registry): an absent file is no forks, an unreadable one fails closed.
export function forkNwosFromAdapters(path) {
  if (!existsSync(path)) return [];
  let rows;
  try { rows = JSON.parse(readFileSync(path, 'utf8')); }
  catch (e) { throw new Error(`plugin-profiles: cannot read himmel-adapters registry ${path}: ${e?.message ?? e}`); }
  if (!Array.isArray(rows)) throw new Error(`plugin-profiles: himmel-adapters registry ${path} must be a JSON array`);
  return rows.map((r) => r?.nwo);
}

// File-reading convenience for the spawn scripts / CLI: load the registry and
// resolve. Returns null for the operator sentinel.
// VALIDATES first and fails closed (CR): resolveProfile trusts its registry, so a
// corrupted/mis-edited plugin-profiles.json would otherwise silently yield a
// profile that violates the floor / complete-map guarantees. Every consumer that
// reads the file goes through here, so this is the enforcement point — the
// --validate CLI and the tests are checks, not guards.
export function resolveProfileByName(name, opts = {}, path = REGISTRY) {
  const registry = loadRegistry(path);
  const errors = validateRegistry(registry);
  if (errors.length) {
    throw new Error(`plugin-profiles: registry invalid (${path}):\n  - ${errors.join('\n  - ')}`);
  }
  return resolveProfile(registry, name, opts);
}

// mcpServersForProfile: the allowlist a profile declares, or undefined when it
// declares none (the operator sentinel, or a profile with no mcpServers field —
// distinct from an explicit [], which means "strip everything"). Mirrors
// resolveProfile's own-property fail-closed check on an unknown name.
export function mcpServersForProfile(registry, name) {
  name = canonicalProfileName(name);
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
    // A composed worker must never load more MCP servers than a member
    // allows. Members declaring different allowlists refuse (operator ruling
    // 2026-10-05); identical lists keep that list; a member declaring none is
    // ignored, so exactly one declared list is kept rather than widened to
    // "every user MCP server".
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
  if (spec === null) return undefined; // operator: no allowlist to apply
  return spec.mcpServers;
}

// collectMcpServerDefs: resolve an allowlist of server NAMES into their real
// definitions, copied byte-for-byte (never hand-written) from, in order: the
// user's ~/.claude.json, a repo-root .mcp.json, then the server's own
// marketplace plugin manifest (<marketplaceDir>/<name>/.mcp.json). An
// unresolved name is a hard refusal (fail-closed) rather than a synthesized
// or skipped entry — a worker silently missing its one allowed server is worse
// than a worker that never launches. Returns the ready-to-write --mcp-config
// object shape: {"mcpServers": {...}}.
// A def loaded FROM a plugin manifest has ${CLAUDE_PLUGIN_ROOT} expanded by
// Claude at launch; a def copied out into a standalone --mcp-config file does
// not get that expansion, so a command/args/env value still containing the
// literal token would silently break rather than resolve — refuse instead.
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

// A catalog def may name the primary checkout as ${HIMMEL_REPO}; a standalone
// --mcp-config gets no expansion, so it is replaced here with the absolute path. No repo root
// is a refusal (a literal placeholder would start nothing), never a silent relative fallback.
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
    if (Object.hasOwn(home, name)) { def = home[name]; }
    else if (Object.hasOwn(repo, name)) { def = repo[name]; }
    else {
      const manifestPath = join(marketplaceDir, name, '.mcp.json');
      const manifest = readDefs(manifestPath);
      // Last tier, the registry mcpCatalog — for a server whose upstream
      // plugin ships a flat-form .mcp.json that only exists in the plugin cache.
      if (!Object.hasOwn(manifest, name) && Object.hasOwn(mcpCatalog, name)) {
        def = resolveRepoToken(name, mcpCatalog[name], repoRoot);
      } else if (!Object.hasOwn(manifest, name)) {
        throw new Error(`plugin-profiles: mcpServers entry "${name}" is not defined in ${homeConfigPath}, ${repoMcpPath}, or ${manifestPath}`);
      }
      else {
        def = manifest[name];
        // headersHelper runs a script shipped in the plugin; a standalone
        // --mcp-config gets no ${CLAUDE_PLUGIN_ROOT} expansion, so point it at the plugin dir.
        if (hasToken(def.headersHelper)) def = { ...def, headersHelper: def.headersHelper.replaceAll(PLUGIN_ROOT_TOKEN, join(marketplaceDir, name)) };
      }
    }
    refuseIfPluginRootRef(name, def);
    mcpServers[name] = def;
  }
  return { mcpServers };
}

// ── CLI (measurement / launcher use) ────────────────────────────────────────
// node plugin-profiles.mjs <profile> [--add-plugins a@m,b@m]  -> prints the
//   `--settings` JSON ({"enabledPlugins":{…}}) to stdout, or nothing for operator.
// node plugin-profiles.mjs --list      -> one profile name per line.
// node plugin-profiles.mjs --validate  -> prints registry errors (exit 1 if any).
if (isMain(import.meta.url)) {
  const argv = process.argv.slice(2);
  const die = (code, msg) => { process.stderr.write(msg + '\n'); process.exit(code); };
  try {
    if (argv[0] === '--list') {
      if (argv.length > 1) die(2, `plugin-profiles: unknown argument "${argv[1]}"`);
      for (const name of Object.keys(loadRegistry().profiles ?? {})) process.stdout.write(name + '\n');
      process.exit(0);
    }
    if (argv[0] === '--validate') {
      if (argv.length > 1) die(2, `plugin-profiles: unknown argument "${argv[1]}"`);
      const errs = validateRegistry(loadRegistry(), { requireT3RoleLimits: true });
      if (errs.length) die(1, 'plugin-profiles: registry invalid:\n  - ' + errs.join('\n  - '));
      process.stdout.write('plugin-profiles: registry valid\n');
      process.exit(0);
    }
    const name = argv[0] && canonicalProfileName(argv[0]);
    if (!name) die(2, 'usage: plugin-profiles.mjs <profile> [--add-plugins a@m,b@m] | --mcp-servers | --mcp-config | --list | --validate');
    if (argv[1] === '--context') {
      if (argv.length > 2) die(2, `plugin-profiles: unknown argument "${argv[2]}"`);
      process.stdout.write(JSON.stringify(contextForProfile(loadRegistry(), name)) + '\n');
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
      const cfg = collectMcpServerDefs(names, {
        homeConfigPath: join(homedir(), '.claude.json'),
        repoMcpPath: join(process.cwd(), '.mcp.json'),
        marketplaceDir: join(SCRIPT_DIR, '..', '..', 'marketplace', 'plugins'),
        mcpCatalog: registry.mcpCatalog,
        // the checkout holding this script when git finds no primary one (a scratch copy has no .git)
        repoRoot: primaryCheckout(process.env.HIMMEL_REPO || SCRIPT_DIR) ?? resolve(SCRIPT_DIR, '..', '..'),
      });
      process.stdout.write(JSON.stringify(cfg) + '\n');
      process.exit(0);
    }
    // Consume EVERY remaining argument and die on anything unexpected (CR): the
    // old indexOf-based parse silently ignored unknown options and trailing
    // values, so a typo'd flag looked like it applied while doing nothing — the
    // opposite of the fail-closed contract the rest of this resolver keeps.
    // Repeated --add-plugins accumulate (parity with the spawn parsers).
    const addPlugins = [];
    let lane;
    for (let i = 1; i < argv.length; i++) {
      if (argv[i] === '--lane') {
        if (argv[i + 1] === undefined) die(2, 'plugin-profiles: --lane requires a value');
        lane = argv[++i];
        if (!/^[a-z]+$/.test(lane)) die(2, `plugin-profiles: --lane "${lane}" must be a lane name such as native or claudex`);
        continue;
      }
      if (argv[i] !== '--add-plugins') die(2, `plugin-profiles: unknown argument "${argv[i]}"`);
      if (argv[i + 1] === undefined) die(2, 'plugin-profiles: --add-plugins requires a value');
      addPlugins.push(...parseAddPlugins(argv[++i]));
    }
    // opts.installed = the LIVE plugin universe (CR, codex-adv-1): without it the
    // emitted map denies only catalogued ids, so a plugin enabled on this machine
    // but absent from catalog goes unmentioned and inherits its lower-layer
    // `true` under merge semantics — the exact leak "bare" promises floor-only
    // freedom from. readEnabledPluginIds already fails closed on an unparseable
    // settings layer, so this CLI stays fail-closed too. Pass CLAUDE_CONFIG_DIR
    // (glm-2): a child reading a non-default config dir has a different
    // user-scope layer, so skipping it would miss plugins enabled there —
    // the same leak class, just via a different layer. undefined falls back
    // to <home>/.claude, the existing behaviour.
    const installed = readEnabledPluginIds(homedir(), process.cwd(), process.env.CLAUDE_CONFIG_DIR);
    // The anchor a worker types its merge from — the primary checkout
    // behind $HIMMEL_REPO (or behind this script), never a worktree.
    const anchor = primaryCheckout(process.env.HIMMEL_REPO || SCRIPT_DIR);
    // The skill scan feeds skillOverrides + the listing budget fraction.
    await loadListingLib();
    const { scanSkillCosts } = await import('./skill-cost.mjs');
    const configDir = process.env.CLAUDE_CONFIG_DIR || join(homedir(), '.claude');
    const skillEntries = scanSkillCosts({ cwd: process.cwd(), configDir }).entries;
    // Fork trust is read from the ANCHOR's registry copy, never a worker worktree's bytes,
    // unless the launching environment names a registry file (a suite testing a registry change).
    const adaptersPath = process.env.PLUGIN_PROFILES_ADAPTERS || (anchor ? join(anchor, 'scripts', 'guardrails', 'himmel-adapters.json') : null);
    const forkNwos = adaptersPath ? forkNwosFromAdapters(adaptersPath) : [];
    const settings = resolveProfileByName(name, { addPlugins, lane, installed, anchor: anchor ?? undefined, forkNwos, skillEntries, configDir, cwd: process.cwd() });
    if (settings === null) process.exit(0); // operator: nothing to inject
    process.stdout.write(JSON.stringify(settings) + '\n');
  } catch (e) {
    die(2, `plugin-profiles: ${e?.message ?? e}`);
  }
}
