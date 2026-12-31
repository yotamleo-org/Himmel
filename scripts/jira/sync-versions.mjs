#!/usr/bin/env node
// scripts/jira/sync-versions.mjs — mirror GitHub release tags into Jira project versions and ticket fixVersions.

import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { isMain } from '../lib/is-main.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const BUF = 256 * 1024 * 1024;
const V1_VERSION = 'v1.0.0';
const V1_DESCRIPTION = 'Linux GA; scope = the v1 milestone tickets';

const HELP_TEXT = `sync-versions.mjs — mirror GitHub release tags into Jira fixVersions.

WARNING: With --apply, creates/releases Jira versions and adds fixVersions to
tickets via the Jira CLI. Default mode is --dry-run (reads GitHub, local git,
and Jira; writes nothing). Refuses --apply on a shallow clone or when local git
lacks any release tag.

Usage:
  node scripts/jira/sync-versions.mjs [--apply | --dry-run] [--project <KEY>]
    [--repo <owner/name>] [--jira-cli <path>] [--v1-keys <file>]

Options:
  --dry-run           Plan only; write nothing to Jira (default)
  --apply             Create/release missing tag versions and add fixVersions
  --project <KEY>     Jira project key (default: $JIRA_PROJECT_KEY; required)
  --repo <owner/name> GitHub repo (default: current checkout's gh repo; must
                      match this checkout)
  --jira-cli <path>   Path to compiled Jira CLI (default: scripts/jira/dist/index.js)
  --v1-keys <file>    File of Jira keys (one per line, # comments and blanks
                      skipped) to also tag with the unreleased version V1_VERSION names (add-only)
  -h, --help          Show this help and exit 0

Behaviour:
  - Published GitHub releases become released Jira versions (drafts are skipped
    for version creation, though merged PRs map to the earliest tag containing
    their merge commit, including hidden draft release tags).
  - Idempotent: never re-creates existing versions, leaves released versions
    untouched (marks unreleased tag versions released with the GitHub publish
    date, overwriting any existing release date), and never re-adds an existing
    fixVersion or removes hand-made versions.

Environment:
  JIRA_PROJECT_KEY    Default Jira project key when --project is omitted

Exit codes:
  0  plan printed (dry-run) or all Jira writes succeeded (apply)
  1  usage error, missing project/tags, shallow clone under --apply, or any
     Jira/GitHub/git failure
`;

export function parseArgs(argv) {
  const opts = {
    apply: false,
    project: process.env.JIRA_PROJECT_KEY,
    repo: null,
    jiraCli: join(HERE, 'dist', 'index.js'),
    v1KeysFile: null,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '-h' || a === '--help') {
      process.stdout.write(HELP_TEXT);
      process.exit(0);
    }
    const value = (name) => {
      const v = argv[++i];
      if (v === undefined || v.startsWith('--')) {
        process.stderr.write(`sync-versions: ${name} requires a value\n`);
        process.exit(1);
      }
      return v;
    };
    if (a === '--apply') opts.apply = true;
    else if (a === '--dry-run') opts.apply = false;
    else if (a === '--project') opts.project = value('--project');
    else if (a === '--repo') opts.repo = value('--repo');
    else if (a === '--jira-cli') opts.jiraCli = value('--jira-cli');
    else if (a === '--v1-keys') opts.v1KeysFile = value('--v1-keys');
    else {
      process.stderr.write(`sync-versions: unknown argument "${a}"\n`);
      process.exit(1);
    }
  }
  if (!opts.project) {
    process.stderr.write('sync-versions: --project or JIRA_PROJECT_KEY is required\n');
    process.exit(1);
  }
  return opts;
}

export function extractKeys(title, project) {
  const seen = new Set();
  const literal = project.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  for (const m of title.matchAll(new RegExp(`\\[(${literal}-\\d+)\\]`, 'g'))) seen.add(m[1]);
  return [...seen];
}

export function parseKeyFile(text) {
  const keys = [];
  for (const raw of text.split('\n')) {
    const line = raw.trim();
    if (!line || line.startsWith('#')) continue;
    if (!/^[A-Z][A-Z0-9]*-\d+$/.test(line)) throw new Error(`"${line}" is not a Jira key`);
    if (!keys.includes(line)) keys.push(line);
  }
  return keys;
}

