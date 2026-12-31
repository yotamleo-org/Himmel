'use strict';

const fs = require('fs');
const path = require('path');
const os = require('os');
const { spawnSync } = require('child_process');
const { parseDotEnv, scopeConfigPathToCtx, isStarterProject } = require('./probes.js');
function resolveSecrets(root, names) {
  try { return require('../../lib/resolve-secrets.mjs').resolveSecrets(root, names); } catch (_e) { return {}; }
}
const lunaConfig = require('./luna-config.js');
const { resolveBash: resolveHookBash } = require('../../hooks/run-hook-with-bash.js');

const { optInFlags } = require('./helpers.js');

const RUNNABLE_INSTALL_TYPES = ['adopt', 'setup', 'wire', 'plugins', 'qmd', 'dep', 'build', 'observability', 'cadence'];

const INSTALL_TARGETS = {
  wire: ['statusline', 'pretooluse-hooks'],
  build: ['jira-cli', 'bitbucket-cli'],
  observability: ['stack', 'grafana'],
};

const COALESCE_TYPES = new Set(['adopt', 'setup']);
const ADOPT_ONLY_HOOKS_ITEMS = new Set(['pre-commit-hooks']);

function depToolName(item, ctx) {
  const probe = item.probe || {};
  return probe.cmd || probe.posix;
}

function resolveSudoPassword(repoRoot) {
  if (process.env.HIMMELCTL_SUDO_PASSWORD) return process.env.HIMMELCTL_SUDO_PASSWORD;
  const served = resolveSecrets(repoRoot, ['HIMMELCTL_SUDO_PASSWORD']).HIMMELCTL_SUDO_PASSWORD;
  if (served) return served;
  try {
    const raw = fs.readFileSync(path.join(repoRoot, '.env'), 'utf8');
    const parsed = parseDotEnv(raw);
    if (parsed.HIMMELCTL_SUDO_PASSWORD) return parsed.HIMMELCTL_SUDO_PASSWORD;
  } catch (_e) {
  }
  return null;
}

