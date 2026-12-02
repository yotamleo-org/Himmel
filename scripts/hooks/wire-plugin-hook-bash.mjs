#!/usr/bin/env node
// hooks/wire-plugin-hook-bash.mjs — sanctioned plugin wiring chokepoint.
// Kept separate from wire-hook-bash.mjs because installed-plugin commands use
// CLAUDE_PLUGIN_ROOT plus optional project-local targets, a different grammar.

import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const EXPECTED_COUNTS = Object.freeze({
  PreToolUse: 24,
  SessionStart: 7,
  SessionEnd: 4,
  Notification: 1,
  PostToolUse: 3,
  PostToolUseFailure: 3,
});
const EXPECTED_HOOKS = Object.freeze([
  { event: 'PreToolUse', script: 'inject-minerva-critic.sh', source: 'plugin' },
  { event: 'PreToolUse', script: 'block-docker-privesc.sh' },
  // infra, database and docker destroy verbs (audit gap G9).
  { event: 'PreToolUse', script: 'block-infra-destroy.sh' },
  { event: 'PreToolUse', script: 'block-merged-pr-commit.sh' },
  { event: 'PreToolUse', script: 'block-unresolved-cr-merge.sh' },
  // Fail CLOSED when this hook is missing AND the
  // session is a DISPATCHED WORKER. `--optional` alone exits 0 on a missing
  // script, so a worker holding Edit(<worktree>/**) + Bash(node *)/Bash(bash *)
  // could DELETE this file — one command — and silently disable the guard for
  // every later tool call.
  // The marker is WORKER-NESS, not the provider. HIMMEL_WORKER=1 is minted by
  // the dispatchers' child env (claudexChildEnv in scripts/telegram/spawn-claudex.ts),
  // and it asserts the session runs in a himmel worktree where this hook is
  // guaranteed present. Its absence is the NORMAL state for an interactive
  // session whose cwd is outside a himmel checkout (the luna vault), where the
  // hook legitimately does not exist; keying on a provider env would brick it.
  { event: 'PreToolUse', script: 'block-worker-write-fence.sh', failClosedWhen: 'HIMMEL_WORKER=1' },
  { event: 'PreToolUse', script: 'block-graphify-egress.sh' },
  { event: 'PreToolUse', script: 'block-rogue-codex-exec.sh' },
  { event: 'PreToolUse', script: 'block-lesson-enforcement-writes.sh', failClosedWhen: 'HIMMEL_LESSON_LOOP=1' },
  { event: 'PreToolUse', script: 'guard-implementor-dispatch.sh' },
  { event: 'PreToolUse', script: 'guard-chief-dispatch.sh', failClosedWhen: 'HIMMEL_CONSOLE=1' },
  { event: 'PreToolUse', script: 'guard-subagent-model.sh' },
  { event: 'PreToolUse', script: 'guard-retask-channel.sh' },
  { event: 'PreToolUse', script: 'guard-chief-foreground.sh', failClosedWhen: 'HIMMEL_CONSOLE=1' },
  // plugin-shipped so it fires in a salus session too, where
  // $CLAUDE_PROJECT_DIR/scripts/hooks/ does not exist.
  { event: 'PreToolUse', script: 'block-agent-native-egress.sh', source: 'plugin' },
  // plugin-shipped because a judge's cwd is under ~/.cache, outside
  // any checkout, where project settings and $CLAUDE_PROJECT_DIR never load.
  { event: 'PreToolUse', script: 'guard-judge-writes.sh', source: 'plugin' },
  // plugin-shipped so its release-state file fence fires in every session,
  // checkout or not.
  { event: 'PreToolUse', script: 'guard-rm-writes.sh', source: 'plugin' },
  // plugin-shipped so an adopter repo gets the sleepless busy-loop deny too;
  // it names no repo script.
  { event: 'PreToolUse', script: 'block-busy-loop.sh', source: 'plugin' },
  // plugin-shipped because a session started from the vault never loads a
  // himmel project hook; POC, opt-in via HIMMEL_VAULT_SWEEP_DENY=1.
  { event: 'PreToolUse', script: 'block-vault-sweep.sh', source: 'plugin' },
  // plugin-shipped so an adopter repo gets the walled-host WebFetch redirect
  // too; it names the himmel fetcher only when the checkout has one.
  { event: 'PreToolUse', script: 'redirect-webfetch-walled-hosts.sh', source: 'plugin' },
  { event: 'PreToolUse', script: 'steer-t3-tool-calls.sh', source: 'plugin' },
  { event: 'PreToolUse', script: 'block-token-shaped-web-query.sh', source: 'plugin' },
  // the readiness role's exact-tool allow-list. HIMMEL_READINESS=1 is the role marker (set only by the trusted readiness
  // launcher, headed-arm-worker.sh): with it a missing script fails CLOSED, without it this hook is absent or silent. It is
  // the project-delivered copy (scripts/hooks/) behind the runner's lone `--optional --fail-closed-when HIMMEL_READINESS=1`
  // protocol, never a second registration in the project inventory.
  { event: 'PreToolUse', script: 'guard-readiness-tools.sh', failClosedWhen: 'HIMMEL_READINESS=1' },
  // plugin-shipped so the peer taint gate also runs in a peer desk, whose cwd is
  // an empty dir outside every checkout; the last PreToolUse group.
  { event: 'PreToolUse', script: 'peer-taint-gate.sh', source: 'plugin' },
  { event: 'SessionStart', script: 'inject-where-are-we.sh' },
  { event: 'SessionStart', script: 'inject-doc-freshness.sh' },
  { event: 'SessionStart', script: 'inject-worktree-nudge.sh' },
  // pins every $CLAUDE_PROJECT_DIR-relative hook to its
  // git-committed content before any tool call in the session can run, so
  // run-hook-with-bash.js can detect a worker rewriting a guard's on-disk
  // content mid-session (the vector --fail-closed-when does not
  // cover — that closes only the DELETE case). See run-hook-with-bash.js's
  // "hook integrity" section for the read side.
  { event: 'SessionStart', script: 'record-hook-integrity.sh' },
  // records the PRIMARY checkout's tracked `git status
  // --porcelain` output at session start, keyed by session_id, so
  // detect-dirty-primary.sh (a PostToolUse hook in the PROJECT chain, not
  // this one — a Bash-mediated write bypasses block-edit-on-main.sh's
  // Edit/Write/MultiEdit/NotebookEdit matcher) can later notice the
  // checkout going dirty in a way that hook never sees. Placed directly
  // after record-hook-integrity.sh, matching hooks.json's document order.
  { event: 'SessionStart', script: 'record-primary-baseline.sh' },
  // a resumed or forked session whose transcript holds a verified peer fence starts tainted.
  { event: 'SessionStart', script: 'peer-taint-resume.sh', source: 'plugin' },
  // the readiness role's trusted lease adoption: `startup` is the script's SessionStart verb. It is a silent no-op for any
  // session with no readiness attempt directory, so it needs no marker to be safe; the marker only makes a missing script
  // loud in the readiness role (an unadopted session refuses every act and finish).
  { event: 'SessionStart', script: 'readiness-session.sh', args: ['startup'], failClosedWhen: 'HIMMEL_READINESS=1' },
  { event: 'SessionEnd', script: 'refresh-where-are-we-on-end.sh' },
  { event: 'SessionEnd', script: 'jira-nudge-on-end.sh' },
  { event: 'SessionEnd', script: 'telegram-session-end.sh' },
  // the readiness role's own-lease release: `cleanup` is the script's SessionEnd verb (a silent no-op elsewhere).
  { event: 'SessionEnd', script: 'readiness-session.sh', args: ['cleanup'], failClosedWhen: 'HIMMEL_READINESS=1' },
  { event: 'Notification', script: 'telegram-notification.sh' },
  // a tool result carrying a verified peer fence taints the session, success or failure.
  { event: 'PostToolUse', script: 'peer-taint-mark.sh', source: 'plugin' },
  { event: 'PostToolUse', script: 'phi-read-mark.sh', source: 'plugin' },
  { event: 'PostToolUse', script: 'guard-retask-channel.sh' },
  { event: 'PostToolUseFailure', script: 'peer-taint-mark.sh', source: 'plugin' },
  { event: 'PostToolUseFailure', script: 'phi-read-mark.sh', source: 'plugin' },
  { event: 'PostToolUseFailure', script: 'suggest-missing-path.sh', source: 'plugin' },
]);
const COMMAND_FIELD = /("command")(\s*:\s*)("(?:\\.|[^"\\])*")/g;
const COMMAND_SENTINEL = '__WIRE_PLUGIN_HOOK_BASH_COMMAND__';

