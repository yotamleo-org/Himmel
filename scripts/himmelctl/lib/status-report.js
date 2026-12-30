'use strict';

const fs = require('fs');
const os = require('os');
const { spawnSync } = require('child_process');
const path = require('path');
const stateLib = require('./state.js');
const probesLib = require('./probes.js');
const lunaConfig = require('./luna-config.js');
const adopterProfileLib = require('./adopter-profile.js');
const { which, optInFlags } = require('./helpers.js');

const OPT_IN_ITEM_FLAGS = {
  'qmd-binary': '--with-qmd', 'qmd-index': '--with-qmd', 'qmd-himmel-collection': '--with-qmd', 'qmd-daemon': '--with-qmd',
  'jira-cli-dist-build': '--with-jira',
};

function repoRoot() {
  return process.env.HIMMELCTL_REPO_ROOT || path.resolve(__dirname, '..', '..', '..');
}

function expandHome(p) {
  if (typeof p !== 'string' || p === '') return p;
  const home = process.env.HOME || os.homedir();
  if (p === '~') return home;
  if (p.slice(0, 2) === '~/') return path.join(home, p.slice(2));
  if (p.slice(0, 2) === '~\\') return path.join(home, p.slice(2).replace(/\\/g, '/'));
  return p;
}

const PROJECT_MODE_MJS = path.resolve(__dirname, '..', '..', 'lib', 'project-mode.mjs');
function projectMode(targetPath, fn, env) {
  const r = spawnSync(process.execPath, [PROJECT_MODE_MJS, fn], {
    cwd: targetPath, encoding: 'utf8', timeout: 5000, env: env || process.env,
  });
  return r.status === 0 ? String(r.stdout || '').trim() : null;
}

function targetUsesBitbucket(targetPath) {
  return projectMode(targetPath, 'forge') === 'bitbucket';
}

function trackerIsExplicitlyNotJira(targetPath) {
  const t = projectMode(targetPath, 'tracker', { ...process.env, JIRA_PROJECT_KEY: 'X' });
  return t === 'local' || t === 'none';
}

function ctxForItem(item, answers, targetPath, scope, deadline, profile) {
  const resolvedTargetPath = item.id === 'luna-vault-scaffold'
    ? expandHome(answers?.vault?.path)
    : targetPath;
  const ctx = { repoRoot: repoRoot(), targetPath: resolvedTargetPath, scope, profile, env: process.env, jiraChain: item.id === 'jira-env-keys' && !trackerIsExplicitlyNotJira(targetPath) };
  if (deadline !== null) ctx.deadline = deadline;
  return ctx;
}

function configDesiredOverride(itemId, configDoc) {
  if (!configDoc) return false;
  if (itemId === 'cadence-armed') return Boolean(configDoc.luna && configDoc.luna.cadence && configDoc.luna.cadence.enabled);
  if (itemId === 'bridge-health') return Boolean(configDoc.bridge && configDoc.bridge.enabled);
  if (itemId === 'bridge-persistence') return Boolean(configDoc.bridge && configDoc.bridge.enabled);
  return false;
}

const CONFIG_OVERRIDE_ITEM_IDS = new Set(['cadence-armed', 'bridge-health', 'bridge-persistence']);

function launchGuardVerdict(dir) {
  const script = path.resolve(__dirname, '..', '..', 'lib', 'launch-guard-check.sh');
  const r = spawnSync(process.env.HIMMELCTL_BASH || 'bash', [script, dir], { encoding: 'utf8', timeout: 20000 });
  if (r.status === 0) return 'guarded';
  const reason = `${r.stdout || ''}`.trim() || `${r.stderr || ''}`.trim() || `launch-guard-check.sh exited ${r.status}`;
  return `refused:${reason}`;
}

function reportProbe(item, ctx) {
  const probe = probesLib.runProbe(item, ctx);
  if (!probe.ownStatusLine) return probe;
  return { ...probe, actual: 'n/a', detail: `${probe.detail} — your own status line, left alone` };
}

function projectRows({ manifest, projectPath, itemIds, answers }) {
  const byId = new Map(manifest.items.map((it) => [it.id, it]));
  const deadline = probesLib.statusDeadline(process.env);
  const recorded = stateLib.load().targets[stateLib.targetKeyForScope('project', projectPath)];
  const profile = recorded && (recorded.profileSource === 'explicit' || recorded.profile === 'all')
    ? recorded.profile : stateLib.recordedProfileCategory(answers || {});
  return itemIds.map((id) => {
    const item = byId.get(id);
    if (!item) return { id, actual: 'unknown', detail: 'not in the install manifest' };
    if (!fs.existsSync(projectPath)) return { id, actual: 'absent', detail: 'project folder is gone' };
    const probe = reportProbe(item, ctxForItem(item, answers, projectPath, 'project', deadline, profile));
    return { id, actual: probe.actual, detail: probe.detail };
  });
}

