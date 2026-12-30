// The lists behind the writer-table test, and the question a builder asks before a commit.
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { FIX_VERSION_TOKEN, WRITER_TABLE, versionWriteSites } from './version-writes.js';

export const READ_ONLY = [
  'scripts/hooks/block-backend-tier.sh',
  'scripts/jira/src/commands/move.ts',
  'scripts/jira/src/release/arrive.ts',
  'scripts/jira/src/release/decision-apply.ts',
  'scripts/jira/src/release/door.ts',
  'scripts/jira/src/release/lines.ts',
  'scripts/jira/src/release/stranded.ts',
  'scripts/jira/src/mcp.ts',
  'scripts/config-ui/' + 'roadmap.ts',
  'scripts/evidence/drivers/' + 'himmel/13286.sh',
  'scripts/evidence/drivers/' + 'himmel/13910.sh',
  'scripts/evidence/drivers/' + 'himmel/5214.sh',
  'scripts/handover/chief-kit/board.mjs',
  'scripts/handover/chief/' + 'chief.sh',
  'scripts/handover/chief-kit/chain-add.sh',
  'scripts/handover/chief-kit/chain-render.py',
  'scripts/handover/chief-kit/chain-state.mjs',
  'scripts/handover/chief-kit/core-check-batch-cases/suite.sh',
  'scripts/handover/chief-kit/fill_order.py',
  'scripts/handover/chief-kit/intake-backfill.sh',
  'scripts/handover/chief-kit/next-dispatchable.sh',
  'scripts/handover/chief-kit/priority-prune.sh',
  'scripts/handover/chief-kit/readiness.sh',
  'scripts/handover/chief-kit/stuck-scan.sh',
  'scripts/handover/chief-kit/tick.sh',
  'scripts/handover/chief-kit/tracker.py',
  'scripts/handover/chief-kit/version-counts-check.sh',
  'scripts/handover/chief-kit/version-status-audit.sh',
  'scripts/handover/chief-kit/worker-jira-status.sh',
  'scripts/hooks/block-jira-compound-write.sh',
  'scripts/jira/src/commands/get.ts',
  'scripts/jira/src/commands/intake-gate.ts',
  'scripts/jira/src/commands/link.ts',
  'scripts/jira/src/commands/mirror.ts',
  'scripts/jira/src/commands/roadmap.ts',
  'scripts/jira/src/release/engine-core.ts',
  'scripts/jira/src/release/engine.ts',
  'scripts/jira/src/release/go-answer.ts',
  'scripts/jira/src/release/leaks.ts',
  'scripts/jira/src/release/operator-acts.ts',
  'scripts/jira/src/release/reducer.ts',
  'scripts/jira/src/release/release-state.ts',
  'scripts/jira/src/release/repair-run.ts',
  'scripts/jira/src/release/request-queue.ts',
  'scripts/jira/src/release/rm-run.ts',
  'scripts/jira/src/release/rule-apply.ts',
  'scripts/jira/src/release/types.ts',
  'scripts/jira/src/release/version-write-lists.ts',
  'scripts/jira/src/release/version-writes.ts',
  'scripts/lib/tracker.mjs',
];

export const NOT_SOURCE = /(\.test\.|\/test-|\.md$|\.patch$|\/fixtures\/|\/tests\/)/;

export const READ_CALLS: Record<string, string[]> = {
  'scripts/jira/src/backlog.ts': [
    "const read = () => request<{ fields: { status: { name: string; statusCategory?: { key: string } }; labels: string[]; fixVersions: unknown[] } }>(",
    "'GET', `/issue/${key}?fields=status,labels,fixVersions`,",
    "const backlog = !fields.fixVersions.length && (placement === 'filing' || placement === 'Backlog' || (placement === 'repair' && waiting));",
    "if (placement === 'filing' && fields.fixVersions.length) throw new Error(`${key} already versioned`);",
    "Boolean(fresh.fixVersions.length) !== Boolean(expected.fixVersions.length)) {",
    "if (current.fixVersions.length && current.status.name.toLowerCase() === 'backlog') {",
  ],
  'scripts/handover/chief-kit/readiness-tools.mjs': [
    "if (!Array.isArray(f.fixVersions) || f.fixVersions.some((v) => typeof v?.name !== 'string')) return null;",
    'fixVersions: f.fixVersions.map((v) => v.name).filter(Boolean),',
    "issue.issue_sha256 = createHash('sha256').update(JSON.stringify([issue.key, issue.summary, issue.status, issue.type, issue.labels, issue.fixVersions, issue.description_sha256])).digest('hex');",
    "const authoritative = ['key', 'status', 'type', 'labels', 'fixVersions', 'description_sha256', 'issue_sha256'];",
  ],
};

const TOKEN = FIX_VERSION_TOKEN;

export const tokenLines = (text: string): string[] => text.split('\n').map((l) => l.trim()).filter((l) => TOKEN.test(l));

const scrutinised = (text: string): boolean => TOKEN.test(text) || versionWriteSites(text).length > 0;

const namedExempt = (path: string, text: string): boolean => {
  const named = READ_CALLS[path];
  return named !== undefined && tokenLines(text).every((l) => named.includes(l)) && versionWriteSites(text).length === 0;
};

const madeUpTicket = (path: string, text: string): boolean =>
  /^scripts\/evidence\/drivers\/himmel\//.test(path) && !scrutinised(text.replace(/\\nfixVersions: \[\\*"[^"\\]*\\*"\]\\n/g, ''));

export const unclassified = (files: Record<string, string>): string[] => Object.entries(files)
  .filter(([f, text]) => scrutinised(text) && !WRITER_TABLE.some((w) => w.site === f) && !READ_ONLY.includes(f) && !namedExempt(f, text) && !madeUpTicket(f, text))
  .map(([f]) => f).sort();

if (process.argv[2] === '--list-new-files' && process.argv[1] === fileURLToPath(import.meta.url)) {
  const dir = process.argv[3];
  if (!dir) process.exit(2);
  const found: Array<[string, 'writer' | 'reader']> = [];
  for (const file of readFileSync(0, 'utf8').split('\n')) {
    if (!file.startsWith('scripts/') || NOT_SOURCE.test(file)) continue;
    const text = readFileSync(join(dir, file), 'utf8');
    if (text.includes('\0') || !unclassified({ [file]: text }).length) continue;
    found.push([file, versionWriteSites(text).length ? 'writer' : 'reader']);
  }
  console.log(JSON.stringify(found));
}