const isPre = (release) => release.isPrerelease || release.tagName.includes('-');

export function versionSpec(release) {
  const pre = isPre(release);
  const kind = pre ? 'pre-release' : 'release';
  const title = !pre && release.name && release.name !== release.tagName
    ? ` - ${release.name.replace(/^v[\w.-]+\s+[—-]\s+/, '')}`
    : '';
  return {
    name: release.tagName,
    released: true,
    releaseDate: release.publishedAt.slice(0, 10),
    description: `GitHub ${kind} ${release.tagName}${title}`,
  };
}

export function assignFirstTags(tagOrder, reachByTag) {
  const first = new Map();
  for (const tag of tagOrder) {
    const reach = reachByTag.get(tag);
    if (!reach) continue;
    for (const sha of reach) if (!first.has(sha)) first.set(sha, tag);
  }
  return first;
}

export function planSync({ project, releases, prs, shaToTag, jiraVersions, jiraKeys, carriers, v1 }) {
  const published = releases
    .filter((r) => !r.isDraft && r.publishedAt)
    .sort((a, b) => a.publishedAt.localeCompare(b.publishedAt));
  const existing = new Map(jiraVersions.map((v) => [v.name, v]));

  const createVersions = [];
  const releaseVersions = [];
  let versionsUnchanged = 0;
  for (const r of published) {
    const spec = versionSpec(r);
    const have = existing.get(spec.name);
    if (!have) createVersions.push(spec);
    else if (spec.released && !have.released) {
      releaseVersions.push({ name: spec.name, releaseDate: spec.releaseDate });
    } else versionsUnchanged++;
  }

  const addFix = [];
  const unknown = new Map();
  const seenPair = new Set();
  let prsTagged = 0;
  let prsUntagged = 0;
  let fixAlready = 0;
  for (const pr of prs) {
    const tag = shaToTag.get(pr.sha);
    if (tag) prsTagged++;
    else prsUntagged++;
    for (const key of extractKeys(pr.title, project)) {
      if (!jiraKeys.has(key)) {
        if (!unknown.has(key)) unknown.set(key, []);
        unknown.get(key).push(pr.number);
        continue;
      }
      if (!tag) continue;
      const pair = `${key}|${tag}`;
      if (seenPair.has(pair)) continue;
      seenPair.add(pair);
      if (carriers.get(tag)?.has(key)) fixAlready++;
      else addFix.push({ key, version: tag });
    }
  }

  if (v1) {
    if (!existing.has(v1.version) && !createVersions.some((c) => c.name === v1.version)) {
      createVersions.push({ name: v1.version, released: false, description: v1.description });
    }
    for (const key of v1.keys) {
      if (!jiraKeys.has(key)) {
        if (!unknown.has(key)) unknown.set(key, []);
        continue;
      }
      const pair = `${key}|${v1.version}`;
      if (seenPair.has(pair)) continue;
      seenPair.add(pair);
      if (carriers.get(v1.version)?.has(key)) fixAlready++;
      else addFix.push({ key, version: v1.version });
    }
  }

  return {
    createVersions,
    releaseVersions,
    addFix,
    unknownKeys: [...unknown].map(([key, nums]) => ({ key, prs: nums })),
    counts: {
      versionsCreate: createVersions.length,
      versionsRelease: releaseVersions.length,
      versionsUnchanged,
      fixAdd: addFix.length,
      fixAlready,
      prsMerged: prs.length,
      prsTagged,
      prsUntagged,
    },
  };
}

