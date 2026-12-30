import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';
import { FIX_VERSION_TOKEN, WRITER_TABLE, boundWriter, mechanismOf, preRead, readVersionWrites, recordVersionWrite, versionWriteScope, versionWriteSites, type Getter } from './version-writes.js';

const FIXTURES = join(dirname(fileURLToPath(import.meta.url)), 'fixtures', 'repair');

const TOP_KEYS = new Set(['key', 'source', 'journalSynthesized', 'journal', 'changelog']);
const ENTRY_KEYS = new Set(['id', 'created', 'items']);
const FIX_ITEM_KEYS = new Set(['field', 'fromString', 'toString']);

const filesIn = (dir: string): string[] => readdirSync(dir).filter((n) => n.endsWith('.json')).sort();

function authorData(dir: string): string | null {
  for (const name of filesIn(dir)) {
    const text = readFileSync(join(dir, name), 'utf8');
    for (const needle of ['@', 'emailAddress', 'accountId']) if (text.includes(needle)) return `${name}: ${needle}`;
  }
  return null;
}

function outsideAllowlist(dir: string): string | null {
  for (const name of filesIn(dir)) {
    const f = JSON.parse(readFileSync(join(dir, name), 'utf8')) as Record<string, unknown>;
    for (const k of Object.keys(f)) if (!TOP_KEYS.has(k)) return `${name}: top-level ${k}`;
    for (const e of f.changelog as Array<Record<string, unknown>>) {
      for (const k of Object.keys(e)) if (!ENTRY_KEYS.has(k)) return `${name}: entry ${k}`;
      for (const item of e.items as Array<Record<string, unknown>>) {
        if (item.field === 'other') {
          if (Object.keys(item).length !== 1) return `${name}: other item carries ${Object.keys(item).join(',')}`;
        } else if (item.field === 'Fix Version') {
          for (const k of Object.keys(item)) if (!FIX_ITEM_KEYS.has(k)) return `${name}: Fix Version item ${k}`;
        } else return `${name}: item field ${String(item.field)}`;
      }
    }
  }
  return null;
}

describe('repair fixtures', () => {
  it('the six captured tickets are present', () => {
    expect(filesIn(FIXTURES)).toEqual(['ACME-3084.json', 'ACME-6691.json', 'ACME-7044.json', 'ACME-7804.json', 'ACME-8231.json', 'ACME-8706.json']);
  });

  it('fixtures carry no author data', () => {
    expect(authorData(FIXTURES)).toBeNull();
  });

  it('fixtures carry only allowed fields', () => {
    expect(outsideAllowlist(FIXTURES)).toBeNull();
  });

  it('the checks fail on a fixture that does carry author data or another field', () => {
    const dir = mkdtempSync(join(tmpdir(), 'repair-fixtures-'));
    writeFileSync(join(dir, 'ACME-1.json'), JSON.stringify({
      key: 'ACME-1', source: 's', journalSynthesized: false, journal: [],
      changelog: [{ id: '1', created: 'c', author: { emailAddress: 'a' + '@' + 'b.c' }, items: [{ field: 'summary', toString: 'free text' }] }],
    }));
    expect(authorData(dir)).toMatch(/ACME-1\.json/);
    expect(outsideAllowlist(dir)).toBe('ACME-1.json: entry author');
  });
});

