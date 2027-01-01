'use strict';

const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');
const { which } = require('./helpers.js');
const { resolveSudoPassword } = require('./install-engine.js');
const { resolveBash } = require('../../hooks/run-hook-with-bash.js');

function loadDeps(repoRoot) {
  const depsPath = path.join(repoRoot, 'scripts', 'install', 'deps.json');
  let raw;
  try {
    raw = fs.readFileSync(depsPath, 'utf8');
  } catch (e) {
    if (e && e.code === 'ENOENT') throw new Error(`deps.json not found: ${depsPath}`);
    throw e;
  }
  const parsed = JSON.parse(raw);
  if (!parsed || !Array.isArray(parsed.deps)) {
    throw new Error("deps.json: 'deps' must be an array");
  }
  return parsed.deps;
}

function versionGte(actual, min) {
  const m = String(actual).match(/\d+(?:\.\d+){0,2}/);
  if (!m) return false;
  const pa = m[0].split('.').map(Number);
  const pb = String(min).split('.').map(Number);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const x = pa[i] || 0;
    const y = pb[i] || 0;
    if (x > y) return true;
    if (x < y) return false;
  }
  return true;
}

function osKey(platform) {
  if (platform === 'darwin') return 'macos';
  return 'linux';
}

function isExecutableFile(p) {
  let st;
  try {
    st = fs.statSync(p);
  } catch (_e) {
    return false;
  }
  if (!st.isFile()) return false;
  try {
    fs.accessSync(p, fs.constants.X_OK);
  } catch (_e) {
    return false;
  }
  return true;
}

function presentCmd(dep, ctx) {
  return [dep.cmd, dep.altCmd].filter(Boolean).find((cmd) => {
    const resolved = which(cmd, ctx.env);
    if (!resolved || !isExecutableFile(resolved)) return false;
    if (!dep.worksArgs) return true;
    const bash = resolveBash({ env: ctx.env || process.env });
    if (!bash) return false;
    const r = spawnSync(bash, ['-c', '"$1" "${@:2}"', 'himmel-dep', cmd, ...dep.worksArgs], { timeout: 10000, killSignal: 'SIGKILL', env: ctx.env || process.env });
    return !r.error && r.status === 0;
  }) || null;
}

function probePresence(dep, ctx) {
  if (dep.resolver) {
    const bash = resolveBash({ env: ctx.env || process.env });
    if (!bash) return false;
    const resolverPath = path.join(ctx.repoRoot, dep.resolver);
    const r = spawnSync(bash, ['-c', '. "$1" && has_qmd', 'himmel-dep', resolverPath], { encoding: 'utf8', timeout: 10000, killSignal: 'SIGKILL', env: ctx.env || process.env });
    return !r.error && r.status === 0;
  }
  return Boolean(presentCmd(dep, ctx));
}

function probeVersion(dep, ctx) {
  const versionArgs = (dep.versionProbe && dep.versionProbe.args) || ['--version'];
  const bash = resolveBash({ env: ctx.env || process.env });
  if (!bash) return null;
  let r;
  if (dep.resolver) {
    const resolverPath = path.join(ctx.repoRoot, dep.resolver);
    r = spawnSync(bash, ['-c', '. "$1" && qmd_cmd "${@:2}"', 'himmel-dep', resolverPath, ...versionArgs], { encoding: 'utf8', timeout: 10000, killSignal: 'SIGKILL', env: ctx.env || process.env });
  } else {
    r = spawnSync(bash, ['-c', '"$1" "${@:2}"', 'himmel-dep', presentCmd(dep, ctx) || dep.cmd, ...versionArgs], { encoding: 'utf8', timeout: 10000, killSignal: 'SIGKILL', env: ctx.env || process.env });
  }
  if (r.error || r.status !== 0) return null;
  const out = `${r.stdout || ''}\n${r.stderr || ''}`;
  const m = out.match(/\d+\.\d+(?:\.\d+)?/);
  return m ? m[0] : null;
}

function depStatus(dep, ctx) {
  const present = probePresence(dep, ctx);
  if (!present) {
    const detail = dep.resolver ? `'${dep.cmd}' not detected via ${dep.resolver}` : `'${dep.cmd}' not found on PATH`;
    return { id: dep.id, cmd: dep.cmd, present: false, version: null, severity: 'red', detail };
  }
  const version = probeVersion(dep, ctx);
  if (!version) {
    if (!dep.minVersion) {
      return { id: dep.id, cmd: dep.cmd, present: true, version: null, severity: 'green', detail: 'present (version not reported)' };
    }
    const detail = `present but version could not be determined (required >= ${dep.minVersion})`;
    return { id: dep.id, cmd: dep.cmd, present: true, version: null, severity: 'degraded', detail };
  }
  if (!dep.minVersion) {
    return { id: dep.id, cmd: dep.cmd, present: true, version, severity: 'green', detail: `present (${version})` };
  }
  const ok = versionGte(version, dep.minVersion);
  return {
    id: dep.id,
    cmd: dep.cmd,
    present: true,
    version,
    severity: ok ? 'green' : 'degraded',
    detail: ok ? `present (${version})` : `present (${version}) — below required ${dep.minVersion}`,
  };
}

