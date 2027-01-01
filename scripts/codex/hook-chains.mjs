#!/usr/bin/env node
// Prints .codex/hooks.json as if each line of hook-chains.conf were an entry of its own: the one reader for programs that need the checks.
// Usage: node hook-chains.mjs <hooks.json> [<list>]; prints the hooks. Without <list> it reads the hook-chains.conf beside them.
import { readFileSync, realpathSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

export const listBeside = (hooksFile) => join(dirname(hooksFile), 'hook-chains.conf');

const ROW = /^(before|after|session-start|stop|session-end) ([1-9][0-9]*) ([^ ]+): ([\w.-]+(?: [\w.-]+)*)$/;

export function readChains(file) {
  return readFileSync(file, 'utf8').split('\n').filter((line) => line && !line.startsWith('#')).map((line) => {
    const [, moment, seconds, tools, checks] = line.match(ROW) ?? [];
    if (!moment) throw new Error(`${file}: this line cannot be read: ${line}`);
    return { moment, timeout: Number(seconds), matcher: tools === '-' ? undefined : tools, members: checks.replaceAll(' ', '+') };
  });
}

function rowsOf(command, listFile) {
  const [, start, moment] = command.match(/^(.*run-hook\.sh(?: --[a-z-]+)*) chain:(\S*)$/s) ?? [];
  if (start === undefined) return null;
  const rows = readChains(listFile).filter((row) => row.moment === moment);
  if (rows.length === 0) throw new Error(`${listFile}: no line for ${moment}`);
  return rows.map((row) => ({ ...row, command: `${start} ${row.members}` }));
}

export function expandCommand(command, listFile) {
  return rowsOf(command, listFile)?.map((row) => row.command).join(' ') ?? command;
}

export function expandHooks(doc, listFile) {
  const expand = (group) => {
    const groups = [];
    for (const hook of group.hooks ?? []) {
      for (const row of rowsOf(String(hook.command ?? ''), listFile) ?? [{ ...hook, matcher: group.matcher }]) {
        if (groups.at(-1)?.matcher !== row.matcher || groups.length === 0) groups.push({ ...group, matcher: row.matcher, hooks: [] });
        groups.at(-1).hooks.push({ ...hook, command: row.command, timeout: row.timeout });
      }
    }
    return groups;
  };
  return { ...doc, hooks: Object.fromEntries(Object.entries(doc.hooks ?? {}).map(([event, groups]) => [event, groups.flatMap(expand)])) };
}

if (process.argv[1] && fileURLToPath(import.meta.url) === realpathSync(process.argv[1])) {
  const [hooksFile, listFile = listBeside(hooksFile)] = process.argv.slice(2);
  process.stdout.write(`${JSON.stringify(expandHooks(JSON.parse(readFileSync(hooksFile, 'utf8')), listFile), null, 2)}\n`);
}
