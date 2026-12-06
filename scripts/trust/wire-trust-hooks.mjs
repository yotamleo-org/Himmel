#!/usr/bin/env node
// wire-trust-hooks.mjs — install/remove the shadow
// ledger's hook entries in `.claude/settings.json`.
//
// WHY THIS EXISTS
// The recorder shipped behind a manual paste of six JSON blocks, and three
// consecutive chain workers measured `requests recorded 0` as a result. A
// capability that ships behind a manual paste is a capability that does not
// ship. This makes the wiring reviewable in a PR, versioned, idempotent, and
// reversible.
//
// WHY A SCRIPT IS ALLOWED TO WRITE A DENY-LISTED FILE
// `Edit(**/.claude/settings.json)` is deny-listed so nothing edits it ad hoc.
// The precedent is scripts/hooks/wire-hook-bash.mjs, which writes
// the same file: a reviewed script with a narrow, asserted mutation is the
// sanctioned path; an agent's free-form Edit is not. That distinction only
// holds while the assertions below hold, so they are unconditional.
//
// REVERSIBILITY IS A CORRECTNESS PROPERTY, NOT A CONVENIENCE
// The ledger's whole claim is that adding the recorder changes no behaviour
// and removing it changes no behaviour. `--off` therefore has to restore the
// file byte-for-byte, and the test suite asserts exactly that. If it could not,
// the claim would be untestable.
//
// ⚠ KNOWN INTERACTION — scripts/hooks/wire-hook-bash.mjs
// That script freezes the hook inventory as constants (EXPECTED_COUNTS
// { PreToolUse: 11, PostToolUse: 2, SessionStart: 3 }, EXPECTED_TOTAL 16) and
// hard-fails on ANY unexpected event key. Wiring the ledger adds entries to two
// of those and introduces four new keys, so once this script has run,
// wire-hook-bash.mjs REFUSES until its constants are reconciled.
//
// Verified across five chain workers that nothing invokes it today (only its own
// test references it), so this blocks nobody right now — and bumping its
// constants is NOT the fix, because the counts differ depending on whether the
// ledger is on or off, which a frozen constant cannot express. That is the
// point: an inventory frozen as a constant is a good gate for the file it owns
// and a trap for everything added later. The gate's job is to prove IT did not
// corrupt the file, not to forbid the file from growing. Left open
// deliberately, because it is a change to a SECURITY gate and deserves its own
// review.
//
// USAGE
//   node wire-trust-hooks.mjs            # install (idempotent)
//   node wire-trust-hooks.mjs --off      # remove (idempotent)
//   node wire-trust-hooks.mjs --check    # report state, write nothing
//   node wire-trust-hooks.mjs [--...] <settings-path>

import { spawnSync } from 'node:child_process';
import {
  existsSync, readFileSync, renameSync, statSync, unlinkSync, writeFileSync,
} from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { isMain } from '../lib/is-main.mjs';

import { EXPECTED_HOOKS } from './shadow-ledger.mjs';
import { acquireLock } from '../lib/settings-lock.mjs';
import configAudit from '../lib/config-audit.cjs';

const HERE = dirname(fileURLToPath(import.meta.url));

const LEDGER = '"$CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs"';

const TIMEOUT = 10;

const SHADOW_LEDGER_ID = 'himmel-shadow-ledger';
const CAPABILITY_TIMEOUT_MS = 10000;

export const ENTRIES = EXPECTED_HOOKS;

const commandFor = (verb) => `node ${LEDGER} ${verb}`;

function entryFor({ verb, matcher }) {
  const entry = {};
  if (matcher !== null) entry.matcher = matcher;
  entry.hooks = [{ type: 'command', command: commandFor(verb), timeout: TIMEOUT }];
  return entry;
}

const isLedgerCommand = (cmd) => typeof cmd === 'string' && cmd.includes('/scripts/trust/shadow-ledger.mjs');

