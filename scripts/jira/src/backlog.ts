import { request } from './client.js';
import { writeJiraBreadcrumb } from './breadcrumb.js';
import { isBacklog } from './release/filing-rules.js';

export async function stripBacklog(key: string, labels: string[], req = request): Promise<void> {
  if (!labels.includes('backlog')) return;
  await req('PUT', `/issue/${key}`, { update: { labels: [{ remove: 'backlog' }] } });
  writeJiraBreadcrumb(key);
}

type Placement = 'Backlog' | 'To Do' | 'repair';

export async function placeBacklog(key: string, placement: Placement, apply = true): Promise<string> {
  const { fields } = await request<{ fields: { status: { name: string }; labels: string[]; fixVersions: unknown[] } }>(
    'GET', `/issue/${key}?fields=status,labels,fixVersions`,
  );
  const status = fields.status.name;
  const legacy = fields.labels.includes('backlog');
  if (placement === 'repair' && !legacy) return `${key} clean`;
  const waiting = isBacklog(status, fields.labels);
  const backlog = !fields.fixVersions.length && (placement === 'Backlog' || (placement === 'repair' && waiting));
  const target = backlog && status.toLowerCase() === 'to do' ? 'Backlog'
    : !backlog && status.toLowerCase() === 'backlog' ? 'To Do' : undefined;
  if (apply) {
    if (target) {
      const { transitionIssue } = await import('./commands/transition.js');
      await transitionIssue(key, target, { version: false });
    } else await stripBacklog(key, fields.labels);
  }
  return `${apply ? 'APPLIED' : 'DRY-RUN'} ${key} ${status}${target ? ' → ' + target : ''}${legacy ? ' remove label backlog' : ''}`;
}
