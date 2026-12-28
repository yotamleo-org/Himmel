import { execFileSync } from 'node:child_process';
import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { sha256 } from './qa-lib.mjs';
import { saveRegistry } from './qa-registry.mjs';

for (const k of Object.keys(process.env)) if (k.startsWith('GIT_')) delete process.env[k];

export function scratch(t) {
  const dir = mkdtempSync(join(tmpdir(), 'qa-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

export function put(dir, rel, text) {
  mkdirSync(dirname(join(dir, rel)), { recursive: true });
  writeFileSync(join(dir, rel), text);
  return join(dir, rel);
}

export function repoWith(dir, commits) {
  const git = (...args) => execFileSync('git', ['-C', dir, '-c', 'user.name=t', '-c', 'user.email=t', '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null', ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();
  mkdirSync(dir, { recursive: true });
  git('init', '-q', '-b', 'main');
  return commits.map((files) => {
    for (const [rel, text] of Object.entries(files)) put(dir, rel, text);
    git('add', '-A');
    git('commit', '-q', '-m', 'c');
    return git('rev-parse', 'HEAD');
  });
}

const FAKE_JAVA = `#!/bin/sh
[ "$1" = -version ] && exit 0
word=$(head -1 run.cfg)
case "$word" in
  holds) echo "Model checking completed. No error has been found."; echo "12 distinct states found"; exit 0 ;;
  breaks) echo "Error: Invariant OneOwner is violated."; echo "9 distinct states found"; exit 12 ;;
  hangs) echo "TLC2 Version 2.19 of 08 August 2024"; echo "Starting... (2026-12-24 07:12:05)"; sleep 30 ;;
  parses) echo "TLC2 Version 2.19 of 08 August 2024"; echo "Semantic processing of module Naturals"; sleep 30 ;;
  dies) echo "java.lang.OutOfMemoryError"; exit 1 ;;
  short) echo "stopped"; exit 0 ;;
  floods) echo "Error: Invariant OneOwner is violated."; head -c 17000000 /dev/zero; exit 12 ;;
esac
`;

export function station(dir, { main = 'holds', control = 'breaks', expect = 'holds', replay = [{ cmd: ['bash', 'test-thing.sh'] }], blob = null, timeoutS = 5, limitS = 20 } = {}) {
  const java = put(dir, 'bin/java', FAKE_JAVA);
  chmodSync(java, 0o755);
  const jar = put(dir, 'tla2tools.jar', 'jar');
  const files = { 'model/M.tla': '---- MODULE M ----\n====\n', 'model/M.cfg': `${main}\n`, 'model/C.cfg': `${control}\n# control\n` };
  for (const [rel, text] of Object.entries(files)) put(join(dir, 'bucket'), rel, text);
  const registry = {
    v: 1, tlc: { version: 'test', sha256: sha256('jar'), jvm_timeout_s: timeoutS, total_timeout_s: limitS, heap_mb: 64, processors: 1, workers: 1 }, replay: { timeout_s: limitS, breach: '^\\s*FAIL\\b' }, not_registered: [],
    models: [{ id: 'thing', spec: 'model/M.tla', config: 'model/M.cfg', sha256: Object.fromEntries(Object.entries(files).map(([k, v]) => [k, sha256(v)])), expect, violates: expect === 'witness' ? ['OneOwner'] : [], controls: control === null ? [] : [{ spec: 'model/M.tla', config: 'model/C.cfg' }], synced: { commit: '0'.repeat(40), blobs: { 'thing.sh': blob } }, replay }],
  };
  saveRegistry(registry, join(dir, 'registry.json'));
  return { registry: join(dir, 'registry.json'), bucket: join(dir, 'bucket'), env: { ...process.env, JAVA: java, TLA2TOOLS: jar, HIMMEL_SUITE_SEMAPHORE_DIR: join(dir, 'slots') } };
}

export function bundle(over = {}) {
  return {
    v: 1, kind: 'qa-verdict', run_id: 'run-1', ts: '2026-12-23T10:05:00Z', phase: 'shadow', pr: 7, base: 'a'.repeat(40), head: 'b'.repeat(40), level: 'Q1', trigger: { rule: 'config-ui' }, class: 'live-truth', root: 'wrong-count',
    verdict: 'CONFIRMED', reason: 'the page shows the wrong count', repro: { cmd: 'open the page', expected: '3 failing', actual: '0 failing', runs: [{ outcome: 'breach' }, { outcome: 'breach' }] },
    control: { cmd: 'read the Done count', observed: 'equal to the truth file', passed: true }, base_run: 'pass', oracle: 'truth.json prs.failing', artifacts: [{ path: 'page.txt', sha256: sha256('page') }],
    timing: { started: '2026-12-23T10:00:00Z', ended: '2026-12-23T10:05:00Z', wall_s: 300 }, cost: { usd: 1, tokens: 1000, vm_hours: 0 }, ...over,
  };
}
