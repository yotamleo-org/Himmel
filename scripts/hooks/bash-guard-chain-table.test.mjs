// Promise: whatever a guard prints and however it ends, its chain refuses wherever the guard alone refuses
// selector: names run-hook-with-bash.js run-node.sh himmel-scope.sh hook-integrity.js resolve-node.sh hooks.json settings.json
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { join } from 'node:path';
import { jsonOf, json, ctxOf, refusal, CASES, claudeRefusesForSure, asCodex, TABLE_DIR, script, PASSES, quoted, direct, eachOf, EXITS, exitTable } from './fixtures/bash-guard-chain-testlib.mjs';

for (const [exit] of EXITS.filter(([end]) => !end.includes('child'))) {
  test(`table: whoever refuses alone refuses in the chain, for Claude Code and for Codex: ${exit}`, () => exitTable(exit));
}
test('table: the guard that must run refuses at every end but a silent exit 0', async () => {
  const faults = await Promise.all(CASES.filter((c) => !c.late && !c.label.includes('on stderr')).map(async ({ label, body }, i) => {
    const dir = join(TABLE_DIR, `must-${i}`);
    const r = await direct(`--chain --entry-timeout-s=120 --each --optional --fail-closed-when "HIMMEL_READINESS=1" ${quoted(script(dir, 'guard-readiness-tools', body))} ${quoted(PASSES[0])}`, { env: { HIMMEL_READINESS: '1' } });
    const wanted = label !== 'exit 0, no output';
    return claudeRefusesForSure(r) === wanted && asCodex([r])[0].refuses === wanted ? null : `${label}: ${JSON.stringify([r.status, r.stdout, r.stderr])}`;
  }));
  assert.deepEqual(faults.filter(Boolean), []);
});
test('before: a guard that asks still asks behind an answer with the name of another event', async () => {
  const [context, ask] = [ctxOf('PostToolUse', 'x context'), refusal({ permissionDecision: 'ask', permissionDecisionReason: 'sure?' })]
    .map((o, i) => quoted(script(TABLE_DIR, `ask-${i}`, `cat >/dev/null\n${json(o)}`)));
  const { hookSpecificOutput } = jsonOf((await eachOf([context, ask])).stdout) ?? {};
  assert.deepEqual([hookSpecificOutput?.hookEventName, hookSpecificOutput?.permissionDecision], ['PreToolUse', 'ask']);
});
