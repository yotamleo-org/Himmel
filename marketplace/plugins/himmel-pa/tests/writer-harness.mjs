import { existsSync, readFileSync } from 'node:fs';
import { parseArgs } from 'node:util';
import { SRC, barrier, sleep } from './fixtures/world.mjs';

const { fence, unfence, confirm } = await import(`${SRC}managed-runs.mjs`);

const { values } = parseArgs({
  options: {
    write: { type: 'string' },
    run: { type: 'string' },
    reason: { type: 'string' },
    registry: { type: 'string' },
    sessions: { type: 'string' },
    'proc-root': { type: 'string' },
    't3-userdata': { type: 'string' },
    'runtime-dir': { type: 'string' },
    'before-lock': { type: 'string' },
    'before-lock-delay': { type: 'string' },
    'after-read': { type: 'string' },
    'after-read-delay': { type: 'string' },
    'attest-fixture': { type: 'string' },
    'attest-hold': { type: 'string' },
    'lock-timeout-ms': { type: 'string' },
    who: { type: 'string' },
  },
});

const table = values['attest-fixture'] ? JSON.parse(readFileSync(values['attest-fixture'], 'utf8')) : {};
const who = values.who ?? values.write;

const sources = {
  registryPath: values.registry,
  sessionsDir: values.sessions,
  procRoot: values['proc-root'],
  t3UserData: values['t3-userdata'],
  runtimeDir: values['runtime-dir'],
  attest: async (pid, start) => {
    if (values['attest-hold']) {
      const end = Date.now() + 4000;
      while (!existsSync(values['attest-hold']) && Date.now() < end) await sleep(10);
    }
    return table[`${pid}:${start}`] ?? { held: false, threadId: null };
  },
};
if (values['lock-timeout-ms']) sources.lockTimeoutMs = Number(values['lock-timeout-ms']);
if (values['before-lock']) {
  sources.beforeLock = async () => {
    await barrier(values['before-lock'], who, 2);
    await sleep(Number(values['before-lock-delay'] ?? 0));
  };
}
if (values['after-read']) {
  sources.afterRead = async () => {
    await barrier(values['after-read'], who, 2);
    await sleep(Number(values['after-read-delay'] ?? 0));
  };
}

const writers = {
  fence: () => fence(values.run, values.reason, sources),
  unfence: () => unfence(values.run, sources),
  confirm: () => confirm(values.run, sources),
};
const result = await writers[values.write]();
process.stdout.write(`${JSON.stringify(result)}\n`);
