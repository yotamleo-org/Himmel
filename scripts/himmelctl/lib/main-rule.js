'use strict';

const { spawnSync } = require('node:child_process');

const NAME = 'Himmel: checks before the main branch';
const WORDS = {
  question: (branch, checks) => `GitHub has a Merge button. Shall Himmel lock it while a test is red? Then nobody can merge a change with a red test by accident, not even you. Every change then goes through a pull request. You can unlock it at any time.\nFor changes to ${branch}, these must be green:\n${checks.map((c) => `  - ${c.context}`).join('\n')}\nLock it? [y/N] `,
  plan: 'GitHub offers this rule for a private repository only with a paid plan. Until then, only the merges that an agent makes are checked, on this computer.',
  noChecks: 'No check ran on every one of the last merged pull requests, so there is nothing that GitHub could wait for. Add a check to the project first, for example its tests.',
  notAdmin: 'Only an admin of the repository can set this rule.',
};
const USAGE = `usage: himmelctl main-rule [show]   which checks ran on the last changes, and whether GitHub waits for them
       himmelctl main-rule set      asks you, then sets the rule at GitHub
       himmelctl main-rule remove   asks you, then takes out the rule that "set" made
set and remove work only in your own terminal.`;
const LOOK_BACK = 5;

class GhError extends Error {}

function gh(args, { input, cwd } = {}) {
  const r = spawnSync('gh', args, { cwd, input, encoding: 'utf8', timeout: 20000, maxBuffer: 32 * 1024 * 1024 });
  if (r.status !== 0) throw new GhError((r.stderr || (r.error && r.error.message) || 'gh failed').trim().split('\n')[0]);
  return r.stdout.trim() ? JSON.parse(r.stdout) : null;
}

const githubProject = (cwd) => /github\.com[:/]/.test(spawnSync('git', ['remote', 'get-url', 'origin'], { cwd, encoding: 'utf8' }).stdout || '');

function understood(read) {
  try {
    return read();
  } catch (e) {
    if (e instanceof TypeError || e instanceof SyntaxError) throw new GhError(`its answer was not as expected: ${e.message}`);
    throw e;
  }
}

function repository(cwd) {
  const r = gh(['repo', 'view', '--json', 'nameWithOwner,defaultBranchRef,viewerPermission'], { cwd });
  if (!r.defaultBranchRef || !r.defaultBranchRef.name) throw new GhError('the repository has no branch yet');
  return { name: r.nameWithOwner, branch: r.defaultBranchRef.name, admin: r.viewerPermission === 'ADMIN' };
}

function rulesThere({ name, branch }) {
  let rules;
  try {
    rules = gh(['api', `repos/${name}/rules/branches/${encodeURIComponent(branch)}?per_page=100`]);
  } catch (e) {
    if (e instanceof GhError && /upgrade to github/i.test(e.message)) return { offered: false, required: [], ours: null };
    throw e;
  }
  const classic = gh(['api', `repos/${name}/branches/${encodeURIComponent(branch)}`]).protection;
  const ours = gh(['api', `repos/${name}/rulesets?includes_parents=false&per_page=100`]).find((r) => r.name === NAME);
  return {
    offered: true,
    required: [...new Set([
      ...rules.filter((r) => r.type === 'required_status_checks').flatMap((r) => r.parameters.required_status_checks.map((c) => c.context)),
      ...(classic.required_status_checks ? [...(classic.required_status_checks.contexts || []), ...(classic.required_status_checks.checks || []).map((c) => c.context)] : []),
    ])],
    ours: ours ? ours.id : null,
  };
}

function checksOfEveryChange({ name, branch }) {
  const merged = gh(['api', `repos/${name}/pulls?state=closed&sort=updated&direction=desc&per_page=50&base=${encodeURIComponent(branch)}`])
    .filter((p) => p.merged_at).sort((a, b) => b.merged_at.localeCompare(a.merged_at)).slice(0, LOOK_BACK);
  const each = merged.map((p) => new Map([
    ...gh(['api', `repos/${name}/commits/${p.head.sha}/check-runs?per_page=100`]).check_runs.map((c) => [c.name, { context: c.name, ...(c.app && c.app.id > 0 && { integration_id: c.app.id }) }]),
    ...gh(['api', `repos/${name}/commits/${p.head.sha}/status`]).statuses.map((s) => [s.context, { context: s.context }]),
  ]));
  if (each.length === 0) return [];
  return [...each[0].values()].filter((c) => each.every((one) => one.has(c.context))).sort((a, b) => a.context.localeCompare(b.context));
}

function look(cwd) {
  const repo = repository(cwd);
  const there = rulesThere(repo);
  const checks = there.offered && there.required.length === 0 ? checksOfEveryChange(repo) : [];
  const possible = there.offered && there.required.length === 0 && there.ours === null && checks.length > 0 && repo.admin;
  return { repo, there, checks, possible };
}

const settingsPage = (name) => `https://github.com/${name}/settings/rules`;

