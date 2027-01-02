import fs from 'node:fs';
import { execFileSync } from 'node:child_process';
import { DatabaseSync } from 'node:sqlite';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { openWriter, migrate, transact, acquireLease, writeHeading, writeLine } from '../db.mjs';
import { addPaper } from '../verdicts.mjs';
import { apply, changes, ledgerRows, needRows, orderRows, wanted } from '../import-work.mjs';

const ev = (kind, subject, body, ts) => ({ ts, kind, subject, actor: 'seed', actor_role: 'ingest', trust: 'claim', source: 'status-fixture', pid: 1, host: 'h', body });
const pr = (repo, number, branch, extra = {}) => ({ repo, number, branch, author: 'human', is_draft: 0, is_fork: 0, created_at: '2026-12-01T00:00:00Z', ...extra });
const rec = (key, state, extra = {}) => ({ key, state, record_present: 1, doc: 'wave-a.md', ...extra });
const hold = (ticket, kind, reviewBy) => ({ ticket, kind, reason: `${kind} hold`, owner: 'chief', set_at: '2026-12-01T00:00:00Z', review_by: reviewBy, review_synthetic: 0 });

export const HEAD = 'a'.repeat(40);

export function dirs(scratch) {
  return { home: path.join(scratch, 'home'), root: path.join(scratch, 'db'), dbPath: path.join(scratch, 'db', 'himmel-state.db') };
}

const ghPr = (number, headRefName, title, x = {}) => ({ number, headRefName, title, author: { login: 'human', is_bot: false }, mergeable: 'MERGEABLE', statusCheckRollup: [], ...x });
export function seedGithub(scratch, prs = [ghPr(12, 'proj-2-review', 'feat: [PROJ-2] count'), ghPr(13, 'proj-3-draft', 'feat: [PROJ-3] repeat'), ghPr(14, 'stray-branch-no-ticket', 'docs: a stray line'), ghPr(15, 'proj-8-work', 'feat: [PROJ-8] sync')], runs = []) {
  const gh = path.join(scratch, 'gh-stub'), rows = path.join(scratch, 'gh-prs.json'), runRows = path.join(scratch, 'gh-runs.json');
  fs.writeFileSync(rows, JSON.stringify(prs));
  fs.writeFileSync(runRows, JSON.stringify(runs));
  fs.writeFileSync(gh, `#!/bin/sh\nif [ "$1" = "run" ]; then cat '${runRows}'; else cat '${rows}'; fi\n`, { mode: 0o755 });
  return gh;
}
export { ghPr };

const AUDIT = '2030-01-01-made-up-audit';
/** One made-up piece for each state, and the rows that name them. */
export function pieceRows(scratch, now = new Date()) {
  const dir = path.join(scratch, 'pieces');
  fs.mkdirSync(path.join(dir, AUDIT), { recursive: true });
  const worthy = [['PROJ-31', 'Show a year at once', '5'], ['PROJ-32', 'Repeat an event each week', '4'], ['PROJ-33', 'Colour by calendar', '3'], ['PROJ-34', 'Search the events', '4'],
    ['PROJ-35', 'Read an event file', '2'], ['PROJ-36', 'Sync over a cable', '1'], ['PROJ-37', 'Print address labels', '3'], ['made-up-phone-export', 'Export to a phone', '2']];
  const audit = [['ticket or key', 'what it is', 'ticket status', 'word', 'worth 1-5'], ...worthy.map(([key, what, worth]) => [key, what, 'To Do', 'OPEN', worth]), ['PROJ-39', 'An old idea', 'To Do', 'LET GO: nobody needs it', '1']];
  fs.writeFileSync(path.join(dir, AUDIT, 'all.tsv'), audit.map((l) => l.join('\t')).join('\n'));
  const row = (id, n, state, owner, x = {}) => JSON.stringify({ id, what: `Row ${id}`, kind: 'work', state, owner, waits: '', next: '', where: '', ts: Math.round(now.getTime() / 1000) - 3600, ...(n ? { piece: `${AUDIT}#PROJ-${n}` } : {}), ...x });
  fs.writeFileSync(path.join(dir, 'ledger.jsonl'), [row('P2', 32, 'running', 'builder-1'), row('P3', 33, 'waiting', 'builder-2', { waits: 'the palette' }), row('P4', 34, 'running', 'builder-3', { main: 'part' }),
    row('P5', 35, 'done', '', { next: 'merged as PR 12' }), row('P6', 36, 'letgo', '', { next: 'the phone does it by itself' }), row('P7', 37, 'open', 'builder-9'),
    row('P8', 0, 'running', 'builder-4', { what: 'Notes about made-up-phone-export', where: 'made-up-phone-export' })].join('\n'));
  fs.writeFileSync(path.join(dir, 'work-import.json'), JSON.stringify({ ledger: 'ledger.jsonl', audits: [`${AUDIT}/all.tsv`] }));
  return wanted(dir);
}

