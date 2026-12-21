#!/usr/bin/env node
/*
# standalone-cli: operator — run by hand to create, list, edit and remove the user's own promises
*/
import { lstatSync, readFileSync, writeFileSync, renameSync, mkdirSync, rmSync, openSync, closeSync, writeSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { homedir } from 'node:os';
import { isMain } from './is-main.mjs';

export const STATUSES = ['active', 'met', 'retired'];
const FIELDS = ['checks', 'createdAt', 'id', 'owner', 'status', 'tickets', 'title', 'updatedAt'];
const TICKET = /^[A-Z][A-Z0-9]*-[0-9]+$/;
const ID = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;

const fail = (msg) => { throw new Error(msg); };
const nonEmpty = (v) => typeof v === 'string' && v.trim() !== '';

export function defaultStorePath(env = process.env) {
  return env.HIMMEL_PROMISES_FILE || join(homedir(), '.himmel', 'user-promises.json');
}

function stringList(rec, key, test, what) {
  const v = rec[key];
  if (!Array.isArray(v)) fail(`promise ${rec.id}.${key} must be an array`);
  for (const item of v) if (!nonEmpty(item) || !test(item)) fail(`promise ${rec.id}.${key} has an invalid ${what}`);
  return [...new Set(v)].sort();
}

export function validatePromise(raw) {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) fail('promise must be an object');
  const rec = { tickets: [], checks: [], ...raw };
  if (!nonEmpty(rec.id) || !ID.test(rec.id)) fail('promise id must be a non-empty slug');
  for (const k of Object.keys(rec)) if (!FIELDS.includes(k)) fail(`promise ${rec.id} has unknown field "${k}"`);
  if (!nonEmpty(rec.title)) fail(`promise ${rec.id}.title must be a non-empty string`);
  if (rec.owner !== 'user') fail(`promise ${rec.id}.owner must be "user"`);
  if (!STATUSES.includes(rec.status)) fail(`promise ${rec.id}.status must be one of ${STATUSES.join(', ')}`);
  for (const k of ['createdAt', 'updatedAt']) if (!nonEmpty(rec[k])) fail(`promise ${rec.id}.${k} must be a non-empty string`);
  const tickets = stringList(rec, 'tickets', (t) => TICKET.test(t), 'Jira key');
  const checks = stringList(rec, 'checks', () => true, 'check ref');
  return Object.fromEntries(FIELDS.map((k) => [k, k === 'tickets' ? tickets : k === 'checks' ? checks : rec[k]]));
}

export function validateStore(data) {
  if (data === null || typeof data !== 'object' || Array.isArray(data)) fail('store must be a JSON object');
  for (const k of Object.keys(data)) if (k !== 'version' && k !== 'promises') fail(`store has unknown field "${k}"`);
  if (data.version !== 1) fail('store version must be 1');
  if (!Array.isArray(data.promises)) fail('store.promises must be an array');
  const seen = new Set();
  const promises = data.promises.map((p) => {
    const rec = validatePromise(p);
    if (seen.has(rec.id)) fail(`duplicate promise id "${rec.id}"`);
    seen.add(rec.id);
    return rec;
  });
  return { version: 1, promises: promises.sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0)) };
}

export function loadStore(path) {
  let st;
  try {
    st = lstatSync(path);
  } catch (e) {
    if (e.code === 'ENOENT') return { version: 1, promises: [] };
    fail(`store ${path} unreadable: ${e.message}`);
  }
  if (st.isSymbolicLink() || !st.isFile()) fail(`store ${path} must be a regular file, not a symlink`);
  let parsed;
  try {
    parsed = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(readFileSync(path)));
  } catch (e) {
    fail(`store ${path} unreadable: ${e.message}`);
  }
  return validateStore(parsed);
}

export function saveStore(path, data) {
  const clean = validateStore(data);
  mkdirSync(dirname(path), { recursive: true });
  const tmp = join(dirname(path), `.${process.pid}.${Date.now()}.tmp`);
  try {
    writeFileSync(tmp, JSON.stringify(clean, null, 2) + '\n', { flag: 'wx', mode: 0o600 });
    renameSync(tmp, path);
  } catch (e) {
    rmSync(tmp, { force: true });
    throw e;
  }
}

const sleep = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
const alive = (pid) => {
  try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; }
};

function withLock(path, fn) {
  mkdirSync(dirname(path), { recursive: true });
  const lock = `${path}.lock`;
  let fd;
  for (let tries = 0; fd === undefined; tries++) {
    try {
      fd = openSync(lock, 'wx', 0o600);
    } catch (e) {
      if (e.code !== 'EEXIST') throw e;
      let owner = NaN;
      try { owner = Number(readFileSync(lock, 'utf8')); } catch { owner = NaN; }
      if (Number.isInteger(owner) && owner > 0 && !alive(owner)) rmSync(lock, { force: true });
      else if (tries >= 800) fail(`store ${path} is locked by another process (${lock})`);
      else sleep(25);
    }
  }
  try {
    writeSync(fd, String(process.pid));
    return fn();
  } finally {
    closeSync(fd);
    rmSync(lock, { force: true });
  }
}

