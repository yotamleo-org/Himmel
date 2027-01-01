// local, secret-free API grant accounting. No auth or network.
// Amounts are decimal-string USD with at most six places; arithmetic is BigInt.
import {
  closeSync, existsSync, fsyncSync, mkdirSync, openSync, readFileSync,
  lstatSync, realpathSync, renameSync, statSync, unlinkSync, writeFileSync,
} from 'node:fs';
import { basename, dirname, isAbsolute, join, resolve } from 'node:path';
import { execFileSync } from 'node:child_process';
import { userInfo } from 'node:os';
import { fileURLToPath } from 'node:url';
import { acquireDirLock, releaseDirLock } from './dir-lock.mjs';

const SCALE = 1000000n;
const MAX_AGE = 600;
export const GRANT_RESET_AT = { A: '2026-11-01T00:00:00Z', B: '2026-11-01T00:00:00Z' };
export const ACCOUNTS = ['A', 'B', 'C', 'D'];
export const ACCOUNTS_TEXT = `${ACCOUNTS.slice(0, -1).join(', ')} or ${ACCOUNTS[ACCOUNTS.length - 1]}`;
const ROUTE_MAX_AGE = 86400;
const EXHAUSTED_TTL = 3600;
const NO_EXPIRY = 4102444800;
const CALL_TIMEOUT = 3600;
const KILL_GRACE = 5;
const LOCK_RECLAIM_AGE = 60;
const SOURCES = ['operator-console-snapshot', 'automatic-snapshot'];
const LOCK_WAIT_MS = 5000;
export function lockReclaimAge(env) {
  const raw = env?.HIMMEL_API_LOCK_RECLAIM_S;
  return /^[1-9][0-9]{0,5}$/.test(raw ?? '') ? Number(raw) : LOCK_RECLAIM_AGE;
}
function lockWaitMs(env) {
  const raw = env.HIMMEL_API_LOCK_WAIT_MS;
  return raw !== undefined && raw !== '' && Number.isSafeInteger(Number(raw)) && Number(raw) >= 0
    ? Number(raw) : LOCK_WAIT_MS;
}
function takeLock(lock, env, waitMs = lockWaitMs(env), reason = 'ledger-locked-or-unwritable', what = 'ledger') {
  const onReclaim = (f) => {
    const holder = f.reused ? 'ended, a newer process has its number' : 'not running';
    console.error(`api credit-state: reclaimed a stale empty ${what} lock ${lock} (age ${f.age}s, holder ${f.pid ?? 'unrecorded'} ${holder})`);
  };
  try { acquireDirLock(lock, { waitMs, crashAfterS: lockReclaimAge(env), onReclaim, spareForeignFile: true }); } catch (e) {
    if (e.code === 'DIRLOCK_FOREIGN_FILE') refuse('lock-path-in-use', 'BANK-UNKNOWN', e.message);
    if (e.code !== 'DIRLOCK') throw e;
    const f = e.facts;
    refuse(reason, 'BANK-UNKNOWN', f.age === null ? `${lock} could not be created`
      : `${lock} age ${f.age}s, ${f.entries === 0 ? 'empty' : 'holds files'}, holder ${f.pid ?? 'unrecorded'}${f.alive ? ' running' : ''}`);
  }
}
function releaseLock(lock) {
  try { unlinkSync(join(lock, 'ledger.json')); } catch {}
  releaseDirLock(lock);
}
function callTimeout(env) {
  const raw = env.HIMMEL_API_CALL_TIMEOUT_S;
  return /^[1-9][0-9]{0,8}$/.test(raw ?? '') ? Number(raw) : CALL_TIMEOUT;
}
function instant(text) {
  const t = Date.parse(text);
  if (typeof text !== 'string' || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(text)
    || !Number.isFinite(t) || new Date(t).toISOString().replace('.000Z', 'Z') !== text) refuse('invalid-config');
  return Math.floor(t / 1000);
}
function monthWindow(day, now) {
  const d = new Date(now * 1000);
  const month = d.getUTCMonth() - (d.getUTCDate() < day ? 1 : 0);
  const start = (m) => Math.floor(Date.UTC(d.getUTCFullYear(), m, day) / 1000);
  return { since: start(month), next: start(month + 1) };
}
const resetAt = (c, account) => {
  const at = c.reset_at ?? GRANT_RESET_AT[account];
  return at === undefined ? null : instant(at);
};
const ID = /^[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}$/;
const OP_ID = /^[A-Za-z0-9][A-Za-z0-9_.:/-]{0,255}$/;
const object = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const own = (v, k) => Object.hasOwn(v, k);

function refuse(reason, verdict = 'BANK-UNKNOWN', detail) {
  const e = new Error(reason); e.verdict = verdict; if (detail) e.detail = detail; throw e;
}
function money(value) {
  if (typeof value !== 'string' || !/^(0|[1-9][0-9]{0,12})(\.[0-9]{1,6})?$/.test(value)) refuse('invalid-money');
  const [whole, fraction = ''] = value.split('.');
  return BigInt(whole) * SCALE + BigInt(fraction.padEnd(6, '0'));
}
function usd(value) {
  return `${value / SCALE}.${String(value % SCALE).padStart(6, '0')}`;
}
function read(path) {
  try { return JSON.parse(readFileSync(path, 'utf8')); } catch { refuse('unreadable-state'); }
}
function id(value) {
  if (typeof value !== 'string' || !ID.test(value)) refuse('invalid-identity');
  return value;
}
function operationId(value) {
  if (typeof value !== 'string' || !OP_ID.test(value) || value.includes('..')) refuse('invalid-operation-id');
  return value;
}
function configs(config) {
  if (!object(config) || config.version !== 1 || !object(config.accounts)) refuse('invalid-config');
  if (typeof config.ledger_path !== 'string' || !isAbsolute(config.ledger_path)) refuse('ledger-path-required');
  const orgs = new Set();
  const names = Object.keys(config.accounts);
  if (names.length === 0) refuse('missing-account-config');
  for (const account of names) {
    if (!ACCOUNTS.includes(account)) refuse('invalid-account-config');
    const c = config.accounts[account];
    if (!object(c)) refuse('invalid-account-config');
    id(c.organization_id); id(c.cycle_id); money(c.cap_usd);
    if (own(c, 'reset_at')) instant(c.reset_at);
    if (own(c, 'reset_day') && !(Number.isInteger(c.reset_day) && c.reset_day >= 1 && c.reset_day <= 28)) refuse('invalid-config');
    if (own(c, 'key_id')) id(c.key_id);
    if (orgs.has(c.organization_id)) refuse('duplicate-organization');
    orgs.add(c.organization_id);
  }
  if (own(config, 'enforce_budget') && typeof config.enforce_budget !== 'boolean') refuse('invalid-config');}
