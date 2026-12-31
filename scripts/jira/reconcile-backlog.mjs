#!/usr/bin/env node
// scripts/jira/reconcile-backlog.mjs — classify open Jira tickets against merged commits and optionally comment/transition them.

import { execFileSync } from 'node:child_process';
import { readFileSync, existsSync, mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { isMain } from '../lib/is-main.mjs';
import { classifyTicket, findMatches, applyDisposition, buildEvidenceComment } from './reconcile-lib.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));

const HELP_TEXT = `reconcile-backlog.mjs — classify open Jira tickets against merged commits
using deterministic rules in reconcile-lib.mjs (no model calls).

WARNING: With --apply, posts comments and transitions tickets in Jira via the
Jira CLI. Default is --dry-run (prints one JSON line per selected ticket plus a
summary line whose total counts the whole fetched backlog; writes nothing).
--apply requires ALL three safety flags: --hygiene-doc, --max-close, and --only.

Usage:
  node scripts/jira/reconcile-backlog.mjs [--apply | --dry-run] [--project <KEY>]
    [--limit <N>] [--config <path>] [--hygiene-doc <path>] [--commits-file <path>]
    [--jira-cli <path>] [--only KEY1,KEY2,...] [--max-close <N>]

Options:
  --dry-run             Classify and print JSON lines without writing (default)
  --apply               Comment and transition matched tickets in Jira
                        (requires --hygiene-doc, --max-close, and --only)
  --project <KEY>       Jira project key (default: $JIRA_PROJECT_KEY; required)
  --limit <N>           Max open issues to fetch (default: 2000)
  --config <path>       Config JSON (default: scripts/jira/reconcile-config.json)
  --hygiene-doc <path>  Markdown table of adjudicated tickets to leave alone
                        (required with --apply; pass /dev/null if none applies)
  --commits-file <path> TSV commit list (date<TAB>subject); default falls back
                        to local \`git log --first-parent main\` (or HEAD if main
                        is missing)
  --jira-cli <path>     Compiled Jira CLI path (default: scripts/jira/dist/index.js)
  --only K1,K2,...      Comma-separated ticket keys to process (required with --apply)
  --max-close <N>       Non-negative cap on CLOSE transitions (required with --apply)
  -h, --help            Show this help and exit 0

Environment:
  JIRA_PROJECT_KEY      Default Jira project key when --project is omitted

Exit codes:
  0  completed with zero failed ticket updates
  1  usage error, missing required flag/file, or one or more apply failures
`;

export function parseArgs(argv) {
  const opts = {
    apply: false,
    project: process.env.JIRA_PROJECT_KEY,
    limit: '2000',
    config: join(HERE, 'reconcile-config.json'),
    hygieneDoc: null,
    commitsFile: null,
    jiraCli: join(HERE, 'dist', 'index.js'),
    only: null,
    maxClose: null,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '-h' || a === '--help') {
      process.stdout.write(HELP_TEXT);
      process.exit(0);
    }
    if (a === '--apply') opts.apply = true;
    else if (a === '--dry-run') opts.apply = false;
    else if (a === '--project') opts.project = argv[++i];
    else if (a === '--limit') opts.limit = argv[++i];
    else if (a === '--config') opts.config = argv[++i];
    else if (a === '--hygiene-doc') opts.hygieneDoc = argv[++i];
    else if (a === '--commits-file') opts.commitsFile = argv[++i];
    else if (a === '--jira-cli') opts.jiraCli = argv[++i];
    else if (a === '--only') opts.only = new Set(argv[++i].split(',').map((s) => s.trim()));
    else if (a === '--max-close') opts.maxClose = Number(argv[++i]);
    else {
      process.stderr.write(`reconcile-backlog: unknown argument "${a}"\n`);
      process.exit(1);
    }
  }
  if (!opts.project) {
    process.stderr.write('reconcile-backlog: --project or JIRA_PROJECT_KEY is required\n');
    process.exit(1);
  }
  return opts;
}

export function loadConfig(path) {
  if (!existsSync(path)) return {};
  return JSON.parse(readFileSync(path, 'utf8'));
}

export function loadHygieneKeys(path) {
  if (!path) return new Set();
  if (!existsSync(path)) {
    process.stderr.write(`reconcile-backlog: --hygiene-doc path not found: ${path}\n`);
    process.exit(1);
  }
  const text = readFileSync(path, 'utf8');
  const keys = new Set();
  for (const m of text.matchAll(/^\|\s*([A-Za-z]+-\d+)\s*\|/gm)) keys.add(m[1]);
  return keys;
}