function describe({ repo, there, checks, possible }) {
  if (there.required.length > 0) return `GitHub refuses a change to ${repo.branch} while one of these is red: ${there.required.join(', ')}`;
  if (!there.offered) return WORDS.plan;
  if (there.ours !== null) return `Himmel's rule is there but not in force on ${repo.branch}. Look at it: ${settingsPage(repo.name)}. To start again, in your own terminal: himmelctl main-rule remove, then himmelctl main-rule set`;
  if (checks.length === 0) return WORDS.noChecks;
  const ran = `GitHub does not wait for a check on ${repo.branch}. These ran on each of the last merged pull requests: ${checks.map((c) => c.context).join(', ')}`;
  return possible ? `${ran}\nTo let GitHub wait for them, in your own terminal: himmelctl main-rule set` : `${ran}\n${WORDS.notAdmin}`;
}

function set({ repo, checks }) {
  const rule = {
    name: NAME,
    target: 'branch',
    enforcement: 'active',
    conditions: { ref_name: { include: [`refs/heads/${repo.branch}`], exclude: [] } },
    rules: [
      { type: 'pull_request', parameters: { required_approving_review_count: 0, dismiss_stale_reviews_on_push: false, require_code_owner_review: false, require_last_push_approval: false, required_review_thread_resolution: false } },
      { type: 'required_status_checks', parameters: { strict_required_status_checks_policy: false, required_status_checks: checks } },
    ],
  };
  gh(['api', '-X', 'POST', `repos/${repo.name}/rulesets`, '--input', '-'], { input: JSON.stringify(rule) });
  const now = rulesThere(repo);
  if (!checks.every((c) => now.required.includes(c.context))) throw new GhError('GitHub took the rule but does not show it on the branch; look at the repository\'s settings under Rules');
  console.log(`Done. ${describe({ repo, there: now, checks })}`);
  console.log(`To change it: ${settingsPage(repo.name)}. To take it out: himmelctl main-rule remove`);
}

const yes = (answer) => /^y(es)?$/i.test(answer.trim());

function ownTerminal() {
  const gate = require('./operator-gate.js').check({ requireTty: true });
  if (gate.ok) return true;
  console.error(`himmelctl: main-rule: only you can set or remove the rule at GitHub: ${gate.reasons.join('; ')}`);
  console.error("  run it in your own terminal (T3 Code's counts too), not through a session or a ! prefix.");
  return false;
}

async function run(argv, _env, { ask, cwd = process.cwd() }) {
  const verb = argv[0] || 'show';
  if (argv.length > 1 || !['show', 'set', 'remove'].includes(verb)) {
    (['help', '--help', '-h'].includes(verb) ? console.log : console.error)(USAGE);
    return ['help', '--help', '-h'].includes(verb) ? 0 : 2;
  }
  if (!githubProject(cwd)) {
    console.log('This project is not on GitHub, so there is no such rule. The merges that an agent makes are checked on this computer.');
    return verb === 'show' ? 0 : 2;
  }
  if (verb !== 'show' && !ownTerminal()) return 3;
  try {
    const seen = understood(() => look(cwd));
    if (verb === 'remove') {
      if (seen.there.ours === null) {
        console.log('There is no rule here that himmelctl set. A rule of your own stays as it is.');
        return 0;
      }
      if (!yes(await ask(`Take the rule "${NAME}" out of ${seen.repo.name}? GitHub then no longer waits for the checks. [y/N] `))) return 1;
      gh(['api', '-X', 'DELETE', `repos/${seen.repo.name}/rulesets/${seen.there.ours}`]);
      console.log('Done. The rule is gone.');
      return 0;
    }
    if (verb === 'show' || !seen.possible) {
      console.log(describe(seen));
      return verb === 'show' || seen.there.required.length > 0 ? 0 : 1;
    }
    if (!yes(await ask(WORDS.question(seen.repo.branch, seen.checks)))) {
      console.log('Nothing was changed.');
      return 1;
    }
    set(seen);
    return 0;
  } catch (e) {
    if (!(e instanceof GhError)) throw e;
    console.error(`himmelctl: main-rule: GitHub could not be asked: ${e.message}`);
    return 2;
  }
}

async function offer({ ask, cwd = process.cwd() }) {
  if (!githubProject(cwd)) return;
  try {
    const seen = understood(() => look(cwd));
    if (!seen.there.offered) console.log(`himmelctl: ${WORDS.plan}`);
    if (!seen.possible || !require('./operator-gate.js').check({ requireTty: true }).ok) return;
    if (yes(await ask(WORDS.question(seen.repo.branch, seen.checks)))) set(seen);
    else console.log('  Nothing was changed. Later: himmelctl main-rule set');
  } catch (e) {
    if (!(e instanceof GhError)) throw e;
    console.log(`himmelctl: whether GitHub waits for your checks could not be read (${e.message}). Later: himmelctl main-rule`);
  }
}

function line(cwd = process.cwd()) {
  if (!githubProject(cwd)) return null;
  try {
    const repo = understood(() => repository(cwd));
    const { required, ours } = understood(() => rulesThere(repo));
    return { required, ours, page: settingsPage(repo.name) };
  } catch (e) {
    if (!(e instanceof GhError)) throw e;
    return null;
  }
}

module.exports = { NAME, run, offer, line };