const enforcing = (config) => config.enforce_budget === true;
function freeRow(config, snapshot, a, account, now, need) {
  let r;
  try { r = row(config, snapshot, a, account, now, true); } catch { r = ledgerRow(config, a, account, now, false); }
  return r.verdict === 'PROCEED' && money(r.available_est_usd) >= need ? r : { ...r, verdict: 'PROCEED', over_estimate: true };
}
function identity(a, c) {
  if (a.organization_id !== c.organization_id || a.cycle_id !== c.cycle_id) refuse('identity-or-cycle-mismatch');
}
function ledgerCheck(state) {
  if (!object(state) || state.version !== 1 || !object(state.accounts)) refuse('invalid-ledger');
  if (own(state, 'proof_anchors')) {
    if (!object(state.proof_anchors)) refuse('invalid-ledger');
    for (const [version, p] of Object.entries(state.proof_anchors)) {
      id(version);
      if (!object(p) || !Number.isSafeInteger(p.rows) || p.rows < 0) refuse('invalid-ledger');
      id(p.last);
      if (own(p, 'digest') && !(typeof p.digest === 'string' && PROOF_DIGEST.test(p.digest))) refuse('invalid-ledger');
    }
  }
  if (own(state, 'proof_carry')) {
    if (!object(state.proof_carry)) refuse('invalid-ledger');
    for (const [version, v] of Object.entries(state.proof_carry)) {
      id(version);
      if (!object(v) || !PROOF_VERSION.test(version)) refuse('invalid-ledger');
      money(v.usd);
      if (!object(v.by)) refuse('invalid-ledger');
      for (const [key, amount] of Object.entries(v.by)) { id(key); money(amount); }
    }
  }
  for (const [name, a] of Object.entries(state.accounts)) {
    if (!ACCOUNTS.includes(name) || !object(a) || !object(a.jobs) || typeof a.discrepancy !== 'boolean') refuse('invalid-ledger');
    id(a.organization_id); id(a.cycle_id);
    if (own(a, 'prior_cycles')) {
      if (!Array.isArray(a.prior_cycles)) refuse('invalid-ledger');
      const closed = new Set();
      for (const p of a.prior_cycles) {
        if (!object(p) || !Number.isSafeInteger(p.closed_at) || p.closed_at < 0
          || !Number.isSafeInteger(p.job_count) || p.job_count < 0) refuse('invalid-ledger');
        id(p.cycle_id); money(p.settled_usd);
        if (p.cycle_id === a.cycle_id || closed.has(p.cycle_id)) refuse('invalid-ledger');
        closed.add(p.cycle_id);
      }
    }
    for (const [job, j] of Object.entries(a.jobs)) {
      id(job);
      if (!object(j) || !['reserved', 'unknown', 'settled'].includes(j.status) || money(j.maximum_usd) === 0n) refuse('invalid-ledger');
      if (own(j, 'kind') && !['call', 'batch'].includes(j.kind)) refuse('invalid-ledger');
      if (own(j, 'intent')) id(j.intent);
      if (own(j, 'operation_id')) operationId(j.operation_id);
      if (own(j, 'settled_at') && !(Number.isSafeInteger(j.settled_at) && j.settled_at >= 0)) refuse('invalid-ledger');
      if (j.status === 'settled') {
        const actual = money(j.actual_usd);
        if (actual > money(j.maximum_usd) && !a.discrepancy) refuse('unrecorded-discrepancy');
      } else if (own(j, 'actual_usd')) refuse('invalid-ledger');
    }
  }
}
function basis(s) {
  if (s.entered_at !== undefined) {
    if (![s.entered_at, s.observed_at].every(Number.isSafeInteger) || s.entered_at < s.starts_at || s.entered_at > s.observed_at) refuse('invalid-timestamp');
    return { since: s.entered_at, entered: true, mark: s.reconciled_spent_usd };
  }
  if (s.source === 'operator-console-snapshot' && s.pulled_at !== s.observed_at) {
    money(s.reconciled_spent_usd);
    return { since: s.observed_at, entered: true, legacy: true, mark: '0' };
  }
  return { since: s.starts_at, entered: false, mark: s.reconciled_spent_usd };
}
const unknownEnd = (j) => j.settled_at === undefined && (j.kind === 'batch' || j.repriced === true);
function endedAt(j) {
  if (j.settled_at !== undefined) return j.settled_at;
  if (unknownEnd(j)) return Infinity;
  return j.reserved_at + (Number.isSafeInteger(j.timeout_s) && j.timeout_s > 0 ? j.timeout_s : DAY) + KILL_GRACE;
}
function totals(a, since, entered) {
  let spent = 0n, reserved = 0n;
  for (const j of Object.values(a?.jobs ?? {})) {
    if (entered && !(Number.isSafeInteger(j.reserved_at) && j.reserved_at >= since)) {
      const maximum = money(j.maximum_usd);
      if (j.status !== 'settled') reserved += maximum;
      else if (endedAt(j) >= since) spent += j.released && !j.repriced ? maximum : money(j.actual_usd);
      continue;
    }
    if (j.status === 'settled') {
      const amount = money(j.actual_usd);
      if (!(Number.isSafeInteger(since) && Number.isSafeInteger(j.reserved_at) && j.reserved_at < since)) spent += amount;
    }
    else reserved += money(j.maximum_usd);
  }
  return { spent, reserved };
}
const least = (...amounts) => amounts.reduce((x, y) => (x < y ? x : y));
const atLeastZero = (amount) => (amount > 0n ? amount : 0n);
function expiresAt(config, s, account) {
  const reset = resetAt(config, account);
  return reset !== null && s.starts_at < reset ? Math.min(s.expires_at, reset) : s.expires_at;
}
function spendable(config, s, a, account, now, optional) {
  const cap = money(config.cap_usd);
  const month = Number.isInteger(config.reset_day) ? monthWindow(config.reset_day, now) : null;
  const booked = totals(a, month?.since);
  const record = { ...booked, cap, month, available: atLeastZero(cap - booked.spent - booked.reserved) };
  if (s === undefined) return record;
  if (!object(s)) refuse('invalid-snapshot');
  identity(s, config);
  const grant = money(s.grant_usd), remaining = money(s.remaining_usd);
  const from = basis(s), mark = money(from.mark);
  const { spent, reserved } = totals(a, from.since, from.entered);
  const stated = money(s.reconciled_spent_usd);
  const recorded = from.legacy ? totals(a, s.starts_at).spent : spent;
  if (remaining > grant || cap > grant || stated > recorded || stated > grant - remaining) refuse('unreconciled-amounts');
  if (s.exclusive_org !== true || s.discrepancy !== false || a?.discrepancy || !SOURCES.includes(s.source)) refuse('unverified-or-discrepant');
  for (const t of [s.starts_at, s.expires_at, s.observed_at]) {
    if (!Number.isSafeInteger(t) || t < 0 || t > 8640000000000) refuse('invalid-timestamp');
  }
  if (s.starts_at >= s.expires_at || s.starts_at > now || s.observed_at < s.starts_at) refuse('invalid-grant-interval');
  const expires = expiresAt(config, s, account);
  if (expires <= now) refuse('expired-grant', 'SKIPPED-BANK');
  const consumed = grant - remaining + spent - mark;
  const age = now - s.observed_at;
  const aged = s.source === 'automatic-snapshot' && age > MAX_AGE;
  if (age < 0 || (aged && !optional)) refuse('stale-snapshot', 'BANK-STALE');
  const stale = aged || age > ROUTE_MAX_AGE;
  const open = atLeastZero(least(cap, grant) - consumed - reserved);
  return { grant, cap, reserved, consumed, age, stale, expires,
    unspent: atLeastZero(grant - consumed - reserved), available: stale ? least(open, record.available) : open };
}
function snapshotRow(config, snapshot, a, account, now, optional) {
  if (!object(snapshot) || snapshot.version !== 1 || !object(snapshot.accounts)) refuse('invalid-snapshot');
  if (!own(snapshot.accounts, account)) refuse('missing-snapshot');
  const s = snapshot.accounts[account];
  const { grant, cap, reserved, consumed, age, stale, expires, available } = spendable(config, s ?? null, a, account, now, optional);
  return {
    verdict: available > 0n ? 'PROCEED' : 'SKIPPED-BANK', account,
    organization_id: s.organization_id, cycle_id: s.cycle_id,
    grant_usd: usd(grant), cap_usd: usd(cap), spent_est_usd: usd(consumed),
    reserved_usd: usd(reserved), available_est_usd: usd(available),
    expires_at: expires, age_seconds: age, source: s.source, snapshot_stale: stale,
    observed_at: s.observed_at, exhausted_at: a?.exhausted_at ?? null,
  };
}
function ledgerRow(config, a, account, now, strict = true) {
  const { cap, month, spent, reserved, available } = spendable(config, undefined, a, account, now);
  if (strict && a?.discrepancy) refuse('unverified-or-discrepant');
  return {
    verdict: available > 0n ? 'PROCEED' : 'SKIPPED-BANK', account,
    organization_id: config.organization_id, cycle_id: config.cycle_id,
    grant_usd: usd(cap), cap_usd: usd(cap), spent_est_usd: usd(spent),
    reserved_usd: usd(reserved), available_est_usd: usd(available),
    expires_at: month?.next ?? NO_EXPIRY, age_seconds: null, source: 'ledger-only', snapshot_stale: true, snapshot_unknown: true,
    observed_at: null, exhausted_at: a?.exhausted_at ?? null,
  };
}
function row(config, snapshot, a, account, now, optional = false) {
  if (optional && (snapshot === undefined || (object(snapshot) && snapshot.version === 1 && object(snapshot.accounts) && !own(snapshot.accounts, account)))) {
    return ledgerRow(config, a, account, now);
  }
  return snapshotRow(config, snapshot, a, account, now, optional);
}
function sweep(a, now, timeout) {
  let changed = false;
  for (const j of Object.values(a?.jobs ?? {})) {
    const timed = Number.isSafeInteger(j.timeout_s) && j.timeout_s > 0;
    if (j.status === 'settled') {
      if (j.released && !timed) { j.timeout_s = timeout; changed = true; }
      if (unknownEnd(j)) { j.settled_at = now; changed = true; }
      continue;
    }
    if (j.kind === 'batch') continue;
    const limit = (timed ? j.timeout_s : timeout) + KILL_GRACE;
    if (Number.isSafeInteger(j.reserved_at) && now - j.reserved_at <= limit) continue;
    j.status = 'settled'; j.actual_usd = usd(0n); j.released = true; changed = true;
    if (!timed) j.timeout_s = timeout;
  }
  return changed;
}
function durableFile(path, contents) {
  const fd = openSync(path, 'wx', 0o600);
  try { writeFileSync(fd, contents); fsyncSync(fd); } finally { closeSync(fd); }
}
function syncDirectory(path) {
  const fd = openSync(path, 'r');
  try { fsyncSync(fd); } finally { closeSync(fd); }
}
function save(statePath, state, lock, sentinels) {
  for (const sentinel of sentinels) {
    if (!existsSync(sentinel)) {
      durableFile(sentinel, 'api-credit-ledger-v1\n');
      syncDirectory(dirname(sentinel));
    }
  }
  const temporary = join(lock, 'ledger.json');
  durableFile(temporary, `${JSON.stringify(state)}\n`);
  renameSync(temporary, statePath);
  syncDirectory(dirname(statePath));
}

