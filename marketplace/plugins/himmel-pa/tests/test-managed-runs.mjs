import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { chmodSync, existsSync, readFileSync, symlinkSync, writeFileSync, mkdirSync, renameSync } from 'node:fs';
import * as realFs from 'node:fs';
import { userInfo } from 'node:os';
import { join, dirname } from 'node:path';
import { PassThrough } from 'node:stream';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { OWNER_UID, SRC, makeRun, makeWorld, sleep, standardWorld } from './fixtures/world.mjs';

const mr = await import(`${SRC}managed-runs.mjs`);
const { managedPaths } = await import(`${SRC}paths.mjs`);
const { serve } = await import(`${SRC}resolver.mjs`);
const { serveShim } = await import(`${SRC}shim.mjs`);
const HARNESS = join(dirname(fileURLToPath(import.meta.url)), 'writer-harness.mjs');

const ROW_KEYS = ['runId', 'role', 'logicalName', 'generation', 'predecessorRunId', 'parentRunId', 't3', 'provider', 'lastProcess', 'state', 'stateReason', 'registeredAt', 'updatedAt'].sort();
const LOG_KEYS = {
  fence: ['at', 'generation', 'kind', 'logicalName', 'processes', 'reason', 'runId'],
  unfence: ['at', 'generation', 'kind', 'logicalName', 'process', 'runId'],
  confirm: ['at', 'generation', 'kind', 'logicalName', 'process', 'runId'],
};

function addResumer(sw, pid, conv, { ppid = sw.server.pid, start = pid * 10 } = {}) {
  sw.world.addProc({ pid, ppid, start, cmdline: ['/usr/bin/claude', '--resume', conv] });
  sw.world.addSession({ pid, sessionId: conv, procStart: start });
  sw.attestMap[`${pid}:${start}`] = { held: true, threadId: null };
}

function fenceFixture(sw, reason) {
  sw.world.setRegistry({ 'run-1': makeRun('run-1', { state: 'fenced', stateReason: reason }) });
}

async function expectRefusal(sw, evidence, reason, { proposal, extra } = {}) {
  const before = sw.world.hashes();
  const answer = await mr.resolveRun(evidence ?? sw.evidence(), sw.sources(extra));
  assert.equal(answer.refuse, true, JSON.stringify(answer));
  assert.equal(answer.reason, reason);
  if (proposal === undefined) assert.equal(answer.proposal, undefined);
  else assert.deepEqual(answer.proposal, proposal);
  assert.deepEqual(sw.world.hashes(), before);
  return answer;
}