export async function runSync(opts, deps) {
  const shallow = deps.isShallow ? await deps.isShallow() : false;
  if (opts.apply && shallow) {
    throw new Error(
      'refusing --apply: this checkout is a shallow clone (git rev-parse --is-shallow-repository) — tag ancestry may be incomplete; run `git fetch --unshallow` first',
    );
  }

  const releases = await deps.loadReleases();
  const prs = await deps.loadPrs();
  const tagOrder = releases
    .map((r) => ({ tag: r.tagName, pre: isPre(r), at: r.isDraft ? r.createdAt : r.publishedAt }))
    .filter((r) => r.at)
    .sort((a, b) => a.at.localeCompare(b.at) || Number(b.pre) - Number(a.pre))
    .map((r) => r.tag);

  const reachByTag = new Map();
  const missingTags = [];
  for (const tag of tagOrder) {
    const r = await deps.reach(tag);
    if (r) reachByTag.set(tag, r);
    else missingTags.push(tag);
  }
  if (opts.apply && missingTags.length) {
    throw new Error(
      `tags not in the local clone (run \`git fetch --tags\`): ${missingTags.join(', ')} — refusing to write`,
    );
  }

  const jiraVersions = await deps.jira.versions();
  const jiraKeys = await deps.jira.keys();
  const carriers = new Map();
  for (const v of jiraVersions) {
    if (tagOrder.includes(v.name) || v.name === V1_VERSION) {
      carriers.set(v.name, await deps.jira.carriers(v.name));
    }
  }

  const plan = planSync({
    project: opts.project,
    releases,
    prs,
    shaToTag: assignFirstTags(tagOrder, reachByTag),
    jiraVersions,
    jiraKeys,
    carriers,
    v1: opts.v1Keys
      ? { version: V1_VERSION, description: V1_DESCRIPTION, keys: opts.v1Keys }
      : undefined,
  });

  const failed = [];
  if (opts.apply) {
    const broken = new Set();
    const attempt = async (label, fn) => {
      try {
        await fn();
        return true;
      } catch (e) {
        failed.push(`${label}: ${e.message}`);
        return false;
      }
    };
    for (const spec of plan.createVersions) {
      if (!(await attempt(`version-create ${spec.name}`, () => deps.jira.createVersion(spec)))) {
        broken.add(spec.name);
      }
    }
    for (const r of plan.releaseVersions) {
      await attempt(`version-release ${r.name}`, () => deps.jira.releaseVersion(r.name, r.releaseDate));
    }
    for (const a of plan.addFix) {
      if (broken.has(a.version)) continue;
      await attempt(`fix-version ${a.key} +${a.version}`, () => deps.jira.fixVersion(a.key, a.version));
    }
  }

  return { ...plan, missingTags, failed, applied: Boolean(opts.apply), shallow };
}

export function formatReport(r) {
  const c = r.counts;
  const lines = [
    `mode: ${r.applied ? 'APPLY' : 'DRY-RUN (no Jira writes)'}`,
    `versions: create=${c.versionsCreate} release=${c.versionsRelease} unchanged=${c.versionsUnchanged}`,
    ...r.createVersions.map((v) => `  create ${v.name}\t${v.releaseDate ?? '-'}\t${v.description}`),
    ...r.releaseVersions.map((v) => `  release ${v.name}\t${v.releaseDate}`),
    `prs: merged=${c.prsMerged} tagged=${c.prsTagged} untagged=${c.prsUntagged}`,
    `fixVersion: add=${c.fixAdd} already=${c.fixAlready}`,
    ...r.addFix.map((a) => `  add ${a.key}\t${a.version}`),
    `keys cited by PRs but not in Jira: ${r.unknownKeys.length}`,
    ...r.unknownKeys.map((u) => `  ${u.key}\t${u.prs.length ? `PR ${u.prs.map((n) => `#${n}`).join(',')}` : 'v1-keys file'}`),
  ];
  if (r.missingTags.length) {
    lines.push(`tags not in the local clone (run \`git fetch --tags\`): ${r.missingTags.join(', ')}`);
  }
  if (r.shallow) {
    lines.push('warning: this checkout is a shallow clone — tag ancestry may be incomplete (git fetch --unshallow before --apply)');
  }
  if (r.failed.length) {
    lines.push(`FAILED: ${r.failed.length}`, ...r.failed.map((f) => `  ${f}`));
  }
  return lines.join('\n');
}

function sh(cmd, args, env) {
  return execFileSync(cmd, args, { encoding: 'utf8', maxBuffer: BUF, ...(env ? { env: { ...process.env, ...env } } : {}) });
}

