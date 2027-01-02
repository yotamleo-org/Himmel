#!/usr/bin/env node
// Usage: check-before-after.mjs <before-after.yml> <list of changed files> <text of the pull request> <head> [<folder of before-after run>]
// Exit: 0 GitHub's before-after check will be green once a named recording is attached, 1 it will be red (the reason is printed), 2 usage or unreadable input.
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';

const [workflow, changed, text, head, recording] = process.argv.slice(2);
if (!head) {
  console.error('usage: check-before-after.mjs <before-after.yml> <changed files> <body> <head> [<recording>]');
  process.exit(2);
}
const block = readFileSync(workflow, 'utf8').match(/^( *)paths: \|\n((?:\1 +.*\n|\n)+)/m);
if (!block) {
  console.error(`${workflow} names no paths`);
  process.exit(2);
}
const rules = block[2].split('\n').map((l) => l.trim()).filter(Boolean).reverse();
const PARTS = { '**/': '(?:.*/)?', '**': '.*', '*': '[^/]*', '?': '[^/]' };
const glob = (pattern) => new RegExp(`^${pattern.replace(/\*\*\/|\*\*|\*|\?|[.+^${}()|[\]\\]/g, (part) => PARTS[part] ?? `\\${part}`)}$`);
const asked = (file) => rules.find((r) => glob(r.replace(/^!/, '')).test(file))?.startsWith('!') === false;
const touched = readFileSync(changed, 'utf8').split('\n').filter(Boolean).find(asked);

const body = readFileSync(text, 'utf8');
const visible = body.replace(/^(`{3,}|~{3,})[\s\S]*?^\1.*$/gm, '').replace(/<!--[\s\S]*?(?:-->|$)/g, '');
const reason = /^before\/after: not needed, because .*\p{L}/imu.test(visible);
const attached = new RegExp(`<!-- before-after \\{"v":1,"base":"[0-9a-f]{40}","head":"${head}"`).test(body);
const file = recording && join(recording, 'record.json');
const recorded = file && existsSync(file) && JSON.parse(readFileSync(file, 'utf8')).head === head;

if (touched && !reason && !attached && !recorded) {
  console.log(`${touched} changes, so the pull request needs a before and after of ${head.slice(0, 12)}: record it with before-after run and name its folder with --recording, or write the line "Before/after: not needed, because ..." into the text`);
  process.exit(1);
}
