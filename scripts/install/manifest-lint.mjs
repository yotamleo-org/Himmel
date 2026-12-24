#!/usr/bin/env node
// scripts/install/manifest-lint.mjs — validates scripts/install/manifest.json
// against the Phase-1 probe-only schema. Zero-dep ESM.
//
// Checks per item:
//   (a) exactly the six required keys (id, kind, scopes, profiles, deps,
//       probe) plus any of the OPTIONAL_ITEM_KEYS (install, unwire,
//       removable, offboard, contributorScopes) — still closed: any other
//       key is a lint error.
//   (b) kind is never 'hardening' and is one of the fixed KIND vocabulary
//   (c) probe.type is one of the fixed PROBE_TYPES vocabulary
//   (d) ids are unique across the manifest
//   (e) every deps[] entry references an existing item id
//   (f) probe descriptor shape matches its type's contract (below) — closed
//       shapes: unknown/extra fields are a lint error, same as missing ones.
//   (g) install/unwire descriptor shape matches its type's contract (schema
//       v2) — same closed-shape treatment as probe. When
//       BOTH install and unwire are present and both are type 'wire', their
//       `target` values must also MATCH (a wire/unwire pair naming
//       different targets would wire one thing and unwire another).
//   (h) removable === 'per-item' IFF 'unwire' is present (biconditional);
//       removable, when present, is one of REMOVABLE_VALUES.
//   (i) scopes (and contributorScopes, when present) ⊆ [project, user],
//       profiles ⊆ [core, luna, all] (schema v2
//       value-enums).
//   (j) deps[] form a DAG — no cycles (schema v2 DFS cycle detector).
//   (k) offboard, when present, is one of OFFBOARD_VALUES (unwire|advise|
//       keep). Optional; absent defaults to
//       'unwire' at the himmelctl consumer, so no biconditional here (unlike
//       removable<=>unwire) — offboard has no paired descriptor to agree with.
//   (l) provenance, optional object { kinds: [...] }: the
//       ledger kinds the item's writers record (PROVENANCE_KINDS, the
//       vocabulary of scripts/lib/provenance.sh). REQUIRED — non-empty —
//       on every item whose effective offboard is 'unwire'; closed shape and
//       checked wherever it appears.
//
// Per-type probe descriptor shape contract (single normative source — the
// probe interpreter MUST consume descriptors that satisfy
// this table; the two shapes below vary legitimately across items and are
// each machine-checked, not flattened):
//
//   type              | fields (all required unless noted)
//   ------------------|--------------------------------------------------
//   file-exists       | path: string; OPTIONAL syntaxCheck: boolean
//                     | (existence alone isn't proof a shell
//                     | lib actually sources; `bash -n path` on a hit,
//                     | downgrading a syntax-broken file to 'degraded')
//   git-hooks         | hooks: non-empty string[]
//   settings-key      | file: string; EXACTLY ONE of key: string XOR
//                     | keys: non-empty string[]; OPTIONAL expect: boolean
//                     | (requires singular 'key', not 'keys':
//                     | asserts that key's value EQUALS expect exactly,
//                     | catching a boolean flag set to the wrong value, not
//                     | just present/absent — e.g. enabledPlugins["<spec>"]
//                     | explicitly false must probe 'absent', not 'present')
//                     | OPTIONAL verifyScript: boolean (the
//                     | key's value non-empty isn't proof a statusLine
//                     | command's script actually resolves; parses the
//                     | canonical `<interpreter> "<script>"` shape wire-
//                     | statusline.sh writes and checks the interpreter
//                     | resolves on PATH + the script is a readable file,
//                     | downgrading a gap to 'degraded'. Never executes the
//                     | command.) OPTIONAL verifyPluginSet: boolean
//                     | (a non-empty enabledPlugins map isn't
//                     | proof it matches docs/setup/settings-template.json's
//                     | recorded set or that those plugins are actually
//                     | installed per ~/.claude/plugins/installed_plugins.json;
//                     | any gap downgrades to 'degraded') OPTIONAL
//                     | verifyHudConfig: boolean (a statusLine
//                     | command wired to claude-hud isn't proof its config
//                     | file exists or carries display.customLineCommand;
//                     | any gap downgrades to 'degraded', never 'absent'/n-a)
//   settings-hooks    | file: string; key: string
//   cmd:has_qmd       | resolver: string
//   qmd-index         | collections: non-empty string[]
//   qmd-daemon        | (no fields) initialize round-trip
//   mcp-registered    | server: string; OPTIONAL bin: string (a descriptor-
//                     | named binary that must resolve on PATH, independent
//                     | of the registered command), OPTIONAL initMarker:
//                     | string (path relative to targetPath that must
//                     | exist) registered-but-broken deepening;
//                     | the registered entry's OWN `command` is ALWAYS
//                     | validated too (unconditionally, no descriptor field
//                     | needed); any gap downgrades a
//                     | registered server to 'degraded' instead of 'present'.
//   handover-dir      | resolver: string
//   dep               | cmd: string
//   cmd:has_hermes    | resolver: string
//   cmd:is_himmel_dev | resolver: string
//   telegram-access   | envFile: string; tokenKey: string; accessFile:
//                     | string — token missing/empty
//                     | in envFile -> absent; token present but accessFile
//                     | missing/unparseable/no usable allow rule (empty
//                     | allowFrom and no groups) -> degraded; both -> present.
//   cmd:codex_provisioned    | (no fields) resolves CODEX_BIN/
//                            | PATH + checks $CODEX_HOME/plugins/cache/himmel
//                            | (the himmel-marketplace-specific cache entry,
//                            | not just ANY cache dir).
//   cmd:cadence_armed        | resolver: string; envVar: string; defaultSubdir:
//                            | string — armed-vs-not for a
//                            | generated cadence runner dir; staleness itself
//                            | stays advisory (himmel-update.sh's own nudge).
//   cmd:guardrail_block_status | script: string — parses
//                            | guardrail-block.mjs's own `status` output;
//                            | mode=global never reaches 'present' (the CLI's status verb cannot
//                            | attest all 3 guardrail hooks, only that at
//                            | least one is wired; a richer verb is a
//                            | follow-up, not built here).
//   cmd:hermes_checkout      | (no fields)
//                            | pure fs, no git spawn: resolves the SAME
//                            | source dir update_hermes() uses and reads
//                            | .git/config directly for the origin remote —
//                            | proves the CHECKOUT (update_hermes()'s own
//                            | precondition), distinct from cmd:has_hermes
//                            | (a usable venv python, kept on hermes-lanes).
//   cmd:telegram_getme       | envFile: string; tokenKey: string; apiModule:
//                            | string — shells out to
//                            | `bun -e` to call the REAL getMe() at
//                            | scripts/telegram/telegram-api.ts, validating
//                            | the bridge token actually authenticates
//                            | (distinct from telegram-access, which only
//                            | proves the token/allow-rule SHAPE).
//   cmd:whisper_ready        | (no fields) mirrors
//                            | scripts/telegram/transcribe.ts's own
//                            | WHISPER_DIR/WHISPER_CLI/WHISPER_MODEL
//                            | resolution convention.
//   cmd:statechart_ready     | (no fields) the optional pstack statechart
//                            | check: the env file setup-statechart.sh wrote
//                            | names a usable JAVA and a jar with the pinned
//                            | TLC sha256 (absent when never set up).
//   cmd:python_interpreter   | OPTIONAL cmd: string —
//                            | spawns the candidate interpreter and asserts
//                            | it runs a trivial script, catching the
//                            | "resolves on PATH but is actually a stub"
//                            | class (broken venv shims).
//   distinct-tokens          | envFileA/tokenKeyA/envFileB/tokenKeyB: string
//                            | — fails when two
//                            | configured tokens are IDENTICAL (e.g. the
//                            | telegram bridge and the jira-nudge relay
//                            | sharing one bot token); either side
//                            | unconfigured is not a failure.
//   luna-sources             | script: string; sources: non-empty string[];
//                            | OPTIONAL pythonCmd: string —
//                            | folds scripts/luna/fetch-health.py
//                            | --probe <source> results across every
//                            | configured luna clip-source into one verdict;
//                            | a source name fetch-health.py's own registry
//                            | doesn't recognize (argparse exit code 2)
//                            | degrades the result — both alongside at least
//                            | one recognized source, and when
//                            | EVERY named source is unrecognized.
//   bridge-persistence       | (no fields) status
//                            | item S6: logon task (win) / systemd unit +
//                            | linger (linux) present when bridge.enabled;
//                            | reads ~/.himmel/config.json + the pinned
//                            | artifact names/helpers from
//                            | scripts/himmelctl/lib/bridge-persistence.js.
//                            | NOTE: cadence-coherence/phi-coherence/
//                            | engine-allowlist/bridge-health above were
//                            | shipped without a row in this table
//                            | (pre-existing backlog, not fixed
//                            | here) — this row is added so bridge-persistence
//                            | does not add to that gap.
//   observability-stack      | (no fields) opt-in via observability.enabled;
//                            | runs install-stack.sh status: rc 0 ->
//                            | present, service + health both failing ->
//                            | absent, anything in between -> degraded
//                            | naming which.
//
// Coverage decisions (deliberate, not oversights):
//   - claude CLI is NOT a manifest item. It is the substrate himmelctl itself
//     runs under/manages configuration for (self-referential bootstrap
//     dependency — akin to asking "is python installed" from inside a Python
//     script), unlike node/git/jq/etc., which ARE modeled because himmel's
//     OWN build/install tooling (jira-cli-dist-build, qmd, etc.) genuinely
//     depends on them as external prerequisites it does not itself provide.
//     A future ticket could still argue for one if a concrete gap surfaces;
//     this is a scoping call, not an assumption.
//   - graphify's UPDATE path (it rides uv/PyPI, not any himmel-owned
//     re-pin automation) and the 11 plain `dep` items' freshness are left
//     n/a-by-omission — this covers INSTALL-time coverage gaps; it does
//     not add new update automation the harness doesn't already run.
//
// Usage:
//   node scripts/install/manifest-lint.mjs [path-to-manifest.json]
// The manifest path defaults to manifest.json next to this script; override
// via a CLI arg (argv[2]) OR the MANIFEST_PATH env var (CLI arg wins if both
// are given) — this is the seam the brief's self-test uses to lint a
// corrupted temp copy without touching the real manifest.
//
// Exits 0 on a clean manifest; exits 1 and prints one message per violation
// otherwise.

