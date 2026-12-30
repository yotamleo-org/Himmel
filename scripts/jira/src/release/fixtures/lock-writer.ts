import { writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { appendChain, loadKey, readChain, withLock } from '../ledger.js';

const [dir, keyPath, name, holdMs, staleMs] = process.argv.slice(2);
const sleep = (ms: number) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
const log = join(dir, 'requests.jsonl');

try {
  withLock(dir, () => {
    const key = loadKey(keyPath);
    const n = readChain(log, key).rows.length + 1;
    writeFileSync(join(dir, `${name}.in`), '');
    if (holdMs === 'die') process.kill(process.pid, 'SIGKILL');
    sleep(Number(holdMs));
    appendChain(log, key, { req: `Q-${n}`, from: name });
  }, 20_000, Number(staleMs));
} catch (e) {
  process.stderr.write(`${(e as Error).message}\n`);
  process.exitCode = 1;
}
