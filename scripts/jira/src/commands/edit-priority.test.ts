import { describe, it, expect, vi, beforeEach } from 'vitest';
import { Command } from 'commander';

vi.mock('../client.js', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../client.js')>();
  return { ...actual, request: vi.fn() };
});

describe('edit --priority', () => {
  let mockRequest: ReturnType<typeof vi.fn>;

  beforeEach(async () => {
    vi.clearAllMocks();
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const { request } = await import('../client.js');
    mockRequest = request as unknown as ReturnType<typeof vi.fn>;
  });

  function freshProgram(register: (p: Command) => void): Command {
    const p = new Command();
    p.exitOverride();
    register(p);
    return p;
  }

  function readBack(name: string): void {
    mockRequest.mockImplementation(async (method: string) =>
      method === 'GET' ? { fields: { priority: { name }, issuetype: { name: 'Bug' }, labels: [], status: { name: 'In Progress' } } } : {},
    );
  }

  function ticket(type: string, status: string, was: string, now: string): void {
    let priority = was;
    mockRequest.mockImplementation(async (method: string) => {
      if (method === 'PUT') priority = now;
      return method === 'GET' ? { fields: { priority: { name: priority }, issuetype: { name: type }, labels: [], status: { name: status } } } : {};
    });
  }

  const setPriority = async (p: string) => {
    const { registerEdit } = await import('./edit.js');
    await freshProgram(registerEdit).parseAsync(['node', 'jira', 'edit', 'ACME-1', '--priority', p]);
  };
  const puts = () => mockRequest.mock.calls.filter((c) => c[0] === 'PUT');

  it('refuses to raise a Bug in the backlog to High with no decision', async () => {
    ticket('Bug', 'Backlog', 'Medium', 'High');
    await expect(setPriority('High')).rejects.toThrow(/enters the backlog only by an operator decision/);
    expect(puts()).toEqual([]);
  });

  it('refuses to add security to a Bug in the backlog with no decision', async () => {
    ticket('Bug', 'Backlog', 'Medium', 'Medium');
    const { registerEdit } = await import('./edit.js');
    await expect(freshProgram(registerEdit).parseAsync(['node', 'jira', 'edit', 'ACME-1', '--add-labels', 'security']))
      .rejects.toThrow(/enters the backlog only by an operator decision/);
    expect(puts()).toEqual([]);
  });

  it.each([
    ['Bug', 'In Progress', 'High'],
    ['Bug', 'Backlog', 'Low'],
    ['Task', 'Backlog', 'High'],
  ])('lets a %s in %s go to %s', async (type, status, to) => {
    ticket(type, status, 'Medium', to);
    await setPriority(to);
    expect(puts()).toHaveLength(1);
  });

  it('pins the PUT payload: fields.priority = {name}', async () => {
    readBack('Highest');
    const { registerEdit } = await import('./edit.js');
    await freshProgram(registerEdit).parseAsync(['node', 'jira', 'edit', 'ACME-1', '--priority', 'Highest']);
    const put = mockRequest.mock.calls.find((c) => c[0] === 'PUT');
    expect(put?.[1]).toBe('/issue/ACME-1');
    expect(put?.[2]).toEqual({ fields: { priority: { name: 'Highest' } } });
  });

  it('reads the priority back after the PUT and succeeds when it matches', async () => {
    readBack('Highest');
    const { registerEdit } = await import('./edit.js');
    await freshProgram(registerEdit).parseAsync(['node', 'jira', 'edit', 'ACME-1', '--priority', 'highest']);
    const get = mockRequest.mock.calls.find((c) => c[0] === 'GET' && String(c[1]).endsWith('fields=priority'));
    expect(get?.[1]).toBe('/issue/ACME-1?fields=priority');
    const order = mockRequest.mock.calls.map((c) => c[0]);
    expect(order.indexOf('PUT')).toBeGreaterThanOrEqual(0);
    expect(order.indexOf('PUT')).toBeLessThan(order.lastIndexOf('GET'));
    expect(console.log).toHaveBeenCalledWith('ACME-1 edited');
  });

  it('fails naming the priority field when the read-back still shows the old value', async () => {
    readBack('Medium');
    const { registerEdit } = await import('./edit.js');
    await expect(
      freshProgram(registerEdit).parseAsync(['node', 'jira', 'edit', 'ACME-1', '--priority', 'Highest']),
    ).rejects.toThrow(/priority.*Highest.*Medium/s);
    expect(console.log).not.toHaveBeenCalledWith('ACME-1 edited');
  });

  it('control: a --title edit reads back summary only, never priority', async () => {
    mockRequest.mockImplementation(async (method: string) =>
      method === 'GET' ? { fields: { summary: 't' } } : {},
    );
    const { registerEdit } = await import('./edit.js');
    await freshProgram(registerEdit).parseAsync(['node', 'jira', 'edit', 'ACME-1', '--title', 't']);
    const gets = mockRequest.mock.calls.filter((c) => c[0] === 'GET');
    expect(gets).toHaveLength(1);
    expect(gets[0][1]).toBe('/issue/ACME-1?fields=summary');
    expect(String(gets[0][1])).not.toContain('priority');
  });
});