const scenarios = [
  { id: 'R3-no-conversation', reason: 'not-registered', setup: (sw) => { sw.world.setRegistry({ 'run-1': makeRun('run-1', { provider: { kind: 'claude', instanceId: 'i', conversationId: 'other' } }) }); sw.attestMap['200:2000'].threadId = null; } },
  { id: 'R4-shared-process', reason: 'shared-process', setup: (sw) => sw.world.addProc({ pid: 200, ppid: 100, start: 2000, cmdline: ['/usr/bin/claude', '--resume', 'conv-run-1', '--session-id', 'conv-x'] }) },
  { id: 'R7-gemini', reason: 'sender-unsupported', setup: (sw) => sw.world.addProc({ pid: 200, ppid: 100, start: 2000, cmdline: ['/usr/bin/gemini', '--resume', 'conv-run-1'] }) },
  { id: 'R7-codex', reason: 'sender-unsupported', setup: (sw) => sw.world.addProc({ pid: 200, ppid: 100, start: 2000, cmdline: ['/usr/bin/codex', 'resume', 'conv-run-1'] }) },
  { id: 'R9-two-resumers', reason: 'two-resumers', proposal: { kind: 'fence', runId: 'run-1', reason: 'two-resumers' }, setup: (sw) => addResumer(sw, 210, 'conv-run-1') },
  { id: 'R10-pid-reuse', reason: 'process-changed', evidence: (sw) => sw.evidence({ procStart: '3001', procStartAfter: '3001' }) },
  { id: 'R10-start-moved', reason: 'process-changed', evidence: (sw) => sw.evidence({ procStartAfter: '3999' }) },
  { id: 'R15-title-only', reason: 'inconclusive', evidence: () => ({ title: 'x-chief', logicalName: 'run-1-chief' }) },
  { id: 'R16-no-start-record', reason: 'nonce-missing', setup: (sw) => { sw.world.setRegistry({ 'run-1': makeRun('run-1', { provider: { kind: 'claude', instanceId: 'i', conversationId: 'other' } }) }); delete sw.attestMap['200:2000']; } },
  { id: 'R17-shell-parent', reason: 'parent-not-t3', setup: (sw) => { sw.world.addProc({ pid: 250, ppid: 1, start: 2500, cmdline: ['/bin/zsh'] }); sw.world.addProc({ pid: 200, ppid: 250, start: 2000, cmdline: ['/usr/bin/claude', '--resume', 'conv-run-1'] }); } },
  { id: 'R18-a-not-b', reason: 'evidence-disagrees', setup: (sw) => sw.world.addProc({ pid: 200, ppid: 100, start: 2000, cmdline: ['/usr/bin/claude', '--resume', 'conv-else'] }) },
  { id: 'R21-fenced-two-resumers', reason: 'fenced', setup: (sw) => { fenceFixture(sw, 'two-resumers'); addResumer(sw, 210, 'conv-run-1'); } },
  { id: 'R53-peer-uid', reason: 'peer-uid', evidence: (sw) => sw.evidence({ uid: OWNER_UID + 1 }) },
  { id: 'R53-lookalike-parent', reason: 'parent-not-t3', setup: (sw) => { sw.world.addProc({ pid: 150, ppid: 1, start: 1500, cmdline: ['/usr/bin/t3', 'serve'] }); sw.world.addProc({ pid: 200, ppid: 150, start: 2000, cmdline: ['/usr/bin/claude', '--resume', 'conv-run-1'] }); } },
  { id: 'R53-server-start-mismatch', reason: 'parent-not-t3', setup: (sw) => sw.world.addProc({ pid: 100, ppid: 1, start: 1001, cmdline: ['/usr/bin/t3'] }) },
  { id: 'R53-unknown-schema', reason: 'unavailable', setup: (sw) => writeFileSync(sw.world.registryPath, JSON.stringify({ schema: 2, revision: 1, runs: {} }), { mode: 0o600 }) },
  { id: 'R53-evidence-gone', reason: 'inconclusive', setup: (sw) => sw.world.removeProc(200) },
  { id: 'R11-malformed', reason: 'unavailable', setup: (sw) => writeFileSync(sw.world.registryPath, '{not json', { mode: 0o600 }) },
  { id: 'R11-mode-0644', reason: 'unavailable', setup: (sw) => chmodSync(sw.world.registryPath, 0o644) },
  { id: 'R11-symlink', reason: 'unavailable', setup: (sw) => { const real = `${sw.world.registryPath}.real`; renameSync(sw.world.registryPath, real); symlinkSync(real, sw.world.registryPath); } },
  { id: 'R11-absent', reason: 'unavailable', setup: (sw) => realFs.rmSync(sw.world.registryPath) },
  { id: 'R63-same-conversation', reason: 'run-ambiguous', setup: (sw) => sw.world.setRegistry({ 'run-1': makeRun('run-1'), 'run-2': makeRun('run-2', { provider: { kind: 'claude', instanceId: 'i', conversationId: 'conv-run-1' } }) }) },
  { id: 'R63-same-thread-pair', reason: 'run-ambiguous', setup: (sw) => sw.world.setRegistry({ 'run-1': makeRun('run-1'), 'run-2': makeRun('run-2', { t3: { hostId: 'host-1', projectId: 'p', threadId: 'thread-run-1' } }) }) },
  { id: 'R53-unknown-state', reason: 'unavailable', setup: (sw) => sw.world.setRegistry({ 'run-1': makeRun('run-1', { state: 'wide-open' }) }) },
  { id: 'R53-run-without-provider', reason: 'unavailable', setup: (sw) => sw.world.setRegistry({ 'run-1': makeRun('run-1', { provider: null }) }) },
  { id: 'R53-run-key-mismatch', reason: 'unavailable', setup: (sw) => sw.world.setRegistry({ 'run-1': makeRun('run-9') }) },
  { id: 'R53-fenced-without-reason', reason: 'unavailable', setup: (sw) => sw.world.setRegistry({ 'run-1': makeRun('run-1', { state: 'fenced', stateReason: null }) }) },
  { id: 'R53-run-without-generation', reason: 'unavailable', setup: (sw) => sw.world.setRegistry({ 'run-1': makeRun('run-1', { generation: undefined }) }) },
  { id: 'R53-run-with-negative-generation', reason: 'unavailable', setup: (sw) => sw.world.setRegistry({ 'run-1': makeRun('run-1', { generation: -1 }) }) },
  { id: 'R53-run-with-fractional-generation', reason: 'unavailable', setup: (sw) => sw.world.setRegistry({ 'run-1': makeRun('run-1', { generation: 1.5 }) }) },
  { id: 'R53-run-with-unsafe-generation', reason: 'unavailable', setup: (sw) => sw.world.setRegistry({ 'run-1': makeRun('run-1', { generation: 2 ** 60 }) }) },
  { id: 'R53-run-with-text-generation', reason: 'unavailable', setup: (sw) => sw.world.setRegistry({ 'run-1': makeRun('run-1', { generation: '1' }) }) },
  { id: 'R53-registry-dir-mode', reason: 'unavailable', setup: (sw) => chmodSync(dirname(sw.world.registryPath), 0o755) },
  { id: 'R53-sessions-unreadable', reason: 'inconclusive', setup: (sw) => realFs.rmSync(sw.world.sessionsDir, { recursive: true }) },
  { id: 'R2-retired', reason: 'retired', setup: (sw) => sw.world.setRegistry({ 'run-1': makeRun('run-1', { state: 'retired', stateReason: 'done' }) }) },
];

for (const row of scenarios) {
  test(`${row.id} refuses ${row.reason} and leaves registry and log unchanged (R24)`, async () => {
    const sw = standardWorld();
    try {
      row.setup?.(sw);
      await expectRefusal(sw, row.evidence?.(sw), row.reason, { proposal: row.proposal });
    } finally {
      sw.world.cleanup();
    }
  });
}

test('G1 a new pid on the registered conversation is accepted and nothing is written', async () => {
  const sw = standardWorld();
  try {
    const before = sw.world.hashes();
    const answer = await mr.resolveRun(sw.evidence(), sw.sources());
    assert.deepEqual(answer, { accept: true, run: { runId: 'run-1', role: 'chief', logicalName: 'run-1-chief', generation: 1 } });
    assert.deepEqual(sw.world.hashes(), before);
  } finally {
    sw.world.cleanup();
  }
});