function fail(message) {
  throw new Error(message);
}

function parseJson(text, label) {
  try {
    return JSON.parse(text);
  } catch (error) {
    fail(`${label} is not valid JSON: ${error.message}`);
  }
}

function hookEntries(pluginHooks) {
  const hooks = pluginHooks?.hooks;
  if (!hooks || typeof hooks !== 'object' || Array.isArray(hooks)) {
    fail('hooks must be an object');
  }

  const unexpectedEvents = Object.keys(hooks).filter((name) => !(name in EXPECTED_COUNTS));
  if (unexpectedEvents.length > 0) {
    fail(`hook inventory has unexpected event(s): ${unexpectedEvents.join(', ')}`);
  }

  const entries = [];
  for (const [event, expected] of Object.entries(EXPECTED_COUNTS)) {
    const groups = hooks[event];
    if (!Array.isArray(groups)) fail(`hooks.${event} must be an array`);

    let count = 0;
    groups.forEach((group, groupIndex) => {
      if (!group || !Array.isArray(group.hooks)) {
        fail(`hooks.${event}[${groupIndex}].hooks must be an array`);
      }
      group.hooks.forEach((hook, hookIndex) => {
        entries.push({
          event,
          path: `hooks.${event}[${groupIndex}].hooks[${hookIndex}]`,
          hook,
        });
        count += 1;
      });
    });
    if (count !== expected) {
      fail(`hook inventory mismatch for ${event}: expected ${expected}, found ${count}`);
    }
  }

  if (entries.length !== EXPECTED_HOOKS.length) {
    fail(`hook inventory total mismatch: expected ${EXPECTED_HOOKS.length}, found ${entries.length}`);
  }
  return entries;
}

