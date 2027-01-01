#!/usr/bin/env node
// Puts the checks of hook-chains.conf where an entry of .codex/hooks.json names a chain: the one reader for programs that need the checks.
// Usage: node hook-chains.mjs <hooks.json> [<list>]; prints the hooks. Without <list> it reads the hook-chains.conf beside them.
import { readFileSync, realpathSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

export const listBeside = (hooksFile) => join(dirname(hooksFile), 'hook-chains.conf');

export function readChains(file) {
  const chains = new Map();
  for (const line of readFileSync(file, 'utf8').split('\n')) {
    if (!line.trim() || line.startsWith('#')) continue;
    const [, name, checks] = line.match(/^([a-z][a-z0-9-]*): ([\w.-]+(?: [\w.-]+)*)$/) ?? [];
    if (!name || chains.has(name)) throw new Error(`${file}: no chain with checks, or a second one of that name: ${line}`);
    chains.set(name, checks.split(' '));
  }
  return chains;
}

export function expandCommand(command, listFile) {
  return command.replace(/(run-hook\.sh(?: --[a-z-]+)*) chain:(\S*)$/, (all, start, name) => {
    const checks = readChains(listFile).get(name);
    if (!checks) throw new Error(`${listFile}: no chain ${name}`);
    return `${start} ${checks.join('+')}`;
  });
}

export function expandHooks(doc, listFile) {
  return JSON.parse(JSON.stringify(doc), (key, value) => (key === 'command' && typeof value === 'string' ? expandCommand(value, listFile) : value));
}

if (process.argv[1] && fileURLToPath(import.meta.url) === realpathSync(process.argv[1])) {
  const [hooksFile, listFile = listBeside(hooksFile)] = process.argv.slice(2);
  process.stdout.write(`${JSON.stringify(expandHooks(JSON.parse(readFileSync(hooksFile, 'utf8')), listFile), null, 2)}\n`);
}
