// the suite is the spec for the trust-ledger wiring script.
//
// The properties that matter, in order:
//   1. it is REVERSIBLE byte-for-byte (the ledger's zero-behaviour-change
//      claim is untestable if removal cannot restore the file exactly);
//   2. it is IDEMPOTENT in both directions;
//   3. it never touches permissions, and never touches anybody else's hooks.

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { after, before, describe, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';

import {
  ENTRIES, install, recorderCapabilities, remove, statusOf, writeAtomic,
} from '../wire-trust-hooks.mjs';
import { EXPECTED_HOOKS } from '../shadow-ledger.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SCRIPT = path.join(HERE, '..', 'wire-trust-hooks.mjs');
const REAL_RECORDER = path.join(HERE, '..', 'shadow-ledger.mjs');

let TMP;
before(() => { TMP = makeTmpDir('wire-trust-'); });
after(() => { try { fs.rmSync(TMP, { recursive: true, force: true }); } catch { } });

const BASE = {
  permissions: {
    defaultMode: 'auto',
    allow: ['Bash(git status)'],
    deny: ['Edit(**/.claude/settings.json)'],
  },
  hooks: {
    PreToolUse: [
      { matcher: 'Bash', hooks: [{ type: 'command', command: 'node "$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js" "$CLAUDE_PROJECT_DIR/scripts/hooks/guard.sh"' }] },
    ],
    SessionStart: [
      { hooks: [{ type: 'command', command: 'bash "$CLAUDE_PROJECT_DIR/scripts/hooks/session.sh"' }] },
    ],
  },
};

const serialize = (o) => `${JSON.stringify(o, null, 2)}\n`;

function fixture(name, obj = BASE, { withRecorder = true } = {}) {
  const root = path.join(TMP, name);
  fs.mkdirSync(path.join(root, '.claude'), { recursive: true });
  if (withRecorder) {
    fs.mkdirSync(path.join(root, 'scripts', 'trust'), { recursive: true });
    fs.copyFileSync(REAL_RECORDER, path.join(root, 'scripts', 'trust', 'shadow-ledger.mjs'));
  }
  const p = path.join(root, '.claude', 'settings.json');
  fs.writeFileSync(p, serialize(obj), 'utf8');
  return p;
}

const run = (args, file) => spawnSync(process.execPath, [SCRIPT, ...args, file], { encoding: 'utf8' });

describe('the wiring table has exactly ONE definition', () => {
  test('ENTRIES here IS shadow-ledger.mjs\'s EXPECTED_HOOKS — not a copy of it', () => {
    assert.strictEqual(ENTRIES, EXPECTED_HOOKS, 'same object reference: they cannot disagree because there is only one');
  });
});

describe('reversibility — the zero-behaviour-change claim', () => {
  test('install then remove restores the file BYTE FOR BYTE', () => {
    const f = fixture('roundtrip');
    const original = fs.readFileSync(f, 'utf8');

    const on = run([], f);
    assert.equal(on.status, 0, on.stderr);
    assert.notEqual(fs.readFileSync(f, 'utf8'), original, 'install must actually change something');

    const off = run(['--off'], f);
    assert.equal(off.status, 0, off.stderr);
    assert.equal(fs.readFileSync(f, 'utf8'), original);
  });

  test('an UNTOUCHED empty event array is preserved', () => {
    const withEmpty = { ...BASE, hooks: { ...BASE.hooks, Stop: [] } };
    const f = fixture('untouched-empty', withEmpty);
    const original = fs.readFileSync(f, 'utf8');
    const on = run([], f);
    assert.equal(on.status, 0, on.stderr);
    assert.notEqual(fs.readFileSync(f, 'utf8'), original, 'install must actually change something');
    const off = run(['--off'], f);
    assert.equal(off.status, 0, off.stderr);
    assert.equal(fs.readFileSync(f, 'utf8'), original, 'Stop: [] is none of our business');
  });

  test('an empty array we DID wire into normalizes to absent', () => {
    const withEmpty = { ...BASE, hooks: { ...BASE.hooks, PostToolUse: [] } };
    const f = fixture('touched-empty', withEmpty);
    run([], f);
    run(['--off'], f);
    const s = JSON.parse(fs.readFileSync(f, 'utf8'));
    assert.equal('PostToolUse' in s.hooks, false);
    assert.deepEqual(s.hooks.PreToolUse, BASE.hooks.PreToolUse, 'everything else is untouched');
  });

  test('a settings file with NO hooks key round-trips exactly', () => {
    const f = fixture('nohooks-roundtrip', { permissions: { defaultMode: 'auto' } });
    const original = fs.readFileSync(f, 'utf8');
    run([], f);
    assert.equal(statusOf(JSON.parse(fs.readFileSync(f, 'utf8'))).wired, 7);
    run(['--off'], f);
    assert.equal(fs.readFileSync(f, 'utf8'), original);
  });

  test('removal leaves no empty event keys behind', () => {
    const f = fixture('nokeys');
    run([], f);
    run(['--off'], f);
    const s = JSON.parse(fs.readFileSync(f, 'utf8'));
    for (const k of ['Notification', 'PostToolUseFailure', 'PermissionDenied', 'PermissionRequest']) {
      assert.equal(k in s.hooks, false, `${k} must be gone, not left as []`);
    }
    assert.equal(Array.isArray(s.hooks.PreToolUse), true);
    assert.equal(Array.isArray(s.hooks.SessionStart), true);
  });
});

describe('a hand-pasted entry is REPAIRED, not reported wired', () => {
  const handPasted = (over) => ({
    permissions: BASE.permissions,
    hooks: {
      PreToolUse: [{
        matcher: 'Bash|Edit|Write|MultiEdit|NotebookEdit',
        hooks: [{ type: 'command', command: 'node "$CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs" pre', ...over }],
      }],
    },
  });

  test('a missing timeout is not "wired"', () => {
    const s = handPasted({});
    assert.equal(statusOf(s).wired, 0, 'present is not the same as canonical');
    const { settings, changed } = install(s);
    assert.equal(changed, 7, 'the malformed entry is repaired, not skipped');
    assert.equal(settings.hooks.PreToolUse[0].hooks[0].timeout, 10);
    assert.equal(settings.hooks.PreToolUse.length, 1, 'repaired in place, not duplicated');
  });

  test('a wrong matcher is repaired', () => {
    const s = handPasted({ timeout: 10 });
    s.hooks.PreToolUse[0].matcher = 'Bash';
    assert.equal(statusOf(s).wired, 0);
    const { settings } = install(s);
    assert.equal(settings.hooks.PreToolUse[0].matcher, 'Bash|Edit|Write|MultiEdit|NotebookEdit');
    assert.equal(settings.hooks.PreToolUse.length, 1);
  });

  test('a duplicate entry is collapsed to exactly one', () => {
    const { settings: on } = install(BASE);
    on.hooks.PermissionRequest.push(structuredClone(on.hooks.PermissionRequest[0]));
    assert.equal(on.hooks.PermissionRequest.length, 2);

    const { settings, changed } = install(on);
    assert.equal(changed, 1, 'the extra is removed and counted');
    assert.equal(settings.hooks.PermissionRequest.length, 1);
    assert.equal(statusOf(settings).wired, 7);
  });

  test('a duplicate is collapsed even when the survivor also needs repair', () => {
    const { settings: on } = install(BASE);
    const dupe = structuredClone(on.hooks.PreToolUse.at(-1));
    delete on.hooks.PreToolUse.at(-1).hooks[0].timeout;
    on.hooks.PreToolUse.push(dupe);

    const { settings } = install(on);
    const ours = settings.hooks.PreToolUse.filter((e) => JSON.stringify(e).includes('shadow-ledger.mjs'));
    assert.equal(ours.length, 1);
    assert.equal(ours[0].hooks[0].timeout, 10);
    assert.deepEqual(settings.hooks.PreToolUse[0], BASE.hooks.PreToolUse[0], 'the foreign hook is untouched');
  });

  test('a canonical entry is left exactly alone', () => {
    const { settings: on } = install(BASE);
    const { changed } = install(on);
    assert.equal(changed, 0, 'repair must not fire on already-correct wiring');
  });
});

describe('idempotence', () => {
  test('installing twice changes nothing the second time', () => {
    const f = fixture('idem-on');
    run([], f);
    const afterFirst = fs.readFileSync(f, 'utf8');
    const second = run([], f);
    assert.equal(second.status, 0);
    assert.match(second.stdout, /already wired/);
    assert.equal(fs.readFileSync(f, 'utf8'), afterFirst);
  });

  test('removing twice changes nothing the second time', () => {
    const f = fixture('idem-off');
    run([], f);
    run(['--off'], f);
    const afterFirst = fs.readFileSync(f, 'utf8');
    const second = run(['--off'], f);
    assert.equal(second.status, 0);
    assert.match(second.stdout, /already unwired/);
    assert.equal(fs.readFileSync(f, 'utf8'), afterFirst);
  });

  test('idempotence keys on the COMMAND, not array position', () => {
    const f = fixture('interleaved');
    run([], f);
    const s = JSON.parse(fs.readFileSync(f, 'utf8'));
    s.hooks.PreToolUse.push({ matcher: 'Write', hooks: [{ type: 'command', command: 'echo other' }] });
    fs.writeFileSync(f, serialize(s), 'utf8');

    const again = run([], f);
    assert.match(again.stdout, /already wired/);
    const final = JSON.parse(fs.readFileSync(f, 'utf8'));
    const ours = final.hooks.PreToolUse.filter((e) => JSON.stringify(e).includes('shadow-ledger.mjs'));
    assert.equal(ours.length, 1, 'exactly one of ours, never a duplicate');
  });
});

describe('what it must never touch', () => {
  test('permissions are unchanged by install and by remove', () => {
    const f = fixture('perms');
    for (const args of [[], ['--off']]) {
      run(args, f);
      const s = JSON.parse(fs.readFileSync(f, 'utf8'));
      assert.deepEqual(s.permissions, BASE.permissions);
    }
  });

  test("another owner's hooks survive install and remove", () => {
    const f = fixture('foreign');
    run([], f);
    run(['--off'], f);
    const s = JSON.parse(fs.readFileSync(f, 'utf8'));
    assert.deepEqual(s.hooks.PreToolUse, BASE.hooks.PreToolUse);
    assert.deepEqual(s.hooks.SessionStart, BASE.hooks.SessionStart);
  });

  test('a foreign hook sharing an event key is not removed with ours', () => {
    const f = fixture('shared-key');
    run([], f);
    const s = JSON.parse(fs.readFileSync(f, 'utf8'));
    s.hooks.Notification.push({ hooks: [{ type: 'command', command: 'bash notify-me.sh' }] });
    fs.writeFileSync(f, serialize(s), 'utf8');

    run(['--off'], f);
    const final = JSON.parse(fs.readFileSync(f, 'utf8'));
    assert.equal(final.hooks.Notification.length, 1, 'the foreign hook survives');
    assert.match(final.hooks.Notification[0].hooks[0].command, /notify-me\.sh/);
  });
});

describe('the wiring it produces', () => {
  test('all seven entries, with PermissionRequest and SessionStart deliberately matcher-less', () => {
    const { settings } = install(BASE);
    const { wired, total } = statusOf(settings);
    assert.equal(total, 7);
    assert.equal(wired, 7);

    const permreq = settings.hooks.PermissionRequest[0];
    assert.equal('matcher' in permreq, false, 'an interrupt counts whatever tool raised it');

    const heartbeat = settings.hooks.SessionStart.at(-1);
    assert.equal('matcher' in heartbeat, false, 'must fire on every session source, not a filtered subset');

    const pre = settings.hooks.PreToolUse.at(-1);
    assert.equal(pre.matcher, 'Bash|Edit|Write|MultiEdit|NotebookEdit');
  });

  test('every entry carries an explicit 10s timeout', () => {
    const { settings } = install(BASE);
    for (const list of Object.values(settings.hooks)) {
      for (const entry of list) {
        for (const h of entry.hooks) {
          if (!h.command.includes('shadow-ledger.mjs')) continue;
          assert.equal(h.timeout, 10, `missing timeout on: ${h.command}`);
        }
      }
    }
  });

  test('$CLAUDE_PROJECT_DIR is quoted in every command', () => {
    const { settings } = install(BASE);
    for (const list of Object.values(settings.hooks)) {
      for (const entry of list) {
        for (const h of entry.hooks) {
          if (!h.command.includes('shadow-ledger.mjs')) continue;
          assert.match(h.command, /"\$CLAUDE_PROJECT_DIR\/scripts\/trust\/shadow-ledger\.mjs"/);
        }
      }
    }
  });

  test('it invokes node directly, never bash', () => {
    const { settings } = install(BASE);
    const cmds = Object.values(settings.hooks).flat()
      .flatMap((e) => e.hooks.map((h) => h.command))
      .filter((c) => c.includes('shadow-ledger.mjs'));
    assert.equal(cmds.length, 7);
    for (const c of cmds) assert.match(c, /^node "/);
  });
});

describe('--check writes nothing', () => {
  test('it reports state and leaves the file alone', () => {
    const f = fixture('check');
    const original = fs.readFileSync(f, 'utf8');
    const r = run(['--check'], f);
    assert.equal(r.status, 0);
    assert.match(r.stdout, /0\/7 entries wired/);
    assert.match(r.stdout, /wrote nothing/);
    assert.equal(fs.readFileSync(f, 'utf8'), original);
  });

  test('it reports full wiring after an install', () => {
    const f = fixture('check-after');
    run([], f);
    const r = run(['--check'], f);
    assert.match(r.stdout, /7\/7 entries wired/);
  });
});

describe('it will not wire hooks that point at a recorder that is not there', () => {
  test('install REFUSES when the recorder is absent', () => {
    const f = fixture('adopted', BASE, { withRecorder: false });
    const original = fs.readFileSync(f, 'utf8');
    const r = run([], f);
    assert.equal(r.status, 1);
    assert.match(r.stderr, /no recorder at/);
    assert.match(r.stderr, /not part of the portable core yet/);
    assert.match(r.stderr, /shipping it for adopted projects is a follow-up/);
    assert.match(r.stderr, /supported in a himmel checkout/);
    assert.equal(fs.readFileSync(f, 'utf8'), original, 'nothing is written');
  });

  test('--off and --check still work without a recorder', () => {
    const withHooks = fixture('adopted-cleanup');
    run([], withHooks);
    const wired = fs.readFileSync(withHooks, 'utf8');

    const stranded = fixture('adopted-stranded', JSON.parse(wired), { withRecorder: false });
    assert.equal(run(['--check'], stranded).status, 0);
    const off = run(['--off'], stranded);
    assert.equal(off.status, 0, off.stderr);
    assert.equal(statusOf(JSON.parse(fs.readFileSync(stranded, 'utf8'))).wired, 0);
  });
});

describe('the write is atomic and concurrency-checked', () => {
  test('writeAtomic REFUSES when the file no longer matches the snapshot', () => {
    const f = fixture('concurrent');
    const onDisk = fs.readFileSync(f, 'utf8');
    assert.throws(
      () => writeAtomic(f, `${onDisk}// stale snapshot`, '{"clobbered":true}\n'),
      /changed while this ran/,
    );
    assert.equal(fs.readFileSync(f, 'utf8'), onDisk, 'the other writer survives');
  });

  test('writeAtomic replaces the file when the snapshot still matches', () => {
    const f = fixture('atomic-ok');
    const onDisk = fs.readFileSync(f, 'utf8');
    writeAtomic(f, onDisk, '{"ok":true}\n');
    assert.equal(fs.readFileSync(f, 'utf8'), '{"ok":true}\n');
  });

  test("a concurrent writer's permission entry is not reverted", () => {
    const f = fixture('preserve-other');
    const mutated = JSON.parse(fs.readFileSync(f, 'utf8'));
    mutated.permissions.allow.push('Bash(echo hi)');
    fs.writeFileSync(f, serialize(mutated), 'utf8');

    const r = run([], f);
    assert.equal(r.status, 0, r.stderr);
    const after = JSON.parse(fs.readFileSync(f, 'utf8'));
    assert.deepEqual(after.permissions.allow, ['Bash(git status)', 'Bash(echo hi)']);
  });

  test('no temp file is left behind', () => {
    const f = fixture('notemp');
    run([], f);
    const leftovers = fs.readdirSync(path.dirname(f)).filter((n) => n.includes('.tmp'));
    assert.deepEqual(leftovers, []);
  });
});

describe('it refuses rather than guessing', () => {
  test('invalid JSON is refused, not rewritten', () => {
    const f = path.join(TMP, 'broken.json');
    fs.writeFileSync(f, '{ not json', 'utf8');
    const r = run([], f);
    assert.equal(r.status, 1);
    assert.match(r.stderr, /REFUSED/);
    assert.equal(fs.readFileSync(f, 'utf8'), '{ not json', 'the file is untouched');
  });

  test('an unknown option is refused', () => {
    const f = fixture('badopt');
    const r = run(['--yolo'], f);
    assert.equal(r.status, 1);
    assert.match(r.stderr, /unknown option/);
  });

  test('a non-array hook value is REFUSED, not silently replaced', () => {
    const weird = { ...BASE, hooks: { ...BASE.hooks, Notification: { legacy: 'shape' } } };
    const f = fixture('weird-shape', weird);
    const original = fs.readFileSync(f, 'utf8');
    const r = run([], f);
    assert.equal(r.status, 1);
    assert.match(r.stderr, /is not an array/);
    assert.equal(fs.readFileSync(f, 'utf8'), original, 'the unrecognised shape survives');
  });

  test('a non-object hooks CONTAINER is refused, not spread', () => {
    for (const bad of [['a'], 'nope', 42]) {
      const f = fixture(`bad-container-${typeof bad}-${Array.isArray(bad)}`, { ...BASE, hooks: bad });
      const original = fs.readFileSync(f, 'utf8');
      const r = run([], f);
      assert.equal(r.status, 1, `hooks=${JSON.stringify(bad)} must be refused`);
      assert.match(r.stderr, /hooks is not an object/);
      assert.equal(fs.readFileSync(f, 'utf8'), original, 'the original survives');
    }
  });

  test('an ARRAY settings root is refused, not silently serialized away', () => {
    for (const bad of [[], [{ hooks: {} }]]) {
      const f = fixture(`array-root-${bad.length}`, bad);
      const original = fs.readFileSync(f, 'utf8');
      const r = run([], f);
      assert.equal(r.status, 1, `root=${JSON.stringify(bad)} must be refused`);
      assert.match(r.stderr, /settings root is not a JSON object/);
      assert.doesNotMatch(r.stdout, /added/, 'and must not claim it added anything');
      assert.equal(fs.readFileSync(f, 'utf8'), original, 'the original survives');
    }
  });

  test('an ambiguous default target is refused, not resolved silently', () => {
    const elsewhere = path.join(TMP, 'other-project');
    fs.mkdirSync(path.join(elsewhere, '.claude'), { recursive: true });
    fs.writeFileSync(path.join(elsewhere, '.claude', 'settings.json'), '{}\n', 'utf8');
    const env = { ...process.env };
    delete env.CLAUDE_PROJECT_DIR;
    const r = spawnSync(process.execPath, [SCRIPT, '--check'], {
      encoding: 'utf8', cwd: elsewhere, env,
    });
    assert.equal(r.status, 1);
    assert.match(r.stderr, /ambiguous target/);
    assert.doesNotMatch(r.stdout, /entries wired/, 'and reports on NO project rather than the wrong one');
  });

  test('invoked through a symlinked directory it still runs (no silent no-op)', () => {
    const f = fixture('symlinked-invocation');
    const linkedDir = path.join(TMP, 'linked-trust');
    fs.symlinkSync(path.join(HERE, '..'), linkedDir, 'dir');
    const r = spawnSync(process.execPath, [path.join(linkedDir, 'wire-trust-hooks.mjs'), '--check', f], { encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
    assert.match(r.stdout, /wire-trust-hooks:/, 'main() must have run and reported');
  });

  test('a ledger command embedded beside a foreign hook is REFUSED', () => {
    const mixed = {
      ...BASE,
      hooks: {
        ...BASE.hooks,
        Notification: [{
          hooks: [
            { type: 'command', command: 'node "$CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs" notify', timeout: 10 },
            { type: 'command', command: 'bash notify-me.sh' },
          ],
        }],
      },
    };
    const f = fixture('embedded', mixed);
    const original = fs.readFileSync(f, 'utf8');
    for (const args of [[], ['--off']]) {
      const r = run(args, f);
      assert.equal(r.status, 1, `${args[0] ?? 'on'} must refuse`);
      assert.match(r.stderr, /mixes a shadow-ledger command with other hooks/);
    }
    assert.equal(fs.readFileSync(f, 'utf8'), original, 'the operator\'s grouping is untouched');
  });

  test('a foreign multi-hook entry with NO ledger command is fine', () => {
    const multi = {
      ...BASE,
      hooks: {
        ...BASE.hooks,
        Stop: [{ hooks: [{ type: 'command', command: 'a.sh' }, { type: 'command', command: 'b.sh' }] }],
      },
    };
    const f = fixture('foreign-multi', multi);
    assert.equal(run([], f).status, 0);
    assert.equal(statusOf(JSON.parse(fs.readFileSync(f, 'utf8'))).wired, 7);
  });

  test('remove() refuses the same shape rather than mangling it', () => {
    assert.throws(() => remove({ hooks: ['x'] }), /hooks is not an object/);
    assert.throws(() => install({ hooks: 'x' }), /hooks is not an object/);
  });

  test('a null hooks value is still refused', () => {
    assert.throws(() => install({ hooks: null }), /hooks is not an object/);
  });

  test('--check reports duplicates rather than a clean 6/6', () => {
    const f = fixture('dupe-status');
    run([], f);
    const s = JSON.parse(fs.readFileSync(f, 'utf8'));
    s.hooks.PermissionRequest.push(structuredClone(s.hooks.PermissionRequest[0]));
    fs.writeFileSync(f, serialize(s), 'utf8');
    const r = run(['--check'], f);
    assert.match(r.stdout, /DUPLICATE owned entr/);
    assert.equal(statusOf(JSON.parse(fs.readFileSync(f, 'utf8'))).duplicates, 1);
  });

  test('a settings file with no hooks section still wires cleanly', () => {
    const f = fixture('nohooks', { permissions: { defaultMode: 'auto' } });
    const r = run([], f);
    assert.equal(r.status, 0, r.stderr);
    const s = JSON.parse(fs.readFileSync(f, 'utf8'));
    assert.equal(statusOf(s).wired, 7);
  });
});

describe('the report is not confused with the wiring', () => {
  test('a successful install tells the operator to VERIFY, not to believe it', () => {
    const f = fixture('says-verify');
    const r = run([], f);
    assert.match(r.stdout, /shadow-ledger\.mjs report/);
    assert.match(r.stdout, /non-zero rows/);
    assert.match(r.stdout, /PROVEN collection line/);
  });

  test('the success message no longer claims a restart is needed', () => {
    const f = fixture('says-no-restart');
    const r = run([], f);
    assert.match(r.stdout, /no restart needed/);
    assert.doesNotMatch(r.stdout, /restart claude/i);
  });
});

describe('remove() is exact', () => {
  test('it removes only our seven, counted', () => {
    const { settings: on } = install(BASE);
    const { settings: off, changed } = remove(on);
    assert.equal(changed, 7);
    assert.deepEqual(off, BASE);
  });
});

describe('himmelctl trust targets the project you are standing in', () => {
  const CLI = path.join(HERE, '..', '..', 'himmelctl', 'bin.js');
  const rootOf = (settingsFile) => path.dirname(path.dirname(settingsFile));
  const cli = (cwd, env = {}) => spawnSync(
    process.execPath,
    [CLI, 'trust', 'status'],
    { encoding: 'utf8', cwd, env: { ...process.env, CLAUDE_PROJECT_DIR: '', ...env } },
  );

  test('CLAUDE_PROJECT_DIR names the target', () => {
    const root = rootOf(fixture('cli-explicit'));
    const r = cli(os.tmpdir(), { CLAUDE_PROJECT_DIR: root });
    assert.match(r.stdout, /himmelctl trust: target/);
    assert.ok(
      r.stdout.includes(path.join(root, '.claude', 'settings.json')),
      `expected the target to be the named project, got:\n${r.stdout}`,
    );
  });

  test('without CLAUDE_PROJECT_DIR it uses the working directory, NOT the himmel checkout', () => {
    const root = rootOf(fixture('cli-ambient'));
    const r = cli(root);
    assert.ok(
      r.stdout.includes(path.join(root, '.claude', 'settings.json')),
      `expected the target to be the cwd's project, got:\n${r.stdout}`,
    );
    const himmel = path.resolve(HERE, '..', '..', '..');
    assert.ok(
      !r.stdout.includes(path.join(himmel, '.claude', 'settings.json')),
      `targeted the himmel checkout instead of the cwd:\n${r.stdout}`,
    );
  });

  test('a project with no .claude/settings.json is refused by NAME, not silently redirected', () => {
    const empty = path.join(TMP, 'cli-no-settings');
    fs.mkdirSync(empty, { recursive: true });
    const r = cli(empty);
    assert.equal(r.status, 1);
    assert.match(r.stderr, /no \.claude.settings\.json at/);
    assert.ok(!/6\/6|0\/6/.test(r.stdout), `reported on some other project:\n${r.stdout}`);
  });
});

describe('a noncanonical ledger invocation is refused, not silently doubled', () => {
  const LEDGER_CMD = 'node "$CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs"';
  const withEntry = (event, command) => ({
    ...BASE,
    hooks: {
      ...BASE.hooks,
      [event]: [
        ...(Array.isArray(BASE.hooks?.[event]) ? BASE.hooks[event] : []),
        { matcher: 'Bash', hooks: [{ type: 'command', command, timeout: 10 }] },
      ],
    },
  });

  test('install REFUSES an argument-extended ledger command', () => {
    const settings = withEntry('PreToolUse', `${LEDGER_CMD} pre --extra`);
    assert.throws(() => install(settings), /does not own/);
  });

  test('a differently-formatted settings file is REFUSED, not reformatted', () => {
    const root = path.join(TMP, 'four-space');
    fs.mkdirSync(path.join(root, 'scripts', 'trust'), { recursive: true });
    fs.copyFileSync(REAL_RECORDER, path.join(root, 'scripts', 'trust', 'shadow-ledger.mjs'));
    fs.mkdirSync(path.join(root, '.claude'), { recursive: true });
    const f = path.join(root, '.claude', 'settings.json');
    fs.writeFileSync(f, `${JSON.stringify(BASE, null, 4)}\n`, 'utf8');
    const original = fs.readFileSync(f, 'utf8');
    const r = run([], f);
    assert.equal(r.status, 1);
    assert.match(r.stderr, /formatted differently/);
    assert.equal(fs.readFileSync(f, 'utf8'), original, 'refusal must write nothing');
  });

  test('install REFUSES the UNQUOTED ledger path', () => {
    const settings = withEntry('PreToolUse', 'node $CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs pre');
    assert.throws(() => install(settings), /does not own/);
  });

  test('install REFUSES a ledger command under an event we do not own', () => {
    const settings = withEntry('SessionStart', `${LEDGER_CMD} pre`);
    assert.throws(() => install(settings), /does not own/);
  });

  test('remove REFUSES it too, rather than leaving the stray behind', () => {
    const settings = withEntry('PreToolUse', `${LEDGER_CMD} pre --extra`);
    assert.throws(() => remove(settings), /does not own/);
  });

  test('canonical entries — including duplicates — are still accepted', () => {
    const { settings: wired } = install(BASE);
    assert.doesNotThrow(() => install(wired));
    const doubled = structuredClone(wired);
    doubled.hooks.PreToolUse.push(structuredClone(
      doubled.hooks.PreToolUse.find((e) => String(e.hooks?.[0]?.command).includes('shadow-ledger')),
    ));
    assert.equal(statusOf(doubled).duplicates, 1);
    assert.doesNotThrow(() => install(doubled));
    assert.equal(statusOf(install(doubled).settings).duplicates, 0);
  });
});

describe('the capability handshake', () => {
  const REQUIRED = ENTRIES.map((s) => s.verb);

  function withFakeRecorder(name, body, obj = BASE) {
    const root = path.join(TMP, name);
    fs.mkdirSync(path.join(root, 'scripts', 'trust'), { recursive: true });
    fs.writeFileSync(path.join(root, 'scripts', 'trust', 'shadow-ledger.mjs'), body, 'utf8');
    fs.mkdirSync(path.join(root, '.claude'), { recursive: true });
    const p = path.join(root, '.claude', 'settings.json');
    fs.writeFileSync(p, serialize(obj), 'utf8');
    return p;
  }

  test('the current recorder passes the handshake with all seven verbs', () => {
    const cap = recorderCapabilities(fixture('cap-current'));
    assert.equal(cap.ok, true);
    assert.deepEqual(cap.verbs.slice().sort(), REQUIRED.slice().sort());
  });

  test('a recorder that answers nothing is INCAPABLE, not a pass', () => {
    const cap = recorderCapabilities(
      withFakeRecorder('cap-empty', '// no capabilities branch: silent fall-through, exit 0\n'),
    );
    assert.equal(cap.ok, false);
    assert.equal(cap.reason, 'empty_stdout');
    assert.deepEqual(cap.missing, REQUIRED, 'an empty answer proves nothing, so every required verb is missing');
  });

  test('a non-zero exit is refused', () => {
    const cap = recorderCapabilities(
      withFakeRecorder('cap-nonzero', 'if (process.argv[2] === "capabilities") process.exit(2);\n'),
    );
    assert.equal(cap.ok, false);
    assert.equal(cap.reason, 'nonzero_exit');
  });

  test('malformed JSON is refused', () => {
    const cap = recorderCapabilities(
      withFakeRecorder('cap-malformed', 'if (process.argv[2] === "capabilities") process.stdout.write("{not json");\n'),
    );
    assert.equal(cap.ok, false);
    assert.equal(cap.reason, 'unparseable_json');
  });

  test('a wrong recorder identity is refused', () => {
    const body = 'if (process.argv[2] === "capabilities") process.stdout.write(JSON.stringify({recorder:"not-the-ledger",verbs:'
      + JSON.stringify(REQUIRED) + '}));\n';
    const cap = recorderCapabilities(withFakeRecorder('cap-wrongid', body));
    assert.equal(cap.ok, false);
    assert.equal(cap.reason, 'wrong_recorder_id', 'the verbs cannot be trusted from a responder with the wrong identity');
  });

  test('a non-array verb list is refused', () => {
    const body = 'if (process.argv[2] === "capabilities") process.stdout.write(JSON.stringify({recorder:"himmel-shadow-ledger",verbs:"pre"}));\n';
    const cap = recorderCapabilities(withFakeRecorder('cap-nonarray', body));
    assert.equal(cap.ok, false);
    assert.equal(cap.reason, 'verbs_not_string_array');
  });

  test('a verb list with a non-string entry is refused', () => {
    const body = 'if (process.argv[2] === "capabilities") process.stdout.write(JSON.stringify({recorder:"himmel-shadow-ledger",verbs:["pre",42]}));\n';
    const cap = recorderCapabilities(withFakeRecorder('cap-nonstring', body));
    assert.equal(cap.ok, false);
    assert.equal(cap.reason, 'verbs_not_string_array');
  });

  test('a recorder missing ONE verb is refused and that verb is named', () => {
    const advertised = REQUIRED.filter((v) => v !== 'heartbeat');
    const body = 'if (process.argv[2] === "capabilities") process.stdout.write(JSON.stringify({recorder:"himmel-shadow-ledger",verbs:'
      + JSON.stringify(advertised) + '}));\n';
    const cap = recorderCapabilities(withFakeRecorder('cap-missing-one', body));
    assert.equal(cap.ok, false);
    assert.equal(cap.reason, 'missing_verbs');
    assert.deepEqual(cap.missing, ['heartbeat']);
  });

  test('install REFUSES an incapable recorder and names the missing verb', () => {
    const advertised = REQUIRED.filter((v) => v !== 'notify');
    const body = 'if (process.argv[2] === "capabilities") process.stdout.write(JSON.stringify({recorder:"himmel-shadow-ledger",verbs:'
      + JSON.stringify(advertised) + '}));\n';
    const f = withFakeRecorder('cap-install-refuse', body);
    const original = fs.readFileSync(f, 'utf8');
    const r = run([], f);
    assert.equal(r.status, 1);
    assert.match(r.stderr, /did not prove it can record every verb/);
    assert.match(r.stderr, /notify/);
    assert.match(r.stderr, /record nothing/);
    assert.equal(fs.readFileSync(f, 'utf8'), original, 'an incapable recorder writes nothing');
  });

  test('the historical recorder at c49716d5 is refused (real skew, not a stub)', (t) => {
    const repoRoot = path.resolve(HERE, '..', '..', '..');
    const have = spawnSync('git', ['cat-file', '-e', 'c49716d5^{commit}'], { cwd: repoRoot });
    assert.equal(typeof have.status, 'number',
      `git cat-file could not be run: ${have.error ?? 'terminated by signal'}`);
    if (have.status !== 0) {
      t.skip('c49716d5 is not in this repository history (the public mirror squashes per wave) '
           + '— the real-skew assertion only has meaning where that commit exists');
      return;
    }
    const show = spawnSync('git', ['show', 'c49716d5:scripts/trust/shadow-ledger.mjs'], {
      encoding: 'utf8', cwd: repoRoot,
    });
    assert.equal(show.status, 0, `git show failed: ${show.stderr}`);
    const root = path.join(TMP, 'cap-historical');
    fs.mkdirSync(path.join(root, 'scripts', 'trust'), { recursive: true });
    fs.writeFileSync(path.join(root, 'scripts', 'trust', 'shadow-ledger.mjs'), show.stdout, 'utf8');
    fs.mkdirSync(path.join(root, '.claude'), { recursive: true });
    const f = path.join(root, '.claude', 'settings.json');
    fs.writeFileSync(f, serialize(BASE), 'utf8');
    const original = fs.readFileSync(f, 'utf8');

    const cap = recorderCapabilities(f);
    assert.equal(cap.ok, false, 'the historical recorder must not pass the handshake');

    const r = run([], f);
    assert.equal(r.status, 1);
    assert.match(r.stderr, /did not prove it can record every verb/);
    assert.match(r.stderr, /\bpre\b/);
    assert.equal(fs.readFileSync(f, 'utf8'), original, 'nothing is written');
  });

  test('--off still works against an incapable recorder', () => {
    const f = withFakeRecorder('cap-off-incapable', '// silent fall-through, exit 0\n');
    fs.writeFileSync(f, serialize(install(BASE).settings), 'utf8');
    assert.equal(statusOf(JSON.parse(fs.readFileSync(f, 'utf8'))).wired, 7);

    const r = run(['--off'], f);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(statusOf(JSON.parse(fs.readFileSync(f, 'utf8'))).wired, 0);
  });

  test('--check against an incapable recorder REPORTS and writes nothing', () => {
    const advertised = REQUIRED.filter((v) => v !== 'heartbeat');
    const body = 'if (process.argv[2] === "capabilities") process.stdout.write(JSON.stringify({recorder:"himmel-shadow-ledger",verbs:'
      + JSON.stringify(advertised) + '}));\n';
    const f = withFakeRecorder('cap-check-incapable', body);
    const original = fs.readFileSync(f, 'utf8');
    const r = run(['--check'], f);
    assert.equal(r.status, 0);
    assert.match(r.stdout, /recorder compatibility UNVERIFIED/);
    assert.doesNotMatch(r.stdout, /Missing:|trust on.*REFUSE/);
    assert.equal(fs.readFileSync(f, 'utf8'), original, '--check writes nothing');
  });
});
