import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { openReader, openWriter } from '../state/db.mjs';
import { writeSnapshot } from './build-sanitized-snapshot.mjs';
import { put, scratch } from './qa-fixtures.mjs';
import { scanTexts, scanTree, stationIdentity } from './qa-leak-scan.mjs';
import { HERE } from './qa-lib.mjs';
import { sanitize, synthesize, truthOf } from './qa-world.mjs';

const NOW = new Date('2026-12-23T10:00:00Z');
const EMAIL = ['some.person', 'example.org'].join('@');
const HOME = ['', 'home', 'someone', 'notes'].join('/');
const TOKEN = `gh${'p_'}${'a1B2'.repeat(10)}`;
const small = (seed = 1) => synthesize({ seed, now: NOW, issues: 80 });
const build = (...args) => spawnSync(process.execPath, [join(HERE, 'build-sanitized-snapshot.mjs'), ...args], { encoding: 'utf8', maxBuffer: 1 << 26 });

test('the synthetic station is large, repeatable and carries the states a page gets wrong', () => {
  const world = synthesize({ now: NOW });
  const t = truthOf(world);
  assert.deepEqual(world, synthesize({ now: NOW }));
  assert.notDeepEqual(world.issues, synthesize({ now: NOW, seed: 2 }).issues);
  assert.ok(t.issues.total > 1000);
  for (const n of [t.prs.failing, t.prs.conflicting, t.prs.orphan, t.workers.stale, t.threads.active, t.holds.overdue, t.owed.open, t.owed.repeat_closes, t.owed.repeat_adds, t.owed.closes_without_add]) assert.ok(n > 0);
  assert.equal(t.owed.open + t.owed.closed, t.owed.distinct);
});

test('the built database agrees with the truth file and names neither this machine nor its user', (t) => {
  const out = join(scratch(t), 'snap');
  const truth = writeSnapshot(small(), out, stationIdentity());
  assert.deepEqual(JSON.parse(readFileSync(join(out, 'truth.json'), 'utf8')), truth);
  const db = openReader(join(out, 'db', 'himmel-state.db'));
  try {
    const n = (sql) => db.prepare(sql).get().n;
    assert.equal(n('SELECT count(*) n FROM tickets'), truth.tickets.total);
    assert.equal(n("SELECT count(*) n FROM prs WHERE gh_state='open'"), truth.prs.open);
    assert.equal(n('SELECT count(*) n FROM ticket_holds WHERE released_event IS NULL'), truth.holds.open);
    assert.deepEqual(db.prepare('SELECT DISTINCT host FROM events').all().map((r) => r.host), ['sandbox-host']);
  } finally { db.close(); }
  assert.equal(readdirSync(join(out, 'home/.himmel/state/jira-mirror/QA')).length, truth.issues.total);
  assert.deepEqual(scanTree(out, stationIdentity()), []);
});

test('one leaked home path, email, token or private name anywhere stops the build and leaves nothing', (t) => {
  const dir = scratch(t);
  const plant = {
    issue: (w, v) => { w.issues[3].summary = v; }, owed: (w, v) => { w.owed[2].text = v; }, database: (w, v) => { w.prs[1].branch = v; }, worker: (w, v) => { w.workers[0].doc = v; },
  };
  for (const [where, put_] of Object.entries(plant)) {
    for (const [cls, value] of [['home-path', HOME], ['email', EMAIL], ['provider-key', TOKEN], ['identity', 'ask Zaphod about it']]) {
      const world = small();
      put_(world, value);
      assert.throws(() => writeSnapshot(world, join(dir, 'snap'), ['zaphod']), (e) => e.message.includes(`leak scan refused the snapshot`) && e.message.includes(cls) && !e.message.includes(value), `${where} ${cls}`);
      assert.deepEqual(readdirSync(dir), []);
    }
  }
});