function buildEntry(item, ctx, diagnosticState) {
  const install = item.install;
  const platform = (ctx && ctx.platform) || process.platform;
  const scriptsDir = path.join(ctx.repoRoot, 'scripts');
  switch (install.type) {
    case 'adopt':
      return { cmd: 'bash', args: [path.join(scriptsDir, 'adopt.sh'), '--profile', ctx.profile, '--scope', ctx.scope, '--target', ctx.targetPath] };
    case 'setup':
      return { cmd: 'bash', args: [path.join(scriptsDir, 'setup.sh')] };
    case 'wire': {
      const settings = wireSettingsPath(install.target, ctx);
      if (install.target === 'statusline') {
        return { cmd: 'bash', args: [path.join(scriptsDir, 'lib', 'wire-statusline.sh'), settings, ctx.repoRoot] };
      }
      const prefix = ctx.scope === 'user' ? ctx.repoRoot : '$CLAUDE_PROJECT_DIR';
      return { cmd: 'bash', args: [path.join(scriptsDir, 'lib', 'wire-pretooluse-hooks.sh'), settings, prefix] };
    }
    case 'plugins':
      return {
        cmd: 'bash',
        args: [path.join(scriptsDir, 'machine-setup', 'install-plugins.sh'), '--scope', ctx.scope, ...(ctx.scope === 'project' ? ['--strip-user-enable'] : []), ...(isStarterProject(ctx) ? ['--plugin-set', 'starter'] : [])],
        ...(ctx.scope === 'user' ? { watchEnabledPlugins: userEnabledPluginsWatch(ctx.env) } : {}),
      };
    case 'qmd': {
      const resolverPath = path.join(scriptsDir, 'lib', 'qmd-bin.sh');
      const himmelPath = ctx.repoRoot;
      const lunaPath = ctx.vaultPath || '';
      if (item.id === 'qmd-binary' && ctx.profile === 'core') {
        return { cmd: 'bash', args: ['-c', '. "$1" && { command -v bun >/dev/null || { . "$2/scripts/lib/bun-install.sh" && install_pinned_bun "$2"; }; } && qmd_install && qmd_register_collection "$2" himmel', 'himmel-qmd', resolverPath, himmelPath] };
      }
      if (item.id === 'qmd-himmel-collection') {
        return { cmd: 'bash', args: ['-c', '. "$1" && has_qmd && qmd_register_collection "$2" himmel', 'himmel-qmd', resolverPath, himmelPath] };
      }
      if (!lunaPath) {
        return { unrunnable: "no luna vault path configured — configure one via 'himmelctl install', then re-run" };
      }
      return { cmd: 'bash', args: ['-c', '. "$1" && qmd_install && qmd_register_collection "$2" himmel && qmd_register_collection "$3" luna && bash "$4"', 'himmel-qmd', resolverPath, himmelPath, lunaPath, path.join(scriptsDir, 'skill-index', 'ensure-skill-index.sh')] };
    }
    case 'build': {
      const dir = install.target === 'jira-cli' ? path.join(scriptsDir, 'jira') : path.join(scriptsDir, 'bitbucket');
      return {
        cmd: 'bash',
        args: ['-c', 'cd "$1" && (if command -v bun >/dev/null 2>&1; then bun install && bun run build; else npm install && npm run build; fi)', 'himmel-build', dir],
      };
    }
    case 'observability': {
      if (install.target === 'grafana') {
        if (platform !== 'linux') {
          return { unrunnable: 'the Prometheus + Grafana user units are Linux-only so far (macOS is not supported yet)' };
        }
        let cfg;
        try {
          cfg = scopeConfigPathToCtx(ctx, () => lunaConfig.load());
        } catch (e) {
          return { unrunnable: `cannot read ~/.himmel/config.json (${e.message}) — fix it, then re-run` };
        }
        if (!(cfg.observability && cfg.observability.grafana === true)) {
          return { unrunnable: 'Prometheus + Grafana is opt-in — set "observability": {"grafana": true} in ~/.himmel/config.json, then re-run himmelctl ensure (downloads pinned Prometheus and Grafana tarballs and runs them as user services)' };
        }
        return { cmd: 'bash', args: [path.join(scriptsDir, 'observability', 'install-grafana.sh'), 'install'] };
      }
      let cfg;
      try {
        cfg = scopeConfigPathToCtx(ctx, () => lunaConfig.load());
      } catch (e) {
        return { unrunnable: `cannot read ~/.himmel/config.json (${e.message}) — fix it, then re-run` };
      }
      if (!(cfg.observability && cfg.observability.enabled === true)) {
        return { unrunnable: 'observability stack is opt-in on this platform — set "observability": {"enabled": true} in ~/.himmel/config.json, then re-run himmelctl ensure (installs the flow exporter as a user service)' };
      }
      return { cmd: 'bash', args: [path.join(scriptsDir, 'observability', 'install-stack.sh'), 'install'] };
    }
    case 'cadence':
      return { cmd: 'bash', args: [path.join(ctx.repoRoot, item.probe.script), 'converge'] };
    case 'dep': {
      const tool = depToolName(item, ctx);
      const pkg = platform === 'darwin' && tool === 'npm' ? 'node' : tool;
      if (platform === 'darwin') {
        return { cmd: 'bash', args: ['-c', 'brew install "$1"', 'himmel-dep', pkg] };
      }
      const passwordConfigured = !!resolveSudoPassword(ctx.repoRoot);
      if (passwordConfigured) {
        return {
          cmd: 'sudo',
          args: ['-S', '-p', '', 'env', 'DEBIAN_FRONTEND=noninteractive', 'apt-get', 'install', '-y', pkg],
          needsSudoPassword: true,
          repoRoot: ctx.repoRoot,
        };
      }
      if (diagnosticState && !diagnosticState.sudoWarned) {
        diagnosticState.sudoWarned = true;
        console.error(
          "himmelctl: no HIMMELCTL_SUDO_PASSWORD configured — using sudo -n (fails fast if sudo needs a password). "
          + "Set it in the primary checkout's .env for unattended apt installs.",
        );
      }
      return { cmd: 'bash', args: ['-c', 'sudo -n DEBIAN_FRONTEND=noninteractive apt-get install -y "$1"', 'himmel-dep', pkg] };
    }
    default:
      return { unrunnable: `unrecognized install.type '${install.type}'` };
  }
}

function settingsPath(scope, targetPath, env) {
  if (scope === 'user') return path.join((env && env.HOME) || os.homedir(), '.claude', 'settings.json');
  if (scope === 'local') return path.join(targetPath, '.claude', 'settings.local.json');
  return path.join(targetPath, '.claude', 'settings.json');
}