// Fixed argv words after the script path (the readiness session script's verb). They are frozen inventory constants,
// never read from a hook file or any input.
function argTail(expected) {
  return (expected.args ?? []).map((word) => ` ${word}`).join('');
}

function unwiredCommand(expected) {
  if (expected.source === 'plugin') {
    return `bash "\${CLAUDE_PLUGIN_ROOT}/hooks/${expected.script}"`;
  }
  if (expected.failClosedWhen) {
    // Derived from the entry, not hardcoded: a SECOND
    // fail-closed hook would otherwise generate a recognizer that probes
    // HIMMEL_LESSON_LOOP and names the lesson hook. Split on the FIRST '='
    // only — the value can itself contain '=' (a URL query, say). The `:-0`
    // default is kept verbatim so this entry's existing output stays
    // byte-identical; it is also correct generically, since an unset var
    // collapses to "0" and no real marker value is "0".
    const eq = expected.failClosedWhen.indexOf('=');
    const name = expected.failClosedWhen.slice(0, eq);
    const value = expected.failClosedWhen.slice(eq + 1);
    const hookName = expected.script.replace(/\.sh$/, '');
    return `bash -c 'h="$CLAUDE_PROJECT_DIR/scripts/hooks/${expected.script}"; if [ -f "$h" ]; then exec bash "$h"${argTail(expected)}; elif [ "\${${name}:-0}" = "${value}" ]; then echo "${hookName}: hook script missing while ${expected.failClosedWhen} (stale checkout?) - failing closed" >&2; exit 2; fi'`;
  }
  return `bash -c 'h="$CLAUDE_PROJECT_DIR/scripts/hooks/${expected.script}"; if [ -f "$h" ]; then exec bash "$h"${argTail(expected)}; fi'`;
}