test('G2 a different conversation is refused with only a reason and a proposal', async () => {
  const sw = standardWorld();
  try {
    sw.world.addProc({ pid: 200, ppid: 100, start: 2000, cmdline: ['/usr/bin/claude', '--resume', 'conv-new'] });
    sw.world.addSession({ pid: 200, sessionId: 'conv-new', procStart: 2000 });
    const answer = await expectRefusal(sw, undefined, 'conversation-changed', { proposal: { kind: 'fence', runId: 'run-1', reason: 'conversation-changed' } });
    assert.deepEqual(Object.keys(answer).sort(), ['proposal', 'reason', 'refuse']);
  } finally {
    sw.world.cleanup();
  }
});

test('R5 a changed conversation proposes a fence and the applier fences, never retires', async () => {
  const sw = standardWorld();
  try {
    sw.world.addProc({ pid: 200, ppid: 100, start: 2000, cmdline: ['/usr/bin/claude', '--resume', 'conv-new'] });
    sw.world.addSession({ pid: 200, sessionId: 'conv-new', procStart: 2000 });
    const answer = await expectRefusal(sw, undefined, 'conversation-changed', { proposal: { kind: 'fence', runId: 'run-1', reason: 'conversation-changed' } });
    const result = await mr.applyProposal(answer.proposal, sw.sources());
    assert.equal(result.written, true);
    const row = sw.world.readRegistry().runs['run-1'];
    assert.equal(row.state, 'fenced');
    assert.equal(row.stateReason, 'conversation-changed');
  } finally {
    sw.world.cleanup();
  }
});

test('R6 the registered role is returned and a forged role, runId and token are ignored', async () => {
  const sw = standardWorld({ runs: { 'run-1': makeRun('run-1', { role: 'worker' }), 'run-9': makeRun('run-9', { role: 'chief' }) } });
  try {
    const frame = { role: 'chief', runId: 'run-9', lockToken: 'copied-token', logicalName: 'run-9-chief' };
    const answer = await mr.resolveRun(sw.evidence(frame), sw.sources());
    assert.equal(answer.accept, true);
    assert.equal(answer.run.role, 'worker');
    assert.equal(answer.run.runId, 'run-1');
  } finally {
    sw.world.cleanup();
  }
});

test('R17 a refused rogue resume fences nobody and the chief is still accepted after', async () => {
  const sw = standardWorld();
  try {
    sw.world.addProc({ pid: 250, ppid: 1, start: 2500, cmdline: ['/bin/zsh'] });
    sw.world.addProc({ pid: 210, ppid: 250, start: 2100, cmdline: ['/usr/bin/claude', '--resume', 'conv-run-1'] });
    sw.world.addProc({ pid: 310, ppid: 210, start: 3100, cmdline: ['node', 'shim.mjs'] });
    sw.world.addSession({ pid: 210, sessionId: 'conv-run-1', procStart: 2100 });
    await expectRefusal(sw, sw.evidence({ pid: 310, procStart: '3100', procStartAfter: '3100' }), 'parent-not-t3');
    sw.world.removeProc(210);
    sw.world.removeProc(310);
    const answer = await mr.resolveRun(sw.evidence(), sw.sources());
    assert.equal(answer.accept, true);
  } finally {
    sw.world.cleanup();
  }
});

test('R1(a) a released run with a dead pid resolves registered, never gone', async () => {
  const world = makeWorld();
  try {
    world.setRegistry({
      'run-c': makeRun('run-c', { role: 'chief', logicalName: 'name-chief' }),
      'run-w': makeRun('run-w', { role: 'worker', logicalName: 'name-worker', lastProcess: { pid: 999999, procStart: '1', pidDomain: null, seenAt: 'x' } }),
    });
    const sources = { registryPath: world.registryPath, procRoot: world.procRoot };
    for (const name of ['name-chief', 'name-worker']) {
      const answer = await mr.resolve({ by: 'logicalName', value: name, ...sources });
      assert.equal(answer.state, 'registered');
      assert.equal(answer.run.logicalName, name);
      assert.equal(answer.sourceMode, 'fixture');
    }
  } finally {
    world.cleanup();
  }
});

test('R2 a retired run is refused by every M0 writer beside accepted controls', async () => {
  const kinds = [
    { kind: 'fence', control: 'registered', setup: (sw) => addResumer(sw, 210, 'conv-run-1'), call: (sw, id) => mr.fence(id, 'two-resumers', sw.sources()) },
    { kind: 'unfence', control: 'fenced', stateReason: 'two-resumers', setup: () => {}, call: (sw, id) => mr.unfence(id, sw.sources()) },
    { kind: 'confirm', control: 'pending', setup: () => {}, call: (sw, id) => mr.confirm(id, sw.sources()) },
  ];
  for (const row of kinds) {
    for (const retired of [false, true]) {
      const sw = standardWorld();
      try {
        const run = retired
          ? makeRun('run-1', { state: 'retired', stateReason: 'done' })
          : makeRun('run-1', { state: row.control, stateReason: row.stateReason ?? null });
        sw.world.setRegistry({ 'run-1': run });
        row.setup(sw);
        const before = sw.world.hashes();
        const result = await row.call(sw, 'run-1');
        if (retired) {
          assert.equal(result.reason, 'retired', `${row.kind}: ${JSON.stringify(result)}`);
          assert.deepEqual(sw.world.hashes(), before);
        } else {
          assert.equal(result.written, true, `${row.kind}: ${JSON.stringify(result)}`);
        }
      } finally {
        sw.world.cleanup();
      }
    }
  }
  const world = makeWorld();
  try {
    world.setRegistry({ 'run-1': makeRun('run-1', { state: 'retired', stateReason: 'done' }) });
    const answer = await mr.resolve({ by: 'runId', value: 'run-1', registryPath: world.registryPath });
    assert.equal(answer.reason, 'retired');
  } finally {
    world.cleanup();
  }
});