test('the scanner reads file names, Windows homes and database cells, and refuses a symlink', (t) => {
  assert.equal(scanTexts([{ file: 'a', text: `C:\\Users\\${'someone'}\\x` }], [])[0].class, 'home-path');
  assert.deepEqual(scanTexts([{ file: 'a', text: 'overlords are fine, home/x is relative' }], ['overlord']), []);
  const dir = scratch(t);
  put(dir, `tree/${EMAIL}.txt`, 'x');
  assert.equal(scanTree(join(dir, 'tree'), [])[0].file, '(names)');
  spawnSync('ln', ['-s', 'x', join(dir, 'tree', 'link')]);
  assert.throws(() => scanTree(join(dir, 'tree'), []), /not a regular file/);
});

test('an email or token that only a database cell holds is found', (t) => {
  const out = join(scratch(t), 'snap');
  writeSnapshot(small(), out, []);
  const db = openWriter(join(out, 'db', 'himmel-state.db'));
  db.prepare('UPDATE ticket_holds SET reason=?').run(`${EMAIL} ${TOKEN}`);
  db.close();
  assert.deepEqual([...new Set(scanTree(out, []).map((f) => `${f.class} ${f.file}`))].sort(), ['email db/himmel-state.db', 'provider-key db/himmel-state.db']);
});

test('a real station is copied by structure: counts stay, every free text and name goes', (t) => {
  const dir = scratch(t);
  const source = join(dir, 'source');
  writeSnapshot(small(), source, []);
  const home = join(source, 'home');
  const state = join(home, '.himmel/state');
  spawnSync('mv', [join(source, 'db'), join(state, 'db')]);
  const db = openWriter(join(state, 'db', 'himmel-state.db'));
  db.prepare('UPDATE ticket_holds SET reason=?, owner=?').run(`${EMAIL} said ${TOKEN}`, HOME);
  db.close();
  put(state, 'jira-mirror/QA/QA-9000.md', `---\nkey: SECRETPROJ-1\nsummary: "${EMAIL} ${HOME}"\nstatus: In Progress\ntype: ${TOKEN}\n---\n${TOKEN}\n`);
  put(state, 'workers/QA-9000.json', JSON.stringify({ key: 'SECRETPROJ-1', state: 'live', last_event: HOME, last_event_ts: EMAIL, doc: HOME, owner: EMAIL }));
  const owed = put(dir, 'owed.jsonl', [{ op: 'add', id: EMAIL, kind: 'step', text: TOKEN, ts: '2026-12-01T00:00:00Z' }, { op: 'close', ref: EMAIL }].map((r) => JSON.stringify(r)).join('\n'));
  const out = join(dir, 'copy');
  const r = build('--out', out, '--from', home, '--owed', owed, '--now', NOW.toISOString());
  assert.equal(r.status, 0, r.stderr);
  const { truth, omitted } = JSON.parse(r.stdout);
  const before = truthOf(small());
  assert.deepEqual([truth.issues.total, truth.tickets, truth.prs.open, truth.holds.open], [before.issues.total + 1, before.tickets, before.prs.open, before.holds.open]);
  assert.deepEqual([truth.owed.distinct, truth.owed.closed], [1, 1]);
  assert.ok(omitted.includes('pull request CI'));
  const all = spawnSync('grep', ['-raE', `SECRETPROJ|${EMAIL}|someone|${TOKEN}`, out], { encoding: 'utf8' });
  assert.equal(all.status, 1, all.stdout);
  assert.equal(sanitize({ home, now: NOW }).omitted.includes('owed'), true);
});

test('the command refuses an existing directory, a missing station and bad flags', (t) => {
  const dir = scratch(t);
  const again = build('--out', dir, '--issues', '60');
  assert.deepEqual([again.status, /already exists/.test(again.stderr)], [2, true]);
  assert.equal(build('--out', join(dir, 'a'), '--from', dir).status, 2);
  assert.equal(build('--out', join(dir, 'a'), '--issues', '5').status, 2);
  assert.equal(existsSync(join(dir, 'a')), false);
});

