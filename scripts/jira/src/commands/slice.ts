import type { Command } from 'commander';
import { request } from '../client.js';
import { writeJiraBreadcrumb } from '../breadcrumb.js';
import { markdownToAdf } from '../adf.js';
import type { CreateIssueResponse } from '../types.js';
import { readBodyFile } from './body-file.js';
import { printJson } from '../output.js';
import { sectorField } from './sector.js';

/** A ticket slice id: a letter prefix, a number, an optional lowercase letter (T1, S2, R6a). */
const SLICE_ID = /^[A-Za-z]{1,4}[0-9]{1,3}[a-z]?$/;
export const SLICE_LABEL_PREFIX = 'slice:';

type Req = typeof request;

export function parseSliceId(raw: string): string {
  const id = raw.trim();
  if (!SLICE_ID.test(id)) {
    throw new Error(`jira: slice id "${raw}" is not a slice id (a letter prefix, a number, an optional letter: T1, S2, R6a)`);
  }
  return id;
}

export const sliceLabel = (id: string): string => `${SLICE_LABEL_PREFIX}${id}`;

/** The slice id a label list names, or undefined. */
export function sliceIdOf(labels: readonly string[] | undefined): string | undefined {
  const l = labels?.find((x) => x.startsWith(SLICE_LABEL_PREFIX));
  return l === undefined ? undefined : l.slice(SLICE_LABEL_PREFIX.length);
}

export interface SliceRow {
  key: string;
  slice: string | null;
  status: string;
  summary: string;
}

interface Child {
  key: string;
  fields: { summary?: string; status?: { name?: string }; labels?: string[]; issuetype?: { name?: string } };
}

/** Every Sub-task under a parent, with its labels. */
export async function childSubtasks(parent: string, req: Req = request): Promise<Child[]> {
  const jql = `parent = ${parent} AND issuetype in subTaskIssueTypes() ORDER BY key ASC`;
  const out: Child[] = [];
  let token: string | undefined;
  const seen = new Set<string>();
  do {
    if (token !== undefined) {
      if (seen.has(token)) throw new Error(`jira slice: pagination loop detected - nextPageToken "${token}" repeated`);
      seen.add(token);
    }
    const cursor = token === undefined ? '' : `&nextPageToken=${encodeURIComponent(token)}`;
    const page = await req<{ issues: Child[]; nextPageToken?: string }>(
      'GET',
      `/search/jql?jql=${encodeURIComponent(jql)}&fields=summary,status,issuetype,labels&maxResults=100${cursor}`,
    );
    out.push(...page.issues);
    token = page.issues.length === 0 ? undefined : page.nextPageToken;
  } while (token !== undefined);
  return out;
}

export async function listSlices(parent: string, req: Req = request): Promise<SliceRow[]> {
  return (await childSubtasks(parent, req)).map((c) => ({
    key: c.key,
    slice: sliceIdOf(c.fields.labels) ?? null,
    status: c.fields.status?.name ?? 'unknown',
    summary: c.fields.summary ?? '',
  }));
}

const STANDARD_SUBTASK = /^sub-?task$/i;

/** The name the project gives its standard sub-task issue type: `Sub-task` or `Subtask`. */
export async function subtaskTypeName(project: string, req: Req = request): Promise<string> {
  const path = `/project/${encodeURIComponent(project)}`;
  const unreadable = (why: string) =>
    new Error(
      `jira slice create: cannot read the issue types of project ${project}: ${why}. ` +
        'Check that the Jira account has the Browse projects permission there, then re-run.',
    );
  let meta: { issueTypes?: { name: string; subtask?: boolean }[] } | undefined;
  try {
    meta = await req('GET', path);
  } catch (e) {
    throw unreadable((e as Error).message);
  }
  if (!Array.isArray(meta?.issueTypes)) throw unreadable(`GET ${path} returned no issueTypes`);
  const names = meta.issueTypes.filter((t) => t.subtask === true).map((t) => t.name);
  const name = names.find((n) => STANDARD_SUBTASK.test(n));
  if (name === undefined) {
    throw new Error(
      `jira slice create: project ${project} has no Sub-task or Subtask issue type (its sub-task types: ${names.join(', ') || 'none'}); ` +
        "add one to the project's issue type scheme, then re-run",
    );
  }
  return name;
}