const PROOF_VERSION = /^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$/;
const PROOF_KEY = /^[A-Z][A-Z0-9]+-[1-9][0-9]*$/;
const PROOF_ROWS = /^(0|[1-9][0-9]{0,8})$/;
const PROOF_DIGEST = /^[0-9a-f]{64}$/;
const PROOF_MAX_ROWS = 2000;
const proofPrefix = (version) => `proof:${version}:`;
function proofVersion(value) {
  if (typeof value !== 'string' || !PROOF_VERSION.test(value)) refuse('invalid-identity');
  return value;
}
function proofRows(value) {
  if (typeof value !== 'string' || !PROOF_ROWS.test(value)) refuse('invalid-arguments');
  return Number(value);
}
function proofBook(state, version) {
  const prefix = proofPrefix(version);
  const by = {};
  let booked = 0n;
  const carried = own(state.proof_carry ?? {}, version) ? state.proof_carry[version] : null;
  if (carried) {
    for (const [key, amount] of Object.entries(carried.by)) by[key] = (by[key] ?? 0n) + money(amount);
    booked += money(carried.usd);
  }
  for (const a of Object.values(state.accounts)) {
    for (const [jobId, j] of Object.entries(a.jobs)) {
      if (!jobId.startsWith(prefix)) continue;
      const actual = j.status === 'settled' && !j.released ? money(j.actual_usd) : 0n;
      const amount = actual > 0n ? actual : money(j.maximum_usd);
      const key = jobId.slice(prefix.length).split(':')[0];
      by[key] = (by[key] ?? 0n) + amount;
      booked += amount;
    }
  }
  return { booked, by };
}
const proofSeen = (state, version) => own(state.proof_carry ?? {}, version) || Object.values(state.accounts).some((a) => Object.keys(a.jobs).some((j) => j.startsWith(proofPrefix(version))));
const proofStored = (state, version) => (own(state.proof_anchors ?? {}, version) ? state.proof_anchors[version] : undefined);
function proofChain(value, rows) {
  if (typeof value !== 'string') refuse('invalid-arguments');
  const list = value.split(',');
  if (list.length !== rows || rows > PROOF_MAX_ROWS || list.some((d) => !PROOF_DIGEST.test(d))) refuse('invalid-arguments');
  return list;
}
function proofCheck(stored, anchor, chain) {
  if (!stored) return;
  if (anchor.rows < stored.rows) refuse('chain shrank');
  if (stored.digest === undefined) {
    if (anchor.rows === stored.rows && anchor.last !== stored.last) refuse('chain shrank');
    return;
  }
  if (stored.rows > 0 && chain[stored.rows - 1] !== stored.digest) refuse('chain rewritten');
  if (anchor.rows === stored.rows && anchor.last !== stored.last) refuse('chain shrank');
}
const proofLeft = (allow, booked) => (allow > booked ? allow - booked : 0n);

function proofGate(options, state) {
  const given = ['proof', 'allowance_usd', 'allowance_proofs', 'allowance_anchor', 'allowance_chain'].filter((k) => own(options, k));
  const proofJob = typeof options.id === 'string' && options.id.startsWith('proof:');
  if (given.length === 0 && !proofJob) return null;
  if (given.length !== 5 || typeof options.id !== 'string') refuse('invalid-identity');
  const [version, key, ...rest] = options.proof.split(':');
  proofVersion(version);
  if (rest.length > 0 || !PROOF_KEY.test(key ?? '') || !options.id.startsWith(`${proofPrefix(version)}${key}:`)) refuse('invalid-identity');
  const allow = money(options.allowance_usd);
  const named = options.allowance_proofs.split(',');
  if (named.some((k) => !PROOF_KEY.test(k))) refuse('invalid-identity');
  const at = options.allowance_anchor.indexOf(':');
  if (at < 0) refuse('invalid-arguments');
  const anchor = { rows: proofRows(options.allowance_anchor.slice(0, at)), last: id(options.allowance_anchor.slice(at + 1)) };
  const chain = proofChain(options.allowance_chain, anchor.rows);
  anchor.digest = chain[anchor.rows - 1];
  const stored = proofStored(state, version);
  if (anchor.rows > 0 && !stored && !proofSeen(state, version)) refuse('proof state unseeded');
  proofCheck(stored, anchor, chain);
  const need = money(options.usd);
  const { booked } = proofBook(state, version);
  if (anchor.rows === 0) refuse('no-allowance', 'SKIPPED-ALLOWANCE');
  if (!named.includes(key)) refuse('proof-not-named', 'SKIPPED-ALLOWANCE');
  if (booked + need > allow) refuse('over-allowance', 'SKIPPED-ALLOWANCE', `${usd(booked)} booked of ${usd(allow)}`);
  return { version, anchor, allow, booked: booked + need };
}

function proofCommand(command, options, env, { config, state, statePath, lock, sentinels }) {
  const version = proofVersion(options.version);
  if (command === 'proof-status') {
    const allow = money(options.allowance_usd);
    const { booked, by } = proofBook(state, version);
    return { version, usd: usd(allow), booked: usd(booked), left: usd(proofLeft(allow, booked)),
      by_proof: Object.fromEntries(Object.entries(by).sort(([x], [y]) => (x < y ? -1 : 1)).map(([k, v]) => [k, usd(v)])) };
  }
  const anchor = { rows: proofRows(options.rows), last: id(options.last) };
  const chain = proofChain(options.chain, anchor.rows);
  anchor.digest = chain[anchor.rows - 1];
  const stored = proofStored(state, version);
  const reset = options.reset === true;
  if (!reset && own(options, 'carry_usd')) refuse('invalid-arguments');
  if (reset && env.CLAUDECODE) refuse('agent-session');
  if (!reset) proofCheck(stored, anchor, chain);
  if (!reset && stored && stored.digest !== undefined && anchor.rows === stored.rows) {
    return { verdict: 'PROCEED', version, anchor: stored, changed: false };
  }
  if (reset && own(options, 'carry_usd')) {
    const carry = money(options.carry_usd);
    if (carry === 0n) refuse('positive-maximum-required');
    const named = Object.keys(config.accounts).sort();
    const name = own(config.accounts, env.HIMMEL_API_ACCOUNT ?? '') ? env.HIMMEL_API_ACCOUNT : named[0];
    const c = config.accounts[name];
    const a = state.accounts[name] ?? (state.accounts[name] = { organization_id: c.organization_id, cycle_id: c.cycle_id, discrepancy: false, jobs: {} });
    const epoch = Math.floor(Date.now() / 1000);
    const jobId = `${proofPrefix(version)}carry:${epoch}`;
    if (own(a.jobs, jobId)) refuse('duplicate-job');
    a.jobs[jobId] = { status: 'settled', maximum_usd: usd(carry), actual_usd: usd(carry), reserved_at: epoch, timeout_s: callTimeout(env) };
  }
  state.proof_anchors = { ...(state.proof_anchors ?? {}), [version]: anchor };
  save(statePath, state, lock, sentinels);
  return { verdict: 'PROCEED', version, anchor, changed: true };
}