import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import installEngine from '../himmelctl/lib/install-engine.js';

const KINDS = ['hook', 'plugin', 'dep', 'wiring', 'vault', 'scheduler', 'lane', 'mcp'];
const PROBE_TYPES = ['file-exists', 'git-hooks', 'settings-key', 'settings-hooks', 'cmd:has_qmd', 'qmd-index', 'qmd-daemon', 'mcp-registered', 'handover-dir', 'dep', 'cmd:has_hermes', 'cmd:is_himmel_dev', 'telegram-access', 'cmd:codex_provisioned', 'cmd:cadence_armed', 'cmd:guardrail_block_status', 'cmd:hermes_checkout', 'cmd:telegram_getme', 'cmd:whisper_ready', 'cmd:statechart_ready', 'cmd:python_interpreter', 'distinct-tokens', 'luna-sources', 'cadence-coherence', 'cadence-runs', 'phi-coherence', 'engine-allowlist', 'bridge-health', 'bridge-persistence', 'observability-stack', 'observability-grafana']; // t13b-ok: probe type names only, qmd-daemon is a manifest probe id
const ITEM_KEYS = ['id', 'kind', 'scopes', 'profiles', 'deps', 'probe'];
const OPTIONAL_ITEM_KEYS = ['install', 'unwire', 'removable', 'offboard', 'contributorScopes', 'provenance', 'noNetwork', 'healthScope', 'repo'];
const INSTALL_TYPES = ['adopt', 'setup', 'wire', 'plugins', 'qmd', 'dep', 'build', 'config', 'observability', 'cadence'];
const UNWIRE_TYPES = ['wire', 'script', 'settings-strip'];
const SCOPES_ENUM = ['project', 'user'];
const PROFILES_ENUM = ['core', 'luna', 'all'];
const REMOVABLE_VALUES = ['per-item', 'full-offboard-only'];
const OFFBOARD_VALUES = ['unwire', 'advise', 'keep'];
const PROVENANCE_KINDS = ['file', 'tree', 'json-key', 'json-elem', 'block', 'line', 'plugin', 'marketplace',
  'job', 'unit', 'shim', 'symlink', 'git-hook', 'mcp', 'collection', 'tool'];
