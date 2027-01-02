// Promise: jira create or edit stops writing the proof lines its flags name, an edit whose read-back lacks the value reports success, or jira get stops printing both fields.
import { describe, it, expect, vi, beforeEach } from 'vitest';
import { Command } from 'commander';

vi.mock('../client.js', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../client.js')>();
  return { ...actual, request: vi.fn() };
});
vi.mock('../breadcrumb.js', () => ({ writeJiraBreadcrumb: vi.fn() }));

import { request } from '../client.js';
import { markdownToAdf } from '../adf.js';
import { applyCreateProofMeta } from '../proof-meta.js';
import { buildEditFields, registerEdit } from './edit.js';
import { registerGet } from './get.js';
import { registerCreate } from './create.js';

const mockRequest = request as unknown as ReturnType<typeof vi.fn>;
const program = (reg: (p: Command) => void): Command => {
  const p = new Command();
  p.exitOverride();
  p.configureOutput({ writeErr: () => {}, writeOut: () => {} });
  reg(p);
  return p;
};
const run = (reg: (p: Command) => void, ...argv: string[]) => program(reg).parseAsync(['node', 'jira', ...argv]);
const writes = () => mockRequest.mock.calls.filter((c) => c[0] !== 'GET');

beforeEach(() => {
  vi.clearAllMocks();
  vi.spyOn(console, 'log').mockImplementation(() => {});
  vi.spyOn(console, 'error').mockImplementation(() => {});
  vi.stubEnv('JIRA_PROJECT_KEY', 'ACME');
});

describe('create flags', () => {
  it.each([
    ['--needs-model-call', 'maybe', /--needs-model-call must be yes or no/],
    ['--needs-model-call', 'true', /--needs-model-call must be yes or no/],
    ['--proof-target', 'vm', /--proof-target must be one of/],
    ['--proof-target', 'SANDBOX', /--proof-target must be one of/],
  ])('refuses %s %s at parse time with no Jira call', async (flag, value, msg) => {
    await expect(run(registerCreate, 'create', '--type', 'Task', '--title', 'T', flag, value)).rejects.toThrow(msg);
    expect(mockRequest).not.toHaveBeenCalled();
  });
});

describe('edit flags', () => {
  it.each([
    ['--needs-model-call', 'maybe', /--needs-model-call must be yes or no/],
    ['--proof-target', 'host', /--proof-target must be one of/],
  ])('refuses %s %s with no Jira call', async (flag, value, msg) => {
    await expect(run(registerEdit, 'edit', 'ACME-1', flag, value)).rejects.toThrow(msg);
    expect(mockRequest).not.toHaveBeenCalled();
  });

  it('counts a proof flag as an edit but sends no field of its own', () => {
    expect(buildEditFields({ proofTarget: 'container' })).toEqual({});
    expect(() => buildEditFields({})).toThrow(/--needs-model-call/);
  });

  it('upserts the lines into the current description and reads them back', async () => {
    let stored: unknown = applyCreateProofMeta(markdownToAdf('Body'), { needsModelCall: true, proofTarget: 'container' });
    mockRequest.mockImplementation(async (method: string, path: string, body?: { fields?: { description?: unknown } }) => {
      if (method === 'PUT') { stored = body?.fields?.description; return {}; }
      if (/fields=description$/.test(path) || /fields=description,labels/.test(path)) return { fields: { description: stored, labels: ['standalone'], issuetype: { name: 'Task' } } };
      return { fields: { description: stored } };
    });
    await run(registerEdit, 'edit', 'ACME-1', '--proof-target', 'microvm');
    expect(writes()).toHaveLength(1);
    const sent = writes()[0]![2] as { fields: { description: { content: Array<{ content: Array<{ text: string }> }> } } };
    expect(sent.fields.description.content.map((n) => n.content[0]!.text)).toEqual(['Body', 'needs_model_call: yes', 'proof_target: microvm']);
  });

  it('fails when the read-back does not carry the requested value', async () => {
    const stale = markdownToAdf('Body');
    mockRequest.mockImplementation(async (method: string) => (method === 'PUT' ? {} : { fields: { description: stale, labels: ['standalone'], issuetype: { name: 'Task' } } }));
    await expect(run(registerEdit, 'edit', 'ACME-1', '--needs-model-call', 'no')).rejects.toThrow(/needs_model_call was not changed/);
  });

  it('fails --proof-target sandbox when the read-back has no proof_target line', async () => {
    const stale = markdownToAdf('Body');
    mockRequest.mockImplementation(async (method: string) => (method === 'PUT' ? {} : { fields: { description: stale, labels: ['standalone'], issuetype: { name: 'Task' } } }));
    await expect(run(registerEdit, 'edit', 'ACME-1', '--proof-target', 'sandbox')).rejects.toThrow(/proof_target was not changed/);
  });

  it('fails when the read-back carries an invalid line for the requested field', async () => {
    const bad = markdownToAdf('Body\n\nproof_target: host');
    mockRequest.mockImplementation(async (method: string) => (method === 'PUT' ? {} : { fields: { description: bad, labels: ['standalone'], issuetype: { name: 'Task' } } }));
    await expect(run(registerEdit, 'edit', 'ACME-1', '--proof-target', 'container')).rejects.toThrow(/proof_target: host/);
  });

  it('does not fail on an invalid line of the field it did not touch', async () => {
    const got = markdownToAdf('Body\n\nneeds_model_call: no\n\nproof_target: host');
    mockRequest.mockImplementation(async (method: string) => (method === 'PUT' ? {} : { fields: { description: got, labels: ['standalone'], issuetype: { name: 'Task' } } }));
    await expect(run(registerEdit, 'edit', 'ACME-1', '--needs-model-call', 'no')).resolves.toBeDefined();
  });
});

