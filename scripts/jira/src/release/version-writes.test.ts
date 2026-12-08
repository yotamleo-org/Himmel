import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';
import { WRITER_TABLE, versionWriteScope, versionWriteSites } from './version-writes.js';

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
  'scripts/jira/src/release/door.ts',
  'scripts/jira/src/release/lines.ts',
  'scripts/jira/src/mcp.ts',
  'scripts/config-ui/' + 'roadmap.ts',
  'scripts/handover/chief-kit/board.mjs',
  'scripts/handover/chief/' + 'chief.sh',
  'scripts/handover/chief-kit/chain-add.sh',
  'scripts/handover/chief-kit/chain-render.py',
  'scripts/handover/chief-kit/chain-state.mjs',
  'scripts/handover/chief-kit/core-check-batch-cases/suite.sh',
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

function writingFiles(): string[] {
  const root = repoRoot();
  const out = execFileSync('git', ['grep', '-lIE', '[A-Za-z]', '--', 'scripts/'], { cwd: root, encoding: 'utf8', maxBuffer: 1 << 28 });
  return out.split('\n').filter((f) => f && !NOT_SOURCE.test(f) && versionWriteSites(readFileSync(join(root, f), 'utf8')).length > 0).sort();
}

const READ_CALLS: Record<string, string[]> = {
  'scripts/handover/chief-kit/readiness-tools.mjs': [
    "if (!Array.isArray(f.fixVersions) || f.fixVersions.some((v) => typeof v?.name !== 'string')) return null;",
    'fixVersions: f.fixVersions.map((v) => v.name).filter(Boolean),',
    "issue.issue_sha256 = createHash('sha256').update(JSON.stringify([issue.key, issue.summary, issue.status, issue.type, issue.labels, issue.fixVersions, issue.description_sha256])).digest('hex');",
    "const authoritative = ['key', 'status', 'type', 'labels', 'fixVersions', 'description_sha256', 'issue_sha256'];",
  ],
};

const TOKEN = /fix-version|fixVersions|setFixVersion|addFixVersionGated/;

const unlisted = (files: string[]): string[] => files.filter((f) => !WRITER_TABLE.some((w) => w.site === f) && !READ_ONLY.includes(f));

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
  it('every writing file is in the writer table', () => {
    expect(unlisted(writingFiles())).toEqual([]);
  });

  it('a new writing file fails the enumeration', () => {
    expect(unlisted([...writingFiles(), 'scripts/jira/src/commands/new-writer.ts'])).toEqual(['scripts/jira/src/commands/new-writer.ts']);
  });

  it('readiness-tools is exempt call by call, not as a whole file', () => {
    const file = 'scripts/handover/chief-kit/readiness-tools.mjs';
    expect(READ_ONLY).not.toContain(file);
    const hits = readFileSync(join(repoRoot(), file), 'utf8').split('\n').map((l) => l.trim()).filter((l) => TOKEN.test(l));
    expect(hits).toEqual(READ_CALLS[file]);
    expect(versionWriteSites(hits.join('\n'))).toEqual([]);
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