function wireSettingsPath(target, ctx) {
  if (target === 'statusline' && ctx.scope === 'project') return settingsPath('local', ctx.targetPath, ctx.env);
  return settingsPath(ctx.scope, ctx.targetPath, ctx.env);
}

function planInstall(items, ctx) {
  const byId = new Map(items.map((it) => [it.id, it]));
  const diagnosticState = { sudoWarned: false };

  const groupIdForItem = new Map();
  const itemsInGroup = new Map();
  for (const item of items) {
    const install = item.install;
    if (!install || RUNNABLE_INSTALL_TYPES.indexOf(install.type) === -1) continue;
    const groupId = COALESCE_TYPES.has(install.type) ? `__coalesce__${install.type}` : item.id;
    groupIdForItem.set(item.id, groupId);
    if (!itemsInGroup.has(groupId)) itemsInGroup.set(groupId, []);
    itemsInGroup.get(groupId).push(item);
  }

  const groupRepresentativeId = new Map();
  for (const [groupId, groupItems] of itemsInGroup) {
    groupRepresentativeId.set(groupId, groupItems[0].id);
  }

  const groupDeps = new Map();
  for (const [groupId, groupItems] of itemsInGroup) {
    const deps = new Set();
    for (const item of groupItems) {
      for (const dep of item.deps || []) {
        if (!byId.has(dep)) continue;
        const depGroup = groupIdForItem.get(dep);
        if (!depGroup || depGroup === groupId) continue;
        deps.add(depGroup);
      }
    }
    groupDeps.set(groupId, [...deps]);
  }

  const WHITE = 0;
  const GRAY = 1;
  const BLACK = 2;
  const color = new Map();
  for (const groupId of itemsInGroup.keys()) color.set(groupId, WHITE);
  const orderedGroups = [];

  function visit(groupId) {
    const state = color.get(groupId);
    if (state === BLACK) return;
    if (state === GRAY) throw new Error(`planInstall: dependency cycle detected at '${groupId}'`);
    color.set(groupId, GRAY);
    for (const dep of groupDeps.get(groupId) || []) visit(dep);
    color.set(groupId, BLACK);
    orderedGroups.push(groupId);
  }
  const seenGroups = new Set();
  for (const item of items) {
    const groupId = groupIdForItem.get(item.id);
    if (!groupId || seenGroups.has(groupId)) continue;
    seenGroups.add(groupId);
    visit(groupId);
  }

  const plan = [];
  for (const groupId of orderedGroups) {
    const groupItems = itemsInGroup.get(groupId);
    const representative = groupItems[0];
    const install = representative.install;
    const built = buildEntry(representative, ctx, diagnosticState);
    const depIds = (groupDeps.get(groupId) || []).map((g) => groupRepresentativeId.get(g)).filter(Boolean);
    if (install.type === 'adopt' && built.args) {
      built.args = groupItems.every((it) => ADOPT_ONLY_HOOKS_ITEMS.has(it.id))
        ? [...built.args, '--only-hooks']
        : [...built.args, ...optInFlags(ctx.answers, { repoRoot: ctx.repoRoot, env: ctx.env, scope: ctx.scope })];
    }
    const entry = { id: representative.id, type: install.type, deps: depIds, ...built };
    if (COALESCE_TYPES.has(install.type)) entry.coalesceKey = install.type;
    plan.push(entry);
  }
  return plan;
}

function reverseDependencyOrder(items) {
  const byId = new Map(items.map((it) => [it.id, it]));
  const WHITE = 0;
  const GRAY = 1;
  const BLACK = 2;
  const color = new Map();
  for (const it of items) color.set(it.id, WHITE);
  const ordered = [];

  function visit(id) {
    const state = color.get(id);
    if (state === BLACK) return;
    if (state === GRAY) throw new Error(`reverseDependencyOrder: dependency cycle detected at '${id}'`);
    color.set(id, GRAY);
    const item = byId.get(id);
    for (const dep of item.deps || []) {
      if (byId.has(dep)) visit(dep);
    }
    color.set(id, BLACK);
    ordered.push(item);
  }
  for (const it of items) visit(it.id);

  return ordered.reverse();
}