/** The work lists as the importer turns them into rows. */
export function workRows(now = new Date(), waves = false) {
  const piece = (id, what, state, owner, hours, x = {}) => JSON.stringify({ id, what, kind: 'work', state, owner, waits: '', next: '', where: '', ts: Math.round(now.getTime() / 1000) - hours * 3600, ...x });
  const list = (text) => ({ src: `list:${text}`, type: 'list', state: 'open', data: { text, written: new Date(now.getTime() - 600_000).toISOString() } });
  return [
    ...ledgerRows([piece('L1', 'Draw the month faster', 'running', 'builder-1', 1, { next: 'measure it', where: 'PROJ-11', place: 5, rank: 1 }), piece('L2', 'Import events from a phone', 'waiting', 'builder-2', 2, { waits: 'the file reader', wakes: 'main:PROJ-2', place: 2 }),
      piece('L3', 'Print the calendar', 'open', '', 30), piece('L4', 'Mail the weekly report', 'running', 'builder-3', 9, { place: 5 }),
      ...(waves ? [piece('L5', 'Translate the menu', 'open', 'builder-4', 1, { wakes: 'row:L1', place: 5 }), piece('L6', 'Add a dark colour set', 'waiting', 'builder-4', 1, { wakes: 'person:Ann', place: 3 }),
        piece('L7', 'Check the printed page', 'waiting', 'builder-5', 1, { wakes: 'row:L3 + run:nightly', where: 'PR 14' }), piece('L8', 'Finish the faster month', 'open', 'builder-1', 1, { wakes: 'main:#14', where: 'PROJ-11' }),
        piece('L9', 'Draw the year', 'waiting', 'builder-6', 1, { wakes: 'row:L10' }), piece('L10', 'Draw the week', 'waiting', 'builder-6', 1, { wakes: 'row:L9' }),
        piece('L11', 'Share a month', 'waiting', 'builder-6', 1, { wakes: 'row:L99 + judge' })] : [])].join('\n')),
    ...needRows('## Now, when awake\n1. **Swap the account** on both computers.\n2. **Try the new command.** Type `calendar --month`, then say what you see.\n\n## Later\n3. **Read the short text.** Yes or no.\n'),
    ...orderRows('### In front\n| # | What | Tickets | State | Owner |\n|---|---|---|---|---|\n| 1 | Cheaper checks | 13 | with the judge | builder-1 |\n'),
    ...['ledger', 'needs', 'order'].map(list),
  ];
}

