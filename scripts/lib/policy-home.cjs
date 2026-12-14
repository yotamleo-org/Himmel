#!/usr/bin/env node
// Which config.json is the operator's: the account's home, or HOME through the guarded test seam.
'use strict';

const { spawnSync } = require('node:child_process');
const os = require('node:os');
const path = require('node:path');

function policyHome() {
  if (process.env.HIMMEL_POLICY_FOLLOWS_HOME === '1') {
    const gate = spawnSync('bash', [path.join(__dirname, 'config-seam-gate.sh')], { stdio: 'ignore' });
    if (gate.status === 0 && process.env.HOME) return process.env.HOME;
    process.stderr.write('policy-home: WARN: HIMMEL_POLICY_FOLLOWS_HOME refused; using the account home\n');
  }
  const home = os.userInfo().homedir;
  if (!home) throw new Error('missing policy home');
  return home;
}

function policyConfigPath() {
  return path.join(policyHome(), '.himmel', 'config.json');
}

module.exports = { policyHome, policyConfigPath };

if (require.main === module) {
  if (process.argv[2] !== 'path') {
    process.stderr.write('usage: policy-home.cjs path\n');
    process.exit(2);
  }
  process.stdout.write(`${policyConfigPath()}\n`);
}