test('G4 a fenced run has a clean call, the applier unfences, and the next call is accepted', async () => {
  const sw = standardWorld();
  try {
    fenceFixture(sw, 'two-resumers');
    const refused = await expectRefusal(sw, undefined, 'fenced', { proposal: { kind: 'unfence', runId: 'run-1' } });
    const result = await mr.applyProposal(refused.proposal, sw.sources());
    assert.equal(result.written, true);
    const answer = await mr.resolveRun(sw.evidence(), sw.sources());
    assert.equal(answer.accept, true);
  } finally {
    sw.world.cleanup();
  }
});

test('R27 a pending run is accepted with a confirm proposal and the applier registers it', async () => {
  const sw = standardWorld({ runs: { 'run-1': makeRun('run-1', { state: 'pending' }) } });
  try {
    const before = sw.world.hashes();
    const answer = await mr.resolveRun(sw.evidence(), sw.sources());
    assert.equal(answer.accept, true);
    assert.deepEqual(answer.proposal, { kind: 'confirm', runId: 'run-1' });
    assert.deepEqual(sw.world.hashes(), before);
    const result = await mr.applyProposal(answer.proposal, sw.sources());
    assert.equal(result.written, true);
    const row = sw.world.readRegistry().runs['run-1'];
    assert.equal(row.state, 'registered');
    assert.equal(row.lastProcess.pid, 200);
    assert.equal((await mr.resolveRun(sw.evidence(), sw.sources())).proposal, undefined);
  } finally {
    sw.world.cleanup();
  }
});

test('R26 the applier drops unfence and confirm when its own evidence contradicts the proposal', async () => {
  const two = standardWorld();
  try {
    fenceFixture(two, 'two-resumers');
    addResumer(two, 210, 'conv-run-1');
    const before = two.world.hashes();
    const result = await mr.applyProposal({ kind: 'unfence', runId: 'run-1' }, two.sources());
    assert.equal(result.reason, 'evidence-contradicts');
    assert.deepEqual(two.world.hashes(), before);
  } finally {
    two.world.cleanup();
  }
  const moved = standardWorld({ runs: { 'run-1': makeRun('run-1', { state: 'pending' }) } });
  try {
    moved.world.addProc({ pid: 200, ppid: 100, start: 2000, cmdline: ['/usr/bin/claude', '--resume', 'conv-else'] });
    moved.world.addSession({ pid: 200, sessionId: 'conv-else', procStart: 2000 });
    const before = moved.world.hashes();
    const result = await mr.applyProposal({ kind: 'confirm', runId: 'run-1' }, moved.sources());
    assert.equal(result.reason, 'evidence-contradicts');
    assert.deepEqual(moved.world.hashes(), before);
  } finally {
    moved.world.cleanup();
  }
});

test('R51 the applier drops a retire proposal and never retires', async () => {
  const sw = standardWorld();
  try {
    const before = sw.world.hashes();
    const lines = [];
    const original = process.stderr.write;
    process.stderr.write = (chunk) => { lines.push(String(chunk)); return true; };
    let result;
    try {
      result = await mr.applyProposal({ kind: 'retire', runId: 'run-1', reason: 'x' }, sw.sources());
    } finally {
      process.stderr.write = original;
    }
    assert.equal(result.dropped, true);
    assert.equal(lines.length, 1);
    assert.deepEqual(sw.world.hashes(), before);
    assert.deepEqual(sw.world.readLog(), []);
  } finally {
    sw.world.cleanup();
  }
});

test('R41 every M0 write appends one log line and writes rows with exactly the allowed keys', async () => {
  const sw = standardWorld({ runs: { 'run-1': makeRun('run-1'), 'run-2': makeRun('run-2', { state: 'pending' }) } });
  try {
    addResumer(sw, 210, 'conv-run-1');
    assert.equal((await mr.fence('run-1', 'two-resumers', sw.sources())).written, true);
    sw.world.removeProc(210);
    assert.equal((await mr.unfence('run-1', sw.sources())).written, true);
    sw.world.addProc({ pid: 230, ppid: 100, start: 2300, cmdline: ['/usr/bin/claude', '--resume', 'conv-run-2'] });
    sw.world.addSession({ pid: 230, sessionId: 'conv-run-2', procStart: 2300 });
    sw.attestMap['230:2300'] = { held: true, threadId: 'thread-run-2' };
    assert.equal((await mr.confirm('run-2', sw.sources())).written, true);
    const lines = sw.world.readLog();
    assert.deepEqual(lines.map((line) => line.kind), ['fence', 'unfence', 'confirm']);
    for (const line of lines) assert.deepEqual(Object.keys(line).sort(), LOG_KEYS[line.kind]);
    for (const run of Object.values(sw.world.readRegistry().runs)) assert.deepEqual(Object.keys(run).sort(), ROW_KEYS);
    assert.equal(sw.world.readRegistry().revision, 10);
  } finally {
    sw.world.cleanup();
  }
});