function isOurs(entry) {
  const hooks = entry && entry.hooks;
  if (!Array.isArray(hooks) || hooks.length !== 1) return false;
  return isLedgerCommand(hooks[0] && hooks[0].command);
}

const CANONICAL_BY_EVENT = new Map(ENTRIES.map((s) => [s.event, commandFor(s.verb)]));

function assertNoEmbeddedLedgerHooks(settings) {
  const hooks = settings?.hooks;
  if (!hooks || typeof hooks !== 'object') return;
  for (const [event, list] of Object.entries(hooks)) {
    if (!Array.isArray(list)) continue;
    list.forEach((entry, i) => {
      const inner = entry && entry.hooks;
      if (!Array.isArray(inner)) return;
      const ledger = inner.filter((h) => isLedgerCommand(h && h.command));
      if (ledger.length === 0) return;
      if (inner.length > 1) {
        fail(
          `hooks.${event}[${i}] mixes a shadow-ledger command with other hooks — `
          + 'refusing, because on/off/status would all misreport it. '
          + 'Split the ledger command into its own entry first.',
        );
      }
      if (ledger[0].command !== CANONICAL_BY_EVENT.get(event)) {
        fail(
          `hooks.${event}[${i}] carries a shadow-ledger command this script does not own:\n`
          + `  ${ledger[0].command}\n`
          + 'Refusing. It is close enough to be recognisable and different enough that '
          + 'install would append a SECOND entry beside it — both would fire, every event '
          + `would be recorded twice, and status would still report ${ENTRIES.length}/${ENTRIES.length}. `
          + 'Remove or correct that entry first.',
        );
      }
    });
  }
}

function matchesCanonical(entry, spec) {
  return JSON.stringify(entry) === JSON.stringify(entryFor(spec));
}

function fail(message) {
  throw new Error(message);
}

function assertHooksContainer(settings) {
  if (settings === null || typeof settings !== 'object' || Array.isArray(settings)) {
    fail('settings root is not a JSON object — refusing to overwrite an unrecognised shape');
  }
  const h = settings.hooks;
  if (h === undefined) return;
  if (h === null || typeof h !== 'object' || Array.isArray(h)) {
    fail('hooks is not an object — refusing to overwrite an unrecognised shape');
  }
}

function parseJson(text, label) {
  try {
    return JSON.parse(text);
  } catch (e) {
    fail(`${label} is not valid JSON: ${e.message}`);
  }
}

function assertPermissionsUnchanged(before, after) {
  const a = JSON.stringify(before?.permissions ?? null);
  const b = JSON.stringify(after?.permissions ?? null);
  if (a !== b) fail('permissions changed — refusing to write');
}

function assertOnlyHooksChanged(before, after) {
  const strip = (o) => {
    const copy = { ...o };
    delete copy.hooks;
    return JSON.stringify(copy);
  };
  if (strip(before) !== strip(after)) fail('a non-hook section changed — refusing to write');
}

export function install(settings) {
  assertHooksContainer(settings);
  assertNoEmbeddedLedgerHooks(settings);
  const next = structuredClone(settings);
  next.hooks = next.hooks ? { ...next.hooks } : {};
  let added = 0;
  for (const spec of ENTRIES) {
    const existing = next.hooks[spec.event];
    if (existing !== undefined && !Array.isArray(existing)) {
      fail(`hooks.${spec.event} is not an array — refusing to overwrite an unrecognised shape`);
    }
    const list = Array.isArray(existing) ? [...existing] : [];
    const mine = [];
    list.forEach((e, i) => {
      if (isOurs(e) && e.hooks[0].command === commandFor(spec.verb)) mine.push(i);
    });
    if (mine.length === 0) {
      list.push(entryFor(spec));
      added += 1;
    } else {
      if (!matchesCanonical(list[mine[0]], spec)) {
        list[mine[0]] = entryFor(spec);
        added += 1;
      }
      for (let i = mine.length - 1; i >= 1; i -= 1) {
        list.splice(mine[i], 1);
        added += 1;
      }
    }
    next.hooks[spec.event] = list;
  }
  return { settings: next, changed: added };
}