const READ_ONLY = [
  'scripts/hooks/block-backend-tier.sh',
  'scripts/jira/src/commands/move.ts',
  'scripts/jira/src/release/arrive.ts',
  'scripts/jira/src/release/decision-apply.ts',
  'scripts/jira/src/release/door.ts',
  'scripts/jira/src/release/lines.ts',
  'scripts/jira/src/mcp.ts',
  'scripts/config-ui/' + 'roadmap.ts',
  'scripts/evidence/drivers/' + 'himmel/12547.sh',
  'scripts/evidence/drivers/' + 'himmel/13085.sh',
  'scripts/evidence/drivers/' + 'himmel/13211.sh',
  'scripts/evidence/drivers/' + 'himmel/13286.sh',
  'scripts/evidence/drivers/' + 'himmel/13910.sh',
  'scripts/evidence/drivers/' + 'himmel/5214.sh',
  'scripts/handover/chief-kit/board.mjs',
  'scripts/handover/chief/' + 'chief.sh',
  'scripts/handover/chief-kit/chain-add.sh',
  'scripts/handover/chief-kit/chain-render.py',
  'scripts/handover/chief-kit/chain-state.mjs',
  'scripts/handover/chief-kit/core-check-batch-cases/suite.sh',
  'scripts/handover/chief-kit/fill_order.py',
  'scripts/handover/chief-kit/intake-backfill.sh',
  'scripts/handover/chief-kit/next-dispatchable.sh',
  'scripts/handover/chief-kit/priority-prune.sh',
  'scripts/handover/chief-kit/readiness.sh',
  'scripts/handover/chief-kit/stuck-scan.sh',
  'scripts/handover/chief-kit/tick.sh',
  'scripts/handover/chief-kit/tracker.py',
  'scripts/handover/chief-kit/version-counts-check.sh',
  'scripts/handover/chief-kit/version-status-audit.sh',
  'scripts/handover/chief-kit/worker-jira-status.sh',
  'scripts/hooks/block-jira-compound-write.sh',
  'scripts/jira/src/commands/get.ts',
  'scripts/jira/src/commands/intake-gate.ts',
  'scripts/jira/src/commands/link.ts',
  'scripts/jira/src/commands/mirror.ts',
  'scripts/jira/src/commands/roadmap.ts',
  'scripts/jira/src/release/engine-core.ts',
  'scripts/jira/src/release/engine.ts',
  'scripts/jira/src/release/go-answer.ts',
  'scripts/jira/src/release/leaks.ts',
  'scripts/jira/src/release/operator-acts.ts',
  'scripts/jira/src/release/reducer.ts',
  'scripts/jira/src/release/release-state.ts',
  'scripts/jira/src/release/repair-run.ts',
  'scripts/jira/src/release/request-queue.ts',
  'scripts/jira/src/release/rm-run.ts',
  'scripts/jira/src/release/rule-apply.ts',
  'scripts/jira/src/release/types.ts',
  'scripts/jira/src/release/version-writes.ts',
  'scripts/lib/tracker.mjs',
];

const NOT_SOURCE = /(\.test\.|\/test-|\.md$|\.patch$|\/fixtures\/|\/tests\/)/;

const repoRoot = (): string => execFileSync('git', ['rev-parse', '--show-toplevel'], { cwd: dirname(fileURLToPath(import.meta.url)), encoding: 'utf8' }).trim();

function repoSources(): Record<string, string> {
  const root = repoRoot();
  const out = execFileSync('git', ['grep', '-lIE', '[A-Za-z]', '--', 'scripts/'], { cwd: root, encoding: 'utf8', maxBuffer: 1 << 28 });
  return Object.fromEntries(out.split('\n').filter((f) => f && !NOT_SOURCE.test(f)).map((f) => [f, readFileSync(join(root, f), 'utf8')]));
}

const READ_CALLS: Record<string, string[]> = {
  'scripts/jira/src/backlog.ts': [
    "const read = () => request<{ fields: { status: { name: string; statusCategory?: { key: string } }; labels: string[]; fixVersions: unknown[] } }>(",
    "'GET', `/issue/${key}?fields=status,labels,fixVersions`,",
    "const backlog = !fields.fixVersions.length && (placement === 'filing' || placement === 'Backlog' || (placement === 'repair' && waiting));",
    "if (placement === 'filing' && fields.fixVersions.length) throw new Error(`${key} already versioned`);",
    "Boolean(fresh.fixVersions.length) !== Boolean(expected.fixVersions.length)) {",
    "if (current.fixVersions.length && current.status.name.toLowerCase() === 'backlog') {",
  ],
  'scripts/handover/chief-kit/readiness-tools.mjs': [
    "if (!Array.isArray(f.fixVersions) || f.fixVersions.some((v) => typeof v?.name !== 'string')) return null;",
    'fixVersions: f.fixVersions.map((v) => v.name).filter(Boolean),',
    "issue.issue_sha256 = createHash('sha256').update(JSON.stringify([issue.key, issue.summary, issue.status, issue.type, issue.labels, issue.fixVersions, issue.description_sha256])).digest('hex');",
    "const authoritative = ['key', 'status', 'type', 'labels', 'fixVersions', 'description_sha256', 'issue_sha256'];",
  ],
};