const DEFAULT_INSTALL_TIMEOUT_SECS = 900;
function installTimeoutMs() {
  const raw = process.env.INSTALL_TIMEOUT_SECS;
  const secs = raw ? Number(raw) : DEFAULT_INSTALL_TIMEOUT_SECS;
  return (Number.isFinite(secs) && secs > 0 ? secs : DEFAULT_INSTALL_TIMEOUT_SECS) * 1000;
}

function runHardenedSpawn(entry) {
  if (entry.needsSudoPassword) {
    const password = resolveSudoPassword(entry.repoRoot);
    entry = Object.assign({}, entry, { input: `${password}\n` });
  }
  if (entry.cmd === 'bash') {
    const bashPath = process.env.HIMMELCTL_BASH || resolveHookBash({ env: process.env });
    if (!bashPath) {
      return { ok: false, reason: 'no usable bash found (Git Bash on Windows, or bash on PATH elsewhere) — install one, then re-run' };
    }
    entry = Object.assign({}, entry, { cmd: bashPath });
  }
  const timeoutMs = installTimeoutMs();
  const childEnv = Object.assign({}, process.env);
  for (const key of Object.keys(childEnv)) {
    if (key.toUpperCase() === 'HIMMELCTL_SUDO_PASSWORD') delete childEnv[key];
  }
  return runHardenedSpawnPosix(entry, timeoutMs, childEnv);
}

function runHardenedSpawnPosix(entry, timeoutMs, childEnv) {
  const spawnOpts = Object.assign(
    entry.input !== undefined
      ? { input: entry.input, stdio: ['pipe', 'inherit', 'inherit'] }
      : { stdio: 'inherit' },
    { timeout: timeoutMs, killSignal: 'SIGKILL', env: childEnv, detached: true },
  );
  const r = spawnSync(entry.cmd, entry.args, spawnOpts);
  if (r.error && r.error.code === 'ETIMEDOUT') {
    if (r.pid) {
      try {
        process.kill(-r.pid, 'SIGKILL');
      } catch (_e) {
      }
    }
    return { ok: false, reason: `timed out after ${Math.round(timeoutMs / 1000)}s` };
  }
  if (r.error) return { ok: false, reason: r.error.message };
  if (r.signal) return { ok: false, reason: `terminated by signal ${r.signal}` };
  if (typeof r.status === 'number' && r.status !== 0) return { ok: false, reason: `exited ${r.status}` };
  return { ok: true };
}

function userEnabledPluginsWatch(env) {
  const home = (env && env.HOME) || os.homedir();
  const configDir = (env && env.CLAUDE_CONFIG_DIR) || path.join(home, '.claude');
  return {
    file: path.join(configDir, 'settings.json'),
    log: path.join(home, '.himmel', 'state', 'enabled-plugins-writes.log'),
  };
}

function readEnabledPlugins(file) {
  try {
    const ep = JSON.parse(fs.readFileSync(file, 'utf8')).enabledPlugins;
    return ep && typeof ep === 'object' && !Array.isArray(ep) ? ep : {};
  } catch (_e) {
    return {};
  }
}

function logEnabledPluginsWrites(entry, before) {
  const after = readEnabledPlugins(entry.watchEnabledPlugins.file);
  const show = (v) => (v === undefined ? 'unset' : JSON.stringify(v));
  const lines = [];
  for (const key of [...new Set([...Object.keys(before), ...Object.keys(after)])].sort()) {
    if (before[key] !== after[key]) {
      lines.push(`user-scope enabledPlugins write by ${entry.id} (${entry.type}): ${key} ${show(before[key])} -> ${show(after[key])}`);
    }
  }
  for (const line of lines) console.log(`himmelctl: ${line}`);
  if (lines.length === 0) return;
  try {
    fs.mkdirSync(path.dirname(entry.watchEnabledPlugins.log), { recursive: true });
    const stamp = new Date().toISOString();
    fs.appendFileSync(entry.watchEnabledPlugins.log, lines.map((l) => `${stamp} ${l}\n`).join(''));
  } catch (_e) {
  }
}

