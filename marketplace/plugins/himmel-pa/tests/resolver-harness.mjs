import { existsSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { parseArgs } from 'node:util';
import { SRC, sleep } from './fixtures/world.mjs';

const { serve } = await import(`${SRC}resolver.mjs`);

const { values } = parseArgs({
  options: {
    registry: { type: 'string' },
    sessions: { type: 'string' },
    'proc-root': { type: 'string' },
    't3-userdata': { type: 'string' },
    'runtime-dir': { type: 'string' },
    'hold-dir': { type: 'string' },
    'hold-ms': { type: 'string' },
  },
});

const sources = {};
if (values.registry) sources.registryPath = values.registry;
if (values.sessions) sources.sessionsDir = values.sessions;
if (values['proc-root']) sources.procRoot = values['proc-root'];
if (values['t3-userdata']) sources.t3UserData = values['t3-userdata'];
if (values['runtime-dir']) sources.runtimeDir = values['runtime-dir'];

if (values['hold-dir']) {
  const bound = Number(values['hold-ms'] ?? 1000);
  sources.beforeAnswer = async (request) => {
    if (request.verb !== 'resolve') return;
    writeFileSync(join(values['hold-dir'], `held-${request.id}`), '');
    const release = join(values['hold-dir'], `release-${request.id}`);
    const end = Date.now() + bound;
    while (!existsSync(release) && Date.now() < end) await sleep(10);
  };
}

await serve(process.stdin, process.stdout, sources);