function carryProof(state, a) {
  for (const [jobId, j] of Object.entries(a.jobs)) {
    if (!jobId.startsWith('proof:')) continue;
    const [, version, key] = jobId.split(':');
    const actual = j.status === 'settled' && !j.released ? money(j.actual_usd) : 0n;
    const amount = actual > 0n ? actual : money(j.maximum_usd);
    state.proof_carry ??= {};
    const book = state.proof_carry[version] ??= { usd: usd(0n), by: {} };
    book.usd = usd(money(book.usd) + amount);
    book.by[key] = usd(money(book.by[key] ?? '0') + amount);
  }
}

const stateRoot = () => join(userInfo().homedir, '.himmel/state/api-credit');
export const configPathFor = (env) => resolve(env.HIMMEL_API_CREDIT_CONFIG || join(stateRoot(), 'config.json'));
export const realPathOf = (path) => join(realpathSync(dirname(path)), basename(path));
export const snapshotPathFor = (env) => env.HIMMEL_API_CREDIT_SNAPSHOT || join(stateRoot(), 'snapshot.json');

export function creditPaths(env) {
  const roster = configPathFor(env);
  const config = read(roster);
  configs(config);
  return { roster: realPathOf(roster), ledger: realPathOf(resolve(config.ledger_path)), snapshot: realPathOf(snapshotPathFor(env)) };
}

export function configuredAccount(env = process.env) {
  try {
    const account = env.HIMMEL_API_ACCOUNT;
    if (!ACCOUNTS.includes(account)) refuse('account-required');
    const config = read(configPathFor(env));
    configs(config);
    if (!own(config.accounts, account)) refuse('account-not-configured');
    return { account, ledger_path: config.ledger_path, ...config.accounts[account], enforce_budget: enforcing(config) };
  } catch (e) {
    return { verdict: e.verdict || 'BANK-UNKNOWN', reason: e.verdict ? e.message : 'state-io-failure' };
  }
}

const realOr = (path) => { try { return realPathOf(path); } catch { return path; } };
const ledgerPathOf = (config) => realOr(resolve(config.ledger_path));
function openLedger(config, env, statePath, rolling = false) {
  try {
    const stat = lstatSync(statePath);
    if (!stat.isFile() || stat.nlink !== 1) refuse('aliased-or-invalid-ledger');
  } catch (e) { if (e.code !== 'ENOENT') refuse(e.verdict ? e.message : 'unreadable-state'); }
  if (env.HIMMEL_API_CREDIT_STATE && realOr(resolve(env.HIMMEL_API_CREDIT_STATE)) !== statePath) refuse('ledger-path-mismatch');
  const sentinels = [`${statePath}.initialized`, join(realpathSync(dirname(configPathFor(env))), `${basename(statePath)}.config-initialized`)];
  for (const sentinel of sentinels) {
    if (existsSync(sentinel) && readFileSync(sentinel, 'utf8') !== 'api-credit-ledger-v1\n') refuse('invalid-ledger-sentinel');
  }
  if (!existsSync(statePath) && sentinels.some((sentinel) => existsSync(sentinel))) refuse('missing-initialized-ledger');
  const state = existsSync(statePath) ? read(statePath) : { version: 1, accounts: {} };
  ledgerCheck(state);
  for (const [name, a] of Object.entries(state.accounts)) {
    if (!own(config.accounts, name)) refuse('unconfigured-ledger-account');
    if (!rolling) identity(a, config.accounts[name]);
    else if (a.organization_id !== config.accounts[name].organization_id) refuse('identity-or-cycle-mismatch');
  }
  return { state, sentinels };
}