// RUN via `command -p sh` (not sourced via `.`, not exec'd via a bare `node`).
//
// WHY not `.` (dot-source): POSIX leaves `.` with operands beyond the
// filename UNSPECIFIED, and dash — /bin/sh on Debian/Ubuntu — DROPS them:
//   dash -c '. /tmp/probe.sh a b'   -> COUNT=0 ARGS=      rc=0
//   dash -c 'sh  /tmp/probe.sh a b' -> COUNT=2 ARGS=a b   rc=0
//   bash -c '. /tmp/probe.sh a b'   -> COUNT=2 ARGS=a b   rc=0
// The dot-wired form silently dropped run-hook-with-bash.js and every hook
// argument under dash — every guardrail this plugin wires was SILENTLY OFF
// on any Debian/Ubuntu box. Running run-node.sh as a child
// process instead of sourcing it fixes this: a child process always
// receives its own argv regardless of which shell launches it.
//
// WHY `sh` and not a bare `node`: that launcher was unresolvable whenever
// node fell off PATH (the nvm-windows migration window that dropped these
// SessionEnd hooks silently). run-node.sh resolves node at
// runtime (resolve-node.sh's resolve_node()) and execs it — the same helper
// project hook scripts use, applied here to the
// launcher itself.
//
// WHY `sh` and not `bash`: Claude Code already runs the whole hook command
// through `sh -c`, so the launcher uses the same shell. run-node.sh supports
// direct execution — the `$0` case in scripts/lib/run-node.sh (and its
// byte-identical plugin copy) — so no library change was needed for path
// resolution.
//
// WHY `command -p sh` and not a bare `sh`: swapping the `.` BUILTIN for an
// external launcher adds a PATH lookup the dot form never needed, and a
// plugin runs in whatever environment the host gave it — including a GUI or
// agent launch with a pinned minimal PATH, the exact case resolve-node.sh
// exists for. Measured on a bash-`/bin/sh` station, PATH=/nonexistent, outer
// shell started by ABSOLUTE path:
//   bash -c '. "$RUN_NODE" --version'             -> rc=0   v24.20.0
//   bash -c 'sh "$RUN_NODE" --version'            -> rc=127 sh: command not found
//   bash -c 'command -p sh "$RUN_NODE" --version' -> rc=0   v24.20.0
// The `.` form survived because resolve_node() step 3 probes ABSOLUTE
// well-known locations and never consults PATH for node at all. A bare-`sh`
// wiring would therefore have traded a dash-only silent no-op for a
// restricted-PATH rc=127 — and unlike the project writer there is no
// bare-node fallback branch here at all, so the whole chain would simply be
// dead. `command -p` is the POSIX-specified "search the standard utilities
// PATH" form, so the launcher resolves from the system default whatever PATH
// was inherited.
//
// VENDORED into the plugin (marketplace/plugins/himmel-ops/hooks/run-node.sh
// + resolve-node.sh, byte-identical to scripts/lib/'s copies — same pattern
// run-hook-with-bash.js already uses), NOT sourced from
// $CLAUDE_PROJECT_DIR/scripts/lib/: that path is attacker-controlled for any
// project the plugin is active in, and sourcing an arbitrary project file
// there — unconditionally, ahead of run-hook-with-bash.js's own
// `--optional` existsSync gate — would let an untrusted opened repo execute
// code on every hook event. Routing through ${CLAUDE_PLUGIN_ROOT} instead
// keeps the launcher itself plugin-trusted, exactly like
// run-hook-with-bash.js already is, and also resolves [codex-2] (Important):
// a vendored copy ships WITH the plugin, so it is present for every
// marketplace consumer — unlike a project-local scripts/lib/run-node.sh,
// which most installs never have. No if/then/else bare-node fallback is
// needed here either: a vendored file is exactly as guaranteed-present as
// run-hook-with-bash.js already is.
function wiredCommand(expected) {
  const launcher = 'command -p sh "${CLAUDE_PLUGIN_ROOT}/hooks/run-node.sh" "${CLAUDE_PLUGIN_ROOT}/hooks/run-hook-with-bash.js"';
  if (expected.source === 'plugin') {
    return `${launcher} "\${CLAUDE_PLUGIN_ROOT}/hooks/${expected.script}"`;
  }
  const failClosed = expected.failClosedWhen
    ? ` --fail-closed-when "${expected.failClosedWhen}"`
    : '';
  return `${launcher} --optional${failClosed} "$CLAUDE_PROJECT_DIR/scripts/hooks/${expected.script}"${argTail(expected)}`;
}