function explicitSearch(target) {
  return target?.profileSource === 'explicit' && (target.profile === 'all' || target.profile === 'luna');
}

function statusReport({ manifest, scope, targetPath, answers, itemIds, namedByUser, state: passedState, legacyUserSettings, given }) {
  let items = manifest.items;
  if (itemIds) {
    const wanted = new Set(itemIds);
    items = manifest.items.filter((i) => wanted.has(i.id));
  }

  const state = passedState || stateLib.load();
  const targetKey = stateLib.targetKeyForScope(scope, targetPath);
  const scopedAnswers = Object.assign({}, answers, { scope });
  const target = state.targets[targetKey] || stateLib.deriveTarget(manifest, scopedAnswers, targetPath);

  let configDoc = null;
  let configLoadError = null;
  try {
    configDoc = lunaConfig.load();
  } catch (e) {
    configLoadError = e;
  }

  const activeFeatures = adopterProfileLib.resolveActiveFeatures(answers);
  function featureNotSelected(feature) {
    return activeFeatures !== null && !activeFeatures.has(feature);
  }

  const runDeadline = probesLib.statusDeadline(process.env);
  const selected = optInFlags(answers, { repoRoot: repoRoot(), scope });
  const fork = process.env.QMD_FORK_DIR || path.join(process.env.HOME || os.homedir(), '.himmel', 'qmd-fork');
  const triedSearch = selected.includes('--with-qmd') || fs.existsSync(fork);
  const searchOff = scopedAnswers.qmd === false && !selected.includes('--with-qmd') && !explicitSearch(target);
  const results = [];
  for (const item of items) {
    if (configLoadError && CONFIG_OVERRIDE_ITEM_IDS.has(item.id)) {
      results.push({
        id: item.id, kind: item.kind, desired: true, actual: 'degraded',
        severity: 'degraded',
        detail: `desired-state for this item cannot be determined: ${configLoadError.message}`,
      });
      continue;
    }
    const entry = target.items[item.id];
    const optIn = OPT_IN_ITEM_FLAGS[item.id];
    const installed = given?.has(item.id);
    const requested = installed || namedByUser?.includes(item.id);
    if (optIn === '--with-qmd' && searchOff && !requested) {
      results.push({ id: item.id, kind: item.kind, desired: false, actual: null, severity: 'n/a', detail: 'search disabled at install' });
      continue;
    }
    const persistedDesired = Boolean(entry && entry.enabled);
    const cfgDesired = configDesiredOverride(item.id, configDoc);
    const recordedOverlay = (!passedState || given) && !installed && !persistedDesired && !cfgDesired
      && stateLib.recordedDesired(target, entry, item, scopedAnswers, targetPath);
    const desired = installed || persistedDesired || cfgDesired || recordedOverlay;
    if (!desired) {
      results.push({
        id: item.id, kind: item.kind, desired: false, actual: null,
        severity: 'n/a', detail: 'not enabled for this target (profile/scope)',
      });
      continue;
    }
    const ctx = ctxForItem(item, answers, targetPath, scope, runDeadline, target.profile);
    ctx.legacyUserSettings = legacyUserSettings;
    const probe = reportProbe(item, ctx);
    let severity;
    let detail = probe.detail;
    if (probe.ownStatusLine) {
      severity = 'n/a';
    } else if (probe.actual === 'present') {
      severity = 'green';
    } else if (probe.actual === 'degraded' || probe.actual === 'starting') {
      severity = 'degraded';
    } else {
      severity = 'red';
      if (item.id === 'graphify-mcp' && !installed && !probe.configError) {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (adopt.sh --with-graphify / claude mcp add graphify)`;
      }
      if (item.id === 'doc-guard-map') {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (himmel contributor setup only; adopted/non-contributor checkouts intentionally have the gate off)`;
      }
      if (item.id === 'pipeline-cadence') {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (bash scripts/luna/pipeline-cadence.sh arm)`;
      }
      if (item.id === 'graphmap-cadence') {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (bash scripts/luna/graphmap-cadence.sh arm); Luna graph tasks stay off unless you also run arm --luna-only`;
      }
      if (item.id === 'doctor-cadence') {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (bash scripts/doctor-cadence.sh arm)`;
      }
      if (item.id === 'rollup-cadence') {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (bash scripts/eval/rollup-cadence.sh arm)`;
      }
      if (item.id === 'jira-env-keys' && probe.templatePlaceholder) {
        severity = 'n/a';
        detail = 'not configured (template placeholder) — opt-in (Jira integration: replace the JIRA_BASE_URL placeholder and set JIRA_EMAIL, JIRA_PROJECT_KEY in ~/.himmel/himmel.conf, and JIRA_API_TOKEN in the keyring or <himmel>/.env, to use the Jira CLI)';
      }
      if (item.id === 'jira-env-keys' && !probe.templatePlaceholder && (probe.cleanAbsence || trackerIsExplicitlyNotJira(targetPath))) {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (Jira integration: set JIRA_BASE_URL, JIRA_EMAIL, JIRA_PROJECT_KEY in ~/.himmel/himmel.conf (himmelctl install or the Setup page writes it) and JIRA_API_TOKEN in the keyring or <himmel>/.env to use the Jira CLI)`;
      }
      if (item.id === 'bitbucket-cli-build' && !targetUsesBitbucket(targetPath)) {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (Bitbucket CLI: needed only when the repo origin is a Bitbucket Cloud remote; build with: cd scripts/bitbucket && npm install && npm run build)`;
      }
      if (item.id === 'handover-wiring' && probe.cleanAbsence
          && answers && typeof answers === 'object' && answers.handover && answers.handover.mode === 'inline') {
        severity = 'n/a';
        detail = `${probe.detail} — not initialized yet (inline handover: the repo-local handovers/ dir is created on the first handover write; nothing to wire; turns green once it exists)`;
      }
      if (item.id === 'cadence-armed' && probe.cleanAbsence) {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (bash scripts/luna/pipeline-cadence.sh arm, or set luna.cadence.enabled in ~/.himmel/config.json)`;
      }
      if (item.probe && item.probe.type === 'cadence-runs' && probe.cleanAbsence) {
        severity = 'n/a';
        detail = probe.detail.includes('n/a on this platform') ? probe.detail : `${probe.detail} — opt-in (arm it with bash ${item.probe.script} arm)`;
      }
      if (item.id === 'engine-allowlist' && probe.cleanAbsence) {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (no luna cadence workers armed yet; run scripts/luna/pipeline-cadence.sh arm)`;
      }
      if (item.id === 'bridge-health' && probe.cleanAbsence) {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (configure .claude/channels/telegram/.env + access.json, or set bridge.enabled in ~/.himmel/config.json, to enable the bridge)`;
      }
      if (item.id === 'qmd-himmel-collection' && probe.noQmd) {
        severity = 'n/a';
        detail = 'qmd is not installed — optional: install qmd, then re-run himmelctl ensure to register the himmel search collection';
      }
      if (item.id === 'bridge-persistence' && probe.cleanAbsence) {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (set bridge.enabled in ~/.himmel/config.json to enable the bridge)`;
      }
      if (item.id === 'observability-stack' && probe.cleanAbsence) {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (set "observability": {"enabled": true} in ~/.himmel/config.json, then run himmelctl ensure, to run the flow exporter as a user service)`;
      }
      if (item.id === 'observability-grafana' && probe.cleanAbsence) {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (set "observability": {"grafana": true} in ~/.himmel/config.json, then run himmelctl ensure, to run Prometheus + Grafana as user services)`;
      }
      if (item.id === 'telegram-bridge' && featureNotSelected('bridge')) {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (telegram bridge not selected in your himmelctl profile; re-run himmelctl install to opt in)`;
      }
      if (item.id === 'hermes-lanes' && featureNotSelected('lane:hermes')) {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (hermes lane not selected; re-run himmelctl install --with-hermes)`;
      }
      if (item.id === 'statechart' && probe.cleanAbsence) {
        severity = 'n/a';
        detail = `${probe.detail} — optional (only for local TLA+ model checks)`;
      }
      if (item.id === 'hermes-checkout' && featureNotSelected('lane:hermes')) {
        severity = 'n/a';
        detail = `${probe.detail} — not selected (hermes lane not chosen; re-run himmelctl install --with-hermes)`;
      }
      if (item.id === 'graphify' && activeFeatures !== null && !activeFeatures.has('vault')) {
        severity = 'n/a';
        detail = `${probe.detail} — not selected (graphify is an opt-in tool for the vault/knowledge-graph setup; you chose no vault)`;
      }
      if (item.id === 'rtk' && activeFeatures !== null) {
        severity = 'n/a';
        detail = `${probe.detail} — not selected (rtk is an optional output filter; install it on its own to use it)`;
      }
      if (item.id === 'codex-cli' && featureNotSelected('lane:codex')) {
        severity = 'n/a';
        detail = `${probe.detail} — opt-in (codex lane not selected; re-run himmelctl install --with-codex)`;
      }
    }
    if (target.profile === 'core' && (item.id === 'qmd-binary' || item.id === 'qmd-daemon') // t13b-ok: compares manifest row ids, starts nothing
        && severity !== 'green' && !triedSearch && !requested && !which('bun', ctx.env)
        && probesLib.runProbe(manifest.items.find((i) => i.id === 'qmd-binary'), ctx).actual === 'absent') {
      severity = 'n/a';
      detail = `${probe.detail} — optional for a starter install (install bun, then re-run himmelctl ensure, to set up qmd search)`;
    }
    if (optIn && !requested && scope === 'project' && target.profile === 'core' && !scopedAnswers.devOverlay
        && severity !== 'green' && severity !== 'n/a' && probe.actual !== 'starting'
        && !(optIn === '--with-qmd' ? triedSearch : selected.includes(optIn))
        && (scopedAnswers.profile === 'starter' || ['jira-cli-dist-build', 'qmd-binary', 'qmd-daemon'].includes(item.id))) {
      severity = 'n/a';
      detail = `${probe.detail} — not selected at install (adopt.sh ${optIn} adds it)`;
    }
    if (item.id === 'luna-sources') {
      if (severity === 'degraded') severity = 'red';
      else if (severity === 'red') severity = 'degraded';
    }
    if (item.id === 'distinct-tokens' && probe.cleanAbsence) {
      severity = 'n/a';
      detail = `${probe.detail} — opt-in (set up the main bot: bash scripts/remote-setup/remote-setup.sh bot)`;
    }
    if (recordedOverlay) {
      detail = `${detail} — desired via the recorded install-profile (state.json target entry says disabled)`;
    }
    results.push({ id: item.id, kind: item.kind, desired: true, actual: probe.actual, severity, detail });
  }

  results.sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));

  const summary = { red: 0, degraded: 0, green: 0, na: 0 };
  for (const r of results) {
    if (r.severity === 'red') summary.red++;
    else if (r.severity === 'degraded') summary.degraded++;
    else if (r.severity === 'green') summary.green++;
    else summary.na++;
  }

  return { schemaVersion: 1, target: targetKey, items: results, summary };
}

