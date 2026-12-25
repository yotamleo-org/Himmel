// Promise: the sector area list is the user's to shape: it starts as the recommended defaults, a user can add, rename and remove areas (including defaults), bad edits fail closed and leave the config untouched, and every reader sees the customised list.
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { Command } from 'commander';
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { addArea, effectiveAreas, removeArea, renameArea, areasState } from './sector-areas.js';
import { registerSector, runSetup } from './sector-setup.js';
import { SECTORS } from './sector.js';

let home: string;
let cfg: string;
const read = (): { jira?: Record<string, unknown>; other?: unknown } => JSON.parse(readFileSync(cfg, 'utf8'));

beforeEach(() => {
  home = mkdtempSync(join(tmpdir(), 'sector-areas-'));
  mkdirSync(join(home, '.himmel'));
  cfg = join(home, '.himmel', 'config.json');
  vi.stubEnv('HOME', home);
});
afterEach(() => {
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
  rmSync(home, { recursive: true, force: true });
});

describe('sector areas', () => {
  it('seeds from the recommended defaults when never customised', () => {
    expect(effectiveAreas()).toEqual([...SECTORS]);
    expect(areasState().customised).toBe(false);
  });

  it('add stores the full list (defaults plus the new area) and keeps other config keys', () => {
    writeFileSync(cfg, JSON.stringify({ other: 1, jira: { sectorField: 'customfield_1' } }));
    addArea('  Billing  ');
    expect(effectiveAreas()).toEqual([...SECTORS, 'Billing']);
    const c = read();
    expect(c.other).toBe(1);
    expect(c.jira?.sectorField).toBe('customfield_1');
    expect(areasState().customised).toBe(true);
  });

  it('removes a recommended default', () => {
    removeArea('visibility');
    expect(effectiveAreas()).not.toContain('Visibility');
    expect(effectiveAreas()).toHaveLength(SECTORS.length - 1);
  });

  it('renames an area in place, keeping its position', () => {
    renameArea('Deployment', 'Release & deploy');
    const a = effectiveAreas();
    expect(a[SECTORS.indexOf('Deployment')]).toBe('Release & deploy');
  });

  it.each([['', 'blank'], ['   ', 'blank'], ['a,b', 'comma'], ['x'.repeat(61), 'too long']])('refuses a %j name (%s)', (name) => {
    expect(() => addArea(name)).toThrow();
    expect(effectiveAreas()).toEqual([...SECTORS]);
  });

  it('refuses a duplicate add, case-insensitively', () => {
    expect(() => addArea('ship LOOP')).toThrow(/already/i);
  });

  it('refuses removing or renaming an area that is not there', () => {
    expect(() => removeArea('Nope')).toThrow(/no area 'Nope'/i);
    expect(() => renameArea('Nope', 'X')).toThrow(/no area 'Nope'/i);
  });

  it('refuses a rename onto another existing area', () => {
    expect(() => renameArea('Deployment', 'visibility')).toThrow(/already/i);
  });

  it('refuses removing the last area and points at --opt-out', () => {
    for (const s of SECTORS.slice(1)) removeArea(s);
    expect(() => removeArea(SECTORS[0]!)).toThrow(/opt-out/);
    expect(effectiveAreas()).toEqual([SECTORS[0]]);
  });

  it('fails closed on an invalid config and does not overwrite it', () => {
    writeFileSync(cfg, '{not json');
    expect(() => addArea('X')).toThrow(/not valid JSON/);
    expect(readFileSync(cfg, 'utf8')).toBe('{not json');
  });

  it('refuses a malformed stored list instead of guessing', () => {
    writeFileSync(cfg, JSON.stringify({ jira: { sectorAreas: 'oops' } }));
    expect(() => effectiveAreas()).toThrow(/sectorAreas must be/);
  });

  it('setup proposes the customised list unless --sectors overrides it', async () => {
    removeArea('Deployment');
    addArea('Billing');
    const out: string[] = [];
    vi.spyOn(console, 'log').mockImplementation((...a: unknown[]) => void out.push(a.join(' ')));
    await runSetup({ dryRun: true });
    const text = out.join('\n');
    expect(text).toContain('- Billing');
    expect(text).not.toContain('- Deployment');
  });

  it('CLI: areas add / list / remove / rename', async () => {
    const out: string[] = [];
    vi.spyOn(console, 'log').mockImplementation((...a: unknown[]) => void out.push(a.join(' ')));
    const run = async (...args: string[]): Promise<void> => {
      const p = new Command().exitOverride();
      registerSector(p);
      await p.parseAsync(['sector', 'areas', ...args], { from: 'user' });
    };
    await run('add', 'Billing');
    await run('rename', 'Billing', 'Payments');
    await run('remove', 'Visibility');
    out.length = 0;
    await run('list');
    const text = out.join('\n');
    expect(text).toContain('Payments');
    expect(text).not.toContain('Visibility');
    expect(text).toMatch(/customi[sz]ed/);
  });
});