/** Three more pull requests on their way to the merge, one with a go for an older head, and one with a review: events for seedStatusDb. */
export function wayEvents(now = new Date()) {
  const at = (hours) => new Date(now.getTime() - hours * 3_600_000).toISOString(), [B, C, D] = ['b', 'c', 'd'].map((x) => x.repeat(40));
  const step = (key, number, head_sha, name, hours) => ['pr.go_step', key, { number, head_sha, step: name }, at(hours)];
  const seen = (number, branch, head, hours) => ['pr.seen', `o/n#${number}`, pr('o/n', number, branch, { head }), at(hours)];
  const pull = (id, number, ticket, head, name, waits_for, hours) => ['row.open', id, { id, type: 'pull', data: { repo: 'o/n', number, ticket, head, step: name, since: at(hours), waits_for, hold_reason: '', checks: 'passed', conflict: 'no', queued: name === 'Queued to merge' ? 'yes' : 'no', merged_at: '' } }, at(hours)];
  return [
    seen(21, 'proj-1-month', B, 90), pull('pull-21', 21, 'PROJ-1', B, 'Queued to merge', 'merge program', 72),
    seen(22, 'proj-7-print', C, 60), step('PROJ-7', 22, C, 'go-signed', 50), pull('pull-22', 22, 'PROJ-7', C, 'Queued to merge', 'merge program', 50), seen(22, 'proj-7-print', D, 26),
    pull('pull-12', 12, 'PROJ-2', HEAD, 'On hold', 'chief', 5),
  ];
}

function seedOrder(db) {
  const by = { actor: 'seed', role: 'chief' }, check = { check: () => {} };
  const line = (what, place, sentence, x = {}) => writeLine(db, { ...by, data: { what, place, owner: 'seed', why: 'the first order', ...(sentence ? { sentence } : {}), ...x } }, check).id;
  const back = ['Add a dark colour set', 'Translate the menu'].map((what) => line(what, 'front'));
  for (const id of back) writeLine(db, { ...by, id, data: { place: 'behind', why: 'the import is needed first' } }, check);
  line('Draw the month faster', 'front', 'Done and checked. It goes in tonight.');
  line('Mail the weekly report', 'front', 'The mail is written. Sending it at the right hour is still missing.');
  line('Share a month', 'front', 'Begins when the import is in.');
  line('A calendar for a whole team', 'parked');
  writeHeading(db, { ...by, data: { text: "Get the calendar onto everybody's phone", why: 'the first order' } }, check);
  line('Import events from a phone', 'front', 'Two of three kinds of event file work. The third is being tested.', { rank: '1', why: 'phones first' });
}

/** A machine of a user without a state database: the real one of this computer is never looked at. */
export const noStateDb = (root) => ({ HIMMEL_TMP_ROOT: root, HIMMEL_STATE_DB_DIR: path.join(root, 'no-db') });