export function loadCommits(commitsFile) {
  if (commitsFile) {
    const lines = readFileSync(commitsFile, 'utf8').split('\n').filter(Boolean);
    return lines.map((line) => {
      const [date, ...rest] = line.split('\t');
      return { sha: null, date, subject: rest.join('\t'), body: '' };
    });
  }
  process.stderr.write(
    'reconcile-backlog: no --commits-file given; falling back to `git log` on this repo only ' +
      '(archived private history, if any, will not be searched).\n',
  );
  let ref = 'main';
  try {
    execFileSync('git', ['-C', HERE, 'rev-parse', '-q', '--verify', 'main'], { stdio: 'ignore' });
  } catch {
    ref = 'HEAD';
  }
  const out = execFileSync(
    'git',
    ['-C', HERE, 'log', '--first-parent', ref, '--format=%H%x09%ad%x09%s', '--date=short'],
    { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 },
  );
  return out
    .split('\n')
    .filter(Boolean)
    .map((line) => {
      const [sha, date, ...rest] = line.split('\t');
      return { sha, date, subject: rest.join('\t'), body: '' };
    });
}

async function loadBacklog({ jiraCli, project, limit }) {
  const distDir = dirname(jiraCli);
  const { searchAllIssues } = await import(pathToFileURL(join(distDir, 'commands', 'list.js')).href);
  const { request } = await import(pathToFileURL(join(distDir, 'client.js')).href);
  const jql = `project=${project} AND statusCategory != Done ORDER BY created ASC`;
  const issues = await searchAllIssues(jql, limit, request);
  return issues.map((issue) => ({
    key: issue.key,
    issueType: issue.fields.issuetype.name,
    status: issue.fields.status.name,
  }));
}

async function loadCommentBodies({ jiraCli, key }) {
  const distDir = dirname(jiraCli);
  const { request } = await import(pathToFileURL(join(distDir, 'client.js')).href);
  const { adfToPlainText } = await import(pathToFileURL(join(distDir, 'adf-render.js')).href);
  const bodies = [];
  let startAt = 0;
  for (;;) {
    const result = await request('GET', `/issue/${key}/comment?startAt=${startAt}&maxResults=100`);
    const comments = result.comments ?? [];
    for (const c of comments) bodies.push(adfToPlainText(c.body) ?? '');
    startAt += comments.length;
    if (comments.length === 0 || startAt >= (result.total ?? startAt)) break;
  }
  return bodies;
}

async function loadDescription({ jiraCli, key }) {
  const distDir = dirname(jiraCli);
  const { request } = await import(pathToFileURL(join(distDir, 'client.js')).href);
  const { adfToPlainText } = await import(pathToFileURL(join(distDir, 'adf-render.js')).href);
  const issue = await request('GET', `/issue/${key}?fields=description`);
  return adfToPlainText(issue.fields?.description) ?? '';
}

function makeJiraClient(jiraCliPath) {
  return {
    async comment(key, body) {
      const tmpDir = mkdtempSync(join(tmpdir(), 'himmel-reconcile-'));
      const tmpFile = join(tmpDir, `${key}-comment.md`);
      writeFileSync(tmpFile, body);
      try {
        execFileSync('node', [jiraCliPath, 'comment', key, '--comment-file', tmpFile], {
          encoding: 'utf8',
        });
      } finally {
        rmSync(tmpDir, { recursive: true, force: true });
      }
    },
    async transition(key, status) {
      execFileSync('node', [jiraCliPath, 'transition', key, status], { encoding: 'utf8' });
    },
  };
}