const PROVENANCE_KEYS = ['kinds'];

function resolveManifestPath() {
  const argPath = process.argv[2];
  if (argPath) return path.resolve(argPath);
  if (process.env.MANIFEST_PATH) return path.resolve(process.env.MANIFEST_PATH);
  const here = path.dirname(fileURLToPath(import.meta.url));
  return path.join(here, 'manifest.json');
}

function checkProvenanceShape(it, label, errors) {
  if (!Object.prototype.hasOwnProperty.call(it, 'provenance')) {
    if ((it.offboard || 'unwire') === 'unwire') {
      errors.push(`${label}: an offboard 'unwire' item must carry provenance.kinds (the ledger kinds its writers record)`);
    }
    return;
  }
  const p = it.provenance;
  if (p === null || typeof p !== 'object' || Array.isArray(p)) {
    errors.push(`${label}: provenance must be an object { kinds: [...] }`);
    return;
  }
  for (const k of Object.keys(p)) {
    if (!PROVENANCE_KEYS.includes(k)) errors.push(`${label}: provenance has unknown key '${k}' (allowed: [${PROVENANCE_KEYS.join(', ')}])`);
  }
  if (!isNonEmptyStringArray(p.kinds)) {
    errors.push(`${label}: provenance.kinds must be a non-empty array of strings`);
    return;
  }
  for (const kind of p.kinds) {
    if (!PROVENANCE_KINDS.includes(kind)) {
      errors.push(`${label}: provenance.kinds entry '${kind}' not in [${PROVENANCE_KINDS.join(', ')}]`);
    }
  }
}

function isNonEmptyStringArray(v) {
  return Array.isArray(v) && v.length > 0 && v.every((x) => typeof x === 'string');
}

