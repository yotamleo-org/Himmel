#!/usr/bin/env node
// CLI: coderabbit-count.mjs [--since <ISO>] [--until <ISO>]; counts the local CodeRabbit rows of this repo per head; exit 0, 64 usage.
import { readFileSync, realpathSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { gitClean } from '../lanes/git-clean.mjs';

const NEAR = 3;

function git(repo, args) {
  try {
    return gitClean(['-C', repo, ...args], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, stdio: ['ignore', 'pipe', 'ignore'] });
  } catch {
    return null;
  }
}

function changedNear(repo, from, to, finding) {
  const diff = git(repo, ['diff', '--unified=0', '--no-renames', from, to, '--', `:(top,literal)${finding.file}`]);
  if (diff === null) return false;
  return [...diff.matchAll(/^@@ -(\d+)(?:,(\d+))? /gm)].some((m) => {
    const start = Number(m[1]);
    const end = start + Math.max(Number(m[2] ?? 1), 1) - 1;
    return finding.line >= start - NEAR && finding.line <= end + NEAR;
  });
}

function laterHead(repo, review, rows) {
  if (!review.branch) return null;
  const tip = git(repo, ['rev-parse', '-q', '--verify', `refs/heads/${review.branch}^{commit}`])?.trim();
  const head = tip || rows.filter((x) => x.branch === review.branch && x.head && Date.parse(x.ts) > Date.parse(review.ts))
    .sort((a, b) => Date.parse(a.ts) - Date.parse(b.ts)).at(-1)?.head;
  if (!head || head.startsWith(review.head.slice(0, 7))) return null;
  return git(repo, ['cat-file', '-e', `${head}^{commit}`]) === null ? null : head;
}

export function countReviews({ repo, reviews, ledger = [], since = '', until = '' }) {
  const from = since ? Date.parse(since) : -Infinity;
  const to = until ? Date.parse(until) : Infinity;
  const inWindow = (r) => r.head && Date.parse(r.ts) >= from && Date.parse(r.ts) < to;
  const heads = new Map();
  const weight = { started: 0, 'not-run': 1, reviewed: 2 };
  for (const r of reviews.filter(inWindow)) {
    const had = heads.get(r.head);
    if (!had || weight[r.status] >= weight[had.status]) heads.set(r.head, r);
  }
  const out = { heads: heads.size, reviewed: 0, notRun: {}, noRow: 0, findings: 0, ranks: {}, followed: 0, acted: 0 };
  const short = new Set([...heads.keys()].map((h) => h.slice(0, 7)));
  out.noRow = new Set(ledger.filter(inWindow).map((r) => r.head.slice(0, 7)).filter((h) => !short.has(h))).size;
  const all = [...reviews, ...ledger];
  for (const r of heads.values()) {
    if (r.status !== 'reviewed') {
      const why = r.status === 'not-run' ? r.reason : 'interrupted';
      out.notRun[why] = (out.notRun[why] ?? 0) + 1;
      continue;
    }
    out.reviewed += 1;
    const later = laterHead(repo, r, all);
    for (const finding of r.findings) {
      out.findings += 1;
      out.ranks[finding.rank] = (out.ranks[finding.rank] ?? 0) + 1;
      if (!later || !finding.file || !finding.line) continue;
      out.followed += 1;
      if (changedNear(repo, r.head, later, finding)) out.acted += 1;
    }
  }
  return out;
}

function readRows(file) {
  let text = '';
  try {
    text = readFileSync(file, 'utf8');
  } catch (e) {
    if (e.code !== 'ENOENT') throw e;
  }
  return text.split('\n').flatMap((line) => {
    try { return [JSON.parse(line)]; } catch { return []; }
  });
}

const list = (counts) => Object.entries(counts).map(([k, v]) => `${k} ${v}`).join(', ') || 'none';

export function report(c) {
  const rate = c.reviewed ? (c.findings / c.reviewed).toFixed(1) : '-';
  const share = c.followed ? `${Math.round((100 * c.acted) / c.followed)} % (${c.acted} of ${c.followed} with a later commit)` : '-';
  return [
    '=== CodeRabbit local reviews, per head ===',
    `heads with a row: ${c.heads}; reviewed: ${c.reviewed}; not run: ${list(c.notRun)}`,
    `heads another reviewer saw with no CodeRabbit row: ${c.noRow}`,
    `findings per review: ${rate} (${list(c.ranks)})`,
    `named line changed by a later commit: ${share}`,
  ].join('\n');
}

export function main(argv) {
  const window = {};
  for (let i = 0; i < argv.length; i += 2) {
    if (!['--since', '--until'].includes(argv[i]) || Number.isNaN(Date.parse(argv[i + 1]))) {
      process.stderr.write('usage: coderabbit-count.mjs [--since <ISO>] [--until <ISO>]\n');
      process.exit(64);
    }
    window[argv[i].slice(2)] = argv[i + 1];
  }
  const common = git(process.cwd(), ['rev-parse', '--git-common-dir']);
  if (common === null) return;
  const dir = resolve(common.trim());
  const reviews = readRows(join(dir, 'cr-coderabbit-reviews.jsonl'));
  const ledger = readRows(process.env.CR_LEDGER || join(dir, 'cr-critic-scores.jsonl')).filter((r) => ['avail', 'score'].includes(r.kind));
  if (!reviews.length && !ledger.length) return;
  process.stdout.write(`\n${report(countReviews({ repo: process.cwd(), reviews, ledger, ...window }))}\n`);
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) main(process.argv.slice(2));