export interface SliceCreateInput {
  parent: string;
  slice: string;
  title: string;
  body?: string;
}

/** Files one slice as a Sub-task of `parent`; refuses a slice id the parent already has. */
export async function createSlice(i: SliceCreateInput, req: Req = request): Promise<string> {
  const id = parseSliceId(i.slice);
  const title = i.title.trim();
  if (title === '') throw new Error('jira slice create: --title must not be empty');
  const sector = sectorField();
  const fields = `project,issuetype,labels,fixVersions${sector ? `,${sector}` : ''}`;
  const parent = await req<{
    fields: { project: { key: string }; issuetype?: { name?: string; subtask?: boolean }; fixVersions?: { name: string }[] } & Record<string, unknown>;
  }>('GET', `/issue/${i.parent}?fields=${fields}`);
  if (parent.fields.issuetype?.subtask === true || STANDARD_SUBTASK.test(parent.fields.issuetype?.name ?? '')) {
    throw new Error(`jira slice create: ${i.parent} is itself a Sub-task; slices hang off a ticket, not off a slice`);
  }
  const taken = (await listSlices(i.parent, req)).find((s) => s.slice?.toLowerCase() === id.toLowerCase());
  if (taken) throw new Error(`jira slice create: ${i.parent} already has slice ${id} (${taken.key}); pick another slice id`);

  const payload: Record<string, unknown> = {
    project: { key: parent.fields.project.key },
    parent: { key: i.parent },
    issuetype: { name: await subtaskTypeName(parent.fields.project.key, req) },
    summary: title,
    labels: [sliceLabel(id)],
  };
  const versions = parent.fields.fixVersions ?? [];
  if (versions.length > 0) payload['fixVersions'] = versions.map((v) => ({ name: v.name }));
  const sectorValue = sector ? (parent.fields[sector] as { value?: string } | null | undefined)?.value : undefined;
  if (sector && sectorValue) payload[sector] = { value: sectorValue };
  if (i.body !== undefined && i.body.trim() !== '') payload['description'] = markdownToAdf(i.body);

  const created = await req<CreateIssueResponse>('POST', '/issue', { fields: payload });
  return created.key;
}

export function formatSliceRow(r: SliceRow): string {
  return [r.key, r.slice ?? '-', r.status, r.summary].join('\t');
}

export function registerSlice(program: Command): void {
  const slice = program.command('slice').description('Track ticket slices (T1, S2, R6a) as Jira Sub-tasks');

  slice
    .command('create <parent-key>')
    .description('File a slice as a Sub-task of the parent (label slice:<id>; inherits fixVersion and Sector; refuses a repeated slice id)')
    .requiredOption('--slice <id>', 'Slice id: T1, S2, R6a')
    .requiredOption('--title <summary>', 'Sub-task summary')
    .option('--desc <text>', 'Description (markdown)')
    .option('--desc-file <path>', 'Read the description (markdown) from a file')
    .action(async (parent: string, o: { slice: string; title: string; desc?: string; descFile?: string }) => {
      if (o.desc !== undefined && o.descFile !== undefined) {
        console.error('jira: slice create takes --desc or --desc-file, not both');
        process.exit(1);
      }
      try {
        const body = o.descFile !== undefined ? readBodyFile(o.descFile, '--desc-file') : o.desc;
        const key = await createSlice({ parent, slice: o.slice, title: o.title, body }, request);
        writeJiraBreadcrumb(key);
        console.log(`${key}\tslice ${parseSliceId(o.slice)} of ${parent}`);
      } catch (e) {
        console.error((e as Error).message);
        process.exit(1);
      }
    });

  slice
    .command('list <parent-key>')
    .description('List the slice Sub-tasks of a ticket: key, slice id, status, summary')
    .option('--json', 'Output JSON')
    .action(async (parent: string, o: { json?: boolean }) => {
      try {
        const rows = await listSlices(parent, request);
        if (o.json) printJson(rows);
        else for (const r of rows) console.log(formatSliceRow(r));
      } catch (e) {
        console.error((e as Error).message);
        process.exit(1);
      }
    });
}