const TOKEN = FIX_VERSION_TOKEN;

const tokenLines = (text: string): string[] => text.split('\n').map((l) => l.trim()).filter((l) => TOKEN.test(l));

const scrutinised = (text: string): boolean => TOKEN.test(text) || versionWriteSites(text).length > 0;

const namedExempt = (path: string, text: string): boolean => {
  const named = READ_CALLS[path];
  return named !== undefined && tokenLines(text).every((l) => named.includes(l)) && versionWriteSites(text).length === 0;
};

const unclassified = (files: Record<string, string>): string[] => Object.entries(files)
  .filter(([f, text]) => scrutinised(text) && !WRITER_TABLE.some((w) => w.site === f) && !READ_ONLY.includes(f) && !namedExempt(f, text))
  .map(([f]) => f).sort();

describe('versionWriteScope — a test project is not work (I13)', () => {
  let dir: string;
  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), 'vws-test-project-'));
    writeFileSync(join(dir, 'himmel.conf'), 'JIRA_PROJECTS=ACME,GAMMA\nJIRA_TEST_PROJECT=HTEST\n');
    vi.stubEnv('HIMMEL_CONFIG_DIR', dir);
    vi.stubEnv('HIMMEL_JIRA_LIVE_TEST', '');
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    rmSync(dir, { recursive: true, force: true });
  });
  const fix = { fixVersions: [{ name: 'v1' }] };

  it('a Fix Version create and a later Fix Version edit on HTEST-7 write no journal entry', () => {
    expect(versionWriteScope('/rest/api/3', 'POST', '/issue', { fields: { project: { key: 'HTEST' }, ...fix } })).toBeNull();
    expect(versionWriteScope('/rest/api/3', 'PUT', '/issue/HTEST-7', { update: fix })).toBeNull();
  });

  it('control: a ACME Fix Version create and edit are still journalled', () => {
    expect(versionWriteScope('/rest/api/3', 'POST', '/issue', { fields: { project: { key: 'ACME' }, ...fix } })).toEqual({ key: null });
    expect(versionWriteScope('/rest/api/3', 'PUT', '/issue/ACME-7', { update: fix })).toEqual({ key: 'ACME-7' });
  });
});

