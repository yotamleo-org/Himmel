import { request } from './client.js';
import { writeJiraBreadcrumb } from './breadcrumb.js';
import { isBacklog } from './release/filing-rules.js';

export async function stripBacklog(key: string, labels: string[], req = request): Promise<void> {
  if (!labels.includes('backlog')) return;
  await req('PUT', `/issue/${key}`, { update: { labels: [{ remove: 'backlog' }] } });
  writeJiraBreadcrumb(key);
}

type Placement = 'filing' | 'Backlog' | 'To Do' | 'repair';

function unstartedStatus(transitions: import('./types.js').JiraTransition[]): string | undefined {
  const all = transitions as { to?: { name?: string; statusCategory?: { key?: string } } }[];
  return all.find(t => t.to?.name && t.to.statusCategory?.key === 'new' && t.to.name.toLowerCase() !== 'backlog')?.to?.name;
}

function makeReader(key: string) {
  const read = () => request<{ fields: { status: { name: string; statusCategory?: { key: string } }; labels: string[]; fixVersions: unknown[] } }>(
    'GET', `/issue/${key}?fields=status,labels,fixVersions`,
  );
  return read;
}

type BacklogFields = Awaited<ReturnType<ReturnType<typeof makeReader>>>['fields'];

function chooseTarget(key: string, placement: Placement, fields: BacklogFields): string | undefined {
  const status = fields.status.name;
  const waiting = isBacklog(status, fields.labels);
  const backlog = !fields.fixVersions.length && (placement === 'filing' || placement === 'Backlog' || (placement === 'repair' && waiting));
  if (placement === 'filing' && fields.fixVersions.length) throw new Error(`${key} already versioned`);
  const category = fields.status.statusCategory?.key;
  if (placement === 'filing' && category && category !== 'new') throw new Error(`${key} already started in ${status}`);
  const needsBacklog = placement === 'filing' ? status.toLowerCase() !== 'backlog' : status.toLowerCase() === 'to do';
  return backlog && needsBacklog ? 'Backlog'
    : !backlog && status.toLowerCase() === 'backlog' ? 'To Do' : undefined;
}

async function previewTarget(key: string, target: string, placement: Placement): Promise<{ target: string; blocked?: string }> {
  const { findTransition, TransitionNotFound } = await import('./commands/transition.js');
  const { transitions } = await request<{ transitions: import('./types.js').JiraTransition[] }>('GET', `/issue/${key}/transitions`);
  const other = target === 'To Do' && !findTransition(transitions, target, true) ? unstartedStatus(transitions) : undefined;
  if (other) return { target: other };
  if (!findTransition(transitions, target, true)) {
    const error = new TransitionNotFound(target, transitions.map(t => t.name));
    if (placement === 'repair') return { target, blocked: `BLOCKED ${key} ${error.message}` };
    throw error;
  }
  return { target };
}

export async function placeBacklog(key: string, placement: Placement, apply = true): Promise<string> {
  const read = makeReader(key);
  const { fields } = await read();
  const status = fields.status.name;
  const legacy = fields.labels.includes('backlog');
  if (placement === 'repair' && !legacy) return `${key} clean`;
  let target = chooseTarget(key, placement, fields);
  if (!apply && target) {
    const preview = await previewTarget(key, target, placement);
    if (preview.blocked) return preview.blocked;
    target = preview.target;
  }
  if (apply) {
    if (target) {
      const { transitionIssue } = await import('./commands/transition.js');
      const guard = (expected: BacklogFields) => async () => {
        const fresh = (await read()).fields;
        if (fresh.status.name !== expected.status.name ||
            fresh.status.statusCategory?.key !== expected.status.statusCategory?.key ||
            (placement === 'repair' && !fresh.labels.includes('backlog')) ||
            Boolean(fresh.fixVersions.length) !== Boolean(expected.fixVersions.length)) {
          throw new Error(`${key} changed during ${placement}, check placement again`);
        }
      };
      const reconcile = placement === 'repair' && target === 'Backlog';
      const move = (to: string) => transitionIssue(key, to, {
        version: false, destinationOnly: true, backlogLabel: reconcile ? 'retain' : 'require-removal',
        beforePost: placement === 'repair' || placement === 'filing' ? guard(fields) : undefined,
      });
      try {
        await move(target);
      } catch (e) {
        if (target !== 'To Do' || !(e instanceof (await import('./commands/transition.js')).TransitionNotFound)) throw e;
        const { transitions } = await request<{ transitions: import('./types.js').JiraTransition[] }>('GET', `/issue/${key}/transitions`);
        const other = unstartedStatus(transitions);
        if (!other) throw e;
        await move(target = other);
      }
      if (reconcile) {
        const current = (await read()).fields;
        if (current.fixVersions.length && current.status.name.toLowerCase() === 'backlog') {
          await transitionIssue(key, 'To Do', { version: false, destinationOnly: true, backlogLabel: 'require-removal', beforePost: guard(current) });
          return `APPLIED ${key} concurrent admission → To Do`;
        }
        await stripBacklog(key, current.labels);
      }
    } else await stripBacklog(key, fields.labels);
  }
  return `${apply ? 'APPLIED' : 'DRY-RUN'} ${key} ${status}${target ? ' → ' + target : ''}${legacy ? ' remove label backlog' : ''}`;
}
