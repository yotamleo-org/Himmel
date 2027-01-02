import type { Command } from 'commander';
import { request } from '../client.js';
import { browseLine } from '../browse-line.js';
import { formatIssue, formatIssueWithDescription, printJson } from '../output.js';
import type { JiraIssue } from '../types.js';
import { sectorField, sectorOf } from './sector.js';
import { childSubtasks, sliceIdOf } from './slice.js';
import { namesProofTarget, readProofMeta } from '../proof-meta.js';
import { fetchAllComments, formatComments, selectComments } from './comments.js';
import type { JiraCommentEntry } from './comments.js';

type Account = { displayName?: string } | null;

type IssueWithLabels = JiraIssue & {
  changelog?: { total?: number; histories?: Array<{ author?: Account; items: Array<{ field: string }> }> };
  fields: JiraIssue['fields'] & {
    labels?: string[];
    fixVersions?: Array<{ name: string }>;
    priority?: { name: string } | null;
    creator?: Account;
    subtasks?: Array<{ key: string; fields?: { summary?: string; status?: { name?: string }; labels?: string[] } }>;
    comment?: { comments?: JiraCommentEntry[]; total?: number; unavailable?: string };
  };
};

const RECENT_COMMENTS = 10;

type CommentMode = { comments: boolean; allComments: boolean; writers: boolean };

const LINE_BREAK = /\r\n|[\n\r\v\f\x1c-\x1e\x85\u2028\u2029]/;

function commentLines(issue: IssueWithLabels, mode: CommentMode): string[] {
  const all = issue.fields.comment?.comments ?? [];
  const unavailable = issue.fields.comment?.unavailable;
  if (mode.comments && unavailable !== undefined) return [`Comments: unavailable (${unavailable.split(LINE_BREAK).join(' ')})`];
  if (!mode.comments || all.length === 0) return [];
  const total = Math.max(issue.fields.comment?.total ?? 0, all.length);
  const shown = selectComments(all, mode.allComments ? undefined : String(RECENT_COMMENTS));
  const head = shown.length < total ? `Comments: last ${shown.length} of ${total}, oldest first (--all-comments for all)` : `Comments: ${total}, oldest first`;
  return [head, ...formatComments(shown).split(LINE_BREAK).map((l) => `  ${l}`)];
}

/** Everybody who wrote or changed the description. Jira returns the changes newest first, and only the newest ones of a long history. */
function writersLine(issue: IssueWithLabels): string {
  const name = (a?: Account): string => (a?.displayName ?? 'unknown').split(LINE_BREAK).join(' ');
  const histories = issue.changelog?.histories ?? [];
  const changed = histories.filter((h) => h.items.some((i) => i.field === 'description')).map((h) => name(h.author));
  const complete = issue.changelog !== undefined && histories.length >= (issue.changelog.total ?? 0);
  return [
    `Description by: ${name(issue.fields.creator)}`,
    ...(changed.length > 0 ? [`changed by ${[...new Set(changed)].join(', ')}`] : []),
    ...(complete ? [] : ['older changes not read']),
  ].join('; ');
}

function labelsLine(issue: IssueWithLabels): string | undefined {
  const labels = issue.fields.labels;
  if (!labels || labels.length === 0) return undefined;
  return `Labels: ${labels.join(', ')}`;
}

function fixVersionsLine(issue: IssueWithLabels): string | undefined {
  const versions = issue.fields.fixVersions;
  if (!versions || versions.length === 0) return undefined;
  return `Fix versions: ${versions.map((v) => v.name).join(', ')}`;
}

function slicesLines(issue: IssueWithLabels): string[] {
  const subs = issue.fields.subtasks;
  if (!subs || subs.length === 0) return [];
  return [
    `Slices: ${subs.length}`,
    ...subs.map((s) => {
      const id = sliceIdOf(s.fields?.labels);
      return `  ${[s.key, ...(id ? [id] : []), s.fields?.status?.name ?? 'unknown', s.fields?.summary ?? ''].join('\t')}`;
    }),
  ];
}

/** The proof metadata, printed only when the body names it; a bad line is reported, never passed through. */
function proofMetaLines(issue: IssueWithLabels): string[] {
  const meta = readProofMeta(issue.fields.description);
  const bad = meta.invalid.map((l) => `Proof metadata invalid: ${l}`);
  if (meta.needs_model_call === null && meta.invalid.length === 0 && !namesProofTarget(issue.fields.description)) return [];
  return [
    ...(meta.needs_model_call === null ? [] : [`Needs model call: ${meta.needs_model_call ? 'yes' : 'no'}`]),
    `Proof target: ${meta.proof_target}`,
    ...bad,
  ];
}

const BATCH_MARKER = '\x1Ebatch\n';

const MAX_IN_FLIGHT = 4;

type Fetched = { issue: IssueWithLabels } | { error: string };

/** The issue's embedded comment page holds the OLDEST comments; when it is cut short, fetch the ones the output needs. */
async function completeComments(issue: IssueWithLabels, key: string, mode: CommentMode): Promise<void> {
  const embedded = issue.fields.comment;
  const have = embedded?.comments ?? [];
  if (!embedded || typeof embedded.total !== 'number' || embedded.total <= have.length) return;
  try {
    embedded.comments = mode.allComments
      ? await fetchAllComments(key, request)
      : (await request<{ comments?: JiraCommentEntry[] }>(
          'GET',
          `/issue/${key}/comment?orderBy=-created&maxResults=${RECENT_COMMENTS}`,
        )).comments ?? [];
  } catch (err) {
    embedded.comments = [];
    embedded.unavailable = err instanceof Error ? err.message : String(err);
  }
}