export function creditState(command, options = {}, env = process.env) {
  let lock, held = false;
  try {
    const account = env.HIMMEL_API_ACCOUNT;
    const proofOnly = command === 'proof-anchor' || command === 'proof-status';
    if (!proofOnly && !ACCOUNTS.includes(account)) refuse('account-required');
    if (!proofOnly && !['status', 'reserve', 'unknown', 'settle', 'operation', 'rollover', 'exhausted', 'key-rejected', 'key-ok', 'clear-exhausted'].includes(command)) refuse('invalid-command');
    const optional = env.HIMMEL_API_SNAPSHOT_OPTIONAL === '1';
    const config = read(configPathFor(env));
    configs(config);
    if (!proofOnly && !own(config.accounts, account)) refuse('account-not-configured');
    const c = config.accounts[account];
    let statePath = resolve(config.ledger_path);
    mkdirSync(dirname(statePath), { recursive: true, mode: 0o700 });
    if (env.HIMMEL_API_CREDIT_STATE) {
      mkdirSync(dirname(resolve(env.HIMMEL_API_CREDIT_STATE)), { recursive: true, mode: 0o700 });
    }
    statePath = realPathOf(statePath);
    lock = `${statePath}.lock`;
    takeLock(lock, env); held = true;
    if (ledgerPathOf(config) !== statePath) refuse('lock-path-in-use', 'BANK-UNKNOWN', 'the ledger path changed while waiting for its lock; nothing was changed');
    const { state, sentinels } = openLedger(config, env, statePath, command === 'rollover');
    if (proofOnly) return proofCommand(command, options, env, { config, state, statePath, lock, sentinels });
    let a = state.accounts[account];
    if (command === 'rollover') {
      const targetCycle = id(options.cycle);
      if (targetCycle !== c.cycle_id) refuse('cycle-mismatch');
      if (!a) return { verdict: 'PROCEED', account, cycle_id: c.cycle_id, rollover: 'none' };
      if (a.discrepancy) refuse('unverified-or-discrepant');
      if (a.cycle_id === c.cycle_id) return { verdict: 'PROCEED', account, cycle_id: c.cycle_id, rollover: 'already-current' };
      if (Array.isArray(a.prior_cycles) && a.prior_cycles.some((p) => p.cycle_id === targetCycle)) refuse('cycle-already-closed');
      const unsettled = Object.entries(a.jobs).filter(([, j]) => j.status !== 'settled').map(([jobId]) => jobId);
      if (unsettled.length > 0) refuse('unsettled-jobs', 'BANK-UNKNOWN', unsettled.slice(0, 5).join(','));
      const { spent } = totals(a);
      const prevCycle = a.cycle_id;
      carryProof(state, a);
      const now = Math.floor(Date.now() / 1000);
      const history = Array.isArray(a.prior_cycles) ? [...a.prior_cycles] : [];
      history.push({ cycle_id: prevCycle, closed_at: now, settled_usd: usd(spent), job_count: Object.keys(a.jobs).length });
      a.prior_cycles = history;
      a.cycle_id = c.cycle_id;
      a.jobs = {};
      delete a.exhausted_at;
      save(statePath, state, lock, sentinels);
      return { verdict: 'PROCEED', account, previous_cycle_id: prevCycle, cycle_id: c.cycle_id, prior_settled_usd: usd(spent), rollover: 'completed' };
    }
    if (command === 'status' || command === 'reserve') {
      const now = Math.floor(Date.now() / 1000);
      if (sweep(a, now, callTimeout(env))) save(statePath, state, lock, sentinels);
      const proof = command === 'reserve' ? proofGate(options, state) : null;
      const enforce = enforcing(config);
      let snapshot;
      try { snapshot = optional ? readIfPresent(snapshotPathFor(env), undefined) : read(snapshotPathFor(env)); } catch (e) { if (enforce) throw e; }
      const need = options.usd ? money(options.usd) : 0n;
      const result = enforce ? row(c, snapshot, a, account, now, optional) : freeRow(c, snapshot, a, account, now, need);
      if (command === 'status') {
        const keyMark = Number.isInteger(a?.key_rejected_at) ? { key_rejected_at: a.key_rejected_at } : {};
        const marks = { ...keyMark, marked_exhausted: markedExhausted(result, now) };
        return { ...result, ...marks };
      }
      id(options.id);
      const kind = options.kind ?? 'call';
      if (!['call', 'batch'].includes(kind)) refuse('invalid-job-kind');
      const intent = options.intent !== undefined ? id(options.intent) : undefined;
      const maximum = money(options.usd);
      if (maximum === 0n) refuse('positive-maximum-required');
      if (a && own(a.jobs, options.id)) refuse('duplicate-job');
      if (intent && a) {
        for (const [existingId, existing] of Object.entries(a.jobs)) {
          if (existing.status !== 'settled' && existing.intent === intent) {
            refuse('duplicate-intent', 'BANK-UNKNOWN', existing.operation_id ? `${existingId} ${existing.operation_id}` : existingId);
          }
        }
      }
      const overEstimate = maximum > money(result.available_est_usd);
      if (enforce && overEstimate) return { ...result, verdict: 'SKIPPED-BANK', reason: 'insufficient-headroom' };
      if (options.keep_usd !== undefined) {
        const keep = money(options.keep_usd);
        if (maximum + keep > money(result.available_est_usd)) return { ...result, verdict: 'SKIPPED-BANK', reason: 'reserve-floor' };
      }
      if (!a) {
        a = { organization_id: c.organization_id, cycle_id: c.cycle_id, discrepancy: false, jobs: {} };
        state.accounts[account] = a;
      }
      a.jobs[options.id] = {
        status: 'reserved', maximum_usd: usd(maximum), reserved_at: now, timeout_s: callTimeout(env),
        ...(kind === 'batch' ? { kind: 'batch' } : {}),
        ...(intent ? { intent } : {}),
      };
      const stored = proof ? proofStored(state, proof.version) : undefined;
      if (proof && !(stored && stored.digest !== undefined && stored.rows >= proof.anchor.rows)) state.proof_anchors = { ...(state.proof_anchors ?? {}), [proof.version]: proof.anchor };
      save(statePath, state, lock, sentinels);
      return { ...result, verdict: 'PROCEED', job_id: options.id,
        ...(proof ? { allowance: { usd: usd(proof.allow), booked: usd(proof.booked), left: usd(proofLeft(proof.allow, proof.booked)) } } : {}),
        ...(overEstimate ? { over_estimate: true } : {}),
        reserved_usd: usd(money(result.reserved_usd) + maximum),
        available_est_usd: usd(overEstimate ? 0n : money(result.available_est_usd) - maximum) };
    }
    if (command === 'exhausted') {
      if (!a) {
        a = { organization_id: c.organization_id, cycle_id: c.cycle_id, discrepancy: false, jobs: {} };
        state.accounts[account] = a;
      }
      a.exhausted_at = Math.floor(Date.now() / 1000);
      save(statePath, state, lock, sentinels);
      return { verdict: 'PROCEED', account, exhausted_at: a.exhausted_at };
    }
    if (command === 'key-rejected') {
      if (!a) {
        a = { organization_id: c.organization_id, cycle_id: c.cycle_id, discrepancy: false, jobs: {} };
        state.accounts[account] = a;
      }
      a.key_rejected_at = Math.floor(Date.now() / 1000);
      save(statePath, state, lock, sentinels);
      return { verdict: 'PROCEED', account, key_rejected_at: a.key_rejected_at };
    }
    if (command === 'key-ok') {
      if (!a || !own(a, 'key_rejected_at')) return { verdict: 'PROCEED', account, key: 'none' };
      delete a.key_rejected_at;
      save(statePath, state, lock, sentinels);
      return { verdict: 'PROCEED', account, key: 'cleared' };
    }
    if (command === 'clear-exhausted') {
      if (!a || !own(a, 'exhausted_at')) return { verdict: 'PROCEED', account, exhausted: 'none' };
      delete a.exhausted_at;
      save(statePath, state, lock, sentinels);
      return { verdict: 'PROCEED', account, exhausted: 'cleared' };
    }
    id(options.id);
    if (!a || !own(a.jobs, options.id)) refuse('missing-job');
    const job = a.jobs[options.id];
    const reprice = command === 'settle' && job.status === 'settled' && job.released === true && !own(job, 'repriced')
      && money(job.actual_usd) === 0n && !options.id.startsWith('proof:');
    if (job.status === 'settled' && !reprice) refuse('already-settled');
    if (command === 'unknown') {
      job.status = 'unknown'; save(statePath, state, lock, sentinels);
      return { verdict: 'PROCEED', account, job_id: options.id, reserved_usd: usd(totals(a).reserved) };
    }
    if (command === 'operation') {
      const op = operationId(options.operation);
      if (own(job, 'operation_id') && job.operation_id !== op) refuse('operation-already-set');
      if (job.operation_id !== op) {
        job.operation_id = op;
        save(statePath, state, lock, sentinels);
      }
      return { verdict: 'PROCEED', account, job_id: options.id, operation_id: op };
    }
    if (options.completion !== 'verified') refuse('terminal-completion-required');
    const actual = money(options.usd);
    if (reprice) {
      const maximum = money(job.maximum_usd);
      job.actual_usd = usd(actual > maximum ? maximum : actual); job.repriced = true; job.settled_at = Math.floor(Date.now() / 1000);
      save(statePath, state, lock, sentinels);
      return { verdict: a.discrepancy ? 'BANK-UNKNOWN' : 'PROCEED', account, job_id: options.id, reason: 'settled' };
    }
    job.status = 'settled'; job.actual_usd = usd(actual); job.settled_at = Math.floor(Date.now() / 1000);
    if (actual > money(job.maximum_usd)) a.discrepancy = true;
    save(statePath, state, lock, sentinels);
    return { verdict: a.discrepancy ? 'BANK-UNKNOWN' : 'PROCEED', account, job_id: options.id,
      reason: a.discrepancy ? 'reservation-overrun' : 'settled' };
  } catch (e) {
    return { verdict: e.verdict || 'BANK-UNKNOWN', reason: e.verdict ? e.message : 'state-io-failure', ...(e.detail ? { detail: e.detail } : {}) };
  } finally {
    if (held) releaseLock(lock);
  }
}

const markedExhausted = (r, now) => Number.isInteger(r.exhausted_at) && now - r.exhausted_at < EXHAUSTED_TTL
  && !(Number.isInteger(r.observed_at) && r.observed_at > r.exhausted_at);

export function pickAccount(budget, env = process.env, only, withRows = false, prefer = undefined) {
  let rowsOf = () => [];
  const refusal = (r) => (withRows ? { ...r, rows: rowsOf() } : r);
  try {
    const need = money(budget);
    const config = read(configPathFor(env));
    configs(config);
    const pickEnv = { ...env, HIMMEL_API_SNAPSHOT_OPTIONAL: '1' };
    const enforce = enforcing(config);
    const now = Math.floor(Date.now() / 1000);
    const letters = Object.keys(config.accounts).sort().filter((account) => !only?.length || only.includes(account));
    if (letters.length === 0) return refusal({ verdict: 'SKIPPED-BANK', reason: 'no-role-account-configured' });
    const all = letters
      .map((account) => creditState('status', { usd: budget }, { ...pickEnv, HIMMEL_API_ACCOUNT: account }));
    rowsOf = () => all.map((r, i) => ({ account: letters[i], verdict: r.verdict === 'PROCEED' ? 'SKIPPED-BANK' : r.verdict,
      reason: r.reason ?? 'insufficient-headroom' }));
    const roomy = all.filter((r) => r.verdict === 'PROCEED' && money(r.available_est_usd) >= need);
    const marked = (r) => markedExhausted(r, now);
    const byExpiry = (x, y) => x.expires_at - y.expires_at;
    const open = roomy.filter((r) => !marked(r));
    const fresh = open.filter((r) => !r.snapshot_stale).sort(byExpiry);
    const over = all.filter((r) => !enforce && r.verdict === 'PROCEED' && !roomy.includes(r));
    const byRoom = (x, y) => Number(money(y.available_est_usd) - money(x.available_est_usd));
    const rows = fresh.length > 0 ? fresh
      : open.length > 0 ? open.sort(byExpiry)
        : [...over.filter((r) => !marked(r)).sort(byRoom), ...roomy.sort((x, y) => x.exhausted_at - y.exhausted_at),
          ...over.filter(marked).sort(byRoom)];
    if (rows.length === 0) return refusal({ verdict: 'SKIPPED-BANK', reason: 'no-account-with-headroom' });
    const pref = all[letters.indexOf(prefer)];
    const usable = !!pref && pref.key_rejected_at === undefined && (fresh.length > 0 ? fresh : open).includes(pref);
    let r = rows[0];
    if (usable) r = pref;
    const moved = () => {
      if (!pref) return 'not-allowed';
      if (pref.key_rejected_at !== undefined) return 'key-rejected';
      if (pref.verdict !== 'PROCEED') return 'not-proceed';
      if (money(pref.available_est_usd) < need) return 'no-room';
      return marked(pref) ? 'marked-exhausted' : 'stale-snapshot';
    };
    return { verdict: 'PROCEED', account: r.account, expires_at: r.expires_at,
      ...(over.includes(r) ? { over_estimate: true } : {}),
      ...(r.snapshot_unknown ? { snapshot_unknown: true } : {}),
      ...(r.snapshot_stale ? { snapshot_stale: true, age_seconds: r.age_seconds } : {}),
      ...(marked(r) ? { exhausted_at: r.exhausted_at } : {}),
      ...(prefer === undefined ? {} : r.account === prefer ? { affinity: 'kept' } : { affinity: 'moved', prefer_reason: moved() }) };
  } catch (e) {
    const r = { verdict: e.verdict || 'BANK-UNKNOWN', reason: e.verdict ? e.message : 'state-io-failure' };
    rowsOf = () => (only ?? []).map((account) => ({ account, ...r }));
    return refusal(r);
  }
}