describe('writer table', () => {
  it('every file with a Fix Version token or a detected write is classified', () => {
    expect(unclassified(repoSources())).toEqual([]);
  });

  it('a new writing file fails the enumeration', () => {
    const file = 'scripts/jira/src/commands/new-writer.ts';
    expect(unclassified({ ...repoSources(), [file]: 'await put(p, { fields: { fixVersions: [{ name: v }] } });' })).toEqual([file]);
  });

  it('j7042a F1: a bare-variable body in a new file fails the inventory', () => {
    const file = 'scripts/jira/src/commands/zz-writer.ts';
    expect(unclassified({ [file]: 'await put(`/issue/${key}`, { fields: { fixVersions: wanted } });' })).toEqual([file]);
  });

  it('j7042a F2/F3: indexed assignment, shorthand, property and multiline shapes are found and fail', () => {
    const shapes = [
      "if (r.fixVersion) fields['fixVersions'] = [{ name: r.fixVersion }];",
      'await put(p, { fields: { fixVersions } });',
      'await put(p, { update: { fixVersions } });',
      'body.fields.fixVersions = list;',
      "await put(p, { 'fixVersions': ops });",
      "payload = {'fields': {'fixVersions': versions}}",
      'const b = {\n  fixVersions:\n    [x],\n};',
      "run('node', [\n  jira,\n  'fix-version', key,\n  '--add', v,\n]);",
    ];
    shapes.forEach((text, i) => {
      expect(versionWriteSites(text), text).not.toEqual([]);
      expect(unclassified({ [`scripts/x/s${i}.ts`]: text })).toEqual([`scripts/x/s${i}.ts`]);
    });
  });

  it('an aliased writer call with no Fix Version token is found and fails the inventory', () => {
    const file = 'scripts/jira/src/commands/zz-alias.ts';
    const text = "const stamp = pick();\nconst w = stamp;\nawait stamp(key);";
    expect(unclassified({ [file]: text })).toEqual([]);
    const aliased = "const { setFixVersion: stamp } = versions;\nawait stamp(key, 'add', v);";
    expect(unclassified({ [file]: aliased })).toEqual([file]);
  });

  it('the token floor holds: a read-only token file stays in scrutiny until classified', () => {
    const file = 'scripts/x/reader.ts';
    expect(versionWriteSites('const n = got.fields.fixVersions.map((v) => v.name);')).toEqual([]);
    expect(unclassified({ [file]: 'const n = got.fields.fixVersions.map((v) => v.name);' })).toEqual([file]);
  });

  it('readiness-tools is exempt call by call, not as a whole file', () => {
    const file = 'scripts/handover/chief-kit/readiness-tools.mjs';
    expect(READ_ONLY).not.toContain(file);
    const text = readFileSync(join(repoRoot(), file), 'utf8');
    expect(tokenLines(text)).toEqual(READ_CALLS[file]);
    expect(versionWriteSites(tokenLines(text).join('\n'))).toEqual([]);
    expect(unclassified({ [file]: text })).toEqual([]);
    expect(unclassified({ [file]: `${text}\nawait put(p, { fields: { fixVersions: wanted } });` })).toEqual([file]);
  });

  it('arrive.ts files a placement request only: its one write-shaped site is the re-run command it prints', () => {
    const file = 'scripts/jira/src/release/arrive.ts';
    const text = readFileSync(join(repoRoot(), file), 'utf8');
    const rerun = 'let line = `jira fix-version ${quoteWord(key)} --add ${quoteWord(v)}`;';
    expect(READ_ONLY).toContain(file);
    expect(tokenLines(text)).toEqual([rerun]);
    expect(versionWriteSites(text)).toEqual([rerun]);
  });

  it('finds a write by what it does: a renamed writer call, a held key, a flag', () => {
    expect(versionWriteSites("import { setFixVersion as stamp } from './versions.js';\nawait stamp(key, 'add', v);")).toEqual(["await stamp(key, 'add', v);"]);
    expect(versionWriteSites("const w = setFixVersion;\nawait w(key, 'add', v);")).toEqual(["await w(key, 'add', v);"]);
    expect(versionWriteSites("const F = 'fixVersions';\nawait put(k, { update: { [F]: [{ add: { name: v } }] } });")).toEqual(['await put(k, { update: { [F]: [{ add: { name: v } }] } });']);
    expect(versionWriteSites('node "$JIRA" edit "$k" --add-fix-version "$v"')).toHaveLength(1);
  });

  it('finds a destructured writer alias and an argv-array CLI write', () => {
    expect(versionWriteSites("const { setFixVersion: stamp } = versions;\nawait stamp(key, 'add', v);")).toEqual(["await stamp(key, 'add', v);"]);
    expect(versionWriteSites("run('node', [jira, 'fix-version', key, '--add', v]);")).toEqual(["run('node', [jira, 'fix-version', key, '--add', v]);"]);
  });

  it('control: a read of the field and an unrelated call are not writes', () => {
    expect(versionWriteSites("const names = got.fields.fixVersions.map((v) => v.name);\nawait stamp(key);\nget(`/issue/${k}?fields=fixVersions`);")).toEqual([]);
  });

  it('create-rules is a journal writer in create.ts with machine false, so a lost record is held for the chief (I9)', () => {
    expect(WRITER_TABLE.filter((w) => w.mechanism === 'create-rules')).toEqual([
      { site: 'scripts/jira/src/commands/create.ts', mechanism: 'create-rules', machine: false },
    ]);
  });

  it('the machine rows are exactly the ten machine mechanisms; hand rows are not machine', () => {
    for (const w of WRITER_TABLE) {
      expect(w.mechanism).toMatch(/^[a-z][a-z-]*$/);
      if (w.mechanism === 'hand') expect(w.machine).toBe(false);
    }
    expect(WRITER_TABLE.filter((w) => w.machine).map((w) => w.mechanism).sort()).toEqual([
      'class-recurrence', 'create-blocker-inherit', 'create-bug-default', 'create-followup', 'create-residual',
      'create-stepdown', 'displace-residual', 'merge-stamp', 'sync-versions', 'transition-stamp',
    ]);
  });
});

