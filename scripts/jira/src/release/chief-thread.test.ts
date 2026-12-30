import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { afterEach, describe, expect, it } from 'vitest';
import { chiefCall, type ChiefOpts } from './chief-thread.js';
import { AGY_CHIEF_HOME } from './fence-ancestry.js';

const made: string[] = [];
afterEach(() => { for (const d of made.splice(0)) rmSync(d, { recursive: true, force: true }); });

/** A home with T3's database and the chief registry, and a fake process tree given nearest first. */
function machine(chain: Array<[string, ...string[]]>, registry: unknown = REGISTRY): ChiefOpts {
  const root = mkdtempSync(join(tmpdir(), 'chief-thread-'));
  made.push(root);
  const procRoot = join(root, 'proc');
  chain.forEach(([name, ...args], i) => {
    const dir = join(procRoot, String(100 + i));
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, 'status'), `PPid:\t${i + 1 < chain.length ? 101 + i : 0}\n`);
    writeFileSync(join(dir, 'comm'), `${name}\n`);
    writeFileSync(join(dir, 'cmdline'), [name, ...args, ''].join('\0'));
    writeFileSync(join(dir, 'environ'), 'HIMMEL_CONSOLE=1\0');
  });
  mkdirSync(join(root, '.t3', 'userdata'), { recursive: true });
  mkdirSync(join(root, '.himmel', 'state', 'cp'), { recursive: true });
  const db = new DatabaseSync(join(root, '.t3', 'userdata', 'statev2.sqlite'));
  db.exec('CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, active_provider_thread_id TEXT)');
  db.exec('CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, payload_json TEXT)');
  for (const [thread, session] of [['T-chief', 'S-chief'], ['T-worker', 'S-worker']]) {
    db.prepare('INSERT INTO orchestration_v2_projection_threads VALUES (?, ?)').run(thread, `p-${thread}`);
    db.prepare('INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?)').run(`p-${thread}`, JSON.stringify({ nativeThreadRef: { nativeId: session } }));
  }
  db.close();
  if (registry !== null) writeFileSync(join(root, '.himmel', 'state', 'cp', 'chief-target.json'), JSON.stringify(registry));
  return { procRoot, pid: 100, home: root, origin: () => 'git@github.com:Acme/App.git', env: {} };
}

const REGISTRY = { v: 1, chiefs: { now: { mode: 't3', state: 'active', threadId: 'T-chief', nwo: 'acme/app' } } };
const t3 = (session: string): Array<[string, ...string[]]> => [['node'], ['zsh'], ['claude', `--session-id=${session}`], ['t3code']];
const marked = { HIMMEL_CONSOLE: '1' };

describe('chiefCall', () => {
  it('proves the registered chief thread without the variable and names it', () => {
    expect(chiefCall(machine(t3('S-chief')))).toMatchObject({ chief: true, thread: 'T-chief' });
    expect(chiefCall(machine([['node'], ['claude', '--resume', 'S-chief'], ['t3code']]))).toMatchObject({ chief: true });
  });

  it('refuses another T3 thread, also with HIMMEL_CONSOLE=1', () => {
    const call = chiefCall({ ...machine(t3('S-worker')), env: marked });
    expect(call).toMatchObject({ chief: false });
    expect(call.why).toContain('T-worker is not registered');
    expect(chiefCall({ ...machine(t3('S-unknown')), env: marked }).chief).toBe(false);
  });

  it.each<[string, Array<[string, ...string[]]>]>([
    ['a claude started from the chief', [['node'], ['claude', '--session-id=S-worker'], ['zsh'], ['claude', '--session-id=S-chief'], ['t3code']]],
    ['a codex thread', [['node'], ['codex', 'app-server'], ['t3code']]],
    ['a forked session', [['node'], ['claude', '--resume=S-chief', '--fork-session'], ['t3code']]],
    ['two sessions', [['node'], ['claude', '--resume=S-chief', '--session-id=S-chief'], ['t3code']]],
    ['no session', [['node'], ['claude'], ['t3code']]],
  ])('refuses %s', (_name, chain) => {
    expect(chiefCall({ ...machine(chain), env: marked }).chief).toBe(false);
  });

  it.each<[string, unknown, string]>([
    ['is missing', null, 'chief-target.json is missing or unreadable'],
    ['has another version', { ...REGISTRY, v: 2 }, 'chief-target.json is missing or unreadable'],
    ['holds a retired entry', { v: 1, chiefs: { now: { ...REGISTRY.chiefs.now, state: 'retired' } } }, 'not registered'],
    ['names another repository', { v: 1, chiefs: { now: { ...REGISTRY.chiefs.now, nwo: 'acme/else' } } }, 'not registered'],
  ])('refuses when the registry %s, and says why', (_name, registry, why) => {
    const call = chiefCall({ ...machine(t3('S-chief'), registry), env: marked });
    expect(call.chief).toBe(false);
    expect(call.why).toContain(why);
  });

  it("refuses and says why when T3's database or the process tree cannot be read", () => {
    const noDb = machine(t3('S-chief'));
    rmSync(join(noDb.home!, '.t3'), { recursive: true });
    expect(chiefCall({ ...noDb, env: marked })).toMatchObject({ chief: false, why: expect.stringContaining('thread database cannot be read') });
    expect(chiefCall({ ...machine(t3('S-chief')), pid: 999, env: marked })).toEqual({ chief: false, why: 'the process tree cannot be read' });
  });

  it('refuses an Antigravity worker thread of T3, also with the variable, and keeps its chief', () => {
    expect(chiefCall({ ...machine([['node'], ['agy'], ['t3code']]), env: marked }))
      .toEqual({ chief: false, why: 'an Antigravity worker thread of T3 is above the command' });
    const chief = machine([['node'], ['agy', '--gemini-dir', `/x/${AGY_CHIEF_HOME}`], ['t3code']]);
    expect(chiefCall({ ...chief, env: marked })).toEqual({ chief: true, why: 'HIMMEL_CONSOLE=1' });
  });

  it('keeps the variable for a chief outside T3', () => {
    for (const chain of [[['node'], ['claude'], ['tmux']], [['node'], ['zsh'], ['t3code']], [['node'], ['agy'], ['tmux']]] as Array<Array<[string]>>) {
      expect(chiefCall({ ...machine(chain), env: marked })).toEqual({ chief: true, why: 'HIMMEL_CONSOLE=1' });
      expect(chiefCall(machine(chain))).toEqual({ chief: false, why: 'HIMMEL_CONSOLE=1 is not set' });
    }
  });
});