export function remove(settings) {
  assertHooksContainer(settings);
  assertNoEmbeddedLedgerHooks(settings);
  const next = structuredClone(settings);
  if (!next.hooks) return { settings: next, changed: 0 };
  next.hooks = { ...next.hooks };
  let removed = 0;
  for (const spec of ENTRIES) {
    const list = next.hooks[spec.event];
    if (!Array.isArray(list)) continue;
    let removedHere = 0;
    const kept = list.filter((e) => {
      const ours = isOurs(e) && e.hooks[0].command === commandFor(spec.verb);
      if (ours) removedHere += 1;
      return !ours;
    });
    removed += removedHere;
    if (removedHere > 0 && kept.length === 0) delete next.hooks[spec.event];
    else next.hooks[spec.event] = kept;
  }
  if (removed > 0 && Object.keys(next.hooks).length === 0) delete next.hooks;
  return { settings: next, changed: removed };
}

export function statusOf(settings) {
  let duplicates = 0;
  const present = ENTRIES.filter((spec) => {
    const list = settings?.hooks?.[spec.event];
    if (!Array.isArray(list)) return false;
    const owned = list.filter((e) => isOurs(e) && e.hooks[0].command === commandFor(spec.verb));
    if (owned.length > 1) duplicates += owned.length - 1;
    return owned.some((e) => matchesCanonical(e, spec));
  });
  return { wired: present.length, total: ENTRIES.length, duplicates };
}

const serialize = (obj) => `${JSON.stringify(obj, null, 2)}\n`;

function parseArgs(argv) {
  let off = false;
  let check = false;
  const paths = [];
  for (const arg of argv) {
    if (arg === '--off') off = true;
    else if (arg === '--check') check = true;
    else if (arg.startsWith('-')) fail(`unknown option: ${arg}`);
    else paths.push(arg);
  }
  if (paths.length > 1) fail('only one settings path may be supplied');
  return { off, check, settingsPath: paths[0] };
}

function defaultSettingsPath() {
  const fromEnv = process.env.CLAUDE_PROJECT_DIR;
  if (fromEnv) return join(fromEnv, '.claude', 'settings.json');
  const own = resolve(HERE, '..', '..');
  const cwdProject = resolve(process.cwd());
  if (cwdProject !== own && existsSync(join(cwdProject, '.claude'))) {
    fail(
      `ambiguous target: you are in ${cwdProject}, which has its own .claude/, but this `
      + `script lives in ${own}. Refusing to guess which one you meant — pass the settings `
      + 'path explicitly, or set CLAUDE_PROJECT_DIR. (`himmelctl trust` always passes one.)',
    );
  }
  return join(own, '.claude', 'settings.json');
}

function recorderPathFor(settingsPath) {
  return join(dirname(dirname(settingsPath)), 'scripts', 'trust', 'shadow-ledger.mjs');
}

function assertRecorderPresent(settingsPath) {
  const recorder = recorderPathFor(settingsPath);
  if (!existsSync(recorder)) {
    fail(
      `no recorder at ${recorder} — the trust ledger is not part of the portable core yet `
      + '(shipping it for adopted projects is a follow-up). '
      + 'Trust is currently supported in a himmel checkout; run this there, or pass that checkout\'s settings path.',
    );
  }
}

function recorderMatchesTrustedCopy(settingsPath) {
  const recorder = recorderPathFor(settingsPath);
  try {
    return statSync(recorder).isFile()
      && readFileSync(recorder).equals(readFileSync(join(HERE, 'shadow-ledger.mjs')));
  } catch {
    return false;
  }
}

