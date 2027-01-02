#!/usr/bin/env node
// Asks the installed Codex which himmel hook entries it will not run (https://developers.openai.com/codex/hooks).
// Usage: node hook-trust-probe.mjs <himmel-checkout>. Exit 0 all trusted, 10 some are not, 3 not checked.

import { spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import { constants } from 'node:os';
import { join, resolve } from 'node:path';

import { expandCommand, listBeside } from './hook-chains.mjs';

const APPROVED = new Set(['trusted', 'managed']);
const NOT_APPROVED = new Set(['modified', 'untrusted']);
const WRAPPERS = new Set(['run-hook.sh', 'himmel-scope.sh', 'run-node.sh', 'ask-program.sh', 'run-hook-with-bash.js']);

const root = resolve(process.argv[2] || '.');
const bin = process.env.HIMMEL_CODEX_BIN || 'codex';
const seconds = Number(process.env.HIMMEL_CODEX_HOOK_PROBE_TIMEOUT) || 15;

const field = (v) => String(v ?? '').replace(/[\t\r\n]+/g, ' ') || '-';
const row = (...cells) => process.stdout.write(`${cells.map(field).join('\t')}\n`);

function guards(hook) {
  let command = String(hook.command ?? '');
  try {
    command = expandCommand(command, listBeside(join(root, '.codex', 'hooks.json')));
  } catch {
    return command.split(' ').at(-1);
  }
  const names = command.match(/[A-Za-z0-9_.-]+\.(?:sh|mjs|js|py)\b/g) ?? [];
  const own = [...new Set(names)].filter((n) => !WRAPPERS.has(n));
  return own.join(' ') || hook.handlerType;
}

function report(result) {
  const list = Array.isArray(result?.data) && result.data.length === 1 ? result.data[0] : null;
  if (!list || !Array.isArray(list.hooks)) return unchecked('unrecognized hooks/list answer');
  let off = 0;
  let seen = 0;
  let project = 0;
  const doubts = [];
  for (const hook of list.hooks) {
    if (typeof hook?.source !== 'string' || typeof hook.key !== 'string') return unchecked('unrecognized hook entry');
    const plugin = hook.source === 'plugin' && String(hook.pluginId).endsWith('@himmel');
    if (!plugin && hook.source !== 'project') continue;
    seen += 1;
    if (!plugin) project += 1;
    if (APPROVED.has(hook.trustStatus)) continue;
    const id = hook.key.split(':').slice(-3).join(':');
    const entry = plugin ? `${hook.pluginId} ${id}` : id;
    if (NOT_APPROVED.has(hook.trustStatus)) {
      off += 1;
      row('off', hook.source, hook.trustStatus, entry, hook.matcher, guards(hook));
    } else {
      doubts.push(`unrecognized trust status "${hook.trustStatus}" on ${entry}`);
    }
  }
  if (list.errors?.length) doubts.push(`Codex reported a hook load error: ${list.errors[0]?.message}`);
  if (!project && existsSync(join(root, '.codex', 'hooks.json'))) {
    const why = 'Codex lists no project hook entry for this checkout (is the project trusted in Codex?)';
    if (off) row('note', why);
    else doubts.push(why);
  }
  if (!seen && !doubts.length) doubts.push('Codex lists no himmel hook entry');
  for (const why of doubts) row('unchecked', why);
  if (off) return 10;
  if (doubts.length) return 3;
  row('trusted', seen);
  return 0;
}

function unchecked(why) {
  row('unchecked', why);
  return 3;
}

for (const signal of ['SIGTERM', 'SIGINT', 'SIGHUP']) {
  process.on(signal, () => finish(() => 128 + constants.signals[signal]));
}

const child = spawn(bin, ['app-server'], { stdio: ['pipe', 'pipe', 'ignore'], detached: true });
let done = false;
let buffer = '';

function finish(code) {
  if (done) return;
  done = true;
  clearTimeout(timer);
  process.exitCode = code();
  try {
    process.kill(-child.pid, 'SIGKILL');
  } catch {
    child.kill('SIGKILL');
  }
  child.stdin.destroy();
  child.stdout.destroy();
}

const send = (msg) => child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', ...msg })}\n`);
const timer = setTimeout(() => finish(() => unchecked(`codex app-server gave no answer in ${seconds}s`)), seconds * 1000);

child.on('error', (err) => finish(() => unchecked(`cannot run ${bin} (${err.code || err.message})`)));
child.on('close', (code) => finish(() => unchecked(`codex app-server exited (${code}) before answering`)));
child.stdin.on('error', () => {});
child.stdout.setEncoding('utf8');
child.stdout.on('data', (chunk) => {
  buffer += chunk;
  const lines = buffer.split('\n');
  buffer = lines.pop();
  for (const line of lines) {
    let msg;
    try {
      msg = JSON.parse(line);
    } catch {
      continue;
    }
    if (done || (msg?.id !== 1 && msg?.id !== 2)) continue;
    if (msg.error) finish(() => unchecked(`codex app-server refused the request: ${msg.error.message}`));
    else if (msg.id === 1) {
      send({ method: 'initialized' });
      send({ id: 2, method: 'hooks/list', params: { cwds: [root] } });
    } else finish(() => report(msg.result));
  }
});

send({
  id: 1,
  method: 'initialize',
  params: { clientInfo: { name: 'himmel-hook-trust-probe', version: '0' }, capabilities: { experimentalApi: true } },
});