/** events = more rows of [kind, subject, body, ts], in the order they are written. */
export function seedStatusDb(scratch, { populated = true, enabled = true, absent = false, multi = false, work = false, top = false, waves = false, pieces = false, events = [], now = new Date() } = {}) {
  const d = dirs(scratch);
  fs.chmodSync(scratch, 0o700);
  fs.mkdirSync(d.home, { recursive: true, mode: 0o700 });
  fs.mkdirSync(d.root, { recursive: true, mode: 0o700 });
  for (const sub of ['spool', 'snap']) fs.mkdirSync(path.join(d.root, sub), { mode: 0o700 });
  if (absent) return { ...d, env: { HOME: d.home, HIMMEL_TMP_ROOT: scratch, HIMMEL_STATE_DB_DIR: d.root, GH_CMD: path.join(scratch, 'no-gh') } };
  const db = openWriter(d.dbPath, { create: true });
  migrate(db);
  const ts = now.toISOString();
  const past = new Date(now.getTime() - 86_400_000).toISOString();
  const future = new Date(now.getTime() + 86_400_000).toISOString();
  if (enabled) {
    transact(db, (tx) => tx.append(ev('state.enable', 'state', { generation: 1, scopes: [] }, ts)), { lifecycle: true });
    acquireLease(db, 'seed-run');
  }
  if (populated) {
    transact(db, (tx) => {
      for (const e of [
        ev('ticket.record', 'PROJ-1', rec('PROJ-1', 'live'), ts),
        ev('ticket.record', 'PROJ-2', rec('PROJ-2', 'live'), ts),
        ev('ticket.record', 'PROJ-3', rec('PROJ-3', 'live'), ts),
        ev('ticket.record', 'PROJ-4', rec('PROJ-4', 'IDLE-HELD'), ts),
        ev('ticket.record', 'PROJ-5', rec('PROJ-5', 'wrapped'), ts),
        ev('ticket.record', 'PROJ-6', rec('PROJ-6', 'parked'), ts),
        ev('ticket.record', 'PROJ-7', { key: 'PROJ-7', state: 'none', record_present: 0 }, ts),
        ev('ticket.held', 'PROJ-4', hold('PROJ-4', 'operator', future), ts),
        ev('ticket.held', 'PROJ-6', hold('PROJ-6', 'chain-order', past), ts),
        ev('queue.doc', 'wave-a.md', { doc: 'wave-a.md', repo: 'o/n', state: 'active' }, ts),
        ev('queue.held', 'wave-a.md', { doc: 'wave-a.md', name: '77' }, ts),
        ev('pr.seen', 'o/n#12', pr('o/n', 12, 'proj-2-review', { head: HEAD }), ts),
        ev('pr.seen', 'o/n#13', pr('o/n', 13, 'proj-3-draft', { is_draft: 1 }), ts),
        ev('pr.seen', 'o/n#14', pr('o/n', 14, 'stray-branch-no-ticket'), ts),
      ]) tx.append(e);
      if (multi) {
        for (const e of [
          ev('ticket.record', 'PROJ-8', rec('PROJ-8', 'live', { doc: 'wave-b.md' }), ts),
          ev('queue.doc', 'wave-b.md', { doc: 'wave-b.md', repo: 'o/n', state: 'active' }, ts),
          ev('pr.seen', 'o/n#15', pr('o/n', 15, 'proj-8-work'), ts),
        ]) tx.append(e);
      }
      for (const [kind, subject, body, at] of events) {
        const prev = kind === 'row.close' || kind === 'row.set' ? { prev: tx.get('SELECT event_id FROM rows WHERE id=?', [subject]).event_id } : {};
        tx.append(ev(kind, subject, { ...body, ...prev }, at));
      }
    }, { fence: { generation: 1, run: 'seed-run' } });
  }
  if (work) apply(null, db, changes([], { rows: workRows(now, waves), read: [] }), () => {});
  if (pieces) apply(null, db, changes([], pieceRows(scratch, now)), () => {});
  if (top) seedOrder(db);
  if (enabled) transact(db, (tx) => tx.cache("UPDATE ingest_runs SET ended=?, outcome='complete' WHERE run='seed-run'", [ts]), { fence: { generation: 1, run: 'seed-run' } });
  db.close();
  return { ...d, env: { HOME: d.home, HIMMEL_TMP_ROOT: scratch, HIMMEL_STATE_DB_DIR: d.root, GH_CMD: seedGithub(scratch) } };
}

export function addEvents(scratch, build, now = new Date()) {
  const db = openWriter(dirs(scratch).dbPath), ts = now.toISOString();
  transact(db, (tx) => { for (const [kind, subject, body] of build({ pr, rec, hold })) tx.append(ev(kind, subject, body, ts)); }, { fence: { generation: 1, run: 'seed-run' } });
  db.close();
}

export function addTicket(scratch, key, now = new Date()) {
  const db = openWriter(dirs(scratch).dbPath);
  transact(db, (tx) => tx.append(ev('ticket.record', key, rec(key, 'live'), now.toISOString())), { fence: { generation: 1, run: 'seed-run' } });
  db.close();
}

export function addVerdictPapers(scratch, files) {
  const db = openWriter(dirs(scratch).dbPath);
  try { for (const file of files) addPaper(db, file); } finally { db.close(); }
}