function checkProbeShape(probe, label, errors) {
  if (!probe || typeof probe !== 'object') return;
  const type = probe.type;
  const otherKeys = Object.keys(probe).filter((k) => k !== 'type');
  const extraOf = (allowed) => otherKeys.filter((k) => !allowed.includes(k));
  const reportExtra = (allowed) => {
    const ex = extraOf(allowed);
    if (ex.length > 0) errors.push(`${label}: probe type '${type}' has unexpected field(s) [${ex.join(', ')}]`);
  };

  switch (type) {
    case 'file-exists': {
      if (typeof probe.path !== 'string') errors.push(`${label}: probe type 'file-exists' requires 'path' (string)`);
      if (Object.prototype.hasOwnProperty.call(probe, 'syntaxCheck') && typeof probe.syntaxCheck !== 'boolean') {
        errors.push(`${label}: probe type 'file-exists' field 'syntaxCheck', when present, must be a boolean`);
      }
      reportExtra(['path', 'syntaxCheck']);
      break;
    }
    case 'git-hooks': {
      if (!isNonEmptyStringArray(probe.hooks)) errors.push(`${label}: probe type 'git-hooks' requires 'hooks' (non-empty string[])`);
      reportExtra(['hooks']);
      break;
    }
    case 'settings-key': {
      if (typeof probe.file !== 'string') errors.push(`${label}: probe type 'settings-key' requires 'file' (string)`);
      const hasKey = Object.prototype.hasOwnProperty.call(probe, 'key');
      const hasKeys = Object.prototype.hasOwnProperty.call(probe, 'keys');
      if (hasKey === hasKeys) {
        errors.push(`${label}: probe type 'settings-key' requires exactly one of 'key' (string) or 'keys' (non-empty string array), got ${hasKey ? 'both' : 'neither'}`);
      } else if (hasKey && typeof probe.key !== 'string') {
        errors.push(`${label}: probe type 'settings-key' field 'key' must be a string`);
      } else if (hasKeys && !isNonEmptyStringArray(probe.keys)) {
        errors.push(`${label}: probe type 'settings-key' field 'keys' must be a non-empty array of strings`);
      }
      if (Object.prototype.hasOwnProperty.call(probe, 'expect')) {
        if (typeof probe.expect !== 'boolean') {
          errors.push(`${label}: probe type 'settings-key' field 'expect', when present, must be a boolean`);
        }
        if (hasKeys) {
          errors.push(`${label}: probe type 'settings-key' field 'expect' requires singular 'key', not 'keys'`);
        }
      }
      if (Object.prototype.hasOwnProperty.call(probe, 'verifyScript')) {
        if (typeof probe.verifyScript !== 'boolean') {
          errors.push(`${label}: probe type 'settings-key' field 'verifyScript', when present, must be a boolean`);
        }
        if (hasKeys) {
          errors.push(`${label}: probe type 'settings-key' field 'verifyScript' requires singular 'key', not 'keys'`);
        }
      }
      if (Object.prototype.hasOwnProperty.call(probe, 'verifyPluginSet')) {
        if (typeof probe.verifyPluginSet !== 'boolean') {
          errors.push(`${label}: probe type 'settings-key' field 'verifyPluginSet', when present, must be a boolean`);
        }
        if (hasKeys) {
          errors.push(`${label}: probe type 'settings-key' field 'verifyPluginSet' requires singular 'key', not 'keys'`);
        }
      }
      if (Object.prototype.hasOwnProperty.call(probe, 'verifyHudConfig')) {
        if (typeof probe.verifyHudConfig !== 'boolean') {
          errors.push(`${label}: probe type 'settings-key' field 'verifyHudConfig', when present, must be a boolean`);
        }
        if (hasKeys) {
          errors.push(`${label}: probe type 'settings-key' field 'verifyHudConfig' requires singular 'key', not 'keys'`);
        }
      }
      reportExtra(['file', 'key', 'keys', 'expect', 'verifyScript', 'verifyPluginSet', 'verifyHudConfig']);
      break;
    }
    case 'settings-hooks': {
      if (typeof probe.file !== 'string') errors.push(`${label}: probe type 'settings-hooks' requires 'file' (string)`);
      if (typeof probe.key !== 'string') errors.push(`${label}: probe type 'settings-hooks' requires 'key' (string)`);
      reportExtra(['file', 'key']);
      break;
    }
    case 'cmd:has_qmd': {
      if (typeof probe.resolver !== 'string') errors.push(`${label}: probe type 'cmd:has_qmd' requires 'resolver' (string)`);
      reportExtra(['resolver']);
      break;
    }
    case 'qmd-daemon': {
      reportExtra([]);
      break;
    }
    case 'qmd-index': {
      if (!isNonEmptyStringArray(probe.collections)) errors.push(`${label}: probe type 'qmd-index' requires 'collections' (non-empty array of strings)`);
      reportExtra(['collections']);
      break;
    }
    case 'mcp-registered': {
      if (typeof probe.server !== 'string') errors.push(`${label}: probe type 'mcp-registered' requires 'server' (string)`);
      if (Object.prototype.hasOwnProperty.call(probe, 'bin') && typeof probe.bin !== 'string') {
        errors.push(`${label}: probe type 'mcp-registered' field 'bin', when present, must be a string`);
      }
      if (Object.prototype.hasOwnProperty.call(probe, 'initMarker') && typeof probe.initMarker !== 'string') {
        errors.push(`${label}: probe type 'mcp-registered' field 'initMarker', when present, must be a string`);
      }
      reportExtra(['server', 'bin', 'initMarker']);
      break;
    }
    case 'handover-dir': {
      if (typeof probe.resolver !== 'string') errors.push(`${label}: probe type 'handover-dir' requires 'resolver' (string)`);
      reportExtra(['resolver']);
      break;
    }
    case 'cmd:has_hermes': {
      if (typeof probe.resolver !== 'string') errors.push(`${label}: probe type 'cmd:has_hermes' requires 'resolver' (string)`);
      reportExtra(['resolver']);
      break;
    }
    case 'cmd:is_himmel_dev': {
      if (typeof probe.resolver !== 'string') errors.push(`${label}: probe type 'cmd:is_himmel_dev' requires 'resolver' (string)`);
      reportExtra(['resolver']);
      break;
    }
    case 'telegram-access': {
      if (typeof probe.envFile !== 'string') errors.push(`${label}: probe type 'telegram-access' requires 'envFile' (string)`);
      if (typeof probe.tokenKey !== 'string') errors.push(`${label}: probe type 'telegram-access' requires 'tokenKey' (string)`);
      if (typeof probe.accessFile !== 'string') errors.push(`${label}: probe type 'telegram-access' requires 'accessFile' (string)`);
      reportExtra(['envFile', 'tokenKey', 'accessFile']);
      break;
    }
    case 'cmd:codex_provisioned': {
      reportExtra([]);
      break;
    }
    case 'cmd:cadence_armed': {
      if (typeof probe.resolver !== 'string') errors.push(`${label}: probe type 'cmd:cadence_armed' requires 'resolver' (string)`);
      if (typeof probe.envVar !== 'string') errors.push(`${label}: probe type 'cmd:cadence_armed' requires 'envVar' (string)`);
      if (typeof probe.defaultSubdir !== 'string') errors.push(`${label}: probe type 'cmd:cadence_armed' requires 'defaultSubdir' (string)`);
      reportExtra(['resolver', 'envVar', 'defaultSubdir']);
      break;
    }
    case 'cmd:guardrail_block_status': {
      if (typeof probe.script !== 'string') errors.push(`${label}: probe type 'cmd:guardrail_block_status' requires 'script' (string)`);
      reportExtra(['script']);
      break;
    }
    case 'cmd:hermes_checkout': {
      reportExtra([]);
      break;
    }
    case 'cmd:telegram_getme': {
      if (typeof probe.envFile !== 'string') errors.push(`${label}: probe type 'cmd:telegram_getme' requires 'envFile' (string)`);
      if (typeof probe.tokenKey !== 'string') errors.push(`${label}: probe type 'cmd:telegram_getme' requires 'tokenKey' (string)`);
      if (typeof probe.apiModule !== 'string') errors.push(`${label}: probe type 'cmd:telegram_getme' requires 'apiModule' (string)`);
      reportExtra(['envFile', 'tokenKey', 'apiModule']);
      break;
    }
    case 'cmd:whisper_ready': {
      reportExtra([]);
      break;
    }
    case 'cmd:statechart_ready': {
      reportExtra([]);
      break;
    }
    case 'cmd:python_interpreter': {
      if (Object.prototype.hasOwnProperty.call(probe, 'cmd') && typeof probe.cmd !== 'string') {
        errors.push(`${label}: probe type 'cmd:python_interpreter' field 'cmd', when present, must be a string`);
      }
      reportExtra(['cmd']);
      break;
    }
    case 'distinct-tokens': {
      if (typeof probe.envFileA !== 'string') errors.push(`${label}: probe type 'distinct-tokens' requires 'envFileA' (string)`);
      if (typeof probe.tokenKeyA !== 'string') errors.push(`${label}: probe type 'distinct-tokens' requires 'tokenKeyA' (string)`);
      if (typeof probe.envFileB !== 'string') errors.push(`${label}: probe type 'distinct-tokens' requires 'envFileB' (string)`);
      if (typeof probe.tokenKeyB !== 'string') errors.push(`${label}: probe type 'distinct-tokens' requires 'tokenKeyB' (string)`);
      reportExtra(['envFileA', 'tokenKeyA', 'envFileB', 'tokenKeyB']);
      break;
    }
    case 'luna-sources': {
      if (typeof probe.script !== 'string') errors.push(`${label}: probe type 'luna-sources' requires 'script' (string)`);
      if (!isNonEmptyStringArray(probe.sources)) errors.push(`${label}: probe type 'luna-sources' requires 'sources' (non-empty string[])`);
      if (Object.prototype.hasOwnProperty.call(probe, 'pythonCmd') && typeof probe.pythonCmd !== 'string') {
        errors.push(`${label}: probe type 'luna-sources' field 'pythonCmd', when present, must be a string`);
      }
      reportExtra(['script', 'sources', 'pythonCmd']);
      break;
    }
    case 'cadence-coherence': {
      if (typeof probe.envVar !== 'string') errors.push(`${label}: probe type 'cadence-coherence' requires 'envVar' (string)`);
      if (typeof probe.defaultSubdir !== 'string') errors.push(`${label}: probe type 'cadence-coherence' requires 'defaultSubdir' (string)`);
      reportExtra(['envVar', 'defaultSubdir']);
      break;
    }
    case 'cadence-runs': {
      if (typeof probe.script !== 'string') errors.push(`${label}: probe type 'cadence-runs' requires 'script' (string)`);
      if (Object.prototype.hasOwnProperty.call(probe, 'platform') && typeof probe.platform !== 'string') {
        errors.push(`${label}: probe type 'cadence-runs' field 'platform', when present, must be a string`);
      }
      if (!Array.isArray(probe.tasks) || probe.tasks.length === 0) {
        errors.push(`${label}: probe type 'cadence-runs' requires 'tasks' (non-empty array)`);
      } else {
        probe.tasks.forEach((t, i) => {
          const ok = t && typeof t === 'object' && typeof t.task === 'string' && typeof t.intervalHours === 'number' && t.intervalHours > 0
            && (t.okRcs === undefined || (Array.isArray(t.okRcs) && t.okRcs.every(Number.isInteger)))
            && (t.scheduleKey === undefined || typeof t.scheduleKey === 'string');
          if (!ok) {
            errors.push(`${label}: probe type 'cadence-runs' tasks[${i}] must be {task: string, intervalHours: number > 0, okRcs?: integer[], scheduleKey?: string}`);
          } else {
            const extraTaskKeys = Object.keys(t).filter((k) => !['task', 'intervalHours', 'okRcs', 'scheduleKey'].includes(k));
            if (extraTaskKeys.length > 0) errors.push(`${label}: probe type 'cadence-runs' tasks[${i}] has unexpected field(s) [${extraTaskKeys.join(', ')}]`);
          }
        });
      }
      reportExtra(['script', 'platform', 'tasks']);
      break;
    }
    case 'phi-coherence': {
      reportExtra([]);
      break;
    }
    case 'engine-allowlist': {
      if (typeof probe.script !== 'string') errors.push(`${label}: probe type 'engine-allowlist' requires 'script' (string)`);
      if (typeof probe.envVar !== 'string') errors.push(`${label}: probe type 'engine-allowlist' requires 'envVar' (string)`);
      if (typeof probe.defaultSubdir !== 'string') errors.push(`${label}: probe type 'engine-allowlist' requires 'defaultSubdir' (string)`);
      if (!Array.isArray(probe.workers) || probe.workers.length === 0) {
        errors.push(`${label}: probe type 'engine-allowlist' requires 'workers' (non-empty array)`);
      } else {
        probe.workers.forEach((worker, i) => {
          if (!worker || typeof worker !== 'object' || typeof worker.schedule !== 'string' || !isNonEmptyStringArray(worker.requiredSuffixes)) {
            errors.push(`${label}: probe type 'engine-allowlist' workers[${i}] must be {schedule: string, requiredSuffixes: non-empty string[]}`);
          } else {
            const extraLegKeys = Object.keys(worker).filter((k) => k !== 'schedule' && k !== 'requiredSuffixes');
            if (extraLegKeys.length > 0) errors.push(`${label}: probe type 'engine-allowlist' workers[${i}] has unexpected field(s) [${extraLegKeys.join(', ')}]`);
          }
        });
      }
      reportExtra(['script', 'envVar', 'defaultSubdir', 'workers']);
      break;
    }
    case 'bridge-health': {
      if (typeof probe.envFile !== 'string') errors.push(`${label}: probe type 'bridge-health' requires 'envFile' (string)`);
      if (typeof probe.tokenKey !== 'string') errors.push(`${label}: probe type 'bridge-health' requires 'tokenKey' (string)`);
      if (typeof probe.accessFile !== 'string') errors.push(`${label}: probe type 'bridge-health' requires 'accessFile' (string)`);
      if (typeof probe.apiModule !== 'string') errors.push(`${label}: probe type 'bridge-health' requires 'apiModule' (string)`);
      reportExtra(['envFile', 'tokenKey', 'accessFile', 'apiModule']);
      break;
    }
    case 'bridge-persistence': {
      reportExtra([]);
      break;
    }
    case 'observability-stack': {
      reportExtra([]);
      break;
    }
    case 'observability-grafana': {
      reportExtra([]);
      break;
    }
    case 'dep': {
      if (typeof probe.cmd !== 'string') errors.push(`${label}: probe type 'dep' requires 'cmd' (string)`);
      reportExtra(['cmd']);
      break;
    }
    default:
      break;
  }
}

