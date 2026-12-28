#!/usr/bin/env node
// merge-waits.mjs --pr N [KEY ... | --title TITLE] [--bucket DIR] [--contract yes|no] [--at "YYYY-MM-DD HH:MM"] [--repo OWNER/NAME --origin OWNER/NAME] [--base BRANCH]
// ALL and PART describe the events this merge satisfies. Only the first title key can have a completion contract.
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { listRows, openReader, resolveRoot } from './db.mjs';

function minute(s) {
  if (!/^\d{4}-\d\d-\d\d [0-2]\d:[0-5]\d$/.test(s)) return NaN;
  const iso = s.replace(' ', 'T') + ':00.000Z';
  const ms = Date.parse(iso);
  return Number.isFinite(ms) && new Date(ms).toISOString() === iso ? ms : NaN;
}

function merge() {
  const options = Object.fromEntries(['pr', 'title', 'bucket', 'contract', 'at', 'repo', 'origin', 'base'].map((k) => [k, { type: 'string' }]));
  const { values: v, positionals } = parseArgs({ options, allowPositionals: true });
  const usage = 'expected --pr N [KEY ... | --title TITLE] [--bucket DIR] [--contract yes|no] [--at "YYYY-MM-DD HH:MM"] [--repo OWNER/NAME --origin OWNER/NAME] [--base BRANCH]';
  if ((v.repo === undefined) !== (v.origin === undefined) || v.repo === '' || v.origin === '') throw new Error(usage);
  if (v.repo?.toLowerCase() !== v.origin?.toLowerCase() || (v.base !== undefined && v.base !== 'main') || /^revert\b/i.test(v.title ?? '')) return null;
  const keys = (v.title === undefined ? positionals : Array.from(v.title.matchAll(/\[([a-z][a-z0-9]*-\d+)\]/gi), (m) => m[1])).map((k) => k.toUpperCase());
  const now = new Date();
  const at = v.at === undefined ? Date.UTC(now.getFullYear(), now.getMonth(), now.getDate(), now.getHours(), now.getMinutes()) : minute(v.at);
  if (!/^[1-9]\d*$/.test(v.pr) || !Number.isFinite(at) || !['yes', 'no'].includes(v.contract ?? 'no')
      || (v.title !== undefined && positionals.length) || keys.some((k) => !/^[a-z][a-z0-9]*-\d+$/i.test(k))) {
    throw new Error(usage);
  }
  return { targets: new Set([`#${v.pr}`, ...keys]), complete: v.contract === 'yes' ? keys[0] : null, at, bucket: v.bucket };
}

function owed(bucket, { targets, complete }) {
  const owe = fileURLToPath(new URL('../handover/chief-kit/owe.sh', import.meta.url));
  const rows = JSON.parse(execFileSync('bash', [owe, 'list', '--bucket', bucket, '--json'], { encoding: 'utf8' }));
  for (const { id, ticket, head, taker, waits_for: wait } of rows) {
    if (!wait?.startsWith('merged:') || !targets.has(wait.slice(7))) continue;
    const ref = typeof head === 'string' ? head : `${head.path} sha256:${head.sha256}`;
    const key = wait.slice(7);
    console.log(`free now: ${ticket} @${ref}, taker ${taker || 'none'} (row ${id}, waited for ${key}${key === complete ? '' : ', which this merge may not complete'})`);
  }
}

function work() {
  const db = openReader(resolveRoot().dbPath);
  try {
    if (db.prepare("SELECT value FROM meta WHERE key='enabled'").get()?.value !== '1') throw new Error('state is disabled');
    const moved = db.prepare("SELECT 1 FROM rows WHERE type='chieforder' AND state='database'").get();
    return listRows(db, { type: 'work' }).filter((r) => ['open', 'claimed', 'running', 'waiting'].includes(r.state) && !(moved && r.body.src?.startsWith('order:')));
  } finally { db.close(); }
}

function event(s, { at, targets, complete }) {
  if (s.endsWith('…')) return 'unknown';
  const main = /^main:(HIMMEL-\d+|#[1-9]\d*)(?: after (.+))?$/.exec(s);
  if (main) {
    const [, target, after] = main;
    if (after && (target.startsWith('#') || !Number.isFinite(minute(after)))) return 'unknown';
    if (!targets.has(target) || (after && at <= minute(after))) return 'left';
    return target.startsWith('#') || target === complete ? 'hit' : 'partial';
  }
  if (s.startsWith('date:')) {
    const due = minute(s.slice(5));
    if (Number.isFinite(due)) return at >= due ? 'past' : 'left';
  }
  if (s === 'now') return 'past';
  if (/^(row:L\d+|thread:\S+|(run|person):\S.*)$/.test(s)) return 'left';
  return 'unknown';
}

function report(rows, merged) {
  let matches = 0, unknown = 0, unread = 0;
  for (const { id, body, owner, state } of rows) {
    const ledger = body.src?.startsWith('ledger:');
    const label = ledger ? body.src.slice(7) : id;
    if (!body.wakes && body.src?.startsWith('order:') && (body.waits || state === 'waiting')) unread++;
    if (!body.wakes && !(ledger && (body.waits || state === 'waiting'))) continue;
    const hits = [], left = [], partial = [];
    const wakes = body.wakes || '';
    for (const s of typeof wakes === 'string' ? wakes.split(' + ') : ['invalid']) {
      const result = event(s, merged);
      if (result === 'unknown') {
        console.error(`waits: unknown wait on ${label}: ${s || 'missing event'}`);
        unknown++;
      }
      if (result === 'hit' || result === 'partial') hits.push(s);
      if (result === 'partial') partial.push(s);
      if (result === 'left' || result === 'unknown') left.push(s || 'missing event');
    }
    if (!hits.length) continue;
    matches++;
    const fields = [`${left.length ? 'PART' : 'ALL'} ${label} ${body.text}`, body.where,
      `owner: ${owner || body.who || 'empty'}`, `next: ${body.next || 'empty'}`, `matched: ${hits.join(' + ')}`];
    if (partial.length) fields.push(`possibly partial ticket: ${partial.join(' + ')}`);
    if (left.length) fields.push(`left: ${left.join(' + ')}`);
    console.log(fields.filter(Boolean).join(' | '));
  }
  if (!matches && !unknown) console.log('waits: none');
  if (unread) console.log(`${unread} ${unread === 1 ? 'row of the order list waits' : 'rows of the order list wait'} without a machine-readable event`);
  return unknown ? 1 : 0;
}

try {
  const merged = merge();
  if (merged) {
    try {
      if (merged.bucket !== undefined) owed(merged.bucket, merged);
      else process.exitCode = report(work(), merged);
    } catch (e) {
      console.error(`waits: cannot read the ${merged.bucket === undefined ? 'state database' : 'owed ledger'}: ${e.message}`);
      process.exitCode = 1;
    }
  }
} catch (e) { console.error(`waits: ${e.message}`); process.exitCode = 64; }
