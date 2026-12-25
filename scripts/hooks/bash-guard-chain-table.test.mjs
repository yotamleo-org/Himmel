// Promise: whatever a guard prints and however it ends, its chain refuses wherever the guard alone refuses
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { join } from 'node:path';
import { run, put, jsonOf, json, ctxOf, refusal, silent, TABLE_DIR, script, PASSES, REFUSES, quoted, direct, eachOf } from './bash-guard-chain-testlib.mjs';

const REASONS = { 'with a reason': 'it says no', 'without a reason': undefined, 'with an empty reason': '' };
const OUTPUTS = [
  ['no output', ''],
  ['a text', 'echo aside'],
  ['broken JSON', "echo '{\"decision\":\"block\",}'"],
  ['an allow', json({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } })],
  ['a context', json(ctxOf('PreToolUse', 'x context'))],
  ['a mark and an allow, cannot be passed on', `printf '\\357\\273\\277'; ${json({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } })}`],
  ...Object.entries(REASONS).flatMap(([how, reason]) => [['deny', refusal({ permissionDecisionReason: reason })], ['block', { decision: 'block', reason }]]
    .flatMap(([word, answer]) => [[`${word} ${how}`, json(answer)], ...(reason ? [[`a mark and ${word} ${how}`, `printf '\\357\\273\\277'; ${json(answer)}`]] : [])])),
];
const NO = { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: 'it says no' };
OUTPUTS.push(...[
  ['deny with a reason, no event name', { hookSpecificOutput: { ...NO, hookEventName: undefined } }],
  ['deny with a reason, the name of another event', { hookSpecificOutput: { ...NO, hookEventName: 'PostToolUse' } }],
  ['deny with a reason, an unknown field beside it', { note: 1, hookSpecificOutput: NO }],
  ['deny with a reason, an unknown field inside', { hookSpecificOutput: { ...NO, note: 1 } }],
  ['deny with a number for a text', { hookSpecificOutput: { ...NO, permissionDecisionReason: 7 } }],
  ['block with a reason, an allow beside it', { decision: 'block', reason: 'it says no', hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } }],
].map(([output, o]) => [output, json(o)]), ['deny with a reason, a mark behind it', `${json({ hookSpecificOutput: NO })}; printf '\\357\\273\\277'`]);
const raw = (text) => `printf '%s\\n' '${text}'`;
const NOT_CARRIED = 'cannot be passed on';
OUTPUTS.push(
  ['deny with a reason, half a character in it', raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"it says no \\ud800"}}')],
  ['deny, half a character for a text', raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"\\ud800"}}')],
  ['block with a reason, half a character in the message', raw('{"decision":"block","reason":"it says no","systemMessage":"\\udfff"}')],
  ['block with a reason, a message beside it', json({ decision: 'block', reason: 'it says no', systemMessage: 'a note' })],
  ['block with a reason given twice', raw('{"decision":"block","reason":"old","reason":"it says no"}')],
  ['deny with a reason, the decision given twice', raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecision":"deny","permissionDecisionReason":"it says no"}}')],
  ['block with a reason, a broken byte in it', `printf '{"decision":"block","reason":"it says no \\377"}\\n'`],
  ['block, an invisible text', raw('{"decision":"block","reason":"\\u0085\\u200b"}')],
  ['two objects, the second refuses', `${json({ systemMessage: 'x' })}; ${json({ decision: 'block', reason: 'no' })}`],
  ['a text, then a refusal', `echo aside; ${json({ decision: 'block', reason: 'no' })}`],
  ['a stop of the whole turn', json({ continue: false, stopReason: 'stop here' })],
  ['a question', json(refusal({ permissionDecision: 'ask', permissionDecisionReason: 'sure?' }))],
  ['a context with half a character', raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"x \\ud800"}}')],
  [`a changed command, ${NOT_CARRIED}`, json(refusal({ permissionDecision: 'allow', updatedInput: { command: 'true' } }))],
  [`a decision put off, ${NOT_CARRIED}`, json(refusal({ permissionDecision: 'defer' }))],
  [`an allow after a deny, ${NOT_CARRIED}`, raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecision":"allow"}}')],
  [`an approve after a block, ${NOT_CARRIED}`, raw('{"decision":"block","decision":"approve","reason":"no"}')],
  [`a deny under a name given twice, ${NOT_CARRIED}`, raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny"},"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"x"}}')],
  [`a deny under an escaped name, then an allow, ${NOT_CARRIED}`, raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permission\\u0044ecision":"deny","permissionDecision":"allow"}}')],
  [`an allow for another event, ${NOT_CARRIED}`, json({ hookSpecificOutput: { hookEventName: 'PostToolUse', permissionDecision: 'allow' } })],
  [`an allow without an event, ${NOT_CARRIED}`, json({ hookSpecificOutput: { permissionDecision: 'allow' } })],
  [`an allow with an unknown field, ${NOT_CARRIED}`, json({ note: 1, hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } })],
  [`an allow with half a character, ${NOT_CARRIED}`, raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"\\ud800"}}')],
  [`an allow with a broken byte, ${NOT_CARRIED}`, `printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"\\377"}}\\n'`],
  [`an allow and a stop, ${NOT_CARRIED}`, json({ continue: false, hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow' } })],
  ['a context given twice', raw('{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"x","additionalContext":"y"}}')],
  ['an allow, a context and a message', json({ systemMessage: 'a note', hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow', permissionDecisionReason: 'known', additionalContext: 'x' } })],
);
const EXITS = [['exit 0', 'exit 0'], ['exit 1', 'exit 1'], ['exit 2', 'exit 2'], ['exit 3', 'exit 3'], ['SIGTERM', 'kill -TERM $$; sleep 9'], ['SIGKILL', 'kill -9 $$; sleep 9'],
  ['a child holds the output, exit 0', 'exit 0', 'sleep 9 &'], ['a child holds the output, exit 2', 'exit 2', 'sleep 9 &'], ['a child holds the output, SIGKILL', 'kill -9 $$; sleep 9', 'sleep 9 &']];
const CASES = EXITS.flatMap(([exit, end, first = '']) => OUTPUTS.flatMap(([output, out]) => ['', 'echo unrelated >&2'].map((text) => ({
  label: `${exit}, ${output}${text ? ', a text on stderr' : ''}`, body: ['cat >/dev/null', first && `{ ${first} }`, out, text, end].filter(Boolean).join('\n'), late: Boolean(first), reason: /with a reason/.test(output),
}))));
const strictJson = (text) => {
  try { return JSON.parse(text); } catch { return null; }
};
const saysNo = (o) => (o?.decision === 'block' ? { reason: o.reason } : o?.hookSpecificOutput?.permissionDecision === 'deny' ? { reason: o.hookSpecificOutput.permissionDecisionReason } : null);
const denies = (r) => r.status === 2 || Boolean(saysNo(strictJson(r.stdout.trim())));
const stops = (r) => strictJson(r.stdout.trim())?.continue === false;
const claudeRefuses = (r) => denies(r) || stops(r);
const plainNo = (o) => {
  const { hookEventName, permissionDecision, permissionDecisionReason: why, ...more } = o?.hookSpecificOutput ?? {};
  const keys = Object.keys(o ?? {}).filter((k) => k !== 'systemMessage').join();
  const said = keys === 'decision,reason' && o.decision === 'block' ? o.reason
    : keys === 'hookSpecificOutput' && hookEventName === 'PreToolUse' && permissionDecision === 'deny' && Object.keys(more).length === 0 ? why : null;
  return typeof said === 'string' && Boolean(said.trim());
};
const claudeRefusesForSure = (r) => {
  const text = r.stdout.trim();
  return text.startsWith('{') ? plainNo(strictJson(text)) || stops(r) : r.status === 2;
};
const claudeAllows = (r) => {
  const specific = strictJson(r.stdout.trim())?.hookSpecificOutput;
  return r.status !== 2 && specific?.permissionDecision === 'allow' && specific.hookEventName === 'PreToolUse';
};
const CODEX = `import base64, json, sys
def once(pairs):
    if len(dict(pairs)) != len(pairs): raise ValueError('a key given twice')
    return dict(pairs)
def strings(value):
    if isinstance(value, str): value.encode('utf-8')
    for part in value.values() if isinstance(value, dict) else value if isinstance(value, list) else []: strings(part)
def read(out):
    answer = json.loads(out.decode('utf-8'), object_pairs_hook=once)
    strings(answer)
    return answer
def plain(answer):
    answer.pop('systemMessage', None)
    inner = answer.get('hookSpecificOutput')
    if set(answer) == {'decision', 'reason'}: return answer['decision'] == 'block' and bool(answer['reason'].strip())
    return set(answer) == {'hookSpecificOutput'} and set(inner) == {'hookEventName', 'permissionDecision', 'permissionDecisionReason'} and inner['hookEventName'] == 'PreToolUse' and inner['permissionDecision'] == 'deny' and bool(inner['permissionDecisionReason'].strip())
def allows(status, out):
    try: inner = read(base64.b64decode(out)).get('hookSpecificOutput') or {}
    except Exception: return False
    return status == 0 and inner.get('permissionDecision') == 'allow' and inner.get('hookEventName') == 'PreToolUse'
def judge(status, out, err):
    out, err = base64.b64decode(out), base64.b64decode(err)
    if status == 2: return [bool(err.decode('utf-8', 'replace').strip()), True]
    if status != 0 or not out.lstrip().startswith(b'{'): return [False, True]
    try: answer = read(out)
    except Exception: return [False, False]
    try: return [plain(answer), True]
    except Exception: return [False, True]
json.dump([judge(*r) + [allows(*r[:2])] for r in json.load(sys.stdin)], sys.stdout)
`;
function asCodex(results) {
  const r = spawnSync('python3', ['-I', '-c', CODEX], { input: JSON.stringify(results.map((one) => one.raw)), encoding: 'utf8', maxBuffer: 1 << 26 });
  assert.equal(r.status, 0, r.stderr);
  return JSON.parse(r.stdout).map(([refuses, readable, allows]) => ({ refuses, readable, allows }));
}

const PLACES = {
  first: (x) => [x, quoted(...PASSES)],
  middle: (x) => [quoted(PASSES[0]), x, quoted(PASSES[1])],
  last: (x) => [quoted(...PASSES), x],
  'before a guard that refuses': (x) => [x, quoted(REFUSES)],
};
for (const [exit] of EXITS) {
  test(`table: whoever refuses alone refuses in the chain, for Claude Code and for Codex: ${exit}`, async () => {
    const rows = await Promise.all(CASES.filter((c) => c.label.startsWith(`${exit}, `) && (exit.includes('child') || !c.late)).map(async (one, i) => {
      const path = script(TABLE_DIR, `case-${exit.replace(/\W/g, '-')}-${i}`, one.body);
      const at = `--window-s=${one.late ? 4 : 60} ${quoted(path)}`;
      return { ...one, runs: await Promise.all([direct(quoted(path), { late: one.late }), ...Object.values(PLACES).map((place) => eachOf(place(at), one.late))]) };
    }));
    const codex = asCodex(rows.flatMap((row) => row.runs));
    const faults = rows.flatMap(({ label, reason, runs: [lone, ...chained] }, row) => chained.flatMap((r, n) => {
      const alone = codex[row * 5];
      const here = codex[row * 5 + n + 1];
      const place = Object.keys(PLACES)[n];
      const other = place === 'before a guard that refuses';
      const strict = label.includes(NOT_CARRIED);
      const own = other ? !r.stderr.endsWith('the next one refuses\n') : r.status === 2 || claudeRefuses(r);
      const mine = strict || (other ? denies(lone) : claudeRefuses(lone));
      return [
        (other || mine) && !claudeRefusesForSure(r) && 'the call runs on Claude Code',
        (other || strict || denies(lone) || alone.refuses) && !here.refuses && 'the call runs on Codex',
        !here.readable && 'Codex cannot read the answer',
        own !== mine && 'this guard answers in another way than alone',
        r.status === 2 && !r.stderr.trim() && 'a refusal without a text',
        mine && reason && !(r.status === 0 ? r.stdout : r.stderr).includes('it says no') && 'the reason is lost',
        label.includes('a question') && !mine && !other && !r.stdout.includes('"permissionDecision":"ask"') && 'the question is lost',
        /^\uFEFF|\uFEFF\s*$/.test(r.stdout) && 'the mark is still there',
        (claudeAllows(r) || here.allows) && !(claudeAllows(lone) && alone.allows) && 'a permission that this guard did not give',
        !other && !mine && claudeAllows(lone) && alone.allows && !(claudeAllows(r) && here.allows) && 'the permission is lost',
      ].filter(Boolean).map((why) => `${label}; ${place}: ${why}: ${JSON.stringify([r.status, r.stdout, r.stderr])}`);
    }));
    assert.deepEqual(faults, []);
  });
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