// Legacy wired form: bare `node`, unresolvable if node is off PATH.
// Recognised (as unwired, in rewritePluginHooksText below) so an
// already-wired-the-old-way entry still migrates to wiredCommand() above.
function legacyWiredCommand(expected) {
  const launcher = 'node "${CLAUDE_PLUGIN_ROOT}/hooks/run-hook-with-bash.js"';
  if (expected.source === 'plugin') {
    return `${launcher} "\${CLAUDE_PLUGIN_ROOT}/hooks/${expected.script}"`;
  }
  const failClosed = expected.failClosedWhen
    ? ` --fail-closed-when "${expected.failClosedWhen}"`
    : '';
  return `${launcher} --optional${failClosed} "$CLAUDE_PROJECT_DIR/scripts/hooks/${expected.script}"${argTail(expected)}`;
}

// The two SUPERSEDED run-node.sh launcher tokens. Both are recognised (as
// unwired, in rewritePluginHooksText below) so an already-wired-the-old-way
// entry still migrates to wiredCommand() above.
//
//   `.`   POSIX-unspecified for operands beyond the filename,
//         and dash (the plugin's worst case: /bin/sh on Debian/Ubuntu) drops
//         them, silently no-op'ing every guardrail this plugin wires.
//   `sh`  a
//         bare `sh` is a PATH lookup, so a host whose PATH excludes the
//         shell's directory killed the whole chain at rc=127.
//
// See wiredCommand's header for both measured A/Bs.
function legacySourcedLauncher(token) {
  return `${token} "\${CLAUDE_PLUGIN_ROOT}/hooks/run-node.sh" "\${CLAUDE_PLUGIN_ROOT}/hooks/run-hook-with-bash.js"`;
}

function legacyDotWiredCommand(expected, token = '.') {
  const launcher = legacySourcedLauncher(token);
  if (expected.source === 'plugin') {
    return `${launcher} "\${CLAUDE_PLUGIN_ROOT}/hooks/${expected.script}"`;
  }
  const failClosed = expected.failClosedWhen
    ? ` --fail-closed-when "${expected.failClosedWhen}"`
    : '';
  return `${launcher} --optional${failClosed} "$CLAUDE_PROJECT_DIR/scripts/hooks/${expected.script}"${argTail(expected)}`;
}

function scrubHookCommands(pluginHooks) {
  const copy = parseJson(JSON.stringify(pluginHooks), 'plugin hooks clone');
  for (const { hook } of hookEntries(copy)) hook.command = COMMAND_SENTINEL;
  return copy;
}

export function assertOnlyPluginHookCommandsChanged(before, after) {
  if (JSON.stringify(scrubHookCommands(before)) !== JSON.stringify(scrubHookCommands(after))) {
    fail('a parsed field outside hook commands changed; refusing to write');
  }
}