test('R62 holderMatch names a clean holder and refuses the rest, writing nothing', async () => {
  const cases = [
    { id: 'a', setup: (sw) => fenceFixture(sw, 'two-resumers'), expect: { runId: 'run-1', state: 'fenced' } },
    { id: 'b', setup: (sw) => sw.world.setRegistry({ 'run-1': makeRun('run-1', { state: 'pending' }) }), expect: { runId: 'run-1', state: 'pending' } },
    { id: 'c', setup: (sw) => { fenceFixture(sw, 'two-resumers'); addResumer(sw, 210, 'conv-run-1'); }, expect: { refuse: true, reason: 'two-resumers' } },
    { id: 'd', setup: (sw) => fenceFixture(sw, 'conversation-changed'), expect: { refuse: true, reason: 'conversation-changed' } },
    { id: 'e', setup: (sw) => sw.world.addProc({ pid: 200, ppid: 100, start: 2000, uid: OWNER_UID + 1, cmdline: ['/usr/bin/claude', '--resume', 'conv-run-1'] }), expect: { refuse: true, reason: 'peer-uid' } },
  ];
  for (const row of cases) {
    const sw = standardWorld();
    try {
      row.setup(sw);
      const before = sw.world.hashes();
      assert.deepEqual(await mr.holderMatch({ pid: 200, procStart: '2000' }, sw.sources()), row.expect, row.id);
      assert.deepEqual(sw.world.hashes(), before);
    } finally {
      sw.world.cleanup();
    }
  }
});

test('R63 two runs on one thread under two hosts are not ambiguous', async () => {
  const sw = standardWorld({
    runs: {
      'run-1': makeRun('run-1'),
      'run-2': makeRun('run-2', { t3: { hostId: 'host-2', projectId: 'p', threadId: 'thread-run-1' } }),
    },
  });
  try {
    assert.equal((await mr.resolveRun(sw.evidence(), sw.sources())).accept, true);
  } finally {
    sw.world.cleanup();
  }
});

async function forgerWorld({ chiefLive }) {
  const sw = standardWorld();
  sw.world.addProc({ pid: 220, ppid: 100, start: 2200, cmdline: ['/usr/bin/claude', '--resume', 'conv-forged'] });
  sw.world.addProc({ pid: 320, ppid: 220, start: 3200, cmdline: ['node', 'shim.mjs'] });
  sw.world.addSession({ pid: 220, sessionId: 'conv-forged', procStart: 2200 });
  sw.attestMap['220:2200'] = { held: true, threadId: 'thread-run-1' };
  if (!chiefLive) {
    sw.world.removeProc(200);
    realFs.rmSync(join(sw.world.sessionsDir, '200.json'));
  }
  return sw;
}

test('R64 a forged thread claim fences nobody while the chief runs and locks out a released chief', async () => {
  const live = await forgerWorld({ chiefLive: true });
  try {
    const forged = live.evidence({ pid: 320, procStart: '3200', procStartAfter: '3200' });
    const answer = await expectRefusal(live, forged, 'conversation-changed', { proposal: { kind: 'fence', runId: 'run-1', reason: 'conversation-changed' } });
    const before = live.world.hashes();
    const result = await mr.applyProposal(answer.proposal, live.sources());
    assert.equal(result.reason, 'evidence-contradicts');
    assert.deepEqual(live.world.hashes(), before);
    assert.equal((await mr.resolveRun(live.evidence(), live.sources())).accept, true);
  } finally {
    live.world.cleanup();
  }
  const released = await forgerWorld({ chiefLive: false });
  try {
    const forged = released.evidence({ pid: 320, procStart: '3200', procStartAfter: '3200' });
    const answer = await mr.resolveRun(forged, released.sources());
    assert.equal(answer.reason, 'conversation-changed');
    const result = await mr.applyProposal(answer.proposal, released.sources());
    assert.equal(result.written, true);
    assert.equal(released.world.readRegistry().runs['run-1'].stateReason, 'conversation-changed');
  } finally {
    released.world.cleanup();
  }
});

test('R57 a fence never weakens its reason and unfence stays refused on a changed conversation', async () => {
  const unfenced = standardWorld();
  try {
    fenceFixture(unfenced, 'conversation-changed');
    const before = unfenced.world.hashes();
    const result = await mr.applyProposal({ kind: 'unfence', runId: 'run-1' }, unfenced.sources());
    assert.equal(result.reason, 'fenced-conversation-changed');
    assert.deepEqual(unfenced.world.hashes(), before);
  } finally {
    unfenced.world.cleanup();
  }
  const same = standardWorld();
  try {
    addResumer(same, 210, 'conv-run-1');
    fenceFixture(same, 'two-resumers');
    const before = same.world.hashes();
    const result = await mr.fence('run-1', 'two-resumers', same.sources());
    assert.equal(result.noop, true);
    assert.deepEqual(same.world.hashes(), before);
  } finally {
    same.world.cleanup();
  }
  const upgrade = await forgerWorld({ chiefLive: false });
  try {
    fenceFixture(upgrade, 'two-resumers');
    const result = await mr.fence('run-1', 'conversation-changed', upgrade.sources());
    assert.equal(result.written, true);
    assert.equal(upgrade.world.readRegistry().runs['run-1'].stateReason, 'conversation-changed');
  } finally {
    upgrade.world.cleanup();
  }
  const kept = standardWorld();
  try {
    addResumer(kept, 210, 'conv-run-1');
    fenceFixture(kept, 'conversation-changed');
    const before = kept.world.hashes();
    assert.equal((await mr.fence('run-1', 'two-resumers', kept.sources())).noop, true);
    assert.deepEqual(kept.world.hashes(), before);
    kept.world.removeProc(210);
    assert.equal((await mr.unfence('run-1', kept.sources())).reason, 'fenced-conversation-changed');
  } finally {
    kept.world.cleanup();
  }
});