export function configuredLetters(env = process.env) {
  const config = read(configPathFor(env));
  configs(config);
  return Object.keys(config.accounts);
}

export function keyTail(stateDir, account) {
  let text;
  try { text = readFileSync(join(stateDir, `key-${account}.env`), 'utf8'); } catch { return 'none'; }
  const line = text.split('\n').find((l) => l.startsWith('ANTHROPIC_API_KEY='));
  const key = (line ?? '').slice('ANTHROPIC_API_KEY='.length).trim().replace(/^(["'])(.*)\1$/, '$2');
  return key ? `...${key.slice(-4)}` : 'none';
}

export function accountTags(env = process.env) {
  let config;
  try { config = read(configPathFor(env)); configs(config); } catch (e) {
    return { accounts: 'unreadable', reason: e.verdict ? e.message : 'state-io-failure' };
  }
  const stateDir = dirname(config.ledger_path);
  return accountRows(env, config).map((row) => ({ ...row, key: keyTail(stateDir, row.account) }));
}
function accountRows(env, config) {
  let snapshot = null;
  try { snapshot = read(snapshotPathFor(env)); } catch {}
  const now = Math.floor(Date.now() / 1000);
  return ACCOUNTS.map((account) => {
    if (!own(config.accounts, account)) return { account, configured: false, cap_usd: null, tag: 'not configured' };
    const monthlyDay = config.accounts[account].reset_day;
    const base = { account, configured: true, cap_usd: usd(money(config.accounts[account].cap_usd)) };
    const r = creditState('status', {}, { ...env, HIMMEL_API_ACCOUNT: account, HIMMEL_API_SNAPSHOT_OPTIONAL: '1' });
    if (Number.isInteger(monthlyDay) && r.available_est_usd !== undefined) {
      Object.assign(base, { available_est_usd: r.available_est_usd,
        resets_at: new Date(monthWindow(monthlyDay, now).next * 1000).toISOString().replace('.000Z', 'Z') });
    }
    if (r.verdict !== 'PROCEED' && r.verdict !== 'SKIPPED-BANK') return { ...base, tag: 'unknown', reason: r.reason };
    if (Number.isInteger(r.key_rejected_at)) return { ...base, tag: 'key rejected' };
    if (markedExhausted(r, now)) return { ...base, tag: 'marked exhausted' };
    if (r.verdict === 'SKIPPED-BANK') return { ...base, tag: 'no room' };
    if (r.over_estimate) return { ...base, tag: 'last resort' };
    const row = object(snapshot) && object(snapshot.accounts) && own(snapshot.accounts, account) ? snapshot.accounts[account] : null;
    if (!object(row)) return { ...base, tag: 'no reading' };
    return { ...base, tag: r.snapshot_stale ? 'stale reading' : 'room' };
  });
}

const dayText = (at) => new Date(at * 1000).toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' });
export function creditLeft(env = process.env) {
  const config = read(configPathFor(env));
  configs(config);
  const now = Math.floor(Date.now() / 1000), stateDir = dirname(config.ledger_path);
  const left = [], used = [], keyRefused = [], unread = [], renewals = [];
  for (const [account, c] of Object.entries(config.accounts)) {
    const current = account === env.HIMMEL_API_ACCOUNT;
    if (!current && keyTail(stateDir, account) === 'none') continue;
    const r = creditState('status', {}, { ...env, HIMMEL_API_ACCOUNT: account, HIMMEL_API_SNAPSHOT_OPTIONAL: '1' });
    const month = Number.isInteger(c.reset_day) ? monthWindow(c.reset_day, now) : null;
    const reset = own(c, 'reset_at') ? instant(c.reset_at) : null;
    const renewed = Math.max(month?.since ?? 0, reset !== null && reset <= now ? reset : 0, r.observed_at ?? 0);
    if (Number.isInteger(r.key_rejected_at)) keyRefused.push(account);
    else if (current || r.verdict === 'SKIPPED-BANK' || (Number.isInteger(r.exhausted_at) && r.exhausted_at >= renewed)) {
      used.push(account);
      for (const at of [month?.next, reset]) if (at > now) renewals.push({ at, account });
    } else (r.verdict === 'PROCEED' || r.reason === 'ledger-locked-or-unwritable' ? left : unread).push(account);
  }
  if (left.length > 0) return `left: ${left.join(', ')}`;
  if (used.length === 0) return 'left: none, every key is refused';
  const next = renewals.sort((x, y) => x.at - y.at)[0];
  const only = used.length + keyRefused.length + unread.length === 1;
  return `none: ${only ? `Your only API account (${used[0]}) is used up.` : `All API accounts are used up (${used.join(', ')}).`}`
    + (keyRefused.length > 0 ? ` The key of ${keyRefused.join(', ')} is refused.` : '')
    + (unread.length > 0 ? ` The credit record of ${unread.join(', ')} cannot be read, so it takes no calls.` : '')
    + ' Work that runs on the API stops: reviews, judges, evals and bulk jobs.'
    + (next ? ` The next credit comes on ${dayText(next.at)} (${next.account}).` : ' Your settings do not say when the next credit comes.');
}

function checkLockPlaces(env, locks, ledger, snapshot) {
  const no = (detail) => refuse('lock-path-in-use', 'BANK-UNKNOWN', `${detail}; nothing was changed`);
  const look = (read, path) => {
    try { return read(path, { bigint: true }); } catch (e) {
      return e.code === 'ENOENT' ? null : no(`${path} cannot be checked (${e.code})`);
    }
  };
  const id = (path, read = statSync) => {
    const s = look(read, path);
    if (s && read === lstatSync && (!s.isFile() || s.nlink !== 1n)) no(`${path} is not a regular file with one link`);
    return s && `${s.dev}:${s.ino}`;
  };
  const facts = (path, read) => ({ path, id: id(path, read), folder: id(dirname(path)), name: basename(path).toUpperCase().toLowerCase() });
  const roster = configPathFor(env);
  const beside = (name) => join(dirname(roster), name);
  const files = [[ledger, 'ledger'], [roster, 'account list'], [beside('roles.json'), 'role map'],
    [beside('affinity.json'), 'pin store'], [snapshot, 'credit snapshot']].map(([path, what]) => ({ ...facts(path), what }));
  for (const lock of new Set(locks)) {
    for (const end of ['', '.pid', '.reclaim', '.reclaim.pid']) {
      const mine = facts(`${lock}${end}`, end.endsWith('.pid') ? lstatSync : statSync);
      const hit = files.find((f) => (f.name === mine.name && f.folder === mine.folder) || (mine.id && f.id === mine.id));
      if (hit) no(`the lock uses ${mine.path}, which is ${hit.path}, the configured ${hit.what}: change that setting`);
    }
  }
}

export function refreshSnapshot(env, account, { remaining, grant, starts, expires, readAt, source = 'operator-console-snapshot', expect, pulled = false }) {
  let lock = null, snapshotLock = null;
  try {
    if (!ACCOUNTS.includes(account)) refuse('account-required');
    const config = read(configPathFor(env));
    configs(config);
    if (!own(config.accounts, account)) refuse('account-not-configured');
    const c = config.accounts[account];
    const ledgerPath = realPathOf(resolve(config.ledger_path));
    const held = `${ledgerPath}.lock`;
    const path = realPathOf(snapshotPathFor(env));
    const guard = `${path}.lock`;
    checkLockPlaces(env, [guard, held], ledgerPath, path);
    const deadline = Date.now() + lockWaitMs(env);
    if (guard !== held) {
      takeLock(guard, env, lockWaitMs(env), 'snapshot-locked-or-unwritable', 'snapshot');
      snapshotLock = guard;
    }
    takeLock(held, env, Math.max(0, deadline - Date.now())); lock = held;
    if (realPathOf(snapshotPathFor(env)) !== path || realPathOf(resolve(config.ledger_path)) !== ledgerPath) {
      refuse('lock-path-in-use', 'BANK-UNKNOWN', 'a credit path changed while waiting for the locks');
    }
    const snapshot = existsSync(path) ? read(path) : { version: 1, accounts: {} };
    if (!object(snapshot) || snapshot.version !== 1 || !object(snapshot.accounts)) refuse('invalid-snapshot');
    const prior = snapshot.accounts[account];
    const s = { ...(prior ?? {}) };
    if (expect && (!object(prior) || Object.keys(expect).some((k) => prior[k] !== expect[k]))) refuse('grant-changed');
    const day = (d) => {
      const t = Date.parse(`${d}T00:00:00Z`);
      if (!/^\d{4}-\d{2}-\d{2}$/.test(d ?? '') || !Number.isFinite(t) || new Date(t).toISOString().slice(0, 10) !== d) refuse('invalid-date');
      return Math.floor(t / 1000);
    };
    if (grant !== undefined) {
      Object.assign(s, { grant_usd: usd(money(grant)), starts_at: day(starts), expires_at: day(expires),
        exclusive_org: true, discrepancy: false });
    } else if (!own(snapshot.accounts, account)) refuse('missing-snapshot');
    Object.assign(s, { organization_id: c.organization_id, cycle_id: c.cycle_id });
    let left = money(remaining);
    const granted = money(s.grant_usd);
    if (pulled && object(prior)) { const was = money(prior.remaining_usd); if (left > was) left = was; }
    if (left > granted) refuse('unreconciled-amounts');
    const ledger = existsSync(ledgerPath) ? read(ledgerPath) : { version: 1, accounts: {} };
    ledgerCheck(ledger);
    const now = Math.floor(Date.now() / 1000);
    if (!pulled && source === 'operator-console-snapshot') {
      if (readAt === undefined) refuse('reading-time-required', 'BANK-UNKNOWN', 'say when the billing page showed this figure: --read-at 2027-01-01T06:40+01:00');
      const seen = Date.parse(readAt);
      if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2})?(Z|[+-]\d{2}:\d{2})$/.test(readAt) || !Number.isFinite(seen)) refuse('invalid-reading-time');
      day(readAt.slice(0, 10));
      s.observed_at = Math.floor(seen / 1000);
      if (s.observed_at > now || s.observed_at < s.starts_at) refuse('invalid-reading-time', 'BANK-UNKNOWN', 'the reading lies in the future or before the grant started');
      s.entered_at = s.observed_at;
      s.reconciled_spent_usd = usd(0n);
      delete s.pulled_at;
    } else {
      const same = object(prior) && ['grant_usd', 'starts_at', 'expires_at'].every((k) => prior[k] === s[k]);
      const from = same ? basis(prior) : { since: s.starts_at, entered: false, mark: '0' };
      const { spent } = totals(ledger.accounts[account], from.since, from.entered);
      const was = money(from.mark);
      const step = least(spent - was, granted - left - (same ? money(prior.grant_usd) - money(prior.remaining_usd) : 0n));
      s.reconciled_spent_usd = usd(was + atLeastZero(step));
      if (from.entered) s.entered_at = from.since; else delete s.entered_at;
      const learned = !from.entered && !(same && left === money(prior.remaining_usd));
      if (!pulled || learned) s.observed_at = now;
    }
    s.remaining_usd = usd(left);
    s.source = source;
    if (pulled) s.pulled_at = s.observed_at;
    snapshot.accounts[account] = s;
    writeFileSync(`${path}.${process.pid}.tmp`, `${JSON.stringify(snapshot, null, 2)}\n`, { mode: 0o600 });
    renameSync(`${path}.${process.pid}.tmp`, path);
    return { verdict: 'PROCEED', account, remaining_usd: s.remaining_usd,
      reconciled_spent_usd: s.reconciled_spent_usd, expires_at: s.expires_at };
  } catch (e) {
    return { verdict: e.verdict || 'BANK-UNKNOWN', reason: e.verdict ? e.message : 'state-io-failure', ...(e.detail ? { detail: e.detail } : {}) };
  } finally {
    if (lock) releaseLock(lock);
    if (snapshotLock) releaseDirLock(snapshotLock);
  }
}