function runInstall(plan, { dryRun } = {}) {
  const ran = [];
  const failed = [];
  if (dryRun) return { ran, failed };
  const failedIds = new Set();
  for (const entry of plan) {
    const blockedBy = (entry.deps || []).find((d) => failedIds.has(d));
    if (blockedBy) {
      failedIds.add(entry.id);
      failed.push({ id: entry.id, type: entry.type, reason: `skipped: prerequisite '${blockedBy}' failed` });
      continue;
    }
    if (entry.unrunnable) {
      failedIds.add(entry.id);
      failed.push({ id: entry.id, type: entry.type, reason: entry.unrunnable });
      continue;
    }
    const enabledBefore = entry.watchEnabledPlugins ? readEnabledPlugins(entry.watchEnabledPlugins.file) : null;
    const result = runHardenedSpawn(entry);
    if (enabledBefore) logEnabledPluginsWrites(entry, enabledBefore);
    if (result.ok) {
      ran.push({ id: entry.id, type: entry.type });
    } else {
      failedIds.add(entry.id);
      failed.push({ id: entry.id, type: entry.type, reason: result.reason });
    }
  }
  return { ran, failed };
}

function unwireRunnable(unwire, scope) {
  if (!unwire) return false;
  if (unwire.type === 'wire') return true;
  if (unwire.type !== 'script' && unwire.type !== 'settings-strip') return false;
  return scope === undefined || scope === 'user';
}

function userPath(p, env) {
  const home = (env && env.HOME) || os.homedir();
  const configDir = env && env.CLAUDE_CONFIG_DIR;
  if (p === '~/.claude.json') return path.join(configDir || home, '.claude.json');
  if (p === '~/.claude/settings.json') return path.join(configDir || path.join(home, '.claude'), 'settings.json');
  throw new Error(`unknown settings file in an unwire descriptor: ${p}`);
}

function pointerSegments(pointer) {
  return pointer.split('/').slice(1).map((s) => s.replace(/~1/g, '/').replace(/~0/g, '~'));
}

const STRIP_JS = [
  "const fs = require('fs');",
  'const [file, keys] = process.argv.slice(1);',
  'const st = fs.lstatSync(file, { throwIfNoEntry: false });',
  'if (!st) process.exit(0);',
  "if (st.isSymbolicLink()) { console.error(file + ' is a symlink -- refusing to modify'); process.exit(1); }",
  "const text = fs.readFileSync(file, 'utf8');",
  "if (text.trim() === '') process.exit(0);",
  'const doc = JSON.parse(text);',
  'let changed = false;',
  'for (const segs of JSON.parse(keys)) {',
  '  const chain = [doc];',
  '  for (const s of segs.slice(0, -1)) chain.push((chain[chain.length - 1] || {})[s]);',
  '  const parent = chain[chain.length - 1];',
  '  const leaf = segs[segs.length - 1];',
  "  if (!parent || typeof parent !== 'object' || !Object.prototype.hasOwnProperty.call(parent, leaf)) continue;",
  '  delete parent[leaf];',
  '  changed = true;',
  '  for (let i = chain.length - 1; i > 0 && Object.keys(chain[i]).length === 0; i--) delete chain[i - 1][segs[i - 1]];',
  '}',
  'if (changed) {',
  "  const tmp = file + '.unwire.' + require('crypto').randomBytes(6).toString('hex');",
  "  fs.writeFileSync(tmp, JSON.stringify(doc, null, 2) + String.fromCharCode(10), { flag: 'wx', mode: st.mode });",
  '  fs.chmodSync(tmp, st.mode);',
  '  fs.renameSync(tmp, file);',
  "  console.log('  stripped himmel keys -> ' + file);",
  '}',
].join('\n');

const SCRIPT_CHAIN_SH = 'd="$1"; u="$2"; shift 2; for c in "$@"; do set -- $c; s="$1"; shift; '
  + 'a=(); for x in "$@"; do [ "$x" = "{userSettings}" ] && x="$u"; a+=("$x"); done; '
  + 'bash "$d/$s" "${a[@]}" || { echo "himmelctl: unwire command failed: $c" >&2; exit 1; }; done';

