// Promise: repair never moves admitted work into Backlog or strips a marker after a refused transition.
import { findTransition } from './commands/transition.js';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { Command } from 'commander';
import { request } from './client.js';
import { placeBacklog } from './backlog.js';
import { registerRelease } from './commands/release.js';
import { isBacklog } from './release/filing-rules.js';

vi.mock('./client.js', async (orig) => ({ ...await orig<typeof import('./client.js')>(), request: vi.fn() }));
vi.mock('./breadcrumb.js', () => ({ writeJiraBreadcrumb: vi.fn() }));

const req = vi.mocked(request);
const issue = (name: string, fixVersions: string[] = []) => ({ fields: { status: { name }, labels: ['backlog', 'keep'], fixVersions } });
afterEach(() => {
  req.mockReset();
  vi.restoreAllMocks();
});

describe('workflow backlog', () => {
  it('prefers an explicit action but placement requires the destination', () => {
    const choices = [{ id: '1', name: 'Move', to: { name: 'Backlog' } }, { id: '2', name: 'Backlog', to: { name: 'Open' } }];
    expect(findTransition([{ id: '3', name: 'Backlog' }], 'Backlog', true)).toBeUndefined();
    expect(findTransition(choices, 'Backlog')?.id).toBe('2');
    expect(findTransition(choices, 'Backlog', true)?.id).toBe('1');
  });

  it('refuses repair if admission intervenes before POST', async () => {
    req.mockResolvedValueOnce(issue('To Do')).mockResolvedValueOnce({ transitions: [{ name: 'Move', id: '7', to: { name: 'Backlog' } }] })
      .mockResolvedValueOnce(issue('To Do', ['v1']));
    await expect(placeBacklog('K-1', 'repair')).rejects.toThrow(/changed/);
    expect(req.mock.calls.every(([method]) => method === 'GET')).toBe(true);
  });

  it('restores To Do if admission finishes between the last check and POST', async () => {
    const admitted = issue('Backlog', ['v1']);
    req.mockResolvedValueOnce(issue('To Do')).mockResolvedValueOnce({ transitions: [{ name: 'Move', id: '7', to: { name: 'Backlog' } }] })
      .mockResolvedValueOnce(issue('To Do')).mockResolvedValueOnce({}).mockResolvedValueOnce(admitted)
      .mockResolvedValueOnce(admitted)
      .mockResolvedValueOnce({ transitions: [{ name: 'Move', id: '8', to: { name: 'To Do' } }] }).mockResolvedValueOnce(admitted).mockResolvedValueOnce({}).mockResolvedValueOnce(issue('To Do', ['v1']));
    await placeBacklog('K-1', 'repair');
    expect(req.mock.calls.filter(([method]) => method === 'POST').map(c => c[2])).toEqual([
      { transition: { id: '7' } }, { transition: { id: '8' } },
    ]);
  });

  it.each(['read failure', 'removed version'])('keeps repair retryable after %s', async (failure) => {
    const admitted = issue('Backlog', ['v1']);
    req.mockResolvedValueOnce(issue('To Do')).mockResolvedValueOnce({ transitions: [{ id: '7', name: 'Move', to: { name: 'Backlog' } }] })
      .mockResolvedValueOnce(issue('To Do')).mockResolvedValueOnce({}).mockResolvedValueOnce(admitted);
    if (failure === 'read failure') req.mockRejectedValueOnce(new Error('read failed'));
    else req.mockResolvedValueOnce(admitted).mockResolvedValueOnce({ transitions: [{ id: '8', name: 'Move', to: { name: 'To Do' } }] })
      .mockResolvedValueOnce(issue('Backlog'));
    await expect(placeBacklog('K-1', 'repair')).rejects.toThrow(/read failed|changed/);
    expect(req.mock.calls.filter(([method]) => method !== 'GET')).toEqual([
      ['POST', '/issue/K-1/transitions', { transition: { id: '7' } }],
    ]);
  });

  it('leaves a new issue already in Backlog there', async () => {
    req.mockResolvedValue({ fields: { ...issue('Backlog').fields, labels: [] } });
    await placeBacklog('K-1', 'filing');
    expect(req).toHaveBeenCalledTimes(1);
  });

  it('reports a blocked preview', async () => {
    req.mockResolvedValueOnce(issue('To Do')).mockResolvedValueOnce({ transitions: [] });
    expect(await placeBacklog('K-1', 'repair', false)).toMatch(/^BLOCKED K-1/);
  });

  it.each(['Done', 'Closed', "Won't Do", 'In Review', 'IN CI', 'In Progress'])('only strips stale labels on %s', async (status) => {
    expect(isBacklog(status, ['backlog'])).toBe(false);
    req.mockResolvedValue(issue(status));
    await placeBacklog('K-1', 'repair');
    expect(req.mock.calls.slice(1)).toEqual([['PUT', '/issue/K-1', { update: { labels: [{ remove: 'backlog' }] } }]]);
  });

  it('previews explicit keys with no writes, including stale and already versioned work', async () => {
    const log = vi.spyOn(console, 'log').mockImplementation(() => {});
    req.mockResolvedValueOnce(issue('to DO')).mockResolvedValueOnce({ transitions: [{ name: 'Move', id: '7', to: { name: 'Backlog' } }] }).mockResolvedValueOnce(issue('Done')).mockResolvedValueOnce(issue('To Do', ['v1']));
    const program = new Command();
    registerRelease(program);
    await program.parseAsync(['node', 'jira', 'release', 'repair-backlog', 'K-1', 'K-2', 'K-3']);
    expect(log.mock.calls.flat()).toEqual([
      'DRY-RUN K-1 to DO → Backlog remove label backlog',
      'DRY-RUN K-2 Done remove label backlog',
      'DRY-RUN K-3 To Do remove label backlog',
    ]);
    expect(req.mock.calls.map(([method]) => method)).toEqual(['GET', 'GET', 'GET', 'GET']);
  });

  it.each([['filing', 'Open', 'Backlog'], ['repair', 'To Do', 'Backlog'], ['To Do', 'BACKLOG', 'To Do'], ['Backlog', 'to do', 'Backlog']] as const)(
    '%s moves %s to %s before stripping the label', async (placement, from, to) => {
      req.mockResolvedValueOnce(issue(from)).mockResolvedValueOnce({ transitions: [{ id: '7', name: 'Move', to: { name: to } }] });
      if (placement === 'repair' || placement === 'filing') req.mockResolvedValueOnce(issue(from));
      req.mockResolvedValueOnce({}).mockResolvedValueOnce(issue(to));
      if (placement === 'repair') req.mockResolvedValueOnce(issue(to));
      await placeBacklog('K-1', placement);
      expect(req.mock.calls.filter(([method]) => method !== 'GET')).toEqual([
        ['POST', '/issue/K-1/transitions', { transition: { id: '7' } }],
        ['PUT', '/issue/K-1', { update: { labels: [{ remove: 'backlog' }] } }],
      ]);
    });

  it('fails placement if the legacy marker cannot be removed after the transition', async () => {
    req.mockResolvedValueOnce(issue('Backlog'))
      .mockResolvedValueOnce({ transitions: [{ id: '7', name: 'Move', to: { name: 'To Do' } }] })
      .mockResolvedValueOnce({}).mockResolvedValueOnce(issue('To Do'))
      .mockRejectedValueOnce(new Error('HTTP 400 labels'));
    await expect(placeBacklog('K-1', 'To Do')).rejects.toThrow('HTTP 400 labels');
  });

  it('keeps the legacy marker when no transition is available', async () => {
    req.mockResolvedValueOnce(issue('To Do')).mockResolvedValueOnce({ transitions: [] });
    await expect(placeBacklog('K-1', 'repair')).rejects.toThrow(/Backlog/);
    expect(req.mock.calls.every(([method]) => method === 'GET')).toBe(true);
  });

  const kanban = { transitions: [
    { id: '1', name: 'Backlog', to: { name: 'Backlog', statusCategory: { key: 'new' } } },
    { id: '2', name: 'Doing', to: { name: 'In Progress', statusCategory: { key: 'indeterminate' } } },
    { id: '3', name: 'Select', to: { name: 'Selected for Development', statusCategory: { key: 'new' } } },
  ] };

  it('leaves Backlog for another not-started status on a workflow without To Do', async () => {
    req.mockResolvedValueOnce(issue('Backlog', ['v1'])).mockResolvedValueOnce(kanban).mockResolvedValueOnce(kanban)
      .mockResolvedValueOnce(kanban).mockResolvedValueOnce({}).mockResolvedValueOnce(issue('Selected for Development')).mockResolvedValueOnce({});
    expect(await placeBacklog('K-1', 'To Do')).toContain('Backlog → Selected for Development');
    expect(req.mock.calls.filter(([method]) => method === 'POST').map(c => c[2])).toEqual([{ transition: { id: '3' } }]);
  });

  it('previews that status too', async () => {
    req.mockResolvedValueOnce(issue('Backlog', ['v1'])).mockResolvedValueOnce(kanban);
    expect(await placeBacklog('K-1', 'To Do', false)).toContain('Backlog → Selected for Development');
    expect(req.mock.calls.map(([method]) => method)).toEqual(['GET', 'GET']);
  });

  it('passes over a destination without a name', async () => {
    const unnamed = { id: '4', name: 'Move', to: { statusCategory: { key: 'new' } } };
    req.mockResolvedValueOnce(issue('Backlog', ['v1'])).mockResolvedValueOnce({ transitions: [unnamed, ...kanban.transitions] });
    expect(await placeBacklog('K-1', 'To Do', false)).toContain('Backlog → Selected for Development');
  });

  it('still refuses when the only other statuses have started', async () => {
    req.mockResolvedValueOnce(issue('Backlog', ['v1'])).mockResolvedValue({ transitions: kanban.transitions.slice(0, 2) });
    await expect(placeBacklog('K-1', 'To Do')).rejects.toThrow('Transition "To Do" not found');
    expect(req.mock.calls.every(([method]) => method === 'GET')).toBe(true);
  });
});
