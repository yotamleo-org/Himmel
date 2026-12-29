import type { Command } from 'commander';
import { request } from '../client.js';
import { adfToPlainText } from '../adf-render.js';
import type { ADFDocument } from '../adf-render.js';

export interface JiraCommentEntry {
  id: string;
  author?: { displayName: string };
  created: string;
  body: ADFDocument | null;
}

interface JiraCommentResp {
  comments: JiraCommentEntry[];
  total?: number;
}

const PAGE_MAX = 100;

async function readCommentPages(key: string, req: typeof request) {
  const all: JiraCommentEntry[] = [];
  let pages = 0;
  for (;;) {
    const page = await req<JiraCommentResp>(
      'GET',
      `/issue/${key}/comment?startAt=${all.length}&maxResults=${PAGE_MAX}`,
    );
    const got = page.comments ?? [];
    if (got.length === 0) break;
    pages++;
    all.push(...got);
    if (typeof page.total !== 'number' || all.length >= page.total) break;
  }
  return { comments: all, pages };
}

export async function fetchAllComments(key: string, req: typeof request): Promise<JiraCommentEntry[]> {
  const first = await readCommentPages(key, req);
  if (first.pages < 2) return first.comments;

  const { comments } = await readCommentPages(key, req);
  if (comments.length !== first.comments.length || comments.some((c, i) => c.id !== first.comments[i].id)) {
    throw new Error(`Comments changed while reading ${key}. Please retry.`);
  }
  return comments;
}

export function selectComments(comments: JiraCommentEntry[], last?: string): JiraCommentEntry[] {
  const sorted = [...comments].sort((a, b) => a.created.localeCompare(b.created));
  if (last === undefined) return sorted;
  const n = Number.parseInt(last, 10);
  if (!Number.isFinite(n) || n <= 0) return sorted;
  return sorted.slice(-n);
}

export function formatComments(comments: JiraCommentEntry[]): string {
  if (comments.length === 0) return 'No comments on this issue.';
  return comments
    .map((c) => `${c.author?.displayName ?? 'unknown'}\t${c.created}\n${adfToPlainText(c.body)}`)
    .join('\n\n');
}

/** One JSON array of id, created, author and body text: what a script needs to name a comment (the text output carries no id). */
export function commentsJson(comments: JiraCommentEntry[]): string {
  return JSON.stringify(
    comments.map((c) => ({ id: c.id, created: c.created, author: c.author?.displayName ?? 'unknown', body: adfToPlainText(c.body) })),
  );
}

export function registerComments(program: Command): void {
  program
    .command('comments <key>')
    .description('List comments on a Jira issue, oldest first (author, time, body as plain text)')
    .option('--last <n>', 'Only show the N most recent comments (still oldest-first)')
    .option('--json', 'Print one JSON array of {id, created, author, body} instead of the text lines')
    .action(async (key: string, options: { last?: string; json?: boolean }) => {
      const comments = selectComments(await fetchAllComments(key, request), options.last);
      console.log(options.json ? commentsJson(comments) : formatComments(comments));
    });
}
