'use strict';

const { spawnSync } = require('node:child_process');

class GhError extends Error {}

function gh(args, cwd) {
  const r = spawnSync('gh', args, { cwd, encoding: 'utf8', timeout: 10000, maxBuffer: 32 * 1024 * 1024 });
  if (r.status !== 0) throw new GhError((r.stderr || (r.error && r.error.message) || 'gh failed').trim().split('\n')[0]);
  try { return JSON.parse(r.stdout); } catch { throw new GhError('gh gave no JSON'); }
}

function originAt(cwd) {
  const url = (spawnSync('git', ['remote', 'get-url', 'origin'], { cwd, encoding: 'utf8' }).stdout || '').trim();
  const m = /github\.com(?::\d+)?[:/]+([^/]+\/[^/]+?)(?:\.git)?\/?$/.exec(url);
  return m && m[1];
}

/** What a user should know about the main branch at GitHub. It only reads. null: not on GitHub. */
function look(cwd) {
  const origin = originAt(cwd);
  if (!origin) return null;
  try {
    const repo = gh(['repo', 'view', origin, '--json', 'nameWithOwner,defaultBranchRef'], cwd);
    const branch = repo.defaultBranchRef && repo.defaultBranchRef.name;
    if (!branch) return { unread: 'the repository has no branch yet' };
    const at = `repos/${repo.nameWithOwner}`;
    const change = ` To change it: https://github.com/${repo.nameWithOwner}/settings/rules`;
    const open = `Your main branch (${branch}) is not protected: a change with a red test can be merged.`;
    const own = gh(['api', `${at}/branches/${encodeURIComponent(branch)}`], cwd).protection || {};
    const waits = own.required_status_checks || {};
    if (own.enabled && [...(waits.contexts || []), ...(waits.checks || [])].length > 0) return { ok: true };
    let rules;
    try {
      rules = gh(['api', `${at}/rules/branches/${encodeURIComponent(branch)}?per_page=100`], cwd);
    } catch (e) {
      if (/upgrade to github/i.test(e.message)) return { notice: `${open} GitHub offers this for private projects only with a paid plan.` };
      throw e;
    }
    if (rules.some((r) => r.type === 'workflows' || r.type === 'required_status_checks' && r.parameters.required_status_checks.length > 0)) return { ok: true };
    if (!own.enabled && rules.length === 0) return { notice: open + change };
    return { notice: `No check is required on your main branch (${branch}): a change with a red test can be merged.${change}` };
  } catch (e) {
    if (!(e instanceof GhError)) throw e;
    return { unread: e.message };
  }
}

module.exports = { look };

if (require.main === module) {
  const projects = require('./state.js').listTargets().map((p) => p.path);
  console.log(JSON.stringify(projects.map((path) => ({ path, ...look(path) }))));
}
