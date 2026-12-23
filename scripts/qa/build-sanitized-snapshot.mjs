#!/usr/bin/env node
/*
# standalone-cli: chief — build a disposable station state directory for a live-screen check
usage: build-sanitized-snapshot.mjs --out <new dir> [--from <home> [--owed <owed.jsonl>] | --seed <n> --issues <n>] [--now <utc time>] [--identity <file>]; exit 0 built, 2 refused; a leak finding leaves no directory */
import { existsSync, mkdirSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import { acquireLease, migrate, openWriter, releaseLease, transact } from '../state/db.mjs';
import { QaError, cli, fail, parseFlags, sha256 } from './qa-lib.mjs';
import { scanTree, stationIdentity } from './qa-leak-scan.mjs';
import { REPO_NAME, sanitize, synthesize, truthOf } from './qa-world.mjs';

const HOST = 'sandbox-host';
export const ENV = { HOME: 'home', HIMMEL_TMP_ROOT: '.', HIMMEL_STATE_DB_DIR: 'db', TICKET_STATUS_STATE_DIR: 'home/.himmel/state', HANDOVER_DIR: 'handover', JIRA_PROJECT_KEY: '=QA' };
export const envFor = (dir) => Object.fromEntries(Object.entries(ENV).map(([k, v]) => [k, v.startsWith('=') ? v.slice(1) : join(dir, v)]));

function put(dir, rel, content) {
  mkdirSync(dirname(join(dir, rel)), { recursive: true, mode: 0o700 });
  writeFileSync(join(dir, rel), content, { mode: 0o600, flag: 'wx' });
}
const lines = (rows) => rows.map((r) => `${JSON.stringify(r)}\n`).join('');

function writeDb(world, dir) {
  for (const d of ['db', 'db/spool', 'db/snap']) mkdirSync(join(dir, d), { recursive: true, mode: 0o700 });
  const real = os.hostname;
  os.hostname = () => HOST;
  try {
    const db = openWriter(join(dir, 'db', 'himmel-state.db'), { create: true });
    try {
      migrate(db);
      const ev = (kind, subject, body) => ({ ts: world.now, kind, subject, actor: 'sandbox', actor_role: 'ingest', trust: 'claim', source: 'sandbox', pid: 1, host: HOST, body });
      transact(db, (tx) => tx.append(ev('state.enable', 'state', { generation: 1, scopes: [] })), { lifecycle: true });
      acquireLease(db, 'sandbox-run');
      transact(db, (tx) => {
        for (const d of world.docs) tx.append(ev('queue.doc', d.doc, { doc: d.doc, repo: REPO_NAME, state: d.state }));
        for (const t of world.tickets) tx.append(ev('ticket.record', t.key, { key: t.key, state: t.state, record_present: t.present, doc: t.doc }));
        for (const h of world.holds) tx.append(ev('ticket.held', h.ticket, { ticket: h.ticket, kind: h.kind, reason: 'sandbox hold', owner: 'chief', set_at: h.set, review_by: h.review, review_synthetic: 0 }));
        for (const p of world.prs) {
          tx.append(ev('pr.seen', `${REPO_NAME}#${p.number}`, { repo: REPO_NAME, number: p.number, branch: p.branch, author: 'qasynthauthor', is_draft: p.draft ? 1 : 0, is_fork: 0, created_at: p.created }));
          if (p.state === 'gone') tx.append(ev('pr.gone', `${REPO_NAME}#${p.number}`, { repo: REPO_NAME, number: p.number }));
        }
        const ended = new Date(Date.parse(world.now) - world.ingestAgeMs).toISOString();
        tx.cache("UPDATE ingest_runs SET started=?, ended=?, outcome='complete', inputs_complete=1 WHERE run='sandbox-run'", [ended, ended]);
      }, { fence: { generation: 1, run: 'sandbox-run' } });
      releaseLease(db, 'sandbox-run');
    } finally { db.close(); }
  } finally { os.hostname = real; }
}

const issueFile = (i) => `---\nkey: ${i.key}\nsummary: "${i.summary}"\ntype: ${i.type}\nstatus: ${i.status}\nstatusCategory: ${i.category}\npriority: ${i.priority}\ncreated: ${i.created}\nupdated: ${i.updated}\nresolved: ${i.resolved ?? ''}\n---\n\n${i.summary}\n`;

function writeWorld(world, dir) {
  mkdirSync(join(dir, 'home'), { recursive: true, mode: 0o700 });
  writeDb(world, dir);
  const state = 'home/.himmel/state';
  for (const i of world.issues) put(dir, `${state}/jira-mirror/QA/${i.key}.md`, issueFile(i));
  for (const w of world.workers) put(dir, `${state}/workers/${w.key}.json`, `${JSON.stringify({ key: w.key, state: w.state, last_event: w.event, last_event_ts: w.ts, prs: w.prs, doc: w.doc })}\n`);
  put(dir, 'handover/owed.jsonl', lines(world.owed));
  put(dir, 'prs.json', `${JSON.stringify(world.prs, null, 1)}\n`);
  put(dir, 'threads.json', `${JSON.stringify(world.threads, null, 1)}\n`);
  const truth = `${JSON.stringify(truthOf(world), null, 2)}\n`;
  put(dir, 'truth.json', truth);
  put(dir, 'env.json', `${JSON.stringify(ENV, null, 2)}\n`);
  put(dir, 'manifest.json', `${JSON.stringify({ v: 1, kind: 'qa-snapshot', mode: world.mode, now: world.now, omitted: world.omitted, truth_sha256: sha256(truth) }, null, 2)}\n`);
}

export function writeSnapshot(world, out, identity) {
  if (existsSync(out)) fail(`${out} already exists`);
  if (!existsSync(dirname(out))) fail(`${dirname(out)} does not exist`);
  const partial = `${out}.partial-${process.pid}`;
  mkdirSync(partial, { mode: 0o700 });
  try {
    writeWorld(world, partial);
    const found = scanTree(partial, identity);
    if (found.length > 0) fail(`leak scan refused the snapshot: ${found.slice(0, 10).map((f) => `${f.class} ${f.file}:${f.line}`).join(', ')}${found.length > 10 ? ` and ${found.length - 10} more` : ''}`);
    renameSync(partial, out);
  } catch (e) {
    rmSync(partial, { recursive: true, force: true });
    throw e instanceof QaError ? e : new QaError(`the snapshot was not built: ${e.message}`);
  }
  return truthOf(world);
}

await cli(import.meta, (argv) => {
  const o = parseFlags(argv, { value: ['out', 'from', 'owed', 'seed', 'issues', 'now', 'identity'] });
  if (!o.out) fail('--out <new dir> is required');
  if (o.from && (o.seed || o.issues)) fail('--from does not take --seed or --issues');
  if (o.owed && !o.from) fail('--owed needs --from');
  const now = new Date(o.now ?? Date.now());
  if (Number.isNaN(now.getTime())) fail('--now is not a time');
  const world = o.from ? sanitize({ home: resolve(o.from), owedFile: o.owed ?? null, now }) : synthesize({ seed: Number(o.seed ?? 1), issues: Number(o.issues ?? 1200), now });
  const out = resolve(o.out);
  const truth = writeSnapshot(world, out, stationIdentity(o.identity ?? null));
  process.stdout.write(`${JSON.stringify({ snapshot: basename(out), mode: world.mode, omitted: world.omitted, env: envFor(out), truth })}\n`);
  return 0;
});
