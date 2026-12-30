'use strict';
const fs = require('fs');
const path = require('path');

const args = process.argv.slice(2);
fs.appendFileSync(process.env.LOG, `jira ${args.join(' ')}\n`);
const bad = () => process.exit(9);
const say = (line, rc = 0) => { console.log(line); process.exit(rc); };
const fault = process.env.CORE_FAULT || '';
const [release, verb] = args;
if (release !== 'release') bad();

const state = (dir, key) => {
  try {
    return fs.readFileSync(path.join(dir, `${key}.gate`), 'utf8').trim().split(' ');
  } catch {
    return ['OK'];
  }
};

if (verb === 'core-check') {
  if (args.length !== 10 || args[2] !== '--paths' || args[4] !== '--key' || args[6] !== '--core-paths' || args[8] !== '--mirror') bad();
  const [, , , paths, , key, , list, , mirror] = args;
  if (fault === 'cli-fail') { console.error('error: fixture failure'); process.exit(1); }
  if (fault === 'empty') process.exit(0);
  if (fault === 'wrong-key') say('NOT-CORE ZZZ-9');
  const patterns = fs.readFileSync(list, 'utf8').split('\n').filter((l) => l && !l.startsWith('#')).map((l) => new RegExp(l));
  const hit = paths.split(',').filter(Boolean).find((p) => patterns.some((re) => re.test(p)));
  const [name, label] = state(mirror, key);
  if (name === 'UNKNOWN') say(`UNKNOWN ${key}`);
  if (!hit && label !== 'label') say(`NOT-CORE ${key}`);
  if (name === 'BYPASS') say(`BYPASS ${key} operator O-9 decision 77`);
  if (name === 'BYPASS-NEEDS-SPEC') say(`BYPASS-NEEDS-SPEC ${key} bug no spec-review record for ${key} (bypass: bug ${key})`);
  if (name === 'BYPASS-OPERATOR') say(`BYPASS-NEEDS-SPEC ${key} bug ${key} needs the operator's own signature (O-9); the chief's signature O-1 does not count (bypass: bug ${key})`);
  if (name === 'BYPASS-SIGNER') say(`BYPASS-NEEDS-SPEC ${key} bug signer records unreadable: fixture (bypass: bug ${key})`);
  say(`CORE ${key} ${hit || 'label core'}`);
}

if (verb === 'spec-check') {
  if (args.length !== 5 || args[2] !== '--mirror') bad();
  const [, , , mirror, key] = args;
  const [name] = state(mirror, key);
  if (fault === 'ok-nonzero') say(`SPEC ok ${key} s.md O-1`, 1);
  if (name === 'OK') say(`SPEC ok ${key} s.md O-1`);
  if (name === 'NO-SPEC') say(`NO-SPEC ${key}`, 1);
  if (name === 'SPEC-STALE') say(`SPEC-STALE ${key} s.md O-1`, 1);
  if (name === 'SPEC-NEEDS-OPERATOR') say(`SPEC-NEEDS-OPERATOR ${key} s.md O-1 O-2`, 1);
  if (name === 'SPEC-SIGNER-UNKNOWN') say(`SPEC-SIGNER-UNKNOWN ${key} O-1 fixture`, 1);
  bad();
}
bad();