const nextId = (promises) => {
  const nums = promises.map((p) => /^up-([0-9]+)$/.exec(p.id)).filter(Boolean).map((m) => Number(m[1]));
  return `up-${Math.max(0, ...nums) + 1}`;
};

const VALUE_FLAGS = ['--file', '--id', '--title', '--status'];
const LIST_FLAGS = ['--ticket', '--check'];

function parseArgs(argv) {
  const opts = { tickets: [], checks: [], json: false };
  const rest = [];
  const args = [...argv];
  while (args.length) {
    const a = args.shift();
    if (a === '--json') opts.json = true;
    else if (VALUE_FLAGS.includes(a) || LIST_FLAGS.includes(a)) {
      if (!args.length) fail(`${a} needs a value`);
      const v = args.shift();
      if (v === '--json' || VALUE_FLAGS.includes(v) || LIST_FLAGS.includes(v)) fail(`${a} needs a value, got ${v}`);
      if (LIST_FLAGS.includes(a)) opts[a === '--ticket' ? 'tickets' : 'checks'].push(v);
      else opts[a.slice(2)] = v;
    } else if (a.startsWith('--')) fail(`unknown option ${a}`);
    else rest.push(a);
  }
  return { opts, rest };
}

const USAGE = 'usage: user-promises.mjs create --title T [--id ID] [--ticket K]... [--check C]... [--status S] | list [--status S] | edit --id ID [--title T] [--status S] [--ticket K]... [--check C]... | remove --id ID  [--file <path>] [--json]';

const render = (rec) => `${rec.id}  [${rec.status}]  ${rec.title}${rec.tickets.length ? `  (${rec.tickets.join(', ')})` : ''}`;

export function cli(argv, env = process.env) {
  const { opts, rest } = parseArgs(argv);
  const [cmd, ...extra] = rest;
  if (!['create', 'list', 'edit', 'remove'].includes(cmd) || extra.length) fail(USAGE);
  if (opts.file !== undefined && !nonEmpty(opts.file)) fail('--file needs a non-empty path');
  const path = opts.file ?? defaultStorePath(env);
  const now = env.HIMMEL_PROMISES_NOW || new Date().toISOString();
  const show = (value, text) => (opts.json ? JSON.stringify(value, null, 2) : text);
  const exec = () => {
  const data = loadStore(path);
  if (cmd === 'list') {
    if (opts.status !== undefined && !STATUSES.includes(opts.status)) fail(`status must be one of ${STATUSES.join(', ')}`);
    const rows = data.promises.filter((p) => opts.status === undefined || p.status === opts.status);
    return show(rows, rows.map(render).join('\n'));
  }
  if (cmd === 'create') {
    if (!nonEmpty(opts.title)) fail('create needs a non-empty --title');
    const rec = validatePromise({
      id: opts.id ?? nextId(data.promises), title: opts.title.trim(), owner: 'user', status: opts.status ?? 'active',
      tickets: opts.tickets, checks: opts.checks, createdAt: now, updatedAt: now,
    });
    saveStore(path, { version: 1, promises: [...data.promises, rec] });
    return show(rec, `created ${render(rec)}`);
  }
  if (!nonEmpty(opts.id)) fail(`${cmd} needs --id`);
  const at = data.promises.findIndex((p) => p.id === opts.id);
  if (at < 0) fail(`no promise with id "${opts.id}"`);
  const old = data.promises[at];
  if (cmd === 'remove') {
    saveStore(path, { version: 1, promises: data.promises.filter((_, i) => i !== at) });
    return show(old, `removed ${render(old)}`);
  }
  const next = validatePromise({
    ...old,
    title: opts.title === undefined ? old.title : opts.title.trim(),
    status: opts.status ?? old.status,
    tickets: opts.tickets.length ? opts.tickets : old.tickets,
    checks: opts.checks.length ? opts.checks : old.checks,
    updatedAt: now,
  });
  saveStore(path, { version: 1, promises: data.promises.map((p, i) => (i === at ? next : p)) });
  return show(next, `edited ${render(next)}`);
  };
  return cmd === 'list' ? exec() : withLock(path, exec);
}

if (isMain(import.meta.url)) {
  try {
    const out = cli(process.argv.slice(2));
    if (out) process.stdout.write(out + '\n');
  } catch (e) {
    process.stderr.write(`user-promises: ${e.message}\n`);
    process.exitCode = 2;
  }
}