function installedProjectsReport({ manifest, answers, itemIds, projects }) {
  const state = stateLib.load();
  const station = Object.keys(OPT_IN_ITEM_FLAGS).filter((id) => !itemIds || itemIds.includes(id));
  const shared = new Set();
  const live = [];
  const gone = [];
  for (const project of projects) {
    if (!fs.existsSync(project.path)) { gone.push(project.path); continue; }
    live.push(project);
    const target = state.targets[project.path];
    for (const id of station) {
      const required = OPT_IN_ITEM_FLAGS[id] === '--with-qmd' && explicitSearch(target) && target.items[id]?.enabled;
      if (project.items.includes(id) || required) shared.add(id);
    }
  }
  const report = statusReport({ manifest, scope: 'project', targetPath: repoRoot(), answers, itemIds: station, state: { targets: {} }, given: shared });
  report.gone = gone;
  for (const project of live) {
    const expected = new Set(project.items);
    if (expected.has('wiring-pretooluse')) expected.add('guardrail-scope');
    if (expected.has('pre-commit-hooks') && fs.existsSync(path.join(project.path, '.pre-commit-config.yaml'))) expected.add('pre-commit');
    const ids = [...expected].filter((id) => !OPT_IN_ITEM_FLAGS[id] && (!itemIds || itemIds.includes(id)));
    const one = statusReport({ manifest, scope: 'project', targetPath: project.path, answers, itemIds: ids, state, given: expected });
    report.items.push(...one.items.map((row) => Object.assign(row, { project: project.path })));
    for (const key of Object.keys(report.summary)) report.summary[key] += one.summary[key];
  }
  return report;
}

module.exports = {
  installedProjectsReport, statusReport, expandHome, launchGuardVerdict, projectRows };