export async function runReconciliation({
  backlog,
  commits,
  hygieneKeys,
  targetStatus,
  only,
  apply,
  maxClose,
  jiraClient,
  loadCommentBodies,
  loadDescription,
  onRecord = () => {},
}) {
  const counts = { CLOSE: 0, RESCOPE: 0, 'STALE-PREMISE': 0, LEAVE: 0 };
  const records = [];
  const acted = [];
  let failed = 0;
  let closed = 0;

  for (const ticket of backlog) {
    if (only && !only.has(ticket.key)) continue;

    const { subjectCommits, bodyOnlyCommits } = findMatches(commits, ticket.key);

    const hasEvidence = subjectCommits.length > 0 || bodyOnlyCommits.length > 0;
    const commentBodies = hasEvidence ? await loadCommentBodies(ticket.key) : [];
    const description = hasEvidence ? await loadDescription(ticket.key) : '';

    const result = classifyTicket({
      key: ticket.key,
      issueType: ticket.issueType,
      status: ticket.status,
      targetStatus,
      commentBodies,
      hygieneKeys,
      subjectCommits,
      bodyOnlyCommits,
      description,
    });

    counts[result.disposition] = (counts[result.disposition] ?? 0) + 1;

    const record = {
      key: ticket.key,
      issueType: ticket.issueType,
      status: ticket.status,
      disposition: result.disposition,
      reason: result.reason,
      evidence: result.evidence ? { sha: result.evidence.sha, date: result.evidence.date, subject: result.evidence.subject } : null,
    };

    if (result.disposition !== 'LEAVE') {
      acted.push(record);
      if (apply) {
        if (result.disposition === 'CLOSE' && closed >= maxClose) {
          record.applied = 'skipped-max-close';
          process.stderr.write(
            `reconcile-backlog: ${ticket.key} CLOSE skipped — --max-close ${maxClose} already reached\n`,
          );
        } else {
          const commentBody = buildEvidenceComment({ key: ticket.key, ...result });
          try {
            const applied = await applyDisposition({
              key: ticket.key,
              disposition: result.disposition,
              targetStatus,
              commentBody,
              jiraClient,
            });
            record.applied = applied.action;
            if (result.disposition === 'CLOSE' && applied.action === 'commented+transitioned') closed += 1;
          } catch (err) {
            record.applied = 'failed';
            failed += 1;
            process.stderr.write(`reconcile-backlog: ${ticket.key} apply failed: ${err.message}\n`);
          }
        }
      }
    }

    records.push(record);
    onRecord(record);
  }

  return { records, counts, acted, failed, closed };
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (opts.apply && !opts.hygieneDoc) {
    process.stderr.write(
      'reconcile-backlog: --apply requires --hygiene-doc (protects LEFT ALONE tickets the ' +
        'hygiene sweep already adjudicated but never commented on); pass it explicitly, or ' +
        '--hygiene-doc /dev/null if none applies.\n',
    );
    process.exit(1);
  }
  if (opts.apply && (!Number.isInteger(opts.maxClose) || opts.maxClose < 0)) {
    process.stderr.write(
      'reconcile-backlog: --apply requires --max-close N (a non-negative integer safety valve on ' +
        'how many tickets this run may CLOSE); pass a large N to intentionally allow many closes.\n',
    );
    process.exit(1);
  }
  if (opts.apply && (!opts.only || opts.only.size === 0)) {
    process.stderr.write(
      'reconcile-backlog: --apply requires a non-empty --only <key-list> (no writes to a ticket ' +
        'the operator did not explicitly select).\n',
    );
    process.exit(1);
  }
  const config = loadConfig(opts.config);
  const projectConfig = config[opts.project];
  const targetStatus = projectConfig?.targetStatus;

  const hygieneKeys = loadHygieneKeys(opts.hygieneDoc);
  const commits = loadCommits(opts.commitsFile);
  const backlog = await loadBacklog({ jiraCli: opts.jiraCli, project: opts.project, limit: opts.limit });

  const jiraClient = makeJiraClient(opts.jiraCli);

  const { counts, acted, failed, closed } = await runReconciliation({
    backlog,
    commits,
    hygieneKeys,
    targetStatus,
    only: opts.only,
    apply: opts.apply,
    maxClose: opts.maxClose,
    jiraClient,
    loadCommentBodies: (key) => loadCommentBodies({ jiraCli: opts.jiraCli, key }),
    loadDescription: (key) => loadDescription({ jiraCli: opts.jiraCli, key }),
    onRecord: (record) => console.log(JSON.stringify(record)),
  });

  console.log(
    JSON.stringify({
      summary: true,
      mode: opts.apply ? 'apply' : 'dry-run',
      total: backlog.length,
      counts,
      acted: acted.length,
      failed,
      closed,
      maxClose: opts.maxClose,
    }),
  );

  if (failed > 0) process.exitCode = 1;
}

if (isMain(import.meta.url)) {
  main().catch((err) => {
    process.stderr.write(`reconcile-backlog: ${err.stack ?? err.message}\n`);
    process.exit(1);
  });
}