function probeKeySet(probe) {
  if (!probe || probe.type !== 'settings-key') return null;
  if (Array.isArray(probe.keys)) return probe.keys;
  if (typeof probe.key === 'string') return [probe.key];
  return null;
}

function checkInstallShape(install, probe, label, errors) {
  if (!install || typeof install !== 'object') {
    errors.push(`${label}: 'install' must be an object`);
    return;
  }
  const type = install.type;
  if (!INSTALL_TYPES.includes(type)) {
    errors.push(`${label}: install.type '${type}' not in [${INSTALL_TYPES.join(', ')}]`);
    return;
  }
  const otherKeys = Object.keys(install).filter((k) => k !== 'type');
  const reportExtra = (allowed) => {
    const ex = otherKeys.filter((k) => !allowed.includes(k));
    if (ex.length > 0) errors.push(`${label}: install type '${type}' has unexpected field(s) [${ex.join(', ')}]`);
  };
  switch (type) {
    case 'wire':
    case 'build':
      if (typeof install.target !== 'string') {
        errors.push(`${label}: install type '${type}' requires 'target' (string)`);
      } else if (!installEngine.INSTALL_TARGETS[type].includes(install.target)) {
        errors.push(`${label}: install type '${type}' target '${install.target}' not in [${installEngine.INSTALL_TARGETS[type].join(', ')}]`);
      }
      reportExtra(['target']);
      break;
    case 'config': {
      const hasKey = Object.prototype.hasOwnProperty.call(install, 'key');
      const hasKeys = Object.prototype.hasOwnProperty.call(install, 'keys');
      let shapeOk = true;
      if (hasKey === hasKeys) {
        errors.push(`${label}: install type 'config' requires exactly one of 'key' (string) or 'keys' (non-empty string array), got ${hasKey ? 'both' : 'neither'}`);
        shapeOk = false;
      } else if (hasKey && typeof install.key !== 'string') {
        errors.push(`${label}: install type 'config' field 'key' must be a string`);
        shapeOk = false;
      } else if (hasKeys && !isNonEmptyStringArray(install.keys)) {
        errors.push(`${label}: install type 'config' field 'keys' must be a non-empty array of strings`);
        shapeOk = false;
      }
      if (shapeOk) {
        const probeKeys = probeKeySet(probe);
        if (probeKeys) {
          if (hasKey && probeKeys.length > 1) {
            errors.push(`${label}: install type 'config' has a singular 'key' but the probe checks ${probeKeys.length} keys [${probeKeys.join(', ')}] — use 'keys' naming every probed key`);
          } else if (hasKey && install.key !== probeKeys[0]) {
            errors.push(`${label}: install.key '${install.key}' does not match the probe's key '${probeKeys[0]}'`);
          } else if (hasKeys) {
            const probeSet = new Set(probeKeys);
            const installSet = new Set(install.keys);
            const missing = probeKeys.filter((k) => !installSet.has(k));
            const extraKeys = install.keys.filter((k) => !probeSet.has(k));
            if (missing.length > 0 || extraKeys.length > 0) {
              errors.push(`${label}: install.keys must cover exactly the probe's key set [${probeKeys.join(', ')}] (missing=[${missing.join(', ')}] extra=[${extraKeys.join(', ')}])`);
            }
          }
        }
      }
      reportExtra(['key', 'keys']);
      break;
    }
    case 'observability':
      if (typeof install.target !== 'string') {
        errors.push(`${label}: install type 'observability' requires 'target' (string)`);
      } else if (!installEngine.INSTALL_TARGETS.observability.includes(install.target)) {
        errors.push(`${label}: install type 'observability' target '${install.target}' not in [${installEngine.INSTALL_TARGETS.observability.join(', ')}]`);
      }
      reportExtra(['target']);
      break;
    case 'cadence':
      if (!probe || probe.type !== 'cadence-runs') errors.push(`${label}: install type 'cadence' requires probe type 'cadence-runs' (it runs that script's converge verb)`);
      reportExtra([]);
      break;
    case 'adopt':
    case 'setup':
    case 'plugins':
    case 'qmd':
    case 'dep':
      reportExtra([]);
      break;
  }
}