export function rewritePluginHooksText(text) {
  const before = parseJson(text, 'plugin hooks input');
  const entries = hookEntries(before);
  const recognised = entries.map((entry, index) => {
    const expected = EXPECTED_HOOKS[index];
    if (!entry.hook || entry.hook.type !== 'command') {
      fail(`${entry.path} is not a recognised command hook`);
    }
    if (entry.event !== expected.event) {
      fail(`${entry.path} event inventory mismatch: expected ${expected.event}, found ${entry.event}`);
    }
    if (entry.hook.command === wiredCommand(expected)) return { expected, wired: true };
    if (entry.hook.command === unwiredCommand(expected)) return { expected, wired: false };
    if (entry.hook.command === legacyWiredCommand(expected)) return { expected, wired: false };
    if (entry.hook.command === legacyDotWiredCommand(expected, '.')) return { expected, wired: false };
    if (entry.hook.command === legacyDotWiredCommand(expected, 'sh')) return { expected, wired: false };
    return fail(`${entry.path} command inventory mismatch: expected ${expected.script}, found ${entry.hook.command}`);
  });

  let commandIndex = 0;
  let changed = 0;
  const output = text.replace(COMMAND_FIELD, (whole, key, separator, literal) => {
    if (commandIndex >= recognised.length) {
      fail('found a command field outside the asserted hook inventory');
    }
    const sourceValue = parseJson(literal, `command field ${commandIndex + 1}`);
    const entry = entries[commandIndex];
    if (sourceValue !== entry.hook.command) {
      fail(`text command order does not match ${entry.path}`);
    }

    const known = recognised[commandIndex];
    commandIndex += 1;
    if (known.wired) return whole;
    changed += 1;
    return `${key}${separator}${JSON.stringify(wiredCommand(known.expected))}`;
  });

  if (commandIndex !== entries.length) {
    fail(`expected ${entries.length} textual command fields, found ${commandIndex}`);
  }

  const after = parseJson(output, 'rewritten plugin hooks');
  assertOnlyPluginHookCommandsChanged(before, after);
  return { output, changed };
}

function parseArgs(argv) {
  let check = false;
  const paths = [];
  for (const arg of argv) {
    if (arg === '--check') check = true;
    else if (arg.startsWith('-')) fail(`unknown option: ${arg}`);
    else paths.push(arg);
  }
  if (paths.length > 1) fail('only one plugin hooks path may be supplied');
  return { check, hooksPath: paths[0] };
}

function defaultHooksPath() {
  const projectDir = process.env.CLAUDE_PROJECT_DIR || resolve(HERE, '..', '..');
  return join(projectDir, 'marketplace', 'plugins', 'himmel-ops', 'hooks', 'hooks.json');
}

function main() {
  try {
    const args = parseArgs(process.argv.slice(2));
    const hooksPath = resolve(args.hooksPath || defaultHooksPath());
    const input = readFileSync(hooksPath, 'utf8');
    const { output, changed } = rewritePluginHooksText(input);

    if (args.check) {
      const action = changed === 0 ? 'already wired; no change needed' : `would rewrite ${changed} hook command(s)`;
      process.stdout.write(`wire-plugin-hook-bash: check passed for ${hooksPath} — ${action}; wrote nothing\n`);
      return;
    }

    if (changed === 0) {
      process.stdout.write(`wire-plugin-hook-bash: ${hooksPath} is already wired; no change made\n`);
      return;
    }

    writeFileSync(hooksPath, output, 'utf8');
    process.stdout.write(`wire-plugin-hook-bash: rewrote ${changed} hook command(s) in ${hooksPath}; other fields unchanged\n`);
  } catch (error) {
    process.stderr.write(`wire-plugin-hook-bash: REFUSED — ${error.message}\n`);
    process.exitCode = 1;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) main();
