'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

function firstOnPath(tool, env) {
  const e = env || process.env;
  const dirs = String(e.PATH || '').split(path.delimiter);
  for (const dir of dirs) {
    if (!dir) continue;
    try {
      if (fs.existsSync(path.join(dir, tool))) return path.join(dir, tool);
    } catch (_e) { }
  }
  return null;
}

// https://keith.github.io/xcode-man-pages/xcode-select.1.html: without the developer tools, /usr/bin/git and /usr/bin/python3 only open an install window; -p opens none.
function isMacStandIn(file, env) {
  if (process.platform !== 'darwin' || !['/usr/bin/git', '/usr/bin/python3'].includes(file)) return false;
  const r = spawnSync('xcode-select', ['-p'], { env: env || process.env, encoding: 'utf8' });
  return r.status !== 0 || !fs.existsSync(path.join(r.stdout.trim(), file));
}

function onlyMacStandIns() {
  return ['git', 'python3'].some((tool) => isMacStandIn(firstOnPath(tool)));
}

function which(tool, env) {
  const file = firstOnPath(tool, env);
  return isMacStandIn(file, env) ? null : file;
}

function cacheDir() {
  return process.env.HIMMELCTL_CACHE_DIR || path.join(os.homedir(), '.claude', 'himmel');
}

function profileForVault(answers) {
  const mode = answers.vault && answers.vault.mode;
  return mode === 'default-template' ? 'all' : 'core';
}

function optInFlags(answers, { repoRoot, env = process.env, scope } = {}) {
  const a = answers || {};
  const guard = a.guardPlugin === true && (scope || a.scope || 'project') === 'project';
  let qmd = a.profile === 'operator' || a.profile === 'luna' || a.qmd === true;
  let jira = a.profile === 'operator' || Boolean(a.commitRules && a.commitRules.tracker === 'jira');
  if (repoRoot) {
    const dir = env.QMD_CONFIG_DIR
      || path.join(env.XDG_CONFIG_HOME || path.join(env.HOME || os.homedir(), '.config'), 'qmd');
    qmd = qmd || ['index.yml', 'index.yaml'].some((n) => {
      try {
        return /^ +himmel:\s*$/m.test(fs.readFileSync(path.join(dir, n), 'utf8'));
      } catch (_e) {
        return false;
      }
    });
    jira = jira || fs.existsSync(path.join(repoRoot, 'scripts', 'jira', 'dist', 'index.js'));
  }
  if (a.qmd === false && a.profile !== 'operator' && a.profile !== 'luna') qmd = false;
  const bun = a.qmd === true;
  return [...(qmd ? ['--with-qmd'] : []), ...(bun ? ['--with-bun'] : []), ...(jira ? ['--with-jira'] : []), ...(guard ? ['--with-guard-plugin'] : [])];
}

function displayPath(p) {
  return String(p).split(path.sep).join('/');
}

const SHELL_BARE = /^[A-Za-z0-9._/@:+-]+$/;
function shellQuote(a) {
  const s = String(a);
  return SHELL_BARE.test(s) ? s : `'${s.replace(/'/g, "'\\''")}'`;
}

const SHELL_SAFE_PATH = /^[A-Za-z0-9_@%+=:,./-]+$/;
function nodeScriptCmd(scriptPath) {
  const p = displayPath(scriptPath);
  return `node ${SHELL_SAFE_PATH.test(p) ? p : `'${p.replace(/'/g, "'\\''")}'`}`;
}

function himmelIdentity(root) {
  const { spawnSync } = require('child_process');
  let version = 'unknown';
  try {
    version = fs.readFileSync(path.join(root, 'VERSION'), 'utf8').trim() || 'unknown';
  } catch {
  }
  const git = (...gitArgs) => {
    if (!fs.existsSync(path.join(root, '.git'))) return 'unknown';
    const r = spawnSync('git', ['-C', root, ...gitArgs], { encoding: 'utf8' });
    const out = r.status === 0 && typeof r.stdout === 'string' ? r.stdout.trim() : '';
    return out || 'unknown';
  };
  return { version, describe: git('describe', '--tags', '--always'), commit: git('rev-parse', 'HEAD'), checkout: root };
}

function resolveBash() {
  return process.env.HIMMELCTL_BASH || 'bash';
}

function primaryCheckoutRoot(dir) {
  if (isMacStandIn(firstOnPath('git'))) return dir;
  const r = spawnSync(resolveBash(),
    ['-c', 'd=$(git rev-parse --git-common-dir 2>/dev/null) && cd "$d/.." && pwd'],
    { cwd: dir, encoding: 'utf8' });
  if (r.error || r.status !== 0 || !r.stdout) return dir;
  const resolved = r.stdout.trim();
  return resolved ? path.resolve(resolved) : dir;
}

function inClaudeSession(env = process.env) {
  return Object.keys(env).some((k) => (k === 'CLAUDECODE' || k.startsWith('CLAUDE_CODE_')) && env[k]);
}

module.exports = { himmelIdentity, cacheDir, profileForVault, optInFlags, which, onlyMacStandIns, displayPath, shellQuote, nodeScriptCmd, resolveBash, primaryCheckoutRoot, inClaudeSession };
