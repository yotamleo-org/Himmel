import { userInfo } from 'node:os';
import { join } from 'node:path';
import { admitStart, applyProposal, reattestScan, resolveRun } from './managed-runs.mjs';
import { managedPaths } from './paths.mjs';
import { frameRequest } from './shim.mjs';

function socketAttest(socketPath, timeoutMs) {
  return async (pid, procStart) => {
    const answer = await frameRequest(socketPath, { type: 'attest', pid, procStart: String(procStart) }, timeoutMs);
    if (answer.refuse) throw new Error(answer.reason);
    return { held: answer.held === true, threadId: answer.threadId ?? null };
  };
}

function runSources(env, sources) {
  const paths = managedPaths(env);
  const defaults = paths.refuse
    ? {}
    : { registryPath: paths.registryFile, runtimeDir: paths.runtimeDir, t3UserData: paths.t3UserData, socketPath: paths.socket };
  const merged = { sessionsDir: join(userInfo().homedir, '.claude', 'sessions'), procRoot: '/proc', ...defaults, ...sources };
  if (!merged.attest && merged.runtimeDir) {
    merged.attest = socketAttest(join(merged.runtimeDir, 'broker.sock'), merged.readTimeoutMs ?? 5000);
  }
  return merged;
}

export function serve(input, output, sources = {}) {
  const env = sources.env ?? process.env;
  const dispatch = async (request) => {
    if (request.verb === 'paths') return managedPaths(env);
    const all = runSources(env, sources);
    if (request.verb === 'admit') return admitStart(request, all);
    if (request.verb === 'reattest') return reattestScan(all);
    if (request.verb === 'resolve') return resolveRun(request.evidence, all);
    if (request.verb === 'apply') return applyProposal(request.proposal, all);
    return { refuse: true, reason: 'unknown-verb' };
  };
  const handle = async (request) => {
    let answer;
    try {
      answer = await dispatch(request);
    } catch (error) {
      process.stderr.write(`himmel-pa: resolver error verb=${request.verb} ${error.message}\n`);
      answer = { refuse: true, reason: 'unavailable', detail: 'resolver-error' };
    }
    await sources.beforeAnswer?.(request);
    output.write(`${JSON.stringify({ id: request.id, answer })}\n`);
  };
  return new Promise((done) => {
    let buffer = '';
    const work = new Set();
    input.setEncoding?.('utf8');
    input.on('data', (chunk) => {
      buffer += chunk;
      let newline;
      while ((newline = buffer.indexOf('\n')) >= 0) {
        const line = buffer.slice(0, newline).trim();
        buffer = buffer.slice(newline + 1);
        if (!line) continue;
        let request;
        try {
          request = JSON.parse(line);
          if (request === null || typeof request !== 'object') throw new TypeError('request');
        } catch {
          output.write(`${JSON.stringify({ id: null, answer: { refuse: true, reason: 'frame-invalid' } })}\n`);
          continue;
        }
        const task = handle(request).finally(() => work.delete(task));
        work.add(task);
      }
    });
    input.on('end', () => Promise.all(work).then(done));
  });
}