export function checkNotTruncated(rows, limit, what) {
  if (rows.length >= limit) {
    throw new Error(`${what}: got ${rows.length} rows, the --limit of ${limit} — the list may be truncated; raise the limit`);
  }
  return rows;
}

function defaultRepo() {
  return execFileSync('gh', ['repo', 'view', '--json', 'nameWithOwner', '-q', '.nameWithOwner'], {
    encoding: 'utf8',
    cwd: HERE,
  }).trim();
}

const RELEASE_LIMIT = 1000;
const PR_LIMIT = 5000;

function loadReleases(repo) {
  return checkNotTruncated(
    JSON.parse(
      sh('gh', [
        'release', 'list', '--repo', repo, '--limit', String(RELEASE_LIMIT),
        '--json', 'tagName,name,isPrerelease,isDraft,publishedAt,createdAt',
      ]),
    ),
    RELEASE_LIMIT,
    'gh release list',
  );
}

function loadPrs(repo) {
  const rows = checkNotTruncated(
    JSON.parse(
      sh('gh', [
        'pr', 'list', '--repo', repo, '--state', 'merged', '--limit', String(PR_LIMIT),
        '--json', 'number,title,mergeCommit',
      ]),
    ),
    PR_LIMIT,
    'gh pr list',
  );
  return rows.map((p) => ({ number: p.number, title: p.title, sha: p.mergeCommit?.oid }));
}

function gitReach(tag) {
  try {
    sh('git', ['-C', HERE, 'rev-parse', '-q', '--verify', `refs/tags/${tag}^{commit}`]);
  } catch {
    return null;
  }
  return new Set(sh('git', ['-C', HERE, 'rev-list', `refs/tags/${tag}`]).split('\n').filter(Boolean));
}

export function isShallowClone(dir) {
  return sh('git', ['-C', dir, 'rev-parse', '--is-shallow-repository']).trim() === 'true';
}

export function makeJira(cli, project) {
  const run = (args, env) => sh('node', [cli, ...args], env);
  const lines = (out) => out.split('\n').filter(Boolean);
  const keysOf = (jql) =>
    new Set(lines(run(['list', '--jql', jql, '--limit', '50000'])).map((l) => l.split('\t')[0]));
  return {
    versions: async () =>
      lines(run(['versions', '--project', project])).map((l) => {
        const [name, released, releaseDate] = l.split('\t');
        return { name, released: released === 'true', releaseDate: releaseDate || undefined };
      }),
    keys: async () => keysOf(`project = ${project}`),
    carriers: async (name) => keysOf(`project = ${project} AND fixVersion = "${name}"`),
    createVersion: async (s) => {
      run([
        'version-create', s.name, '--project', project,
        '--description', s.description,
        ...(s.releaseDate ? ['--release-date', s.releaseDate] : []),
        ...(s.released ? ['--released'] : []),
      ]);
    },
    releaseVersion: async (name, date) => {
      run(['version-release', name, '--project', project, '--date', date]);
    },
    fixVersion: async (key, name) => {
      run(['fix-version', key, '--add', name], { HIMMEL_VERSION_WRITER: 'sync-versions' });
    },
  };
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (opts.v1KeysFile) opts.v1Keys = parseKeyFile(readFileSync(opts.v1KeysFile, 'utf8'));
  const localRepo = defaultRepo();
  const repo = opts.repo ?? localRepo;
  if (repo.toLowerCase() !== localRepo.toLowerCase()) {
    throw new Error(`--repo ${repo} is not this checkout's repo (${localRepo}); run the sync from a clone of ${repo}`);
  }
  const report = await runSync(opts, {
    loadReleases: async () => loadReleases(repo),
    loadPrs: async () => loadPrs(repo),
    reach: async (tag) => gitReach(tag),
    isShallow: async () => isShallowClone(HERE),
    jira: makeJira(opts.jiraCli, opts.project),
  });
  console.log(formatReport(report));
  if (report.failed.length) process.exit(1);
}

if (isMain(import.meta.url)) {
  main().catch((e) => {
    console.error(`sync-versions: ${e.message}`);
    process.exit(1);
  });
}