function checkUnwireShape(unwire, label, errors) {
  if (!unwire || typeof unwire !== 'object') {
    errors.push(`${label}: 'unwire' must be an object`);
    return;
  }
  const type = unwire.type;
  if (!UNWIRE_TYPES.includes(type)) {
    errors.push(`${label}: unwire.type '${type}' not in [${UNWIRE_TYPES.join(', ')}]`);
    return;
  }
  const otherKeys = Object.keys(unwire).filter((k) => k !== 'type');
  const reportExtra = (allowed) => {
    const ex = otherKeys.filter((k) => !allowed.includes(k));
    if (ex.length > 0) errors.push(`${label}: unwire type '${type}' has unexpected field(s) [${ex.join(', ')}]`);
  };
  switch (type) {
    case 'wire':
      if (typeof unwire.target !== 'string') {
        errors.push(`${label}: unwire type 'wire' requires 'target' (string)`);
      } else if (!installEngine.INSTALL_TARGETS.wire.includes(unwire.target)) {
        errors.push(`${label}: unwire type 'wire' target '${unwire.target}' not in [${installEngine.INSTALL_TARGETS.wire.join(', ')}]`);
      }
      reportExtra(['target']);
      break;
    case 'script':
      if (!Array.isArray(unwire.cmds) || unwire.cmds.length === 0 || !unwire.cmds.every((c) => typeof c === 'string' && c !== '')) {
        errors.push(`${label}: unwire type 'script' requires 'cmds' (non-empty array of strings)`);
      }
      reportExtra(['cmds']);
      break;
    case 'settings-strip':
      if (!['~/.claude/settings.json', '~/.claude.json'].includes(unwire.file)) {
        errors.push(`${label}: unwire type 'settings-strip' requires 'file' (~/.claude/settings.json or ~/.claude.json)`);
      }
      if (!Array.isArray(unwire.keys) || unwire.keys.length === 0 || !unwire.keys.every((k) => typeof k === 'string' && k.startsWith('/'))) {
        errors.push(`${label}: unwire type 'settings-strip' requires 'keys' (non-empty array of JSON pointers)`);
      }
      reportExtra(['file', 'keys']);
      break;
  }
}

