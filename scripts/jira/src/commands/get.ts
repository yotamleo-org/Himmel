import type { Command } from 'commander';
import { request } from '../client.js';
import { browseLine } from '../browse-line.js';
import { formatIssue, formatIssueWithDescription, printJson } from '../output.js';
import type { JiraIssue } from '../types.js';
import { sectorField, sectorOf } from './sector.js';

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

export function registerGet(program: Command): void {
  program
    .command('get <key>')
    .description('Get a Jira issue (with description body by default)')
    .option('--json', 'Output raw JSON')
    .option(
      '--short',
      'Suppress the description body (one-line header only — backward-compatible with the old header-only output)',
    )
    .action(async (key: string, options: { json?: boolean; short?: boolean }) => {
      let issue: IssueWithLabels;
      try {
        issue = await request<IssueWithLabels>(
          'GET',
          `/issue/${key}?fields=summary,status,issuetype,parent,assignee,description,labels,fixVersions,versions,priority${sectorField() ? `,${sectorField()}` : ''}`,
        );
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err);
        process.stderr.write(`jira: get ${key} failed: ${msg}\n`);
        process.exit(1);
      }
      if (options.json) {
        printJson(issue);
      } else if (options.short) {
        console.log(formatIssue(issue));
      } else {
        if (issue.fields.description === undefined) {
          process.stderr.write(
            `jira: get ${key} returned no description field (field perms? try --json to confirm)\n`,
          );
        }
        console.log(formatIssueWithDescription(issue));
        const ll = labelsLine(issue);
        if (ll) console.log(ll);
        if (issue.fields.priority) console.log(`Priority: ${issue.fields.priority.name}`);
        const fvl = fixVersionsLine(issue);
        if (fvl) console.log(fvl);
        const sector = sectorOf(issue.fields as Record<string, unknown>);
        if (sector) console.log(`Sector: ${sector}`);
        const browse = browseLine(issue.key ?? key);
        if (browse) console.log(browse);
      }
    });
}