const DAY = 86400;
const UNUSED_WARN_PCT = 10;
const dayOf = (t) => new Date(t * 1000).toISOString().slice(0, 10);
function expiryRow(c, s, a, account, now) {
  if (s === undefined) return { account, state: 'no-reading' };
  let credit;
  try {
    credit = spendable(c, s, a, account, now, false);
  } catch (e) {
    return e.message === 'expired-grant' ? { account, state: 'expired', expires_on: dayOf(expiresAt(c, s, account)) }
      : { account, state: 'invalid-reading', reason: e.message };
  }
  const { grant, consumed, unspent, available, age, expires } = credit;
  const elapsed = BigInt(Math.max(1, now - s.starts_at)), ahead = BigInt(expires - now);
  const projected = atLeastZero(unspent - consumed * ahead / elapsed);
  return { account, state: 'ok', grant_usd: usd(grant), remaining_usd: usd(available), expires_on: dayOf(expires),
    days_left: Math.ceil((expires - now) / DAY),
    burn_usd_per_day: usd(consumed * BigInt(DAY) / elapsed), projected_unused_usd: usd(projected),
    alert: projected * 100n > BigInt(UNUSED_WARN_PCT) * grant,
    ...(age > ROUTE_MAX_AGE ? { reading_age_days: Math.floor(age / DAY) } : {}),
  };
}
function readIfPresent(path, absent) {
  try { lstatSync(path); } catch (e) {
    if (e.code === 'ENOENT') return absent;
    refuse('unreadable-state');
  }
  return read(path);
}
export function creditExpiry(env = process.env, now = Math.floor(Date.now() / 1000)) {
  try {
    const path = configPathFor(env);
    const config = env.HIMMEL_API_CREDIT_CONFIG ? read(path) : readIfPresent(path, undefined);
    if (config === undefined) return { verdict: 'PROCEED', accounts: [] };
    configs(config);
    const { state: ledger } = openLedger(config, env, ledgerPathOf(config));
    for (const a of Object.values(ledger.accounts)) sweep(a, now, callTimeout(env));
    const snapshot = readIfPresent(env.HIMMEL_API_CREDIT_SNAPSHOT || join(stateRoot(), 'snapshot.json'), { version: 1, accounts: {} });
    if (!object(snapshot) || snapshot.version !== 1 || !object(snapshot.accounts)) refuse('invalid-snapshot');
    return { verdict: 'PROCEED', accounts: Object.keys(config.accounts).sort().map((account) => {
      return expiryRow(config.accounts[account], snapshot.accounts[account], ledger.accounts[account], account, now);
    }) };
  } catch (e) {
    return { verdict: e.verdict || 'BANK-UNKNOWN', reason: e.verdict ? e.message : 'state-io-failure', accounts: [] };
  }
}
const WARN_DAYS = 14;
export function creditDue(summary) {
  return summary.accounts.filter((r) => r.state === 'ok' && r.alert && r.days_left <= WARN_DAYS)
    .sort((a, b) => a.expires_on.localeCompare(b.expires_on));
}
export function expiryLines(summary) {
  if (summary.verdict !== 'PROCEED') return [`api-credit: unknown (${summary.reason})`];
  const cents = (v) => v.replace(/(\.\d\d)\d*$/, '$1');
  return summary.accounts.map((r) => {
    const head = `api-credit ${r.account}:`;
    if (r.state === 'no-reading') return `${head} unknown (no grant reading)`;
    if (r.state === 'invalid-reading') return `${head} unknown (unreadable grant reading: ${r.reason})`;
    if (r.state === 'expired') return `${head} expired ${r.expires_on}`;
    return `${head} ${cents(r.remaining_usd)} of ${cents(r.grant_usd)} usd spendable, expires ${r.expires_on} (${r.days_left}d),`
      + ` burn ${cents(r.burn_usd_per_day)}/d, projected unused ${cents(r.projected_unused_usd)}`
      + `${r.alert ? ' BURN-BEFORE-EXPIRY' : ''}`
      + `${r.reading_age_days === undefined ? '' : ` (reading ${r.reading_age_days}d old)`}`;
  });
}