const UPGRADE_APT_DNF_BREW_SUDO_PASSWORD_SNIPPET = 'if command -v apt-get >/dev/null 2>&1; then '
  + 'sudo -S -p \'\' sh -c \'apt-get update >/dev/null 2>&1 || true; apt-get install -y "$1"\' himmel-dep "$1"; '
  + 'elif command -v dnf >/dev/null 2>&1; then sudo -S -p \'\' dnf install -y "$1"; '
  + 'elif command -v brew >/dev/null 2>&1; then { brew upgrade "$1" 2>/dev/null || brew install "$1"; } </dev/null; '
  + 'else echo "no supported package manager for upgrade of $1" >&2; exit 1; fi';
const UPGRADE_APT_DNF_BREW_NO_SUDO_PASSWORD_SNIPPET = 'if command -v apt-get >/dev/null 2>&1; then '
  + 'sudo -n sh -c \'apt-get update >/dev/null 2>&1 || true; apt-get install -y "$1"\' himmel-dep "$1"; '
  + 'elif command -v dnf >/dev/null 2>&1; then sudo -n dnf install -y "$1"; '
  + 'elif command -v brew >/dev/null 2>&1; then brew upgrade "$1" 2>/dev/null || brew install "$1"; '
  + 'else echo "no supported package manager for upgrade of $1" >&2; exit 1; fi';

function buildDepEntry(dep, ctx, opts) {
  const upgrade = Boolean(opts && opts.upgrade);
  const key = osKey((ctx && ctx.platform) || process.platform);
  const recipe = dep.install && dep.install[key];
  if (!recipe) {
    return { id: dep.id, type: 'dep', unrunnable: `no install recipe declared for '${dep.id}' on ${key}` };
  }
  switch (recipe.manager) {
    case 'ensure-tools': {
      const ensureToolsPath = path.join(ctx.repoRoot, 'scripts', 'setup', 'ensure-tools.sh');
      const BESPOKE_INSTALLER = { bun: '_ensure_install_bun', uv: '_ensure_install_uv', 'pre-commit': '_ensure_install_precommit' };
      if (BESPOKE_INSTALLER[dep.id]) {
        const line = upgrade ? `. "$1" && ${BESPOKE_INSTALLER[dep.id]} upgrade` : `. "$1" && ensure_tools ${dep.id}`;
        return { id: dep.id, type: 'dep', cmd: 'bash', args: ['-c', line, 'himmel-dep', ensureToolsPath] };
      }
      if (!upgrade) {
        return { id: dep.id, type: 'dep', cmd: 'bash', args: ['-c', '. "$1" && ensure_tools "$2"', 'himmel-dep', ensureToolsPath, dep.cmd] };
      }
      if (resolveSudoPassword(ctx.repoRoot)) {
        return {
          id: dep.id,
          type: 'dep',
          cmd: 'bash',
          args: ['-c', UPGRADE_APT_DNF_BREW_SUDO_PASSWORD_SNIPPET, 'himmel-dep', dep.pkg || dep.cmd],
          needsSudoPassword: true,
          repoRoot: ctx.repoRoot,
        };
      }
      return { id: dep.id, type: 'dep', cmd: 'bash', args: ['-c', UPGRADE_APT_DNF_BREW_NO_SUDO_PASSWORD_SNIPPET, 'himmel-dep', dep.pkg || dep.cmd] };
    }
    case 'brew': {
      const line = upgrade ? 'brew upgrade "$1" 2>/dev/null || brew install "$1"' : 'brew install "$1"';
      return { id: dep.id, type: 'dep', cmd: 'bash', args: ['-c', line, 'himmel-dep', recipe.pkg] };
    }
    case 'pip': {
      const line = upgrade ? 'python3 -m pip install --user --upgrade "$1"' : 'python3 -m pip install --user "$1"';
      return { id: dep.id, type: 'dep', cmd: 'bash', args: ['-c', line, 'himmel-dep', recipe.pkg] };
    }
    case 'script': {
      const script = path.join(ctx.repoRoot, recipe.script);
      return { id: dep.id, type: 'dep', cmd: 'bash', args: [script, ...(recipe.args || [])] };
    }
    case 'hint':
      return { id: dep.id, type: 'dep', unrunnable: recipe.detail || `no automated install for '${dep.id}' on ${key} — install it manually` };
    default:
      return { id: dep.id, type: 'dep', unrunnable: `unknown install manager '${recipe.manager}'` };
  }
}

function qmdPullModelsEntry(dep, ctx) {
  const resolverPath = path.join(ctx.repoRoot, dep.resolver);
  return { id: 'qmd-models', type: 'dep', cmd: 'bash', args: ['-c', '. "$1" && has_qmd && qmd_cmd pull', 'himmel-dep', resolverPath] };
}

module.exports = { loadDeps, depStatus, versionGte, buildDepEntry, qmdPullModelsEntry };