function unwireCommand(item, ctx) {
  const unwire = item.unwire;
  if (!unwireRunnable(unwire)) return { unrunnable: 'no runnable unwire descriptor' };
  if (!unwireRunnable(unwire, ctx.scope)) return { unrunnable: `unwire type '${unwire.type}' applies to the user scope only` };
  const lib = path.join(ctx.repoRoot, 'scripts', 'lib');
  if (unwire.type === 'settings-strip') {
    const keys = JSON.stringify(unwire.keys.map(pointerSegments));
    return { cmd: process.execPath, args: ['-e', STRIP_JS, userPath(unwire.file, ctx.env), keys] };
  }
  if (unwire.type === 'script') {
    return { cmd: 'bash', args: ['-c', SCRIPT_CHAIN_SH, 'himmel-unwire', lib, userPath('~/.claude/settings.json', ctx.env), ...unwire.cmds] };
  }
  const settings = wireSettingsPath(unwire.target, ctx);
  if (unwire.target === 'statusline') {
    return { cmd: 'bash', args: [path.join(lib, 'unwire-statusline.sh'), '--with-hud-gate', settings] };
  }
  const hooks = path.join(lib, 'unwire-pretooluse-hooks.sh');
  return { cmd: 'bash', args: ['-c', 'bash "$1" "$2" && bash "$1" --sessionend "$2"', 'himmel-unwire', hooks, settings] };
}

function listBash() {
  return process.env.HIMMELCTL_BASH || resolveHookBash({ env: process.env }) || 'bash';
}

function scriptOut(repoRoot, rel, args) {
  const r = spawnSync(listBash(), [path.join(repoRoot, 'scripts', 'lib', rel), ...args], { encoding: 'utf8' });
  if (r.status !== 0) throw new Error(`${rel} ${args.join(' ')} exited ${r.status}: ${(r.stderr || '').trim()}`);
  return r.stdout;
}

function parseJsonObject(text) {
  if (typeof text !== 'string' || text.trim() === '') return null;
  try {
    const v = JSON.parse(text);
    return v && typeof v === 'object' && !Array.isArray(v) ? v : null;
  } catch (_e) {
    return null;
  }
}

function readFileText(file) {
  try { return fs.readFileSync(file, 'utf8'); } catch (e) {
    if (e.code === 'ENOENT' || e.code === 'ENOTDIR') return null;
    throw e;
  }
}

