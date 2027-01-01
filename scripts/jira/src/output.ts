import { adfToMarkdown } from './adf-markdown.js';
import type { JiraIssue } from './types.js';

export function formatIssue(issue: JiraIssue): string {
  return [
    issue.key,
    issue.fields.issuetype.name,
    issue.fields.status.name,
    issue.fields.summary,
  ].join('\t');
}

export function formatIssueWithDescription(issue: JiraIssue): string {
  const header = formatIssue(issue);
  const body = adfToMarkdown(issue.fields.description);
  if (!body) return header;
  return `${header}\n\n${body}`;
}

export function printJson(data: unknown): void {
  console.log(JSON.stringify(data, null, 2));
}