function detectDepCycle(items, errors) {
  const graph = new Map();
  for (const it of items) {
    if (!it || typeof it !== 'object') continue;
    if (typeof it.id !== 'string') {
      errors.push(`<unknown id>: item 'id' must be a string for dependency-cycle analysis (got ${JSON.stringify(it.id)})`);
      continue;
    }
    let deps = [];
    if (Array.isArray(it.deps)) {
      for (const d of it.deps) {
        if (typeof d === 'string') {
          deps.push(d);
        } else {
          errors.push(`${it.id}: deps entry must be a string for dependency-cycle analysis (got ${JSON.stringify(d)})`);
        }
      }
    }
    graph.set(it.id, deps);
  }
  const WHITE = 0;
  const GRAY = 1;
  const BLACK = 2;
  const color = new Map();
  for (const id of graph.keys()) color.set(id, WHITE);
  const stack = [];

  function dfs(id) {
    color.set(id, GRAY);
    stack.push(id);
    for (const dep of graph.get(id) || []) {
      if (!graph.has(dep)) continue;
      if (color.get(dep) === GRAY) {
        const idx = stack.indexOf(dep);
        return stack.slice(idx).concat(dep);
      }
      if (color.get(dep) === WHITE) {
        const cycle = dfs(dep);
        if (cycle) return cycle;
      }
    }
    stack.pop();
    color.set(id, BLACK);
    return null;
  }

  for (const id of [...graph.keys()].sort()) {
    if (color.get(id) === WHITE) {
      const cycle = dfs(id);
      if (cycle) {
        errors.push(`dependency cycle detected: ${cycle.join(' -> ')}`);
        return;
      }
    }
  }
}