export const issue = (n, title, x = {}) => {
  const f = { status: 'To Do', cat: 'To Do', res: null, fv: ['v1.9.1'], labels: [], type: 'Story', priority: 'Medium', parent: null, sector: 'Calendar', blockedBy: [], ...x };
  const j = JSON.stringify;
  return `---\nkey: "PROJ-${n}"\ntype: ${j(f.type)}\nstatus: ${j(f.status)}\nstatusCategory: ${j(f.cat)}\npriority: ${j(f.priority)}\nlabels: ${j(f.labels)}\nfixVersions: ${j(f.fv)}\nparent: ${j(f.parent)}\n`
    + `sector: ${j(f.sector)}\ncreated: "2026-01-05T09:00:00.000+0000"\nupdated: "2026-01-14T09:00:00.000+0000"\nresolution: ${j(f.res)}\nlinks:\n  blocks: []\n  blocked_by: ${j(f.blockedBy)}\n  relates: []\n---\n\n# PROJ-${n}: ${title}\n\n## Description\n\nx\n`;
};
const DONE = { status: 'Done', cat: 'Done', res: 'Done' };
export const ISSUES = {
  1: ['Open the calendar on today', { ...DONE, parent: 'PROJ-20' }],
  2: ['Count events by month', { status: 'In Review', cat: 'In Progress', priority: 'High' }],
  3: ['Repeat an event every month', { parent: 'PROJ-20' }],
  4: ['Show <img src=x onerror=alert(1)> as plain text', { type: 'Bug', sector: 'Reports' }],
  5: ['Import events from a file', { labels: ['phase:sliced'], parent: 'PROJ-20' }],
  6: ['Send the weekly report by mail', { blockedBy: ['PROJ-21', 'PROJ-999'], sector: 'Reports' }],
  7: ['Print the calendar', { status: 'Backlog', priority: 'Low' }],
  8: ['Sync with a fax machine', { status: "Won't Do", cat: 'Done', res: "Won't Do" }],
  9: ['Show a week view', { status: 'In Progress', cat: 'In Progress', labels: ['phase:design'] }],
  10: ['Store times in one time zone', { ...DONE, fv: ['v1.9.0'] }],
  11: ['Load the calendar faster', { priority: 'Highest' }],
  20: ['Calendar that people use every day', { type: 'Epic', status: 'In Progress', cat: 'In Progress', fv: ['v1.9.2'] }],
  21: ['Pick a mail service', { fv: ['v1.9.2'] }],
  22: ['Repeat an event every year', { fv: [], blockedBy: ['PROJ-7'] }],
  23: ['Import events from a phone', { fv: ['v1.9.2'], parent: 'PROJ-5', type: 'Sub-task' }],
};
const THREADS = [
  ['t-build', 'PROJ-11 Build faster loading', 'running'], ['t-design', 'PROJ-9 Spec: week view', 'running'],
  ['t-review', 'Judge PR #12 (PROJ-2 count)', 'running'], ['t-idle', 'PROJ-3 Build repeat rules', 'completed'], ['t-lost', 'PROJ-777 Build nothing', 'running'],
];