const COST_REPORT = 'https://api.anthropic.com/v1/organizations/cost_report';
export function adminKey(env, account) {
  return namedKey(env, `ANTHROPIC_ORG_${account}_KEY`);
}
export function namedKey(env, name) {
  if (env[name]) return env[name];
  const root = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
  let files = [join(root, '.env')];
  if (env.HIMMEL_DOTENV_FILE) files = [env.HIMMEL_DOTENV_FILE];
  else {
    try {
      const common = execFileSync('git', ['-C', root, 'rev-parse', '--path-format=absolute', '--git-common-dir'],
        { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
      files.push(join(dirname(common), '.env'));
    } catch {}
  }
  for (const file of files) {
    let text;
    try { text = readFileSync(file, 'utf8'); } catch { continue; }
    for (const line of text.split('\n')) {
      if (!line.startsWith(`${name}=`)) continue;
      const value = line.slice(name.length + 1).trim().replace(/^(["'])(.*)\1$/, '$2');
      if (value) return value;
    }
  }
  return '';
}
export function centsToMicro(amount) {
  if (typeof amount !== 'string' || !/^[0-9]{1,15}(\.[0-9]{1,12})?$/.test(amount)) refuse('invalid-cost-report');
  const [whole, fraction = ''] = amount.split('.');
  const padded = fraction.padEnd(4, '0');
  return BigInt(whole) * 10000n + BigInt(padded.slice(0, 4)) + (/[1-9]/.test(padded.slice(4)) ? 1n : 0n);
}
export async function pullSnapshot(env, account, { fetchImpl = globalThis.fetch } = {}) {
  try {
    if (!ACCOUNTS.includes(account)) refuse('account-required');
    const config = read(configPathFor(env));
    configs(config);
    if (!own(config.accounts, account)) refuse('account-not-configured');
    const snapshot = read(snapshotPathFor(env));
    const row = object(snapshot) && object(snapshot.accounts) ? snapshot.accounts[account] : undefined;
    if (!object(row)) refuse('missing-snapshot');
    const grant = money(row.grant_usd);
    if (!Number.isSafeInteger(row.starts_at) || row.starts_at < 0) refuse('invalid-timestamp');
    const key = adminKey(env, account);
    if (!key) refuse('admin-key-missing');
    const startingAt = new Date(row.starts_at * 1000).toISOString().replace('.000Z', 'Z');
    let spent = 0n, page = null, complete = false;
    for (let i = 0; i < 20 && !complete; i++) {
      const url = new URL(COST_REPORT);
      url.searchParams.set('starting_at', startingAt);
      url.searchParams.set('bucket_width', '1d');
      url.searchParams.set('limit', '31');
      if (page) url.searchParams.set('page', page);
      let body, detail = 'network';
      try {
        const res = await fetchImpl(url, { headers: { 'x-api-key': key, 'anthropic-version': '2023-06-01' },
          redirect: 'error', signal: AbortSignal.timeout(15000) });
        if (!res.ok) {
          detail = res.status === 403
            ? 'http-403: the cost report needs an Admin API key, which individual Console accounts do not have'
            : `http-${res.status}`;
          throw new Error('http');
        }
        detail = 'invalid-json';
        body = await res.json();
      } catch { refuse('cost-report-unavailable', 'BANK-UNKNOWN', detail); }
      if (!object(body) || !Array.isArray(body.data)) refuse('invalid-cost-report');
      for (const b of body.data) {
        if (!object(b) || !Array.isArray(b.results)) refuse('invalid-cost-report');
        for (const r of b.results) {
          if (!object(r) || r.currency !== 'USD') refuse('invalid-cost-report');
          spent += centsToMicro(r.amount);
        }
      }
      if (typeof body.has_more !== 'boolean') refuse('invalid-cost-report');
      if (!body.has_more) complete = true;
      else if (typeof body.next_page === 'string' && body.next_page) page = body.next_page;
      else refuse('invalid-cost-report');
    }
    if (!complete) refuse('cost-report-too-long');
    return refreshSnapshot(env, account, { remaining: usd(spent >= grant ? 0n : grant - spent), source: row.source, pulled: true,
      expect: { grant_usd: row.grant_usd, starts_at: row.starts_at, expires_at: row.expires_at, cycle_id: row.cycle_id,
        remaining_usd: row.remaining_usd, observed_at: row.observed_at, reconciled_spent_usd: row.reconciled_spent_usd } });
  } catch (e) {
    return { verdict: e.verdict || 'BANK-UNKNOWN', reason: e.verdict ? e.message : 'state-io-failure', ...(e.detail ? { detail: e.detail } : {}) };
  }
}

function pickArgs(args) {
  if (args[0] !== '--usd' || args.length < 2) return null;
  const out = { usd: args[1], only: undefined, prefer: undefined, rows: false };
  for (let i = 2; i < args.length; i += 1) {
    if (args[i] === '--rows' && !out.rows) out.rows = true;
    else if (args[i] === '--only' && !out.only && i + 1 < args.length) out.only = args[++i].split(',');
    else if (args[i] === '--prefer' && out.prefer === undefined && i + 1 < args.length) out.prefer = args[++i];
    else return null;
  }
  if (out.rows && !out.only) return null;
  const letters = [...(out.only ?? []), ...(out.prefer === undefined ? [] : [out.prefer])];
  return letters.every((l) => ACCOUNTS.includes(l)) ? out : null;
}

function staleNote(r) {
  const what = r.snapshot_unknown ? 'no-snapshot (no credit reading'
    : `stale-snapshot (older than ${r.source === 'automatic-snapshot' ? `${MAX_AGE / 60} min` : `${ROUTE_MAX_AGE / 3600} h`}`;
  const stop = configuredAccount().enforce_budget
    ? `${r.snapshot_unknown ? 'our own record under the account cap' : 'the smaller of the reading and our own record'} is the hard stop: a call past it is refused before it reaches the API`
    : 'our own estimate blocks no call and the credit answer from the API is the hard stop';
  return ` ${what}: ${stop})`;
}
function main() {
  const [command, ...args] = process.argv.slice(2);
  if (command === 'pick') {
    const a = pickArgs(args);
    console.log(JSON.stringify(a ? pickAccount(a.usd, process.env, a.only, a.rows, a.prefer) : { verdict: 'BANK-UNKNOWN', reason: 'invalid-arguments' }));
    return;
  }
  if (command === 'accounts') { console.log(JSON.stringify(accountTags(process.env))); return; }
  if (command === 'credit-left') { console.log(creditLeft(process.env)); return; }
  if (command === 'expiry') {
    const summary = creditExpiry(process.env);
    if (args[0] === '--text') for (const line of expiryLines(summary)) console.log(line);
    else if (args[0] === '--due') for (const day of new Set(creditDue(summary).map((r) => r.expires_on))) console.log(day);
    else console.log(JSON.stringify(summary));
    return;
  }
  const options = {};
  if (command === 'settle' || command === 'unknown') for (const s of ['SIGTERM', 'SIGINT', 'SIGHUP']) process.on(s, () => {});
  const valued = ['--id', '--usd', '--completion', '--kind', '--intent', '--operation', '--cycle', '--keep-usd', '--version', '--rows', '--last',
    '--carry-usd', '--proof', '--allowance-usd', '--allowance-proofs', '--allowance-anchor', '--allowance-chain', '--chain'];
  for (let i = 0; i < args.length;) {
    const name = args[i]?.slice(2).replace(/-/g, '_');
    if (args[i] === '--reset' && command === 'proof-anchor' && !own(options, 'reset')) { options.reset = true; i += 1; continue; }
    if (!valued.includes(args[i]) || !args[i + 1] || own(options, name)) {
      console.log(JSON.stringify({ verdict: 'BANK-UNKNOWN', reason: 'invalid-arguments' })); return;
    }
    options[name] = args[i + 1];
    i += 2;
  }
  const result = creditState(command, options);
  if (command === 'key-ok' && result.key) { console.log(result.key); return; }
  if (command === 'clear-exhausted' && result.exhausted) { console.log(result.exhausted); return; }
  if (process.env.HIMMEL_API_CREDIT_FORMAT === 'bank') {
    if (result.account && result.grant_usd) {
      console.error(`api:${result.account} grant-cycle=${result.cycle_id} grant=${result.grant_usd} spent-est=${result.spent_est_usd} reserved=${result.reserved_usd} available-est=${result.available_est_usd} expires=${new Date(result.expires_at * 1000).toISOString()} age=${result.age_seconds} source=${result.source}${result.snapshot_stale ? staleNote(result) : ''}`);
    } else console.error(`api credit-state: ${result.reason}${result.detail ? ` (${result.detail})` : ''}`);
    console.log(result.verdict);
  } else console.log(JSON.stringify(result));
}
const isEntry = () => { try { return realpathSync(fileURLToPath(import.meta.url)) === realpathSync(process.argv[1]); } catch { return false; } };
if (process.argv[1] && isEntry()) main();
