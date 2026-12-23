// Promise: a CLI version placement files no placement request, or files one the door cannot record as Jira shows it, and the key waits for a ruling nobody writes.
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { ctxFor } from '../commands/release.js';
import { declare, freeze, request, rmRun, state, type Ctx, type JiraPort } from './engine.js';
import { doorJudge } from './door.js';
import { versionWriteSites, WRITER_TABLE } from './version-writes.js';
import { ARRIVAL_SITES, NO_ARRIVAL, fileArrival } from './arrive.js';
import type { IssueSnap, RequestRow } from './types.js';

const REPO = fileURLToPath(new URL('../../../../', import.meta.url));
const SRC = fileURLToPath(new URL('../', import.meta.url));

class FakeJira implements JiraPort {
  async placeBacklog(key: string, target: "Backlog" | "To Do") {
    if ((await this.labels(key)).includes("backlog")) await this.removeLabels(key, ["backlog"]);
    return target;
  }
  fv = new Map<string, string[]>();
  live = new Map<string, IssueSnap>();
  comments = new Map<string, Array<{ id: string; body: string }>>();
  lbl = new Map<string, string[]>();
  async issue(key: string) { return this.live.get(key) ?? null; }
  async newestFixVersionEntry() { return { id: 'create', ts: '' }; }
  async labels(key: string) { return [...(this.lbl.get(key) ?? [])]; }
  async removeLabels(key: string, labels: string[]) { this.lbl.set(key, (this.lbl.get(key) ?? []).filter((x) => !labels.includes(x))); }
  async fixVersions(key: string) { return [...(this.fv.get(key) ?? [])]; }
  async setFixVersion(key: string, op: 'add' | 'remove', v: string) {
    const cur = this.fv.get(key) ?? [];
    this.fv.set(key, op === 'add' ? [...new Set([...cur, v])] : cur.filter((x) => x !== v));
  }
  async findComment(key: string, marker: string) { return this.comments.get(key)?.find((c) => c.body.includes(marker))?.id ?? null; }
  async addComment(key: string, body: string) {
    const id = String(1000 + [...this.comments.values()].flat().length);
    this.comments.set(key, [...(this.comments.get(key) ?? []), { id, body }]);
    return id;
  }
}

let root: string;
const V = 'v1.1.3';
const snap = (key: string, o: Partial<IssueSnap> = {}): IssueSnap =>
  ({ key, status: 'To Do', statusCategory: 'To Do', type: 'Task', priority: 'Medium', fixVersions: [V], resolution: null, sector: 'Ship loop', labels: [], ...o });

function mirror(issues: IssueSnap[], lastSync = new Date().toISOString()) {
  const dir = join(root, 'mirror');
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, '.cursor.json'), JSON.stringify({ lastSync, total: issues.length }));
  for (const i of issues) {
    writeFileSync(join(dir, `${i.key}.md`), [
      '---', `key: "${i.key}"`, `type: "${i.type}"`, `status: "${i.status}"`, `statusCategory: "${i.statusCategory ?? 'To Do'}"`,
      `priority: "${i.priority}"`, `sector: "${i.sector ?? ''}"`, `fixVersions: ${JSON.stringify(i.fixVersions)}`, 'resolution: null',
      'links:', '  blocks: []', '  blocked_by: []', '  relates: []', '---', '', `# ${i.key}`, '',
    ].join('\n'));
  }
}

const rows = (name: string): Array<Record<string, unknown>> => {
  const p = join(root, 'state', 'R1', name);
  return existsSync(p) ? readFileSync(p, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l) as Record<string, unknown>) : [];
};
const requests = () => rows('requests.jsonl');
const latest = () => {
  const m = new Map<string, Record<string, unknown>>();
  for (const r of requests()) m.set(String(r['req']), r);
  return [...m.values()];
};

function declared() {
  const vf = join(root, 'verbatim.txt');
  writeFileSync(vf, 'R1 = v1.1.3\n');
  const c = ctxFor('R1');
  declare(c, { project: 'ACME', versions: [V, 'v1.1.4'], decision: '214', verbatim: 'R1 = v1.1.3', mode: 'observe' });
}

beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), 'arrive-'));
  mkdirSync(join(root, 'conf'));
  writeFileSync(join(root, 'conf', 'himmel.conf'), 'JIRA_PROJECTS=ACME,GAMMA\nJIRA_TEST_PROJECT=HTEST\n');
  vi.stubEnv('HIMMEL_CONFIG_DIR', join(root, 'conf'));
  vi.stubEnv('HIMMEL_JIRA_LIVE_TEST', '');
  vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'state'));
  vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(root, 'keys'));
  vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(root, 'adm.jsonl'));
  vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
  vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
  rmSync(root, { recursive: true, force: true });
});

