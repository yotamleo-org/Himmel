// project-mode.mjs — JS twin of scripts/lib/project-mode.sh (spec section 1).
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const PHASES = {
  github: 'LIVE PR-OPEN CI READY GO MERGED WRAPPED',
  'local-git': 'LIVE READY GO MERGED WRAPPED',
  none: 'LIVE READY WRAPPED',
};

function refuse(message) {
  const err = new Error(`project-mode: ${message}`);
  err.code = 2;
  return err;
}

function git(args, { cwd, env }) {
  try {
    return execFileSync('git', args, { cwd, env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).replace(/\n+$/, '');
  } catch {
    return '';
  }
}

function opts(o = {}) {
  return { cwd: o.cwd || process.cwd(), env: o.env || process.env };
}

export function originHost(url) {
  const u = String(url || '').toLowerCase();
  let authority = '';
  const i = u.indexOf('://');
  if (i !== -1) {
    const scheme = u.slice(0, i);
    if (scheme && !/[^a-z0-9+.-]/.test(scheme)) authority = u.slice(i + 3).split('/')[0];
  }
  if (!authority) {
    const head = u.split('/')[0];
    if (head.includes(':')) authority = u.split(':')[0];
  }
  authority = authority.slice(authority.lastIndexOf('@') + 1).split(':')[0];
  return authority.endsWith('.') ? authority.slice(0, -1) : authority;
}

function detectForge(o, quiet) {
  if (git(['rev-parse', '--is-inside-work-tree'], o) !== 'true') return 'none';
  const origin = git(['remote', 'get-url', 'origin'], o);
  const host = originHost(origin);
  if (host === 'github.com' || host.endsWith('.github.com')) return 'github';
  if (origin && !quiet) {
    process.stderr.write(`project-mode: origin (${host || 'no host'}) is not on github.com — forge is local-git (set FORGE or git config himmel.forge to choose)\n`);
  }
  return 'local-git';
}

export function projectModeTracker(o) {
  o = opts(o);
  const key = o.env.JIRA_PROJECT_KEY || '';
  let t = o.env.TRACKER || '';
  let src = 'TRACKER';
  if (!t) {
    t = git(['config', '--get', 'himmel.tracker'], o);
    src = 'git config himmel.tracker';
  }
  if (!t) return key ? 'jira' : 'local';
  if (t === 'jira') {
    if (!key) throw refuse(`${src}=jira but JIRA_PROJECT_KEY is not set — set it, or choose TRACKER=github|local|none`);
  } else if (!['github', 'local', 'none'].includes(t)) {
    throw refuse(`invalid ${src}='${t}' (expected jira|github|local|none)`);
  }
  return t;
}

export function projectModeForge(o = {}) {
  const forGuard = Boolean(o.forGuard);
  let quiet = Boolean(o.quiet);
  o = opts(o);
  if (forGuard) return detectForge(o, true);
  const configured = git(['config', '--get', 'himmel.forge'], o);
  if (!quiet && [o.env.FORGE, configured].includes('bitbucket')) {
    process.stderr.write('Himmel no longer works with Bitbucket and ignores this setting. To stop this line, remove FORGE=bitbucket or run git config --unset himmel.forge (with --global if it is set for all projects).\n');
    quiet = true;
  }
  let f = o.env.FORGE === 'bitbucket' ? '' : o.env.FORGE || '';
  let src = 'FORGE';
  if (f) {
    if (!['github', 'local-git', 'none'].includes(f)) {
      throw refuse(`invalid FORGE='${f}' (expected github|local-git|none)`);
    }
  } else {
    f = configured;
    src = 'git config himmel.forge';
    if (!f || f === 'bitbucket') return detectForge(o, quiet);
    if (!['github', 'local-git'].includes(f)) {
      throw refuse(`invalid ${src}='${f}' (expected github|local-git)`);
    }
  }
  if (f === 'local-git' && detectForge(o, true) === 'github') {
    throw refuse(`${src}=local-git refused — origin is github.com; local-git is never selected on a hosted origin (I8)`);
  }
  return f;
}

export function projectModeIdPattern(o) {
  o = opts(o);
  if (o.env.TICKET_ID_PATTERN) {
    if (o.env.TICKET_ID_PATTERN.includes('\n')) throw refuse('TICKET_ID_PATTERN is multi-line (expected one ERE; join alternatives with |)');
    return o.env.TICKET_ID_PATTERN;
  }
  const t = projectModeTracker(o);
  if (t === 'jira') return `${o.env.JIRA_PROJECT_KEY.replace(/[\][\\.^$*+?(){}|]/g, '\\$&')}-[0-9]+`;
  if (t === 'none') return '';
  if (t === 'github') return '(^|[^0-9A-Za-z_])#[0-9]+([^0-9A-Za-z_]|$)';
  const prefix = git(['config', '--get', 'himmel.trackerPrefix'], o);
  if (!prefix) return '(^|[^0-9A-Za-z_])(#|LOCAL-)[0-9]+([^0-9A-Za-z_]|$)';
  if (!/^[A-Z][A-Z0-9]*$/.test(prefix)) {
    throw refuse('invalid git config himmel.trackerPrefix (expected an uppercase letter, then A-Z/0-9)');
  }
  return `(^|[^0-9A-Za-z_])${prefix}-[0-9]+([^0-9A-Za-z_]|$)`;
}

export function projectModeCommitRule(o) {
  const top = git(['rev-parse', '--show-toplevel'], opts(o));
  if (!top) return '';
  const own = readdirSync(top).sort().find((f) => /^(commitlint\.config\.|\.commitlintrc|\.gitlint$)/.test(f));
  if (own) return own;
  const pkg = join(top, 'package.json');
  return existsSync(pkg) && /^\s*"commitlint"\s*:/m.test(readFileSync(pkg, 'utf8')) ? 'package.json' : '';
}

export function projectModeIdRequired(o) {
  o = opts(o);
  if (o.env.TICKET_ID_REQUIRED) {
    if (/[\n\t]/.test(o.env.TICKET_ID_REQUIRED)) throw refuse('TICKET_ID_REQUIRED carries a newline or TAB (expected 1|0)');
    return o.env.TICKET_ID_REQUIRED;
  }
  if (projectModeTracker(o) === 'none') return '0';
  const chosen = o.env.TRACKER || o.env.JIRA_PROJECT_KEY || o.env.TICKET_ID_PATTERN || git(['config', '--get', 'himmel.tracker'], o) || git(['config', '--get', 'himmel.trackerPrefix'], o);
  return chosen ? '1' : '0';
}

export function projectModePhases(o) {
  return PHASES[projectModeForge(o)];
}

export function projectModeEnv(o) {
  o = opts(o);
  const t = projectModeTracker(o);
  const f = projectModeForge({ ...o, quiet: true });
  const r = projectModeIdRequired(o);
  const p = projectModeIdPattern(o);
  return `TRACKER=${t}\tFORGE=${f}\tTICKET_ID_REQUIRED=${r}\tTICKET_ID_PATTERN=${p}`;
}

const CLI = {
  tracker: projectModeTracker,
  forge: projectModeForge,
  pattern: projectModeIdPattern,
  required: projectModeIdRequired,
  'commit-rule': projectModeCommitRule,
  phases: projectModePhases,
  env: projectModeEnv,
};

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const fn = CLI[process.argv[2]];
  if (!fn) {
    process.stderr.write(`usage: node project-mode.mjs ${Object.keys(CLI).join('|')} [--for-guard]\n`);
    process.exit(64);
  }
  try {
    process.stdout.write(`${fn({ forGuard: process.argv[3] === '--for-guard' })}\n`);
  } catch (err) {
    process.stderr.write(`${err.message}\n`);
    process.exit(err.code === 2 ? 2 : 1);
  }
}
