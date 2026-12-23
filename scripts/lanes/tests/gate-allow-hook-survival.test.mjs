// scripts/lanes/tests/gate-allow-hook-survival.test.mjs
// settings-allow.test.mjs's `ruleMatches` is an
// explicit MODEL of Claude Code's own permission-list matcher (see its header
// comment), not of scripts/hooks/guard-pr-check-literal.sh,
// which is the ACTUAL structural fence that stops a rider/compound command
// from riding the ledger-append.sh / clear-review-marker.sh gateAllow `:*`
// wildcard tail (the model itself says as much — it deliberately excludes
// `:*` rules from its rider assertions, since the model "lets a `:*` tail
// absorb anything"). Two prior gate/hook PRs this shift shipped a rule backed
// only by that kind of model and failed adversarial review because the real
// hook chain was never exercised. This file spawns the REAL hook binary
// (read-only subprocess — never edited or copied here) with real PreToolUse
// JSON payloads and asserts its actual exit code/stderr, so the safety
// argument in plugin-profiles.json's `_comment_gateAllow` is checked against
// the hook's current bytes, not a description of them.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { createRequire } from 'node:module';

const { resolveBash } = createRequire(import.meta.url)('../../hooks/run-hook-with-bash.js');
const BASH_BIN = resolveBash() || 'bash';

const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const HOOK = join(REPO_ROOT, 'scripts', 'hooks', 'guard-pr-check-literal.sh');

function runHook(command, { env = {} } = {}) {
  const payload = JSON.stringify({ tool_name: 'Bash', tool_input: { command }, cwd: REPO_ROOT });
  const { status, stderr } = spawnSync(BASH_BIN, [HOOK], {
    input: payload,
    cwd: REPO_ROOT,
    env: { ...process.env, ...env },
    encoding: 'utf8',
  });
  return { status, stderr: stderr ?? '' };
}

const RIDER_COMMANDS = [
  'bash scripts/cr/ledger-append.sh amend --head abc123 --id x --set severity=crit --reason y; echo evil',
  'bash scripts/cr/ledger-append.sh finding --branch x $(echo evil)',
  'bash scripts/cr/ledger-append.sh finding --branch x `echo evil`',
  'bash scripts/cr/ledger-append.sh finding --branch x && echo evil',
  'bash scripts/cr/ledger-append.sh finding --branch x || echo evil',
  'bash scripts/cr/clear-review-marker.sh fix/x | sh',
  'bash scripts/cr/clear-review-marker.sh fix/x && echo evil',
  'bash scripts/cr/clear-review-marker.sh fix/x\necho evil',
  'bash scripts/cr/cr-scores.sh --by-branch fix/x; echo evil',
  'bash scripts/cr/cr-scores.sh --by-branch fix/x && echo evil',
  'bash scripts/cr/cr-scores.sh --by-branch fix/x | sh',
  'bash scripts/cr/cr-scores.sh --by-branch fix/x $(echo evil)',
];

for (const command of RIDER_COMMANDS) {
  test(`guard-pr-check-literal.sh denies a rider on the gateAllow wildcard tail: ${JSON.stringify(command)}`, () => {
    const { status, stderr } = runHook(command, { env: { HIMMEL_REPO: '' } });
    assert.equal(status, 2, `expected deny (rc=2), got rc=${status}: ${stderr}`);
    assert.match(stderr, /not one simple command|cannot be proven to be pathspec mentions/);
  });
}

const CLEAN_COMMANDS = [
  'bash scripts/cr/ledger-append.sh amend --head abc123 --id x --set severity=crit --reason y',
  'bash scripts/cr/clear-review-marker.sh --dry-run',
  'bash scripts/cr/cr-scores.sh --by-branch fix/x',
];

for (const command of CLEAN_COMMANDS) {
  test(`guard-pr-check-literal.sh does not deny a clean single-simple-command as a rider: ${JSON.stringify(command)}`, () => {
    const { status, stderr } = runHook(command, { env: { HIMMEL_REPO: '' } });
    if (status !== 0) assert.doesNotMatch(stderr, /not one simple command/, `denied as a rider, not just an unmet runbook condition: ${stderr}`);
  });
}