async function fetchIssue(key: string, mode: CommentMode): Promise<Fetched> {
  try {
    const issue = await request<IssueWithLabels>(
      'GET',
      `/issue/${key}?fields=summary,status,issuetype,parent,assignee,description,labels,fixVersions,versions,priority,subtasks${mode.comments ? ',comment' : ''}${mode.writers ? ',creator' : ''}${sectorField() ? `,${sectorField()}` : ''}${mode.writers ? '&expand=changelog' : ''}`,
    );
    if (mode.comments) await completeComments(issue, key, mode);
    if ((issue.fields.subtasks?.length ?? 0) > 0) {
      const found = await childSubtasks(key, request).catch(() => []);
      const labels = new Map(found.map((c) => [c.key, c.fields.labels]));
      issue.fields.subtasks = issue.fields.subtasks?.map((s) => ({ ...s, fields: { ...s.fields, labels: labels.get(s.key) ?? s.fields?.labels } }));
    }
    return { issue };
  } catch (err) {
    return { error: err instanceof Error ? err.message : String(err) };
  }
}

function failLine(key: string, error: string): string {
  return `jira: get ${key} failed: ${error}\n`;
}

function fetchPool(keys: string[], mode: CommentMode): { results: Array<Promise<Fetched>>; stop: () => void } {
  let next = 0;
  let stopped = false;
  const resolvers: Array<(f: Fetched) => void> = [];
  const results = keys.map((_, i) => new Promise<Fetched>((resolve) => { resolvers[i] = resolve; }));
  const worker = async (): Promise<void> => {
    for (;;) {
      if (stopped || next >= keys.length) return;
      const i = next++;
      resolvers[i](await fetchIssue(keys[i], mode));
    }
  };
  for (let w = 0; w < Math.min(MAX_IN_FLIGHT, keys.length); w++) void worker();
  return { results, stop: () => { stopped = true; } };
}

function renderIssue(issue: IssueWithLabels, key: string, mode: CommentMode): string[] {
  if (issue.fields.description === undefined) {
    process.stderr.write(
      `jira: get ${key} returned no description field (field perms? try --json to confirm)\n`,
    );
  }
  const [header, ...body] = formatIssueWithDescription(issue).split('\n');
  const lines = [[header, ...(body.length > 0 ? [writersLine(issue), ...body] : [])].join('\n')];
  const ll = labelsLine(issue);
  if (ll) lines.push(ll);
  if (issue.fields.priority) lines.push(`Priority: ${issue.fields.priority.name}`);
  const fvl = fixVersionsLine(issue);
  if (fvl) lines.push(fvl);
  const sector = sectorOf(issue.fields as Record<string, unknown>);
  if (sector) lines.push(`Sector: ${sector}`);
  lines.push(...slicesLines(issue));
  lines.push(...proofMetaLines(issue));
  const browse = browseLine(issue.key ?? key);
  if (browse) lines.push(browse);
  lines.push(...commentLines(issue, mode));
  return lines;
}

export function registerGet(program: Command): void {
  program
    .command('get <key...>')
    .description(
      'Get a Jira issue (with description body by default); several keys print a length-framed batch, stopping at the first failure',
    )
    .option('--json', 'Output raw JSON')
    .option(
      '--short',
      'Suppress the description body (one-line header only — backward-compatible with the old header-only output)',
    )
    .option('--no-comments', 'Omit the recent comments (printed by default, last 10)')
    .option('--all-comments', 'Print every comment, not just the last 10')
    .action(async (keys: string[], options: { json?: boolean; short?: boolean; comments: boolean; allComments?: boolean }) => {
      const mode: CommentMode = {
        comments: options.comments && !options.json && !options.short,
        allComments: options.allComments === true,
        writers: !options.json && !options.short,
      };
      if (keys.length > 1) {
        if (options.json || options.short) {
          process.stderr.write('jira: get with several keys does not take --json or --short\n');
          process.exit(1);
        }
        process.stdout.write(BATCH_MARKER);
        const pool = fetchPool(keys, mode);
        for (const [i, k] of keys.entries()) {
          const fetched = await pool.results[i];
          if ('error' in fetched) {
            pool.stop();
            process.stderr.write(failLine(k, fetched.error));
            process.exitCode = 1;
            return;
          }
          try {
            const block = renderIssue(fetched.issue, k, mode).map((l) => `${l}\n`).join('');
            process.stdout.write(`\x1E${k} ${Buffer.byteLength(block)}\n`);
            process.stdout.write(block);
          } catch (err) {
            pool.stop();
            console.error((err as Error).message);
            process.exitCode = 1;
            return;
          }
        }
        return;
      }
      const key = keys[0];
      const fetched = await fetchIssue(key, mode);
      if ('error' in fetched) {
        process.stderr.write(failLine(key, fetched.error));
        process.exit(1);
      }
      const issue = fetched.issue;
      if (options.json) {
        printJson({ ...issue, proof_meta: readProofMeta(issue.fields.description) });
      } else if (options.short) {
        console.log(formatIssue(issue));
      } else {
        for (const l of renderIssue(issue, key, mode)) console.log(l);
      }
    });
}