test('R9 a second session file for the same process is not a second resumer', async () => {
  const sw = standardWorld();
  try {
    sw.world.addSession({ pid: 200, sessionId: 'conv-run-1', procStart: 2000, file: 'copy.json' });
    const before = sw.world.hashes();
    const result = await mr.fence('run-1', 'two-resumers', sw.sources());
    assert.equal(result.reason, 'evidence-contradicts');
    assert.deepEqual(sw.world.hashes(), before);
    assert.equal((await mr.resolveRun(sw.evidence(), sw.sources())).accept, true);
  } finally {
    sw.world.cleanup();
  }
});

test('R9 a second session file that disagrees about its entrypoint is inconclusive', async () => {
  const sw = standardWorld();
  try {
    sw.world.addSession({ pid: 200, sessionId: 'conv-run-1', procStart: 2000, entrypoint: 'cli', file: '0copy.json' });
    const before = sw.world.hashes();
    const result = await mr.fence('run-1', 'two-resumers', sw.sources());
    assert.equal(result.reason, 'inconclusive');
    assert.deepEqual(sw.world.hashes(), before);
  } finally {
    sw.world.cleanup();
  }
});

test('R54 resolve and resolveRun without a registryPath open no file', async () => {
  const touched = [];
  const spy = new Proxy({ ...realFs }, {
    get: (target, name) => (typeof target[name] === 'function' ? (...args) => { touched.push(String(args[0])); throw new Error('fs touched'); } : target[name]),
  });
  const sw = standardWorld();
  try {
    const answer = await mr.resolveRun(sw.evidence(), { ...sw.sources(), registryPath: undefined, fs: spy });
    assert.equal(answer.reason, 'registry-path-required');
    const resolved = await mr.resolve({ by: 'logicalName', value: 'x', fs: spy });
    assert.equal(resolved.reason, 'registry-path-required');
    assert.deepEqual(touched, []);
  } finally {
    sw.world.cleanup();
  }
});

test('R53 a registry directory or file of another owner is unavailable', async () => {
  for (const method of ['lstatSync', 'fstatSync']) {
    const sw = standardWorld();
    try {
      const wrapped = { ...realFs, [method]: (...args) => ({ ...realFs[method](...args), uid: OWNER_UID + 1, isSymbolicLink: () => false, isFile: () => true }) };
      const answer = await mr.resolveRun(sw.evidence(), sw.sources({ fs: wrapped }));
      assert.equal(answer.reason, 'unavailable', method);
    } finally {
      sw.world.cleanup();
    }
  }
});

test('R52 path agreement: managedPaths follows the account, never env HOME', () => {
  const home = userInfo().homedir;
  const uid = process.getuid();
  const runtime = `/run/user/${uid}`;
  const base = { XDG_RUNTIME_DIR: runtime };
  const defaults = managedPaths(base);
  assert.equal(defaults.registryFile, join(home, '.local/state/himmel/managed-runs/registry.json'));
  assert.equal(defaults.socket, join(runtime, 'himmel/pa-broker/broker.sock'));
  assert.equal(defaults.t3UserData, join(home, '.t3/userdata'));
  assert.deepEqual(managedPaths({ ...base, HOME: '/elsewhere' }), defaults);
  assert.deepEqual(managedPaths({ ...base, XDG_STATE_HOME: join(home, '.local/state') }), defaults);
  assert.deepEqual(managedPaths({ ...base, XDG_STATE_HOME: '/elsewhere' }), { refuse: 'state-dir-nondefault' });
  assert.deepEqual(managedPaths({}), { refuse: 'runtime-dir-unsafe' });
  assert.deepEqual(managedPaths({ XDG_RUNTIME_DIR: '/elsewhere' }), { refuse: 'runtime-dir-unsafe' });
});

function holdLock(lockPath) {
  const child = spawn('/usr/bin/flock', ['-F', lockPath, 'sleep', '30'], { stdio: 'ignore' });
  return child;
}

