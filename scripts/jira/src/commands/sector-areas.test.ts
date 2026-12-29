// Promise: the sector area list is the user's to shape: it starts as the recommended defaults, a user can add, rename and remove areas (including defaults), bad edits fail closed and leave the config untouched, and every reader sees the customised list.
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { Command } from 'commander';
import { spawnSync } from 'node:child_process';
import { chmodSync, cpSync, lstatSync, mkdtempSync, mkdirSync, readFileSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { addArea, effectiveAreas, removeArea, renameArea, areasState } from './sector-areas.js';
import { registerSector, runSetup } from './sector-setup.js';
import { SECTORS, resetSectorCache, resolveSector, sectorOptions } from './sector.js';
import { titleVerdict } from '../plain-block.js';

const audit = createRequire(import.meta.url)('../../../lib/config-audit.cjs') as { lock: (file: string) => void; unlock: (file: string) => void };
const AUDIT_SH = fileURLToPath(new URL('../../../lib/config-audit.sh', import.meta.url));

const PERSON = fileURLToPath(new URL('../../../himmelctl/test/fixtures/operator-proc-clean', import.meta.url));

let home: string;
let cfg: string;
const read = (): { jira?: Record<string, unknown>; other?: unknown } => JSON.parse(readFileSync(cfg, 'utf8'));

beforeEach(() => {
  home = mkdtempSync(join(tmpdir(), 'sector-areas-'));
  mkdirSync(join(home, '.himmel'));
  cfg = join(home, '.himmel', 'config.json');
  vi.stubEnv('HOME', home);
  vi.stubEnv('HIMMELCTL_OPERATOR_PROC', PERSON);
  vi.stubEnv('HIMMEL_PROVENANCE_DIR', join(home, 'provenance'));
  vi.stubEnv('HIMMEL_CONFIG_AUDIT_ENV_FILE', join(home, 'no.env'));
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
    expect(areasState().customised).toBe(false);
  });

  it('refuses removing or renaming an area that is not there', () => {
    expect(() => removeArea('Nope')).toThrow(/no area 'Nope'/i);
    expect(() => renameArea('Nope', 'X')).toThrow(/no area 'Nope'/i);
  });

  it('refuses a rename onto another existing area', () => {
    expect(() => renameArea('Deployment', 'visibility')).toThrow(/already/i);
  });

  it('refuses removing the last area and points at --opt-out', () => {
    writeFileSync(cfg, JSON.stringify({ jira: { sectorAreas: [SECTORS[0]] } }));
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

  it('the title check still only warns when the config file is broken', () => {
    writeFileSync(cfg, '{not json');
    expect(titleVerdict('Task', `${SECTORS[0]}: invoices send`).action).toBe('ok');
    expect(titleVerdict('Task', 'feat: invoices').action).toBe('warn');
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
    out.length = 0;
    await runSetup({ dryRun: true, sectors: 'Only' });
    expect(out.join('\n')).toContain('- Only');
    expect(out.join('\n')).not.toContain('- Billing');
  });

  it('keeps an edit that another writer finished while this one waited for the lock', () => {
    const real = audit.lock;
    vi.spyOn(audit, 'lock').mockImplementationOnce((file) => {
      writeFileSync(cfg, JSON.stringify({ other: 2, jira: { sectorAreas: ['Theirs'] } }));
      real(file);
    });
    addArea('Mine');
    expect(effectiveAreas()).toEqual(['Theirs', 'Mine']);
    expect(read().other).toBe(2);
  });

  it('holds the settings lock until the edit is written, so a second writer is refused', () => {
    const real = audit.unlock;
    let second: number | null = null;
    let written = '';
    vi.spyOn(audit, 'unlock').mockImplementationOnce((file) => {
      second = spawnSync('bash', [AUDIT_SH, 'lock', cfg, '--timeout', '0.2', '--pid', String(process.ppid)], {
        env: { ...process.env, HIMMEL_CONFIG_DIR: join(home, '.himmel') },
      }).status;
      written = readFileSync(cfg, 'utf8');
      real(file);
    });
    addArea('Mine');
    expect(second).toBe(75);
    expect(written).toContain('Mine');
  });

  it.skipIf(process.platform === 'win32').each([0o600, 0o640])('keeps the rights %i of the settings file', (mode) => {
    writeFileSync(cfg, '{}');
    chmodSync(cfg, mode);
    addArea('Billing');
    expect(statSync(cfg).mode & 0o777).toBe(mode);
  });

  it.each(['false', 'null', '[]', '"x"', '5'])('refuses a "jira" section that is %s and writes nothing', (section) => {
    const before = `{"jira":${section}}`;
    writeFileSync(cfg, before);
    expect(() => addArea('X')).toThrow(/"jira" must be a JSON object/);
    expect(readFileSync(cfg, 'utf8')).toBe(before);
  });

  it.each([
    ['renames', () => renameArea('Build  Tools', 'Release  Tools'), [...SECTORS, 'Release Tools']],
    ['removes', () => removeArea('Build  Tools'), [...SECTORS]],
  ])('%s a name typed with doubled spaces', (_, change, after) => {
    writeFileSync(cfg, JSON.stringify({ jira: { sectorAreas: [...SECTORS, 'Build Tools'] } }));
    change();
    expect(effectiveAreas()).toEqual(after);
  });

  it('reads a doubled or padded stored name once, so the list can be repaired', () => {
    writeFileSync(cfg, JSON.stringify({ jira: { sectorAreas: ['Ops', 'ops', ' Billing  desk '] } }));
    expect(effectiveAreas()).toEqual(['Ops', 'Billing desk']);
    removeArea('Billing desk');
    renameArea('ops', 'Platform');
    expect(read().jira?.sectorAreas).toEqual(['Platform']);
  });

  it('a customised list is what create and edit validate against, without asking Jira', async () => {
    vi.stubEnv('JIRA_SECTOR_FIELD', 'customfield_1');
    resetSectorCache();
    addArea('Billing');
    removeArea('Visibility');
    const request = vi.fn();
    const options = await sectorOptions(request);
    expect(resolveSector('billing', options)).toBe('Billing');
    expect(() => resolveSector('Visibility', options)).toThrow(/Unknown sector/);
    expect(titleVerdict('Task', 'Billing: invoices send', options).action).toBe('ok');
    expect(titleVerdict('Task', 'Billing: invoices send').action).toBe('ok');
    expect(titleVerdict('Task', 'Visibility: graphs show').action).toBe('warn');
    expect(request).not.toHaveBeenCalled();
  });

  it('setup says which proposed names create and edit would refuse', async () => {
    addArea('Billing');
    const log = vi.spyOn(console, 'log').mockImplementation(() => {});
    await runSetup({ dryRun: true, sectors: 'billing,Only' });
    const said = log.mock.calls.flat().join('\n');
    log.mockRestore();
    expect(said).toContain('create and edit will refuse: Only.');
  });

  it.each([
    ['add', () => addArea('Payments'), 'Payments', true],
    ['rename', () => renameArea('Visibility', 'Insight'), 'Insight', true],
    ['remove', () => removeArea('Visibility'), 'Visibility', false],
  ])('lets a person %s an area through the settings tool', (_, change, name, there) => {
    writeFileSync(cfg, '{"other":1}');
    change();
    expect(effectiveAreas().includes(name)).toBe(there);
    expect(read().other).toBe(1);
  });

  it('refuses an edit by an agent, writes nothing and names the command to run', () => {
    const agent = join(home, 'agent-proc');
    cpSync(PERSON, agent, { recursive: true });
    writeFileSync(join(agent, 'environ.json'), '{"CLAUDECODE":"1"}');
    vi.stubEnv('HIMMELCTL_OPERATOR_PROC', agent);
    const before = '{"other":1}';
    writeFileSync(cfg, before);
    expect(() => addArea('Billing  desk')).toThrow("jira sector areas add 'Billing desk'");
    expect(() => removeArea('Visibility')).toThrow('jira sector areas remove Visibility');
    expect(() => renameArea('Visibility', 'Insight')).toThrow('jira sector areas rename Visibility Insight');
    expect(readFileSync(cfg, 'utf8')).toBe(before);
  });

  it.each([
    ['add', ['Billing'], 'Billing', true],
    ['rename', ['Deployment', 'Payments'], 'Payments', true],
    ['remove', ['Visibility'], 'Visibility', false],
  ])('CLI: areas %s is what areas list then shows', async (verb, args, name, there) => {
    const out: string[] = [];
    vi.spyOn(console, 'log').mockImplementation((...a: unknown[]) => void out.push(a.join(' ')));
    const run = async (...words: string[]): Promise<void> => {
      const p = new Command().exitOverride();
      registerSector(p);
      await p.parseAsync(['sector', 'areas', ...words], { from: 'user' });
    };
    await run(verb, ...args);
    out.length = 0;
    await run('list');
    const text = out.join('\n');
    expect(text.includes(name)).toBe(there);
    expect(text).toMatch(/customi[sz]ed/);
  });
});