export function seedSources(scratch, { now = new Date() } = {}) {
  const at = (name) => path.join(scratch, name), put = (file, text) => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); };
  const mirror = at('jira-copy'), repo = at('merged-repo'), t3 = at('t3-home'), state = at('ticket-state'), bucket = at('bucket');
  for (const [n, [title, x]] of Object.entries(ISSUES)) put(path.join(mirror, `PROJ-${n}.md`), issue(n, title, x));
  put(path.join(mirror, '.cursor.json'), JSON.stringify({ lastSync: now.toISOString() }));
  put(`${mirror}.versions.tsv`, 'v1.9.0\ttrue\t2026-01-02\nv1.9.1\tfalse\t\nv1.9.2\tfalse\t\n');

  fs.mkdirSync(repo, { recursive: true });
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_')));
  const git = (...args) => execFileSync('git', ['-C', repo, '-c', 'user.name=seed', '-c', 'user.email=seed@example.com', '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=.none', ...args], { env, stdio: 'ignore' });
  git('init', '-q', '-b', 'main');
  for (const subject of ['feat(calendar): [PROJ-1] open on today (#101)', 'feat(calendar): [PROJ-5] read an event file (S1) (#102)', 'docs: a commit with no pull request']) git('commit', '-q', '--allow-empty', '-m', subject);
  git('update-ref', 'refs/remotes/origin/main', 'HEAD');
  put(path.join(repo, '.git', 'FETCH_HEAD'), `${HEAD}\t\tbranch 'main' of example.com:o/n\n`);

  fs.mkdirSync(path.join(t3, 'userdata'), { recursive: true });
  const db = new DatabaseSync(path.join(t3, 'userdata', 'statev2.sqlite'));
  db.exec(`CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, active_provider_thread_id TEXT, created_at TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT, provider_instance_id TEXT);
    CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, status TEXT, requested_at TEXT)`);
  for (const [id, title, run] of THREADS) {
    db.prepare('INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,NULL,?,?,NULL,NULL,?,?)').run(id, 'p', title, '2026-01-15T08:00:00.000Z', '2026-01-15T09:00:00.000Z', JSON.stringify({ modelSelection: { model: 'model-a' } }), 'worker');
    db.prepare('INSERT INTO orchestration_v2_projection_runs VALUES (?,?,1,?,?)').run(`${id}-r`, id, run, '2026-01-15T08:00:00.000Z');
  }
  db.close();

  put(path.join(state, 'workers', 'PROJ-2.json'), JSON.stringify({ last_event_ts: now.toISOString(), prs: { 12: { head: HEAD, ci: 'pending', open: true } } }));
  seedGithub(scratch, [ghPr(12, 'proj-2-review', 'feat: [PROJ-2] count', { statusCheckRollup: [{ name: 'unit', status: 'IN_PROGRESS' }] }), ghPr(13, 'proj-3-draft', 'feat: [PROJ-3] repeat'), ghPr(14, 'stray-branch-no-ticket', 'docs: a stray line')]);
  put(path.join(bucket, 'specs/versions/v1.9.1-promise.tsv'), 'n\tpart\ttext\tstate\n1\tCalendar\tPeople plan a month without leaving the calendar.\topen\n2\tReports\tA report arrives every week.\tshown_true\n');
  put(path.join(bucket, 'specs/versions/v1.9.1-promise-placement.tsv'), 'key\tn\nPROJ-1\t1\nPROJ-5\t1\nPROJ-6\t2\nPROJ-4\t9\n');
  put(path.join(bucket, 'owed.jsonl'), [
    { op: 'add', id: 'owed-1', kind: 'step', key: 'PROJ-1', actor: 'proof', text: 'Show it on a phone' },
    { op: 'add', id: 'owed-2', kind: 'proof', key: 'PROJ-5', text: 'Import a large file' },
    { op: 'add', id: 'owed-3', kind: 'step', key: 'PROJ-4', actor: 'operator', text: 'Confirm that the old reports still open' },
    { op: 'add', id: 'owed-4', kind: 'proof', key: 'PROJ-2', text: 'An old one' }, { op: 'close', ref: 'owed-4' },
  ].map((r) => JSON.stringify(r)).join('\n') + '\n');
  return { mirror, repo, t3, state, bucket, store: path.join(t3, 'userdata', 'statev2.sqlite'),
    env: { HIMMEL_JIRA_MIRROR: mirror, JIRA_PROJECT_KEY: 'PROJ', HIMMEL_REPO: repo, T3CODE_HOME: t3, TICKET_STATUS_STATE_DIR: state, HIMMEL_BUCKET_DIR: bucket, GH_REPO: 'o/n' } };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [scratch, mode] = process.argv.slice(2);
  process.stdout.write(JSON.stringify(mode === 'sources' ? seedSources(scratch) : seedStatusDb(scratch, { populated: mode !== 'empty' && mode !== 'absent', enabled: mode !== 'disabled', absent: mode === 'absent', multi: mode === 'multi', work: mode === 'work' || mode === 'waves' || mode === 'top', top: mode === 'top', waves: mode === 'waves', pieces: mode === 'pieces', events: mode === 'way' ? wayEvents() : [] })));
}
