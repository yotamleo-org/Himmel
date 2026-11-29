import type { Command } from 'commander';
import { request } from '../client.js';
import { browseLine } from '../browse-line.js';
import { formatIssue, formatIssueWithDescription, printJson } from '../output.js';
import type { JiraIssue } from '../types.js';
import { sectorField, sectorOf } from './sector.js';

// Local widening: the get.ts fields query includes `labels` and
// `fixVersions`, but the shared JiraIssue type does not declare
// them, kept local rather than touching types.ts, which this ticket's scope
// excludes.
type IssueWithLabels = JiraIssue & {
  fields: JiraIssue['fields'] & { labels?: string[]; fixVersions?: Array<{ name: string }>; priority?: { name: string } | null };
};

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

const BATCH_MARKER = '\x1Ebatch\n';

async function fetchIssue(key: string): Promise<IssueWithLabels | null> {
  try {
    return await request<IssueWithLabels>(
      'GET',
      `/issue/${key}?fields=summary,status,issuetype,parent,assignee,description,labels,fixVersions,versions,priority${sectorField() ? `,${sectorField()}` : ''}`,
    );
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    process.stderr.write(`jira: get ${key} failed: ${msg}\n`);
    return null;
  }
}

function renderIssue(issue: IssueWithLabels, key: string): string[] {
  // Distinguish "field not returned by API" (undefined, possible
  // when field-level perms hide description from this user) from
  // "issue genuinely has no body" (null). Both render the header,
  // but undefined gets a stderr hint so the operator knows to use
  // --json or check perms.
  if (issue.fields.description === undefined) {
    process.stderr.write(
      `jira: get ${key} returned no description field (field perms? try --json to confirm)\n`,
    );
  }
  const lines = [formatIssueWithDescription(issue)];
  const ll = labelsLine(issue);
  if (ll) lines.push(ll);
  if (issue.fields.priority) lines.push(`Priority: ${issue.fields.priority.name}`);
  const fvl = fixVersionsLine(issue);
  if (fvl) lines.push(fvl);
  const sector = sectorOf(issue.fields as Record<string, unknown>);
  if (sector) lines.push(`Sector: ${sector}`);
  const browse = browseLine(issue.key ?? key);
  if (browse) lines.push(browse);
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
    .action(async (keys: string[], options: { json?: boolean; short?: boolean }) => {
      if (keys.length > 1) {
        if (options.json || options.short) {
          process.stderr.write('jira: get with several keys does not take --json or --short\n');
          process.exit(1);
        }
        process.stdout.write(BATCH_MARKER);
        for (const k of keys) {
          const issue = await fetchIssue(k);
          if (!issue) {
            process.exitCode = 1;
            return;
          }
          try {
            const block = renderIssue(issue, k).map((l) => `${l}\n`).join('');
            process.stdout.write(`\x1E${k} ${Buffer.byteLength(block)}\n`);
            process.stdout.write(block);
          } catch (err) {
            console.error((err as Error).message);
            process.exitCode = 1;
            return;
          }
        }
        return;
      }
      const key = keys[0];
      // Always fetch description from the API. Output flag controls
      // display only, so --short still gets the field for --json
      // round-tripping (consistent --json payload shape regardless of
      // which display flag was used).
      const issue = await fetchIssue(key);
      if (!issue) process.exit(1);
      if (options.json) {
        printJson(issue);
      } else if (options.short) {
        // --short is documented as one-line header only (backward-compatible
        // with the earlier output) and is consumed as a single line by
        // scripts/handover/pr-open.sh. Never append the labels line here.
        console.log(formatIssue(issue));
      } else {
        for (const l of renderIssue(issue, key)) console.log(l);
      }
    });
}