describe('12509-A1: fileArrival files one placement INTAKE', () => {
  it('files one INTAKE from arrive with the placement evidence and returns ARRIVAL-QUEUED; a repeat returns the same request', () => {
    declared();
    const first = fileArrival('ACME-77', [V], { mechanism: 'hand' });
    expect(first).toEqual([expect.stringMatching(/^ARRIVAL-QUEUED ACME-77 v1\.1\.3 Q-R1-\d+$/)]);
    expect(requests()).toHaveLength(1);
    expect(requests()[0]).toMatchObject({
      verb: 'INTAKE', key: 'ACME-77', from_v: null, to_v: V, from: 'arrive', state: 'open',
      evidence: { rule: 'placement', mechanism: 'hand', filed_at: expect.any(String) },
    });
    expect(fileArrival('ACME-77', [V], { mechanism: 'hand' })).toEqual(first);
    expect(requests()).toHaveLength(1);
  });

  it('files one line per version', () => {
    declared();
    expect(fileArrival('ACME-77', [V, 'v1.1.4'], { mechanism: 'hand' })).toHaveLength(2);
    expect(requests()).toHaveLength(2);
  });

  it('a waiting lane 11 repair INTAKE for the same key and version files nothing and returns ARRIVAL-PENDING naming it', () => {
    declared();
    const r = request(ctxFor('R1'), { verb: 'INTAKE', key: 'ACME-77', from_v: null, to_v: V, why: 'repair', evidence: { rule: 'version-repair', entry: '1' }, from: 'repair' });
    expect(fileArrival('ACME-77', [V], { mechanism: 'hand' })).toEqual([`ARRIVAL-PENDING ACME-77 ${V} ${r.req}: a waiting repair request covers it`]);
    expect(requests()).toHaveLength(1);
  });

  it('a test-project key and an undeclared version file nothing and return ARRIVAL-LEFT-OUT', () => {
    declared();
    expect(fileArrival('HTEST-1', [V], { mechanism: 'hand' })).toEqual([expect.stringMatching(/^ARRIVAL-LEFT-OUT HTEST-1 v1\.1\.3: /)]);
    expect(fileArrival('ACME-77', ['v9.9.9'], { mechanism: 'hand' })).toEqual([expect.stringMatching(/^ARRIVAL-LEFT-OUT ACME-77 v9\.9\.9: /)]);
    expect(requests()).toHaveLength(0);
  });

  it('no declared release files nothing and returns ARRIVAL-LEFT-OUT', () => {
    expect(fileArrival('ACME-77', [V], { mechanism: 'hand' })).toEqual([expect.stringMatching(/^ARRIVAL-LEFT-OUT ACME-77 v1\.1\.3: /)]);
  });

  describe('a filing that fails prints the fix-version re-run, never release request', () => {
    beforeEach(() => { declared(); vi.stubEnv('HIMMEL_RELEASE_MANAGER', '1'); });

    it('with no flag: names jira fix-version <key> --add <v> and the frozen-version hint', () => {
      const [line] = fileArrival('ACME-77', [V], { mechanism: 'hand' });
      expect(line).toMatch(/^ARRIVAL-UNFILED ACME-77 v1\.1\.3: /);
      expect(line).toContain('re-run: jira fix-version ACME-77 --add v1.1.3');
      expect(line).toContain('--gate');
      expect(line).not.toContain('release request');
      expect(requests()).toHaveLength(0);
    });

    it('with a gate: the command ends --gate receipt', () => {
      const [line] = fileArrival('ACME-77', [V], { mechanism: 'hand', gate: 'receipt' });
      expect(line).toMatch(/re-run: jira fix-version ACME-77 --add v1\.1\.3 --gate receipt$/);
      expect(line).not.toContain('release request');
    });

    it('with a chief override: the command carries --chief-override "<reason>"', () => {
      const [line] = fileArrival('ACME-77', [V], { mechanism: 'hand', evidence: { chief_override: 'the release needs it' } });
      expect(line).toMatch(/re-run: jira fix-version ACME-77 --add v1\.1\.3 --chief-override "the release needs it"$/);
    });

    it('a reason with shell metacharacters is single-quoted, so pasting the command expands nothing', () => {
      const [line] = fileArrival('ACME-77', [V], { mechanism: 'hand', evidence: { chief_override: "it's $(id) `id` \"x\"" } });
      expect(line).toMatch(/--chief-override 'it'\\''s \$\(id\) `id` "x"'$/);
    });

    describe('pasting the printed command into bash runs nothing and passes every value through whole', () => {
      const argvOf = (line: string, sentinel: string): string[] => {
        const cmd = line.slice(line.indexOf('re-run: ') + 're-run: '.length);
        const out = execFileSync('bash', ['-c', `jira() { printf '%s\\0' "$@"; }; ${cmd}`], { cwd: root, encoding: 'utf8' });
        expect(existsSync(sentinel), `the command created ${sentinel}`).toBe(false);
        return out.split('\0').slice(0, -1);
      };

      it.each([
        ['a semicolon', (s: string) => `must:O-1;touch ${s}`],
        ['a command substitution', (s: string) => `must:$(touch ${s})`],
        ['a backtick', (s: string) => `must:\`touch ${s}\``],
        ['a single quote', (s: string) => `must:it's;touch ${s}`],
        ['a newline', (s: string) => `must:O-1\ntouch ${s}`],
      ])('a gate with %s', (_name, make) => {
        const sentinel = join(root, 'sentinel');
        const gate = make(sentinel);
        const [line] = fileArrival('ACME-77', [V], { mechanism: 'hand', gate });
        expect(argvOf(line!, sentinel)).toEqual(['fix-version', 'ACME-77', '--add', V, '--gate', gate]);
      });

      it('a key with a shell metacharacter', () => {
        const sentinel = join(root, 'sentinel');
        const key = `ACME-77;touch ${sentinel}`;
        const [line] = fileArrival(key, [V], { mechanism: 'hand', gate: 'receipt' });
        expect(argvOf(line!, sentinel)).toEqual(['fix-version', key, '--add', V, '--gate', 'receipt']);
      });

      it('a chief-override reason with a command substitution beside a plain gate', () => {
        const sentinel = join(root, 'sentinel');
        const reason = `go $(touch ${sentinel})`;
        const [line] = fileArrival('ACME-77', [V], { mechanism: 'hand', gate: 'receipt', evidence: { chief_override: reason } });
        expect(argvOf(line!, sentinel)).toEqual(['fix-version', 'ACME-77', '--add', V, '--gate', 'receipt', '--chief-override', reason]);
      });
    });
  });

  describe('a re-file after a BACKLOG no-change ruling', () => {
    const jira = new FakeJira();
    const ruleAbsent = async () => {
      jira.live.set('ACME-77', snap('ACME-77', { fixVersions: [] }));
      mirror([snap('ACME-77', { fixVersions: [] })]);
      const c: Ctx = { ...ctxFor('R1', join(root, 'mirror')), jira };
      return rmRun(c, doorJudge);
    };

    it('under a later clock files a new open request and returns ARRIVAL-QUEUED naming it, not the ruled one', async () => {
      vi.useFakeTimers({ toFake: ['Date'] });
      vi.setSystemTime(new Date('2026-12-10T10:00:00.000Z'));
      declared();
      const [first] = fileArrival('ACME-77', [V], { mechanism: 'hand' });
      const firstReq = first!.split(' ')[3]!;
      const lines = await ruleAbsent();
      expect(lines.join('\n')).toMatch(/door:placed-absent/);
      vi.setSystemTime(new Date('2026-12-10T10:05:00.000Z'));
      const [again] = fileArrival('ACME-77', [V], { mechanism: 'hand' });
      expect(again).toMatch(/^ARRIVAL-QUEUED ACME-77 v1\.1\.3 Q-R1-\d+$/);
      expect(again!.split(' ')[3]).not.toBe(firstReq);
      expect(latest().filter((r) => r['state'] === 'open')).toHaveLength(1);
    });

    it('under the same fixed clock unchangedRefusal hands back the ruled request: ARRIVAL-UNFILED, never ARRIVAL-QUEUED', async () => {
      vi.useFakeTimers({ toFake: ['Date'] });
      vi.setSystemTime(new Date('2026-12-10T10:00:00.000Z'));
      declared();
      fileArrival('ACME-77', [V], { mechanism: 'hand' });
      await ruleAbsent();
      const [again] = fileArrival('ACME-77', [V], { mechanism: 'hand' });
      expect(again).toMatch(/^ARRIVAL-UNFILED ACME-77 v1\.1\.3: Q-R1-\d+ is .*, not waiting/);
      expect(again).not.toMatch(/^ARRIVAL-QUEUED/);
    });
  });

  it('a chief override beside a waiting console request for another version files its own request, with chief_override and no chief_placement', () => {
    declared();
    request(ctxFor('R1'), { verb: 'INTAKE', key: 'ACME-77', from_v: null, to_v: 'v1.1.4', why: 'console', evidence: {}, from: 'console' });
    const [line] = fileArrival('ACME-77', [V], { mechanism: 'hand', evidence: { chief_override: 'r' } });
    expect(line).toMatch(/^ARRIVAL-QUEUED /);
    const mine = requests().find((r) => r['from'] === 'arrive') as RequestRow | undefined;
    expect(mine?.evidence).toMatchObject({ chief_override: 'r', rule: 'placement' });
    expect(mine?.evidence).not.toHaveProperty('chief_placement');
  });
});

describe('12509-A2: fileArrival, then rm-run, then release state', () => {
  const run = async (withArrival: boolean) => {
    declared();
    const jira = new FakeJira();
    jira.fv.set('ACME-77', [V]);
    jira.live.set('ACME-77', snap('ACME-77'));
    mirror([snap('ACME-77')]);
    const c: Ctx = { ...ctxFor('R1', join(root, 'mirror')), jira };
    freeze(c, { version: V, keys: [], decision: '104', verbatim: 'v1.1.3 frozen' });
    if (withArrival) fileArrival('ACME-77', [V], { mechanism: 'hand' });
    const lines = withArrival ? await rmRun(c, doorJudge) : [];
    const s = state(c);
    const lns = s.version_lines[V];
    if (lns?.status !== 'OK') throw new Error(`lines are ${JSON.stringify(lns)}`);
    return { lines, lns, c };
  };

  it('the key is counted on the last came_in day and in neither unrecorded list, by a door:placed:hand ruling', async () => {
    const { lines, lns } = await run(true);
    expect(lines.join('\n')).toMatch(/ADMIT .* — door:placed:hand:/);
    expect(rows('rulings.jsonl').some((r) => r['ground'] === 'door:placed:hand' && r['phase'] === 'applied')).toBe(true);
    expect(lns.days.at(-1)?.came_in).toBeGreaterThanOrEqual(1);
    expect(lns.unrecorded.open).not.toContain('ACME-77');
    expect(lns.unrecorded.closed).not.toContain('ACME-77');
  });

  it('the same fixture without fileArrival lists the key in unrecorded.open', async () => {
    const { lns } = await run(false);
    expect(lns.unrecorded.open).toContain('ACME-77');
  });
});

describe('12509-S1: every Fix Version writer file is named once', () => {
  const nonTest = (dir: string): string[] => readdirSync(dir, { recursive: true, withFileTypes: true })
    .filter((e) => e.isFile() && /\.(ts|mjs)$/.test(e.name) && !/\.test\.(ts|mjs)$/.test(e.name))
    .map((e) => relative(REPO, join(e.parentPath, e.name)));

  const writers = (): string[] => {
    const fromTable = WRITER_TABLE.map((w) => w.site);
    const scanned = nonTest(SRC).filter((p) => versionWriteSites(readFileSync(join(REPO, p), 'utf8')).length > 0);
    return [...new Set([...fromTable, ...scanned])].sort();
  };

  it('each writer file is in exactly one of ARRIVAL_SITES and NO_ARRIVAL', () => {
    for (const p of writers()) {
      const a = ARRIVAL_SITES.includes(p);
      const n = Object.hasOwn(NO_ARRIVAL, p);
      expect(a !== n, `${p}: in ARRIVAL_SITES=${a}, in NO_ARRIVAL=${n}`).toBe(true);
    }
  });

  it('every ARRIVAL_SITES file calls fileArrival( and every NO_ARRIVAL entry has a reason', () => {
    for (const p of ARRIVAL_SITES) expect(readFileSync(join(REPO, p), 'utf8'), p).toContain('fileArrival(');
    for (const [p, why] of Object.entries(NO_ARRIVAL)) expect(why.length, p).toBeGreaterThan(8);
  });

  it('release.ts, create.ts, version-freeze.ts and transition.ts are in NO_ARRIVAL', () => {
    for (const f of ['release', 'create', 'version-freeze', 'transition']) expect(NO_ARRIVAL, f).toHaveProperty([`scripts/jira/src/commands/${f}.ts`]);
  });

  it('the body of setFixVersion in commands/versions.ts holds no fileArrival(', () => {
    const text = readFileSync(join(SRC, 'commands', 'versions.ts'), 'utf8');
    const at = text.indexOf('export async function setFixVersion');
    expect(at).toBeGreaterThan(-1);
    const rest = text.slice(at + 10);
    const next = rest.search(/\nexport /);
    expect(rest.slice(0, next === -1 ? undefined : next)).not.toContain('fileArrival(');
  });
});