export function recorderCapabilities(settingsPath) {
  const recorder = recorderPathFor(settingsPath);
  const required = ENTRIES.map((s) => s.verb);
  const probed = spawnSync(process.execPath, [recorder, 'capabilities'], {
    encoding: 'utf8',
    timeout: CAPABILITY_TIMEOUT_MS,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  if (probed.error?.code === 'ETIMEDOUT') return { ok: false, reason: 'timeout', missing: required };
  if (probed.error) return { ok: false, reason: 'spawn_error', missing: required };
  if (probed.signal) {
    return { ok: false, reason: probed.signal === 'SIGTERM' ? 'timeout' : 'killed', missing: required };
  }
  if (probed.status !== 0) return { ok: false, reason: 'nonzero_exit', missing: required };
  const stdout = typeof probed.stdout === 'string' ? probed.stdout : '';
  if (!stdout.trim()) return { ok: false, reason: 'empty_stdout', missing: required };
  let parsed;
  try {
    parsed = JSON.parse(stdout);
  } catch {
    return { ok: false, reason: 'unparseable_json', missing: required };
  }
  if (parsed?.recorder !== SHADOW_LEDGER_ID) {
    return { ok: false, reason: 'wrong_recorder_id', missing: required };
  }
  const verbs = parsed.verbs;
  if (!Array.isArray(verbs) || !verbs.every((v) => typeof v === 'string')) {
    return { ok: false, reason: 'verbs_not_string_array', missing: required };
  }
  const have = new Set(verbs);
  const missing = required.filter((v) => !have.has(v));
  if (missing.length > 0) return { ok: false, reason: 'missing_verbs', missing };
  return { ok: true, verbs };
}

const CAPABILITY_REASONS = {
  spawn_error: 'the recorder could not be started',
  timeout: `the recorder did not answer within ${CAPABILITY_TIMEOUT_MS / 1000}s`,
  killed: 'the recorder was killed by a signal',
  nonzero_exit: 'the recorder exited non-zero',
  empty_stdout: 'the recorder advertised nothing (an unrecognised verb is its silent fall-through)',
  unparseable_json: 'the recorder answered with unparseable JSON',
  wrong_recorder_id: 'the recorder answered with the wrong identity',
  verbs_not_string_array: 'the recorder advertised a malformed verb list',
  missing_verbs: 'the recorder is missing verbs this tool wires',
};

function assertRecorderCapable(settingsPath) {
  const cap = recorderCapabilities(settingsPath);
  if (cap.ok) return;
  fail(
    `the recorder at ${recorderPathFor(settingsPath)} did not prove it can record every verb `
    + `this tool wires — ${CAPABILITY_REASONS[cap.reason] ?? cap.reason}. `
    + `Missing: ${cap.missing.join(', ')}. An unrecognised verb is the recorder's deliberate `
    + 'silent fall-through (fail-open is the hook contract), so these hooks would fire, exit 0, '
    + 'record nothing, and `trust status` would still report '
    + `${ENTRIES.length}/${ENTRIES.length} — an instrument reporting healthy while `
    + 'under-collecting, in the direction that makes the headline number look smaller. '
    + 'Point at a checkout whose recorder implements these verbs.',
  );
}

export function writeAtomic(settingsPath, expectedBytes, output) {
  const current = readFileSync(settingsPath, 'utf8');
  if (current !== expectedBytes) {
    fail(`${settingsPath} changed while this ran — refusing to overwrite another writer`);
  }
  const tmp = `${settingsPath}.wire-trust.${process.pid}.tmp`;
  const auditId = configAudit.pre(settingsPath, 'wire-trust-hooks.mjs');
  try {
    writeFileSync(tmp, output, 'utf8');
    renameSync(tmp, settingsPath);
  } catch (e) {
    try { unlinkSync(tmp); } catch { }
    throw e;
  }
  configAudit.post(auditId, settingsPath, 'write', 'wire-trust-hooks.mjs');
}

async function main() {
  let releaseLock;
  try {
    const args = parseArgs(process.argv.slice(2));
    const settingsPath = resolve(args.settingsPath || defaultSettingsPath());
    releaseLock = await acquireLock(settingsPath);
    const input = readFileSync(settingsPath, 'utf8');
    const before = parseJson(input, settingsPath);

    if (!args.off && !args.check) {
      assertRecorderPresent(settingsPath);
      assertRecorderCapable(settingsPath);
    }

    if (!args.check && serialize(before) !== input) {
      const crlf = input.includes('\r\n');
      fail(
        `${settingsPath} is formatted differently from how this script serializes JSON `
        + `(${crlf ? 'CRLF line endings; this script writes LF' : '2-space indent, trailing newline'}), `
        + 'so writing it would reformat the whole file and `--off` could not restore it '
        + 'byte-for-byte. Refusing: the reversibility guarantee is the point. '
        + (crlf
          ? 'Convert it to LF line endings first, or wire by hand.'
          : 'Reformat the file to 2-space indent first, or wire by hand.'),
      );
    }

    const status = statusOf(before);
    const { wired, total } = status;
    const { settings: after, changed } = args.off ? remove(before) : install(before);

    assertPermissionsUnchanged(before, after);
    assertOnlyHooksChanged(before, after);

    const verb = args.off ? 'removed' : 'added';
    if (args.check) {
      const dupes = status.duplicates;
      const recorderPresent = existsSync(recorderPathFor(settingsPath));
      const unverified = !args.off && recorderPresent && !recorderMatchesTrustedCopy(settingsPath);
      process.stdout.write(
        `wire-trust-hooks: ${wired}/${total} entries wired in ${settingsPath}; `
        + `would have ${verb} ${changed}; wrote nothing\n`
        + (dupes > 0
          ? `  ⚠ ${dupes} DUPLICATE owned entr${dupes === 1 ? 'y' : 'ies'} — each records the same `
            + 'event twice and inflates the count. Run `trust on` to converge.\n'
          : '')
        + (!args.off && !recorderPresent
          ? `  ⚠ no recorder at ${recorderPathFor(settingsPath)} — \`trust on\` would REFUSE here; `
            + 'the trust ledger is not part of the portable core yet (shipping it for adopted projects is a follow-up). '
            + 'Trust is currently supported in a himmel checkout; run this there, or pass that checkout\'s settings path.\n'
          : '')
        + (unverified
          ? `  ⚠ recorder compatibility UNVERIFIED at ${recorderPathFor(settingsPath)} — `
            + 'not an exact readable copy of the trusted installed recorder. '
            + 'Status does not execute project code; wiring counts do not prove recorder compatibility. '
            + '`trust on` runs the project recorder to check its capabilities.\n'
          : ''),
      );
      return;
    }
    if (changed === 0) {
      process.stdout.write(
        `wire-trust-hooks: ${settingsPath} already ${args.off ? 'unwired' : 'wired'} `
        + `(${wired}/${total}); no change made\n`,
      );
      return;
    }

    writeAtomic(settingsPath, input, serialize(after));
    process.stdout.write(
      `wire-trust-hooks: ${verb} ${changed} entr${changed === 1 ? 'y' : 'ies'} in ${settingsPath}; `
      + 'permissions unchanged.\n',
    );
    if (!args.off) {
      process.stdout.write(
        '  Hooks take effect on the next matching event — no restart needed. Verify with:\n'
        + '    node scripts/trust/shadow-ledger.mjs report\n'
        + '  It must show non-zero rows AND a PROVEN collection line. "It is wired" is not\n'
        + '  the same claim as "it is recording", and neither is "the rate can be trusted".\n',
      );
    }
  } catch (error) {
    process.stderr.write(`wire-trust-hooks: REFUSED — ${error.message}\n`);
    process.exitCode = 1;
  } finally {
    if (releaseLock) releaseLock();
  }
}

if (isMain(import.meta.url)) main();