test('a private name with an accent is found in text, names and database cells, in either Unicode form', (t) => {
  const name = 'Jos\u00e9';
  for (const text of [`ask ${name} now`, `ask ${name.normalize('NFD')} now`]) assert.deepEqual(scanTexts([{ file: 'a', text }], [name.toLowerCase()]).map((f) => f.class), ['identity']);
  assert.deepEqual(scanTexts([{ file: 'a', text: `${name}phine` }], [name.toLowerCase()]), []);
  const dotted = '\u0130pek';
  for (const id of [dotted, dotted.toLowerCase()]) for (const text of [dotted, dotted.toLowerCase()]) assert.equal(scanTexts([{ file: 'a', text }], [id]).length, 1);
  const dir = scratch(t);
  const world = small();
  world.prs[1].branch = name;
  assert.throws(() => writeSnapshot(world, join(dir, 'snap'), [name.toLowerCase()]), /identity/);
  put(dir, 'tree/x.txt', name);
  assert.equal(scanTree(join(dir, 'tree'), [name.toLowerCase()])[0].class, 'identity');
});

test('a git configuration that cannot be read stops the scan instead of passing for an unset name', (t) => {
  const old = process.env.GIT_CONFIG_GLOBAL;
  t.after(() => { if (old === undefined) delete process.env.GIT_CONFIG_GLOBAL; else process.env.GIT_CONFIG_GLOBAL = old; });
  process.env.GIT_CONFIG_GLOBAL = put(scratch(t), 'gitconfig', '[user\n');
  assert.throws(() => stationIdentity(), /cannot read git user/);
});

test('a container home or a shared account name leaves a clean snapshot alone, and a personal one still refuses', (t) => {
  const old = process.env.HOME;
  t.after(() => { if (old === undefined) delete process.env.HOME; else process.env.HOME = old; });
  const dir = scratch(t);
  for (const parts of [['github', 'home'], ['home', 'agent'], ['root'], ['home', 'Runner']]) {
    const home = ['', ...parts].join('/');
    process.env.HOME = home;
    const name = parts.at(-1);
    assert.equal(stationIdentity().includes(name), false, home);
    writeSnapshot(small(), join(dir, `clean-${name}`), stationIdentity());
  }
  assert.ok(stationIdentity(put(dir, 'names', 'agent\n')).includes('agent'));
  process.env.HOME = ['', 'home', 'zaphod'].join('/');
  const world = small();
  world.issues[3].summary = 'ask Zaphod about it';
  assert.throws(() => writeSnapshot(world, join(dir, 'personal'), stationIdentity()), /refused the snapshot: identity/);
  assert.equal(existsSync(join(dir, 'personal')), false);
});

test('a station name listed with --identity that is also a plain word does not refuse the synthetic snapshot', (t) => {
  const dir = scratch(t);
  writeSnapshot(small(), join(dir, 'snap'), ['agent']);
  assert.ok(existsSync(join(dir, 'snap/truth.json')));
});

test('an email with letters outside ASCII is found on either side of the @', () => {
  for (const [name, host] of [['anna', 'm\u00fcnchen.example'], ['j\u00fcrgen', 'example.org'], ['anna', '\u4f8b\u3048.\u30c6\u30b9\u30c8'], ['anna', 'mu\u0308nchen.example'], ['anna', 'col\u00b7legi.example'], ['anna', '\u4f8b\u3048\u3002\u30c6\u30b9\u30c8']]) {
    assert.deepEqual(scanTexts([{ file: 'x', text: `mail ${[name, host].join('@')} now` }], []).map((f) => f.class), ['email'], host);
  }
  for (const text of ['pkg@1.2.3', '@scope/pkg@4.0.0-rc.1', 'caf\u00e9 @ noon', 'a@b']) assert.deepEqual(scanTexts([{ file: 'x', text }], []), [], text);
});