function lint(manifest) {
  const errors = [];
  const items = Array.isArray(manifest.items) ? manifest.items : [];
  const ids = new Set(items.map((it) => it && it.id));

  for (const it of items) {
    if (it === null || typeof it !== 'object' || Array.isArray(it)) {
      errors.push('item must be an object');
      continue;
    }

    const label = it.id || '<unknown id>';

    const keys = Object.keys(it);
    const missing = ITEM_KEYS.filter((k) => !keys.includes(k));
    const extra = keys.filter((k) => !ITEM_KEYS.includes(k) && !OPTIONAL_ITEM_KEYS.includes(k));
    if (missing.length > 0 || extra.length > 0) {
      errors.push(`${label}: expected exactly keys [${ITEM_KEYS.join(', ')}] (+ optionally [${OPTIONAL_ITEM_KEYS.join(', ')}]), missing=[${missing.join(', ')}] extra=[${extra.join(', ')}]`);
    }

    if (it.kind === 'hardening') {
      errors.push(`${label}: kind 'hardening' is not permitted`);
    } else if (!KINDS.includes(it.kind)) {
      errors.push(`${label}: kind '${it.kind}' not in [${KINDS.join(', ')}]`);
    }

    const probeType = it.probe && it.probe.type;
    if (!PROBE_TYPES.includes(probeType)) {
      errors.push(`${label}: probe.type '${probeType}' not in [${PROBE_TYPES.join(', ')}]`);
    }

    checkProbeShape(it.probe, label, errors);

    if (Object.prototype.hasOwnProperty.call(it, 'install')) {
      checkInstallShape(it.install, it.probe, label, errors);
    }
    if (Object.prototype.hasOwnProperty.call(it, 'unwire')) {
      checkUnwireShape(it.unwire, label, errors);
    }

    if (it.install && it.install.type === 'wire' && typeof it.install.target === 'string'
        && it.unwire && it.unwire.type === 'wire' && typeof it.unwire.target === 'string'
        && it.install.target !== it.unwire.target) {
      errors.push(`${label}: install.target '${it.install.target}' does not match unwire.target '${it.unwire.target}' — a 'wire' install/unwire pair must target the SAME thing`);
    }

    const hasUnwire = Object.prototype.hasOwnProperty.call(it, 'unwire');
    const hasRemovable = Object.prototype.hasOwnProperty.call(it, 'removable');
    if (hasRemovable && !REMOVABLE_VALUES.includes(it.removable)) {
      errors.push(`${label}: removable '${it.removable}' not in [${REMOVABLE_VALUES.join(', ')}]`);
    }
    const removableIsPerItem = it.removable === 'per-item';
    if (removableIsPerItem !== hasUnwire) {
      errors.push(`${label}: removable === 'per-item' iff 'unwire' is present (removable=${JSON.stringify(it.removable)}, hasUnwire=${hasUnwire})`);
    }

    if (Object.prototype.hasOwnProperty.call(it, 'noNetwork')) {
      const nn = it.noNetwork;
      if (!nn || typeof nn !== 'object' || Array.isArray(nn) || Object.keys(nn).length !== 1 || nn.path !== 'install') {
        errors.push(`${label}: noNetwork must be exactly { "path": "install" }`);
      } else if (!it.install || it.install.type !== 'wire') {
        errors.push(`${label}: noNetwork is only valid on an item whose install.type is 'wire' (the only traced local-only install type)`);
      }
    }

    if (Object.prototype.hasOwnProperty.call(it, 'offboard') && !OFFBOARD_VALUES.includes(it.offboard)) {
      errors.push(`${label}: offboard '${it.offboard}' not in [${OFFBOARD_VALUES.join(', ')}]`);
    }

    checkProvenanceShape(it, label, errors);

    if (Array.isArray(it.scopes)) {
      for (const s of it.scopes) {
        if (!SCOPES_ENUM.includes(s)) errors.push(`${label}: scopes entry '${s}' not in [${SCOPES_ENUM.join(', ')}]`);
      }
    } else {
      errors.push(`${label}: 'scopes' must be an array`);
    }
    if (Object.prototype.hasOwnProperty.call(it, 'contributorScopes')) {
      if (Array.isArray(it.contributorScopes)) {
        for (const s of it.contributorScopes) {
          if (!SCOPES_ENUM.includes(s)) errors.push(`${label}: contributorScopes entry '${s}' not in [${SCOPES_ENUM.join(', ')}]`);
        }
      } else {
        errors.push(`${label}: 'contributorScopes' must be an array`);
      }
    }
    if (Object.prototype.hasOwnProperty.call(it, 'healthScope') && !['shared', 'project'].includes(it.healthScope)) {
      errors.push(`${label}: 'healthScope', when present, must be 'shared' or 'project'`);
    }
    if (Object.prototype.hasOwnProperty.call(it, 'repo') && !(typeof it.repo === 'string' && it.repo !== '')) {
      errors.push(`${label}: 'repo', when present, must be a non-empty string`);
    }
    if (Array.isArray(it.profiles)) {
      for (const p of it.profiles) {
        if (!PROFILES_ENUM.includes(p)) errors.push(`${label}: profiles entry '${p}' not in [${PROFILES_ENUM.join(', ')}]`);
      }
    } else {
      errors.push(`${label}: 'profiles' must be an array`);
    }

    if (Array.isArray(it.deps)) {
      for (const d of it.deps) {
        if (!ids.has(d)) {
          errors.push(`${label}: deps entry '${d}' does not reference an existing item id`);
        }
      }
    } else if (Object.prototype.hasOwnProperty.call(it, 'deps')) {
      errors.push(`${label}: 'deps' must be an array`);
    }
  }

  const seen = new Set();
  for (const it of items) {
    const id = it && it.id;
    if (seen.has(id)) errors.push(`duplicate item id: '${id}'`);
    seen.add(id);
  }

  detectDepCycle(items, errors);

  return errors;
}

function main() {
  const manifestPath = resolveManifestPath();
  const raw = readFileSync(manifestPath, 'utf8');
  const manifest = JSON.parse(raw);
  const errors = lint(manifest);
  if (errors.length > 0) {
    console.error(`manifest-lint: ${errors.length} violation(s) in ${manifestPath}`);
    for (const e of errors) console.error(`  - ${e}`);
    process.exit(1);
  }
  const items = Array.isArray(manifest.items) ? manifest.items : [];
  console.log(`manifest-lint: OK (${items.length} items) — ${manifestPath}`);
  process.exit(0);
}

main();