describe('a ruling-bound writer', () => {
  const key = 'K-2';
  async function write(writer: string): Promise<Record<string, unknown>> {
    const dir = mkdtempSync(join(tmpdir(), 'vws-bound-'));
    const journal = join(dir, 'version-writes.jsonl');
    let written = false;
    const entry = (id: number, from: string | null, to: string | null) => ({ id: String(id), created: 'c', items: [{ field: 'Fix Version', fromString: from, toString: to }] });
    const get = (async (path: string) => {
      if (path.includes('fields=fixVersions')) return { fields: { fixVersions: written ? [] : [{ name: 'v1' }] } };
      return { total: written ? 2 : 1, maxResults: 100, values: written ? [entry(5001, null, 'v1'), entry(5002, 'v1', null)] : [entry(5001, null, 'v1')] };
    }) as Getter;
    const body = { update: { fixVersions: [{ remove: { name: 'v1' } }] } };
    const req = { apiBase: '/rest/api/3', method: 'PUT', path: `/issue/${key}`, body, writer, get };
    try {
      const pre = await preRead(req, { HIMMEL_VERSION_WRITES: journal });
      if (!pre) throw new Error('the hook did not act');
      written = true;
      await recordVersionWrite(req, {}, pre);
      return readVersionWrites(journal)[0] as unknown as Record<string, unknown>;
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  }

  it('journals the release and the ruling beside the rm-apply mechanism', async () => {
    expect(await write(boundWriter('rm-apply', { release: 'R1', ruling: 'R-R1-0001' }))).toMatchObject({ key, mechanism: 'rm-apply', entry: '5002', release: 'R1', ruling: 'R-R1-0001' });
  });

  it('journals neither for a writer that names none', async () => {
    const row = await write('rm-apply');
    expect(row).toMatchObject({ key, mechanism: 'rm-apply', entry: '5002' });
    expect(row).not.toHaveProperty('release');
    expect(row).not.toHaveProperty('ruling');
  });

  it('reads as the plain mechanism wherever the writer name is compared', () => {
    expect(mechanismOf(boundWriter('rm-apply', { release: 'R1', ruling: 'R-R1-0001' }), {})).toBe('rm-apply');
    expect(mechanismOf('rm-apply', {})).toBe('rm-apply');
  });
});

describe('the readiness tools exemption', () => {
  const file = 'scripts/handover/chief-kit/readiness-tools.mjs';
  const put = "await request('PUT', `/issue/${key}`, { update: { fixVersions: [{ add: { name: v } }] } });";

  it('m19a: a Fix Version write added to the readiness tools is not exempt', () => {
    const text = readFileSync(join(repoRoot(), file), 'utf8');
    expect(unclassified({ [file]: text })).toEqual([]);
    expect(unclassified({ [file]: `${text}\n${put}` })).toEqual([file]);
  });

  it('m19ctl: the same write in an unlisted file is not exempt either', () => {
    expect(unclassified({ 'scripts/x/other.mjs': put })).toEqual(['scripts/x/other.mjs']);
  });
});
