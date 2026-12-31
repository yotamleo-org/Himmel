// Promise: 002 rows survive, the first post-merge contract wins and replay never reopens a merged slice.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as D from '../db.mjs';

const state = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const base = path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(base, { recursive: true, mode: 0o700 });
function fixture(t, pending = false) {
  const scratch = fs.mkdtempSync(path.join(base, 'state-merges.'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const root = path.join(scratch, 'db'), home = path.join(scratch, 'home');
  fs.mkdirSync(home, { mode: 0o700 });
  fs.mkdirSync(root, { mode: 0o700 });
  const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: scratch, HIMMEL_STATE_DB_DIR: root, TICKET_STATUS_STATE_DIR: home, GH_REPO: 'Acme/Primary' };
  const cli = (...args) => spawnSync(process.execPath, [path.join(state, 'himmel-state.mjs'), ...args], { env, encoding: 'utf8' });
  const ok = (...args) => { const r = cli(...args); assert.equal(r.status, 0, r.stderr + r.stdout); return r.stdout; };
  const file = path.join(root, 'himmel-state.db');
  if (pending) {
    D.resolveRoot({ env, create: true });
    const db = D.openWriter(file, { create: true });
    const dir = path.join(scratch, 'old');
    fs.mkdirSync(dir);
    for (const name of ['001-v1.sql', '002-rows.sql']) fs.copyFileSync(path.join(state, 'schema', name), path.join(dir, name));
    D.migrate(db, { dir });
    D.transact(db, (tx) => tx.append({ kind: 'state.enable', subject: 'state', actor: 't', actor_role: 'system', trust: 'system', body: { generation: 1, scopes: [] } }), { lifecycle: true });
    db.close();
  } else ok('enable');
  const q = (sql) => { const db = D.openReader(file); try { return db.prepare(sql).all().map((r) => ({ ...r })); } finally { db.close(); } };
  const log = path.join(home, 'status-events.jsonl');
  const append = (...rows) => fs.appendFileSync(log, rows.map((r) => JSON.stringify(r) + '\n').join(''));
  const replay = () => { const dir = path.join(scratch, 'ledger'); ok('export', dir); assert.match(ok('rebuild', dir), /zero differences/); };
  return { cli, ok, q, append, log, replay, file, env };
}

const row = { event: 'merge', key: 'ACME-8202', pr: '4313', head: 'a'.repeat(40), ts: '2026-12-01T12:00:00Z', result: 'pending', stage: 'pre-jira', contract: 'no', remaining_text: 'Finish the second list' };
const slice = ['slice', 'add', 'ACME-8202', 'C1a', 'import the list'];

test('a later feed resolves the intent before its cursor and keeps the first merge', (t) => {
  const f = fixture(t);
  f.append({ ...row, repo: 'Acme/Other', stage: 'pre-merge' });
  f.ok('ingest', '--json');
  assert.equal(f.q('SELECT * FROM merges').length, 0);
  f.append(row);
  f.ok('ingest', '--json');
  f.append({ ...row, stage: undefined, result: 'noop', contract: 'yes', slice: 'wrong' });
  f.ok('ingest', '--json');
  assert.deepEqual(f.q('SELECT repo, remaining FROM merges'), [{ repo: 'acme/other', remaining: row.remaining_text }]);
  assert.equal(f.q('SELECT * FROM slices').length, 0);
  assert.equal(f.q("SELECT * FROM events WHERE kind='merge.recorded'").length, 2);
  f.replay();
});

test('history accepts only confirmed intents and names an unreadable PR before retry', (t) => {
  const f = fixture(t);
  const stub = path.join(f.env.HOME, 'reader.sh');
  f.env.MERGE_ROWS_GH = 'bash ' + stub;
  f.append({ ...row, repo: 'Acme/Example', stage: 'pre-merge' });
  fs.writeFileSync(stub, 'exit 1\n');
  const failed = f.cli('import', 'merges', f.log);
  assert.equal(failed.status, 1);
  assert.match(failed.stderr, /PR 4313 unreadable/);
  assert.equal(f.q('SELECT * FROM merges').length, 0);
  fs.writeFileSync(stub, 'echo MERGED ' + row.head + '\n');
  f.ok('import', 'merges', f.log);
  assert.deepEqual(f.q('SELECT repo FROM merges'), [{ repo: 'acme/example' }]);
  f.replay();
});

test('002 accepts rows while 003 is pending and migrates once without losing them', (t) => {
  const f = fixture(t, true);
  f.ok('row', 'open', JSON.stringify({ type: 'question', role: 'chief', actor: 't', data: { text: 'Ready?' } }));
  f.append(row, { event: 'hold', result: 'moved', key: row.key, ts: row.ts, owner: 'operator', reason: 'needs a review' });
  f.ok('ingest', '--json');
  assert.equal(f.q('SELECT * FROM merges').length, 0);
  assert.equal(f.q('SELECT * FROM ticket_holds').length, 1);
  assert.equal(f.cli(...slice).status, 3);
  assert.match(f.ok('migrate', 'pending'), /003-merges-slices.sql/);
  assert.equal(f.ok('migrate', 'pending'), '');
  assert.equal(f.q('SELECT count(*) n FROM rows')[0].n, 1);
  assert.equal(f.q('SELECT count(*) n FROM event_kinds WHERE since_schema=3')[0].n, 2);
  f.ok('import', 'merges', f.log);
  assert.equal(f.q('SELECT * FROM merges').length, 1);
  f.replay();
});

test('secret-shaped remaining work reaches neither the ledger nor the projection', (t) => {
  const f = fixture(t);
  const value = 'ghp_' + crypto.randomBytes(18).toString('hex');
  f.append({ ...row, repo: 'Acme/Example', remaining_text: 'check ' + value },
    { event: 'hold', result: 'moved', key: row.key, ts: row.ts, owner: 'operator', reason: 'needs a review' },
    { ...row, pr: '4400', repo: 'Acme/Example', contract: 'yes' });
  const feed = f.cli('ingest', '--json');
  assert.equal(feed.status, 0);
  assert.equal(f.q('SELECT * FROM ticket_holds').length, 1);
  assert.deepEqual(f.q('SELECT number FROM merges'), [{ number: 4400 }]);
  assert.equal(f.q("SELECT * FROM events WHERE kind='shadow.diff' AND json_extract(body,'$.detail')='merge-secret'").length, 1);
  assert.equal(f.q("SELECT offset FROM cursor WHERE source='status-log'")[0].offset, fs.statSync(f.log).size);
  const history = f.cli('import', 'merges', f.log);
  assert.notEqual(history.status, 0);
  assert.ok(!(feed.stderr + feed.stdout + history.stderr + history.stdout).includes(value));
  assert.equal(f.q("SELECT * FROM events WHERE kind='merge.recorded'").length, 1);
  f.replay();
});

test('rebase keeps a prior intent, short text and the known repository', (t) => {
  const f = fixture(t);
  f.append({ ...row, stage: 'pre-merge', repo: 'Acme/Other' });
  f.ok('ingest', '--json');
  f.append({ ...row, remaining_text: 'Add tests' });
  f.ok('source', 'rebase', 'status-log', 'fixture');
  const [merge] = f.q('SELECT repo, remaining FROM merges');
  assert.equal(merge.repo, 'acme/other');
  assert.match(merge.remaining, /Add tests/);
  f.replay();
});

test('ambiguous intents and unknown outcomes never block a slice', (t) => {
  const f = fixture(t);
  f.append({ ...row, stage: 'pre-merge', repo: 'Acme/One' }, { ...row, stage: 'pre-merge', repo: 'Acme/Two' },
    { ...row, slice: 'one' }, { ...row, pr: '12', repo: 'Acme/One', stage: undefined, result: 'nonsense', slice: 'two' });
  f.ok('ingest', '--json');
  assert.equal(f.q('SELECT * FROM v_dispatch_blocked').length, 0);
  assert.equal(f.q("SELECT * FROM events WHERE kind='shadow.diff' AND json_extract(body,'$.detail')='merge-ambiguous'").length, 1);
  assert.notEqual(f.cli('import', 'merges', f.log).status, 0);
  assert.equal(f.q('SELECT * FROM merges').length, 0);
});

test('a later retry never changes the first contract or invents a second repo across feed boundaries', (t) => {
  for (const split of [false, true]) {
    const f = fixture(t);
    f.append({ ...row, repo: 'Acme/Other', stage: undefined, result: 'noop' });
    if (split) f.ok('ingest', '--json');
    f.append({ ...row, repo: 'acme/other', slice: 'retry', contract: 'yes' });
    if (split) f.ok('ingest', '--json');
    f.append({ ...row, result: 'noop', stage: undefined, contract: 'yes' });
    f.ok('ingest', '--json');
    const first = [{ repo: 'acme/other', contract: 'no', slice: null }];
    assert.deepEqual(f.q('SELECT repo, contract, slice FROM merges'), first);
    assert.equal(f.q('SELECT * FROM slices').length, 0);
    f.ok('import', 'merges', f.log);
    assert.deepEqual(f.q('SELECT repo, contract, slice FROM merges'), first);
    f.replay();
  }
});

test('a second head for the same repository, PR and ticket keeps the first merge', (t) => {
  const f = fixture(t);
  const first = { ...row, repo: 'Acme/Widgets', slice: 'C1a' };
  const second = { ...first, head: 'b'.repeat(40), contract: 'yes', remaining_text: undefined, slice: 'C1b' };
  f.append(first, second);
  f.ok('ingest', '--json');
  assert.deepEqual(f.q("SELECT json_extract(body, '$.sha') AS sha FROM events WHERE kind='merge.recorded' ORDER BY id"),
    [{ sha: first.head }, { sha: second.head }]);
  assert.deepEqual(f.q('SELECT sha, contract, remaining, slice FROM merges'),
    [{ sha: first.head, contract: 'no', remaining: row.remaining_text, slice: first.slice }]);
  assert.deepEqual(f.q('SELECT slice FROM v_dispatch_blocked'), [{ slice: first.slice }]);
  f.replay();
});

test('a malformed repository never selects the primary checkout or stalls a later merge', (t) => {
  const f = fixture(t);
  f.append({ ...row, repo: false }, { ...row, repo: 'Acme/' + 'a'.repeat(1024), pr: '2' },
    { ...row, repo: 'Acme/Other', pr: '3' });
  f.ok('ingest', '--json');
  assert.deepEqual(f.q('SELECT repo, number FROM merges'), [{ repo: 'acme/other', number: 3 }]);
  assert.equal(f.q("SELECT * FROM events WHERE kind='shadow.diff' AND json_extract(body,'$.detail')='merge-invalid-repo'").length, 2);
  assert.notEqual(f.cli('import', 'merges', f.log).status, 0);
});

test('#4313 keeps pre-Jira text through a later result, both feeds, both backfills and rebuild', (t) => {
  const f = fixture(t);
  f.append({ ...row, repo: 'Acme/Widgets', stage: 'pre-merge' }, row, { ...row, result: 'noop', stage: undefined, contract: 'yes' });
  f.ok('ingest', '--json');
  const want = [{ repo: 'acme/widgets', number: 4313, remaining: row.remaining_text }];
  const query = 'SELECT repo, number, remaining FROM v_partial_merges';
  assert.deepEqual(f.q(query), want);
  f.ok('ingest', '--json');
  f.ok('import', 'merges', f.log);
  const count = f.q("SELECT count(*) n FROM events WHERE kind='merge.recorded'");
  f.ok('import', 'merges', f.log);
  assert.deepEqual(f.q("SELECT count(*) n FROM events WHERE kind='merge.recorded'"), count);
  assert.deepEqual(f.q(query), want);
  f.replay();
});

test('a completing PR leaves the earlier partial merge in the ticket history', (t) => {
  const f = fixture(t);
  const partial = { ...row, repo: 'Acme/Widgets' };
  f.append(partial);
  f.ok('ingest', '--json');
  f.append({ ...partial, pr: '4400', head: 'b'.repeat(40), contract: 'yes', remaining_text: undefined });
  f.ok('ingest', '--json');
  assert.deepEqual(f.q('SELECT ticket, number, contract FROM merges ORDER BY number'),
    [{ ticket: row.key, number: 4313, contract: 'no' }, { ticket: row.key, number: 4400, contract: 'yes' }]);
  assert.deepEqual(f.q('SELECT ticket, number, remaining FROM v_partial_merges'),
    [{ ticket: row.key, number: 4313, remaining: row.remaining_text }]);
  f.replay();
});

test('adding the same open slice is a no-op and a different spec conflicts', (t) => {
  const f = fixture(t);
  f.ok(...slice);
  const events = f.q('SELECT id FROM events ORDER BY id');
  assert.equal(f.q("SELECT count(*) n FROM events WHERE kind='slice.added'")[0].n, 1);
  f.ok(...slice);
  assert.deepEqual(f.q('SELECT id FROM events ORDER BY id'), events);
  const conflict = f.cli(...slice.slice(0, -1), 'another spec');
  assert.equal(conflict.status, 4);
  assert.match(conflict.stderr, /different spec/);
  assert.deepEqual(f.q('SELECT spec, state FROM slices'), [{ spec: slice[4], state: 'open' }]);
  f.replay();
});

test('#4379 names a merged slice, keeps the feed lease and cannot be reopened', (t) => {
  const f = fixture(t);
  const db = D.openWriter(f.file);
  try {
    D.acquireLease(db, 'test-run');
    f.ok(...slice);
    assert.ok(db.prepare("SELECT 1 FROM cache_meta WHERE key='lease'").get());
  } finally { db.close(); }
  f.append({ ...row, repo: 'Acme/Example', pr: '4379', slice: 'C1a', remaining_text: undefined });
  f.ok('import', 'merges', f.log, '--dry-run');
  assert.equal(f.q('SELECT * FROM merges').length, 0);
  f.ok('import', 'merges', f.log);
  f.ok('import', 'merges', f.log);
  f.ok('ingest', '--json');
  f.ok('ingest', '--json');
  assert.deepEqual(f.q('SELECT spec, state, pr FROM slices'), [{ spec: slice[4], state: 'merged', pr: 4379 }]);
  const refusal = f.cli(...slice);
  assert.equal(refusal.status, 4);
  assert.match(refusal.stderr, /4379/);
  assert.match(f.q('SELECT why FROM v_dispatch_blocked')[0].why, /4379/);
  assert.match(f.q('SELECT remaining FROM merges')[0].remaining, /4379/);
  f.replay();
});

test('feed ignores intent and cancellation, keeps repository identity and infers only a missing repo', (t) => {
  const f = fixture(t);
  f.append({ ...row, stage: 'pre-merge', pr: '1' }, { ...row, result: 'not-merged', pr: '2' },
    { ...row, repo: 'ACME/One', slice: 'two' }, { ...row, repo: 'Acme/Two' },
    { ...row, key: 'ACME-7308', pr: '3', contract: 'yes' });
  f.ok('ingest', '--json');
  assert.deepEqual(f.q('SELECT repo FROM merges ORDER BY repo').map((r) => r.repo), ['acme/one', 'acme/primary', 'acme/two']);
  assert.deepEqual(f.q('SELECT ticket,slice FROM v_dispatch_blocked'), [{ ticket: row.key, slice: 'two' }]);
  assert.equal(f.q("SELECT count(*) n FROM events WHERE kind='merge.recorded' AND json_extract(body,'$.repo_inferred')=1")[0].n, 1);
  f.replay();
});

function github(t) {
  const f = fixture(t);
  const dir = fs.mkdtempSync(path.join(base, 'state-merged.'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const calls = path.join(dir, 'calls'), list = path.join(dir, 'list'), rc = path.join(dir, 'rc'), cursor = path.join(dir, 'cursor');
  const gh = path.join(dir, 'gh');
  fs.writeFileSync(gh, `#!/usr/bin/env bash\necho "$*" >>'${calls}'\ncat '${list}'\nexit "$(cat '${rc}')"\n`, { mode: 0o755 });
  f.env.STATE_FEED_GH_READ = gh;
  const answer = (prs, code = 0) => { fs.writeFileSync(list, JSON.stringify(prs)); fs.writeFileSync(rc, String(code)); };
  const feed = () => f.cli('import', 'github-merges', dir, cursor);
  const asked = () => fs.readFileSync(calls, 'utf8').trim().split('\n');
  return { ...f, answer, feed, asked, cursor };
}
const pr = (number, title) => ({ number, title, mergeCommit: { oid: String(number % 10).repeat(40) }, mergedAt: '2026-12-30T22:00:00Z' });

test('the feed backfills GitHub merges with one call, and a second run writes nothing', (t) => {
  const f = github(t);
  f.append({ ...row, repo: 'Acme/Primary', key: 'ACME-1', pr: '1', result: 'noop', stage: undefined, contract: 'yes' });
  f.ok('ingest', '--json');
  f.answer([pr(1, 'fix: [ACME-1] older'), { ...pr(2, 'fix(a): [acme-2] newer'), body: 'completes-ticket: no' }, pr(3, 'chore: no ticket')]);
  assert.equal(f.feed().status, 0);
  assert.equal(f.asked().length, 1);
  assert.match(f.asked()[0], /--state merged --search merged:>=2026-12-30T21:08:00Z/);
  assert.deepEqual(f.q('SELECT repo, number, ticket, sha, contract FROM merges ORDER BY number'), [
    { repo: 'acme/primary', number: 1, ticket: 'ACME-1', sha: 'a'.repeat(40), contract: 'yes' },
    { repo: 'acme/primary', number: 2, ticket: 'ACME-2', sha: '2'.repeat(40), contract: 'no' },
  ]);
  assert.match(f.q('SELECT remaining FROM v_partial_merges')[0].remaining, /PR #2 does not complete/);
  const events = f.q('SELECT count(*) n FROM events');
  assert.equal(f.feed().status, 0);
  assert.deepEqual(f.q('SELECT count(*) n FROM events'), events);
  f.append({ ...row, repo: 'Acme/Primary', key: 'ACME-2', pr: '2', result: 'noop', stage: undefined, contract: 'yes' });
  f.ok('ingest', '--json');
  assert.deepEqual(f.q('SELECT sha, contract, remaining FROM merges WHERE number=2'), [{ sha: '2'.repeat(40), contract: 'yes', remaining: null }]);
  const own = { ...row, repo: 'Acme/Primary', key: 'ACME-4', pr: '4', result: 'noop', stage: undefined, remaining_text: 'unknown: the parser is left' };
  f.append(own);
  f.ok('ingest', '--json');
  f.append({ ...own, contract: 'yes' });
  f.ok('ingest', '--json');
  assert.deepEqual(f.q('SELECT remaining FROM merges WHERE number=4'), [{ remaining: own.remaining_text }]);
  f.replay();
});

test('each repository keeps its own place', (t) => {
  const f = github(t);
  f.answer([]);
  assert.equal(f.feed().status, 0);
  f.env.GH_REPO = 'Acme/Second';
  assert.equal(f.feed().status, 0);
  assert.match(f.asked()[1], /--repo acme\/second .*merged:>=2026-12-30T21:08:00Z/);
});

test('a failed GitHub call writes nothing', (t) => {
  const f = github(t);
  f.answer([pr(2, 'fix: [ACME-2] newer')], 1);
  const events = f.q('SELECT count(*) n FROM events');
  const r = f.feed();
  assert.match(r.stderr, /no list of merged pull requests/);
  assert.deepEqual(f.q('SELECT count(*) n FROM events'), events);
  assert.equal(fs.existsSync(f.cursor), false);
});

test('a full page halves the span and moves on only past a whole one', (t) => {
  const f = github(t);
  f.answer(Array.from({ length: 100 }, (_, i) => pr(i + 1, 'chore: no ticket')));
  assert.equal(f.feed().status, 0);
  const first = JSON.parse(fs.readFileSync(f.cursor, 'utf8'))['acme/primary'];
  assert.equal(first.since, '2026-12-30T21:08:00Z');
  f.answer([pr(2, 'fix: [ACME-2] newer')]);
  assert.equal(f.feed().status, 0);
  assert.ok(f.asked()[1].includes(`merged:${first.since}..${first.until}`));
  const { since, until } = JSON.parse(fs.readFileSync(f.cursor, 'utf8'))['acme/primary'];
  assert.deepEqual({ since, until }, { since: first.until, until: undefined });
});

function tickets(t, issues, project = 'ACME') {
  const f = github(t);
  const dir = path.dirname(f.cursor), file = (name) => path.join(dir, name);
  const read = (name) => (fs.existsSync(file(name)) ? fs.readFileSync(file(name), 'utf8').trim().split('\n') : []);
  const open = (...titles) => fs.writeFileSync(file('open'), JSON.stringify(titles.map((title) => ({ title }))));
  const say = (next) => fs.writeFileSync(file('issues'), JSON.stringify(next));
  fs.writeFileSync(file('gh'), `#!/usr/bin/env bash\ncase "$*" in *'--state open'*) cat '${file('open')}' ;; *) cat '${file('list')}' ;; esac\n`, { mode: 0o755 });
  fs.writeFileSync(file('jira.mjs'), `import fs from 'node:fs';
const [op, key, ...rest] = process.argv.slice(2);
const all = JSON.parse(fs.readFileSync(${JSON.stringify(file('issues'))}, 'utf8')), it = all[key];
if (op !== 'get' && op !== 'comments') fs.appendFileSync(${JSON.stringify(file('writes'))}, [op, key, ...rest].join(' ') + '\\n');
if (!it || it.refuse === op) { console.error('refused: ' + key); process.exit(4); }
if (op === 'get') console.log(JSON.stringify({ fields: { status: { statusCategory: { key: it.done ? 'done' : 'new' } }, issuetype: { name: it.type ?? 'Task' }, labels: it.labels ?? [] } }));
if (op === 'comments') console.log(it.line ?? '');
if (op === 'comment' && it.mute) { it.line = rest.join(' '); it.mute = false; fs.writeFileSync(${JSON.stringify(file('issues'))}, JSON.stringify(all)); console.error('no answer'); process.exit(1); }
if (op === 'transition') { it.done = true; fs.writeFileSync(${JSON.stringify(file('issues'))}, JSON.stringify(all)); if (it.lost) { console.error('no answer'); process.exit(1); } }
`);
  fs.writeFileSync(file('status.sh'), `echo "status $*" >>'${file('writes')}'\n[ ! -e '${file('warn')}' ] || { rm '${file('warn')}'; echo 'WARN worker-jira-status: not synced' >&2; }\n`);
  Object.assign(f.env, { STATE_FEED_JIRA: file('jira.mjs'), STATE_FEED_TICKET_STATUS: file('status.sh') }, project ? { JIRA_PROJECT_KEY: project } : {});
  open();
  say(issues);
  f.answer([]);
  assert.equal(f.feed().status, 0);
  const merge = (...prs) => { f.answer(prs.map((p) => ({ ...p, mergedAt: p.at ?? new Date(Date.now() + 1000 + p.number).toISOString() }))); const r = f.feed(); assert.equal(r.status, 0, r.stderr); return r; };
  return { ...f, open, say, merge, writes: () => read('writes'), todo: () => Object.keys(JSON.parse(fs.readFileSync(f.cursor, 'utf8'))['acme/primary'].todo) };
}
const done = (n, number) => [`transition ACME-${n} Done --no-version`, `comment ACME-${n} Done with PR #${number}.`];

test('a merge without a word moves the tickets at the head of its title to Done, once', (t) => {
  const f = tickets(t, { 'ACME-1': {}, 'ACME-2': {}, 'ACME-3': {} });
  f.merge(pr(11, 'fix(a): [ACME-1] [ACME-2] follows [ACME-3]'));
  assert.deepEqual(f.writes(), [...done(1, 11), ...done(2, 11)]);
  f.merge(pr(11, 'fix(a): [ACME-1] [ACME-2] follows [ACME-3]'));
  assert.equal(f.writes().length, 4);
  assert.deepEqual(f.ok('merges').trim().split('\n'), ['ACME-1\t11\tcloses', 'ACME-2\t11\tcloses', 'ACME-3\t11\t-']);
  f.replay();
});

test('a merge that leaves a part, or a revert, only asks for the state of its ticket', (t) => {
  const f = tickets(t, Object.fromEntries([1, 2, 3, 4, 5, 12].map((n) => [`ACME-${n}`, {}])));
  f.merge({ ...pr(11, 'fix: [ACME-1] a'), body: 'Text\n\n**completes-ticket:** no. The page is left.' }, { ...pr(12, 'fix: [ACME-2] b'), body: 'This is part of ACME-2.' },
    pr(13, 'Revert "fix: [ACME-3] c"'), { ...pr(14, 'fix: [ACME-4] d'), body: 'completes-ticket: yes\n\nRemaining: a look at the page.\n\nNo recording. Part of ACME-40, and part of the plan.' },
    { ...pr(15, 'fix: [ACME-12] e'), body: 'The page shows the line `completes-ticket: no` too.\n\nRemaining: none here.' }, { ...pr(16, 'fix: [ACME-5] f'), body: '- Remaining: the second page.' });
  const sweep = (n) => `status ACME-${n} --event sweep --repo acme/primary`;
  assert.deepEqual(f.writes(), [sweep(1), sweep(2), sweep(3), ...done(4, 14), ...done(12, 15), sweep(5)]);
  assert.deepEqual(f.todo(), []);
});

test('an operator label, an Epic and a closed ticket are left alone', (t) => {
  const f = tickets(t, { 'ACME-1': { labels: ['x', 'operator-directed'] }, 'ACME-2': { type: 'Epic' }, 'ACME-3': { done: true }, 'ACME-4': { labels: ['operator-directed'] } });
  f.merge(pr(11, 'fix: [ACME-1] [ACME-2] [ACME-3] a'), { ...pr(12, 'fix: [ACME-4] b'), body: 'completes-ticket: no' }, pr(13, 'fix: [OTHER-5] c'));
  assert.deepEqual(f.writes(), []);
  assert.deepEqual(f.todo(), []);
});

test('a key later in the title, an unfinished rest and a marked-up part do not close a ticket', (t) => {
  const f = tickets(t, Object.fromEntries([1, 2, 3, 4].map((n) => [`ACME-${n}`, {}])));
  f.merge(pr(11, 'docs: explain the workaround for [ACME-1]'), { ...pr(12, 'fix: [ACME-2] b'), body: 'Remaining: none of the pages has moved.' }, { ...pr(13, 'fix: [ACME-3] c'), body: 'This is part\nof **ACME-3**.' },
    { ...pr(14, 'fix: [ACME-4] d'), body: 'Remaining: nothing left, except the page.' });
  assert.deepEqual(f.writes(), [2, 3, 4].map((n) => `status ACME-${n} --event sweep --repo acme/primary`));
});

test('a close whose answer was lost still gets its line, and the open list is read before the merged one', (t) => {
  const f = tickets(t, { 'ACME-1': { lost: true }, 'ACME-2': { refuse: 'transition' } });
  const asks = path.join(path.dirname(f.cursor), 'asks'), gh = path.join(path.dirname(f.cursor), 'gh');
  fs.writeFileSync(gh, fs.readFileSync(gh, 'utf8').replace('\n', `\necho "$*" >>'${asks}'\n`));
  f.merge(pr(11, 'fix: [ACME-1] a'), pr(12, 'fix: [ACME-2] b'));
  assert.deepEqual(fs.readFileSync(asks, 'utf8').match(/--state \w+/g), ['--state open', '--state merged']);
  f.say({ 'ACME-1': { done: true }, 'ACME-2': { done: true } });
  const before = f.writes().length;
  f.merge();
  assert.deepEqual(f.writes().slice(before), [done(1, 11)[1]]);
  assert.deepEqual(f.todo(), []);
});

test('a line whose answer was lost is not written a second time', (t) => {
  const f = tickets(t, { 'ACME-1': { mute: true } });
  f.merge(pr(11, 'fix: [ACME-1] a'));
  assert.deepEqual(f.todo(), ['ACME-1']);
  f.merge();
  assert.deepEqual(f.writes(), done(1, 11));
  assert.deepEqual(f.todo(), []);
});

test('a left part whose state could not be set is tried again', (t) => {
  const f = tickets(t, { 'ACME-1': {} });
  fs.writeFileSync(path.join(path.dirname(f.cursor), 'warn'), '');
  const r = f.merge({ ...pr(11, 'fix: [ACME-1] a'), body: 'completes-ticket: no' });
  assert.match(r.stderr, /ACME-1 is not settled after PR #11, the next run tries again: WARN worker-jira-status/);
  assert.deepEqual(f.todo(), ['ACME-1']);
  f.merge();
  assert.equal(f.writes().length, 2);
  assert.deepEqual(f.todo(), []);
});

test('a left part is seen in bold, in code and as a heading', async () => {
  const { completesTicket } = await import('../ingest.mjs');
  const says = (body) => completesTicket({ title: 'fix: [ACME-1] a', body }, 'ACME-1');
  for (const body of ['**completes-ticket**: no', '`completes-ticket`: no', '**Remaining**: the page', '## Remaining\n\n- the page', 'Remaining:\n- the page']) assert.equal(says(body), false, body);
  for (const body of ['**completes-ticket**: yes\n\n## Remaining\n\n- a look', '**Remaining**: none', '## Remaining\n\nNone.', 'The remaining rows pass.']) assert.equal(says(body), true, body);
});

test('after a full page no ticket is set until the rest is read, and the newest merge decides', (t) => {
  const f = tickets(t, { 'ACME-1': {} });
  const at = (s) => new Date(Date.now() + s * 1000).toISOString();
  const rest = Array.from({ length: 99 }, (_, i) => pr(100 + i, 'chore: no ticket'));
  f.merge({ ...pr(50, 'fix: [ACME-1] newer'), at: at(90), body: 'completes-ticket: no' }, ...rest);
  assert.deepEqual(f.writes(), []);
  f.merge({ ...pr(11, 'fix: [ACME-1] older'), at: at(30) });
  assert.deepEqual(f.writes(), []);
  f.merge();
  assert.deepEqual(f.writes(), ['status ACME-1 --event sweep --repo acme/primary']);
});

test('a ticket waits for its other open pull request, and the last merge decides', (t) => {
  const f = tickets(t, { 'ACME-1': {}, 'ACME-2': {} });
  f.open('feat: [ACME-1] second half', 'feat: [ACME-9] follows [ACME-2]');
  f.merge(pr(11, 'fix: [ACME-1] a'), pr(12, 'fix: [ACME-2] b'));
  assert.deepEqual(f.writes(), done(2, 12));
  assert.deepEqual(f.todo(), ['ACME-1']);
  f.open();
  f.merge({ ...pr(21, 'feat: [ACME-1] second half'), body: 'completes-ticket: no' });
  assert.deepEqual(f.writes().slice(2), ['status ACME-1 --event sweep --repo acme/primary']);
});

test('what Jira refuses is tried again, and a comment that failed is not a second close', (t) => {
  const f = tickets(t, { 'ACME-1': { refuse: 'transition' }, 'ACME-2': { refuse: 'comment' } });
  const r = f.merge(pr(11, 'fix: [ACME-1] a'), pr(12, 'fix: [ACME-2] b'));
  assert.match(r.stderr, /ACME-1 is not settled after PR #11, the next run tries again: refused/);
  assert.deepEqual(f.todo(), ['ACME-1', 'ACME-2']);
  f.say({ 'ACME-1': {}, 'ACME-2': { done: true } });
  const before = f.writes().length;
  f.merge();
  assert.deepEqual(f.writes().slice(before), [...done(1, 11), done(2, 12)[1]]);
  assert.deepEqual(f.todo(), []);
});

test('without a Jira project, or for a merge before the first run, no ticket is touched', (t) => {
  const f = tickets(t, { 'ACME-1': {} }, null);
  f.merge(pr(11, 'fix: [ACME-1] a'));
  assert.deepEqual(f.writes(), []);
  const g = tickets(t, { 'ACME-1': {} });
  g.answer([pr(11, 'fix: [ACME-1] a')]);
  assert.equal(g.feed().status, 0);
  assert.equal(g.q('SELECT number FROM merges').length, 1);
  assert.deepEqual(g.writes(), []);
});
