import { request } from './client.js';
import { writeJiraBreadcrumb } from './breadcrumb.js';
import { isBacklog } from './release/filing-rules.js';

export async function stripBacklog(key: string, labels: string[], req = request): Promise<void> {
  if (!labels.includes('backlog')) return;
  await req('PUT', `/issue/${key}`, { update: { labels: [{ remove: 'backlog' }] } });
  writeJiraBreadcrumb(key);
}

type Placement = 'filing' | 'Backlog' | 'To Do' | 'repair';

export async function placeBacklog(key: string, placement: Placement, apply = true): Promise<string> {
  const read = () => request<{ fields: { status: { name: string; statusCategory?: { key: string } }; labels: string[]; fixVersions: unknown[] } }>(
    'GET', `/issue/${key}?fields=status,labels,fixVersions`,
  );
  const { fields } = await read();
  const status = fields.status.name;
  const legacy = fields.labels.includes('backlog');
  if (placement === 'repair' && !legacy) return `${key} clean`;
  const waiting = isBacklog(status, fields.labels);
  const backlog = !fields.fixVersions.length && (placement === 'filing' || placement === 'Backlog' || (placement === 'repair' && waiting));
  if (placement === 'filing' && fields.fixVersions.length) throw new Error(`${key} already versioned`);
  const category = fields.status.statusCategory?.key;
  if (placement === 'filing' && category && category !== 'new') throw new Error(`${key} already started in ${status}`);
  const needsBacklog = placement === 'filing' ? status.toLowerCase() !== 'backlog' : status.toLowerCase() === 'to do';
  const target = backlog && needsBacklog ? 'Backlog'
    : !backlog && status.toLowerCase() === 'backlog' ? 'To Do' : undefined;
  if (!apply && target) {
    const { findTransition, TransitionNotFound } = await import('./commands/transition.js');
    const { transitions } = await request<{ transitions: import('./types.js').JiraTransition[] }>('GET', `/issue/${key}/transitions`);
    if (!findTransition(transitions, target, true)) {
      const error = new TransitionNotFound(target, transitions.map(t => t.name));
      if (placement === 'repair') return `BLOCKED ${key} ${error.message}`;
      throw error;
    }
  }
  if (apply) {
    if (target) {
      const { transitionIssue } = await import('./commands/transition.js');
      await transitionIssue(key, target, {
        version: false, destinationOnly: true,
        beforePost: placement !== 'repair' ? undefined : async () => {
          const fresh = (await read()).fields;
          if (fresh.status.name !== status || !fresh.labels.includes('backlog') ||
              Boolean(fresh.fixVersions.length) !== Boolean(fields.fixVersions.length)) {
            throw new Error(`${key} changed during repair, preview again`);
          }
        },
      });
      if (placement === 'repair' && target === 'Backlog') {
        const current = (await read()).fields;
        if (current.fixVersions.length && current.status.name.toLowerCase() === 'backlog') {
          return placeBacklog(key, 'To Do');
        }
      }
    } else await stripBacklog(key, fields.labels);
  }
  return `${apply ? 'APPLIED' : 'DRY-RUN'} ${key} ${status}${target ? ' → ' + target : ''}${legacy ? ' remove label backlog' : ''}`;
}