function gitShow(repo, ref, rel) {
  const r = spawnSync('git', ['-C', repo, 'show', `${ref}:${rel}`], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
  return r.status === 0 ? r.stdout : null;
}

const LIST_FILES = ['.claude/settings.json', '.claude/settings.local.json', '.mcp.json'];

function listLocations(spec) {
  const onDisk = (dir) => LIST_FILES.map((rel) => ({ rel, where: path.join(dir, rel), text: readFileText(path.join(dir, rel)) }));
  if (spec.userFile) return [[{ rel: 'settings.json', where: spec.userFile, text: readFileText(spec.userFile) }]];
  const primary = spec.projectPath;
  const out = [onDisk(primary)];
  const facts = require('./repo-facts.js');
  let refs = spec.refs;
  if (!refs) {
    try { refs = [facts.localDefaultBranchRef(primary)]; } catch (e) { refs = []; if (spec.warn) spec.warn(e.message); }
  }
  for (const ref of refs) {
    out.push(LIST_FILES.filter((rel) => rel !== '.claude/settings.local.json')
      .map((rel) => ({ rel, where: `${ref}:${rel}`, text: gitShow(primary, ref, rel) })));
  }
  let trees = spec.worktrees;
  if (!trees) {
    try { trees = facts.worktrees(primary); } catch (_e) { trees = []; }
  }
  const real = (p) => { try { return fs.realpathSync(p); } catch (_e) { return path.resolve(p); } };
  for (const wt of trees) {
    if (real(wt) !== real(primary)) out.push(onDisk(wt));
  }
  return out;
}

function listWired(spec) {
  const manifest = JSON.parse(fs.readFileSync(path.join(spec.repoRoot, 'scripts', 'install', 'manifest.json'), 'utf8'));
  const byId = new Map(manifest.items.map((it) => [it.id, it]));
  const ids = spec.itemIds || manifest.items.filter((it) => it.unwire).map((it) => it.id);
  const items = ids.map((id) => byId.get(id)).filter(Boolean);
  const wireItem = (target) => items.find((it) => it.unwire && it.unwire.type === 'wire' && it.unwire.target === target);
  const hooksItem = wireItem('pretooluse-hooks');
  const slItem = wireItem('statusline');
  const mcpItem = items.find((it) => it.probe && it.probe.type === 'mcp-registered');
  const stripItems = items.filter((it) => it.unwire && it.unwire.type === 'settings-strip');
  const stationItem = items.find((it) => it.id === 'station-env-keys');
  const keys = JSON.parse(scriptOut(spec.repoRoot, 'seed-worktree-local.sh', ['--print-keys']));
  const stationEnv = scriptOut(spec.repoRoot, 'station-env.sh', ['keys']).trim().split(/\s+/).filter(Boolean);
  const hookRe = Object.fromEntries(Object.entries(keys.hooks).map(([ev, re]) => [ev, new RegExp(re)]));
  const slRe = new RegExp(keys.statusLine);
  const rows = [];
  const add = (item, kind, key, where, station) => rows.push({ item, kind, key, where, station });
  for (const files of listLocations(spec)) {
    for (const f of files) {
      const j = parseJsonObject(f.text);
      if (!j) {
        if (f.text && f.text.trim() !== '' && spec.warn) spec.warn(`${f.where} is not a JSON object; its wiring was not read`);
        continue;
      }
      if (f.rel === '.mcp.json') {
        if (mcpItem && j.mcpServers && Object.prototype.hasOwnProperty.call(j.mcpServers, mcpItem.probe.server)) {
          add(mcpItem.id, 'mcp', mcpItem.probe.server, f.where, true);
        }
        continue;
      }
      if (hooksItem && j.hooks && typeof j.hooks === 'object') {
        for (const ev of Object.keys(hookRe)) {
          for (const stanza of Array.isArray(j.hooks[ev]) ? j.hooks[ev] : []) {
            for (const h of Array.isArray(stanza && stanza.hooks) ? stanza.hooks : []) {
              const m = h && typeof h.command === 'string' ? hookRe[ev].exec(h.command) : null;
              if (m) add(hooksItem.id, 'hook', path.basename(m[0], '.sh'), f.where, !h.command.includes('$CLAUDE_PROJECT_DIR'));
            }
          }
        }
      }
      const slCmd = j.statusLine && typeof j.statusLine === 'object' ? j.statusLine.command : null;
      if (slItem && typeof slCmd === 'string' && slRe.test(slCmd)) add(slItem.id, 'statusLine', 'statusLine', f.where, true);
      if (spec.projectPath && j.env && typeof j.env === 'object') {
        for (const k of stationEnv) {
          if (Object.prototype.hasOwnProperty.call(j.env, k)) add('station-env', 'env', k, f.where, true);
        }
      }
      if (spec.projectPath && j.extraKnownMarketplaces && Object.prototype.hasOwnProperty.call(j.extraKnownMarketplaces, 'himmel')) add('claude-plugins-pluginSet', 'marketplace', 'himmel', f.where, true);
      if (!spec.userFile) continue;
      const env = j.env && typeof j.env === 'object' ? j.env : {};
      if (stationItem) {
        for (const k of stationEnv) {
          if (Object.prototype.hasOwnProperty.call(env, k)) add(stationItem.id, 'env', k, f.where, true);
        }
      }
      if (slItem && Object.prototype.hasOwnProperty.call(env, 'CLAUDE_HUD_ALLOW_EXTRA_CMD')) {
        add(slItem.id, 'env', 'CLAUDE_HUD_ALLOW_EXTRA_CMD', f.where, true);
      }
      for (const item of stripItems) {
        for (const segs of item.unwire.keys.map(pointerSegments)) {
          const parent = segs.slice(0, -1).reduce((o, s) => (o && typeof o === 'object' ? o[s] : undefined), j);
          const leaf = segs[segs.length - 1];
          if (parent && typeof parent === 'object' && Object.prototype.hasOwnProperty.call(parent, leaf)) {
            add(item.id, segs[0] === 'enabledPlugins' ? 'plugin' : 'marketplace', leaf, f.where, true);
          }
        }
      }
    }
  }
  if (spec.userFile && mcpItem) {
    const file = userPath('~/.claude.json', process.env);
    const j = parseJsonObject(readFileText(file));
    if (j && j.mcpServers && Object.prototype.hasOwnProperty.call(j.mcpServers, mcpItem.probe.server)) {
      add(mcpItem.id, 'mcp', mcpItem.probe.server, file, true);
    }
  }
  return rows;
}

function runUnwire(spec, opts) {
  if (opts && opts.list) return listWired(spec);
  return runHardenedSpawn(spec);
}

module.exports = {
  planInstall, runInstall, unwireCommand, unwireRunnable, runUnwire, settingsPath, RUNNABLE_INSTALL_TYPES, INSTALL_TARGETS, reverseDependencyOrder,
  resolveSudoPassword,
};