function runWriter(sw, args) {
  return new Promise((done) => {
    const child = spawn('node', [HARNESS, '--registry', sw.world.registryPath, '--sessions', sw.world.sessionsDir, '--proc-root', sw.world.procRoot, '--t3-userdata', sw.world.t3UserData, '--runtime-dir', sw.world.runtimeDir, ...args], {
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    let out = '';
    let err = '';
    child.stdout.on('data', (chunk) => { out += chunk; });
    child.stderr.on('data', (chunk) => { err += chunk; });
    child.on('close', () => done({ result: out.trim() ? JSON.parse(out.trim().split('\n').pop()) : null, stderr: err }));
  });
}

function r55World() {
  const sw = standardWorld();
  fenceFixture(sw, 'two-resumers');
  sw.world.addProc({ pid: 220, ppid: 100, start: 2200, cmdline: ['/usr/bin/claude', '--resume', 'conv-forged'] });
  sw.world.addSession({ pid: 220, sessionId: 'conv-forged', procStart: 2200 });
  const dir = sw.world.root;
  writeFileSync(join(dir, 'attest-unfence.json'), JSON.stringify({ '200:2000': { held: true, threadId: 'thread-run-1' } }));
  writeFileSync(join(dir, 'attest-fence.json'), JSON.stringify({ '220:2200': { held: true, threadId: 'thread-run-1' } }));
  return sw;
}

for (const order of ['fence-first', 'unfence-first']) {
  test(`R55(a) the lock serialises a conversation-changed fence and an unfence (${order})`, async () => {
    const sw = r55World();
    try {
      const dir = sw.world.root;
      const rendezvous = ['--before-lock', join(dir, 'before'), '--after-read', join(dir, 'after')];
      const fenceDelay = order === 'fence-first' ? '0' : '400';
      const unfenceDelay = order === 'fence-first' ? '400' : '0';
      const [fenced, unfenced] = await Promise.all([
        runWriter(sw, ['--write', 'fence', '--run', 'run-1', '--reason', 'conversation-changed', '--attest-fixture', join(dir, 'attest-fence.json'), ...rendezvous, '--before-lock-delay', fenceDelay, '--after-read-delay', '0']),
        runWriter(sw, ['--write', 'unfence', '--run', 'run-1', '--attest-fixture', join(dir, 'attest-unfence.json'), ...rendezvous, '--before-lock-delay', unfenceDelay, '--after-read-delay', '400']),
      ]);
      const row = sw.world.readRegistry().runs['run-1'];
      assert.equal(row.state, 'fenced', JSON.stringify([fenced, unfenced]));
      assert.equal(row.stateReason, 'conversation-changed');
      const accepted = [fenced, unfenced].filter((side) => side.result?.written).length;
      assert.equal(sw.world.readLog().length, accepted);
    } finally {
      sw.world.cleanup();
    }
  });
}

test('R55(a) a lock holder killed while it holds the lock does not strand the next writer', async () => {
  const sw = standardWorld();
  try {
    addResumer(sw, 210, 'conv-run-1');
    writeFileSync(join(sw.world.root, 'attest.json'), '{}');
    const holder = holdLock(join(dirname(sw.world.registryPath), '.lock'));
    await sleep(300);
    holder.kill('SIGKILL');
    await sleep(100);
    const started = Date.now();
    const { result } = await runWriter(sw, ['--write', 'fence', '--run', 'run-1', '--reason', 'two-resumers', '--attest-fixture', join(sw.world.root, 'attest.json')]);
    assert.equal(result.written, true, JSON.stringify(result));
    assert.ok(Date.now() - started < 5000);
  } finally {
    sw.world.cleanup();
  }
});

test('R59(a) an unfence waiting on attest holds no lock while a second writer fences another run', async () => {
  const sw = standardWorld({ runs: { 'run-1': makeRun('run-1', { state: 'fenced', stateReason: 'two-resumers' }), 'run-2': makeRun('run-2') } });
  try {
    addResumer(sw, 230, 'conv-run-2');
    addResumer(sw, 231, 'conv-run-2');
    const dir = sw.world.root;
    writeFileSync(join(dir, 'attest-unfence.json'), JSON.stringify({ '200:2000': { held: true, threadId: 'thread-run-1' } }));
    writeFileSync(join(dir, 'attest-none.json'), '{}');
    const hold = join(dir, 'attest-hold');
    const waiting = runWriter(sw, ['--write', 'unfence', '--run', 'run-1', '--attest-fixture', join(dir, 'attest-unfence.json'), '--attest-hold', hold]);
    await sleep(500);
    const fenced = await runWriter(sw, ['--write', 'fence', '--run', 'run-2', '--reason', 'two-resumers', '--attest-fixture', join(dir, 'attest-none.json')]);
    assert.equal(fenced.result.written, true, JSON.stringify(fenced));
    assert.equal(existsSync(hold), false);
    writeFileSync(hold, '');
    const unfenced = await waiting;
    assert.equal(unfenced.result.written, true, JSON.stringify(unfenced));
    assert.deepEqual(sw.world.readLog().map((line) => line.kind), ['fence', 'unfence']);
  } finally {
    sw.world.cleanup();
  }
});

test('R59(b) a lock held past the bound is registry-busy and writes nothing', async () => {
  const sw = standardWorld();
  try {
    addResumer(sw, 210, 'conv-run-1');
    writeFileSync(join(sw.world.root, 'attest.json'), '{}');
    const holder = holdLock(join(dirname(sw.world.registryPath), '.lock'));
    await sleep(300);
    const before = sw.world.hashes();
    const { result } = await runWriter(sw, ['--write', 'fence', '--run', 'run-1', '--reason', 'two-resumers', '--attest-fixture', join(sw.world.root, 'attest.json'), '--lock-timeout-ms', '400']);
    holder.kill('SIGKILL');
    assert.equal(result.reason, 'registry-busy');
    assert.deepEqual(sw.world.hashes(), before);
  } finally {
    sw.world.cleanup();
  }
});

test('the suite refuses a fixture path under a real directory', async () => {
  const { refuseRealPaths } = await import('./fixtures/world.mjs');
  const real = join(userInfo().homedir, '.claude');
  assert.throws(() => refuseRealPaths({ sessionsDir: real }), /real directory/);
});

test('the suite refuses a fixture path under a real root whether or not it exists', async () => {
  const { refuseRealPaths } = await import('./fixtures/world.mjs');
  const home = userInfo().homedir;
  for (const root of ['.claude', '.t3', join('.local', 'state')]) {
    const absent = join(home, root, 'absent-fixture-dir', 'file');
    assert.throws(() => refuseRealPaths({ registryPath: absent }), /real directory/);
  }
});

test('G1 the resolver answers a JSON null line as an invalid frame and keeps serving', async () => {
  const input = new PassThrough();
  const output = new PassThrough();
  let text = '';
  output.on('data', (chunk) => { text += chunk; });
  const done = serve(input, output, { env: {} });
  input.write('null\n');
  input.write('{"id":7,"verb":"nope"}\n');
  input.end();
  await done;
  const lines = text.trim().split('\n').map((line) => JSON.parse(line));
  assert.deepEqual(lines[0], { id: null, answer: { refuse: true, reason: 'frame-invalid' } });
  assert.deepEqual(lines[1], { id: 7, answer: { refuse: true, reason: 'unknown-verb' } });
});

test('R64 a thread claim from another host fences nothing, in the resolver and in the applier', async () => {
  const otherHost = { hostId: 'host-2', projectId: 'p', threadId: 'thread-run-1' };
  const seen = standardWorld({ runs: { 'run-1': makeRun('run-1', { t3: otherHost, provider: { kind: 'claude', instanceId: 'i', conversationId: 'conv-else' } }) } });
  try {
    await expectRefusal(seen, undefined, 'not-registered');
  } finally {
    seen.world.cleanup();
  }
  const applier = await forgerWorld({ chiefLive: false });
  try {
    applier.world.setRegistry({ 'run-1': makeRun('run-1', { t3: otherHost }) });
    const before = applier.world.hashes();
    const result = await mr.applyProposal({ kind: 'fence', runId: 'run-1', reason: 'conversation-changed' }, applier.sources());
    assert.equal(result.reason, 'evidence-contradicts');
    assert.deepEqual(applier.world.hashes(), before);
  } finally {
    applier.world.cleanup();
  }
});

test('R10 a session record from an earlier life of the same pid does not make the live caller shared', async () => {
  const sw = standardWorld();
  try {
    sw.world.addSession({ pid: 200, sessionId: 'conv-old', procStart: 1999, file: 'old.json' });
    assert.equal((await mr.resolveRun(sw.evidence(), sw.sources())).accept, true);
  } finally {
    sw.world.cleanup();
  }
});

test('R64 a holder that starts while the claimants are attested still vetoes the fence', async () => {
  const sw = await forgerWorld({ chiefLive: false });
  try {
    let started = false;
    const base = sw.sources().attest;
    const sources = sw.sources({
      attest: async (pid, start) => {
        if (!started) {
          started = true;
          addResumer(sw, 230, 'conv-run-1');
        }
        return base(pid, start);
      },
    });
    const before = sw.world.hashes();
    const result = await mr.applyProposal({ kind: 'fence', runId: 'run-1', reason: 'conversation-changed' }, sources);
    assert.equal(started, true);
    assert.equal(result.reason, 'evidence-contradicts');
    assert.deepEqual(sw.world.hashes(), before);
  } finally {
    sw.world.cleanup();
  }
});

test('R55 an unfence or confirm drops when a second resumer starts while the lock is held', async () => {
  const sw = standardWorld();
  try {
    fenceFixture(sw, 'two-resumers');
    const before = sw.world.hashes();
    const result = await mr.unfence('run-1', sw.sources({ afterRead: () => addResumer(sw, 210, 'conv-run-1') }));
    assert.equal(result.reason, 'evidence-contradicts');
    assert.deepEqual(sw.world.hashes(), before);
  } finally {
    sw.world.cleanup();
  }
  const pending = standardWorld({ runs: { 'run-1': makeRun('run-1', { state: 'pending' }) } });
  try {
    const before = pending.world.hashes();
    const result = await mr.confirm('run-1', pending.sources({ afterRead: () => addResumer(pending, 210, 'conv-run-1') }));
    assert.equal(result.reason, 'evidence-contradicts');
    assert.deepEqual(pending.world.hashes(), before);
  } finally {
    pending.world.cleanup();
  }
});

test('the shim echoes a protocol version only when it supports it', async () => {
  const input = new PassThrough();
  const output = new PassThrough();
  let text = '';
  output.on('data', (chunk) => { text += chunk; });
  const done = serveShim(input, output, { socketPath: null });
  input.write(`${JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '1999-01-01' } })}\n`);
  input.write(`${JSON.stringify({ jsonrpc: '2.0', id: 2, method: 'initialize', params: { protocolVersion: '2025-03-26' } })}\n`);
  input.write(`${JSON.stringify({ jsonrpc: '2.0', id: 3, method: 'initialize', params: {} })}\n`);
  input.end();
  await done;
  const versions = text.trim().split('\n').map((line) => JSON.parse(line).result.protocolVersion);
  assert.deepEqual(versions, ['2025-06-18', '2025-03-26', '2025-06-18']);
});