describe('get readback', () => {
  const issue = (description: unknown) => ({
    key: 'ACME-1',
    fields: { summary: 'S', status: { name: 'To Do' }, issuetype: { name: 'Task' }, description, labels: [] },
  });

  it('--json surfaces both fields from the body', async () => {
    mockRequest.mockResolvedValue(issue(applyCreateProofMeta(markdownToAdf('Body'), { needsModelCall: true, proofTarget: 'full_vm' })));
    await run(registerGet, 'get', 'ACME-1', '--json');
    const out = JSON.parse(String(vi.mocked(console.log).mock.calls[0]![0]));
    expect(out.proof_meta).toEqual({ needs_model_call: true, proof_target: 'full_vm', invalid: [] });
  });

  it('--json defaults proof_target to sandbox when the body has no lines', async () => {
    mockRequest.mockResolvedValue(issue(markdownToAdf('Body')));
    await run(registerGet, 'get', 'ACME-1', '--json');
    const out = JSON.parse(String(vi.mocked(console.log).mock.calls[0]![0]));
    expect(out.proof_meta).toEqual({ needs_model_call: null, proof_target: 'sandbox', invalid: [] });
  });

  it('text output prints both lines when the body names them, and none otherwise', async () => {
    mockRequest.mockResolvedValue(issue(applyCreateProofMeta(markdownToAdf('Body'), { needsModelCall: false })));
    await run(registerGet, 'get', 'ACME-1');
    const lines = vi.mocked(console.log).mock.calls.map((c) => String(c[0]));
    expect(lines).toContain('Needs model call: no');
    expect(lines).toContain('Proof target: sandbox');
    vi.mocked(console.log).mockClear();
    mockRequest.mockResolvedValue(issue(markdownToAdf('Body')));
    await run(registerGet, 'get', 'ACME-1');
    expect(vi.mocked(console.log).mock.calls.map((c) => String(c[0])).join('\n')).not.toMatch(/Proof target|Needs model call/);
  });

  it('text output prints an explicit sandbox target when the body names no model call', async () => {
    mockRequest.mockResolvedValue(issue(markdownToAdf('Body\n\nproof_target: sandbox')));
    await run(registerGet, 'get', 'ACME-1');
    const lines = vi.mocked(console.log).mock.calls.map((c) => String(c[0]));
    expect(lines).toContain('Proof target: sandbox');
    expect(lines.join('\n')).not.toMatch(/Needs model call/);
  });
});
