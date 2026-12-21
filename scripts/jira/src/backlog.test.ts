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
  it.each(['Done', 'Closed', "Won't Do", 'In Review', 'IN CI', 'In Progress'])('only strips stale labels on %s', async (status) => {
    expect(isBacklog(status, ['backlog'])).toBe(false);
    req.mockResolvedValue(issue(status));
    await placeBacklog('K-1', 'repair');
    expect(req.mock.calls.slice(1)).toEqual([['PUT', '/issue/K-1', { update: { labels: [{ remove: 'backlog' }] } }]]);
  });

  it('previews explicit keys with no writes, including stale and already versioned work', async () => {
    const log = vi.spyOn(console, 'log').mockImplementation(() => {});
    req.mockResolvedValueOnce(issue('to DO')).mockResolvedValueOnce(issue('Done')).mockResolvedValueOnce(issue('To Do', ['v1']));
    const program = new Command();
    registerRelease(program);
    await program.parseAsync(['node', 'jira', 'release', 'repair-backlog', 'K-1', 'K-2', 'K-3']);
    expect(log.mock.calls.flat()).toEqual([
      'DRY-RUN K-1 to DO → Backlog remove label backlog',
      'DRY-RUN K-2 Done remove label backlog',
      'DRY-RUN K-3 To Do remove label backlog',
    ]);
    expect(req.mock.calls.map(([method]) => method)).toEqual(['GET', 'GET', 'GET']);
  });

  it.each([['repair', 'To Do', 'Backlog'], ['To Do', 'BACKLOG', 'To Do'], ['Backlog', 'to do', 'Backlog']] as const)(
    '%s moves %s to %s before stripping the label', async (placement, from, to) => {
      req.mockResolvedValueOnce(issue(from)).mockResolvedValueOnce({ transitions: [{ id: '7', name: 'Move', to: { name: to } }] })
        .mockResolvedValueOnce({}).mockResolvedValueOnce(issue(to));
      await placeBacklog('K-1', placement);
      expect(req.mock.calls.filter(([method]) => method !== 'GET')).toEqual([
        ['POST', '/issue/K-1/transitions', { transition: { id: '7' } }],
        ['PUT', '/issue/K-1', { update: { labels: [{ remove: 'backlog' }] } }],
      ]);
    });

  it('keeps the legacy marker when no transition is available', async () => {
    req.mockResolvedValueOnce(issue('To Do')).mockResolvedValueOnce({ transitions: [] });
    await expect(placeBacklog('K-1', 'repair')).rejects.toThrow(/Backlog/);
    expect(req.mock.calls.every(([method]) => method === 'GET')).toBe(true);
  });
});
